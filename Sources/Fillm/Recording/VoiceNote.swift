import AppKit
import AVFoundation

/// Only what you said, without a picture of anything.
struct VoiceNote: Codable {
    var recordedAt: Date
    var duration: TimeInterval
    var text: String

    func write(to folder: URL) {
        let encoder = JSONEncoder(), file = folder.appendingPathComponent(folder.lastPathComponent)
        encoder.dateEncodingStrategy = .iso8601
        do {
            try text.write(to: file.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
            try encoder.encode(self).write(to: file.appendingPathExtension("json"))
        } catch { NSLog("Fillm: could not save the voice note: \(error)") }
    }

    static func read(from folder: URL) -> VoiceNote? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: folder.appendingPathComponent(folder.lastPathComponent).appendingPathExtension("json"))).flatMap { try? decoder.decode(VoiceNote.self, from: $0) }
    }

    func copy(to pb: NSPasteboard = Output.pasteboard) {
        pb.prepareForNewContents(with: .currentHostOnly)
        pb.setString(text, forType: .string)
    }

    /// One paragraph, as a line break could send a message. Chinese and Japanese have no spaces between sentences.
    static func join(_ lines: [String]) -> String {
        lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.reduce("") { all, line in
            guard let a = all.unicodeScalars.last, let b = line.unicodeScalars.first else { return all + line }
            return all + (hasNoSpaces(a) && hasNoSpaces(b) ? "" : " ") + line
        }
    }

    private static func hasNoSpaces(_ c: Unicode.Scalar) -> Bool {
        (0x3000...0x30FF).contains(c.value) || (0x3400...0x9FFF).contains(c.value) || (0xFF00...0xFFEF).contains(c.value)
    }
}

/// The microphone alone. Unlike ScreenCaptureKit's, it works without Screen Recording.
final class Microphone: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    /// Called on a background queue with each buffer and its time since the first one.
    var onBuffer: ((AVAudioPCMBuffer, TimeInterval) -> Void)?
    /// It was unplugged, or stopped for another reason.
    var onGone: (() -> Void)?

    private let session = AVCaptureSession()
    private let control = DispatchQueue(label: "fillm.microphone", qos: .userInitiated)
    private let samples = DispatchQueue(label: "fillm.microphone.samples", qos: .userInteractive)
    private let lock = NSLock()
    private var first: CMTime?
    private var observers: [NSObjectProtocol] = []

    var gotSound: Bool { lock.withLock { first != nil } }

    /// Seconds since the first sound.
    var elapsed: TimeInterval {
        guard let first = lock.withLock({ first }) else { return 0 }
        return max(0, CMClockGetTime(CMClockGetHostTimeClock()).seconds - first.seconds)
    }

    func start() throws {
        guard let device = AVCaptureDevice.default(for: .audio) else { throw RecorderError.writer("No microphone was found.") }
        let input = try AVCaptureDeviceInput(device: device), output = AVCaptureAudioDataOutput()
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: true]
        output.setSampleBufferDelegate(self, queue: samples)
        guard session.canAddInput(input), session.canAddOutput(output) else { throw RecorderError.writer("The microphone can't be used right now.") }
        session.addInput(input)
        session.addOutput(output)
        for (name, object) in [(AVCaptureSession.runtimeErrorNotification, session as AnyObject), (AVCaptureDevice.wasDisconnectedNotification, device)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in self?.onGone?() })
        }
        // Takes a moment, longer with headphones.
        control.async { [session] in session.startRunning() }
    }

    /// Returns once the last sound was handed over.
    func stop() async {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        _ = await within(3) { [self] in
            await withCheckedContinuation { c in
                control.async { [self] in
                    session.stopRunning()
                    samples.async { c.resume() }
                }
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let time = buffer.presentationTimeStamp
        let start = lock.withLock { () -> CMTime in
            if first == nil { first = time }
            return first ?? time
        }
        if let pcm = Recorder.pcmBuffer(from: buffer) { onBuffer?(pcm, (time - start).seconds) }
    }
}

/// One voice note, from the shortcut to its text.
@MainActor
final class VoiceNoteSession {
    private let microphone = Microphone()
    private let transcriber = LiveTranscriber()
    /// Stays up to show the result. Whoever stops it closes the bar.
    private(set) var bar: FloatingBar!
    private var folder: URL?
    private let began = Date()
    /// The text, once it's stopped.
    var file: URL? { folder.map { $0.appendingPathComponent("\($0.lastPathComponent).txt") } }

    /// Canceled while waiting for the speech model.
    private(set) var isCanceled = false
    /// Whether it had to wait for the speech model.
    var waited: Bool { transcriber.waited }

    /// For checks: a sound file to hear in place of the microphone.
    static var voice: AVAudioFile?

    /// Called by the Stop button, or if the microphone is gone.
    var onStopRequested: (() -> Void)?

    init() {
        let mouse = NSEvent.mouseLocation, microphone = self.microphone, transcriber = self.transcriber
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        bar = FloatingBar(screen: screen, voiceNote: true, onStop: { [weak self] in self?.onStopRequested?() })
        bar.elapsed = { [began] in Self.voice == nil ? microphone.elapsed : Date().timeIntervalSince(began) }
        microphone.onBuffer = { [weak self] buffer, time in
            transcriber.append(buffer, at: time)
            let level = Recorder.peak(buffer)
            DispatchQueue.main.async { if let bar = self?.bar { bar.peak = max(bar.peak, level) } }
        }
        microphone.onGone = { [weak self] in MainActor.assumeIsolated { self?.onStopRequested?() } }
    }

    func start() throws {
        // From the start, so that an update can tell that a note is being recorded.
        let folder = try Output.newRecordingFolder("voice").folder
        self.folder = folder
        do {
            if let voice = Self.voice { SpeechCheck.play(voice, into: transcriber, clock: bar.elapsed) } else { try microphone.start() }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        Task { [transcriber] in await transcriber.prepare() }
        if Settings.shared.silenceAudio { AudioSilencer.shared.begin() }
        bar.show()
    }

    /// It was started by accident.
    func discard() {
        bar.close()
        AudioSilencer.shared.end()
        if let folder { try? FileManager.default.removeItem(at: folder) }
        Task { [microphone, transcriber] in
            await microphone.stop()
            await transcriber.giveUp()
        }
    }

    func cancelWaiting() {
        isCanceled = true
        transcriber.skip()
    }

    /// The note, or why there's no text if it wasn't because nothing was said.
    func stop() async -> (note: VoiceNote?, problem: String?) {
        let duration = bar.elapsed()
        bar.finish()
        await microphone.stop()
        AudioSilencer.shared.end()
        let (speech, problem) = await transcriber.words(heard: microphone.gotSound || Self.voice != nil, length: duration) { [weak self] waiting in
            self?.bar.wait(waiting, onSkip: {}, onCancel: { self?.cancelWaiting() })
        }
        let text = VoiceNote.join(speech.map(\.text))
        guard !isCanceled, !text.isEmpty, let folder else {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            return (nil, problem)
        }
        let note = VoiceNote(recordedAt: Date(), duration: duration, text: text)
        note.write(to: folder)
        return (note, nil)
    }
}
