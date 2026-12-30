import AVFoundation
import os
import Speech
import Synchronization

/// NSLog text shows up as "<private>" in the system log; this stays readable.
let speechLog = Logger(subsystem: "app.fillm.mac", category: "speech")

struct SpeechSegment: Sendable {
    var start: TimeInterval
    var end: TimeInterval
    var text: String
}

/// What turns sound into words. The microphone's thread appends while others prepare and
/// finish, so each one guards its own state.
protocol TranscriberBackend: AnyObject, Sendable {
    var snapshot: [SpeechSegment] { get }
    func pause()
    func prepare() async throws
    func append(_ buffer: AVAudioPCMBuffer, at time: TimeInterval)
    func finish() async -> [SpeechSegment]
    var note: String? { get }
}

extension TranscriberBackend {
    var note: String? { nil }
    var snapshot: [SpeechSegment] { [] }
    func pause() {}
}

/// Transcribes the microphone live, on device, while recording, so the
/// transcript is ready the moment recording stops.
/// Uses Cohere's model. While that's still being downloaded, it keeps the sound and
/// transcribes it afterwards. Apple's model is only the backup if there's no Cohere, and
/// only if macOS has it already.
final class LiveTranscriber: Sendable {
    private struct State {
        var backend: (any TranscriberBackend)?
        var ready = false
        var abandoned = false
        /// Nothing more will be said, so a model that failed won't be back in time.
        var stopped = false
        var skipped = false
        /// Small, as it can be many minutes.
        var keeper = AudioConverterBox(outputFormat: SpeechSound.format)
        var pending: [SpeechSound?] = []
        var failure: String?
        var waited = false
        var backupNote: String?
    }

    private let state = Mutex(State())
    private let draft: VoiceDraft?

    init(draft: VoiceDraft? = nil) { self.draft = draft }

    var failure: String? { state.withLock { $0.failure } }
    /// Whether whoever recorded had to wait for the model to be downloaded.
    var waited: Bool { state.withLock { $0.waited } }
    /// Anything unusual about the words, once it's finished: another language, or another model.
    var note: String? {
        let (backend, backup) = state.withLock { ($0.backend, $0.backupNote) }
        return backend?.note ?? backup
    }

    /// True once the backend is running and all held audio has been replayed.
    var isReady: Bool { state.withLock { $0.ready } }

    /// Returns once there's a model to use, or none. Audio that arrives before
    /// this finishes is held and replayed.
    @concurrent
    func prepare() async {
        do {
            guard let backend = try await choose() else { return }
            state.withLock { $0.backend = backend }
            // Replay in order; only go live once nothing is left in the queue.
            while let queued = nextQueued() {
                for sound in queued {
                    guard let sound else { backend.pause(); continue }
                    if let buffer = sound.buffer { backend.append(buffer, at: sound.time) }
                }
            }
            // Nobody will call finish() after giving up, so shut down here.
            if state.withLock({ $0.abandoned }) { _ = await backend.finish() }
        } catch {
            NSLog("Fillm: transcription unavailable: \(error)")
            state.withLock {
                $0.failure = error.localizedDescription
                $0.pending = []
            }
        }
    }

