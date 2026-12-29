import AVFoundation
import Synchronization

/// The microphone alone. Unlike ScreenCaptureKit's, it works without Screen Recording.
@MainActor
final class Microphone: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    typealias OnBuffer = @Sendable (AVAudioPCMBuffer, TimeInterval) -> Void

    /// It was unplugged, or stopped for another reason.
    var onGone: (() -> Void)?

    /// Starting and stopping takes a moment, so that's done on `control`. Apple says a session
    /// may be used from any one thread at a time, but hasn't marked it that way.
    private nonisolated(unsafe) let session = AVCaptureSession()
    private let control = DispatchQueue(label: "fillm.microphone", qos: .userInitiated)
    private let samples = DispatchQueue(label: "fillm.microphone.samples", qos: .userInteractive)
    private let first = Mutex<CMTime?>(nil)
    private var observers: [any NSObjectProtocol] = []

    // Reading a closure directly out of Mutex<OnBuffer?> added another pair of Swift
    // forwarding calls per buffer. The callback never changes during a note.
    private nonisolated let onBuffer: OnBuffer

    init(onBuffer: @escaping OnBuffer) {
        self.onBuffer = onBuffer
        super.init()
    }

    nonisolated var gotSound: Bool { first.withLock { $0 != nil } }

    /// Seconds since the first sound.
    nonisolated var elapsed: TimeInterval {
        guard let first = first.withLock({ $0 }) else { return 0 }
        return max(0, CMClockGetTime(CMClockGetHostTimeClock()).seconds - first.seconds)
    }

    func start() throws {
        guard let device = Microphones.device else { throw RecorderError.writer("No microphone was found.") }
        let input = try AVCaptureDeviceInput(device: device), output = AVCaptureAudioDataOutput()
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: true]
        output.setSampleBufferDelegate(self, queue: samples)
        guard session.canAddInput(input), session.canAddOutput(output) else { throw RecorderError.writer("The microphone can't be used right now.") }
        session.addInput(input)
        session.addOutput(output)
        for (name, object) in [(AVCaptureSession.runtimeErrorNotification, session as AnyObject), (AVCaptureDevice.wasDisconnectedNotification, device)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onGone?() }
            })
        }
        // Takes a moment, longer with headphones.
        control.async { [self] in session.startRunning() }
    }

    /// Returns once the last sound was handed over.
    func stop() async {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        _ = await within(3) { [self] in
            await withCheckedContinuation { done in
                control.async { [self] in
                    session.stopRunning()
                    samples.async { done.resume() }
                }
            }
        }
    }

    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        receive(buffer)
    }

    nonisolated func receive(_ buffer: CMSampleBuffer) {
        let time = buffer.presentationTimeStamp
        let start = first.withLock { first -> CMTime in
            if first == nil { first = time }
            return first ?? time
        }
        if let pcm = Recorder.pcmBuffer(from: buffer) { onBuffer(pcm, (time - start).seconds) }
    }
}
