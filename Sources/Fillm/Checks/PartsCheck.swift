import AppKit
import AVFoundation
import Carbon.HIToolbox
import Synchronization

@MainActor
enum PartsCheck {
    static func run(writingTo url: URL) async throws {
        var lines: [String] = []
        func note(_ what: String, _ ok: Bool) { lines.append("\(ok ? "ok  " : "FAIL") \(what)") }
        func near(_ a: Double, _ b: Double, _ slack: Double = 0.35) -> Bool { abs(a - b) <= slack }

        let original = NSRunningApplication.current
        let other = NSWorkspace.shared.runningApplications.first { $0.processIdentifier != original.processIdentifier }
        let edit = VoiceNoteSession(editing: Selection(text: "Selected text", app: original))
        note("a voice edit stays in the original app", edit.pasteTarget(inFront: original) === original)
        note("a voice edit skips pasting after switching apps", other != nil && edit.pasteTarget(inFront: other) == nil)
        note("a voice edit skips pasting with no target", edit.pasteTarget(inFront: nil) == nil)
        note("a regular voice note follows focus", VoiceNoteSession().pasteTarget(inFront: other) === other)
        let chosen = Selection(text: "hello", app: original, field: AXUIElementCreateApplication(original.processIdentifier),
                               range: NSRange(location: 12, length: 5))
        var unknown = chosen
        unknown.range = nil
        note("missing selection ranges cannot authorize replacement", !unknown.matches(unknown) && !chosen.matches(unknown))
        unknown.range = NSRange(location: 12, length: 0)
        note("a caret cannot authorize replacement", !unknown.matches(unknown))
        var changed = chosen
        changed.range = NSRange(location: 20, length: 5)
        note("a voice edit rejects the same word elsewhere", chosen.matches(chosen) && !chosen.matches(changed))
        changed = Selection(text: "world", app: original, field: chosen.field, range: chosen.range)
        note("a voice edit rechecks the words and requires a verifiable field",
             !chosen.matches(changed) && !Selection(text: chosen.text, app: original).matches(chosen))
        changed = chosen
        changed.field = AXUIElementCreateSystemWide()
        note("a voice edit rejects a different field in the same app", !chosen.matches(changed))
        checkFieldShortcuts(note)

        let speech = (1...500).map { i in
            SpeechSegment(start: Double(i * 2), end: Double(i * 2 + 1), text: "Screen change")
        }
        let finalMotion = Motion(before: 1000, changes: [1000.2], settled: 1000.5, bounds: .zero)
        for hasClick in [false, true] {
            let clicks = hasClick ? [TimelineEvent(time: 1000, kind: .click(.zero))] : []
            let frames = Keyframes.plan(events: clicks, speech: speech, motions: [finalMotion], duration: 1002)
            let (chosen, _) = Keyframes.shortlist(frames, budget: 60)
            let sameImage = Keyframes.Thumbnail(gray: [0], cursor: [])
            let candidates = chosen.map { Keyframes.Candidate(frame: $0, thumbnail: sameImage) }
            let expected: LineID = hasClick ? .click(0) : .say(499)
            let limited = Keyframes.limit(Keyframes.dedupe(candidates), to: 1)
            note("keep the last \(hasClick ? "click" : "speech frame") through all picture limits",
                 limited.kept.contains { $0.frame.primary.id == expected })
        }

        // A growing chain of callback wrappers used to overflow the microphone thread's stack.
        let depths = Mutex<[Int]>([])
        let microphone = Microphone { _, time in
            if time == 0 || time == 1 || time == 10 || time == 100 {
                depths.withLock { $0.append(Thread.callStackReturnAddresses.count) }
            }
        }
        await Task.detached {
            for i in 0...1000 {
                if let sample = Recorder.pretendSilence(CMTime(value: Int64(i), timescale: 10)) { microphone.receive(sample) }
            }
        }.value
        let stack = depths.withLock { $0 }
        note("the microphone callback stays at the same depth over 1,001 buffers: \(stack)", stack.count == 4 && Set(stack).count == 1)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fillm-parts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let recorder = Recorder(), video = folder.appendingPathComponent("paused.mp4")
        note("fresh volume statistics for the recording folder", (Recorder.freeSpace(at: video) ?? 0) > 0)
        let splits = Mutex(0)
        try await recorder.pretend(to: video, preset: .balanced, sound: true)
        try await Task.sleep(for: .milliseconds(1200))
        recorder.setPaused(true) { splits.withLock { $0 += 1 } }
        let frozen = recorder.elapsed
        try await Task.sleep(for: .milliseconds(1500))
        note(String(format: "the clock stands still while it's paused: %.2f s, then %.2f s", frozen, recorder.elapsed), near(frozen, 1.2) && recorder.elapsed == frozen && recorder.isPaused)
        recorder.setPaused(false)
        try await Task.sleep(for: .milliseconds(800))
        let before = recorder.elapsed
        recorder.setPaused(true) { splits.withLock { $0 += 1 } }
        try await Task.sleep(for: .milliseconds(600))
        let output = await recorder.stop()
        note("each pause separates speech on the sample queue", splits.withLock { $0 } == 2)
        let quiet = Array(repeating: Float(0.01), count: 1600)
        let silence = Array(repeating: Float.zero, count: 3200)
        note("early speech guesses keep quiet syllables", CohereBackend.silent(silence[...]) &&
             !CohereBackend.silent((silence + quiet)[100...]))
        note(String(format: "it goes on from there: %.2f s before it was stopped while paused again", before), near(before, 2.0))
        note(String(format: "the recording is as long as what was recorded: %.2f s", output?.duration ?? -1), output.map { near($0.duration, 2.0) } ?? false)
        let asset = AVURLAsset(url: video), length = (try? await asset.load(.duration).seconds) ?? -1
        let tracks = (try? await asset.load(.tracks).count) ?? 0
        note(String(format: "and so is the video file: %.2f s, \(tracks) tracks", length), near(length, 2.0, 0.5) && tracks == 2)

        let screen = NSScreen.main ?? NSScreen.screens[0], overlay = OverlayController(screen: screen)
        let whole = overlay.normalize(CGPoint(x: screen.frame.width / 2, y: screen.frame.height / 4))
        note("positions are shares of the screen", near(whole.x, 0.5, 0.001) && near(whole.y, 0.75, 0.001))
        let area = CGRect(x: 200, y: 100, width: 400, height: 300)
        let window: [String: Any] = [kCGWindowOwnerPID as String: pid_t(42), kCGWindowLayer as String: 0,
                                    kCGWindowName as String: "Private", kCGWindowBounds as String: area.dictionaryRepresentation]
        note("offscreen titles stay private", FrontWatch.title(of: 42, in: area, windows: [window]) == "Private"
             && FrontWatch.title(of: 42, in: area.offsetBy(dx: 1000, dy: 0), windows: [window]) == nil)
        let watch = FrontWatch()
        for i in 0..<72 { watch.observe(FrontWindow(time: Double(i), app: "App \(i)", window: "Title")) }
        note("application switches continue after the title limit", watch.seen.count == 72 && watch.seen.last?.window == nil)
        var ink = [TimelineEvent(time: 1, kind: .mark(number: 1, bounds: area, end: 2))]
        ink += (3...100).map { TimelineEvent(time: Double($0), kind: .click(.zero)) }
        ink.append(TimelineEvent(time: 101, kind: .clearInk))
        MotionDetector.prune(&ink, at: 101, inkFade: 0)
        let mask = MotionDetector.Mask(screen: screen.frame.size, events: ink, cursorSamples: [], inkFade: 0)
        note("old ink is masked at clear even after 98 clicks", mask.areas(from: 100.9, to: 101.1).rects.count == 1)
        MotionDetector.prune(&ink, at: 104, inkFade: 0)
        note("cleared marks leave the live mask", ink.isEmpty)
        overlay.record(only: area)
        let inside = overlay.normalize(CGPoint(x: 300, y: 325))
        note("and of the area, if only that is recorded", near(inside.x, 0.25, 0.001) && near(inside.y, 0.25, 0.001))
        let cut = overlay.normalize(CGRect(x: 500, y: 300, width: 300, height: 200))
        note("a mark that sticks out is cut off at the edge", near(cut.minX, 0.75, 0.001) && near(cut.maxX, 1, 0.001) && near(cut.minY, 0, 0.001) && near(cut.maxY, 1.0 / 3, 0.001))
        let outside = overlay.normalize(CGRect(x: 700, y: 500, width: 50, height: 50))
        note("one that's outside ends up on the edge", outside.width == 0 && near(outside.minX, 1, 0.001) && near(outside.minY, 0, 0.001))

        var transcript = Transcript(duration: 20, size: CGSize(width: 800, height: 600), fps: 10, recordedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                    speech: [SpeechSegment(start: 1, end: 3, text: "This button is too small.")],
                                    events: [TimelineEvent(time: 2, kind: .click(CGPoint(x: 0.5, y: 0.5)))], cursorSamples: [], transcriptionNote: nil)
        let plain = transcript.text(videoName: nil, refs: [:], style: .images), short = transcript.compactText(Compact.Result(), fileNames: [])
        note("a plain recording says nothing about apps, pauses or parts", !plain.contains("APP") && !plain.contains("PAUSED") && !plain.contains("only") && !short.contains("APP") && !short.contains("PAUSED"))
        transcript.fronts = [FrontWindow(time: 0, app: "Safari", window: "Checkout"), FrontWindow(time: 9, app: "Xcode", window: nil)]
        transcript.pauses = [Pause(time: 5, length: 70)]
        transcript.part = "the Safari window"
        let full = transcript.text(videoName: nil, refs: [:], style: .images), compact = transcript.compactText(Compact.Result(), fileNames: [])
        for (name, text) in [("the full transcript", full), ("the short transcript", compact)] {
            note("\(name) names the app and its window", text.contains("APP: Safari, window “Checkout”") && text.contains("APP: Xcode\n"))
            note("\(name) says where it was paused, and for how long", text.contains("PAUSED for 1 min 10 s."))
            note("\(name) says that only a part was recorded", text.contains("I recorded only the Safari window"))
        }
        let order = compact.components(separatedBy: "\n").filter { $0.first?.isNumber == true }.map { String($0.prefix(12)) }
        note("in order of time: \(order)", order.count == 5 && order[0].contains("APP") && order[1].contains("SAY") && order[2].contains("CLIC") && order[3].contains("PAUS") && order[4].contains("APP"))
        let log = folder.appendingPathComponent("events.json")
        EventLog(transcript, motions: [], inkFade: 3).write(to: log)
        let again = try EventLog.read(from: log).restored().transcript
        note("they're kept with the recording", again.fronts == transcript.fronts && again.pauses == transcript.pauses && again.part == transcript.part)
        EventLog(transcript, motions: [], inkFade: 3).savePartial(in: folder, stem: "paused")
        let recovered = try EventLog.read(from: folder.appendingPathComponent("paused-recovery.json"))
        let partial = try String(contentsOf: folder.appendingPathComponent("paused-recovery.txt"), encoding: .utf8)
        note("partial recordings keep the movie, timestamps, speech and events",
             FileManager.default.fileExists(atPath: video.path) && recovered.clicks.count == 1 && recovered.pauses?.count == 1
                 && partial.contains("SAY: This button is too small.") && partial.contains("CLICK") && partial.contains("PAUSED"))
        transcript.fronts = []
        transcript.pauses = []
        transcript.part = nil
        EventLog(transcript, motions: [], inkFade: 3).write(to: log)
        let old = try EventLog.read(from: log), saved = try String(contentsOf: log, encoding: .utf8)
        note("an older recording still opens", old.fronts == nil && old.restored().transcript.fronts.isEmpty && !saved.contains("fronts"))

        let windows = AreaPicker.windows(on: screen)
        lines.append("     \(windows.count) windows could be picked on this screen")
        let front = NSWorkspace.shared.frontmostApplication
        let listed = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).filter { ($0[kCGWindowLayer as String] as? Int) == 0 }
        let named = listed.filter { !(($0[kCGWindowName as String] as? String) ?? "").isEmpty }.count
        let own = listed.filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == front?.processIdentifier }
        lines.append("     \(listed.count) windows on screen, \(named) with a title that can be read. In front: \(front?.localizedName ?? "nothing") with \(own.count) of them, title read: \(front.map { FrontWatch.title(of: $0.processIdentifier) != nil } ?? false), may capture: \(CGPreflightScreenCaptureAccess())")
        let pill = BarModel(showsClear: false), bar = BarView(model: pill)
        func shownDuringAlert() async -> BarModel.Phase {
            pill.phase = .finishing
            try? await Task.sleep(for: .milliseconds(100))
            var seen = BarModel.Phase.recording
            let alert: @MainActor () -> Void = {
                let until = Date().addingTimeInterval(0.4)
                while Date() < until { RunLoop.current.run(mode: .modalPanel, before: until) }
                seen = bar.shows
            }
            pill.phase = .result
            onNextTurn(alert)
            try? await Task.sleep(for: .milliseconds(700))
            return seen
        }
        note("the pill shows the result while an alert about it is open", await shownDuringAlert() == .result)

        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    // Use AppKit's field editor and undo manager without touching the actual clipboard.
    private final class TestEditor: NSTextView, NSWindowDelegate {
        var copied = ""
        func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
            isFieldEditor = true
            return self
        }
        override func copy(_ sender: Any?) { copied = (string as NSString).substring(with: selectedRange()) }
        override func cut(_ sender: Any?) { copy(sender); insertText("", replacementRange: selectedRange()) }
        override func paste(_ sender: Any?) { insertText("new", replacementRange: selectedRange()) }
    }

    private static func checkFieldShortcuts(_ note: (String, Bool) -> Void) {
        let frame = CGRect(x: 0, y: 0, width: 300, height: 50)
        let window = ClosableWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
        let editor = TestEditor(frame: .zero)
        window.delegate = editor
        let field = Field("", label: "Instructions", wraps: true) { _ in }
        field.frame = frame
        field.stringValue = "old"
        window.contentView?.addSubview(field)
        guard window.makeFirstResponder(field), window.firstResponder === editor else { return note("field editor has focus", false) }
        func press(_ code: Int, _ key: String, _ flags: NSEvent.ModifierFlags = .command) -> Bool {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                               context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: UInt16(code)) else { return false }
            return window.performKeyEquivalent(with: event)
        }
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        note("⌘A and ⌘C select and copy the field", press(kVK_ANSI_A, "a") && press(kVK_ANSI_C, "c") && editor.copied == "old")
        note("⌘V replaces the selection", press(kVK_ANSI_V, "v") && field.stringValue == "new")
        note("⌘Z undoes the change", press(kVK_ANSI_Z, "z") && field.stringValue == "old")
        note("⇧⌘Z redoes the change", press(kVK_ANSI_Z, "Z", [.shift, .command]) && field.stringValue == "new")
        note("⌘X cuts the field", press(kVK_ANSI_A, "a") && press(kVK_ANSI_X, "x") && editor.copied == "new" && field.stringValue.isEmpty)
        note("other modifiers leave the field alone", !press(kVK_ANSI_V, "v", [.option, .command]) && field.stringValue.isEmpty)
    }
}
