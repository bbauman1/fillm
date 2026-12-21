import AppKit
import AVFoundation
import Carbon
import os

/// Checks voice notes with the real shortcut, clipboard and paste, but with a sound file as the voice.
@MainActor
enum NoteCheck {
    /// Takes over the screen and keyboard for half a minute, so ask whoever uses this Mac first.
    /// `--note-check <log> <audio> <bundle ID to paste into> -silenceAudio NO`, with that app in front and no other
    /// Fillm open. It acts as if Screen Recording was off. Puts back what was on the clipboard.
    static func run(writingTo url: URL, delegate: AppDelegate) async throws {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[3])), target = CommandLine.arguments[4]
        let pb = NSPasteboard.general
        let before = (pb.pasteboardItems ?? []).map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        var log = "", ours = pb.changeCount
        func say(_ s: String) { log += s + "\n"; try? log.write(to: url, atomically: true, encoding: .utf8) }
        Permissions.pretended = Permissions(microphone: .authorized, hasMicrophone: true, screen: false, accessibility: AXIsProcessTrusted())
        CohereModel.shared.load()
        for _ in 0..<600 where CohereModel.shared.state != .ready { try await Task.sleep(for: .milliseconds(100)) }
        VoiceNoteSession.voice = file
        // Not yours
        let suite = "app.fillm.notecheck", own = UserDefaults(suiteName: suite) ?? .standard
        own.removePersistentDomain(forName: suite)
        defer { own.removePersistentDomain(forName: suite) }
        Shortcuts.shared = Shortcuts(defaults: own)
        Shortcuts.shared.change(.voiceNote, to: Shortcuts.Action.voiceNote.combination)
        delegate.registerHotKeys()
        say("model \(CohereModel.shared.state), may paste: \(Permissions.canPaste), shortcut taken: \(Shortcuts.shared.taken.contains(.voiceNote))")
        func inFront() -> Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == target }
        for _ in 0..<50 where !inFront() { try await Task.sleep(for: .milliseconds(100)) }
        guard inFront() else { return say("the target isn't in front, so nothing was done") }

        func settle() async throws {
            let start = Date()
            try await Task.sleep(for: .milliseconds(150))
            while delegate.state.contains("busy") || delegate.state.contains("note"), Date().timeIntervalSince(start) < 40 { try await Task.sleep(for: .milliseconds(20)) }
        }
        let length = Double(file.length) / file.processingFormat.sampleRate
        func take(_ name: String, start: () async throws -> Void, stop: () async throws -> Void) async throws {
            guard inFront() else { return say("\(name): the target isn't in front") }
            delegate.closeEverything()
            file.framePosition = 0
            try await start()
            try await Task.sleep(for: .milliseconds(500))
            say("\n\(name), started: \(delegate.state)\(delegate.menuTitles.prefix(3))")
            try await Task.sleep(for: .seconds(length))
            guard inFront() else { delegate.closeEverything(); return say("another app came to the front") }
            let count = pb.changeCount, stopped = Date()
            guard count == ours else { delegate.closeEverything(); return say("something else was copied meanwhile") }
            try await stop()
            try await settle()
            say(String(format: "done %.2f s after stopping: ", Date().timeIntervalSince(stopped)) + delegate.state)
            say("clipboard: \(pb.changeCount > count ? "\(pb.types?.map(\.rawValue) ?? [])" : "unchanged") \(pb.string(forType: .string) ?? "")")
            if pb.string(forType: .string) == RecordingLibrary.recent().first?.note?.text { ours = pb.changeCount }
            say("recent: \(RecordingLibrary.recent().first?.title ?? "none")")
            try await Task.sleep(for: .milliseconds(600))
        }
        try await take("⌥⇧V", start: { press() }, stop: { press() })

        Shortcuts.shared.change(.voiceNote, to: Shortcut(keyCode: 54))
        say("\nset to \(Shortcuts.shared.label(.voiceNote) ?? "nothing"), blocked: \(Shortcuts.shared.blocked.count)")
        delegate.closeEverything()
        func quiet(_ name: String, _ keys: () async throws -> Void) async throws {
            try await keys()
            try await Task.sleep(for: .milliseconds(400))
            say("\(name): \(delegate.state.isEmpty ? "nothing happened" : delegate.state)")
            if delegate.state.contains("note") { delegate.toggleVoiceNote(); try await settle() }
            delegate.closeEverything()
        }
        func state() -> String {
            "modifiers \(NSEvent.modifierFlags.rawValue), presses \([CGEventSourceStateID.combinedSessionState, .hidSystemState].map { CGEventSource.counterForEventType($0, eventType: .keyDown) })"
        }
        func pause(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }
        try await quiet("left ⌘ tapped") { command(left: true, down: true); try await pause(80); command(left: true, down: false) }
        try await quiet("left ⌘ held for 0.8 s") { command(left: true, down: true); try await pause(800); command(left: true, down: false) }
        try await quiet("right ⌘ with C") {
            say(state()); command(down: true); try await pause(60); say(state()); key(kVK_ANSI_C, [.maskCommand]); try await pause(60); say(state()); command(down: false); try await pause(60); say(state())
        }
        try await quiet("right ⌘ held for 0.5 s, then C") { command(down: true); try await pause(500); key(kVK_ANSI_C, [.maskCommand]); try await pause(60); command(down: false) }
        try await quiet("⌥⇧V, which isn't set now") { press() }
        func tap() async throws { command(down: true); try await pause(80); command(down: false) }
        try await take("right ⌘ tapped twice", start: { try await tap(); try await pause(100); try await tap() }, stop: tap)
        try await take("right ⌘ held", start: { command(down: true); try await pause(500) }, stop: { command(down: false) })
        try await Task.sleep(for: .seconds(1))
        delegate.closeEverything()
        // Not if something else was copied meanwhile.
        guard pb.changeCount == ours else { return say("something else was copied, so the clipboard stays") }
        pb.clearContents()
        if !before.isEmpty { pb.writeObjects(before) }
    }

    private static func press() { key(kVK_ANSI_V, [.maskAlternate, .maskShift]) }

    private static func key(_ code: Int, _ flags: CGEventFlags) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
    }

    /// The Command key itself, with the bit that says which one.
    private static func command(left: Bool = false, down: Bool) {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: left ? 55 : 54, keyDown: down)
        e?.type = .flagsChanged
        e?.flags = down ? CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | (left ? 0x8 : 0x10)) : []
        e?.post(tap: .cghidEventTap)
    }

    /// Listens to the real microphone for 2 seconds. Only writes down that sound came, not what it was.
    static func microphone(writingTo url: URL) async throws {
        struct Heard { var frames = 0, last = 0.0, peak: Float = 0, format = "" }
        let microphone = Microphone(), heard = OSAllocatedUnfairLock(initialState: Heard())
        microphone.onBuffer = { buffer, time in
            let frames = Int(buffer.frameLength), peak = Recorder.peak(buffer), format = "\(buffer.format)"
            heard.withLock {
                $0.frames += frames
                $0.last = time
                $0.peak = max($0.peak, peak)
                $0.format = format
            }
        }
        let began = Date()
        try microphone.start()
        while !microphone.gotSound, Date().timeIntervalSince(began) < 5 { try await Task.sleep(for: .milliseconds(10)) }
        let delay = Date().timeIntervalSince(began)
        try await Task.sleep(for: .seconds(2))
        let elapsed = microphone.elapsed, stopping = Date()
        await microphone.stop()
        let (frames, last, peak, format) = heard.withLock { ($0.frames, $0.last, $0.peak, $0.format) }
        try "first sound after \(delay) s, \(Double(frames) / 48_000) s of sound in \(elapsed) s, last buffer at \(last), heard something: \(peak > 0), \(format), stopped in \(Date().timeIntervalSince(stopping)) s\n"
            .write(to: url, atomically: true, encoding: .utf8)
    }
}
