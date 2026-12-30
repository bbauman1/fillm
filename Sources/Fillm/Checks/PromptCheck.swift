import AppKit

/// Uses generated media and a private pasteboard. Never captures or sends keystrokes.
@MainActor
enum PromptCheck {
    static func run(writingTo url: URL) async throws {
        var lines: [String] = []
        func check(_ name: String, _ ok: Bool) {
            lines.append((ok ? "ok   " : "FAIL ") + name)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fillm-prompts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let video = root.appendingPathComponent("sample.mp4")
        let writer = Recorder()
        guard let output = try await writer.pretendMovie(to: video, sound: false) else { throw RecorderError.writer("No test movie") }
        let speech = [
            SpeechSegment(start: 60, end: 62, text: "Make the, um, button bigger."),
            SpeechSegment(start: 120, end: 122, text: "Next keep the price at $19.99.")
        ]
        let bounds = CGRect(x: 0.6, y: 0.6, width: 0.3, height: 0.3)
        let events = [TimelineEvent(time: 61, kind: .mark(number: 7, bounds: bounds, end: 61.5), shape: .init(kind: .circle)),
                      TimelineEvent(time: 120, kind: .click(CGPoint(x: 0.5, y: 0.5)))]
        let t = Transcript(duration: 183, size: output.size, fps: output.fps, recordedAt: Date(),
                           speech: speech, events: events, cursorSamples: [], transcriptionNote: nil)
        let motion = Motion(before: 119, changes: [120, 120.5], settled: 121, bounds: bounds, click: 1)
        let r = await Output.make(t, motions: [motion], video: video, folder: root, stem: "sample")
        // No event log exists to rebuild from, so this must reuse the prepared recording.
        let item = RecordingLibrary.Item(folder: root, recordedAt: t.recordedAt, duration: t.duration, words: "")
        let repeated = try await RecordingLibrary.open(item)
        check("repeat paste reuses pictures and timeline", repeated.frameURLs == r.frameURLs && repeated.textWithPaths == r.textWithPaths)
        let timeline = try String(contentsOf: r.transcriptURL, encoding: .utf8)
        check("smart export writes the complete local timeline", r.prompt?.style == .smart && timeline.contains("$19.99") && timeline.contains("#"))
        let pane = SettingsPaneView(model: SettingsModel(), pane: .sharing)
        pane.frame = NSRect(x: 0, y: 0, width: 554, height: 560)
        pane.layoutSubtreeIfNeeded()
        func hasPrompt(_ view: NSView) -> Bool {
            (view as? NSTextField)?.stringValue == "Recording prompt" || view.subviews.contains(where: { hasPrompt($0) })
        }
        check("sharing settings expose the recording prompt", hasPrompt(pane))
        func share(_ r: Recording, _ id: String?, _ mode: PasteStyle = .automatic, video: Bool = false) -> RecordingShare? {
            RecordingShare(r, for: id, copyAs: mode, includeVideo: video)
        }
        let t3 = "com.t3tools.t3code"
        guard let local = share(r, t3), let portable = share(r, "com.anthropic.claudefordesktop"),
              let terminal = share(r, "com.apple.Terminal"), let first = portable.attachments.first else {
            throw RecorderError.writer("Missing test prompt or JPEG")
        }
        check("separate numbered instructions preserve amounts", portable.text.contains("1. Make the button bigger.") && portable.text.contains("2. Next keep the price at $19.99."))
        check("marks and motion have picture references", portable.text.contains("(#") && portable.text.contains("Screen changes: #"))
        check("chat gets editable text and actual pictures without paths", !portable.text.contains(root.path) && portable.attachments.allSatisfy { $0.pathExtension == "jpg" && NSImage(contentsOf: $0) != nil })
        check("T3 gets both references and images", local.attachments == portable.attachments && local.text.contains(r.transcriptURL.path) && local.text.contains(video.path))
        check("T3 keeps paths to the selected JPEGs if a paste is interrupted",
              !local.attachments.isEmpty && local.attachments.allSatisfy { local.text.contains($0.path) })
        check("terminal gets a single line with paths", terminal.attachments.isEmpty && terminal.text.contains(first.path) && !terminal.text.contains("\n"))
        check("always files overrides prompts", share(r, t3, .files) == nil)
        check("always text overrides attachments", share(r, nil, .text)?.pathsOnly == true)
        check("video is an opt-in attachment", share(r, nil, video: true)?.attachments == portable.attachments + [video])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let inline = await local.prepare()
        check("one paste contains the whole editable prompt and picture", inline?.write(to: board) == true &&
              board.pasteboardItems?.count == 1 && board.string(forType: .string) == local.text &&
              board.string(forType: .html)?.contains("<img ") == true && board.data(forType: .png).flatMap(NSImage.init(data:)) != nil)
        let stale = board.changeCount
        board.clearContents()
        board.setString("other copy", forType: .string)
        check("another copy cancels the entire paste", inline?.write(to: board, replacing: stale) == false && board.string(forType: .string) == "other copy")
        let interrupted = await r.copy(for: t3, to: board, replacing: stale)
        check("a copy made during transcription wins", !interrupted && board.string(forType: .string) == "other copy")
        let separate = await portable.prepare()
        func files() -> [URL] {
            board.pasteboardItems?.compactMap { $0.string(forType: .fileURL).flatMap(URL.init(string:)) } ?? []
        }
        check("file paste includes the prompt and all selected images", separate?.write(to: board) == true &&
              files().dropFirst().elementsEqual(portable.attachments) && files().first.flatMap { try? String(contentsOf: $0, encoding: .utf8) } == portable.text)
        let withVideo = await share(r, t3, video: true)?.prepare()
        check("video travels with the complete prompt and pictures", withVideo?.write(to: board) == true &&
              files().dropFirst().elementsEqual(local.attachments + [video]))
        let paths = await terminal.prepare()
        check("one complete terminal paste", paths?.write(to: board) == true && board.string(forType: .string) == terminal.text && files().isEmpty)

        var partial = r
        partial.picturesReady = false
        let unchangedAfterRender = board.changeCount
        let copiedPartial = await partial.copy(for: t3, to: board)
        check("failed picture generation cannot reuse previous files or paste text", !copiedPartial && board.changeCount == unchangedAfterRender)
        var variant = r
        let pictures = (0..<10).map { i in
            let id: LineID = i == 7 ? .mark(7) : .click(i)
            let frame = Keyframes.Frame(moments: [.init(id: id, lineTime: Double(i), frameTime: Double(i))])
            return RecordingPrompt.Picture(frame: frame, file: root.appendingPathComponent("image-\(i).jpg"), label: "#\(i + 1)")
        }
        let brief = RecordingPrompt(t, pictures: pictures, style: .concise)
        check("concise prioritizes marks and omits the legend", brief.images.count == 2 && brief.images.contains(pictures[7].file) && !brief.text.contains("#"))
        func shortPrompt(_ words: String) -> String {
            let one = Transcript(duration: 5, size: output.size, fps: output.fps, recordedAt: Date(),
                                 speech: [.init(start: 0, end: 5, text: words)], events: [], cursorSamples: [], transcriptionNote: nil)
            return RecordingPrompt(one, pictures: [], style: .smart).text
        }
        check("one short request stays plain", shortPrompt("Make the, um, button bigger.") == "Make the button bigger.")
        check("several requests in one segment become steps", shortPrompt("Use blue. Next fix spacing.") == "1. Use blue.\n2. Next fix spacing.")
        let silent = Transcript(duration: 183, size: output.size, fps: output.fps, recordedAt: Date(), speech: [], events: events,
                            cursorSamples: [], transcriptionNote: nil)
        let quiet = RecordingPrompt(silent, pictures: pictures, style: .smart)
        check("silent prompts describe real marks", quiet.text.contains("Circle 7, bottom right"))
        let long = Transcript(duration: 183, size: output.size, fps: output.fps, recordedAt: Date(),
                              speech: Array(repeating: speech[0], count: 500), events: [], cursorSamples: [], transcriptionNote: nil)
        variant.prompt = RecordingPrompt(long, pictures: [], style: .smart)
        check("long feedback falls back to the full timeline", share(variant, nil) == nil && share(variant, t3)?.text.contains(r.transcriptURL.path) == true)
        variant.prompt = nil
        check("detailed mode keeps the original export", share(variant, t3) == nil)
        let full = await Output.package(t, motions: [motion], video: video, folder: root, stem: "large", maxSeparateImages: 0, promptStyle: .smart)
        check("full-size PDF keeps separate prompt images", full.frameURLs.first?.pathExtension == "pdf" && share(full, nil)?.attachments.first?.pathExtension == "jpg")
        let pdf = root.appendingPathComponent("sheets.pdf")
        let data = try Data(contentsOf: first)
        let madePDF = Compact.writePDF([data, data], to: pdf)
        let replaced = Compact.writePDF([data, Data()], to: pdf)
        check("failed PDF replacement leaves the complete previous export", madePDF && !replaced &&
              CGPDFDocument(pdf as CFURL)?.numberOfPages == 2)
        let multiple = await share(full, t3)?.prepare()
        check("multiple full-size stills arrive together", (full.prompt?.images.count ?? 0) > 1 && multiple?.write(to: board) == true &&
              (board.data(forType: .png) != nil || files().dropFirst().elementsEqual(full.prompt?.images ?? [])))
        try FileManager.default.removeItem(at: first)
        check("missing pictures never leave dangling prompt references", share(r, nil) == nil)
        let unchanged = board.changeCount
        let missing = await r.payload(for: t3, copyAs: .automatic, includeVideo: false)
        check("missing pictures prevent any paste", missing == nil && separate?.write(to: board) == false && unchanged == board.changeCount)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
