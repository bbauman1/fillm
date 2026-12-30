import AppKit
import Carbon
import Observation

/// A key with modifiers, or one modifier key by itself.
struct Shortcut: Codable, Hashable, Sendable {
    var keyCode: Int
    /// Carbon's. Nothing for a modifier by itself.
    var modifiers: UInt32 = 0

    var isLone: Bool { modifiers == 0 && LoneKeyMonitor.keys[keyCode] != nil }
    var isFunctionKey: Bool { Self.functionKeys[keyCode] != nil }

    /// Like "⌥⇧R" or "right ⌘".
    var label: String {
        if isLone, let key = LoneKeyMonitor.keys[keyCode] { return key.name }
        let symbols = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")].filter { modifiers & UInt32($0.0) != 0 }.map(\.1)
        return symbols.joined() + keyName
    }

    private var keyName: String {
        if let n = Self.functionKeys[keyCode] { return "F\(n)" }
        return Self.named[keyCode]?.name ?? Self.character(keyCode)?.uppercased() ?? "key \(keyCode)"
    }

    /// For a menu item. Nil for a modifier by itself, which menus can't show.
    var menuKey: (key: String, modifiers: NSEvent.ModifierFlags)? {
        if isLone { return nil }
        let key = Self.functionKeys[keyCode].flatMap { UnicodeScalar(NSF1FunctionKey + $0 - 1) }.map { String($0) } ?? Self.named[keyCode]?.key ?? Self.character(keyCode)?.lowercased()
        return key.map { ($0, flags) }
    }

    private var flags: NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { f.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { f.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { f.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { f.insert(.command) }
        return f
    }

    static func carbon(_ f: NSEvent.ModifierFlags) -> UInt32 {
        UInt32((f.contains(.control) ? controlKey : 0) | (f.contains(.option) ? optionKey : 0) | (f.contains(.shift) ? shiftKey : 0) | (f.contains(.command) ? cmdKey : 0))
    }

    private static let functionKeys: [Int: Int] = Dictionary(uniqueKeysWithValues: zip(
        [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20], 1...20))
    private static let named: [Int: (name: String, key: String?)] = [
        kVK_Space: ("Space", " "), kVK_Return: ("↩", "\r"), kVK_Tab: ("⇥", "\t"), kVK_Delete: ("⌫", "\u{8}"), kVK_ForwardDelete: ("⌦", "\u{7F}"), kVK_Escape: ("esc", "\u{1B}"),
        kVK_LeftArrow: ("←", "\u{F702}"), kVK_RightArrow: ("→", "\u{F703}"), kVK_UpArrow: ("↑", "\u{F700}"), kVK_DownArrow: ("↓", "\u{F701}"),
        kVK_Home: ("↖", "\u{F729}"), kVK_End: ("↘", "\u{F72B}"), kVK_PageUp: ("⇞", "\u{F72C}"), kVK_PageDown: ("⇟", "\u{F72D}"),
    ]

    /// What the key types with the keyboard layout that's set now.
    private static func character(_ keyCode: Int) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0, characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { bytes in
            bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress.map {
                UCKeyTranslate($0, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &characters)
            } ?? OSStatus(paramErr)
        }
        let text = String(utf16CodeUnits: characters, count: length)
        return status == noErr && !text.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)).isEmpty ? text : nil
    }
}

/// What each shortcut is set to. Changes work at once.
@MainActor @Observable
final class Shortcuts {
    /// Checks use their own.
    static var shared = Shortcuts()

    enum Action: String, CaseIterable, Sendable {
        case record, area, screenshot, pause, voiceNote, edit, pasteAgain, draw, clear

        var title: String {
            switch self {
            case .record: return "Start and stop recording"
            case .area: return "Record a window or an area"
            case .screenshot: return "Take a screenshot to draw on"
            case .pause: return "Pause and resume recording"
            case .voiceNote: return "Start and stop a voice note"
            case .edit: return "Change selected text by voice"
            case .pasteAgain: return "Paste the last one again"
            case .draw: return "Turn drawing on or off"
            case .clear: return "Clear drawings"
            }
        }

        var initial: Shortcut { self == .voiceNote ? Shortcut(keyCode: kVK_RightCommand) : combination }

