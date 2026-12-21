import AVFoundation
import CoreMedia
import ScreenCaptureKit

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
final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
    struct Output {
        let url: URL
        let duration: TimeInterval
        let size: CGSize
        let fps: Int
    }

    /// Called on a background queue with each microphone buffer and its time in the video.
    var onMicBuffer: ((AVAudioPCMBuffer, TimeInterval) -> Void)?
    /// Called on a background queue with the microphone's peak level (0...1).
    var onMicLevel: ((Float) -> Void)?
    var onError: ((Error) -> Void)?

    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private let queue = DispatchQueue(label: "fillm.samples", qos: .userInteractive)
    private let lock = NSLock()
    private var startTime: CMTime?
    private var lastVideoBuffer: CMSampleBuffer?
    private var url: URL?
    private var size: CGSize = .zero
    private var fps = 10
    private var finished = false // queue
    private var heard = false    // lock

    /// Whether the microphone sent anything at all.
    var gotSound: Bool { lock.withLock { heard } }

    /// Seconds since the first video frame, on the same clock as the video.
    var elapsed: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        guard let s = startTime else { return 0 }
        return max(0, CMClockGetTime(CMClockGetHostTimeClock()).seconds - s.seconds)
    }

    private func setStart(_ t: CMTime) {
        lock.lock(); startTime = t; lock.unlock()
    }

    func start(display: SCDisplay, filter: SCContentFilter, to url: URL, preset: QualityPreset, microphone: Bool) async throws {
        // SCDisplay width/height are in points, which is "1x". Retina pixels are
        // wasted on an agent, so we never go above 1x and cap the long edge.
        let config = try makeWriter(w: Double(display.width), h: Double(display.height), to: url, preset: preset, microphone: microphone)
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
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

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true // moov atom first: faster upload handling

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

        guard writer.canAdd(videoInput), writer.canAdd(audioInput) else {
            throw RecorderError.writer("Could not configure the video encoder.")
        }
        writer.add(videoInput)
        writer.add(audioInput)
        guard writer.startWriting() else {
            throw writer.error ?? RecorderError.writer("Could not start writing the video.")
        }

        self.writer = writer
        self.videoInput = videoInput
        self.audioInput = audioInput
        return config
    }

    /// For checks, without ScreenCaptureKit and its permission: gray frames, and silence if there's a microphone.
    func pretend(to url: URL, preset: QualityPreset, sound: Bool) throws {
        _ = try makeWriter(w: 640, h: 400, to: url, preset: preset, microphone: sound)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 0.1)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            if let frame = Self.pretendFrame(Int(size.width), Int(size.height), now) { handle(frame, .screen) }
            if sound, let silence = Self.pretendSilence(now) { handle(silence, .microphone) }
        }
        timer.resume()
        pretending = timer
    }

    private var pretending: DispatchSourceTimer?

    private static func pretendFrame(_ w: Int, _ h: Int, _ time: CMTime) -> CMSampleBuffer? {
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixels)
        guard let pixels, let format = try? CMVideoFormatDescription(imageBuffer: pixels) else { return nil }
        CVPixelBufferLockBaseAddress(pixels, [])
        for plane in 0..<2 { memset(CVPixelBufferGetBaseAddressOfPlane(pixels, plane), 128, CVPixelBufferGetBytesPerRowOfPlane(pixels, plane) * CVPixelBufferGetHeightOfPlane(pixels, plane)) }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        guard let b = try? CMSampleBuffer(imageBuffer: pixels, formatDescription: format, sampleTiming: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)) else { return nil }
        let info = CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: true) as? [NSMutableDictionary]
        info?.first?[SCStreamFrameInfo.status.rawValue] = SCFrameStatus.complete.rawValue
        return b
    }

    private static func pretendSilence(_ time: CMTime) -> CMSampleBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1), let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800) else { return nil }
        pcm.frameLength = 4800
        var buffer: CMSampleBuffer?, timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000), presentationTimeStamp: time, decodeTimeStamp: .invalid)
        CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription,
                             sampleCount: 4800, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &buffer)
        guard let buffer, CMSampleBufferSetDataBufferFromAudioBufferList(buffer, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList) == noErr else { return nil }
        return buffer
    }

    func stop() async -> Output? {
        if let stream {
            // It may be gone already, and must never hold up the result.
            _ = await within(3) { try? await stream.stopCapture() }
        }
        stream = nil
        return await withCheckedContinuation { (cont: CheckedContinuation<Output?, Never>) in
            queue.async { [self] in
                finished = true // appending after this would crash
                // It has failed if the disk is full.
                guard let writer, writer.status == .writing, let videoInput, let audioInput, let start = startTime, let url else {
                    writer?.cancelWriting()
                    cont.resume(returning: nil)
                    return
                }
                let end = CMClockGetTime(CMClockGetHostTimeClock())
                // ScreenCaptureKit only sends frames when the screen changes. Repeat the
                // last frame at the end so the video runs as long as the narration.
                if let last = lastVideoBuffer, (end - last.presentationTimeStamp).seconds > 0.05,
                   videoInput.isReadyForMoreMediaData {
                    var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: end, decodeTimeStamp: .invalid)
                    var copy: CMSampleBuffer?
                    if CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: last, sampleTimingEntryCount: 1,
                                                             sampleTimingArray: &timing, sampleBufferOut: &copy) == noErr,
                       let copy {
                        videoInput.append(copy)
                    }
                }
                videoInput.markAsFinished()
                audioInput.markAsFinished()
                writer.endSession(atSourceTime: end)
                let duration = (end - start).seconds
                let output = Output(url: url, duration: duration, size: size, fps: fps)
                writer.finishWriting {
                    if writer.status == .completed {
                        cont.resume(returning: output)
                    } else {
                        NSLog("Fillm: writer failed: \(String(describing: writer.error))")
                        cont.resume(returning: nil)
                    }
                }
            }
        }
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        handle(sampleBuffer, type)
    }

    private func handle(_ sampleBuffer: CMSampleBuffer, _ type: SCStreamOutputType) {
        guard !finished, sampleBuffer.isValid, let writer, writer.status == .writing else { return }

        switch type {
        case .screen:
            guard let videoInput,
                  let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                      as? [[SCStreamFrameInfo: Any]],
                  let rawStatus = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: rawStatus),
                  status == .complete
            else { return }
            let pts = sampleBuffer.presentationTimeStamp
            if startTime == nil {
                writer.startSession(atSourceTime: pts)
                setStart(pts)
            }
            if videoInput.isReadyForMoreMediaData {
                videoInput.append(sampleBuffer)
                lastVideoBuffer = sampleBuffer
            }

        case .microphone:
            guard let audioInput, let start = startTime else { return }
            let pts = sampleBuffer.presentationTimeStamp
            guard pts >= start else { return }
            if audioInput.isReadyForMoreMediaData {
                audioInput.append(sampleBuffer)
            }
            lock.withLock { heard = true }
            if let pcm = Self.pcmBuffer(from: sampleBuffer) {
                onMicLevel?(Self.peak(pcm))
                onMicBuffer?(pcm, (pts - start).seconds)
            }

        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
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
