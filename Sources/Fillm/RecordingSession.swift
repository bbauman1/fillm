import AppKit
import AVFoundation
import Carbon
import ScreenCaptureKit

/// One recording, from the hotkey press to files on the clipboard.
@MainActor
final class RecordingSession {
    let screen: NSScreen
    private let microphone: Bool
    /// When it started.
    private let permissions: Permissions
    /// Given up on before it had started.
    private var abandoned = false
    private let recorder = Recorder()
    private let transcriber = LiveTranscriber()
    let overlay: OverlayController
    /// Stays up after the recording has stopped, to show the result. Whoever stops it closes the bar.
    private(set) var bar: FloatingBar!
    private let esc = HotKeyCenter.Group()
    private var escIsOurs = false
    private var events: [TimelineEvent] = []
    private var folder: URL?
    private var stem = "feedback"
    /// What was said. Set once the recording has stopped.
    private(set) var spokenWords = ""
    /// Canceled while waiting for the speech model.
    private(set) var isCanceled = false
    /// Whether it had to wait for the speech model.
    var waited: Bool { transcriber.waited }
    /// Why there are no words, if it wasn't because nothing was said.
    private(set) var transcriptionProblem: String?

    /// For checks: what to do in place of capturing the screen.
    static var pretend: ((Recorder, URL, Bool) async throws -> Void)?
    /// For checks: a sound file to hear in place of the microphone.
    static var voice: AVAudioFile?

    var onFatalError: ((Error) -> Void)?
    var onStopRequested: (() -> Void)?
    /// A stroke was finished, though it may still turn out to be an accident.
    var onStroke: (() -> Void)?
    /// It starts to wait for the speech model.
    var onWait: (() -> Void)?

    /// Pass false for `microphone` to record without sound.
    init(microphone: Bool) {
        self.microphone = microphone
        permissions = Permissions.now
        let mouse = NSEvent.mouseLocation
        screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        overlay = OverlayController(screen: screen)
        bar = FloatingBar(screen: screen,
                           onDraw: { [weak self] in self?.toggleDraw() },
                           onClear: { [weak self] in self?.clearInk() },
                           onStop: { [weak self] in self?.onStopRequested?() })
        bar.model.silent = !microphone

        let recorder = self.recorder
        overlay.clock = { recorder.elapsed }
        overlay.onEvent = { [weak self] e in
            self?.events.append(e)
            if case .mark = e.kind { self?.onStroke?() }
        }
        overlay.onMarkDropped = { [weak self] number in
            self?.events.removeAll { if case .mark(number, _, _) = $0.kind { return true } else { return false } }
        }
        overlay.onDrawModeChange = { [weak self] on, stays in
            guard let self else { return }
            bar.setDrawing(on, stays: stays)
            // Only taken from other apps while clicks don't reach them either.
            if stays, !escIsOurs { esc.register(keyCode: kVK_Escape, modifiers: 0) { [weak self] in self?.overlay.stopDrawMode() } }
            if !stays, escIsOurs { esc.removeAll() }
            escIsOurs = stays
        }
        bar.elapsed = { recorder.elapsed }

        let transcriber = self.transcriber
        recorder.onMicBuffer = { buffer, time in transcriber.append(buffer, at: time) }
        recorder.onMicLevel = { [weak self] level in
            DispatchQueue.main.async { if let bar = self?.bar { bar.peak = max(bar.peak, level) } }
        }
        recorder.onError = { [weak self] error in
            DispatchQueue.main.async { self?.onFatalError?(error) }
        }
    }

