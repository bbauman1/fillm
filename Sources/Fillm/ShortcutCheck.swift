import AppKit
import Carbon

/// Changes shortcuts with made-up key events, in settings of its own.
@MainActor
enum ShortcutCheck {
    /// Without any window, input or clipboard: scripts/shortcut-check.sh
    static func run(writingTo url: URL) throws {
        Permissions.pretended = Permissions(microphone: .authorized, hasMicrophone: true, screen: true, accessibility: true)
        var lines: [String] = []
        try run(defaults: "app.fillm.check.shortcuts", lines: &lines)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    static func run(defaults suite: String, lines: inout [String]) throws {
        var out = ["## shortcuts"]
        func note(_ what: String, _ ok: Bool) { out.append("\(ok ? "ok  " : "FAIL") \(what)") }
        defer { lines.append(out.joined(separator: "\n")) }
        guard let own = UserDefaults(suiteName: suite) else { throw CocoaError(.featureUnsupported) }
        own.removePersistentDomain(forName: suite)
        defer { own.removePersistentDomain(forName: suite) }

        /// Right ⌘ as macOS tells it, up to what the voice note does. Steps of 0.02 s, like the monitor's timer.
        /// `keys` are the times of other key presses, and `knows` is whether macOS also says that a modifier is down.
        func notes(_ down: [ClosedRange<TimeInterval>], keys: [TimeInterval] = [], bits: UInt = 0x10, others: ClosedRange<TimeInterval>? = nil,
                   running: Bool = false, knows: Bool = true, missesRelease: Bool = false) -> [VoiceNoteKey.Step] {
            let m = LoneKeyMonitor()
            var voice = VoiceNoteKey(), isRunning = running, all: [VoiceNoteKey.Step] = [], t = 0.0, last: UInt = 0
            func isDown() -> Bool { down.contains { $0.contains(t) } }
            func flags() -> UInt {
                (isDown() ? NSEvent.ModifierFlags.command.rawValue | bits : 0) | (others?.contains(t) == true ? NSEvent.ModifierFlags.shift.rawValue | 0x2 : 0)
            }
            m.clock = { t }
            m.modifiersNow = { knows ? NSEvent.ModifierFlags(rawValue: flags()) : [] }
            m.presses = { UInt32(keys.count { $0 <= t }) }
            m.watch([54: {
                guard let step = voice.step($0, isRunning: isRunning, canStart: true) else { return }
                isRunning = step == .start
                all.append(step)
            }], listens: false)
            while t < 4 {
                let now = flags()
                if now != last, now != 0 || !missesRelease { m.changed(now) } else { m.poll() }
                last = now
                t += 0.02
            }
            m.watch([:])
            return all
        }
        let twice: [ClosedRange<TimeInterval>] = [0.1...0.19, 0.3...0.39]
        for knows in [true, false] {
            let how = knows ? "" : ", when macOS doesn't confirm it"
            note("one tap does nothing\(how)", notes([0.1...0.19], knows: knows) == [])
            note("two taps start a note\(how)", notes(twice, knows: knows) == [.start])
            note("one tap ends it\(how)", notes([0.1...0.19], running: true, knows: knows) == [.stop])
            note("two taps, then one\(how)", notes(twice + [2...2.09], knows: knows) == [.start, .stop])
            note("two taps end a note without starting another\(how)", notes(twice, running: true, knows: knows) == [.stop])
            note("two taps, twice\(how)", notes(twice + [2...2.09, 2.2...2.29], knows: knows) == [.start, .stop])
            note("held, it lasts that long\(how)", notes([0.1...2], knows: knows) == [.start, .stop])
            note("left ⌘ does nothing\(how)", notes(twice + [1...2.5], bits: 0x8, knows: knows) == [] && notes(twice + [1...2.5], bits: 0x8, running: true, knows: knows) == [])
            note("both ⌘ do nothing\(how)", notes(twice, bits: 0x18, knows: knows) == [])
            let times = Array(stride(from: 0.12, through: 0.48, by: 0.02))
            note("⌘C at any speed does nothing\(how)", times.allSatisfy { notes([0.1...0.5], keys: [$0], knows: knows) == [] })
            note("nor does it end a note\(how)", times.allSatisfy { notes([0.1...0.5], keys: [$0], running: true, knows: knows) == [] })
            note("⌘C ⌘V quickly does nothing\(how)", notes(twice, keys: [0.14, 0.34], knows: knows) == [] && notes(twice, keys: [0.14, 0.34], running: true, knows: knows) == [])
            note("a tap, then ⌘C\(how)", notes(twice, keys: [0.34], knows: knows) == [] && notes(twice, keys: [0.14], knows: knows) == [])
            note("⌘C after a pause takes it back\(how)", notes([0.1...1.2], keys: [0.9], knows: knows) == [.start, .discard])
            note("⌘C after a long pause doesn't end a note that was running\(how)", notes([0.1...3], keys: [2.5], running: true, knows: knows) == [])
        }
        note("a letter between two taps", notes(twice, keys: [0.24]) == [])
        note("two taps too far apart", notes([0.1...0.19, 0.5...0.59]) == [])
        note("two slow taps", notes([0.1...0.35, 0.42...0.7]) == [])
        note("with another modifier first, or later", notes(twice, others: 0...0.6) == [] && notes([0.1...0.3], others: 0.2...0.25, running: true) == [])
        note("a key long into a hold keeps what was said", notes([0.1...3], keys: [2.1]) == [.start, .stop])
        note("a release that macOS didn't tell about", notes([0.1...1], missesRelease: true) == [.start, .stop])
        var combination = VoiceNoteKey()
        note("⌥⇧V starts and stops", combination.step(.press, isRunning: false, canStart: true) == .start && combination.step(.press, isRunning: true, canStart: true) == .stop
            && combination.step(.press, isRunning: false, canStart: false) == nil)

        let was = Shortcuts.shared, pretended = Permissions.pretended
        defer { Shortcuts.shared = was; Permissions.pretended = pretended; was.pause(false) }
        was.pause(true)
        Permissions.pretended?.accessibility = true
        let s = Shortcuts(defaults: own)
        Shortcuts.shared = s
        s.start(Dictionary(uniqueKeysWithValues: Shortcuts.Action.allCases.map { ($0, { _ in }) }))
        note("the defaults: \(Shortcuts.Action.allCases.compactMap { s.label($0) })", Shortcuts.Action.allCases.map { s.label($0) } == ["⌥⇧R", "right ⌘", "⌥⇧D", "⌥⇧C"])
        func event(_ type: NSEvent.EventType, _ code: Int, _ flags: UInt) -> NSEvent? {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .init(rawValue: flags), timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))
        }
        /// Types something into the field, and says what it's set to and what was wrong.
        func type(_ action: Shortcuts.Action, _ events: [(NSEvent.EventType, Int, NSEvent.ModifierFlags, UInt)]) -> (String?, String?) {
            let typing = ShortcutTyping()
            typing.start(action)
            for e in events { if typing.isOn, let e = event(e.0, e.1, e.2.rawValue | e.3) { _ = typing.handle(e) } }
            typing.stop()
            return (s.set[action]?.label, typing.objection)
        }
        func press(_ code: Int, _ flags: NSEvent.ModifierFlags) -> [(NSEvent.EventType, Int, NSEvent.ModifierFlags, UInt)] { [(.keyDown, code, flags, 0)] }
        let right: [(NSEvent.EventType, Int, NSEvent.ModifierFlags, UInt)] = [(.flagsChanged, 54, .command, 0x10), (.flagsChanged, 54, [], 0)]
        let left: [(NSEvent.EventType, Int, NSEvent.ModifierFlags, UInt)] = [(.flagsChanged, 55, .command, 0x8), (.flagsChanged, 55, [], 0)]
        note("⌃⌥R", type(.record, press(kVK_ANSI_R, [.control, .option])) == ("⌃⌥R", nil))
        note("esc keeps it", type(.record, press(kVK_Escape, [])) == ("⌃⌥R", nil))
        note("a letter alone isn't taken", type(.record, press(kVK_ANSI_R, [])).1 != nil)
        note("nor with shift", type(.record, press(kVK_ANSI_R, .shift)).1 != nil)
        note("nor ⌘C", type(.record, press(kVK_ANSI_C, .command)).1 != nil)
        s.change(.voiceNote, to: Shortcuts.Action.voiceNote.combination)
        note("nor one that's used: \(type(.record, press(kVK_ANSI_V, [.option, .shift])).1 ?? "")", type(.record, press(kVK_ANSI_V, [.option, .shift])) .0 == "⌃⌥R")
        note("F5 alone is", type(.record, press(kVK_F5, .function)) == ("F5", nil))
        note("left ⌘ alone isn't", type(.voiceNote, left) == ("⌥⇧V", nil))
        note("right ⌘ alone is", type(.voiceNote, right) == ("right ⌘", nil) && s.set[.voiceNote] == Shortcut(keyCode: 54))
        note("right ⌃ isn't, as Control draws: \(type(.clear, [(.flagsChanged, 62, .control, 0x2000), (.flagsChanged, 62, [], 0)]).1 ?? "")", s.label(.clear) == "⌥⇧C")
        note("right ⌘ then K is ⌘K", type(.draw, [right[0], (.keyDown, kVK_ANSI_K, .command, 0x10)]) == ("⌘K", nil))
        note("delete leaves none", type(.clear, press(kVK_Delete, [])) == (nil, nil))
        let again = Shortcuts(defaults: own)
        note("they're the same the next time", again.set == s.set && again.set[.clear] == nil && again.set[.voiceNote]?.keyCode == 54)
        Permissions.pretended?.accessibility = false
        s.refresh()
        note("without Accessibility, \(s.label(.voiceNote) ?? "nothing") works instead", s.blocked == [.voiceNote] && s.label(.voiceNote) == "⌥⇧V")
        Permissions.pretended?.accessibility = true
        s.refresh()
        note("and with it, right ⌘ again", s.blocked.isEmpty && s.label(.voiceNote) == "right ⌘")
        s.change(.draw, to: Shortcut(keyCode: kVK_Space, modifiers: UInt32(cmdKey | optionKey)))
        note("⌥⌘Space, which Finder has unless that's turned off, is marked as taken", s.taken.contains(.draw))
        s.restore()
        note("restoring brings back the defaults, and saves nothing", s.isInitial && own.string(forKey: "shortcuts") == nil)
    }
}
