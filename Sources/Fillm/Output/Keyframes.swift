import AVFoundation
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// A transcript line that a frame can illustrate.
enum LineID: Hashable {
    case mark(Int)  // mark number
    case click(Int) // index into the events
    case say(Int)   // index into the speech segments
    case motion(Int) // index into the motions
    case end        // the last moment of the recording
}

/// Picks the moments worth a still image and extracts them from the finished video.
enum Keyframes {
    struct Moment {
        let id: LineID
        /// The line's timestamp in the transcript; used for the label and file name.
        let lineTime: TimeInterval
        /// Where in the video to take the frame.
        let frameTime: TimeInterval
    }

    struct Result {
        var frames: [(frame: Frame, jpeg: Data)] = []
        var complete = true
        /// True if there are too many for separate images. The images then have no label band.
        var asPages = false
        /// Lines whose own frame was dropped, with the index of the closest earlier frame.
        var nearest: [LineID: Int] = [:]
        /// True if there were more key moments than `maxFrames`.
        var limited = false
    }

    struct Frame {
        /// First is the moment the frame was taken for; the others share it.
        var moments: [Moment]
        var primary: Moment { moments[0] }
        /// Set if this is a strip showing a motion instead of a single still.
        var motion: Motion?
        /// This still stands in for a separate end frame, even if a motion follows it.
        var showsEnd = false

        var label: String {
            var names: [String] = []
            for m in moments {
                let name: String
                switch m.id {
                case .mark(let n): name = "MARK \(n)"
                case .click: name = "CLICK"
                case .say: name = "SAY"
                case .motion: name = motion?.click == nil ? "MOTION" : "MOTION after CLICK"
                case .end: name = "END"
                }
                if !names.contains(name) { names.append(name) }
            }
            if let motion {
                return "\(Output.stamp(motion.before))–\(Output.stamp(motion.end)) · \(names[0])"
            }
            return "\(Output.stamp(primary.lineTime)) · \(names.joined(separator: " + "))"
        }
    }

    /// The most frames to save. Marks and the end frame are kept even beyond this.
    static let maxFrames = 60
    /// With more frames than this, they go into one PDF instead of separate images.
    static let maxSeparateImages = 19
    static let mergeWindow: TimeInterval = 1.0
    static let endGap: TimeInterval = 5.0

    static func plan(events: [TimelineEvent], speech: [SpeechSegment], motions: [Motion], duration: TimeInterval) -> [Frame] {
        let last = max(0, duration - 0.05)
        func moment(_ id: LineID, _ line: TimeInterval, _ frame: TimeInterval) -> Moment {
            Moment(id: id, lineTime: line, frameTime: min(max(0, frame), last))
        }
        let movingClicks = Set(motions.compactMap(\.click))
        var marks: [Moment] = [], clicks: [Moment] = [], clears: [TimeInterval] = []
        for (i, e) in events.enumerated() {
            switch e.kind {
            case let .mark(number, _, end):
                marks.append(moment(.mark(number), e.time, end + 0.2))
            case .click:
                // What a click set in motion is shown by the motion instead.
                if !movingClicks.contains(i) { clicks.append(moment(.click(i), e.time, e.time + 0.5)) }
            case .clearInk: clears.append(e.time)
            }
        }
        let says = speech.enumerated().filter { !isFiller($0.element.text) }.map { moment(.say($0.offset), $0.element.start, $0.element.start) }

        // Marks first, then clicks, then speech. Marks and clicks go latest first, so
        // when several share a frame it is the one that shows all of them.
        var buckets: [Int: [Int]] = [:]
        func merge(_ moments: [Moment], into frames: inout [Frame], blockedByClear: Bool = false) {
            for m in moments {
                let key = Int(m.frameTime / mergeWindow)
                var match: Int?, distance = mergeWindow
                for bucket in (key - 1)...(key + 1) {
                    for i in buckets[bucket] ?? [] {
                        let time = frames[i].primary.frameTime, gap = abs(time - m.frameTime)
                        guard gap < distance || (gap == distance && i < (match ?? Int.max)) else { continue }
                        if blockedByClear && clears.contains(where: { $0 > m.frameTime && $0 <= time }) { continue }
                        match = i
                        distance = gap
                    }
                }
                if let match { frames[match].moments.append(m) } else {
                    buckets[key, default: []].append(frames.count)
                    frames.append(Frame(moments: [m]))
                }
            }
        }
        var frames: [Frame] = []
        merge(marks.reversed(), into: &frames, blockedByClear: true)
        merge(clicks.reversed(), into: &frames)
        merge(says, into: &frames)

        // Show the final state too, unless another frame is already close to it.
        // This also gives recordings without any marks, clicks or speech a frame.
        if let i = frames.indices.max(by: { frames[$0].primary.frameTime < frames[$1].primary.frameTime }),
           duration - frames[i].primary.frameTime <= endGap {
            frames[i].showsEnd = true
        } else {
            frames.append(Frame(moments: [moment(.end, duration, duration)]))
        }
        var shownClicks = Set<Int>()
        for (i, motion) in motions.enumerated() {
            var frame = Frame(moments: [moment(.motion(i), motion.start, motion.settled)])
            frame.motion = motion
            if let click = motion.click, shownClicks.insert(click).inserted { frame.moments.append(moment(.click(click), events[click].time, motion.settled)) }
            frames.append(frame)
        }
        return frames.sorted { $0.primary.frameTime < $1.primary.frameTime }
    }

