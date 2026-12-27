import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

struct Screenshot: Sendable {
    let folder: URL
    let recordedAt: Date

    var file: URL { folder.appendingPathComponent("\(folder.lastPathComponent).png") }

    static let prefix = "screenshot-"

    @concurrent
    static func capture(display id: CGDirectDisplayID?, part: CGRect?, scale: CGFloat) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw CocoaError(.featureUnsupported) }
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let whole = CGRect(x: 0, y: 0, width: display.width, height: display.height)
        let rect = part.map { $0.intersection(whole) } ?? whole
        guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { throw CocoaError(.featureUnsupported) }
        let config = SCStreamConfiguration()
        config.sourceRect = rect
        config.width = Int((rect.width * scale).rounded())
        config.height = Int((rect.height * scale).rounded())
        config.showsCursor = false
        config.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, excludingApplications: own, exceptingWindows: []), configuration: config)
    }

    @concurrent
    static func save(_ image: CGImage) async throws -> Screenshot {
        let (folder, _) = try Output.newRecordingFolder("screenshot")
        let shot = Screenshot(folder: folder, recordedAt: Date())
        guard let file = CGImageDestinationCreateWithURL(shot.file as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            try? FileManager.default.removeItem(at: folder)
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(file, image, nil)
        guard CGImageDestinationFinalize(file) else {
            try? FileManager.default.removeItem(at: folder)
            throw CocoaError(.fileWriteUnknown)
        }
        return shot
    }

    static func read(from folder: URL) -> Screenshot? {
        guard folder.lastPathComponent.hasPrefix(prefix) else { return nil }
        let shot = Screenshot(folder: folder, recordedAt: (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date())
        return FileManager.default.fileExists(atPath: shot.file.path) ? shot : nil
    }

    @concurrent
    func thumbnail() async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 480]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    @MainActor
    func copy(asText: Bool, to pb: NSPasteboard = Output.pasteboard) {
        let item = NSPasteboardItem()
        if asText {
            item.setString(file.path, forType: .string)
        } else {
            item.setString(file.absoluteString, forType: .fileURL)
            if let data = try? Data(contentsOf: file) { item.setData(data, forType: .png) }
        }
        pb.prepareForNewContents(with: .currentHostOnly)
        pb.writeObjects([item])
    }

    @MainActor
    func save() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.lastPathComponent
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, let place = panel.url else { return }
        try? FileManager.default.removeItem(at: place)
        try? FileManager.default.copyItem(at: file, to: place)
        NSWorkspace.shared.activateFileViewerSelecting([place])
    }
}
