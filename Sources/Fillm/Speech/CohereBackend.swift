import AppKit
import AVFoundation
import FluidAudio
import NaturalLanguage
import os
import Speech
import Synchronization

/// Transcribes with Cohere's model while recording: it cuts what you say at pauses and works
/// on each piece at once, so only the last one is left when you stop. It detects the language
/// by itself. What it can't do is handed to Apple's model.
final class CohereBackend: TranscriberBackend {
    private struct Piece: Sendable {
        let start: TimeInterval
        let samples: [Float]
        var seconds: Double { Double(samples.count) / SpeechSound.rate }
    }
    private struct Result: Sendable {
        var lines: [SpeechSegment] = []
        /// Like "es". Only known by looking at the text, as the model doesn't say.
        var language: String?
        /// Apple's model did it.
        var apple = false
        var doubtful = false
        var lost = false
    }
    private struct Loaded: Sendable { let pipeline: CoherePipeline, models: CoherePipeline.LoadedModels }
    private struct Early {
        let count: Int
        let limit: Float
        let task: Task<Result, Never>
    }

    private struct State {
        var converter = AudioConverterBox(outputFormat: SpeechSound.format)
        /// What isn't cut yet, and when that began.
        var samples: [Float] = [], start: TimeInterval?
        /// Where in `samples` the cutter is.
        var seen = 0
        var cutter = SpeechCutter()
        var model: Swift.Result<Loaded, any Error>?
        /// One piece after the other.
        var last: Task<Void, Never>?
        var results: [Result] = []
        var gaveUp = false
        var note: String?
        var early: Early?
        var busy = 0
        var slow = false
    }

    private let state = Mutex(State())
    private let draft: VoiceDraft?

    init(draft: VoiceDraft? = nil) { self.draft = draft }

    var snapshot: [SpeechSegment] { state.withLock { $0.results }.flatMap(\.lines) }

    func pause() { state.withLock { cutRest(&$0) } }

    private static let guessing = Mutex(true)

    static var guesses: Bool {
        get { guessing.withLock { $0 } }
        set { guessing.withLock { $0 = newValue } }
    }

    var note: String? { state.withLock { $0.note } }

    @concurrent
    static func loadModels() async throws -> (CoherePipeline, CoherePipeline.LoadedModels) {
        let folder = CohereFiles.folder
        let models = try await CoherePipeline.loadModels(encoderDir: folder, decoderDir: folder, vocabDir: folder, model: .transcribe2Nano)
        let pipeline = CoherePipeline()
        // The first run takes longer, so don't let that be what you said.
        let hum = (0..<Int(SpeechSound.rate * 2)).map { 0.05 * sin(Float($0) * 0.09) }
        _ = try await pipeline.transcribeLong(audio: hum, models: models, language: .english, transcriptMode: .verbatim)
        return (pipeline, models)
    }

