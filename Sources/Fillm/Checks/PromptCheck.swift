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
        check("a T3 composer can reflow the pasted prompt",
              AutoPaste.containsPrompt("Earlier text\n" + local.text.replacingOccurrences(of: "\n", with: "\n\n"), prompt: local.text))
        check("a different draft cannot receive the images",
              !AutoPaste.containsPrompt(portable.text, prompt: local.text) && !AutoPaste.containsPrompt("Other draft", prompt: " "))
        check("terminal gets a single line with paths", terminal.attachments.isEmpty && terminal.text.contains(first.path) && !terminal.text.contains("\n"))
        check("always files overrides prompts", share(r, t3, .files) == nil)
        check("always text overrides attachments", share(r, nil, .text)?.pathsOnly == true)
        check("video is an opt-in attachment", share(r, nil, video: true)?.attachments == portable.attachments + [video])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        portable.copy(to: board, rich: true)
        check("manual copy includes text and embedded pictures", board.string(forType: .string) == portable.text && board.string(forType: .html)?.contains("data:image/jpeg;base64,") == true)
        portable.copy(to: board, rich: false)
        let changed = board.changeCount
        board.clearContents()
        board.setString("other copy", forType: .string)
        let stale = await portable.attach(to: board, after: changed, stillFocused: { true }) { _ in true }
        check("another copy cancels the second paste", !stale && board.string(forType: .string) == "other copy")
        let moved = await portable.attach(to: board, after: board.changeCount, stillFocused: { false }) { _ in true }
        check("a change of focus cancels the second paste", !moved && board.string(forType: .string) == "other copy")
        let interrupted = await portable.attach(to: board, after: board.changeCount, stillFocused: {
            board.clearContents()
            board.setString("new copy during focus check", forType: .string)
            return true
        }) { _ in true }
        check("copying during focus verification wins", !interrupted && board.string(forType: .string) == "new copy during focus check")
        portable.copy(to: board, rich: false)
        check("the first paste is plain text", board.string(forType: .string) == portable.text && board.data(forType: .fileURL) == nil)
        let attached = await portable.attach(to: board, after: board.changeCount, stillFocused: { true }) { count in
            board.changeCount == count && board.pasteboardItems?.compactMap { $0.string(forType: .fileURL).flatMap(URL.init(string:)) } == portable.attachments
        }
        check("the second paste contains exactly the selected pictures", attached)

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
        try FileManager.default.removeItem(at: first)
        check("missing pictures never leave dangling prompt references", share(r, nil) == nil)
        Output.copyToClipboard(r, asText: false, to: board)
        let fallback = board.string(forType: .string) ?? ""
        check("chat fallback includes speech without local paths", fallback.contains("$19.99") && !fallback.contains(root.path))
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
