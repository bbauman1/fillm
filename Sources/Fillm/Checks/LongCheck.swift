import AVFoundation
import Synchronization

/// Accelerated checks with synthetic input only. No real capture, clipboard or speech model.
@MainActor
enum LongCheck {
    static func run(writingTo url: URL) async throws {
        var lines: [String] = []
        func check(_ name: String, _ ok: Bool) {
            lines.append((ok ? "ok   " : "FAIL ") + name)
            try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fillm-day-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let speech = (0..<14_400).map { i in
            SpeechSegment(start: Double(i * 6), end: Double(i * 6 + 5), text: "please um update the settings page and make button \(i) a bit larger.")
        }
        let began = Date()
        let raw = VoiceNote.join(speech.map(\.text))
        let tidy = WritingStyle().apply(to: raw)
        check("a day of text, \(speech.count) phrases in \(Date().timeIntervalSince(began)) s",
              tidy == VoiceNote.join(speech.indices.map { "Please update the settings page and make button \($0) a bit larger." }))

        var style = WritingStyle()
        style.recordings = true
        let cleaning = Date()
        let cleaned = await RecordingSession.clean(speech, using: style)
        check("tidied the screen transcript in \(Date().timeIntervalSince(cleaning)) s, keeping all times and words",
              cleaned.count == speech.count && cleaned.indices.allSatisfy { i in
                  cleaned[i].start == speech[i].start && cleaned[i].end == speech[i].end
                      && cleaned[i].text == "please update the settings page and make button \(i) a bit larger."
              })

        let draft = VoiceDraft(style: WritingStyle()) { _, _ in nil }
        for line in speech { await draft.receive([line], confirmed: true) }
        let result = await draft.finish(raw, using: WritingStyle())
        check("all phrases survive a day of drafts without the rewrite model", result == tidy)

        let fm = FileManager.default, old = Date().addingTimeInterval(-172800)
        for name in ["feedback-old", "voice-recent"] {
            let dir = folder.appendingPathComponent(name)
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            try fm.setAttributes([.creationDate: old, .modificationDate: old], ofItemAtPath: dir.path)
        }
        let recent = folder.appendingPathComponent("voice-recent")
        try Data().write(to: recent.appendingPathComponent("voice-recent.txt"))
        Output.cleanupOld(in: folder, days: 1)
        check("retention starts when the files arrive", fm.fileExists(atPath: recent.path) && !fm.fileExists(atPath: folder.appendingPathComponent("feedback-old").path))

        var frames = speech.indices.map { i in
            Keyframes.Frame(moments: [.init(id: .say(i), lineTime: speech[i].start, frameTime: speech[i].end)])
        }
        frames.insert(.init(moments: [.init(id: .mark(1), lineTime: 12, frameTime: 13)]), at: 2)
        frames.append(.init(moments: [.init(id: .end, lineTime: 86400, frameTime: 86400)]))
        let (kept, skipped) = Keyframes.shortlist(frames, budget: 30)
        check("bound thumbnail reads and retain the mark and end", kept.count <= 122 && kept.count + skipped.count == frames.count
              && kept.contains { $0.primary.id == .mark(1) } && kept.last?.primary.id == .end)

        let video = folder.appendingPathComponent("day.mp4")
        let recorder = Recorder()
        guard let output = try await recorder.pretendMovie(to: video, sound: false) else { return check("save the video", false) }
        let stopped = Date()
        let length = try await AVURLAsset(url: video).load(.duration).seconds
        check("a sparse 24-hour video, \(length) s", abs(length - 86400) < 20)
        let events = (0..<8640).map { TimelineEvent(time: Double($0 * 10), kind: .click(CGPoint(x: 0.4, y: 0.3))) }
        let mask = MotionDetector.Mask(screen: output.size, events: events, cursorSamples: [], inkFade: 3)
        var live = output.motion
        guard let motions = live.finish(duration: output.duration, mask: mask) else { return check("live motion", false) }
        check("found \(motions.count) changes while writing", motions.count == 1440)
        let t = Transcript(duration: output.duration, size: output.size, fps: output.fps, recordedAt: Date(),
                           speech: speech, events: events, cursorSamples: [], transcriptionNote: nil)
        EventLog(t, motions: motions, inkFade: 3).write(to: folder.appendingPathComponent("events.json"))
        let recording = await Output.compact(t, motions: motions, video: video, folder: folder, stem: "day")
        let text = recording.textWithPaths
        check("made \(recording.frameURLs.count) sheets and the timeline in \(Date().timeIntervalSince(stopped)) s after video finalization",
              !recording.frameURLs.isEmpty && text.contains("button 0 ") && text.contains("button 14399 ") && text.contains("1439:54"))
        let restored = try EventLog.read(from: folder.appendingPathComponent("events.json")).restored()
        check("reopened the timeline with the same clicks and words", restored.motions.map(\.click) == motions.map(\.click)
              && restored.transcript.speech.map(\.text) == speech.map(\.text))
        let offline = await MotionDetector.find(in: video, duration: length, screen: output.size, events: events, cursorSamples: [], inkFade: 3)
        check("live motion matches the decoded video", offline.map(\.start) == motions.map(\.start))

        let combined = folder.appendingPathComponent("combined.mp4")
        let writer = Recorder()
        guard try await writer.pretendMovie(to: combined, sound: true) != nil else { return check("save both tracks", false) }
        let movie = AVURLAsset(url: combined)
        let audioTrack = try await movie.loadTracks(withMediaType: .audio).first
        let videoTrack = try await movie.loadTracks(withMediaType: .video).first
        let audioLength = try await audioTrack?.load(.timeRange).duration.seconds ?? 0
        let videoLength = try await videoTrack?.load(.timeRange).duration.seconds ?? 0
        check("both audio and video span three minutes", abs(audioLength - 180) < 0.2 && abs(videoLength - 180) < 0.2)

        let dense = await Task.detached {
            var motion = MotionDetector.Live()
            let size = CGSize(width: 320, height: 200)
            let mask = MotionDetector.Mask(screen: size, events: [], cursorSamples: [], inkFade: 3)
            guard let a = Recorder.pretendFrame(320, 200, .zero, gray: 40),
                  let b = Recorder.pretendFrame(320, 200, .zero, gray: 200) else { return false }
            for i in 0..<864_000 {
                motion.append((i / 100).isMultiple(of: 2) ? a : b, at: Double(i) / 10, mask: mask)
            }
            let changes = motion.finish(duration: 86400, mask: mask)
            return changes?.count == 8639 && changes?.last?.start == 86390
        }.value
        check("24 hours at 10 fps, alternating frames every 10 seconds", dense)

        let count = Mutex(0), backend = CohereBackend()
        let microphone = Microphone { pcm, time in
            count.withLock { n in
                if time == Double(n) / 10 && pcm.frameLength == 4800 { n += 1 }
            }
            backend.append(pcm, at: time)
        }
        await Task.detached {
            for i in 0..<864_000 {
                autoreleasepool {
                    if let buffer = Recorder.pretendSilence(CMTime(value: Int64(i), timescale: 10)) { microphone.receive(buffer) }
                }
            }
        }.value
        let words = await backend.finish()
        check("24 hours of silence, 864,000 microphone buffers in order, no invented speech", count.withLock { $0 } == 864_000 && words.isEmpty)
    }
}
