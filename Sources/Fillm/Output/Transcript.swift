import CoreGraphics
import Foundation

/// Something that happened on screen, for the agent-readable timeline.
/// Positions are normalized to 0...1 with the origin at the top-left of the frame.
struct TimelineEvent: Sendable {
    enum Kind: Sendable {
        /// The event's `time` is when the stroke started; `end` is when it was finished.
        case mark(number: Int, bounds: CGRect, end: TimeInterval)
        /// `count` is more than 1 for a burst of clicks in one spot.
        case click(CGPoint, count: Int = 1)
        case clearInk
    }
    let time: TimeInterval
    let kind: Kind
    var shape: MarkShape? = nil
}

/// Everything the agent-readable transcript is made from.
struct Transcript: Sendable {
    enum FrameStyle: Sendable {
        case images
        /// Frames are pages of the named PDF.
        case storyboard(String)
        /// This text is itself inside the PDF.
        case pages
    }

    let duration: TimeInterval
    let size: CGSize
    let fps: Int
    let recordedAt: Date
    var speech: [SpeechSegment]
    var events: [TimelineEvent]
    var motions: [Motion] = []
    let cursorSamples: [(TimeInterval, CGPoint)]
    var transcriptionNote: String?
    /// What's unusual about the words, such as another language.
    var speechNote: String?
    var framesLimited = false
    var fronts: [FrontWindow] = []
    var pauses: [Pause] = []
    var part: String?

    private func stamp(_ t: TimeInterval) -> String { Output.stamp(t) }
    private func pct(_ p: CGPoint) -> String { Output.pct(p) }
    private func region(_ p: CGPoint) -> String { Output.region(p) }

