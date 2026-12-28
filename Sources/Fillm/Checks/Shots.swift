import AppKit
import os
import ScreenCaptureKit

enum Shots {
    static func take(_ ids: [CGWindowID], _ rect: NSRect, frame: NSRect, id: CGDirectDisplayID, to url: URL) async throws {
        let r = rect.intersection(frame), source = CGRect(x: r.minX - frame.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height)
        guard CGPreflightScreenCaptureAccess() else {
            let request: [String: Any] = ["windows": ids.map(Int.init), "display": Int(id), "out": url.path, "x": source.minX, "y": source.minY, "w": source.width, "h": source.height]
            try? FileManager.default.removeItem(at: url)
            try JSONSerialization.data(withJSONObject: request).write(to: url.appendingPathExtension("request"), options: .atomic)
            for _ in 0..<150 {
                if FileManager.default.fileExists(atPath: url.path) { return }
                try await Task.sleep(for: .milliseconds(40))
            }
            throw CocoaError(.featureUnsupported)
        }
        let config = SCStreamConfiguration()
        config.sourceRect = source
        config.width = Int(r.width * 2)
        config.height = Int(r.height * 2)
        config.showsCursor = false
        var problem: any Error = CocoaError(.featureUnsupported)
        for attempt in 0..<4 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(500)) }
            do {
                let (_, display, windows) = try await find(ids, on: id)
                let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, including: windows), configuration: config)
                try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
                return
            } catch { problem = error }
        }
        throw problem
    }

    static func find(_ ids: [CGWindowID], on id: CGDirectDisplayID) async throws -> (SCShareableContent, SCDisplay, [SCWindow]) {
        for attempt in 0..<16 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(250)) }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { continue }
            let windows = content.windows.filter { ids.contains($0.windowID) }
            if windows.count == ids.count, let display = content.displays.first(where: { $0.displayID == id }) { return (content, display, windows) }
        }
        throw CocoaError(.featureUnsupported)
    }
}

/// A 60 fps film of some windows.
final class Film: NSObject, SCRecordingOutputDelegate {
    private var stream: SCStream!

    init(windows ids: [CGWindowID], rect r: NSRect, frame: NSRect, id: CGDirectDisplayID, to url: URL) async throws {
        super.init()
        let (content, display, found) = try await Shots.find(ids, on: id)
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: r.minX - frame.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height)
        config.width = Int(r.width * 2)
        config.height = Int(r.height * 2)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.showsCursor = false
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = ids.isEmpty ? SCContentFilter(display: display, including: own, exceptingWindows: [])
            : SCContentFilter(display: display, including: found)
        stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try? FileManager.default.removeItem(at: url)
        let output = SCRecordingOutputConfiguration()
        output.outputURL = url
        output.outputFileType = .mov
        try stream.addRecordingOutput(SCRecordingOutput(configuration: output, delegate: self))
        try await stream.startCapture()
    }

    func stop() async throws { try await stream.stopCapture() }
}
