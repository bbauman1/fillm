import CoreGraphics
import Foundation

enum PromptStyle: String, CaseIterable, Sendable {
    case smart, concise, detailed

    var title: String { rawValue.capitalized }
    var explanation: String {
        switch self {
        case .smart: "Group feedback with numbered pictures. Include local references in T3 Code and terminals."
        case .concise: "Just your words and up to two pictures, prioritizing marks."
        case .detailed: "Share the complete timeline and all pictures, grouped into a PDF when needed."
        }
    }
}

/// A portable prompt never includes paths. Local references are added only at the destination.
struct RecordingPrompt: Sendable {
    let style: PromptStyle
    let text: String
    let images: [URL]
    let needsTimeline: Bool

    struct Picture {
        let frame: Keyframes.Frame
        let file: URL
        let label: String
        var marked: Bool { frame.moments.contains { if case .mark = $0.id { return true }; return false } }
        var rank: Int {
            if marked { return 5 }
            if let motion = frame.motion { return motion.isMinor ? 0 : 4 }
            if frame.showsEnd || frame.primary.id == .end { return 3 }
            if case .click = frame.primary.id { return 2 }
            return 1
        }
    }

    /// Keep a sheet once even when several moments point to it. When many moments
    /// are equally important, spread the selection from the beginning to the end.
    static func select(_ pictures: [Picture], limit: Int) -> [URL] {
        var ranks: [URL: Int] = [:], files: [URL] = []
        for p in pictures {
            if ranks[p.file] == nil { files.append(p.file) }
            ranks[p.file] = max(ranks[p.file] ?? 0, p.rank)
        }
        var selected = Set<URL>()
        for priority in (0...5).reversed() where selected.count < limit {
            let group = files.filter { ranks[$0] == priority }
            let count = min(group.count, limit - selected.count)
            for i in 0..<count {
                selected.insert(group[i * (group.count - 1) / max(1, count - 1)])
            }
        }
        return files.filter(selected.contains)
    }

    private struct Step {
        var words: [String]
        var labels: [String]
        var end: TimeInterval
    }

    init(_ transcript: Transcript, pictures: [Picture], style: PromptStyle) {
        self.style = style
        let smart = style == .smart
        let marks = pictures.filter(\.marked).count
        let walkthrough = transcript.duration > 30 || transcript.speech.count > 3 || marks > 1
        let chosen = Self.select(pictures, limit: smart ? (walkthrough ? 6 : 3) : 2)
        images = chosen
        let visible = pictures.filter { chosen.contains($0.file) }
        let visibleMarks = Set(visible.flatMap { $0.frame.moments.map(\.id) })
        let missingMarks = transcript.events.contains { event in
            if case let .mark(number, _, _) = event.kind { return !visibleMarks.contains(.mark(number)) }
            return false
        }
        var byLine: [LineID: String] = [:]
        for picture in visible {
            for moment in picture.frame.moments { byLine[moment.id] = picture.label }
        }

        // Match a phrase to what the user drew or demonstrated while saying it.
        // Look a little either side because people often point just before speaking.
        let cues = visible.filter { $0.marked || $0.frame.motion != nil }.sorted { $0.frame.primary.lineTime < $1.frame.primary.lineTime }
        var steps: [Step] = [], first = 0, size = 0
        let transition = #"(?:first|second|third|next|finally|also|another (?:thing|issue)|one more thing)\b"#
        for (i, line) in transcript.speech.enumerated() {
            let words = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { continue }
            size += words.utf8.count
            if size > 6000 { break }
            while first < cues.count, cues[first].frame.primary.lineTime < line.start - 1 { first += 1 }
            var labels = cues[first...].prefix { $0.frame.primary.lineTime <= line.end + 1 }.map(\.label)
            if labels.isEmpty, let label = byLine[.say(i)] { labels = [label] }
            // One speech segment can contain several requests with the same visual context.
            let parts = words.swapping(#"([.!?])\s+(?="# + transition + ")", with: "$1\n")
            for part in parts.components(separatedBy: .newlines) where !part.isEmpty {
                let startsStep = part.range(of: "^" + transition, options: [.regularExpression, .caseInsensitive]) != nil
                if let last = steps.last, !startsStep, line.start - last.end < 2,
                   labels.isEmpty || last.labels.isEmpty || labels.contains(where: last.labels.contains) {
                    let j = steps.count - 1
                    steps[j].words.append(part)
                    steps[j].labels += labels.filter { !last.labels.contains($0) }
                    steps[j].end = line.end
                } else {
                    steps.append(Step(words: [part], labels: labels, end: line.end))
                }
            }
        }
        let tooLong = size > 6000 || steps.count > 30
        needsTimeline = tooLong || (smart && missingMarks)
        var lines: [String] = []
        if tooLong {
            lines.append("Read my full feedback in the timestamped transcript and match it to the numbered pictures.")
        } else if steps.isEmpty {
            if let reason = transcript.transcriptionNote { lines.append("No transcript (\(reason)).") }
            lines.append(visible.contains(where: \.marked) ? "See the red marks in the pictures." : "See the recorded screen changes.")
        } else {
            for (i, step) in steps.enumerated() {
                let original = VoiceNote.join(step.words)
                let clean = WritingStyle().tidy(original)
                let spoken = clean.isEmpty ? original : clean
                let number = smart && steps.count > 1 ? "\(i + 1). " : ""
                let refs = smart && (steps.count > 1 || visible.count > 1) && !step.labels.isEmpty
                    ? " (\(step.labels.joined(separator: ", ")))" : ""
                lines.append(number + spoken + refs)
            }
        }
        if smart && !tooLong {
            let linked = Set(steps.flatMap(\.labels))
            for event in transcript.events {
                guard case let .mark(number, bounds, _) = event.kind, let label = byLine[.mark(number)],
                      !linked.contains(label) else { continue }
                let location = event.shape?.tip ?? CGPoint(x: bounds.midX, y: bounds.midY)
                let shape = event.shape?.kind.rawValue ?? "mark"
                lines.append("\(label) · \(shape.capitalized) \(number), \(Output.region(location))")
            }
            let changes = visible.filter { $0.frame.motion != nil }
            if !changes.isEmpty { lines.append("Screen changes: " + changes.map { "\($0.label) at \(Output.stamp($0.frame.primary.lineTime))" }.joined(separator: ", ")) }
            if missingMarks { lines.append("See the full timeline for the remaining marks.") }
        }
        text = smart ? lines.joined(separator: "\n") : VoiceNote.join(lines)
    }
}