    /// Turns quick clicks in one spot with no visible effect in between into one event.
    /// Returns the new events, and the motions pointing at them.
    static func collapseClicks(_ events: [TimelineEvent], motions: [Motion]) -> ([TimelineEvent], [Motion]) {
        var out: [TimelineEvent] = [], newIndex: [Int] = [], lastClick = 0.0, nextMotion = 0
        for e in events {
            if case let .click(p, count) = e.kind {
                while nextMotion < motions.count, motions[nextMotion].end <= lastClick { nextMotion += 1 }
                if let previous = out.last, case let .click(q, n) = previous.kind,
                   e.time - lastClick <= 1, hypot(p.x - q.x, p.y - q.y) < 0.03,
                   nextMotion == motions.count || motions[nextMotion].start > e.time {
                    out[out.count - 1] = TimelineEvent(time: previous.time, kind: .click(q, count: n + count))
                } else {
                    out.append(e)
                }
                lastClick = e.time
            } else {
                out.append(e)
            }
            newIndex.append(out.count - 1)
        }
        let moved = motions.map { m -> Motion in
            var m = m
            m.click = m.click.map { newIndex[$0] }
            return m
        }
        return (out, moved)
    }

    /// A frame with its thumbnail, if that could be made.
    /// `before` is the thumbnail from just before a motion.
    struct Candidate {
        var frame: Frame
        let thumbnail: Thumbnail?
        var before: Thumbnail?
    }

    /// A tiny grayscale copy, and which of its cells the cursor is in.
    struct Thumbnail {
        static let width = 64, height = 42
        let gray: [UInt8]
        let cursor: Set<Int>
    }

    /// How many earlier frames to look back at for the same screen. More than one, to
    /// catch toggling back and forth.
    static let lookBack = 5
    /// How many thumbnail cells may differ when the same region moves again, for things
    /// like a hover highlight. About 1% of the screen.
    static let sameMotionCells = 25

    /// True for lines like "Um, so." that need no still.
    static func isFiller(_ text: String) -> Bool {
        let filler: Set = ["um", "uh", "hmm", "so", "and", "like", "okay", "ok", "oh", "yeah", "well"]
        return text.lowercased().split { !$0.isLetter && $0 != "'" }.allSatisfy { filler.contains(String($0)) }
    }

    /// Words that may refer to whatever the cursor is on.
    static let pointingWords = #"\b(this|that|these|those|here|there)\b"#

