import AVFoundation

/// Rebuilds the events file for recordings made before the app saved one, from the
/// transcript and the yellow cursor ring in the video. Times are only as exact as
/// the transcript's (0.1s).
func backfill(_ folder: URL) async throws {
    let stem = folder.lastPathComponent
    let target = folder.appendingPathComponent("\(stem)-events.json")
    let video = folder.appendingPathComponent("\(stem).mp4")
    let asset = AVURLAsset(url: video)
    let duration = try await asset.load(.duration).seconds
    let track = try await asset.loadTracks(withMediaType: .video)[0]
    let size = try await track.load(.naturalSize)
    let text = try String(contentsOf: folder.appendingPathComponent("\(stem)-transcript.md"), encoding: .utf8)

    func seconds(_ s: Substring) -> Double { let p = s.split(separator: ":"); return Double(p[0])! * 60 + Double(p[1])! }
    func point(_ x: Substring, _ y: Substring) -> CGPoint { CGPoint(x: Double(x)! / 100, y: Double(y)! / 100) }
    var events: [TimelineEvent] = [], speech: [SpeechSegment] = []
    for line in text.split(separator: "\n") {
        guard let head = line.firstMatch(of: /^\[([\d:.]+)\] (\w+)/) else { continue }
        let t = seconds(head.1)
        if head.2 == "CLICK", let m = line.firstMatch(of: /at x (\d+)%, y (\d+)%/) {
            events.append(.init(time: t, kind: .click(point(m.1, m.2))))
        } else if head.2 == "INK" {
            events.append(.init(time: t, kind: .clearInk))
        } else if head.2 == "SAY", let m = line.firstMatch(of: /SAY: (.*?)  \(cursor/) {
            speech.append(.init(start: t, end: t + 1, text: String(m.1)))
        } else if head.2 == "MARK", let m = line.firstMatch(of: /MARK (\d+).*spanning x (\d+)-(\d+)%, y (\d+)-(\d+)%/) {
            let a = point(m.2, m.4), b = point(m.3, m.5)
            let bounds = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
            // The first version only noted when the stroke ended.
            let span = line.firstMatch(of: /drawn ([\d:.]+)–([\d:.]+)/)
            events.append(.init(time: span.map { seconds($0.1) } ?? max(0, t - 1.5),
                                kind: .mark(number: Int(m.1)!, bounds: bounds, end: span.map { seconds($0.2) } ?? t)))
        }
    }
    for i in speech.indices.dropLast() { speech[i].end = speech[i + 1].start }

    let cursor = await findCursor(in: video, duration, size)
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd-HHmmss"
    let transcript = Transcript(duration: duration, size: size, fps: 10, recordedAt: formatter.date(from: String(stem.dropFirst(9)))!,
                                speech: speech, events: events, cursorSamples: cursor, transcriptionNote: nil)
    let motions = await MotionDetector.find(in: video, duration: duration, screen: size, events: events, cursorSamples: cursor, inkFade: 3)
    EventLog(transcript, motions: motions, inkFade: 3).write(to: target)
    print("\(stem): \(events.count) events, \(speech.count) lines, \(cursor.count) cursor samples, \(motions.count) motions")
}

/// Matches a circle the size of the ring against yellow pixels, in every frame.
@concurrent
private func findCursor(in video: URL, _ duration: Double, _ size: CGSize) async -> [(TimeInterval, CGPoint)] {
    let workers = 6
    let circle = (0..<36).map { i -> (Int, Int) in
        let a = Double(i) * .pi / 18
        return (Int((cos(a) * 18).rounded()), Int((sin(a) * 18).rounded()))
    }
    return await withTaskGroup(of: [(TimeInterval, CGPoint)].self) { group in
        for w in 0..<workers { group.addTask { await findCursor(in: video, part: w, of: workers, duration, size, circle) } }
        return await group.reduce(into: []) { $0 += $1 }
    }.sorted { $0.0 < $1.0 }
}

private func findCursor(in video: URL, part w: Int, of workers: Int, _ duration: Double, _ size: CGSize, _ circle: [(Int, Int)]) async -> [(TimeInterval, CGPoint)] {
    let asset = AVURLAsset(url: video)
    var found: [(TimeInterval, CGPoint)] = []
    do {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first, let reader = try? AVAssetReader(asset: asset) else { return [] }
        let step = duration / Double(workers)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: Double(w) * step, preferredTimescale: 600),
                                       duration: CMTime(seconds: step, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.startReading()
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = sample.imageBuffer else { continue }
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(buffer), w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
            let gw = w / 3 + 1
            var votes = [Int32](repeating: 0, count: gw * (h / 3 + 1))
            for y in 0..<h {
                for x in 0..<w {
                    let p = base + y * row + x * 4
                    let b = Int(p[0]), g = Int(p[1]), r = Int(p[2])
                    guard r > 205, g > 165, g < 235, b < 110, r - g < 75, r - g > 10 else { continue }
                    for o in circle {
                        let cx = x + o.0, cy = y + o.1
                        if cx >= 0, cy >= 0, cx < w, cy < h { votes[cy / 3 * gw + cx / 3] += 1 }
                    }
                }
            }
            guard let best = votes.indices.max(by: { votes[$0] < votes[$1] }), votes[best] >= 60 else { continue }
            let p = CGPoint(x: Double(best % gw * 3 + 1) / size.width, y: Double(best / gw * 3 + 1) / size.height)
            found.append((sample.presentationTimeStamp.seconds, p))
        }
    }
    return found
}
