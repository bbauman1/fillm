import AppKit
import ScreenCaptureKit

/// The ring around the cursor, from the app icon, with a dot in the middle while recording.
/// macOS colors it like the rest of the menu bar.
enum MenuBarIcon {
    static let idle = draw(dot: false), recording = draw(dot: true)

    private static func draw(dot: Bool) -> NSImage {
        // Drawn again for every scale, so it's always sharp.
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            func circle(_ r: CGFloat) -> NSBezierPath { NSBezierPath(ovalIn: NSRect(x: 9 - r, y: 9 - r, width: 2 * r, height: 2 * r)) }
            let ring = circle(6)
            NSColor.black.withAlphaComponent(0.32).setFill()
            ring.fill()
            NSColor.black.setStroke()
            ring.lineWidth = 2.2
            ring.stroke()
            if dot {
                NSColor.black.setFill()
                circle(2.7).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = dot ? "Fillm, recording" : "Fillm"
        return image
    }

    /// Pictures of both in the real menu bar: `open -g -n Fillm.app --args --icon-check <folder>`
    @MainActor
    static func check(writingTo folder: URL) async throws {
        // Only possible once Screen Recording is on. Never asks for it.
        guard #available(macOS 15.2, *), CGPreflightScreenCaptureAccess() else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        for (name, icon) in [("idle", idle), ("recording", recording)] {
            item.button?.image = icon
            try await Task.sleep(for: .milliseconds(700))
            guard let f = item.button?.window?.frame, let top = NSScreen.screens.first?.frame.maxY else { return }
            let shot = try await SCScreenshotManager.captureImage(in: CGRect(x: f.minX, y: top - f.maxY, width: f.width, height: f.height))
            try NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("menubar-icon-\(name)-real.png"))
        }
    }
}
