import AVFoundation
import CoreMedia
import ScreenCaptureKit
import Synchronization

enum RecorderError: LocalizedError {
    case writer(String)
    var errorDescription: String? {
        switch self {
        case .writer(let s): return s
        }
    }
}

/// Captures one display plus the microphone with ScreenCaptureKit and encodes a
/// small H.264/AAC .mp4. ScreenCaptureKit scales frames on the GPU, so the cost
/// of recording at a low resolution is close to nothing.
///
/// It's an actor that runs on the queue ScreenCaptureKit hands the frames to, so the
/// encoder is only ever touched from there.
actor Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
    struct Output: Sendable {
        let url: URL
        let duration: TimeInterval
        let size: CGSize
        let fps: Int
        let motion: MotionDetector.Live
    }

    typealias OnMicBuffer = @Sendable (AVAudioPCMBuffer, TimeInterval) -> Void

    private struct Listeners {
        var micBuffer: OnMicBuffer?
        var micLevel: (@Sendable (Float) -> Void)?
        var error: (@Sendable (any Error) -> Void)?
    }

    /// What anyone may ask at any time, without waiting for the queue.
    private struct Progress {
        var start: CMTime?
        var heard = false
        var pausedAt: CMTime?
        var resumedAt: CMTime?
        var skipped = CMTime.zero
    }

    private nonisolated let queue = DispatchSerialQueue(label: "fillm.samples", qos: .userInteractive)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private nonisolated let listeners = Mutex(Listeners())
    private nonisolated let progress = Mutex(Progress())

    private var source: (filter: SCContentFilter, width: Double, height: Double, area: CGRect?)?
    private(set) var captureBounds: CGRect = .null
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var startTime: CMTime?
    private var lastVideoBuffer: CMSampleBuffer?
    private var url: URL?
    private var size: CGSize = .zero
    private var fps = 10
    private var motion = MotionDetector.Live()
    private nonisolated let overlay = Mutex<MotionDetector.Mask?>(nil)
    nonisolated func updateOverlay(_ mask: MotionDetector.Mask) {
        overlay.withLock { $0 = mask }
    }

    private var lastSpaceCheck = -Double.infinity
    private var reportedFailure = false
    private var finished = false
    private var pretending: (any DispatchSourceTimer)?

    /// Called on the recorder's queue with each microphone buffer and its time in the video.
    nonisolated var onMicBuffer: OnMicBuffer? {
        get { listeners.withLock { $0.micBuffer } }
        set { listeners.withLock { $0.micBuffer = newValue } }
    }
    /// Called on the recorder's queue with the microphone's peak level (0...1).
    nonisolated var onMicLevel: (@Sendable (Float) -> Void)? {
        get { listeners.withLock { $0.micLevel } }
        set { listeners.withLock { $0.micLevel = newValue } }
    }
    /// The capture stopped by itself. Called on some other thread.
    nonisolated var onError: (@Sendable (any Error) -> Void)? {
        get { listeners.withLock { $0.error } }
        set { listeners.withLock { $0.error = newValue } }
    }

    /// Whether the microphone sent anything at all.
    nonisolated var gotSound: Bool { progress.withLock { $0.heard } }

    /// Seconds since the first video frame, on the same clock as the video.
    nonisolated var elapsed: TimeInterval {
        let now = progress.withLock { $0 }
        guard let start = now.start else { return 0 }
        return max(0, ((now.pausedAt ?? CMClockGetTime(CMClockGetHostTimeClock())) - start - now.skipped).seconds)
    }

    nonisolated var isPaused: Bool { progress.withLock { $0.pausedAt != nil } }

    nonisolated func setPaused(_ paused: Bool, splitAudio: (@Sendable () -> Void)? = nil) {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        progress.withLock {
            guard $0.start != nil else { return }
            if paused, $0.pausedAt == nil {
                $0.pausedAt = now
            } else if !paused, let since = $0.pausedAt {
                $0.skipped = $0.skipped + (now - since)
                $0.pausedAt = nil
                $0.resumedAt = now
            }
        }
        if paused {
            if let splitAudio { queue.async(execute: splitAudio) }
        } else {
            queue.async { [weak self] in self?.assumeIsolated { $0.refresh(at: now) } }
        }
    }

    // An unchanged screen may never deliver another stream frame. Request a fresh
    // one after resuming, using the same exclusions and crop as the stream.
    private func refresh(at resume: CMTime) {
        guard let source, shouldRefresh(at: resume) else { return }
        let config = SCStreamConfiguration()
        config.width = Int(size.width)
        config.height = Int(size.height)
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorSpaceName = CGColorSpace.sRGB
        config.showsCursor = true
        if let area = source.area { config.sourceRect = area }
        SCScreenshotManager.captureSampleBuffer(contentFilter: source.filter, configuration: config) { [weak self] sample, _ in
            guard let sample else { return }
            // Only the recorder's queue consumes this immutable snapshot.
            nonisolated(unsafe) let frame = sample
            self?.queue.async { [weak self] in
                self?.assumeIsolated { recorder in
                    guard recorder.shouldRefresh(at: resume), let video = recorder.videoInput else { return }
                    let time = resume - recorder.progress.withLock { $0.skipped }
                    var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
                    var copy: CMSampleBuffer?
                    if CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: frame, sampleTimingEntryCount: 1,
                                                            sampleTimingArray: &timing, sampleBufferOut: &copy) == noErr, let copy {
                        recorder.appendVideo(copy, to: video)
                    }
                }
            }
        }
    }

    private func shouldRefresh(at resume: CMTime) -> Bool {
        let state = progress.withLock { $0 }
        guard !finished, !reportedFailure, writer?.status == .writing, state.pausedAt == nil,
              state.resumedAt == resume, let lastVideoBuffer else { return false }
        return lastVideoBuffer.presentationTimeStamp < resume - state.skipped
    }

    /// Finds the display with this ID to record, or else the first one. `overlay` is the window with
    /// the cursor ring and the ink, the only floating one of ours that's in the video.
    /// This is where macOS asks for Screen Recording, so it can take as long as the answer does.
    func find(display id: CGDirectDisplayID?, overlay: CGWindowID, area: CGRect? = nil) async throws {
        let content = try await CaptureFilter.content(waitingFor: overlay)
        guard let display = content.displays.first(where: { $0.displayID == id }) ?? content.displays.first else {
            throw RecorderError.writer("No display found to record.")
        }
        // SCDisplay width/height are in points, which is "1x". Retina pixels are
        // wasted on an agent, so we never go above 1x and cap the long edge.
        let part = area.map { $0.intersection(CGRect(x: 0, y: 0, width: display.width, height: display.height)) }.flatMap { $0.width >= 16 && $0.height >= 16 ? $0 : nil }
        let bounds = CGDisplayBounds(display.displayID)
        captureBounds = part?.offsetBy(dx: bounds.minX, dy: bounds.minY) ?? bounds
        source = (CaptureFilter.make(display: display, content: content, overlay: overlay), Double(part?.width ?? CGFloat(display.width)), Double(part?.height ?? CGFloat(display.height)), part)
    }

    /// Records what `find` found.
    func start(to url: URL, preset: QualityPreset, microphone: Bool) async throws {
        guard let source else { throw RecorderError.writer("No display found to record.") }
        let config = try makeWriter(w: source.width, h: source.height, to: url, preset: preset, microphone: microphone)
        if let area = source.area { config.sourceRect = area }
        let stream = SCStream(filter: source.filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if microphone { try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }
        self.stream = stream
        try await stream.startCapture()
    }

    private func makeWriter(w: Double, h: Double, to url: URL, preset: QualityPreset, microphone: Bool) throws -> SCStreamConfiguration {
        let scale = min(1.0, Double(preset.maxLongEdge) / max(w, h))
        let ow = Int((w * scale / 2).rounded()) * 2
        let oh = Int((h * scale / 2).rounded()) * 2
        size = CGSize(width: ow, height: oh)
        fps = preset.fps
        self.url = url

        let config = SCStreamConfiguration()
        config.width = ow
        config.height = oh
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(preset.fps))
        config.showsCursor = true
        config.queueDepth = 6
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorSpaceName = CGColorSpace.sRGB
        config.capturesAudio = false
        config.captureMicrophone = microphone
        if microphone, let wanted = Microphones.preferred { config.microphoneCaptureDeviceID = wanted.uniqueID }

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)

        let bitrate = max(250_000, Int(Double(ow * oh * preset.fps) * preset.bitsPerPixel))
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: ow,
            AVVideoHeightKey: oh,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoMaxKeyFrameIntervalKey: preset.fps * 4,
                AVVideoExpectedSourceFrameRateKey: preset.fps,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoAllowFrameReorderingKey: false,
            ],
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true

        // Mono speech-quality AAC. Fall back to a more common setting if needed.
        var audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 24_000,
            AVEncoderBitRateKey: 32_000,
        ]
        if !writer.canApply(outputSettings: audioSettings, forMediaType: .audio) {
            audioSettings[AVSampleRateKey] = 44_100
            audioSettings[AVEncoderBitRateKey] = 64_000
        }
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        audioInput.expectsMediaDataInRealTime = true

        guard writer.canAdd(videoInput), !microphone || writer.canAdd(audioInput) else {
            throw RecorderError.writer("Could not configure the video encoder.")
        }
        writer.add(videoInput)
        if microphone { writer.add(audioInput) }
        guard writer.startWriting() else {
            throw writer.error ?? RecorderError.writer("Could not start writing the video.")
        }

        self.writer = writer
        self.videoInput = videoInput
        self.audioInput = microphone ? audioInput : nil
        return config
    }

    /// For checks, without ScreenCaptureKit and its permission: gray frames, and silence if there's a microphone.
    func pretend(to url: URL, preset: QualityPreset, sound: Bool) throws {
        _ = try makeWriter(w: 640, h: 400, to: url, preset: preset, microphone: sound)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 0.1)
        timer.setEventHandler { [weak self] in
            self?.assumeIsolated { recorder in
                let now = CMClockGetTime(CMClockGetHostTimeClock())
                if let frame = Self.pretendFrame(Int(recorder.size.width), Int(recorder.size.height), now) { recorder.handle(frame, .screen) }
                if sound, let silence = Self.pretendSilence(now) { recorder.handle(silence, .microphone) }
            }
        }
        timer.resume()
        pretending = timer
    }

    /// Accelerate the media clock for the long recording checks, without accessing the display.
    func pretendMovie(to url: URL, sound: Bool) async throws -> Output? {
        _ = try makeWriter(w: 640, h: 400, to: url, preset: .balanced, microphone: sound)
        let step = sound ? CMTime(value: 1, timescale: 10) : CMTime(value: 60, timescale: 1)
        let frames = sound ? 1800 : 1441
        for i in 0..<frames {
            let time = CMTimeMultiply(step, multiplier: Int32(i))
            let deadline = Date().addingTimeInterval(3)
            while videoInput?.isReadyForMoreMediaData == false || audioInput?.isReadyForMoreMediaData == false {
                guard Date() < deadline else { throw RecorderError.writer("Test writer stalled at frame \(i)") }
                try await Task.sleep(for: .milliseconds(2))
            }
            guard let frame = Self.pretendFrame(640, 400, time, gray: Int32(40 + i * 83 % 170)) else { throw RecorderError.writer("No test frame") }
            handle(frame, .screen)
            if sound, let silence = Self.pretendSilence(time) { handle(silence, .microphone) }
        }
        progress.withLock { $0.pausedAt = CMTime(value: sound ? 180 : 86401, timescale: 1) }
        return await stop()
    }

    static func pretendFrame(_ w: Int, _ h: Int, _ time: CMTime, gray: Int32 = 128) -> CMSampleBuffer? {
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixels)
        guard let pixels, let format = try? CMVideoFormatDescription(imageBuffer: pixels) else { return nil }
        CVPixelBufferLockBaseAddress(pixels, [])
        for plane in 0..<2 { memset(CVPixelBufferGetBaseAddressOfPlane(pixels, plane), plane == 0 ? gray : 128, CVPixelBufferGetBytesPerRowOfPlane(pixels, plane) * CVPixelBufferGetHeightOfPlane(pixels, plane)) }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        guard let b = try? CMSampleBuffer(imageBuffer: pixels, formatDescription: format, sampleTiming: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)) else { return nil }
        let info = CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: true) as? [NSMutableDictionary]
        info?.first?[SCStreamFrameInfo.status.rawValue] = SCFrameStatus.complete.rawValue
        return b
    }

    static func pretendSilence(_ time: CMTime) -> CMSampleBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1), let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800) else { return nil }
        pcm.frameLength = 4800
        pcm.floatChannelData?[0].update(repeating: 0, count: 4800)
        var buffer: CMSampleBuffer?, timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000), presentationTimeStamp: time, decodeTimeStamp: .invalid)
        CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription,
                             sampleCount: 4800, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &buffer)
        guard let buffer, CMSampleBufferSetDataBufferFromAudioBufferList(buffer, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList) == noErr else { return nil }
        return buffer
    }

    /// URL resource values can stay cached indefinitely on the sample queue.
    static func freeSpace(at file: URL) -> Int64? {
        let volume = try? FileManager.default.attributesOfFileSystem(forPath: file.deletingLastPathComponent().path)
        return (volume?[.systemFreeSize] as? NSNumber)?.int64Value
    }

    var dimensions: (CGSize, Int) { (size, fps) }

    func stop() async -> Output? {
        if let stream {
            // It may be gone already, and must never hold up the result.
            // A stream may be stopped from any thread, though it isn't marked that way.
            nonisolated(unsafe) let stream = stream
            _ = await within(3) { try? await stream.stopCapture() }
        }
        stream = nil
        pretending?.cancel()
        pretending = nil
        finished = true // appending after this would crash
        // It has failed if the disk is full.
        guard let writer, writer.status == .writing, let videoInput, let start = startTime, let url else {
            if writer?.status == .writing { writer?.cancelWriting() }
            return nil
        }
        let state = progress.withLock { $0 }
        let end = (state.pausedAt ?? CMClockGetTime(CMClockGetHostTimeClock())) - state.skipped
        // ScreenCaptureKit only sends frames when the screen changes. Repeat the
        // last frame at the end so the video runs as long as the narration.
        if let last = lastVideoBuffer, (end - last.presentationTimeStamp).seconds > 0.05, videoInput.isReadyForMoreMediaData {
            var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: end, decodeTimeStamp: .invalid)
            var copy: CMSampleBuffer?
            if CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: last, sampleTimingEntryCount: 1,
                                                     sampleTimingArray: &timing, sampleBufferOut: &copy) == noErr, let copy {
                videoInput.append(copy)
            }
        }
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        writer.endSession(atSourceTime: end)
        await withCheckedContinuation { done in writer.finishWriting { done.resume() } }
        guard writer.status == .completed else {
            NSLog("Fillm: writer failed: \(String(describing: writer.error))")
            return nil
        }
        return Output(url: url, duration: (end - start).seconds, size: size, fps: fps, motion: motion)
    }

    // MARK: SCStreamOutput

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // ScreenCaptureKit calls this on `queue`, which is where this actor runs.
        // The buffer is ours from here on.
        nonisolated(unsafe) let buffer = sampleBuffer
        assumeIsolated { $0.handle(buffer, type) }
    }

    private static func moved(_ buffer: CMSampleBuffer, back skipped: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count) == noErr, count > 0 else { return nil }
        var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count) == noErr else { return nil }
        for i in timing.indices {
            timing[i].presentationTimeStamp = timing[i].presentationTimeStamp - skipped
            if timing[i].decodeTimeStamp.isValid { timing[i].decodeTimeStamp = timing[i].decodeTimeStamp - skipped }
        }
        var copy: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: buffer, sampleTimingEntryCount: count, sampleTimingArray: &timing, sampleBufferOut: &copy) == noErr else { return nil }
        return copy
    }

    private func handle(_ arrived: CMSampleBuffer, _ type: SCStreamOutputType) {
        guard !finished, !reportedFailure, arrived.isValid, let writer else { return }
        if writer.status == .failed {
            reportedFailure = true
            onError?(writer.error ?? RecorderError.writer("The video could not be saved."))
            return
        }
        guard writer.status == .writing else { return }
        let state = progress.withLock { $0 }
        if state.pausedAt != nil { return }
        if let resumed = state.resumedAt, arrived.presentationTimeStamp < resumed { return }
        guard let sampleBuffer = state.skipped == .zero ? arrived : Self.moved(arrived, back: state.skipped) else { return }

        let pts = sampleBuffer.presentationTimeStamp
        // Leave room to finalize the movie and save the transcript and pictures.
        if pts.seconds - lastSpaceCheck >= 15, let url {
            lastSpaceCheck = pts.seconds
            if let free = Self.freeSpace(at: url), free < 512 * 1024 * 1024 {
                reportedFailure = true
                onError?(RecorderError.writer("Less than 512 MB of disk space is left."))
                return
            }
        }

        switch type {
        case .screen:
            guard let videoInput,
                  let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                      as? [[SCStreamFrameInfo: Any]],
                  let rawStatus = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: rawStatus),
                  status == .complete
            else { return }
            if startTime == nil {
                writer.startSession(atSourceTime: pts)
                startTime = pts
                progress.withLock { $0.start = pts }
            }
            appendVideo(sampleBuffer, to: videoInput)

        case .microphone:
            guard let audioInput, let start = startTime else { return }
            guard pts >= start else { return }
            if audioInput.isReadyForMoreMediaData {
                audioInput.append(sampleBuffer)
            }
            progress.withLock { $0.heard = true }
            if let pcm = Self.pcmBuffer(from: sampleBuffer) {
                let (onLevel, onBuffer) = listeners.withLock { ($0.micLevel, $0.micBuffer) }
                onLevel?(Self.peak(pcm))
                onBuffer?(pcm, (pts - start).seconds)
            }

        default:
            break
        }
    }

    private func appendVideo(_ frame: CMSampleBuffer, to input: AVAssetWriterInput) {
        guard let startTime, input.isReadyForMoreMediaData, input.append(frame) else { return }
        lastVideoBuffer = frame
        let mask = overlay.withLock { $0 } ?? MotionDetector.Mask(screen: size, events: [], cursorSamples: [], inkFade: 0)
        motion.append(frame, at: (frame.presentationTimeStamp - startTime).seconds, mask: mask)
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        NSLog("Fillm: stream stopped: \(error)")
        onError?(error)
    }

    // MARK: Audio helpers

    static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let desc = sampleBuffer.formatDescription,
              var asbd = desc.audioStreamBasicDescription,
              let format = AVAudioFormat(streamDescription: &asbd)
        else { return nil }
        let frames = AVAudioFrameCount(sampleBuffer.numSamples)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames),
                                                                  into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }

    static func peak(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData else { return 0 }
        let n = Int(buffer.frameLength)
        var m: Float = 0
        for i in stride(from: 0, to: n, by: 4) { m = max(m, abs(data[0][i])) }
        return min(1, m)
    }
}