    /// The timeline in order. `refs` says where to find the frame for a line.
    func lines(refs: [LineID: String]) -> [(time: TimeInterval, text: String)] {
        var lines: [(TimeInterval, Int, String)] = [] // time, order, text

        let marks = events.compactMap { e -> (number: Int, start: TimeInterval, end: TimeInterval)? in
            guard case let .mark(number, _, end) = e.kind else { return nil }
            return (number, e.time, end)
        }

        func frame(_ id: LineID) -> String { refs[id].map { " → \($0)" } ?? "" }

        for (i, s) in speech.enumerated() {
            var line = "[\(stamp(s.start))] SAY: \(s.text)"
            if let c = Output.cursor(at: s.start, in: cursorSamples) {
                line += "  (cursor: \(pct(c)), \(region(c)))"
            }
            let drawn = marks.filter { s.start >= $0.start - 0.3 && s.start <= $0.end }.map { "MARK \($0.number)" }
            if !drawn.isEmpty { line += " (while drawing \(drawn.joined(separator: ", ")))" }
            line += frame(.say(i))
            lines.append((s.start, 1, line))
        }
        for (i, e) in events.enumerated() {
            switch e.kind {
            case let .mark(number, b, end):
                let center = CGPoint(x: b.midX, y: b.midY)
                let spanX = "\(Int((b.minX * 100).rounded()))-\(Int((b.maxX * 100).rounded()))%"
                let spanY = "\(Int((b.minY * 100).rounded()))-\(Int((b.maxY * 100).rounded()))%"
                var what = ""
                if let shape = e.shape {
                    what = shape.tip.map { "an arrow pointing at \(pct($0)), " } ?? "\(shape.kind == .underline ? "an" : "a") \(shape.kind.rawValue), "
                }
                lines.append((e.time, 0, "[\(stamp(e.time))] MARK \(number) (drawn \(stamp(e.time))–\(stamp(end))): \(what)around \(region(center)), center \(pct(center)), spanning x \(spanX), y \(spanY)\(frame(.mark(number)))"))
            case let .click(p, count):
                lines.append((e.time, 0, "[\(stamp(e.time))] CLICK\(count > 1 ? " ×\(count)" : "") at \(pct(p)), \(region(p))\(frame(.click(i)))"))
            case .clearInk:
                lines.append((e.time, 0, "[\(stamp(e.time))] INK CLEARED"))
            }
        }
        for (i, m) in motions.enumerated() {
            let x = "\(Int((m.bounds.minX * 100).rounded()))-\(Int((m.bounds.maxX * 100).rounded()))%"
            let y = "\(Int((m.bounds.minY * 100).rounded()))-\(Int((m.bounds.maxY * 100).rounded()))%"
            let length = String(format: "%.1fs", m.end - m.before)
            lines.append((m.start, 1, "[\(stamp(m.start))] MOTION (\(length)\(m.click == nil ? "" : ", after click")): region x \(x), y \(y) changed\(frame(.motion(i)))"))
        }
        for f in fronts { lines.append((f.time, -1, "[\(stamp(f.time))] APP: \(f.text)")) }
        for p in pauses { lines.append((p.time, 3, "[\(stamp(p.time))] \(p.text)")) }
        if refs[.end] != nil { lines.append((duration, 2, "[\(stamp(duration))] END\(frame(.end))")) }
        lines.sort { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
        return lines.map { ($0.0, $0.2) }
    }

    func text(videoName: String?, refs: [LineID: String], style: FrameStyle) -> String {
        let lines = lines(refs: refs)

        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short

        let info = "\(Int(size.width))x\(Int(size.height)), \(fps) fps, \(stamp(duration)) long"
        let source = videoName.map { "Video: \($0) (\(info))" } ?? "Recording: \(info)"
        var limitNote = ""
        if framesLimited {
            limitNote = "- Frames were limited to \(Keyframes.maxFrames); "
                + (videoName == nil ? "turn on Include Video for the full recording." : "see the video for the full recording.")
                + " Lines marked (nearest) point to the closest earlier frame instead of their own.\n"
        }
        let what = "stills from the recording, one per mark, click, motion and start of a spoken line (moments share one when they are close together or show the same screen), plus the final screen (END) if nothing else shows it."
        let motionNote = motions.isEmpty ? ""
            : "- MOTION lines are moments when part of the screen moved or changed: animations, layout shifts, page changes, scrolling. Their picture is a strip of the changed region, cropped, with each tile's time above it: just before, during (if it took more than one frame) and after. Compare the tiles to see what moved. If the same motion happens again, the line points to the first strip.\n"
        var frameNote = "", below = ""
        if !refs.isEmpty {
            switch style {
            case .images:
                frameNote = "- Frames are \(what) Each is named in its line and labeled with that timestamp in a dark band above the screen. Look at them in order alongside the timeline.\n"
                below = " (below the label band in frames)"
            case .storyboard(let name):
                frameNote = "- Frames are pages of \(name): \(what) Each line names its page, and each page is headed with that timestamp and repeats the lines that go with it. Look at them in order alongside the timeline.\n"
            case .pages:
                frameNote = "- The pages after this timeline each show one frame: \(what) Each line below names its page, and each page is headed with that timestamp and followed by the lines that go with it.\n"
            }
        }

        var out = """
        # Screen recording: design feedback

        \(source), recorded \(f.string(from: recordedAt)).

        How to read this recording:
        - SAY lines are my spoken narration, transcribed with timestamps that match the recording. You don't need to transcribe the audio yourself.
        - The yellow ring is my mouse cursor. A red pulse is a click. When I say "this" or "here", I mean what the cursor is on at that moment; each SAY line notes where the cursor was.
        - Red ink strokes are annotations I drew to point things out. Each one has a numbered badge that matches a MARK line below.
        \(motionNote)\(frameNote)\(limitNote)\(fronts.isEmpty ? "" : "- APP lines name the app in front and the title of its window, each time that changes.\n")\(part.map { "- I recorded only \($0), not the whole screen. \"The screen\" below means that part.\n" } ?? "")- Positions are percentages of the screen, measured from its top-left corner\(below).

        ## Timeline

        """
        if lines.isEmpty {
            out += "(No narration, marks or clicks were captured.)\n"
        } else {
            out += lines.map(\.text).joined(separator: "\n") + "\n"
        }
        if let transcriptionNote {
            out += "\nNote: my voice is missing from this text (\(transcriptionNote)). Go by the pictures, marks and clicks.\n"
        } else if speech.isEmpty {
            out += "\nNote: no speech was detected in the narration.\n"
        }
        if let speechNote { out += "\nNote: \(speechNote)\n" }
        return out
    }
}
