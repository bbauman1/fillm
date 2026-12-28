import Foundation

/// Finds where to cut speech: in pauses, or after a while at the quietest spot.
struct SpeechCutter {
    /// A tenth of a second, at `SpeechSound.rate`.
    static let frame = 1600
    /// Shorter pieces have more mistakes, and longer ones leave more to do at the end.
    private let shortest = 60, longest = 250
    /// How loud each frame was, in dB.
    private var levels: [Float] = []
    /// How loud you were in the last piece.
    private var voice: Float?
    /// How loud it was between the words.
    private var floor: Float = -100

    /// The level that a tenth of the frames are above.
    private var loud: Float { levels.sorted()[min(levels.count - 1, levels.count * 9 / 10)] }

    var level: Float { levels.last ?? -100 }
    var pauseLevel: Float { loud - 12 }
    var quiet: Int { levels.isEmpty ? 0 : levels.reversed().prefix { [pauseLevel] in $0 < pauseLevel }.count }
    var sound: (voice: Float, floor: Float) { (loud, levels.sorted()[levels.count / 20]) }

    mutating func cut(_ frames: Int, _ sound: (voice: Float, floor: Float)) {
        (voice, floor) = sound
        levels.removeFirst(min(frames, levels.count))
    }

    var restIsSpoken: Bool {
        guard levels.count >= 2, loud > -50 else { return false }
        // A bit of noise after the last word would become a word.
        if levels.count < 10, let voice { return loud > max(voice - 10, floor + 6) }
        return true
    }

    mutating func restart() { levels = [] }

    /// Returns how many frames to take, if it's time to.
    mutating func feed(_ samples: ArraySlice<Float>) -> (frames: Int, spoken: Bool)? {
        levels.append(10 * log10(max(1e-9, samples.reduce(0) { $0 + $1 * $1 } / Float(max(1, samples.count)))))
        let n = levels.count
        guard n >= shortest else { return nil }
        let cut: Int
        if levels.suffix(5).max()! < pauseLevel {
            cut = n - 2
        } else if n >= longest {
            let quiet = { [levels] (i: Int) in levels[i...(i + 2)].reduce(0, +) }
            cut = ((n - 80)..<(n - 3)).min { quiet($0) < quiet($1) }! + 1
        } else { return nil }
        let spoken = restIsSpoken
        if spoken { (voice, floor) = sound }
        levels.removeFirst(cut)
        return (cut, spoken)
    }
}

/// Splits text into readable lines with times: at the ends of sentences, at pauses longer than 0.8 s,
/// or when a line gets long. Takes the text as it is, as not every language has spaces.
func speechLines(_ text: String, _ words: [SpokenWord], from offset: TimeInterval, seconds: Double) -> [SpeechSegment] {
    var out: [SpeechSegment] = []
    /// Where the line starts in the text, and its times.
    var line: (from: String.Index, start: TimeInterval, end: TimeInterval)?
    var place = text.startIndex
    func close(at end: String.Index) {
        guard let l = line else { return }
        let t = text[l.from..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { out.append(SpeechSegment(start: offset + l.start, end: offset + l.end, text: t)) }
        line = nil
    }
    for w in words {
        guard !w.text.isEmpty, let found = text.range(of: w.text, range: place..<text.endIndex) else { continue }
        if let l = line {
            let t = text[l.from..<found.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            // Marks that Chinese and Japanese end a sentence with have no space after them.
            let ended = t.last.map { "。？！".contains($0) || (".?!…".contains($0) && text[found.lowerBound...].startIndex > l.from && text[text.index(before: found.lowerBound)].isWhitespace) } ?? false
            let wide = t.unicodeScalars.contains { (0x2E80...0xD7FF).contains($0.value) }
            if ended || w.start - l.end > 0.8 || t.count >= (wide ? 45 : 110) { close(at: found.lowerBound) }
        }
        if line == nil { line = (out.isEmpty ? text.startIndex : found.lowerBound, w.start, w.end) }
        line!.end = max(line!.end, w.end)
        place = found.upperBound
    }
    // Without any times, it's one line.
    if line == nil, out.isEmpty { line = (text.startIndex, 0, seconds) }
    close(at: text.endIndex)
    return out
}
