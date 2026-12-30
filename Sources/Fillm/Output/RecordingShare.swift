import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A prompt can be pasted as text, with local references, or with actual attachments.
/// Detailed output and explicit file copies still use the original export.
struct RecordingShare: Sendable {
    static let t3Bundle = "com.t3tools.t3code"
    let text: String
    let attachments: [URL]
    let pathsOnly: Bool
    private let inline: Bool
    private let promptFile: URL

    init?(_ recording: Recording, for bundle: String?, copyAs: PasteStyle, includeVideo: Bool) {
        guard recording.picturesReady, let prompt = recording.prompt, copyAs != .files else { return nil }
        pathsOnly = copyAs.usesText(for: bundle)
        let local = pathsOnly || (bundle == Self.t3Bundle && prompt.style == .smart)
        inline = bundle == Self.t3Bundle && !includeVideo
        let name = recording.videoURL.deletingPathExtension().lastPathComponent
        promptFile = recording.folder.appendingPathComponent("\(name)-\(prompt.style.rawValue)\(local ? "-local" : "").txt")
        // Don't drop any narration or marks if a short prompt can't cover the recording.
        guard !prompt.needsTimeline || local else { return nil }
        let exists = { (url: URL) in FileManager.default.fileExists(atPath: url.path) }
        guard prompt.images.allSatisfy(exists), !includeVideo || pathsOnly || exists(recording.videoURL) else { return nil }
        var body = prompt.text
        // Keep the actual pictures reachable even if only the text reaches the local agent.
        if local, !prompt.images.isEmpty {
            body += "\nPictures:\n" + prompt.images.map(\.path).joined(separator: "\n")
        }
        if local, prompt.style == .smart || prompt.needsTimeline {
            if exists(recording.transcriptURL) {
                body += "\nFull timeline: " + recording.transcriptURL.path
            } else if prompt.needsTimeline { return nil }
            if exists(recording.videoURL) { body += "\nVideo: " + recording.videoURL.path }
        }
        // One line for shells that execute embedded newlines.
        text = pathsOnly ? body.components(separatedBy: .newlines).joined(separator: "  ·  ") : body
        attachments = pathsOnly ? [] : prompt.images + (includeVideo ? [recording.videoURL] : [])
    }

    /// Chromium exposes a group of file URLs without its accompanying text.
    /// T3 can import one native image alongside text if HTML describes both.
    @concurrent
    func prepare() async -> RecordingPayload? {
        if attachments.isEmpty { return .text(text) }
        guard RecordingPayload.available(attachments) else { return nil }
        if inline, let (image, tags) = Self.picture(attachments) {
            let escaped = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\n", with: "<br>")
            let html = "<meta charset=\"utf-8\"><div>\(escaped)\(tags)</div>"
            return .illustrated(text, html, image)
        }
        // Keep separate originals for other apps, large images and video.
        do {
            try text.write(to: promptFile, atomically: true, encoding: .utf8)
            return .files([promptFile] + attachments)
        } catch { return nil }
    }

    /// Keep every selected sheet at its original resolution. Bound the canvas
    /// before decoding any pixels and fall back to the original files if needed.
    private static func picture(_ files: [URL]) -> (Data, String)? {
        var tags = "", size = 0
        var images: [CGImage] = []
        for file in files {
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
            size += data.count
            guard size <= 8_000_000, let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
                  image.width <= 4096, image.height <= 4096, image.width * image.height <= 10_000_000 else { return nil }
            // Reuse the compressed JPEGs for HTML instead of duplicating a large PNG.
            tags += "<br><img src=\"data:image/jpeg;base64,\(data.base64EncodedString())\">"
            images.append(image)
        }
        guard let first = images.first else { return nil }
        let picture: CGImage
        if images.count == 1 {
            picture = first
        } else {
            let width = images.reduce(0) { max($0, $1.width) }, height = images.reduce(0) { max($0, $1.height) }
            let columns = images.count > 3 || height > width ? 2 : 1
            let w = width * columns, h = height * ((images.count + columns - 1) / columns)
            guard w <= 4096, h <= 4096, w * h <= 10_000_000,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            for (i, image) in images.enumerated() {
                let x = (i % columns) * width, y = h - (i / columns) * height - image.height
                ctx.draw(image, in: CGRect(x: x, y: y, width: image.width, height: image.height))
            }
            guard let combined = ctx.makeImage() else { return nil }
            picture = combined
        }
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, picture, nil)
        guard CGImageDestinationFinalize(destination), bytes.length <= 10_000_000 else { return nil }
        return (bytes as Data, tags)
    }
}

/// All expensive work finishes before the clipboard changes. The caller only
/// dispatches Paste once, after writing the entire payload successfully.
enum RecordingPayload: Sendable {
    case text(String)
    case illustrated(String, String, Data)
    case files([URL])

    static func available(_ files: [URL]) -> Bool {
        !files.isEmpty && files.allSatisfy {
            // URL resource values can be cached across preparation and paste.
            guard let info = try? FileManager.default.attributesOfItem(atPath: $0.path),
                  info[.type] as? FileAttributeType == .typeRegular, let size = info[.size] as? NSNumber else { return false }
            return size.intValue > 0 && FileManager.default.isReadableFile(atPath: $0.path)
        }
    }

    @MainActor
    func write(to board: NSPasteboard, replacing count: Int? = nil) -> Bool {
        guard !Task.isCancelled, count == nil || board.changeCount == count else { return false }
        let item = NSPasteboardItem()
        switch self {
        case .files(let files):
            guard Self.available(files) else { return false }
            board.prepareForNewContents(with: .currentHostOnly)
            return board.writeObjects(files.map { $0 as NSURL }) && board.pasteboardItems?.count == files.count
        case .text(let text):
            guard item.setString(text, forType: .string) else { return false }
        case .illustrated(let text, let html, let png):
            guard item.setString(text, forType: .string), item.setString(html, forType: .html),
                  item.setData(png, forType: .png) else { return false }
        }
        board.prepareForNewContents(with: .currentHostOnly)
        return board.writeObjects([item])
    }
}

extension Recording {
    @MainActor
    func share(for bundle: String?) -> RecordingShare? {
        RecordingShare(self, for: bundle, copyAs: Settings.shared.pasteStyle, includeVideo: Settings.shared.includeVideo)
    }

    @concurrent
    func payload(for bundle: String?, copyAs: PasteStyle, includeVideo: Bool) async -> RecordingPayload? {
        guard picturesReady else { return nil }
        if let prompt, copyAs != .files {
            guard !prompt.images.isEmpty, RecordingPayload.available(prompt.images) else { return nil }
            if let share = RecordingShare(self, for: bundle, copyAs: copyAs, includeVideo: includeVideo) {
                return await share.prepare()
            }
        }
        guard RecordingPayload.available(frameURLs) else { return nil }
        if copyAs.usesText(for: bundle) { return .text(textWithPaths) }
        let files = filesToShare(limit: PasteStyle.maxFiles(for: bundle), includeVideo: includeVideo)
        return files.isEmpty ? nil : .files(files)
    }

    @MainActor
    func copy(for bundle: String?, to board: NSPasteboard = Output.pasteboard, replacing original: Int? = nil) async -> Bool {
        let count = board.changeCount
        guard original == nil || original == count else { return false }
        let payload = await payload(for: bundle, copyAs: Settings.shared.pasteStyle, includeVideo: Settings.shared.includeVideo)
        return payload?.write(to: board, replacing: count) == true
    }
}
