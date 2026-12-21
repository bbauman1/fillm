import AVFoundation
import CoreMedia
import os
import Speech
import Synchronization

/// macOS doesn't have its speech model for this language. Fillm never downloads it.
struct AppleModelMissing: Error {
    private static let isPretended = Mutex(UserDefaults.standard.bool(forKey: "appleModelMissing"))

    /// Checks act as if it's missing, without removing it: `-appleModelMissing YES`
    static var pretended: Bool {
        get { isPretended.withLock { $0 } }
        set { isPretended.withLock { $0 = newValue } }
    }
}

/// Apple's model for this version of macOS.
func appleBackend(for locale: Locale) -> any TranscriberBackend {
    if #available(macOS 26.0, *) { AnalyzerBackend(locale: locale) } else { SFBackend(locale: locale) }
}

typealias SpokenWord = (text: String, start: TimeInterval, end: TimeInterval)

/// Groups word-level timings into readable lines: break on sentence ends,
/// pauses longer than 0.8s, or every ~18 words.
func groupWords(_ words: [SpokenWord]) -> [SpeechSegment] {
    var out: [SpeechSegment] = []
    var cur: SpeechSegment?
    var count = 0
    for w in words {
        let t = w.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { continue }
        if var c = cur {
            if w.start - c.end > 0.8 || count >= 18 {
                out.append(c)
                cur = SpeechSegment(start: w.start, end: w.end, text: t)
                count = 1
            } else {
                c.text += " " + t
                c.end = w.end
                cur = c
                count += 1
            }
        } else {
            cur = SpeechSegment(start: w.start, end: w.end, text: t)
            count = 1
        }
        if let last = t.last, ".?!".contains(last), let c = cur {
            out.append(c)
            cur = nil
            count = 0
        }
    }
    if let c = cur { out.append(c) }
    return out
}

// MARK: - macOS 26: SpeechAnalyzer

@available(macOS 26.0, *)
final class AnalyzerBackend: TranscriberBackend {
    private struct State {
        var analyzer: SpeechAnalyzer?
        var input: AsyncStream<AnalyzerInput>.Continuation?
        var converter: AudioConverterBox?
        var results: Task<[SpeechSegment], Never>?
        var sentFirst = false
    }

    private let locale: Locale
    private let state = Mutex(State())

    /// It fails if macOS doesn't have the model for that language.
    init(locale: Locale = SpeechLanguage.wanted) { self.locale = locale }

    /// Apple has a newer model for some languages, and the one of Dictation for more.
    enum Module {
        case transcriber(SpeechTranscriber), dictation(DictationTranscriber)

        /// The first of them that's on this Mac. Only looks, and never asks macOS to get one.
        init(for locale: Locale) async throws {
            var all: [Module] = []
            if let l = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
                all.append(.transcriber(SpeechTranscriber(locale: l, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])))
            }
            if let l = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
                all.append(.dictation(DictationTranscriber(locale: l, contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [], attributeOptions: [.audioTimeRange])))
            }
            if all.isEmpty { throw SpeechLanguage.NotSupported(language: SpeechLanguage.name(of: locale)) }
            for m in all where !AppleModelMissing.pretended {
                if await AssetInventory.status(forModules: [m.module]) == .installed { self = m; return }
            }
            throw AppleModelMissing()
        }

        var module: any SpeechModule {
            switch self {
            case .transcriber(let t): return t
            case .dictation(let t): return t
            }
        }

        func segments() async throws -> [SpeechSegment] {
            var out: [SpeechSegment] = []
            switch self {
            case .transcriber(let t): for try await r in t.results where r.isFinal { out += AnalyzerBackend.segments(r.text, r.range) }
            case .dictation(let t): for try await r in t.results where r.isFinal { out += AnalyzerBackend.segments(r.text, r.range) }
            }
            return out
        }
    }

    func prepare() async throws {
        let module = try await Module(for: locale), transcriber = module.module
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw RecorderError.writer("No audio format available for transcription.")
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        let results = Task {
            do { return try await module.segments() } catch {
                NSLog("Fillm: transcriber results error: \(error)")
                return []
            }
        }
        state.withLock {
            $0.converter = AudioConverterBox(outputFormat: format)
            $0.input = input
            $0.analyzer = analyzer
            $0.results = results
        }
        try await analyzer.start(inputSequence: stream)
    }

    private static func segments(_ all: AttributedString, _ range: CMTimeRange) -> [SpeechSegment] {
        var words: [SpokenWord] = []
        for run in all.runs {
            let text = String(all[run.range].characters)
            if let range = run.audioTimeRange {
                words.append((text, range.start.seconds, range.end.seconds))
            }
        }
        if words.isEmpty {
            let text = String(all.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { return [] }
            return [SpeechSegment(start: range.start.seconds, end: range.end.seconds, text: text)]
        }
        return groupWords(words)
    }

    func append(_ buffer: AVAudioPCMBuffer, at time: TimeInterval) {
        state.withLock { s in
            guard let input = s.input, let converted = s.converter?.convert(buffer) else { return }
            if !s.sentFirst {
                s.sentFirst = true
                // Anchor the analyzer's timeline to the video timeline.
                input.yield(AnalyzerInput(buffer: converted, bufferStartTime: CMTime(seconds: time, preferredTimescale: 48_000)))
            } else {
                input.yield(AnalyzerInput(buffer: converted))
            }
        }
    }

    func finish() async -> [SpeechSegment] {
        let s = state.withLock { ($0.input, $0.analyzer, $0.results, $0.sentFirst) }
        let (input, analyzer, results, sentFirst) = s
        input?.finish()
        // With no audio at all, `results` never ends, so don't wait for it.
        guard sentFirst else {
            results?.cancel()
            await analyzer?.cancelAndFinishNow()
            return []
        }
        do {
            try await analyzer?.finalizeAndFinishThroughEndOfInput()
        } catch {
            NSLog("Fillm: finalize error: \(error)")
        }
        return await results?.value ?? []
    }
}

