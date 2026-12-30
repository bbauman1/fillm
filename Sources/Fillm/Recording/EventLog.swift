import CoreGraphics
import Foundation

/// Everything a recording's output is made from besides the video itself. Saved next to
/// the video, so that the transcript and frames can be made again later.
struct EventLog: Codable {
    struct Mark: Codable {
        let number: Int, start: TimeInterval, end: TimeInterval, bounds: CGRect
        var shape: MarkShape? = nil
    }
    struct Click: Codable { let time: TimeInterval, x: CGFloat, y: CGFloat }
    struct Cursor: Codable { let time: TimeInterval, x: CGFloat, y: CGFloat }
    struct Speech: Codable { let start: TimeInterval, end: TimeInterval, text: String }
    struct Moved: Codable {
        let before: TimeInterval, changes: [TimeInterval], settled: TimeInterval, bounds: CGRect
        /// When the click that set it off happened.
        let click: TimeInterval?
        let hover: Bool?
    }

    var duration: TimeInterval
    var size: CGSize
    var fps: Int
    var recordedAt: Date
    var inkFade: TimeInterval
    var transcriptionNote: String?
    var speechNote: String?
    var marks: [Mark]
    var clicks: [Click]
    var inkCleared: [TimeInterval]
    var cursor: [Cursor]
    var speech: [Speech]
    var motions: [Moved]
    var fronts: [FrontWindow]?
    var pauses: [Pause]?
    var part: String?

    init(_ t: Transcript, motions: [Motion], inkFade: TimeInterval) {
        duration = t.duration
        size = t.size
        fps = t.fps
        recordedAt = t.recordedAt
        transcriptionNote = t.transcriptionNote
        speechNote = t.speechNote
        fronts = t.fronts.isEmpty ? nil : t.fronts
        pauses = t.pauses.isEmpty ? nil : t.pauses
        part = t.part
        self.inkFade = inkFade
        marks = []; clicks = []; inkCleared = []
        for e in t.events {
            switch e.kind {
            case let .mark(number, bounds, end): marks.append(Mark(number: number, start: e.time, end: end, bounds: bounds, shape: e.shape))
            case let .click(p, _): clicks.append(Click(time: e.time, x: p.x, y: p.y))
            case .clearInk: inkCleared.append(e.time)
            }
        }
        cursor = t.cursorSamples.map { Cursor(time: $0.0, x: $0.1.x, y: $0.1.y) }
        speech = t.speech.map { Speech(start: $0.start, end: $0.end, text: $0.text) }
        self.motions = motions.map { m in
            Moved(before: m.before, changes: m.changes, settled: m.settled, bounds: m.bounds, click: m.click.map { t.events[$0].time }, hover: m.isHover ? true : nil)
        }
    }

    /// The transcript and motions as they were before packaging.
    func restored() -> (transcript: Transcript, motions: [Motion]) {
        var events = marks.map { TimelineEvent(time: $0.start, kind: .mark(number: $0.number, bounds: $0.bounds, end: $0.end), shape: $0.shape) }
        events += clicks.map { TimelineEvent(time: $0.time, kind: .click(CGPoint(x: $0.x, y: $0.y))) }
        events += inkCleared.map { TimelineEvent(time: $0, kind: .clearInk) }
        events.sort { $0.time < $1.time }
        var clicksByTime: [TimeInterval: Int] = [:]
        for (i, event) in events.enumerated() {
            if case .click = event.kind, clicksByTime[event.time] == nil { clicksByTime[event.time] = i }
        }
        let motions = motions.map { m -> Motion in
            var motion = Motion(before: m.before, changes: m.changes, settled: m.settled, bounds: m.bounds,
                                click: m.click.flatMap { clicksByTime[$0] })
            motion.isHover = m.hover ?? false
            return motion
        }
        var transcript = Transcript(duration: duration, size: size, fps: fps, recordedAt: recordedAt,
                                    speech: speech.map { SpeechSegment(start: $0.start, end: $0.end, text: $0.text) },
                                    events: events, cursorSamples: cursor.map { ($0.time, CGPoint(x: $0.x, y: $0.y)) },
                                    transcriptionNote: transcriptionNote,
                                    speechNote: speechNote)
        (transcript.fronts, transcript.pauses, transcript.part) = (fronts ?? [], pauses ?? [], part)
        return (transcript, motions)
    }

    func savePartial(in folder: URL, stem: String) {
        // Keep incomplete recordings out of Paste Last and the finished recordings menu.
        write(to: folder.appendingPathComponent("\(stem)-recovery.json"))
        let lines = restored().transcript.lines(refs: [:]).map(\.text)
        let text = (["Recording stopped early. The video may be incomplete."] + lines).joined(separator: "\n")
        try? text.write(to: folder.appendingPathComponent("\(stem)-recovery.txt"), atomically: true, encoding: .utf8)
    }

    @discardableResult
    func write(to url: URL) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        do {
            try encoder.encode(self).write(to: url, options: .atomic)
            return true
        } catch {
            NSLog("Fillm: could not save events: \(error)")
            return false
        }
    }

    static func read(from url: URL) throws -> EventLog {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(EventLog.self, from: Data(contentsOf: url))
    }
}
