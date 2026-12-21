import AppKit
import AVFoundation
import FluidAudio
import NaturalLanguage
import Speech

/// Transcribes with Cohere's model while recording: it cuts what you say at pauses and works
/// on each piece at once, so only the last one is left when you stop. It detects the language
/// by itself. What it can't do is handed to Apple's model.
final class CohereBackend: TranscriberBackend {
    private struct Piece {
        let start: TimeInterval
        let samples: [Float]
        var seconds: Double { Double(samples.count) / SpeechCutter.rate }
    }
    private struct Result {
        var lines: [SpeechSegment] = []
        /// Like "es". Only known by looking at the text, as the model doesn't say.
        var language: String?
        /// Apple's model did it.
        var apple = false
        var doubtful = false
        var lost = false
    }
    private struct Loaded { let pipeline: CoherePipeline, models: CoherePipeline.LoadedModels }

    private let converter = AudioConverterBox(outputFormat: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: SpeechCutter.rate, channels: 1, interleaved: false)!)
    private let lock = NSLock()
    /// What isn't cut yet, and when that began.
    private var samples: [Float] = [], start: TimeInterval?
    /// Where in `samples` the cutter is.
    private var seen = 0
    private var cutter = SpeechCutter()
    private var model: Swift.Result<Loaded, Error>?
    /// One piece after the other.
    private var last: Task<[Result], Never>?
    private var gaveUp = false
    private(set) var note: String?

    static func loadModels() async throws -> (CoherePipeline, CoherePipeline.LoadedModels) {
        let folder = CohereFiles.folder
        let models = try await CoherePipeline.loadModels(encoderDir: folder, decoderDir: folder, vocabDir: folder, model: .transcribe2Nano)
        let pipeline = CoherePipeline()
        // The first run takes longer, so don't let that be what you said.
        let hum = (0..<Int(SpeechCutter.rate * 2)).map { 0.05 * sin(Float($0) * 0.09) }
        _ = try await pipeline.transcribeLong(audio: hum, models: models, language: .english, transcriptMode: .verbatim)
        return (pipeline, models)
    }

    /// Doesn't wait for the model, as pieces can.
    func prepare() async throws {
        Task.detached(priority: .userInitiated) { [weak self] in
            var result: Swift.Result<Loaded, Error>
            do {
                let (pipeline, models) = try await Self.loadModels()
                result = .success(Loaded(pipeline: pipeline, models: models))
            } catch { result = .failure(error) }
            self?.lock.withLock { self?.model = result }
        }
    }

    /// Waits for it, unless `finish` doesn't want to wait any longer.
    private func loaded() async throws -> Loaded {
        while true {
            let (model, gaveUp) = lock.withLock { (self.model, self.gaveUp) }
            if let model { return try model.get() }
            if gaveUp { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    func append(_ buffer: AVAudioPCMBuffer, at time: TimeInterval) {
        guard let converted = converter.convert(buffer), let data = converted.floatChannelData?[0] else { return }
        lock.withLock {
            let end = start.map { $0 + Double(samples.count) / SpeechCutter.rate }
            // Sound was missing for a moment, so count from here again.
            if let end, abs(time - end) > 0.3 { cutRest() }
            if start == nil { start = time }
            samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(converted.frameLength)))
            while samples.count - seen >= SpeechCutter.frame {
                let frame = samples[seen..<(seen + SpeechCutter.frame)]
                seen += SpeechCutter.frame
                if let cut = cutter.feed(frame) { take(cut.frames * SpeechCutter.frame, spoken: cut.spoken) }
            }
        }
    }

    /// The first `count` samples are a piece. Only while locked.
    private func take(_ count: Int, spoken: Bool) {
        guard let began = start else { return }
        if spoken { work(on: Piece(start: began, samples: Array(samples[..<count]))) }
        samples.removeFirst(count)
        seen -= count
        start = began + Double(count) / SpeechCutter.rate
    }

    private func cutRest() {
        take(samples.count, spoken: cutter.restIsSpoken)
        samples = []
        seen = 0
        start = nil
        cutter.restart()
    }

    private func work(on piece: Piece) {
        let before = last
        last = Task.detached(priority: .userInitiated) { [weak self] in
            var results = await before?.value ?? []
            guard let self else { return results }
            results.append(await self.transcribe(piece, after: results.last))
            return results
        }
    }

    private func transcribe(_ piece: Piece, after previous: Result?) async -> Result {
        do {
            let loaded = try await loaded()
            // It can't tell the language of a word or two, so then it's the one before.
            let known = piece.seconds < 4 ? previous.flatMap { $0.apple || $0.doubtful ? nil : $0.language }.flatMap(CohereAsrConfig.Language.init(rawValue:)) : nil
            let x = try await loaded.pipeline.transcribeLong(audio: piece.samples, models: loaded.models, language: known, transcriptMode: .verbatim,
                                                             chunking: .pauseAligned(maxSeconds: 30))
            let text = x.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { return Result(language: previous?.language) }
            var result = Result(lines: speechLines(text, (x.wordTimings ?? []).map { ($0.word, $0.startTime, $0.endTime) }, from: piece.start, seconds: piece.seconds))
            result.language = known?.rawValue ?? Self.language(of: text)
            // Other languages come out as nonsense that looks like one of its own.
            let sense = await Self.makesSense(text, in: result.language ?? "")
            if let other = SpeechLanguage.beyondCohere, sense == false || !Self.expected.contains(result.language ?? ""),
               let lines = try? await appleLines(piece, other), !lines.isEmpty {
                return Result(lines: lines, language: other.language.languageCode?.identifier, apple: true)
            }
            result.doubtful = !(sense ?? (Self.expected.contains(result.language ?? "") || piece.seconds < 4))
            return result
        } catch {
            speechLog.error("a piece of speech failed: \(String(describing: error), privacy: .public)")
            let locale = SpeechLanguage.wanted
            guard let lines = try? await appleLines(piece, locale) else { return Result(lost: true) }
            return Result(lines: lines, language: locale.language.languageCode?.identifier, apple: true)
        }
    }

    /// With Apple's model, if it's there already.
    private func appleLines(_ piece: Piece, _ locale: Locale) async throws -> [SpeechSegment] {
        let backend: TranscriberBackend
        if #available(macOS 26, *) { backend = AnalyzerBackend(locale: locale) } else { backend = SFBackend(locale: locale) }
        try await backend.prepare()
        if let buffer = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: AVAudioFrameCount(piece.samples.count)) {
            buffer.frameLength = buffer.frameCapacity
            piece.samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: $0.count) }
            backend.append(buffer, at: piece.start)
        }
        return await backend.finish()
    }

    func finish() async -> [SpeechSegment] {
        let last = lock.withLock { cutRest(); return self.last }
        // Usually long done. The first time after an update of macOS or Fillm it can take half a minute,
        // and giving up would lose what was said.
        for _ in 0..<1200 where last != nil && lock.withLock({ model == nil }) { try? await Task.sleep(for: .milliseconds(50)) }
        lock.withLock { gaveUp = true }
        let results = await last?.value ?? []
        note = Self.note(results)
        return results.flatMap(\.lines)
    }

    // MARK: Languages

    /// What this Mac is set to, and English, as that's in every app.
    private static let expected = Set(Locale.preferredLanguages.compactMap { Locale(identifier: $0).language.languageCode?.identifier } + [code(SpeechLanguage.wanted), "en"])
    private static func code(_ locale: Locale) -> String { locale.language.languageCode?.identifier ?? "en" }

    private static func language(of text: String) -> String? {
        let r = NLLanguageRecognizer()
        r.languageConstraints = [.arabic, .german, .greek, .english, .spanish, .french, .italian, .japanese, .korean, .dutch, .polish, .portuguese, .vietnamese,
                                 .simplifiedChinese, .traditionalChinese]
        r.processString(text)
        return r.dominantLanguage.map { String($0.rawValue.prefix(2)) }
    }

    /// Whether the text really is in that language, or nil if there's no telling. In a language that
    /// the model doesn't know, it writes what sounds similar in another one.
    static func makesSense(_ text: String, in language: String) async -> Bool? {
        // Turkish and Hebrew become long Japanese words that don't exist.
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        let katakana = letters.filter { (0x30A0...0x30FF).contains($0.value) }.count
        if katakana > 20, Double(katakana) > 0.8 * Double(letters.count) { return false }
        // Nothing else is written in these letters.
        if ["zh", "ja", "ko", "el"].contains(language) { return true }
        guard text.split(whereSeparator: \.isWhitespace).count >= 5 else { return nil }
        let r = NLLanguageRecognizer()
        r.processString(text)
        if let top = r.dominantLanguage.map({ String($0.rawValue.prefix(2)) }), !CohereModel.languages.contains(top) { return false }
        // Thai becomes Vietnamese syllables that all exist.
        if language == "vi" { return nil }
        // English has too many names and terms to be looked up.
        return language == "en" ? true : await misspelled(text, in: language).map { $0 < 0.2 }
    }

    /// The share of words that aren't in the dictionary, if this Mac has one.
    @MainActor
    private static func misspelled(_ text: String, in language: String) -> Double? {
        let checker = NSSpellChecker.shared
        let isWrong = { (word: String, dictionary: String) in
            checker.checkSpelling(of: word, startingAt: 0, language: dictionary, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location != NSNotFound
        }
        // Some are listed but accept anything.
        guard let dictionary = checker.availableLanguages.first(where: { $0.hasPrefix(language) }), isWrong("qzxvwjkrt", dictionary) else { return nil }
        let words = text.components(separatedBy: CharacterSet.letters.inverted.subtracting(CharacterSet(charactersIn: "'’"))).filter { !$0.isEmpty }
        return Double(words.filter { isWrong($0, dictionary) }.count) / Double(max(1, words.count))
    }

    /// Only what isn't as usual, as the one who spoke would say it.
    private static func note(_ results: [Result]) -> String? {
        var notes: [String] = []
        let spoken = results.filter { !$0.lines.isEmpty }
        var languages: [String] = []
        for r in spoken where !r.doubtful { if let l = r.language, !languages.contains(l) { languages.append(l) } }
        let name = { (code: String) in Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code }
        if !languages.isEmpty, languages != [code(SpeechLanguage.wanted)] { notes.append("I spoke \(ListFormatter.localizedString(byJoining: languages.map(name))).") }
        if spoken.contains(where: \.apple) {
            notes.append("\(spoken.allSatisfy(\.apple) ? "This" : "Some of this") was transcribed with Apple's speech model.")
        }
        if spoken.contains(where: \.doubtful) {
            let came = Set(spoken.filter(\.doubtful).compactMap(\.language)).sorted().map(name)
            notes.append("\(spoken.allSatisfy(\.doubtful) ? "What I said" : "Some of what I said")\(came.isEmpty ? "" : " came out as \(ListFormatter.localizedString(byJoining: came)) and") may be wrong, as the transcriber doesn't know every language. If it makes no sense, ignore those words and go by the pictures, marks and clicks.")
        }
        if results.contains(where: \.lost) { notes.append("Some of what I said couldn't be transcribed and is missing.") }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }
}

/// Finds where to cut speech: in pauses, or after a while at the quietest spot.
struct SpeechCutter {
    static let rate = 16_000.0
    /// A tenth of a second.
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
        if levels.suffix(5).max()! < loud - 12 {
            cut = n - 2
        } else if n >= longest {
            let quiet = { [levels] (i: Int) in levels[i...(i + 2)].reduce(0, +) }
            cut = ((n - 80)..<(n - 3)).min { quiet($0) < quiet($1) }! + 1
        } else { return nil }
        let spoken = restIsSpoken
        if spoken {
            voice = loud
            floor = levels.sorted()[n / 20]
        }
        levels.removeFirst(cut)
        return (cut, spoken)
    }
}

/// Splits text into readable lines with times: at the ends of sentences, at pauses longer than 0.8 s,
/// or when a line gets long. Takes the text as it is, as not every language has spaces.
func speechLines(_ text: String, _ words: [(text: String, start: TimeInterval, end: TimeInterval)], from offset: TimeInterval, seconds: Double) -> [SpeechSegment] {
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