    /// Waits while Cohere's model is on its way. Nil after giving up.
    private func choose() async throws -> (any TranscriberBackend)? {
        while true {
            let (abandoned, stopped) = state.withLock { ($0.abandoned, $0.stopped) }
            if abandoned { return nil }
            switch await CohereModel.shared.state {
            case .ready:
                let cohere = CohereBackend(draft: draft)
                try await cohere.prepare()
                return cohere
            case .off: return try await apple("there is no speech model on this Mac")
            // It tries again by itself, so there's time until the recording stops.
            case .failed where stopped:
                let apple = try await apple("the speech model isn't ready")
                state.withLock { $0.backupNote = "This was transcribed with Apple's speech model, as Fillm's own isn't there." }
                return apple
            case .downloading, .preparing, .failed: try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// `missing` is what to say if macOS doesn't have it.
    private func apple(_ missing: String) async throws -> any TranscriberBackend {
        let backend = AnalyzerBackend(locale: SpeechLanguage.wanted, draft: draft)
        do { try await backend.prepare() } catch is AppleModelMissing { throw RecorderError.writer(missing) }
        return backend
    }

    /// Takes the held audio, or marks the transcriber ready and returns nil if there is none.
    private func nextQueued() -> [SpeechSound?]? {
        state.withLock {
            if $0.abandoned { return nil }
            if $0.pending.isEmpty {
                $0.ready = true
                return nil
            }
            defer { $0.pending = [] }
            return $0.pending
        }
    }

    /// Waits until transcription is ready or has failed. After `timeout` seconds it
    /// gives up, drops held audio and returns false. The time that the model is still
    /// being downloaded only counts if there's no `onWait`, which is told when that begins and ends.
    func waitUntilReady(timeout: TimeInterval, onWait: (@MainActor @Sendable (Bool) -> Void)? = nil) async -> Bool {
        var deadline = Date().addingTimeInterval(timeout), waiting = false
        state.withLock { $0.stopped = true }
        while Date() < deadline, !state.withLock({ $0.skipped }) {
            if state.withLock({ $0.ready || $0.failure != nil }) { break }
            if let onWait, await CohereModel.shared.isOnItsWay {
                deadline = Date().addingTimeInterval(timeout)
                if !waiting { await onWait(true) }
                waiting = true
                state.withLock { $0.waited = true }
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        if waiting { await onWait?(false) }
        return state.withLock {
            if !$0.skipped, $0.ready || $0.failure != nil { return true }
            $0.abandoned = true
            $0.pending = []
            return false
        }
    }

    /// Don't wait for the model any longer. There will be no words.
    func skip() { state.withLock { $0.skipped = true } }

    /// There is nothing to transcribe.
    func giveUp() async {
        if await !waitUntilReady(timeout: 0) { return }
        _ = await within(2) { await self.finish() }
    }

    var snapshot: [SpeechSegment] { state.withLock { $0.backend }?.snapshot ?? [] }

    func pause() {
        let backend = state.withLock { s -> (any TranscriberBackend)? in
            if s.ready { return s.backend }
            // Keep the boundary in order even if the model is still loading.
            if !s.abandoned, s.failure == nil { s.pending.append(nil) }
            return nil
        }
        backend?.pause()
    }

    /// Called on the microphone's thread, for every bit of sound.
    func append(_ buffer: AVAudioPCMBuffer, at time: TimeInterval) {
        let backend = state.withLock { s -> (any TranscriberBackend)? in
            if s.ready { return s.backend }
            if s.failure == nil, !s.abandoned, let small = s.keeper.convert(buffer) { s.pending.append(SpeechSound(small, at: time)) }
            return nil
        }
        backend?.append(buffer, at: time)
    }

    func finish() async -> [SpeechSegment] {
        guard let backend = state.withLock({ $0.ready ? $0.backend : nil }) else { return [] }
        return await backend.finish()
    }

    /// What was said, or why that isn't known. Waits as long as the speech model is being
    /// downloaded, unless it's told to `skip`.
    func words(heard: Bool, length: TimeInterval, onWait: @escaping @MainActor @Sendable (Bool) -> Void) async -> ([SpeechSegment], String?) {
        let now = Permissions.now
        if !heard {
            await giveUp()
            return ([], now.microphoneIsOff ? "the microphone was turned off for Fillm" : "no sound came from the microphone")
        }
        guard await waitUntilReady(timeout: 4, onWait: onWait) else {
            return ([], "the speech model was still downloading")
        }
        // If the model only just loads, everything is still to do.
        guard let speech = await within(75 + length / 4, { await self.finish() }) else { return ([], "turning speech into text took too long") }
        // Better some words than none, if it was turned off halfway.
        return (speech, failure ?? (speech.isEmpty && now.microphoneIsOff ? "the microphone was turned off for Fillm" : nil))
    }
}
