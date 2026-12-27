import AppKit
import ApplicationServices
import Carbon

@MainActor
enum Selection {
    static func text(in app: NSRunningApplication?) async -> String? {
        guard Permissions.canPaste, let app, !app.isTerminated else { return nil }
        if let told = told(by: app) { return told }
        return await copied(from: app)
    }

    private static func told(by app: NSRunningApplication) -> String? {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.5)
        var focused: CFTypeRef?, text: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedUIElementAttribute as CFString, &focused) == .success, let focused,
              AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSelectedTextAttribute as CFString, &text) == .success else { return nil }
        return clean(text as? String)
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
