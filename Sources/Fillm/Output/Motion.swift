import AVFoundation
import Accelerate

/// A stretch of the recording where part of the screen moved or changed:
/// an animation, a layout shift, a page change, a scroll.
struct Motion {
    /// The last frame before anything changed.
    let before: TimeInterval
    /// Times of the frames that changed, in order.
    var changes: [TimeInterval]
    /// When the result can be seen undisturbed.
    var settled: TimeInterval
    /// What changed, normalized with a top-left origin.
    var bounds: CGRect
    /// Index into the events of the click that set it off, if any.
    var click: Int?
    /// Only things near the cursor changed, with no click: a highlight that follows the cursor, a tooltip.
    var isHover = false
    /// A hover effect that wasn't talked about. The first thing to leave out.
    var isMinor = false

    /// Joins hover effects that follow each other, unless something was said about them.
    static func joiningHovers(_ motions: [Motion], speech: [SpeechSegment]) -> [Motion] {
        let words = #"\b(hover\w*|highlight\w*|tooltips?|this|that|these|those|here|there)\b"#
        var first = 0
        return motions.reduce(into: []) { out, motion in
            var m = motion
            while first < speech.count, speech[first].end <= m.start - 1 { first += 1 }
            m.isMinor = m.isHover && !speech[first...].prefix(while: { $0.start < m.end + 1 }).contains {
                $0.start < m.end + 1 && $0.end > m.start - 1 && $0.text.range(of: words, options: [.regularExpression, .caseInsensitive]) != nil
            }
            if m.isMinor, let i = out.indices.last, out[i].isMinor, m.before - out[i].end <= 3 {
                out[i].changes.append(contentsOf: m.changes)
                out[i].settled = m.settled
                out[i].bounds = out[i].bounds.union(m.bounds)
                out[i].click = nil
            } else {
                out.append(m)
            }
        }
    }

    var start: TimeInterval { changes[0] }
    var end: TimeInterval { changes[changes.count - 1] }
    /// Covers about the whole screen, so its last tile shows as much as a still would.
    var isFullScreen: Bool { bounds.width * bounds.height > 0.75 }
    /// Continuous movement like a long scroll. Only its start and end are worth showing.
    var isLong: Bool { end - start > 2 }

    /// The moments to show: before, up to two during, and after.
    var tileTimes: [TimeInterval] {
        let during = changes.dropLast()
        if isLong || during.isEmpty { return [before, settled] }
        if during.count == 1 { return [before, during[0], settled] }
        return [before, during[(during.count - 1) / 3], during[during.count - 1 - (during.count - 1) / 3], settled]
    }
}

/// Compares consecutive frames at a small size, live or from the saved video. Our own additions (cursor ring, click pulses, ink) don't count.
enum MotionDetector {
    private static let width = 192
    /// A pixel changed if its brightness moved by more than this.
    private static let pixelThreshold = 10
    /// Share of the screen that has to change at once. Leaves out carets and single lines of text.
    private static let minArea = 0.0045
    /// Changes closer together than this belong to one motion.
    private static let joinGap: TimeInterval = 0.35
    /// How far from the cursor a hover effect reaches: a row of a menu or a list, as a share of the screen.
    private static let hoverReach = CGSize(width: 0.3, height: 0.06)
    private static let burstGap: TimeInterval = 2
    private static let clickWindow: TimeInterval = 1.5

    private struct Change {
        let time: TimeInterval
        let previous: TimeInterval
        var pixels = 0
        /// How many of them are near the cursor.
        var near = 0
        var x0 = Int.max, y0 = Int.max, x1 = Int.min, y1 = Int.min
    }

    private struct Picture {
        let time: TimeInterval
        let luma: [UInt8]
        let height: Int
    }

    /// On the recorder queue, shrink just the luminance plane of each accepted frame.
    /// Keep a short delay for the overlay to report strokes, then keep only the changes.
    struct Live: Sendable {
        private var pending: [Picture] = []
        private var changes: [Change] = []
        private var failed = false

