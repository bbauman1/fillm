import AppKit
import ScreenCaptureKit

/// Keeps all of our own windows out of the video (controls, menus, cards), except the
/// overlay with the cursor ring and the ink. Setup and Settings are in it if they were open
/// when the recording started, as you may want to show them.
enum CaptureFilter {
    /// What can be captured. A window that was only just shown may not be listed yet, so
    /// this looks again for up to a second.
    static func content(waitingFor window: NSWindow) async throws -> SCShareableContent {
        let id = await CGWindowID(window.windowNumber)
        var content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        for _ in 0..<20 where !content.windows.contains(where: { $0.windowID == id }) {
            try await Task.sleep(for: .milliseconds(50))
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
        return content
    }

    @MainActor
    static func make(display: SCDisplay, content: SCShareableContent, overlay: NSWindow) -> SCContentFilter {
        let pid = ProcessInfo.processInfo.processIdentifier, id = CGWindowID(overlay.windowNumber)
        let own = content.applications.filter { $0.processID == pid }
        guard !own.isEmpty, let window = content.windows.first(where: { $0.windowID == id }) else {
            // Better to have our controls in the video than no cursor and ink.
            NSLog("Fillm: overlay not listed, so our windows will be in the video")
            return SCContentFilter(display: display, excludingWindows: [])
        }
        // The controls float above other windows, these don't.
        let ours = content.windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.windowID != id }
        return SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [window] + ours)
    }

    /// Takes a still with the overlay and another window of ours on screen, to see that only
    /// the overlay and setup are in it: `open -n "Fillm.app" --args --check-capture <png>`
    @MainActor
    static func check(writingTo url: URL) async throws {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let overlay = OverlayController(screen: screen)
        overlay.show()
        let controls = FloatingBar(screen: screen, onDraw: {}, onClear: {}, onStop: {})
        controls.show()
        let setup = SetupWindow(model: SetupModel(step: .welcome, live: false)) {}
        setup.window.orderFrontRegardless()
        defer { overlay.close(); controls.close(); setup.window.close() }
        let content = try await content(waitingFor: overlay.panel)
        guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let display = content.displays.first(where: { $0.displayID == id }) else { return }
        try await Task.sleep(for: .milliseconds(400))
        let config = SCStreamConfiguration()
        config.width = display.width
        config.height = display.height
        let image = try await SCScreenshotManager.captureImage(contentFilter: make(display: display, content: content, overlay: overlay.panel), configuration: config)
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }
}
