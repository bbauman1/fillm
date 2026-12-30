import AppKit
import AVFoundation
import Carbon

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
    private let front = FrontWatch()
    private let area: CGRect?
    private let part: String?
    private var pauses: [Pause] = []
    private var pausedSince: Date?
    let overlay: OverlayController
    /// Stays up after the recording has stopped, to show the result. Whoever stops it closes the bar.
    private(set) var bar: FloatingBar!
    private let esc = HotKeyCenter.Group()
    private var escIsOurs = false
    private var events: [TimelineEvent] = []
    private var folder: URL?
    private(set) var recoveryFolder: URL?
    private var checkpointTimer: Timer?
    private var checkpoint: Task<Void, Never>?
    private var dimensions: (CGSize, Int) = (.zero, 0)
    private var liveEvents: [TimelineEvent] = []
    private var lastPrune = -Double.infinity
    private var stem = "feedback"
    /// What was said. Set once the recording has stopped.
    private(set) var spokenWords = ""
    /// Canceled while waiting for the speech model.
    private(set) var isCanceled = false
    /// Why there are no words, if it wasn't because nothing was said.
    private(set) var transcriptionProblem: String?
    var laps = Laps()

    /// For checks: what to do in place of capturing the screen.
    static var pretend: Pretend?
    /// Fills in for the screen and the microphone, which a check can't always have.
    typealias Pretend = @MainActor (Recorder, URL, Bool) async throws -> Void
    /// For checks: a sound file to hear in place of the microphone.
    static var voice: AVAudioFile?

    var onFatalError: ((any Error) -> Void)?
    var onStopRequested: (() -> Void)?
    /// A stroke was finished, though it may still turn out to be an accident.
    var onStroke: (() -> Void)?
    /// It starts to wait for the speech model.
    var onWait: (() -> Void)?

    /// Pass false for `microphone` to record without sound.
    init(microphone: Bool, only picked: AreaPicker.Choice? = nil) {
        self.microphone = microphone
        permissions = Permissions.now
        let mouse = NSEvent.mouseLocation
        screen = picked?.screen ?? NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        area = picked?.area
        part = picked?.name
        overlay = OverlayController(screen: screen)
        if let area { overlay.record(only: area) }
        bar = FloatingBar(screen: screen,
                           onDraw: { [weak self] in self?.toggleDraw() },
                           onClear: { [weak self] in self?.clearInk() },
                           onStop: { [weak self] in self?.onStopRequested?() })
        bar.model.silent = !microphone
        bar.model.onPause = { [weak self] in self?.togglePause() }
        bar.model.canPause = true
        front.clock = { [recorder] in recorder.elapsed }

        let recorder = self.recorder
        overlay.clock = { recorder.elapsed }
        overlay.onSample = { [weak self] in
            guard let self else { return }
            let size = self.area?.size ?? self.screen.frame.size
            let now = recorder.elapsed
            if now - self.lastPrune >= 1 {
                self.lastPrune = now
                MotionDetector.prune(&self.liveEvents, at: now, inkFade: self.overlay.view.fadeAfter)
            }
            recorder.updateOverlay(MotionDetector.Mask(screen: size, events: self.liveEvents,
                                                       cursorSamples: Array(self.overlay.cursorSamples.suffix(24)), inkFade: self.overlay.view.fadeAfter))
        }
        overlay.onEvent = { [weak self] e in
            self?.events.append(e)
            self?.liveEvents.append(e)
            if case .mark = e.kind { self?.onStroke?() }
        }
        overlay.onMarkDropped = { [weak self] number in
            self?.liveEvents.removeAll { if case .mark(number, _, _) = $0.kind { return true } else { return false } }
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
            Task { @MainActor in self?.bar.heard(level) }
        }
        recorder.onError = { [weak self] error in
            Task { @MainActor in self?.onFatalError?(error) }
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
            // Before there's a folder, as macOS may ask for Screen Recording here and never get an answer.
            if Self.pretend == nil {
                let part = area.map { CGRect(x: $0.minX, y: screen.frame.height - $0.maxY, width: $0.width, height: $0.height) }
                try await recorder.find(display: screen.displayID, overlay: CGWindowID(overlay.panel.windowNumber), area: part)
            }
            let (folder, stem) = try Output.newRecordingFolder()
            (self.folder, self.stem) = (folder, stem)
            let url = folder.appendingPathComponent("\(stem).mp4"), sound = microphone && Self.voice == nil
            if let pretend = Self.pretend {
                try await pretend(recorder, url, sound)
            } else {
                try await recorder.start(to: url, preset: Settings.shared.quality, microphone: sound)
            }
            if let voice = Self.voice { SpeechCheck.play(voice, into: transcriber, clock: { [recorder] in recorder.elapsed }) }
            dimensions = await recorder.dimensions
            if Self.pretend == nil, !abandoned {
                front.start(in: await recorder.captureBounds)
                checkpointTimer = .onMain(every: 60) { [weak self] in self?.saveProgress() }
            }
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

    private func partial(at time: TimeInterval) -> Transcript {
        var t = Transcript(duration: time, size: dimensions.0, fps: dimensions.1, recordedAt: Date(),
                           speech: [], events: events, cursorSamples: [], transcriptionNote: nil, speechNote: nil)
        (t.fronts, t.pauses, t.part) = (front.seen, pauses, part)
        return t
    }

    private func saveProgress() {
        guard let folder, !isPaused, checkpoint == nil, recorder.elapsed > 0 else { return }
        let progress = partial(at: recorder.elapsed), fade = overlay.view.fadeAfter
        checkpoint = Task.detached(priority: .utility) { [weak self, stem, transcriber] in
            var t = progress
            t.speech = transcriber.snapshot
            EventLog(t, motions: [], inkFade: fade).write(to: folder.appendingPathComponent("\(stem)-recovery.json"))
            await self?.checkpointFinished()
        }
    }

    private func checkpointFinished() { checkpoint = nil }

    func discard() async {
        checkpointTimer?.invalidate()
        front.stop()
        _ = await recorder.stop()
        await checkpoint?.value
        removeFolder()
    }

    var isPaused: Bool { pausedSince != nil }

    func togglePause() {
        guard recorder.elapsed > 0 || isPaused else { return }
        if let since = pausedSince {
            pauses.append(Pause(time: recorder.elapsed, length: Date().timeIntervalSince(since)))
            pausedSince = nil
        } else {
            pausedSince = Date()
        }
        recorder.setPaused(isPaused) { [transcriber] in transcriber.pause() }
        overlay.setPaused(isPaused)
        front.isPaused = isPaused
        bar.model.paused = isPaused
    }

    private func closeAll() {
        front.stop()
        overlay.close()
        bar.close()
        AudioSilencer.shared.end()
    }

    /// Nothing was recorded.
    private func removeFolder() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    var hasMark: Bool { events.contains { if case .mark = $0.kind { return true } else { return false } } }

    func toggleDraw() { if !isPaused { overlay.toggleDrawMode() } }
    func clearInk() { overlay.clearInk() }

    func stop() async -> Recording? {
        if let since = pausedSince {
            pauses.append(Pause(time: recorder.elapsed, length: Date().timeIntervalSince(since)))
            pausedSince = nil
        }
        checkpointTimer?.invalidate()
        front.stop()
        bar.finish()
        // A mark's frame is taken 0.2s after the stroke ends, so make sure that got recorded.
        let lastMarkEnd = events.compactMap { e -> TimeInterval? in
            if case let .mark(_, _, end) = e.kind { return end } else { return nil }
        }.max()
        if let lastMarkEnd, recorder.elapsed - lastMarkEnd < 0.35 {
            try? await Task.sleep(for: .milliseconds(350))
        }
        overlay.close()
        laps = Laps()
        let elapsed = recorder.elapsed
        let output = await recorder.stop()
        await checkpoint?.value
        laps.lap("video")
        AudioSilencer.shared.end()
        // Look for motion while the transcript is being finished.
        let events = self.events, cursorSamples = overlay.cursorSamples, inkFade = overlay.view.fadeAfter
        let motionTask = Task.detached(priority: .userInitiated) { () -> [Motion] in
            guard let output else { return [] }
            var live = output.motion
            let mask = MotionDetector.Mask(screen: output.size, events: events, cursorSamples: cursorSamples, inkFade: inkFade)
            if let motions = live.finish(duration: output.duration, mask: mask) { return motions }
            return await MotionDetector.find(in: output.url, duration: output.duration, screen: output.size, events: events,
                                             cursorSamples: cursorSamples, inkFade: inkFade)
        }
        let style = Settings.shared.writingStyle
        let (heard, note) = await words()
        laps.lap("words")
        let speech = await Self.clean(heard, using: style)
        if isCanceled {
            _ = await motionTask.value
            removeFolder()
            return nil
        }
        spokenWords = speech.map(\.text).joined(separator: " ")
        if microphone { transcriptionProblem = note }
        guard let folder else { return nil }
        guard let output else {
            recoveryFolder = folder
            var t = partial(at: elapsed)
            t.speech = speech
            t.transcriptionNote = note
            await Task.detached(priority: .userInitiated) { [t, stem, transcriber] in
                var recovered = t
                if recovered.speech.isEmpty { recovered.speech = transcriber.snapshot }
                EventLog(recovered, motions: [], inkFade: inkFade).savePartial(in: folder, stem: stem)
            }.value
            return nil
        }

        var transcript = Transcript(duration: output.duration,
                                    size: output.size,
                                    fps: output.fps,
                                    recordedAt: Date(),
                                    speech: speech,
                                    events: events,
                                    cursorSamples: cursorSamples,
                                    transcriptionNote: note,
                                    speechNote: speech.isEmpty ? nil : transcriber.note)
        (transcript.fronts, transcript.pauses, transcript.part) = (front.seen.filter { $0.time <= output.duration }, pauses, part)
        bar.step(.packing)
        let motions = await motionTask.value
        laps.lap("motion")
        let log = Task.detached(priority: .userInitiated) { [transcript, stem] in
            if EventLog(transcript, motions: motions, inkFade: inkFade).write(to: folder.appendingPathComponent("\(stem)-events.json")) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(stem)-recovery.json"))
            }
        }
        let made = await Output.make(transcript, motions: motions, video: output.url, folder: folder, stem: stem)
        await log.value
        laps.lap("pictures")
        return made
    }

    /// Keep a few batches in flight on a long transcript, preserving the original order and times.
    @concurrent
    static func clean(_ heard: [SpeechSegment], using style: WritingStyle) async -> [SpeechSegment] {
        guard style.recordings, !heard.isEmpty else { return heard }
        let count = max(256, (heard.count + 3) / 4)
        return await withTaskGroup(of: (Int, [SpeechSegment]).self) { group in
            for start in stride(from: 0, to: heard.count, by: count) {
                group.addTask {
                    let part = heard[start..<min(start + count, heard.count)]
                    return (start, part.compactMap { line in
                        var line = line
                        line.text = style.forRecording(line.text)
                        return line.text.isEmpty ? nil : line
                    })
                }
            }
            var batches: [(Int, [SpeechSegment])] = []
            for await batch in group { batches.append(batch) }
            return batches.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
        }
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