        mutating func append(_ sample: CMSampleBuffer, at time: TimeInterval, mask: Mask) {
            guard !failed else { return }
            guard let buffer = sample.imageBuffer, CVPixelBufferGetPlaneCount(buffer) == 2,
                  CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                  CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { failed = true; return }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let w = CVPixelBufferGetWidthOfPlane(buffer, 0), h = CVPixelBufferGetHeightOfPlane(buffer, 0)
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), w > 0, h > 0 else { failed = true; return }
            let height = max(2, min(512, Int((Double(width * h) / Double(w) / 2).rounded()) * 2))
            var source = vImage_Buffer(data: base, height: UInt(h), width: UInt(w), rowBytes: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0))
            var luma = [UInt8](repeating: 0, count: width * height)
            let status = luma.withUnsafeMutableBytes { bytes in
                var dest = vImage_Buffer(data: bytes.baseAddress, height: UInt(height), width: UInt(width), rowBytes: width)
                return vImageScale_Planar8(&source, &dest, nil, vImage_Flags(kvImageNoFlags))
            }
            guard status == kvImageNoError else { failed = true; return }
            pending.append(Picture(time: time, luma: luma, height: height))
            drain(through: time - 1, mask: mask)
        }

        private mutating func drain(through time: TimeInterval, mask: Mask) {
            while pending.count > 1, pending[1].time <= time {
                if let change = compare(pending[0], pending[1], mask) { changes.append(change) }
                pending.removeFirst()
            }
        }

        mutating func finish(duration: TimeInterval, mask: Mask) -> [Motion]? {
            guard !failed, let height = pending.first?.height else { return nil }
            drain(through: .infinity, mask: mask)
            return group(changes, height: height, duration: duration, events: mask.events)
        }
    }

    /// `inkFade` is how long ink stays before it fades, or 0 if it stays until cleared.
    @concurrent
    static func find(in video: URL, duration: TimeInterval, screen: CGSize, events: [TimelineEvent],
                     cursorSamples: [(TimeInterval, CGPoint)], inkFade: TimeInterval) async -> [Motion] {
        guard duration > 0 else { return [] }
        let mask = Mask(screen: screen, events: events, cursorSamples: cursorSamples, inkFade: inkFade)
        // The hardware decoder keeps up with several readers at once.
        let workers = duration < 8 ? 1 : 8
        let step = duration / Double(workers)
        let parts = await withTaskGroup(of: (Int, [Change], first: Picture?, last: Picture?).self) { group in
            for w in 0..<workers {
                group.addTask(priority: .userInitiated) {
                    let range = CMTimeRange(start: CMTime(seconds: Double(w) * step, preferredTimescale: 600),
                                            duration: CMTime(seconds: w == workers - 1 ? step + 1 : step, preferredTimescale: 600))
                    var changes: [Change] = [], first: Picture?, last: Picture?
                    // Each reader has its own, as a track can't go from one task to another.
                    let asset = AVURLAsset(url: video)
                    guard let track = try? await asset.loadTracks(withMediaType: .video).first else { return (w, [], nil, nil) }
                    read(asset, track, range, screen) { picture in
                        if let last, let c = compare(last, picture, mask) { changes.append(c) }
                        if first == nil { first = picture }
                        last = picture
                    }
                    return (w, changes, first, last)
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }.sorted { $0.0 < $1.0 }

        var changes: [Change] = []
        for (i, part) in parts.enumerated() {
            if i > 0, let a = parts[i - 1].last, let b = part.first, b.time > a.time, let c = compare(a, b, mask) { changes.append(c) }
            changes += part.1
        }
        let height = parts.compactMap(\.first?.height).first ?? 1
        return group(changes, height: height, duration: duration, events: events)
    }

    private static func group(_ changes: [Change], height: Int, duration: TimeInterval, events: [TimelineEvent]) -> [Motion] {
        var runs: [[Change]] = []
        for c in changes {
            if let last = runs.last?.last, c.time - last.time <= joinGap { runs[runs.count - 1].append(c) } else { runs.append([c]) }
        }
        let minPixels = Int(Double(width * height) * minArea)
        runs = runs.filter { $0.contains { $0.pixels >= minPixels } }
        // Scrolling comes in bursts. Show those as one, unless a click came in between.
        let clicks = events.indices.filter { if case .click = events[$0].kind { return true }; return false }
        func lastClick(before time: TimeInterval) -> Int? {
            var lo = 0, hi = clicks.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if events[clicks[mid]].time < time { lo = mid + 1 } else { hi = mid }
            }
            return lo > 0 ? clicks[lo - 1] : nil
        }
        runs = runs.reduce(into: []) { joined, run in
            if let i = joined.indices.last, joined[i].count > 2, run.count > 2,
               let last = joined[i].last, run[0].time - last.time <= burstGap,
               lastClick(before: run[0].time.nextUp).map({ events[$0].time <= joined[i][0].time }) ?? true {
                joined[i].append(contentsOf: run)
            } else {
                joined.append(run)
            }
        }

        let w = CGFloat(width), h = CGFloat(height)
        var motions = runs.enumerated().map { i, run -> Motion in
            let x0 = run.map(\.x0).min()!, y0 = run.map(\.y0).min()!, x1 = run.map(\.x1).max()! + 1, y1 = run.map(\.y1).max()! + 1
            let next = i + 1 < runs.count ? runs[i + 1][0].previous : duration - 0.05
            let end = run[run.count - 1].time
            return Motion(before: run[0].previous, changes: run.map(\.time), settled: max(end, min(end + 0.25, next)),
                          bounds: CGRect(x: CGFloat(x0) / w, y: CGFloat(y0) / h, width: CGFloat(x1 - x0) / w, height: CGFloat(y1 - y0) / h))
        }
        // Credit each motion to the last click shortly before it.
        for i in motions.indices {
            let start = motions[i].start, click = lastClick(before: start + 0.1)
            let delay = click.map { start - events[$0].time } ?? .infinity
            if delay <= clickWindow { motions[i].click = click }
            let run = runs[i], near = run.reduce(0) { $0 + $1.near }, all = run.reduce(0) { $0 + $1.pixels }
            let clicked = delay <= 0.6
            motions[i].isHover = !clicked && motions[i].end - motions[i].start < 1 && Double(near) >= Double(all) * 0.7
        }
        return motions
    }

    private static func read(_ asset: AVAsset, _ track: AVAssetTrack, _ range: CMTimeRange, _ screen: CGSize, _ body: (Picture) -> Void) {
        guard let reader = try? AVAssetReader(asset: asset) else { return }
        let height = Int((Double(width) * screen.height / screen.width / 2).rounded()) * 2
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return }
        reader.timeRange = range
        reader.add(output)
        guard reader.startReading() else { return }
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = sample.imageBuffer else { continue }
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { continue }
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            var luma: [UInt8] = []
            luma.reserveCapacity(width * height)
            for y in 0..<height { luma.append(contentsOf: UnsafeRawBufferPointer(start: base + y * stride, count: width)) }
            body(Picture(time: sample.presentationTimeStamp.seconds, luma: luma, height: height))
        }
        if reader.status == .failed { NSLog("Fillm: motion analysis failed: \(String(describing: reader.error))") }
    }

    private static func compare(_ a: Picture, _ b: Picture, _ mask: Mask) -> Change? {
        guard a.luma.count == b.luma.count else { return nil }
        var change = Change(time: b.time, previous: a.time)
        var hidden: (circles: [CGPoint], rects: [CGRect])?
        a.luma.withUnsafeBufferPointer { pa in
            b.luma.withUnsafeBufferPointer { pb in
                for i in pa.indices where abs(Int(pa[i]) - Int(pb[i])) > pixelThreshold {
                    let x = i % width, y = i / width
                    let areas = hidden ?? mask.areas(from: a.time, to: b.time)
                    hidden = areas
                    if mask.hides(CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(width), y: (CGFloat(y) + 0.5) / CGFloat(b.height)), areas) { continue }
                    change.pixels += 1
                    let px = (CGFloat(x) + 0.5) / CGFloat(width), py = (CGFloat(y) + 0.5) / CGFloat(b.height)
                    if areas.circles.contains(where: { abs(px - $0.x) < hoverReach.width && abs(py - $0.y) < hoverReach.height }) { change.near += 1 }
                    change.x0 = min(change.x0, x); change.x1 = max(change.x1, x)
                    change.y0 = min(change.y0, y); change.y1 = max(change.y1, y)
                }
            }
        }
        guard change.pixels >= 6 else { return nil }
        // Scrollbars fading in and out: tall and very thin.
        let w = change.x1 - change.x0 + 1, h = change.y1 - change.y0 + 1
        if w <= width / 40, h >= w * 3 { return nil }
        return change
    }

    /// Where our own overlay changes the picture at a given time.
    /// Keep a grace period around erasure, even for ink drawn many clicks ago.
    static func prune(_ events: inout [TimelineEvent], at now: TimeInterval, inkFade: TimeInterval) {
        let cutoff = now - 2
        let cleared = events.last { event in
            if case .clearInk = event.kind { return event.time < cutoff }
            return false
        }?.time ?? -.infinity
        events.removeAll { event in
            if case let .mark(_, _, end) = event.kind {
                return end < cleared || (inkFade > 0 && end + inkFade < cutoff)
            }
            return event.time < cutoff
        }
    }

    struct Mask {
        let screen: CGSize
        let events: [TimelineEvent]
        let cursorSamples: [(TimeInterval, CGPoint)]
        let inkFade: TimeInterval
        /// Covers the cursor ring and a click pulse at its largest, in points.
        static let radius: CGFloat = 46

        func areas(from a: TimeInterval, to b: TimeInterval) -> (circles: [CGPoint], rects: [CGRect]) {
            // The overlay can be a frame behind or ahead of the samples.
            var circles = samples(from: a - 0.15, to: b + 0.1)
            var rects: [CGRect] = []
            let clears = events.compactMap { e -> TimeInterval? in if case .clearInk = e.kind, e.time >= a - 0.3, e.time <= b + 0.2 { return e.time } else { return nil } }
            for e in events {
                switch e.kind {
                case let .click(p, _):
                    if b >= e.time - 0.1, a <= e.time + 0.8 { circles.append(p) }
                case let .mark(_, bounds, end):
                    let drawing = b >= e.time - 0.1 && a <= end + 0.3
                    let fading = inkFade > 0 && b >= end + inkFade - 0.2 && a <= end + inkFade + 1
                    let clearing = clears.contains { $0 >= e.time && b >= $0 - 0.2 && a <= $0 + 0.3 }
                    // The badge sits up and to the left of where the stroke began.
                    if drawing || fading || clearing { rects.append(bounds.insetBy(dx: -36 / screen.width, dy: -36 / screen.height)) }
                case .clearInk: break
                }
            }
            return (circles, rects)
        }

        func hides(_ p: CGPoint, _ areas: (circles: [CGPoint], rects: [CGRect])) -> Bool {
            areas.circles.contains { hypot((p.x - $0.x) * screen.width, (p.y - $0.y) * screen.height) < Self.radius }
                || areas.rects.contains { $0.contains(p) }
        }

        private func samples(from a: TimeInterval, to b: TimeInterval) -> [CGPoint] {
            var lo = 0, hi = cursorSamples.count
            while lo < hi { let mid = (lo + hi) / 2; if cursorSamples[mid].0 < a { lo = mid + 1 } else { hi = mid } }
            var out = lo > 0 ? [cursorSamples[lo - 1].1] : []
            while lo < cursorSamples.count, cursorSamples[lo].0 <= b { out.append(cursorSamples[lo].1); lo += 1 }
            return out
        }
    }
}