    /// Drops frames that show the same screen as a recent one, and lets that one stand in.
    /// Marks are always kept. Candidates must be in frame time order.
    static func dedupe(_ candidates: [Candidate], pointing: Set<Int> = []) -> [Candidate] {
        var kept: [Candidate] = []
        for c in candidates {
            if c.frame.showsEnd { kept.append(c); continue }
            let stills = kept.indices.filter { kept[$0].frame.motion?.isFullScreen ?? true }.suffix(lookBack).reversed()
            let match: Int?
            switch c.frame.primary.id {
            case .mark, .end:
                match = nil
            case .motion:
                // The same thing happening again, like opening the same section.
                match = kept.indices.filter { kept[$0].frame.motion != nil }.suffix(lookBack).last {
                    guard let a = kept[$0].frame.motion?.bounds, let b = c.frame.motion?.bounds else { return false }
                    let sameRegion = max(abs(a.minX - b.minX), abs(a.maxX - b.maxX), abs(a.minY - b.minY), abs(a.maxY - b.maxY)) < 0.03
                    let limit = sameRegion ? sameMotionCells : 0
                    return change(kept[$0].before, c.before, ignoringCursor: true).cells <= limit
                        && change(kept[$0].thumbnail, c.thumbnail, ignoringCursor: true).cells <= limit
                }
            case .click:
                // The line says where the click was, so only the screen matters.
                match = stills.first { change(kept[$0].thumbnail, c.thumbnail, ignoringCursor: true).cells == 0 }
            case .say(let i):
                // "This one here" depends on the cursor, so there a moved cursor counts.
                match = stills.first { change(kept[$0].thumbnail, c.thumbnail, ignoringCursor: !pointing.contains(i)).cells == 0 }
            }
            if let match { kept[match].frame.moments += c.frame.moments } else { kept.append(c) }
        }
        return kept
    }

    /// How different two frames look: the number of thumbnail cells that clearly changed,
    /// then the total difference to break ties. An average over the whole screen can't tell a
    /// changed word from a nudged cursor; this ignores cursor moves of up to about 8px.
    static func change(_ a: Thumbnail?, _ b: Thumbnail?, ignoringCursor: Bool = false) -> (cells: Int, total: Int) {
        guard let a, let b, a.gray.count == b.gray.count else { return (.max, .max) }
        var cells = 0, total = 0
        for i in a.gray.indices {
            let d = abs(Int(a.gray[i]) - Int(b.gray[i]))
            if ignoringCursor, d > 0, a.cursor.contains(i) || b.cursor.contains(i) { continue }
            if d > 16 { cells += 1 }
            total += d
        }
        return (cells, total)
    }

    /// Trims to `maxFrames` by dropping the clicks and speech where the screen changed
    /// least since the frame before. Never drops marks or the end.
    static func limit(_ candidates: [Candidate], to maxFrames: Int = maxFrames) -> (kept: [Candidate], dropped: [Frame]) {
        var kept = candidates, dropped: [Frame] = []
        while kept.count > maxFrames {
            var weakest: (index: Int, change: (cells: Int, total: Int))?
            for i in kept.indices {
                if kept[i].frame.showsEnd { continue }
                switch kept[i].frame.primary.id {
                case .mark, .end: continue
                case .click, .say, .motion: break
                }
                var c = change(i > 0 ? kept[i - 1].thumbnail : nil, kept[i].thumbnail)
                // Speech goes first. The other lines say what happened in a way that words alone can't.
                if case .say = kept[i].frame.primary.id {} else { c.cells = c.cells == .max ? .max : c.cells + Thumbnail.width * Thumbnail.height }
                if kept[i].frame.motion?.isMinor == true { c.cells = -1 }
                if weakest == nil || c < weakest!.change { weakest = (i, c) }
            }
            guard let weakest else { break }
            dropped.append(kept.remove(at: weakest.index).frame)
        }
        return (kept, dropped)
    }

