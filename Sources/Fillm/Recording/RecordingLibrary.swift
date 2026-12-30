import AppKit
import Quartz

/// The recordings that are still in the app's folder.
@MainActor
enum RecordingLibrary {
    struct Item: Sendable {
        let folder: URL
        let recordedAt: Date
        let duration: TimeInterval
        let words: String
        /// Set if it's a voice note, which has no video.
        var note: VoiceNote?
        var shot: Screenshot?
        var stem: String { folder.lastPathComponent }
        var video: URL { folder.appendingPathComponent("\(stem).mp4") }
        /// What to open, or show in Finder.
        var file: URL { shot?.file ?? (note == nil ? video : folder.appendingPathComponent("\(stem).txt")) }

        /// Like "1:57 PM  I noticed this menu bar… (0:51)"
        var title: String {
            let f = DateFormatter()
            f.timeStyle = .short
            f.dateStyle = Calendar.current.isDateInToday(recordedAt) ? .none : .medium
            f.doesRelativeDateFormatting = true
            if shot != nil { return "\(f.string(from: recordedAt))  Screenshot" }
            let d = Int(duration.rounded())
            return "\(f.string(from: recordedAt))  \(note == nil ? "" : "Voice note: ")\(words) (\(d / 60):\(String(format: "%02d", d % 60)))"
        }
    }

    private static var known: [String: Item] = [:]
    /// Made-up recordings, for pictures of the menu.
    static var samples: [Item]?

    /// Newest first. Skips recordings that aren't finished.
    static func recent(_ limit: Int = 10, in root: URL = Output.cacheRoot) -> [Item] {
        if let samples { return samples }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasPrefix("feedback-") || $0.hasPrefix("voice-") || $0.hasPrefix(Screenshot.prefix) }
        var items: [Item] = []
        for name in names.sorted(by: { $0.drop { $0 != "-" } > $1.drop { $0 != "-" } }) {
            if items.count == limit { break }
            let folder = root.appendingPathComponent(name, isDirectory: true)
            if let item = known[folder.path] ?? item(folder) {
                known[folder.path] = item
                items.append(item)
            }
        }
        return items
    }

    private static func item(_ folder: URL) -> Item? {
        let stem = folder.lastPathComponent
        if let shot = Screenshot.read(from: folder) {
            return Item(folder: folder, recordedAt: shot.recordedAt, duration: 0, words: "Screenshot", shot: shot)
        }
        if let note = VoiceNote.read(from: folder) {
            return Item(folder: folder, recordedAt: note.recordedAt, duration: note.duration, words: short(note.text), note: note)
        }
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(stem).mp4").path),
              let log = try? EventLog.read(from: folder.appendingPathComponent("\(stem)-events.json")) else { return nil }
        // "Um, okay, so…" says nothing about the recording.
        let spoken = log.speech.map(\.text).filter { !Keyframes.isFiller($0) }.joined(separator: " ")
        return Item(folder: folder, recordedAt: log.recordedAt, duration: log.duration, words: spoken.isEmpty ? "No narration" : short(spoken))
    }

    private static func short(_ all: String) -> String {
        let text = all.swapping(#"\s+"#, with: " ")
        return text.count > 36 ? text.prefix(36).trimmingCharacters(in: .whitespaces) + "…" : text
    }

    private static var last: (recording: Recording, style: PromptStyle, fullSize: Bool)?

    static func remember(_ recording: Recording, style: PromptStyle, fullSize: Bool) {
        last = recording.picturesReady ? (recording, style, fullSize) : nil
    }

    static func open(_ item: Item) async throws -> Recording {
        let cached = last.flatMap {
            $0.recording.folder.path == item.folder.path && $0.style == Settings.shared.promptStyle
                && $0.fullSize == Settings.shared.fullSizePictures ? $0.recording : nil
        }
        return try await load(item, cached: cached)
    }

    @concurrent
    nonisolated private static func load(_ item: Item, cached: Recording?) async throws -> Recording {
        if let cached {
            var files = cached.frameURLs + [cached.videoURL]
            if let prompt = cached.prompt { files += prompt.images + [cached.transcriptURL] }
            if let pdf = cached.pdfURL { files.append(pdf) }
            if RecordingPayload.available(files) { return cached }
        }
        let (transcript, motions) = try EventLog.read(from: item.folder.appendingPathComponent("\(item.stem)-events.json")).restored()
        return await Output.make(transcript, motions: motions, video: item.video, folder: item.folder, stem: item.stem)
    }
}

/// Shows a video in Quick Look.
@MainActor
final class VideoPreview: NSObject, QLPreviewPanelDataSource {
    static let shared = VideoPreview()
    private var url: URL?

    func show(_ url: URL) {
        self.url = url
        guard let panel = QLPreviewPanel.shared() else { return }
        NSApp.activate(ignoringOtherApps: true)
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { url == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { url as NSURL? }
}
