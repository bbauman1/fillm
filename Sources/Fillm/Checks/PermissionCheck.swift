import AppKit
import AVFoundation
import ScreenCaptureKit

/// Goes through recording with permissions missing, denied and taken away, without asking macOS for any of them.
/// Use a copy of the app with another ID, so that it has its own settings: scripts/permission-check.sh
@MainActor
enum PermissionCheck {
    static func run(writingTo folder: URL, delegate: AppDelegate) async throws {
        guard Bundle.main.bundleIdentifier == "app.fillm.check" else { throw RecorderError.writer("Run scripts/permission-check.sh") }
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        Output.cacheRoot = folder.appendingPathComponent("recordings")
        Output.pasteboard = NSPasteboard(name: .init("app.fillm.check"))
        Settings.shared.silenceAudio = false
        let all = Permissions(microphone: .authorized, hasMicrophone: true, screen: true, accessibility: false)
        var lines: [String] = [], asked: [String] = [], answer = ""
        delegate.ask = { alert in
            asked.append("\"\(alert.messageText)\" \(alert.informativeText.replacingOccurrences(of: "\n", with: " ")) [\(alert.buttons.map(\.title).joined(separator: " | "))]")
            if alert.messageText == "The recording stopped early" {
                let until = Date().addingTimeInterval(0.6)
                while Date() < until { RunLoop.current.run(mode: .modalPanel, before: until) }
                let shows = delegate.resultBar?.view.shows
                asked.append(shows == .result ? "ok   the pill shows the result while this is up" : "FAIL the pill shows \(shows.map { "\($0)" } ?? "nothing") while this is up")
            }
            let i = alert.buttons.firstIndex { $0.title == answer } ?? alert.buttons.count - 1
            return .init(NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + i)
        }
        func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        /// Waits for it to be done, and says how long that took.
        func settle(_ limit: Double = 40) async -> String {
            let start = Date()
            while delegate.state.contains("busy") || delegate.state.contains("recording"), Date().timeIntervalSince(start) < limit { await pause(0.05) }
            let hangs = delegate.state.contains("busy") || delegate.state.contains("recording")
            return hangs ? "HANGS" : String(format: "%.1fs", Date().timeIntervalSince(start))
        }
        func note(_ name: String, _ what: String = "") {
            let text = Output.pasteboard.string(forType: .string) ?? ""
            let files = (Output.pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? [])
            let transcript = files.first { $0.pathExtension == "md" }.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? text
            lines.append("## \(name)\n\(what)\n  now: \(delegate.state.isEmpty ? "idle" : delegate.state)\n  asked: \(asked.joined(separator: " / "))\n  opened: \(Permissions.pretendedToOpen.map(\.rawValue))\n  copied: \(files.count) files; \(transcript.components(separatedBy: "\n").last { $0.hasPrefix("Note:") } ?? "no note")\n  menu: \(delegate.menuTitles.prefix(2))\n  folders: \((try? fm.contentsOfDirectory(atPath: Output.cacheRoot.path))?.count ?? 0)")
            asked = []
            Permissions.pretendedToOpen = []
            Output.pasteboard.clearContents()
            delegate.closeEverything()
            try? fm.removeItem(at: Output.cacheRoot)
        }
        let capture: RecordingSession.Pretend = { try await $0.pretend(to: $1, preset: .balanced, sound: $2) }
        func record(_ seconds: Double = 1.5) async -> String {
            delegate.toggleRecording()
            await pause(seconds)
            let during = delegate.state
            delegate.toggleRecording()
            return "  while recording: \(during), stopped in \(await settle())"
        }
        RecordingSession.pretend = capture

        Permissions.pretended = Permissions(microphone: .notDetermined, hasMicrophone: true, screen: false, accessibility: false)
        delegate.toggleRecording(); await pause(0.3); note("nothing asked yet, setup skipped")
        var p = all; p.screen = false; Permissions.pretended = p
        delegate.toggleRecording(); await pause(0.3); note("screen recording off")
        p = all; p.microphone = .denied; Permissions.pretended = p
        answer = "Cancel"; delegate.toggleRecording(); await pause(0.3); note("microphone off, cancel")
        answer = "Open System Settings"; delegate.toggleRecording(); await pause(0.3); note("microphone off, open settings")
        answer = "Record Without Voice"; note("microphone off, record without voice", await record())
        Settings.shared.recordWithoutVoice = true; note("microphone off, always without voice", await record())
        Settings.shared.recordWithoutVoice = false
        p.microphone = .restricted; Permissions.pretended = p
        answer = "Cancel"; delegate.toggleRecording(); await pause(0.3); note("microphone not allowed on this Mac")
        p = all; p.hasMicrophone = false; Permissions.pretended = p
        answer = "Record Without Voice"; note("no microphone plugged in", await record())

        // Voice notes, which must not care about Screen Recording
        func voiceNote(_ name: String, press: Bool = true) async {
            delegate.toggleVoiceNote()
            await pause(1)
            let during = delegate.state, menu = delegate.menuTitles.prefix(3)
            if press { delegate.toggleVoiceNote() }
            for _ in 0..<400 where delegate.state.contains("busy") || delegate.state.contains("note") { await pause(0.05) }
            note("voice note: \(name)", "  while recording: \(during), \(menu)\n  text: \(Output.pasteboard.string(forType: .string) ?? "nothing copied")")
        }
        for (name, change) in [("microphone never asked", { $0.microphone = .notDetermined }), ("microphone off", { $0.microphone = .denied }),
                               ("microphone not allowed", { $0.microphone = .restricted }), ("no microphone", { $0.hasMicrophone = false })] as [(String, (inout Permissions) -> Void)] {
            p = all; p.screen = false; change(&p); Permissions.pretended = p
            answer = "Open System Settings"
            await voiceNote(name, press: false)
        }
        // Silence, so that nothing is heard.
        if let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1), let quiet = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000) {
            quiet.frameLength = 48_000
            let url = folder.appendingPathComponent("silence.caf")
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: quiet)
            VoiceNoteSession.voice = try AVAudioFile(forReading: url)
            p = all; p.screen = false; Permissions.pretended = p
            await voiceNote("nothing said, screen recording off")
        }

        Permissions.pretended = all
        Settings.shared.offeredAutoPaste = nil
        note("everything on but pasting, nothing said", await record())
        note("the same, again the same day", await record())
        RecordingSession.pretend = { r, u, _ in try await r.pretend(to: u, preset: .balanced, sound: false) }
        note("microphone sends nothing", await record())
        RecordingSession.pretend = capture
        delegate.toggleRecording(); await pause(1)
        p = all; p.microphone = .denied; Permissions.pretended = p
        delegate.toggleRecording(); note("microphone turned off while recording", "  stopped in \(await settle())")

        Permissions.pretended = all
        let gone = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.systemStoppedStream.rawValue, userInfo: [NSLocalizedDescriptionKey: "The stream was stopped by the system"])
        for (name, delay) in [("capture dies after 1.5 s", 1.5), ("capture dies right away", 0.0)] {
            RecordingSession.pretend = { r, u, s in
                try await capture(r, u, s)
                if delay == 0 { r.onError?(gone); await pause(0.3) } else { Task { await pause(delay); r.onError?(gone) } }
            }
            delegate.toggleRecording(); await pause(delay + 0.5); note(name, "  stopped in \(await settle())")
        }
        p = all
        RecordingSession.pretend = { r, u, s in
            try await capture(r, u, s)
            Task { await pause(1.5); Permissions.pretended?.screen = false; r.onError?(gone) }
        }
        answer = "Turn It On…"
        delegate.toggleRecording(); await pause(2); note("screen recording turned off while recording", "  stopped in \(await settle())")
        Permissions.pretended = all
        RecordingSession.pretend = { _, _, _ in throw NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue, userInfo: [NSLocalizedDescriptionKey: "The user declined TCCs"]) }
        delegate.toggleRecording(); await pause(0.5); note("macOS refuses although it says it's on", "  over in \(await settle())")
        RecordingSession.pretend = { _, _, _ in await pause(6) }
        delegate.toggleRecording(); await pause(1); delegate.toggleRecording()
        let early = delegate.state
        await pause(1.5); delegate.toggleRecording()
        let late = delegate.state
        await pause(5); note("start hangs", "  pressed after 1 s: \(early), after 2.5 s: \(late.isEmpty ? "idle" : late)")
        RecordingSession.pretend = capture
        note("and then a normal recording", await record())
        try ShortcutCheck.run(defaults: "app.fillm.check.shortcuts", lines: &lines)
        try lines.joined(separator: "\n\n").write(to: folder.appendingPathComponent("permission-check.txt"), atomically: true, encoding: .utf8)
    }
}
