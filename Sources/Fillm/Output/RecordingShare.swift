import AppKit

/// A prompt can be pasted as text, with local references, or with actual attachments.
/// Detailed output and explicit file copies still use the original export.
struct RecordingShare: Sendable {
    static let t3Bundle = "com.t3tools.t3code"
    let text: String
    let attachments: [URL]
    let pathsOnly: Bool

    init?(_ recording: Recording, for bundle: String?, copyAs: PasteStyle, includeVideo: Bool) {
        guard let prompt = recording.prompt, copyAs != .files else { return nil }
        pathsOnly = copyAs.usesText(for: bundle)
        let local = pathsOnly || (bundle == Self.t3Bundle && prompt.style == .smart)
        // Don't drop any narration or marks if a short prompt can't cover the recording.
        guard !prompt.needsTimeline || local else { return nil }
        let exists = { (url: URL) in FileManager.default.fileExists(atPath: url.path) }
        guard prompt.images.allSatisfy(exists) else { return nil }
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
        attachments = pathsOnly ? [] : prompt.images + (includeVideo && exists(recording.videoURL) ? [recording.videoURL] : [])
    }

    /// Manual paste offers plain text and inline pictures to rich text editors.
    /// Chats that prefer attachments get them separately during automatic paste.
    @MainActor
    func copy(to board: NSPasteboard, rich: Bool) {
        board.prepareForNewContents(with: .currentHostOnly)
        board.setString(text, forType: .string)
        guard rich, !attachments.isEmpty else { return }
        var html = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\n", with: "<br>")
        for file in attachments where file.pathExtension == "jpg" {
            guard let data = try? Data(contentsOf: file) else { continue }
            html += "<br><img src=\"data:image/jpeg;base64,\(data.base64EncodedString())\">"
            if attachments.count == 1, let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) {
                board.setData(png, forType: .png)
            }
        }
        board.setString("<meta charset=\"utf-8\"><div>\(html)</div>", forType: .html)
    }

    @MainActor
    func attach(to board: NSPasteboard, after count: Int, stillFocused: () -> Bool, paste: (Int) async -> Bool) async -> Bool {
        try? await Task.sleep(for: .milliseconds(220))
        guard !Task.isCancelled, board.changeCount == count, stillFocused(),
              board.changeCount == count, copyAttachments(to: board) else { return false }
        return await paste(board.changeCount)
    }

    @MainActor
    func copyAttachments(to board: NSPasteboard) -> Bool {
        guard !attachments.isEmpty, attachments.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { return false }
        board.prepareForNewContents(with: .currentHostOnly)
        if board.writeObjects(attachments.map { $0 as NSURL }), board.pasteboardItems?.count == attachments.count { return true }
        copy(to: board, rich: false)
        return false
    }
}

extension Recording {
    @MainActor
    func share(for bundle: String?) -> RecordingShare? {
        RecordingShare(self, for: bundle, copyAs: Settings.shared.pasteStyle, includeVideo: Settings.shared.includeVideo)
    }

    @MainActor
    func copy(for bundle: String?) -> Bool {
        if let share = share(for: bundle) {
            share.copy(to: Output.pasteboard, rich: true)
            return share.pathsOnly
        }
        let asText = Settings.shared.pasteStyle.usesText(for: bundle)
        Output.copyToClipboard(self, asText: asText, limit: PasteStyle.maxFiles(for: bundle))
        return asText
    }
}
