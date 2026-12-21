import AVFoundation

/// A bit of what the microphone heard, in the format that speech models want. Unlike the
/// buffers it comes in, it can be kept and handed from one thread to another.
struct SpeechSound: Sendable {
    static let rate = 16_000.0
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!

    let samples: [Float]
    /// When it began, in the recording.
    let time: TimeInterval

    init(samples: [Float], at time: TimeInterval) {
        self.samples = samples
        self.time = time
    }

    /// `buffer` has to be in `format`.
    init(_ buffer: AVAudioPCMBuffer, at time: TimeInterval) {
        self.init(samples: buffer.floatChannelData.map { Array(UnsafeBufferPointer(start: $0[0], count: Int(buffer.frameLength))) } ?? [], at: time)
    }

    var buffer: AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(samples.count)), let data = buffer.floatChannelData else { return nil }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { if let from = $0.baseAddress { data[0].update(from: from, count: $0.count) } }
        return buffer
    }
}

/// Converts mic buffers into the format a recognizer wants.
struct AudioConverterBox: Sendable {
    let outputFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?

    init(outputFormat: AVAudioFormat) { self.outputFormat = outputFormat }

    mutating func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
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