// MARK: - macOS 15: SFSpeechRecognizer

final class SFBackend: TranscriberBackend {
    private struct State {
        var recognizer: SFSpeechRecognizer?
        var request: SFSpeechAudioBufferRecognitionRequest?
        var task: SFSpeechRecognitionTask?
        var offset: TimeInterval?
        var seconds = 0.0
        var finalWords: [SpokenWord] = []
        var finished: CheckedContinuation<Void, Never>?
        var done = false
    }

    private let locale: Locale
    /// Unchecked, as Apple's recognizer and request aren't marked as safe to hand between
    /// threads. They're only ever reached through this lock.
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    init(locale: Locale = SpeechLanguage.wanted) { self.locale = locale }

    /// A recognizer that works without Apple's servers: for this locale, or else for another
    /// region with the same language.
    static func onDeviceRecognizer(for locale: Locale) -> SFSpeechRecognizer? {
        if AppleModelMissing.pretended { return nil }
        let all = SFSpeechRecognizer.supportedLocales(), language = locale.language.languageCode
        let same = all.filter { $0.language.languageCode == language }.sorted { $0.identifier < $1.identifier }
        return ([locale] + same).lazy.compactMap { SFSpeechRecognizer(locale: $0) }.first { $0.supportsOnDeviceRecognition }
    }

    /// Some languages only need a download from macOS. The others don't work on any Mac.
    static func notOnDevice(_ locale: Locale) -> SpeechLanguage.NotSupported {
        .init(language: SpeechLanguage.name(of: locale),
              canBeAdded: SFSpeechRecognizer.supportedLocales().contains { $0.language.languageCode == locale.language.languageCode })
    }

    func prepare() async throws {
        guard let recognizer = Self.onDeviceRecognizer(for: locale) else { throw Self.notOnDevice(locale) }
        let status = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
        }
        guard status == .authorized else { throw RecorderError.writer("Speech recognition is turned off for Fillm in System Settings.") }
        guard recognizer.isAvailable else { throw RecorderError.writer("Speech recognition is not available.") }
        let request = SFSpeechAudioBufferRecognitionRequest()
        // Always. Otherwise the audio would go to Apple's servers.
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .dictation
        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let result, result.isFinal {
                let segments = result.bestTranscription.segments.map { (text: $0.substring, at: $0.timestamp, lasts: $0.duration) }
                state.withLockUnchecked { s in
                    let base = s.offset ?? 0
                    s.finalWords += segments.map { (text: $0.text, start: base + $0.at, end: base + $0.at + $0.lasts) }
                }
            }
            if error != nil || (result?.isFinal ?? false) { markDone() }
        }
        state.withLockUnchecked {
            $0.recognizer = recognizer
            $0.request = request
            $0.task = task
        }
    }

    private func markDone() {
        let waiting = state.withLockUnchecked { s -> CheckedContinuation<Void, Never>? in
            s.done = true
            defer { s.finished = nil }
            return s.finished
        }
        waiting?.resume()
    }

    func append(_ buffer: AVAudioPCMBuffer, at time: TimeInterval) {
        let request = state.withLockUnchecked { s -> SFSpeechAudioBufferRecognitionRequest? in
            if s.offset == nil { s.offset = time }
            s.seconds = time - (s.offset ?? time)
            return s.request
        }
        request?.append(buffer)
    }

    func finish() async -> [SpeechSegment] {
        let seconds = endAudio()
        // It doesn't always say that it's done.
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8 + seconds / 20))
            if !Task.isCancelled { self?.markDone() }
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let isDone = state.withLockUnchecked { s in
                if !s.done { s.finished = cont }
                return s.done
            }
            if isDone { cont.resume() }
        }
        timeout.cancel()
        return groupWords(state.withLockUnchecked { $0.finalWords })
    }

    /// Returns how many seconds of sound there were.
    private func endAudio() -> Double {
        let (request, seconds) = state.withLockUnchecked { ($0.request, $0.seconds) }
        request?.endAudio()
        return seconds
    }
}
