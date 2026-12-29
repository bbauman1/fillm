import AVFoundation
import FluidAudio

@MainActor
enum SpeedCheck {
    static func run(writingTo url: URL) async throws {
        let files = CommandLine.arguments.dropFirst(3).filter { $0.hasPrefix("/") }
        var lines: [String] = []
        func say(_ line: String) {
            lines.append(line)
            try? lines.joined(separator: "\n").appending("\n").write(to: url, atomically: true, encoding: .utf8)
        }
        func timed<T>(_ work: () async throws -> T) async rethrows -> (T, Double) {
            let began = Date()
            let value = try await work()
            return (value, Date().timeIntervalSince(began))
        }
        let ms = { (seconds: Double) in String(format: "%.0f ms", seconds * 1000) }

        CohereModel.shared.load()
        let (_, ready) = await timed { while CohereModel.shared.isOnItsWay { try? await Task.sleep(for: .milliseconds(20)) } }
        say("model \(CohereModel.shared.state) after \(ms(ready))")
        guard CohereModel.shared.state == .ready else { return }

        if UserDefaults.standard.bool(forKey: "draft") {
            let style = WritingStyle()
            await Rewriter.warmUp()
            for path in files {
                for pause in [0.0, 0.8] {
                    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
                    let draft = VoiceDraft(style: style)
                    let transcriber = LiveTranscriber(draft: draft)
                    await transcriber.prepare()
                    let start = Date(), rate = file.processingFormat.sampleRate
                    let length = Double(file.length) / rate
                    var time = 0.0
                    while time < length + pause, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024) {
                        if file.framePosition < file.length { try file.read(into: buffer, frameCount: 1024) }
                        else {
                            buffer.frameLength = 1024
                            buffer.floatChannelData?[0].update(repeating: 0, count: 1024)
                        }
                        transcriber.append(buffer, at: time)
                        time += Double(buffer.frameLength) / rate
                        let ahead = time - Date().timeIntervalSince(start)
                        if ahead > 0 { try await Task.sleep(for: .seconds(ahead)) }
                    }
                    let stopped = Date()
                    guard await transcriber.waitUntilReady(timeout: 4) else { return say("FAIL transcriber not ready") }
                    let heard = VoiceNote.join(await transcriber.finish().map(\.text))
                    guard !heard.isEmpty else { return say("FAIL no words") }
                    let speech = Date().timeIntervalSince(stopped)
                    let result = await draft.finish(heard, using: style)
                    let wait = Date().timeIntervalSince(stopped)
                    let (old, rewrite) = await timed { await Rewriter.rewrite(style.tidy(heard), style: style) }
                    say("\(URL(fileURLWithPath: path).lastPathComponent) pause \(pause): speech \(ms(speech)), stop to text \(ms(wait)), serial \(ms(speech + rewrite)), characters \(heard.count) -> \(result.count), same as serial: \(result == style.format(old ?? heard))")
                }
            }
            return
        }

        for round in 1...3 {
            let (_, took) = try await timed { try await CohereBackend.loadModels() }
            say("load \(round): \(ms(took))")
        }

        let (pipeline, models) = try await CohereBackend.loadModels()
        for path in files {
            let samples = try Self.samples(of: path), name = URL(fileURLWithPath: path).lastPathComponent
            for round in 1...2 {
                let (x, took) = try await timed {
                    try await pipeline.transcribeLong(audio: samples, models: models, language: nil, transcriptMode: .verbatim, chunking: .pauseAligned(maxSeconds: 30))
                }
                say("\(name) whole \(round): \(ms(took)) for \(String(format: "%.1f", Double(samples.count) / SpeechSound.rate)) s, encoder \(ms(x.encoderSeconds)), decoder \(ms(x.decoderSeconds)), words \(ms(x.alignmentSeconds)), \(x.tokenIds.count) tokens")
            }
        }

        var texts: [String: String] = [:]
        for (early, pause, atOnce) in [(false, 0.0, false), (true, 0.0, false), (false, 0.8, false), (true, 0.8, false), (false, 0.8, true), (true, 0.8, true)] {
            CohereBackend.guesses = early
            for path in files {
                let file = try AVAudioFile(forReading: URL(fileURLWithPath: path)), rate = file.processingFormat.sampleRate, name = URL(fileURLWithPath: path).lastPathComponent
                let transcriber = LiveTranscriber()
                Task { await transcriber.prepare() }
                let began = Date(), length = Double(file.length) / rate
                while file.framePosition < file.length, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024) {
                    let time = Double(file.framePosition) / rate
                    try file.read(into: buffer, frameCount: 1024)
                    transcriber.append(buffer, at: time)
                    let ahead = time - Date().timeIntervalSince(began)
                    if ahead > 0, !atOnce { try await Task.sleep(for: .seconds(ahead)) }
                }
                var silent = 0.0
                while silent < pause, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024) {
                    buffer.frameLength = 1024
                    transcriber.append(buffer, at: length + silent)
                    silent += 1024 / rate
                    let ahead = length + silent - Date().timeIntervalSince(began)
                    if ahead > 0, !atOnce { try await Task.sleep(for: .seconds(ahead)) }
                }
                let (speech, wait) = await timed { () -> [SpeechSegment] in
                    await transcriber.waitUntilReady(timeout: 4) ? await transcriber.finish() : []
                }
                let text = speech.map(\.text).joined(separator: " ")
                let key = "\(name) \(pause)", same = texts[key].map { $0 == text ? "same words" : "other words: \(text)" } ?? "\(text.count) letters"
                texts[key] = texts[key] ?? text
                say("\(name), \(atOnce ? "heard all at once, " : "")stop \(pause) s after the last word, \(early ? "starting early" : "as before"): \(ms(wait)) wait, \(same)")
                try await Task.sleep(for: .milliseconds(300))
            }
        }
        CohereBackend.guesses = true

        guard UserDefaults.standard.bool(forKey: "rewrite") else { return }
        say("rewrite: \(Rewriter.whyNot ?? "ready")")
        guard Rewriter.isReady else { return }
        let style = WritingStyle()
        let heard = [
            "can you move the meeting to three thirty tomorrow",
            "hey so i was looking at the settings page and um i think the save button should be on the right side also the spacing between the two sections looks a bit off can you make it sixteen points instead of twelve thanks",
        ]
        for round in 1...2 {
            for text in heard {
                let (better, took) = await timed { await Rewriter.rewrite(text, style: style) }
                say("rewrite \(round), \(text.split(separator: " ").count) words: \(ms(took))\(better == nil ? ", no answer" : "")")
            }
        }
        await Rewriter.warmUp()
        try await Task.sleep(for: .seconds(2))
        for text in heard {
            let (better, took) = await timed { await Rewriter.rewrite(text, style: style) }
            say("rewrite after warming up, \(text.split(separator: " ").count) words: \(ms(took))\(better == nil ? ", no answer" : "")")
        }
    }

    static func samples(of path: String) throws -> [Float] {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        var converter = AudioConverterBox(outputFormat: SpeechSound.format), out: [Float] = []
        while file.framePosition < file.length, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) {
            try file.read(into: buffer, frameCount: 4096)
            if let small = converter.convert(buffer) { out += SpeechSound(small, at: 0).samples }
        }
        return out
    }
}