    /// Picks the key moments of a finished recording, in frame time order.
    @concurrent
    static func choose(events: [TimelineEvent], speech: [SpeechSegment], motions: [Motion],
                       cursorSamples: [(TimeInterval, CGPoint)], duration: TimeInterval,
                       video: URL, maxFrames: Int = maxFrames) async -> (kept: [Candidate], dropped: [Frame]) {
        let all = plan(events: events, speech: speech, motions: motions, duration: duration)
        let (planned, skipped) = shortlist(all, budget: maxFrames)
        // Motions also need a thumbnail from before they started, so that repeats can be recognized.
        let times = planned.map(\.primary.frameTime) + planned.map { $0.motion?.before ?? $0.primary.frameTime }
        let needed = times.indices.filter { $0 < planned.count || planned[$0 - planned.count].motion != nil }
        let made = await images(at: needed.map { times[$0] }, in: video, maxSize: CGSize(width: 256, height: 256)) { i, image in
            thumbnail(image, cursor: Output.cursor(at: times[needed[i]] + 0.05, in: cursorSamples))
        }
        let thumbnails = Dictionary(uniqueKeysWithValues: made.map { (needed[$0.key], $0.value) })
        let pointing = speech.indices.filter { speech[$0].text.range(of: pointingWords, options: [.regularExpression, .caseInsensitive]) != nil }
        let picked = limit(dedupe(planned.enumerated().map { i, frame in
            Candidate(frame: frame, thumbnail: thumbnails[i], before: thumbnails[i + planned.count])
        }, pointing: Set(pointing)), to: maxFrames)
        return (picked.kept, picked.dropped + skipped)
    }

    /// Bound video seeks before decoding thumbnails. Spread candidates across the
    /// timeline and retain all annotations and the final state, even beyond budget.
    static func shortlist(_ frames: [Frame], budget: Int) -> ([Frame], [Frame]) {
        let count = max(120, min(budget, maxFrames) * 4)
        guard frames.count > count else { return (frames, []) }
        var keep = Set<Int>()
        var slots = [Int?](repeating: nil, count: count)
        func priority(_ frame: Frame) -> Int {
            switch frame.primary.id {
            case .click: return 3
            case .motion: return frame.motion?.isMinor == true ? 0 : 2
            case .say: return 1
            case .mark, .end: return 4
            }
        }
        for (i, frame) in frames.enumerated() {
            if frame.showsEnd || priority(frame) == 4 { keep.insert(i); continue }
            let slot = i * count / frames.count
            if let old = slots[slot], priority(frames[old]) >= priority(frame) { continue }
            slots[slot] = i
        }
        keep.formUnion(slots.compactMap { $0 })
        var chosen: [Frame] = [], skipped: [Frame] = []
        for (i, frame) in frames.enumerated() {
            if keep.contains(i) { chosen.append(frame) } else { skipped.append(frame) }
        }
        return (chosen, skipped)
    }

    /// Finds the key moments of a finished recording and makes a still of each.
    @concurrent
    static func make(events: [TimelineEvent], speech: [SpeechSegment], motions: [Motion],
                     cursorSamples: [(TimeInterval, CGPoint)], duration: TimeInterval,
                     video: URL, maxSeparateImages: Int = maxSeparateImages) async -> Result {
        let (kept, dropped) = await choose(events: events, speech: speech, motions: motions, cursorSamples: cursorSamples,
                                           duration: duration, video: video)
        let frames = kept.map(\.frame).sorted { $0.primary.lineTime < $1.primary.lineTime }
        var result = Result()
        result.asPages = frames.count > maxSeparateImages
        let asPages = result.asPages
        let stills = frames.indices.filter { frames[$0].motion == nil }
        var jpegs: [Int: Data] = [:]
        for (i, data) in await images(at: stills.map { frames[$0].primary.frameTime }, in: video, { i, image -> Data? in
            asPages ? jpeg(image) : draw(frames[stills[i]].label, above: image).flatMap(jpeg)
        }) { jpegs[stills[i]] = data }
        for (i, strip) in await MotionStrip.make(frames.enumerated().compactMap { i, f in f.motion.map { (i, $0) } }, in: video) {
            jpegs[i] = asPages ? jpeg(strip) : draw(frames[i].label, above: strip).flatMap(jpeg)
        }
        result.frames = frames.enumerated().compactMap { i, frame in jpegs[i].map { (frame, $0) } }
        result.complete = !frames.isEmpty && result.frames.count == frames.count
        result.limited = !dropped.isEmpty
        for m in dropped.flatMap(\.moments) {
            result.nearest[m.id] = result.frames.indices
                .filter { result.frames[$0].frame.primary.frameTime <= m.frameTime }
                .max { result.frames[$0].frame.primary.frameTime < result.frames[$1].frame.primary.frameTime }
        }
        return result
    }

