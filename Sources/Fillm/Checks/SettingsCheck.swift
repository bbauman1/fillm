import AppKit
import ApplicationServices

/// Presses setup's two System Settings buttons and writes down which windows are in front.
/// `open -g -n "Fillm.app" --args --settings-check <folder>`
@MainActor
enum SettingsCheck {
    static func run(writingTo folder: URL) async throws {
        let model = SetupModel(step: .permissions, live: false)
        let setup = SetupWindow(model: model) {}
        setup.show()
        var lines: [String] = []
        func note(_ what: String) {
            lines.append("\(what): screen \(CGPreflightScreenCaptureAccess()), accessibility \(AXIsProcessTrusted())")
            let names = ["Fillm", "System Settings", "universalAccessAuthWarn", "UserNotificationCenter"]
            for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [] {
                guard let name = w[kCGWindowOwnerName as String] as? String, names.contains(name), let b = w[kCGWindowBounds as String] as? [String: Any] else { continue }
                lines.append("  \(name) layer \(w[kCGWindowLayer as String] ?? 0) x \(b["X"] ?? 0) y \(b["Y"] ?? 0) \(b["Width"] ?? 0)x\(b["Height"] ?? 0)")
            }
            // Drawn by the app itself, as there's no Screen Recording yet.
            if let view = setup.window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("settings-check-\(what.replacingOccurrences(of: " ", with: "-")).png"))
            }
        }
        try await Task.sleep(for: .seconds(2))
        note("setup open")
        model.turnOn(.accessibility)
        try await Task.sleep(for: .seconds(5))
        note("paste button")
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first?.hide()
        setup.window.center()
        setup.show()
        try await Task.sleep(for: .seconds(1))
        model.turnOn(.screen)
        try await Task.sleep(for: .seconds(3))
        note("screen button")
        model.turnOn(.screen)
        try await Task.sleep(for: .seconds(4))
        note("screen button again")
        try lines.joined(separator: "\n").write(to: folder.appendingPathComponent("settings-check.txt"), atomically: true, encoding: .utf8)
    }
}
