import AVFoundation

/// Checks of the speech models, without recording.
@MainActor
enum SpeechCheck {
    /// Plays files into the transcriber as if you said them, and measures the wait once they end:
    /// `--transcribe-check <json> [-fast YES] <audio>…`
    static func transcribe(writingTo url: URL) async throws {
        let fast = UserDefaults.standard.bool(forKey: "fast"), files = CommandLine.arguments.dropFirst(3).filter { $0.hasPrefix("/") }
        CohereModel.shared.load()
        var out: [[String: Any]] = []
        for path in files {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path)), rate = file.processingFormat.sampleRate
            let model = "\(CohereModel.shared.state)"
            let transcriber = LiveTranscriber()
            Task { await transcriber.prepare() }
            let began = Date()
            while file.framePosition < file.length, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024) {
                let time = Double(file.framePosition) / rate
                try file.read(into: buffer, frameCount: 1024)
                transcriber.append(buffer, at: time)
                let ahead = time - Date().timeIntervalSince(began)
                if !fast, ahead > 0 { try await Task.sleep(for: .seconds(ahead)) }
            }
            let stopped = Date()
            let ready = await transcriber.waitUntilReady(timeout: 4)
            let speech = ready ? await transcriber.finish() : []
            out.append(["file": path, "model": model, "wait": Date().timeIntervalSince(stopped), "failure": transcriber.failure ?? (ready ? "" : "not ready"),
                        "note": transcriber.note ?? "", "text": speech.map(\.text).joined(separator: " "),
                        "lines": speech.map { ["start": $0.start, "end": $0.end, "text": $0.text] as [String: Any] }])
            try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: url)
        }
    }

    /// Hands over a file as fast as you'd say it.
    static func play(_ file: AVAudioFile, into transcriber: LiveTranscriber, clock: @escaping @Sendable () -> TimeInterval) {
        let began = clock(), rate = file.processingFormat.sampleRate
        Task.detached {
            while file.framePosition < file.length, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024) {
                let time = began + Double(file.framePosition) / rate
                guard (try? file.read(into: buffer, frameCount: 1024)) != nil else { return }
                transcriber.append(buffer, at: time)
                if time > clock() { try? await Task.sleep(for: .seconds(time - clock())) }
            }
        }
    }

    /// Records the screen with a sound file as the voice, and leaves the recording in the caches folder:
    /// `--check-recording <log> <audio> -silenceAudio NO`
    static func recording(writingTo url: URL) async throws {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[3]))
        RecordingSession.voice = file
        CohereModel.shared.load()
        let model = "\(CohereModel.shared.state)", session = RecordingSession(microphone: true)
        try await session.start()
        try await Task.sleep(for: .seconds(Double(file.length) / file.processingFormat.sampleRate))
        let stopped = Date()
        let recording = await session.stop()
        session.bar.close()
        try "\(model), \(Date().timeIntervalSince(stopped)) s after stop, \(recording?.folder.path ?? "nothing"), problem: \(session.transcriptionProblem ?? "none")\n\(session.spokenWords)\n"
            .write(to: url, atomically: true, encoding: .utf8)
    }

    /// Writes down what setup would show while the model is downloaded: `--model-check <log>`
    static func model(writingTo url: URL) async throws {
        var log = "", last = "", began = Date()
        CohereModel.shared.load()
        began = Date()
        // As if Retry was clicked a few times: `-retries 3`
        Task {
            for _ in 0..<UserDefaults.standard.integer(forKey: "retries") {
                try? await Task.sleep(for: .milliseconds(1500))
                CohereModel.shared.download()
            }
        }
        while Date().timeIntervalSince(began) < 900 {
            let now = SpeechStatus.now.map { $0.text + ($0.detail.map { " (\($0))" } ?? "") } ?? "nothing"
            if now != last {
                last = now
                log += String(format: "%6.1f s  %@\n", Date().timeIntervalSince(began), now)
                try log.write(to: url, atomically: true, encoding: .utf8)
            }
            if CohereModel.shared.state == .ready { break }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