    /// Decodes the video at each time, a few at once, and maps each image. Times that fail are left out.
    @concurrent
    static func images<T: Sendable>(at times: [TimeInterval], in video: URL, maxSize: CGSize = .zero,
                                    _ map: @escaping @Sendable (Int, CGImage) -> T?) async -> [Int: T] {
        let workers = min(4, times.count)
        return await withTaskGroup(of: [(Int, T)].self) { group in
            for w in 0..<workers {
                group.addTask(priority: .userInitiated) {
                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
                    generator.requestedTimeToleranceBefore = .zero
                    generator.requestedTimeToleranceAfter = .zero
                    generator.maximumSize = maxSize
                    var out: [(Int, T)] = []
                    for i in stride(from: w, to: times.count, by: workers) {
                        do {
                            let image = try await generator.image(at: CMTime(seconds: times[i], preferredTimescale: 600)).image
                            if let value = map(i, image) { out.append((i, value)) }
                        } catch {
                            NSLog("Fillm: no frame at \(times[i]): \(error)")
                        }
                    }
                    return out
                }
            }
            return await group.reduce(into: [:]) { all, part in for (i, value) in part { all[i] = value } }
        }
    }

    /// When the screen looked most different from before, for a change that went back to how it was.
    @concurrent
    static func peak(of motion: Motion, before: Thumbnail?, in video: URL, cursorSamples: [(TimeInterval, CGPoint)]) async -> TimeInterval? {
        // Between two changes the screen stands still.
        let all = zip(motion.changes, motion.changes.dropFirst()).map { ($0 + $1) / 2 }
        let times = stride(from: 0, to: all.count, by: max(1, all.count / 20)).map { all[$0] }
        let thumbnails = await images(at: times, in: video, maxSize: CGSize(width: 256, height: 256)) { i, image in
            thumbnail(image, cursor: Output.cursor(at: times[i] + 0.05, in: cursorSamples))
        }
        return thumbnails.max { change(before, $0.value, ignoringCursor: true) < change(before, $1.value, ignoringCursor: true) }.map { times[$0.key] }
    }

    private static func thumbnail(_ image: CGImage, cursor: CGPoint?) -> Thumbnail? {
        let w = Thumbnail.width, h = Thumbnail.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        var cells = Set<Int>()
        if let cursor {
            // The ring is about 2 cells wide. Leave room for the pulse and a moving cursor.
            let cx = Int(cursor.x * CGFloat(w)), cy = Int(cursor.y * CGFloat(h))
            for y in max(0, cy - 3)...max(0, min(h - 1, cy + 3)) where cy - 3 < h {
                for x in max(0, cx - 3)...max(0, min(w - 1, cx + 3)) where cx - 3 < w { cells.insert(y * w + x) }
            }
        }
        return Thumbnail(gray: Array(UnsafeRawBufferPointer(start: data, count: w * h)), cursor: cells)
    }

    /// Adds a dark band with the label above the image, so it covers none of the screen.
    private static func draw(_ label: String, above image: CGImage) -> CGImage? {
        let w = image.width, h = image.height, band = 24
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h + band, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        ctx.setFillColor(CGColor(gray: 0.08, alpha: 1))
        ctx.fill(CGRect(x: 0, y: h, width: w, height: band))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        drawText(label, at: CGPoint(x: 10, y: h + 7), size: 15, ctx)
        return ctx.makeImage()
    }

    static func drawText(_ string: String, at point: CGPoint, size: CGFloat, _ ctx: CGContext) {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let text = NSAttributedString(string: string, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ])
        ctx.textPosition = point
        CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.5] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
