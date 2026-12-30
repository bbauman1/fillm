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

// MARK: - SpeechAnalyzer

final class AnalyzerBackend: TranscriberBackend {
    private struct State {
        var analyzer: SpeechAnalyzer?
        var input: AsyncStream<AnalyzerInput>.Continuation?
        var converter: AudioConverterBox?
        var results: Task<[SpeechSegment], Never>?
        var confirmed: [SpeechSegment] = []
        var sentFirst = false
    }

    var snapshot: [SpeechSegment] { state.withLock { $0.confirmed } }
    private let locale: Locale
    private let draft: VoiceDraft?
    private let state = Mutex(State())

    /// It fails if macOS doesn't have the model for that language.
    init(locale: Locale = SpeechLanguage.wanted, draft: VoiceDraft? = nil) {
        self.locale = locale
        self.draft = draft
    }

    func confirm(_ lines: [SpeechSegment]) async {
        state.withLock { $0.confirmed += lines }
        await draft?.receive(lines, confirmed: true)
    }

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

        func segments(_ receive: ([SpeechSegment]) async -> Void) async throws {
            switch self {
            case .transcriber(let t): for try await r in t.results where r.isFinal { await receive(AnalyzerBackend.segments(r.text, r.range)) }
            case .dictation(let t): for try await r in t.results where r.isFinal { await receive(AnalyzerBackend.segments(r.text, r.range)) }
            }
        }
    }

    func prepare() async throws {
        let module = try await Module(for: locale), transcriber = module.module
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw RecorderError.writer("No audio format available for transcription.")
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        let results = Task { [weak self] in
            do {
                try await module.segments { lines in await self?.confirm(lines) }
            } catch {
                NSLog("Fillm: transcriber results error: \(error)")
            }
            return self?.snapshot ?? []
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
