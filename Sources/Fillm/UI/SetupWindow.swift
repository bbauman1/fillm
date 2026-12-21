import AppKit
import SwiftUI

@MainActor
final class SetupWindow: NSObject, NSWindowDelegate {
    let model: SetupModel
    let window: ClosableWindow
    /// The steps in a corner, while recording.
    private(set) var corner: FloatingPanel?
    private var moving: Task<Void, Never>?
    private let onClose: () -> Void

    init(model: SetupModel, onClose: @escaping () -> Void) {
        self.model = model
        self.onClose = onClose
        window = ClosableWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 560), styleMask: [.titled, .closable, .fullSizeContentView],
                                backing: .buffered, defer: false)
        super.init()
        window.title = "Fillm Setup"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        let content = NSHostingView(rootView: SetupView(model: model))
        content.safeAreaRegions = [] // it goes up behind the title bar
        window.contentView = content
        window.delegate = self
        window.center()
        model.onSettings = { [weak self] in self?.moveAside(for: $0) }
        model.onAllowed = { [weak self] in self?.show() }
    }

    /// Next to System Settings once that's open, if there's room. Otherwise it stays behind it.
    private func moveAside(for kind: Permissions.Kind) {
        moving?.cancel()
        moving = Task { @MainActor [weak self] in
            var prompted = false, moved = false
            // Long enough to read macOS's prompt first.
            for _ in 0..<400 {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self, self.window.isVisible else { return }
                // Only what was clicked: the microphone's button must never show the prompt about the screen.
                let prompt = kind == .screen && Permissions.screenPromptIsOpen
                if prompt, !prompted { Permissions.bringPromptForward() }
                prompted = prompt
                guard !moved, let settings = Self.frame(of: "com.apple.systempreferences"), settings.intersects(self.window.frame),
                      let area = (NSScreen.screens.first { $0.frame.intersects(settings) })?.visibleFrame else { continue }
                let size = self.window.frame.size, gap: CGFloat = 16
                let right = settings.maxX + gap, left = settings.minX - gap - size.width
                guard let x = right + size.width <= area.maxX ? right : left >= area.minX ? left : nil else { continue }
                let y = max(area.minY, min(settings.maxY, area.maxY) - size.height)
                self.window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
                moved = true
            }
        }
    }

    /// Another app's window. Where it is needs no permission, only what's in it does.
    static func frame(of app: String) -> NSRect? { windows(of: app).first?.frame }

    static func windows(of app: String) -> [(id: Int, frame: NSRect)] {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: app).first?.processIdentifier,
              let top = NSScreen.screens.first?.frame.maxY,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return windows.compactMap { w in
            guard w[kCGWindowOwnerPID as String] as? pid_t == pid, w[kCGWindowLayer as String] as? Int == 0, let id = w[kCGWindowNumber as String] as? Int,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: bounds), r.height > 100 else { return nil }
            return (id, NSRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height))
        }
    }

    /// Out of the way while recording, with only the steps in a corner. They let clicks and drawings
    /// through, and like the bar they aren't in the video.
    func makeRoom(on screen: NSScreen) {
        corner?.orderOut(nil)
        window.orderOut(nil)
        let panel = FloatingPanel(CornerGuide(model: model)), size = NSSize(width: 430, height: 180), area = screen.visibleFrame
        panel.ignoresMouseEvents = true
        panel.setFrame(NSRect(x: area.maxX - size.width, y: area.maxY - size.height, width: size.width, height: size.height), display: false)
        if !Settings.shared.isInvisible { panel.orderFrontRegardless() }
        corner = panel
    }

    func comeBack() {
        guard corner != nil else { return }
        corner?.orderOut(nil)
        corner = nil
        show()
    }

    func show() {
        if Settings.shared.isInvisible {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            return window.orderBack(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // When macOS reopens the app, System Settings may stay the active one, and this would be behind it.
        window.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        corner?.orderOut(nil)
        corner = nil
        model.close()
        onClose()
    }
}