    /// Doesn't wait for the model, as pieces can.
    func prepare() async throws {
        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Swift.Result<Loaded, any Error>
            do {
                let (pipeline, models) = try await Self.loadModels()
                result = .success(Loaded(pipeline: pipeline, models: models))
            } catch { result = .failure(error) }
            self?.state.withLock { $0.model = result }
        }
    }

    /// Waits for it, unless `finish` doesn't want to wait any longer.
    private func loaded() async throws -> Loaded {
        while true {
            let (model, gaveUp) = state.withLock { ($0.model, $0.gaveUp) }
            if let model { return try model.get() }
            if gaveUp { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    func append(_ buffer: AVAudioPCMBuffer, at time: TimeInterval) {
        state.withLock { s in
            guard let converted = s.converter.convert(buffer), let data = converted.floatChannelData?[0] else { return }
            let end = s.start.map { $0 + Double(s.samples.count) / SpeechSound.rate }
            // Sound was missing for a moment, so count from here again.
            if let end, abs(time - end) > 0.3 { cutRest(&s) }
            if s.start == nil { s.start = time }
            s.samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(converted.frameLength)))
            while s.samples.count - s.seen >= SpeechCutter.frame {
                let frame = s.samples[s.seen..<(s.seen + SpeechCutter.frame)]
                s.seen += SpeechCutter.frame
                if let cut = s.cutter.feed(frame) { take(cut.frames * SpeechCutter.frame, spoken: cut.spoken, from: &s) } else { guess(&s) }
            }
        }
    }

    private func guess(_ s: inout State) {
        if let early = s.early {
            if s.cutter.level >= early.limit { s.early = nil }
            return
        }
        guard Self.guesses, !s.slow, s.busy == 0, s.model != nil, s.cutter.quiet >= 3, s.cutter.restIsSpoken, let began = s.start else { return }
        let piece = Piece(start: began, samples: Array(s.samples[..<s.seen])), last = s.last
        s.busy += 1
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            await last?.value
            guard let self else { return Result() }
            defer { state.withLock { $0.busy -= 1 } }
            let result = await transcribe(piece, after: state.withLock { $0.results.last })
            await draft?.receive(result.lines, confirmed: false)
            return result
        }
        // A superseded guess still owns the model until it returns.
        s.last = Task { _ = await task.value }
        s.early = Early(count: s.seen, limit: s.cutter.pauseLevel, task: task)
    }

    // A soft syllable can fall well below the relative pause threshold. Only
    // reuse the speculative transcript if the missing tail is below the speech floor.
    static func silent(_ tail: ArraySlice<Float>) -> Bool {
        for start in stride(from: tail.startIndex, to: tail.endIndex, by: SpeechCutter.frame) {
            let frame = tail[start..<min(start + SpeechCutter.frame, tail.endIndex)]
            if frame.reduce(Float.zero, { $0 + $1 * $1 }) > 0.00001 * Float(frame.count) { return false }
        }
        return true
    }

    /// The first `count` samples are a piece.
    private func take(_ count: Int, spoken: Bool, from s: inout State) {
        guard let began = s.start else { return }
        let before = s.last
        if let early = s.early, early.count <= count, Self.silent(s.samples[early.count..<count]) {
            s.last = Task.detached(priority: .userInitiated) { [weak self] in
                await before?.value
                await self?.commit(early.task.value)
            }
        } else if spoken || s.early != nil {
            let piece = Piece(start: began, samples: Array(s.samples[..<count]))
            s.busy += 1
            s.last = Task.detached(priority: .userInitiated) { [weak self] in
                await before?.value
                guard let self else { return }
                defer { state.withLock { $0.busy -= 1 } }
                let result = await transcribe(piece, after: state.withLock { $0.results.last })
                await commit(result)
            }
        }
        s.early = nil
        s.samples.removeFirst(count)
        s.seen -= count
        s.start = began + Double(count) / SpeechSound.rate
    }

    private func commit(_ result: Result) async {
        state.withLock { $0.results.append(result) }
        await draft?.receive(result.lines, confirmed: true)
    }

    private func cutRest(_ s: inout State) {
        take(s.samples.count, spoken: s.cutter.restIsSpoken, from: &s)
        s.samples = []
        s.seen = 0
        s.start = nil
        s.cutter.restart()
    }

    private func transcribe(_ piece: Piece, after previous: Result?) async -> Result {
        do {
            let loaded = try await loaded(), began = Date()
            defer { if Date().timeIntervalSince(began) > 1 { state.withLock { $0.slow = true } } }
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
        let backend = AnalyzerBackend(locale: locale)
        try await backend.prepare()
        if let buffer = SpeechSound(samples: piece.samples, at: piece.start).buffer { backend.append(buffer, at: piece.start) }
        return await backend.finish()
    }

    func finish() async -> [SpeechSegment] {
        let last = state.withLock { s in
            cutRest(&s)
            return s.last
        }
        // Usually long done. The first time after an update of macOS or Fillm it can take half a minute,
        // and giving up would lose what was said.
        for _ in 0..<1200 where last != nil && state.withLock({ $0.model == nil }) { try? await Task.sleep(for: .milliseconds(50)) }
        state.withLock { $0.gaveUp = true }
        await last?.value
        let results = state.withLock { $0.results }
        let note = Self.note(results)
        state.withLock { $0.note = note }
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
