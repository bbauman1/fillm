import AVFoundation
import CoreMedia
import os
import Speech

/// NSLog text shows up as "<private>" in the system log; this stays readable.
let speechLog = Logger(subsystem: "app.fillm.mac", category: "speech")

struct SpeechSegment {
    var start: TimeInterval
    var end: TimeInterval
    var text: String
}

/// Transcribes the microphone live, on device, while recording, so the
/// transcript is ready the moment recording stops.
/// Uses Cohere's model. While that's still being downloaded, it keeps the sound and
/// transcribes it afterwards. Apple's model is only the backup if there's no Cohere, and
/// only if macOS has it already.
final class LiveTranscriber {
    private var backend: TranscriberBackend?
    private let lock = NSLock()
    private var ready = false
    private var abandoned = false
    /// Nothing more will be said, so a model that failed won't be back in time.
    private var stopped = false
    private var skipped = false
    /// Small, as it can be many minutes.
    private let keeper = AudioConverterBox(outputFormat: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!)
    private var pending: [(AVAudioPCMBuffer, TimeInterval)] = []
    private(set) var failure: String?
    /// Whether whoever recorded had to wait for the model to be downloaded.
    private(set) var waited = false
    /// Anything unusual about the words, once it's finished: another language, or another model.
    var note: String? { backend?.note ?? backupNote }
    private var backupNote: String?

    /// True once the backend is running and all held audio has been replayed.
    var isReady: Bool { lock.withLock { ready } }

    /// Returns once there's a model to use, or none. Audio that arrives before
    /// this finishes is held and replayed.
    func prepare() async {
        do {
            guard let backend = try await choose() else { return }
            self.backend = backend
            // Replay in order; only go live once nothing is left in the queue.
            while let queued = nextQueued() {
                for (b, t) in queued { backend.append(b, at: t) }
            }
            // Nobody will call finish() after giving up, so shut down here.
            if lock.withLock({ abandoned }) { _ = await backend.finish() }
        } catch {
            NSLog("Fillm: transcription unavailable: \(error)")
            lock.withLock {
                failure = error.localizedDescription
                pending = []
            }
        }
    }