    func start() async throws {
        // Load the speech model in parallel with starting capture.
        let transcriber = self.transcriber
        if microphone { Task { await transcriber.prepare() } }

        if Settings.shared.silenceAudio { AudioSilencer.shared.begin() }
        overlay.show()
        bar.show()

        do {
            if let pretend = Self.pretend {
                let (folder, stem) = try Output.newRecordingFolder()
                (self.folder, self.stem) = (folder, stem)
                try await pretend(recorder, folder.appendingPathComponent("\(stem).mp4"), microphone && Self.voice == nil)
                if let voice = Self.voice { SpeechCheck.play(voice, into: transcriber, clock: { [recorder] in recorder.elapsed }) }
                return
            }
            let content = try await CaptureFilter.content(waitingFor: overlay.panel)
            guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first
            else { throw RecorderError.writer("No display found to record.") }

            let filter = CaptureFilter.make(display: display, content: content, overlay: overlay.panel)

            let (folder, stem) = try Output.newRecordingFolder()
            self.folder = folder
            self.stem = stem
            let url = folder.appendingPathComponent("\(stem).mp4")
            try await recorder.start(display: display, filter: filter, to: url, preset: Settings.shared.quality,
                                     microphone: microphone && Self.voice == nil)
            if let voice = Self.voice { SpeechCheck.play(voice, into: transcriber, clock: { [recorder] in recorder.elapsed }) }
        } catch {
            if !abandoned { closeAll() }
            removeFolder()
            throw error
        }
    }

    /// While it's still starting, for example because macOS is asking something. Call `discard` if it starts after all.
    func abandon() {
        abandoned = true
        closeAll()
    }

    func discard() async {
        _ = await recorder.stop()
        removeFolder()
    }

    private func closeAll() {
        overlay.close()
        bar.close()
        AudioSilencer.shared.end()
    }

    /// Nothing was recorded.
    private func removeFolder() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    var hasMark: Bool { events.contains { if case .mark = $0.kind { return true } else { return false } } }

    func toggleDraw() { overlay.toggleDrawMode() }
    func clearInk() { overlay.clearInk() }

    func stop() async -> Recording? {
        bar.finish()
        // A mark's frame is taken 0.2s after the stroke ends, so make sure that got recorded.
        let lastMarkEnd = events.compactMap { e -> TimeInterval? in
            if case let .mark(_, _, end) = e.kind { return end } else { return nil }
        }.max()
        if let lastMarkEnd, recorder.elapsed - lastMarkEnd < 0.35 {
            try? await Task.sleep(for: .milliseconds(350))
        }
        overlay.close()
        let output = await recorder.stop()
        AudioSilencer.shared.end()
        // Look for motion while the transcript is being finished.
        let events = self.events, cursorSamples = overlay.cursorSamples, inkFade = overlay.view.fadeAfter
        let motionTask = Task.detached(priority: .userInitiated) { () -> [Motion] in
            guard let output else { return [] }
            return await MotionDetector.find(in: output.url, duration: output.duration, screen: output.size, events: events,
                                             cursorSamples: cursorSamples, inkFade: inkFade)
        }
        let (speech, note) = await words()
        if isCanceled {
            _ = await motionTask.value
            removeFolder()
            return nil
        }
        spokenWords = speech.map(\.text).joined(separator: " ")
        if microphone { transcriptionProblem = note }
        guard let output, let folder else {
            removeFolder()
            return nil
        }

        let transcript = Transcript(duration: output.duration,
                                    size: output.size,
                                    fps: output.fps,
                                    recordedAt: Date(),
                                    speech: speech,
                                    events: events,
                                    cursorSamples: cursorSamples,
                                    transcriptionNote: note,
                                    speechNote: speech.isEmpty ? nil : transcriber.note)
        let motions = await motionTask.value
        EventLog(transcript, motions: motions, inkFade: inkFade).write(to: folder.appendingPathComponent("\(stem)-events.json"))
        return await Output.make(transcript, motions: motions, video: output.url, folder: folder, stem: stem)
    }

    /// Goes on without the words, if it's waiting for the speech model.
    func sendWithoutWords() { transcriber.skip() }

    func cancelWaiting() {
        isCanceled = true
        transcriber.skip()
    }

    private func wait(_ waiting: Bool) {
        bar.wait(waiting, onSkip: { [weak self] in self?.sendWithoutWords() }, onCancel: { [weak self] in self?.cancelWaiting() })
        if waiting { onWait?() }
    }

    /// What was said, or why that isn't known.
    private func words() async -> ([SpeechSegment], String?) {
        guard microphone else {
            return ([], permissions.microphoneIsOff ? "the microphone is turned off for Fillm" : "there was no microphone")
        }
        return await transcriber.words(heard: recorder.gotSound || Self.voice != nil, length: recorder.elapsed, onWait: { [weak self] in self?.wait($0) })
    }
}
