import AppKit
import Carbon
import Observation
import SwiftUI

/// Shows a shortcut. Click it and press another one, esc to keep it, or delete to have none.
struct ShortcutField: View {
    let action: Shortcuts.Action
    private var shortcuts: Shortcuts { .shared }
    @State private var typing = ShortcutTyping()

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Button { typing.isOn ? typing.stop() : typing.start(action) } label: {
                Text(typing.isOn ? typing.held.isEmpty ? "Press keys…" : typing.held : shortcuts.set[action]?.label ?? "None")
                    .font(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit()
                    .foregroundStyle(typing.isOn || shortcuts.set[action] == nil ? .secondary : .primary)
                    .frame(width: 104, height: 22)
                    .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(typing.isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.12)), lineWidth: typing.isOn ? 2 : 0.5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Click, then press the new shortcut. Esc keeps this one, delete removes it.")
            .accessibilityLabel("\(action.title): \(shortcuts.set[action]?.label ?? "none")").accessibilityHint("Press to change it")
            if let no = typing.objection { Text(no).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
        .onDisappear { typing.stop() }
    }
}

/// Listens for a new shortcut. Fillm's own are off until then.
@MainActor @Observable
final class ShortcutTyping {
    private(set) var isOn = false
    /// The modifiers that are down.
    private(set) var held = ""
    private(set) var objection: String?
    private static weak var current: ShortcutTyping?
    @ObservationIgnored private var action = Shortcuts.Action.record
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var resigned: (any NSObjectProtocol)?
    /// A modifier that could be meant by itself, until anything else is pressed.
    @ObservationIgnored private var lone: Int?

    func start(_ action: Shortcuts.Action) {
        Self.current?.stop()
        Self.current = self
        (self.action, objection, held, lone, isOn) = (action, nil, "", nil, true)
        Shortcuts.shared.pause(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown]) { [weak self] e in
            // A click has no key code, and asking for it fails.
            let type = e.type, flags = e.modifierFlags, code = type == .keyDown || type == .flagsChanged ? Int(e.keyCode) : 0
            return MainActor.assumeIsolated { self?.handle(type, flags, keyCode: code) } == true ? nil : e
        }
        resigned = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    func stop() {
        guard isOn else { return }
        isOn = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let resigned { NotificationCenter.default.removeObserver(resigned) }
        (monitor, resigned) = (nil, nil)
        Shortcuts.shared.pause(false)
    }

    /// True if the event was for this.
    func handle(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags, keyCode code: Int) -> Bool {
        switch type {
        case .keyDown:
            lone = nil
            let modifiers = Shortcut.carbon(flags)
            if modifiers == 0, code == kVK_Escape { stop(); return true }
            if modifiers == 0, code == kVK_Delete || code == kVK_ForwardDelete {
                Shortcuts.shared.change(action, to: nil)
                stop()
                return true
            }
            take(Shortcut(keyCode: code, modifiers: modifiers))
            return true
        case .flagsChanged:
            let bits = flags.rawValue, key = LoneKeyMonitor.keys[code]
            let names = [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"), (.function, "fn")].filter { flags.contains($0.0) }.map(\.1)
            held = names.joined()
            if let key, bits & key.bit != 0 {
                lone = names.count == 1 ? code : nil
                if names.count == 1 { held = key.name }
            } else if names.isEmpty, lone == code {
                take(Shortcut(keyCode: code))
            } else {
                if !names.isEmpty || lone != code { lone = nil }
            }
            return true
        default: // A click, which also ends it. On the field itself, its button does.
            lone = nil
            Task { @MainActor [weak self] in self?.stop() }
            return false
        }
    }

    private func take(_ s: Shortcut) {
        held = ""
        lone = nil
        objection = Shortcuts.shared.objection(to: s, for: action)
        if objection != nil { return NSSound.beep() }
        Shortcuts.shared.change(action, to: s)
        stop()
    }
}