    /// Waits while Cohere's model is on its way. Nil after giving up.
    private func choose() async throws -> TranscriberBackend? {
        while true {
            let (abandoned, stopped) = lock.withLock { (self.abandoned, self.stopped) }
            if abandoned { return nil }
            switch await CohereModel.shared.state {
            case .ready:
                let cohere = CohereBackend()
                try await cohere.prepare()
                return cohere
            case .off: return try await apple("there is no speech model on this Mac")
            // It tries again by itself, so there's time until the recording stops.
            case .failed where stopped:
                let apple = try await apple("the speech model isn't ready")
                backupNote = "This was transcribed with Apple's speech model, as Fillm's own isn't there."
                return apple
            case .downloading, .preparing, .failed: try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// `missing` is what to say if macOS doesn't have it.
    private func apple(_ missing: String) async throws -> TranscriberBackend {
        let backend: TranscriberBackend
        if #available(macOS 26.0, *) { backend = AnalyzerBackend() } else { backend = SFBackend() }
        do { try await backend.prepare() } catch is AppleModelMissing { throw RecorderError.writer(missing) }
        return backend
    }

    /// Takes the held audio, or marks the transcriber ready and returns nil if there is none.
    private func nextQueued() -> [(AVAudioPCMBuffer, TimeInterval)]? {
        lock.withLock {
            if abandoned { return nil }
            if pending.isEmpty {
                ready = true
                return nil
            }
            let queued = pending
            pending = []
            return queued
        }
    }

    /// Waits until transcription is ready or has failed. After `timeout` seconds it
    /// gives up, drops held audio and returns false. The time that the model is still
    /// being downloaded only counts if there's no `onWait`, which is told when that begins and ends.
    func waitUntilReady(timeout: TimeInterval, onWait: (@MainActor (Bool) -> Void)? = nil) async -> Bool {
        var deadline = Date().addingTimeInterval(timeout), waiting = false
        lock.withLock { stopped = true }
        while Date() < deadline, !lock.withLock({ skipped }) {
            if lock.withLock({ ready || failure != nil }) { break }
            if let onWait, await CohereModel.shared.isOnItsWay {
                deadline = Date().addingTimeInterval(timeout)
                if !waiting { await onWait(true) }
                waiting = true
                waited = true
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        if waiting { await onWait?(false) }
        return lock.withLock {
            if !skipped, ready || failure != nil { return true }
            abandoned = true
            pending = []
            return false
        }
    }

    /// Don't wait for the model any longer. There will be no words.
    func skip() { lock.withLock { skipped = true } }

    /// There is nothing to transcribe.
    func giveUp() async { if await !waitUntilReady(timeout: 0) { return }; _ = await within(2) { await self.finish() } }

    func append(_ buffer: AVAudioPCMBuffer, at time: TimeInterval) {
        lock.lock()
        if !ready {
            if failure == nil, !abandoned, let small = keeper.convert(buffer) { pending.append((small, time)) }
            lock.unlock()
            return
        }
        lock.unlock()
        backend?.append(buffer, at: time)
    }

    func finish() async -> [SpeechSegment] {
        guard isReady else { return [] }
        return await backend?.finish() ?? []
    }
}

extension LiveTranscriber {
    /// What was said, or why that isn't known. Waits as long as the speech model is being
    /// downloaded, unless it's told to `skip`.
    func words(heard: Bool, length: TimeInterval, onWait: @escaping @MainActor (Bool) -> Void) async -> ([SpeechSegment], String?) {
        let now = Permissions.now
        if !heard {
            await giveUp()
            return ([], now.microphoneIsOff ? "the microphone was turned off for Fillm" : "no sound came from the microphone")
        }
        guard await waitUntilReady(timeout: 4, onWait: onWait) else {
            return ([], now.speech == .notDetermined && !waited ? "macOS was still asking whether Fillm may recognize speech"
                : "the speech model was still downloading")
        }
        // If the model only just loads, everything is still to do.
        guard let speech = await within(75 + length / 4, { await self.finish() }) else { return ([], "turning speech into text took too long") }
        // Better some words than none, if it was turned off halfway.
        return (speech, failure ?? (speech.isEmpty && now.microphoneIsOff ? "the microphone was turned off for Fillm" : nil))
    }
}

/// macOS doesn't have its speech model for this language. Fillm never downloads it.
struct AppleModelMissing: Error {
    /// Checks act as if it's missing, without removing it: `-appleModelMissing YES`
    nonisolated(unsafe) static var pretended = UserDefaults.standard.bool(forKey: "appleModelMissing")
}

protocol TranscriberBackend: AnyObject {
    func prepare() async throws
    func append(_ buffer: AVAudioPCMBuffer, at time: TimeInterval)
    func finish() async -> [SpeechSegment]
    var note: String? { get }
}

extension TranscriberBackend { var note: String? { nil } }

/// Converts mic buffers into the format a recognizer wants.
final class AudioConverterBox {
    let outputFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?

    init(outputFormat: AVAudioFormat) { self.outputFormat = outputFormat }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == outputFormat { return buffer }
        if converter == nil || inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: outputFormat)
            inputFormat = buffer.format
        }
        guard let converter else { return nil }
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        if status == .error || error != nil { return nil }
        return out
    }
}

/// Groups word-level timings into readable lines: break on sentence ends,
/// pauses longer than 0.8s, or every ~18 words.
func groupWords(_ words: [(text: String, start: TimeInterval, end: TimeInterval)]) -> [SpeechSegment] {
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
    private let locale: Locale
    private var analyzer: SpeechAnalyzer?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var converter: AudioConverterBox?
    private var resultsTask: Task<[SpeechSegment], Never>?
    private var sentFirst = false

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
        converter = AudioConverterBox(outputFormat: format)

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        self.continuation = continuation
        self.analyzer = analyzer

        resultsTask = Task {
            do { return try await module.segments() } catch {
                NSLog("Fillm: transcriber results error: \(error)")
                return []
            }
        }
        try await analyzer.start(inputSequence: stream)
    }

    private static func segments(_ all: AttributedString, _ range: CMTimeRange) -> [SpeechSegment] {
        var words: [(text: String, start: TimeInterval, end: TimeInterval)] = []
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
        guard let converter, let continuation, let converted = converter.convert(buffer) else { return }
        if !sentFirst {
            sentFirst = true
            // Anchor the analyzer's timeline to the video timeline.
            continuation.yield(AnalyzerInput(buffer: converted, bufferStartTime: CMTime(seconds: time, preferredTimescale: 48_000)))
        } else {
            continuation.yield(AnalyzerInput(buffer: converted))
        }
    }

    func finish() async -> [SpeechSegment] {
        continuation?.finish()
        // With no audio at all, `results` never ends, so don't wait for it.
        guard sentFirst else {
            resultsTask?.cancel()
            await analyzer?.cancelAndFinishNow()
            return []
        }
        do {
            try await analyzer?.finalizeAndFinishThroughEndOfInput()
        } catch {
            NSLog("Fillm: finalize error: \(error)")
        }
        return await resultsTask?.value ?? []
    }
}

// MARK: - macOS 15: SFSpeechRecognizer

final class SFBackend: TranscriberBackend {
    private let locale: Locale
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var offset: TimeInterval?
    private var seconds = 0.0
    private var finalWords: [(text: String, start: TimeInterval, end: TimeInterval)] = []
    private var finished: CheckedContinuation<Void, Never>?
    private var done = false
    private let lock = NSLock()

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
    static func notOnDevice(_ locale: Locale) -> SpeechLanguage.NotSupported { .init(language: SpeechLanguage.name(of: locale), canBeAdded: SFSpeechRecognizer.supportedLocales().contains { $0.language.languageCode == locale.language.languageCode }) }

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
        self.recognizer = recognizer
        self.request = request
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let result, result.isFinal {
                let base = self.offset ?? 0
                let words = result.bestTranscription.segments.map {
                    (text: $0.substring, start: base + $0.timestamp, end: base + $0.timestamp + $0.duration)
                }
                self.lock.lock(); self.finalWords.append(contentsOf: words); self.lock.unlock()
            }
            if error != nil || (result?.isFinal ?? false) { self.markDone() }
        }
    }

    private func markDone() {
        lock.lock()
        done = true
        let c = finished
        finished = nil
        lock.unlock()
        c?.resume()
    }

    func append(_ buffer: AVAudioPCMBuffer, at time: TimeInterval) {
        if offset == nil { offset = time }
        seconds = time - (offset ?? time)
        request?.append(buffer)
    }

    func finish() async -> [SpeechSegment] {
        request?.endAudio()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if done { lock.unlock(); cont.resume(); return }
            finished = cont
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + 8 + seconds / 20) { [weak self] in self?.markDone() }
        }
        lock.lock(); let words = finalWords; lock.unlock()
        return groupWords(words)
    }
}
