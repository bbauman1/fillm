import AppKit
import ApplicationServices
import Carbon

@MainActor
struct Selection {
    let text: String
    let app: NSRunningApplication

    var field: AXUIElement?
    var range: NSRange?

    static func read(in app: NSRunningApplication?) async -> Selection? {
        guard Permissions.canPaste, let app, !app.isTerminated else { return nil }
        if let field = AutoPaste.focus(in: app), let selection = selected(in: field, app: app) { return selection }
        guard let text = await copied(from: app) else { return nil }
        // A simulated copy can retrieve text, but cannot prove what's selected later.
        return Selection(text: text, app: app)
    }

    private static func selected(in field: AXUIElement, app: NSRunningApplication) -> Selection? {
        AXUIElementSetMessagingTimeout(field, 0.3)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(field, kAXSelectedTextAttribute as CFString, &value) == .success,
              let text = clean(value as? String) else { return nil }
        var result = Selection(text: text, app: app, field: field)
        var cfRange = CFRange()
        if AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
           let value, CFGetTypeID(value) == AXValueGetTypeID(),
           AXValueGetValue(value as! AXValue, .cfRange, &cfRange) {
            result.range = NSRange(location: cfRange.location, length: cfRange.length)
        }
        return result
    }

    func matches(_ current: Selection) -> Bool {
        guard let range, range.location != NSNotFound, range.location >= 0, range.length > 0 else { return false }
        return field != nil && field == current.field && app.processIdentifier == current.app.processIdentifier
            && text == current.text && range == current.range
    }

    func stillSelected(in target: NSRunningApplication) -> Bool {
        guard let field, field == AutoPaste.focus(in: target),
              let current = Self.selected(in: field, app: target) else { return false }
        return matches(current)
    }

    private static func copied(from app: NSRunningApplication) async -> String? {
        let pb = Output.pasteboard, count = pb.changeCount
        guard await AutoPaste.press(kVK_ANSI_C, in: app) else { return nil }
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(40))
            if pb.changeCount != count { return clean(pb.string(forType: .string)) }
        }
        return nil
    }

    private static func clean(_ text: String?) -> String? {
        text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }
}
