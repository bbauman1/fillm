import AppKit
import ApplicationServices
import Carbon

/// Pastes the copied files into the app the user was in, like dictation apps do.
@MainActor
enum AutoPaste {
    enum Outcome {
        case pasted(appName: String)
        case promptOnly
        case needsPermission
        case copiedOnly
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
    static func paste(into target: NSRunningApplication?, onlyIfInFront: Bool = false, always: Bool = false, changeCount: Int? = nil, field: AXUIElement? = nil) async -> Outcome {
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
        guard await press(kVK_ANSI_V, in: target, changeCount: changeCount, field: field) else { return .copiedOnly }
        return .pasted(appName: target.localizedName ?? "the app")
    }

    static func press(_ key: Int, in target: NSRunningApplication, changeCount: Int? = nil, field: AXUIElement? = nil) async -> Bool {
        // The stop shortcut's own ⌥⇧ would turn ⌘V into another shortcut.
        for _ in 0..<20 where !NSEvent.modifierFlags.isDisjoint(with: [.command, .option, .shift, .control]) {
            try? await Task.sleep(for: .milliseconds(50))
        }
        // Never paste into a different app than the one that was in front.
        guard field == nil || field == focus(in: target),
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

    // A paste into the timeline in T3 Code can focus its composer. Only follow
    // that transition if the destination actually contains the pasted prompt.
    static func attachmentField(in app: NSRunningApplication, from original: AXUIElement, prompt: String) -> AXUIElement? {
        guard let current = focus(in: app) else { return nil }
        if current == original { return current }
        guard app.bundleIdentifier == RecordingShare.t3Bundle else { return nil }
        func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
            return value
        }
        AXUIElementSetMessagingTimeout(original, 0.1)
        AXUIElementSetMessagingTimeout(current, 0.1)
        guard attribute(original, kAXRoleAttribute) as? String == "AXWebArea",
              attribute(current, kAXRoleAttribute) as? String == kAXTextAreaRole,
              let before = attribute(original, kAXWindowAttribute),
              let after = attribute(current, kAXWindowAttribute), CFEqual(before, after),
              let value = attribute(current, kAXValueAttribute) as? String,
              containsPrompt(value, prompt: prompt) else { return nil }
        return current
    }

    static func containsPrompt(_ value: String, prompt: String) -> Bool {
        // Rich editors can add paragraph breaks or use nonbreaking spaces.
        func normalized(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let expected = normalized(prompt)
        return !expected.isEmpty && normalized(value).contains(expected)
    }

    static func isFrontmost(_ app: NSRunningApplication) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }
}