        /// Works without Accessibility.
        var combination: Shortcut {
            let key = switch self {
            case .record: kVK_ANSI_R
            case .area: kVK_ANSI_A
            case .screenshot: kVK_ANSI_4
            case .pause: kVK_ANSI_P
            case .voiceNote: kVK_ANSI_V
            case .edit: kVK_ANSI_E
            case .pasteAgain: kVK_ANSI_L
            case .draw: kVK_ANSI_D
            case .clear: kVK_ANSI_C
            }
            return Shortcut(keyCode: key, modifiers: UInt32(optionKey | shiftKey))
        }
    }

    /// One that's missing was cleared.
    private(set) var set: [Action: Shortcut]
    /// Something else has these.
    private(set) var taken: Set<Action> = []
    /// Set to a modifier by itself, which macOS doesn't allow without Accessibility.
    private(set) var blocked: Set<Action> = []

    @ObservationIgnored private var handlers: [Action: (LoneKey.Action) -> Void] = [:]
    @ObservationIgnored private var hotKeys: [Action: UInt32] = [:]
    /// Off while a new one is being typed.
    @ObservationIgnored private var paused = false
    private let defaults: UserDefaults
    private static let key = "shortcuts"

    private let reserved: @MainActor () -> Set<Shortcut>

    init(defaults: UserDefaults = .standard, reserved: @escaping @MainActor () -> Set<Shortcut> = Shortcuts.systemShortcuts) {
        self.reserved = reserved
        self.defaults = defaults
        // Only what was changed is saved. Null means cleared.
        let saved = defaults.string(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Shortcut?].self, from: Data($0.utf8)) } ?? [:]
        set = Action.allCases.reduce(into: [:]) { all, action in
            if let changed = saved[action.rawValue] { all[action] = changed } else { all[action] = action.initial }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.accessibility.api"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                // macOS says so a moment before it's true.
                try? await Task.sleep(for: .milliseconds(500))
                self?.refresh()
            }
        }
    }

    /// The handler gets `.press` for a normal shortcut.
    func start(_ handlers: [Action: (LoneKey.Action) -> Void]) {
        self.handlers = handlers
        register()
    }

    var isInitial: Bool { Action.allCases.allSatisfy { set[$0] == $0.initial } }

    func change(_ action: Action, to shortcut: Shortcut?) {
        set[action] = shortcut
        save()
    }

    func restore() {
        for action in Action.allCases { set[action] = action.initial }
        save()
    }

    private func save() {
        let changed = Action.allCases.filter { set[$0] != $0.initial }
        if changed.isEmpty {
            defaults.removeObject(forKey: Self.key)
        } else if let data = try? JSONEncoder().encode(changed.reduce(into: [String: Shortcut?]()) { $0[$1.rawValue] = .some(set[$1]) }) {
            defaults.set(String(decoding: data, as: UTF8.self), forKey: Self.key)
        }
        register()
    }

    /// After Accessibility may have been turned on or off.
    func refresh() {
        let lone = Action.allCases.contains { set[$0]?.isLone == true }
        if lone, blocked.isEmpty != Permissions.canPaste { register() }
    }

    func pause(_ on: Bool) {
        paused = on
        register()
    }

    private func register() {
        hotKeys.values.forEach(HotKeyCenter.shared.unregister)
        hotKeys = [:]
        var lone: [Int: (LoneKey.Action) -> Void] = [:], taken = Set<Action>(), blocked = Set<Action>()
        defer { LoneKeyMonitor.shared.watch(lone) }
        if paused { return }
        let system = reserved()
        for action in Action.allCases {
            guard let handler = handlers[action], let wanted = set[action] else { continue }
            if wanted.isLone {
                if Permissions.canPaste {
                    lone[wanted.keyCode] = handler
                    continue
                }
                blocked.insert(action)
            }
            guard let s = wanted.isLone ? fallback(action) : wanted else { continue }
            let id = HotKeyCenter.shared.register(keyCode: s.keyCode, modifiers: s.modifiers) { handler(.press) }
            hotKeys[action] = id
            if !HotKeyCenter.shared.isRegistered(id) || system.contains(s) { taken.insert(action) }
        }
        self.taken = taken
        self.blocked = blocked
    }

    /// Works until the wanted one is allowed, unless it's set for something else.
    private func fallback(_ action: Action) -> Shortcut? { set.values.contains(action.combination) ? nil : action.combination }

    /// What works right now.
    func current(_ action: Action) -> Shortcut? { blocked.contains(action) ? fallback(action) : set[action] }
    func label(_ action: Action) -> String? { current(action)?.label }

    // MARK: Checking a new one

    /// Why it can't be used, or nil.
    func objection(to s: Shortcut, for action: Action) -> String? {
        if let other = set.first(where: { $0.value == s && $0.key != action })?.key { return "\(s.label) is already set for “\(other.title)”." }
        if s.isLone {
            let key = Settings.shared.drawKey
            if Settings.shared.holdToDraw || Settings.shared.doubleTapToDraw, LoneKeyMonitor.keys[s.keyCode]?.symbol == key.symbol { return "\(key.title) already draws while you record." }
            return nil
        }
        if s.isFunctionKey { return nil }
        if s.modifiers & UInt32(cmdKey | optionKey | controlKey) == 0 { return "Add ⌘, ⌥ or ⌃, so that you can still type." }
        if s.modifiers == UInt32(cmdKey), [kVK_ANSI_A, kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_Z, kVK_ANSI_S, kVK_ANSI_Q, kVK_ANSI_W].contains(s.keyCode) {
            return "Every app needs \(s.label). Add another modifier."
        }
        return nil
    }

    /// Spotlight, screenshots and so on. Registering still works then, but the shortcut never arrives.
    private static func systemShortcuts() -> Set<Shortcut> {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let all = list?.takeRetainedValue() as? [[String: Any]] else { return [] }
        let mask = UInt32(cmdKey | optionKey | controlKey | shiftKey)
        return Set(all.compactMap { item in
            guard item[kHISymbolicHotKeyEnabled as String] as? Bool == true,
                  let code = item[kHISymbolicHotKeyCode as String] as? Int,
                  let modifiers = item[kHISymbolicHotKeyModifiers as String] as? Int else { return nil }
            return Shortcut(keyCode: code, modifiers: UInt32(truncatingIfNeeded: modifiers) & mask)
        })
    }

    // MARK: In sentences

    /// Like "press ⌥⇧R in any app".
    func how(_ action: Action) -> String {
        guard let s = current(action) else { return "click Fillm in the menu bar" }
        return "\(s.isLone ? "tap" : "press") \(s.label) in any app"
    }

    /// Like "Press ⌥⇧R". Nil if there's no shortcut.
    func press(_ action: Action) -> String? { current(action).map { "\($0.isLone ? "Tap" : "Press") \($0.label)" } }

    /// Like "hold right ⌘". Nil if there's no shortcut.
    var howToStartNote: String? { current(.voiceNote).map { "\($0.isLone ? "hold" : "press") \($0.label)" } }

    /// Like "hold or double-tap Control".
    var howToDraw: String {
        let s = Settings.shared, key = s.drawKey.title
        switch (s.holdToDraw, s.doubleTapToDraw) {
        case (true, true): return "hold or double-tap \(key)"
        case (true, false): return "hold \(key)"
        case (false, true): return "double-tap \(key)"
        case (false, false): return label(.draw).map { "press \($0)" } ?? "click Draw in the bar"
        }
    }

    /// Like "Hold ⌃⇧ and drag to draw a rectangle".
    var howToDrawRectangle: String {
        let s = Settings.shared
        return s.holdToDraw ? "Hold \(s.drawKey.symbol)\(s.drawKey == .function ? " " : "")⇧ and drag to draw a rectangle" : "Hold ⇧ while you drag to draw a rectangle"
    }

    /// The short form, inside the Draw button.
    var drawKeys: String? {
        let s = Settings.shared
        return s.holdToDraw ? "hold \(s.drawKey.symbol)" : s.doubleTapToDraw ? "2× \(s.drawKey.symbol)" : label(.draw)
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// The modifier that draws while recording.
enum DrawModifier: String, CaseIterable, Sendable {
    case control, option, function

    var title: String { self == .function ? "fn" : rawValue.capitalized }
    var symbol: String { self == .control ? "⌃" : self == .option ? "⌥" : "fn" }
    var flag: NSEvent.ModifierFlags { self == .control ? .control : self == .option ? .option : .function }
    /// Pressed along with it, these make it a shortcut. Shift doesn't, as that draws a rectangle. Arrow keys also count as fn, so that's never one of them.
    var others: NSEvent.ModifierFlags { NSEvent.ModifierFlags([.control, .option, .command]).subtracting(flag) }
}
