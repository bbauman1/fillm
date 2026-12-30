import AppKit
import ApplicationServices
import Carbon

/// Pastes the copied files into the app the user was in, like dictation apps do.
@MainActor
enum AutoPaste {
    enum Outcome {
        case pasted(appName: String)
        case unavailable
        case needsPermission
        case copiedOnly

        var copied: Bool {
            if case .unavailable = self { return false }
            return true
        }
    }

    /// The app to paste into, read at the moment recording stops.
    static func currentTarget() -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.bundleIdentifier != "com.apple.finder" // pasting there would copy the files into a folder
        else { return nil }
        return app
    }

    /// Call after the files are on the clipboard. With `onlyIfInFront`, it doesn't pull you back
    /// from another app, for when it took a while.
    static func paste(into target: NSRunningApplication?, onlyIfInFront: Bool = false, always: Bool = false, changeCount: Int? = nil, field: AXUIElement? = nil, selection: Selection? = nil) async -> Outcome {
        guard always || Settings.shared.autoPaste else { return .copiedOnly }
        // Checked every time, as it can be turned off while the app runs.
        guard Permissions.canPaste else {
            // The button to turn it on is in the bar once a day. It's always in Settings.
            let last = Settings.shared.offeredAutoPaste
            guard last.map({ Date().timeIntervalSince($0) > 24 * 3600 }) ?? true else { return .copiedOnly }
            Settings.shared.offeredAutoPaste = Date()
            return .needsPermission
        }
        guard let target, !target.isTerminated else { return .copiedOnly }

        if !isFrontmost(target) {
            if onlyIfInFront { return .copiedOnly }
            target.activate()
            try? await Task.sleep(for: .milliseconds(150))
        }
        guard await press(kVK_ANSI_V, in: target, changeCount: changeCount, field: field, selection: selection) else { return .copiedOnly }
        return .pasted(appName: target.localizedName ?? "the app")
    }

    static func press(_ key: Int, in target: NSRunningApplication, changeCount: Int? = nil, field: AXUIElement? = nil, selection: Selection? = nil) async -> Bool {
        // The stop shortcut's own ⌥⇧ would turn ⌘V into another shortcut.
        for _ in 0..<20 where !NSEvent.modifierFlags.isDisjoint(with: [.command, .option, .shift, .control]) {
            try? await Task.sleep(for: .milliseconds(50))
        }
        // Never paste into a different app than the one that was in front.
        guard !Task.isCancelled, selection?.stillSelected(in: target) != false,
              field == nil || field == focus(in: target),
              changeCount == nil || Output.pasteboard.changeCount == changeCount,
              isFrontmost(target), NSEvent.modifierFlags.isDisjoint(with: [.command, .option, .shift, .control]),
              let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: false)
        else { return false }
        down.flags = .maskCommand
        // End the synthetic shortcut with Command released. Leaving it set can
        // make the next paste wait for a modifier the user never pressed.
        up.flags = []
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    /// Whether there's a text field to paste into. Some apps don't tell, so then it's no.
    static func isTyping(in app: NSRunningApplication?) -> Bool {
        guard Permissions.canPaste, let app else { return false }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.3)
        var focused: CFTypeRef?, role: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedUIElementAttribute as CFString, &focused) == .success, let focused,
              AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXRoleAttribute as CFString, &role) == .success, let role = role as? String else { return false }
        return [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role)
    }

    static func focus(in app: NSRunningApplication) -> AXUIElement? {
        let target = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(target, 0.1)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(target, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func isFrontmost(_ app: NSRunningApplication) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }
}
