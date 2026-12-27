import AppKit
import os
import ScreenCaptureKit

/// Shows our windows over a made-up screen, takes pictures of them, and tries the buttons:
/// `open -n "Fillm.app" --args --window-check <folder>`, where the folder has
/// backdrop-light.png and backdrop-dark.png. Writes window-check.txt next to the pictures.
@MainActor
enum WindowCheck {
    static func run(in folder: URL, delegate: AppDelegate) async throws {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let screenFrame = screen.frame
        guard let displayID = screen.displayID else { return }
        var report: [String] = []
        func note(_ what: String, _ ok: Bool) { report.append("\(ok ? "ok  " : "FAIL") \(what)") }
        let now = Date()
        RecordingLibrary.samples = [.init(folder: folder, recordedAt: now.addingTimeInterval(-20), duration: 12, words: "Rename the button to Save",
                                          note: VoiceNote(recordedAt: now, duration: 12, text: "Rename the button to Save"))] + [("Move the history up here", 51, 60), ("This button is too small", 34, 4000), ("Pause my music first", 80, 9000)].map {
            .init(folder: folder, recordedAt: now.addingTimeInterval(-$0.2), duration: $0.1, words: $0.0)
        }

        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            guard let image = NSImage(contentsOf: folder.appendingPathComponent("backdrop-\(dark ? "dark" : "light").png")) else { throw CocoaError(.fileNoSuchFile) }
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let backdrop = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            backdrop.isReleasedWhenClosed = false
            let view = NSImageView(image: image)
            view.imageScaling = .scaleAxesIndependently
            backdrop.contentView = view
            // Behind everything, so that it isn't in the way. The pictures only have our windows.
            backdrop.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
            backdrop.ignoresMouseEvents = true
            backdrop.orderFrontRegardless()
            defer { backdrop.orderOut(nil) }
            func shoot(_ name: String, _ window: CGWindowID, _ rect: NSRect) async throws {
                try await picture([CGWindowID(backdrop.windowNumber), window], rect, frame: screenFrame, id: displayID, folder.appendingPathComponent("final-\(name)-\(mode).png"))
            }

            // The bar, from recording to the result
            var pressed: [String] = []
            let wasFade = Settings.shared.inkFadeSeconds, wasStay = Settings.shared.resultStay
            Settings.shared.resultStay = .long
            defer {
                Settings.shared.inkFadeSeconds = wasFade
                Settings.shared.resultStay = wasStay
            }
            func makeBar(fade: Double) -> FloatingBar {
                Settings.shared.inkFadeSeconds = fade
                let bar = FloatingBar(screen: screen, onDraw: { pressed.append("draw") }, onClear: { pressed.append("clear") }, onStop: { pressed.append("stop") })
                Settings.shared.inkFadeSeconds = wasFade
                bar.elapsed = { 24 }
                // Not shown with show(), so that the real pointer doesn't matter.
                bar.panel.orderFrontRegardless()
                bar.model.seconds = 24
                bar.model.levels = [0.25, 0.5, 0.8, 1, 0.65, 0.4, 0.55]
                return bar
            }
            func press(_ bar: FloatingBar) async throws -> [String] {
                pressed = []
                let f = bar.model.frame
                for x in stride(from: f.minX + 8, to: f.maxX - 8, by: 12) { click(bar.panel, NSPoint(x: x, y: bar.panel.frame.height - f.midY)) }
                try await Task.sleep(for: .milliseconds(200))
                return pressed.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
            }
            if CGPreflightScreenCaptureAccess() {
                for (name, voice, place) in [("recording", false, BarPlace.top), ("voice-note", true, .top), ("bottom", true, .bottom)] {
                    let vf = screen.visibleFrame
                    let seen = NSRect(x: vf.midX - 280, y: place == .top ? vf.maxY - 110 : vf.minY, width: 560, height: 110)
                    let film = try await Film(windows: [], rect: seen, frame: screenFrame, id: displayID, to: folder.appendingPathComponent("arrives-\(name)-\(mode).mov"))
                    try await Task.sleep(for: .milliseconds(400))
                    let arriving = FloatingBar(screen: screen, voiceNote: voice, place: place, onStop: {})
                    arriving.elapsed = { 3 }
                    arriving.show()
                    try await Task.sleep(for: .milliseconds(900))
                    arriving.fade()
                    try await Task.sleep(for: .milliseconds(500))
                    try await film.stop()
                }
            }
            if UserDefaults.standard.bool(forKey: "arrivalOnly") { continue }
            let stays = makeBar(fade: 0)
            try await Task.sleep(for: .milliseconds(300))
            let top = NSRect(x: stays.panel.frame.minX - 20, y: stays.panel.frame.maxY - 90, width: 560, height: 90)
            try await shoot("bar-drawings-stay", CGWindowID(stays.panel.windowNumber), top)
            let withClear = try await press(stays)
            note("\(mode): drawings stay: draw, clear, stop", withClear == ["draw", "clear", "stop"])
            stays.close()

            let bar = makeBar(fade: 3), id = CGWindowID(bar.panel.windowNumber), window = bar.panel.frame
            func glass() -> NSRect { let f = bar.model.frame; return NSRect(x: window.minX + f.minX, y: window.maxY - f.maxY, width: f.width, height: f.height) }
            try await Task.sleep(for: .milliseconds(300))
            try await shoot("bar", id, top)
            let withoutClear = try await press(bar)
            note("\(mode): drawings fade: draw, stop, and no clear", withoutClear == ["draw", "stop"])
            let recording = Recording(folder: folder, videoURL: folder.appendingPathComponent("none.mp4"), transcriptURL: folder.appendingPathComponent("none.md"),
                                      frameURLs: (0..<5).map { folder.appendingPathComponent("\($0).png") }, pdfURL: nil, duration: 24) { _, _ in "" }
            let recordingShape = glass()
            let far = NSPoint(x: window.minX + 2, y: window.minY + 2)
            bar.follow(far)
            note("\(mode): lets clicks through next to the glass", bar.panel.ignoresMouseEvents || NSEvent.pressedMouseButtons != 0)

            let area = NSRect(x: window.minX - 20, y: window.maxY - 290, width: 560, height: 290)
            let film = CGPreflightScreenCaptureAccess() ? try await Film(windows: [CGWindowID(backdrop.windowNumber), id], rect: area, frame: screenFrame, id: displayID,
                                                                          to: folder.appendingPathComponent("morph-\(mode)\(BarView.reduced ? "-reduced" : "").mov")) : nil
            try await Task.sleep(for: .milliseconds(700))
            bar.finish()
            var widths: [Int] = []
            for _ in 0..<40 { widths.append(Int(glass().width)); try await Task.sleep(for: .milliseconds(10)) }
            note("\(mode): changes size in steps: \(widths.reduce(into: [Int]()) { if $0.last != $1 { $0.append($1) } })", BarView.reduced || Set(widths).count > 4)
            try await Task.sleep(for: .milliseconds(500))
            try await shoot("finishing", id, top)
            var closed = false
            bar.onClose = { closed = true }
            bar.model.picture = image
            bar.show(recording, outcome: .pasted(appName: "Claude"), asText: false)
            try await Task.sleep(for: .milliseconds(900))
            let small = glass()
            note("\(mode): stays in place: \(recordingShape) to \(small)", abs(small.midX - recordingShape.midX) < 1 && abs(small.maxY - recordingShape.maxY) < 1)
            try await shoot("pill", id, top)
            bar.follow(far)
            note("\(mode): stays closed with the pointer elsewhere", !bar.model.open)
            bar.follow(NSPoint(x: small.midX, y: small.midY))
            try await Task.sleep(for: .milliseconds(900))
            let large = glass()
            note("\(mode): opens downward: \(large)", bar.model.open && large.height > 180 && abs(large.maxY - small.maxY) < 1 && window.contains(large))
            note("\(mode): takes clicks when open", !bar.panel.ignoresMouseEvents)
            try await shoot("pill-open", id, area)
            bar.follow(far)
            try await Task.sleep(for: .milliseconds(350))
            bar.follow(far)
            note("\(mode): closes again when the pointer leaves", !bar.model.open)
            try await Task.sleep(for: .milliseconds(700))
            try await film?.stop()
            bar.setOpen(true)
            try await Task.sleep(for: .milliseconds(500))
            click(bar.panel, NSPoint(x: window.width / 2, y: window.height - bar.model.frame.maxY + 6 + 15)) // Close is the last action
            try await Task.sleep(for: .milliseconds(200))
            note("\(mode): Close closes", closed && !bar.panel.isVisible)

            // A voice note
            let voice = FloatingBar(screen: screen, voiceNote: true, onStop: { pressed.append("stop") }), voiceID = CGWindowID(voice.panel.windowNumber)
            voice.panel.orderFrontRegardless()
            voice.model.seconds = 12
            voice.model.levels = [0.25, 0.5, 0.8, 1, 0.65, 0.4, 0.55]
            try await Task.sleep(for: .milliseconds(400))
            try await shoot("voice-note", voiceID, top)
            let onlyStop = try await press(voice)
            note("\(mode): a voice note only has stop", onlyStop == ["stop"])
            voice.finish()
            let words = VoiceNote(recordedAt: now, duration: 12, text: "Move the history up here")
            voice.show(words, file: folder, outcome: .pasted(appName: "Claude"))
            try await Task.sleep(for: .milliseconds(700))
            try await shoot("voice-note-pill", voiceID, top)
            voice.setOpen(true)
            try await Task.sleep(for: .milliseconds(700))
            try await shoot("voice-note-open", voiceID, area)
            voice.close()
            let silent = FloatingBar(screen: screen, voiceNote: true, onStop: {})
            silent.panel.orderFrontRegardless()
            silent.show(nil, outcome: .copiedOnly)
            try await Task.sleep(for: .milliseconds(700))
            try await shoot("voice-note-silent", CGWindowID(silent.panel.windowNumber), top)
            silent.close()
            let told = FloatingBar(screen: screen, voiceNote: true, onStop: {})
            told.panel.orderFrontRegardless()
            told.say("Select some text first", "Then say what to change")
            try await Task.sleep(for: .milliseconds(700))
            try await shoot("told", CGWindowID(told.panel.windowNumber), top)
            told.close()

            let pausing = makeBar(fade: 3)
            pausing.model.onPause = { pressed.append("pause") }
            pausing.model.canPause = true
            try await Task.sleep(for: .milliseconds(400))
            try await shoot("bar-can-pause", CGWindowID(pausing.panel.windowNumber), top)
            let withPause = try await press(pausing)
            note("\(mode): with pausing: draw, pause, stop", withPause == ["draw", "pause", "stop"])
            pausing.model.paused = true
            try await Task.sleep(for: .milliseconds(500))
            try await shoot("bar-paused", CGWindowID(pausing.panel.windowNumber), top)
            pausing.close()

            let picker = AreaPicker(screen: screen)
            var picked = "nothing"
            picker.pick { picked = $0 == nil ? "canceled" : "picked" }
            try await Task.sleep(for: .milliseconds(400))
            try await shoot("picker", picker.window, screenFrame)
            picker.cancel()
            note("\(mode): the picker can be canceled", picked == "canceled")
            let part = OverlayController(screen: screen)
            part.record(only: CGRect(x: (screenFrame.width * 0.2).rounded(), y: (screenFrame.height * 0.25).rounded(), width: (screenFrame.width * 0.5).rounded(), height: (screenFrame.height * 0.5).rounded()))
            part.panel.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(300))
            try await shoot("part", CGWindowID(part.panel.windowNumber), screenFrame)
            part.panel.orderOut(nil)

            // Drawing that stays on
            let drawing = makeBar(fade: 3)
            try await Task.sleep(for: .milliseconds(400))
            let draws = CGPreflightScreenCaptureAccess() ? try await Film(windows: [CGWindowID(backdrop.windowNumber), CGWindowID(drawing.panel.windowNumber)], rect: top, frame: screenFrame, id: displayID,
                                                                           to: folder.appendingPathComponent("draws-\(mode)\(BarView.reduced ? "-reduced" : "").mov")) : nil
            try await Task.sleep(for: .milliseconds(300))
            drawing.setDrawing(true, stays: true)
            try await Task.sleep(for: .milliseconds(700))
            try await shoot("bar-drawing-stays-on", CGWindowID(drawing.panel.windowNumber), top)
            drawing.setDrawing(false, stays: false)
            try await Task.sleep(for: .milliseconds(700))
            try await draws?.stop()
            drawing.close()

            // With one more action, it has to fit as well.
            let asking = makeBar(fade: 3)
            asking.model.picture = image
            asking.show(recording, outcome: .needsPermission, asText: true)
            asking.setOpen(true)
            try await Task.sleep(for: .milliseconds(700))
            note("\(mode): longest result fits its window (\(asking.model.frame))", asking.model.frame.maxY < window.height && asking.model.frame.height > 200)
            try await shoot("pill-permission", CGWindowID(asking.panel.windowNumber), area)
            asking.close()

            for (name, place) in [("bottom", BarPlace.bottom)] {
                let other = FloatingBar(screen: screen, place: place, onDraw: { pressed.append("draw") }, onClear: {}, onStop: { pressed.append("stop") })
                other.elapsed = { 24 }
                other.panel.orderFrontRegardless()
                other.model.seconds = 24
                other.model.levels = [0.25, 0.5, 0.8, 1, 0.65, 0.4, 0.55]
                let frame = other.panel.frame, otherID = CGWindowID(other.panel.windowNumber)
                let strip = place == .top ? top : NSRect(x: frame.minX - 20, y: frame.minY, width: 560, height: 90)
                let whole = place == .top ? area : NSRect(x: frame.minX - 20, y: frame.minY, width: 560, height: 290)
                func shape() -> NSRect { let f = other.model.frame; return NSRect(x: frame.minX + f.minX, y: frame.maxY - f.maxY, width: f.width, height: f.height) }
                try await Task.sleep(for: .milliseconds(400))
                try await shoot("bar-\(name)", otherID, strip)
                let buttons = try await press(other)
                note("\(mode), \(name): draw and stop work", buttons == ["draw", "stop"])
                let recordingShape = shape()
                if place == .bottom { note("\(mode), \(name): sits at the bottom: \(recordingShape)", abs(recordingShape.minY - screen.visibleFrame.minY - 10) < 2) }
                other.finish()
                try await Task.sleep(for: .milliseconds(600))
                try await shoot("bar-\(name)-transcribing", otherID, strip)
                other.step(.polishing)
                try await Task.sleep(for: .milliseconds(600))
                try await shoot("bar-\(name)-polishing", otherID, strip)
                other.step(.packing)
                try await Task.sleep(for: .milliseconds(600))
                try await shoot("bar-\(name)-packing", otherID, strip)
                other.model.picture = image
                other.show(recording, outcome: .pasted(appName: "Claude"), asText: false)
                try await Task.sleep(for: .milliseconds(800))
                let small = shape()
                try await shoot("bar-\(name)-result", otherID, strip)
                other.setOpen(true)
                try await Task.sleep(for: .milliseconds(800))
                let large = shape()
                if place == .bottom {
                    note("\(mode), \(name): opens upward: \(large)", large.height > 180 && abs(large.minY - small.minY) < 1 && frame.contains(large))
                } else {
                    note("\(mode), \(name): opens downward: \(large)", large.height > 180 && abs(large.maxY - small.maxY) < 1 && frame.contains(large))
                }
                try await shoot("bar-\(name)-open", otherID, whole)
                other.close()
            }
            let goes = makeBar(fade: 3)
            var gone = false
            goes.onClose = { gone = true }
            Settings.shared.resultStay = .none
            goes.finish()
            goes.show(recording, outcome: .pasted(appName: "Claude"), asText: false)
            try await Task.sleep(for: .milliseconds(600))
            note("\(mode): goes away at once after pasting, if that's wanted", gone && !goes.panel.isVisible)
            let waits = makeBar(fade: 3)
            waits.finish()
            waits.show(recording, outcome: .copiedOnly, asText: false)
            try await Task.sleep(for: .milliseconds(600))
            note("\(mode): but stays if you have to paste yourself", waits.panel.isVisible && waits.model.phase == .result)
            waits.close()
            Settings.shared.resultStay = .long

            // Ink, with made-up mouse and Control input
            checkInk(note, mode, screen)
            checkDoubleTap(note, mode, screen)

            if UserDefaults.standard.bool(forKey: "noMenu") { continue }
            // The menu
            let menu = NSMenu()
            delegate.menuNeedsUpdate(menu)
            let corner = NSPoint(x: screen.frame.midX, y: screen.visibleFrame.maxY - 40)
            let rect = NSRect(x: corner.x - 40, y: corner.y - 330, width: 420, height: 360)
            let back = CGWindowID(backdrop.windowNumber), url = folder.appendingPathComponent("final-menu-\(mode).png")
            let outcome = OSAllocatedUnfairLock(initialState: false)
            // An open menu blocks the main queue, so this can't be a task on the main actor.
            Timer.onMain(every: 0.5, repeats: false) {
                let pid = ProcessInfo.processInfo.processIdentifier
                let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
                guard let id = list.first(where: { $0[kCGWindowOwnerPID as String] as? Int32 == pid && ($0[kCGWindowLayer as String] as? Int ?? 0) > 3 })?[kCGWindowNumber as String] as? UInt32 else { return }
                Task.detached {
                    do { try await picture([back, id], rect, frame: screenFrame, id: displayID, url); outcome.withLock { $0 = true } } catch {}
                }
            }
            let end = Timer.onMain(every: 1.3, repeats: false) { menu.cancelTracking() }
            menu.popUp(positioning: nil, at: corner, in: nil)
            end.invalidate()
            try await Task.sleep(for: .milliseconds(300))
            note("\(mode): menu opens", outcome.withLock { $0 })
        }
        try report.joined(separator: "\n").appending("\n").write(to: folder.appendingPathComponent("window-check.txt"), atomically: true, encoding: .utf8)
    }

    /// Only goes to our own window, and doesn't move the pointer.
    private static func click(_ window: NSWindow, _ p: NSPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { window.sendEvent(e) }
        }
    }

    /// Only the given windows are in the picture.
    nonisolated private static func picture(_ ids: [CGWindowID], _ rect: NSRect, frame: NSRect, id: CGDirectDisplayID, _ url: URL) async throws {
        try await Shots.take(ids, rect, frame: frame, id: id, to: url)
    }
}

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

/// Draws on an overlay that isn't on the screen.
@MainActor
private func checkInk(_ note: (String, Bool) -> Void, _ mode: String, _ screen: NSScreen) {
    let start = ProcessInfo.processInfo.systemUptime
    /// Holds Control for a while and draws a line. `keyAt` is when another key is pressed.
    func marks(_ steps: [(hold: TimeInterval, mouse: ClosedRange<TimeInterval>, length: CGFloat, keyAt: TimeInterval?)]) -> [Int] {
        let overlay = OverlayController(screen: screen)
        var kept: [Int] = [], now = start, keys: UInt32 = 0
        overlay.onEvent = { if case .mark(let n, _, _) = $0.kind { kept.append(n) } }
        overlay.onMarkDropped = { n in kept.removeAll { $0 == n } }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat) {
            guard let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: 300 + x, y: 300), modifierFlags: .control, timestamp: now,
                                             windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            switch type {
            case .leftMouseDown: if overlay.isDrawing { overlay.view.mouseDown(with: e) }
            case .leftMouseDragged: overlay.view.mouseDragged(with: e)
            default: overlay.view.mouseUp(with: e)
            }
        }
        for s in steps {
            let from = now, end = max(s.hold, s.mouse.upperBound) + 0.1
            var down = false, up = false
            while now - from < end {
                let t = now - from
                if let k = s.keyAt, t >= k, keys == 0 { keys = 1 }
                overlay.updateDrawKey(control: t < s.hold, otherModifiers: false, keys: keys, mouseDown: down && !up, now: now)
                if t >= s.mouse.lowerBound, !down { down = true; mouse(.leftMouseDown, 0) }
                if down, !up { mouse(.leftMouseDragged, s.length * min(1, (t - s.mouse.lowerBound) / (s.mouse.upperBound - s.mouse.lowerBound))) }
                if t >= s.mouse.upperBound, !up { up = true; mouse(.leftMouseUp, s.length) }
                now += 1.0 / 60
            }
            keys = 0
            now += 1
        }
        return kept
    }
    note("\(mode): draws the moment Control is down", marks([(1, 0.02...0.5, 200, nil)]) == [1])
    note("\(mode): drops a stroke with Control held 0.1 s", marks([(0.1, 0.02...0.3, 200, nil)]) == [])
    note("\(mode): keeps one with Control held 0.25 s", marks([(0.25, 0.02...0.6, 200, nil)]) == [1])
    note("\(mode): drops an 8 px stroke, keeps a 20 px one", marks([(1, 0.1...0.5, 8, nil), (1, 0.1...0.5, 20, nil)]) == [1])
    note("\(mode): a shortcut drops the stroke being drawn", marks([(1, 0.1...0.8, 200, 0.4)]) == [])
    note("\(mode): and one that has just ended", marks([(1, 0.1...0.3, 200, 0.5)]) == [])
    note("\(mode): but not one from a while before", marks([(2, 0.1...0.5, 200, 1.5)]) == [1])
    note("\(mode): numbers stay in order", marks([(1, 0.1...0.5, 200, nil), (1, 0.1...0.5, 5, nil), (1, 0.1...0.3, 200, 0.5), (1, 0.1...0.5, 200, nil)]) == [1, 2])
}

/// Taps Control in made-up ways, and draws without holding it.
@MainActor
private func checkDoubleTap(_ note: (String, Bool) -> Void, _ mode: String, _ screen: NSScreen) {
    typealias Span = ClosedRange<TimeInterval>
    /// Whether drawing is on at the end, and which strokes were kept.
    func run(_ control: [Span], keyAt: TimeInterval? = nil, shift: Span? = nil, mouse: Span? = nil, length: CGFloat = 200, then: ((OverlayController) -> Void)? = nil) -> (on: Bool, marks: Int, dropped: Int) {
        let overlay = OverlayController(screen: screen)
        var marks = 0, dropped = 0, down = false, t = 0.0
        let start = ProcessInfo.processInfo.systemUptime
        overlay.onEvent = { if case .mark = $0.kind { marks += 1 } }
        overlay.onMarkDropped = { _ in dropped += 1 }
        func send(_ type: NSEvent.EventType, _ x: CGFloat) {
            guard let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: 300 + x, y: 300), modifierFlags: [], timestamp: start + t,
                                             windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            switch type {
            case .leftMouseDown: if overlay.isDrawing { overlay.view.mouseDown(with: e) }
            case .leftMouseDragged: overlay.view.mouseDragged(with: e)
            default: overlay.view.mouseUp(with: e)
            }
        }
        while t < 3 {
            let pressed = mouse?.contains(t) == true
            overlay.updateDrawKey(control: control.contains { $0.contains(t) }, otherModifiers: shift?.contains(t) == true,
                                  keys: keyAt.map { t >= $0 } == true ? 1 : 0, mouseDown: pressed, now: start + t)
            if pressed, !down { send(.leftMouseDown, 0) }
            if pressed, let m = mouse { send(.leftMouseDragged, length * (t - m.lowerBound) / (m.upperBound - m.lowerBound)) }
            if !pressed, down { send(.leftMouseUp, length) }
            down = pressed
            t += 1.0 / 60
        }
        then?(overlay)
        return (overlay.isDrawing, marks, dropped)
    }
    let a: Span = 0.1...0.18, b: Span = 0.3...0.38
    note("\(mode): one tap does nothing", run([a]).on == false)
    note("\(mode): two taps turn drawing on, and draw nothing", run([a, b]) == (true, 0, 0))
    note("\(mode): two more turn it off", run([a, b, 1...1.08, 1.2...1.28]).on == false)
    note("\(mode): three quick taps are one double-tap", run([a, b, 0.5...0.58]).on == true)
    note("\(mode): two slow taps do nothing", run([a, 0.6...0.68]).on == false)
    note("\(mode): a tap and a hold do nothing", run([a, 0.3...0.9]).on == false)
    note("\(mode): ⌃C as the second tap does nothing", run([a, b], keyAt: 0.33).on == false)
    note("\(mode): ⌃C as the first tap does nothing", run([a, b], keyAt: 0.14).on == false)
    note("\(mode): a key between the taps does nothing", run([a, b], keyAt: 0.24).on == false)
    note("\(mode): another modifier does nothing", run([a, b], shift: 0.28...0.4).on == false)
    note("\(mode): a click between the taps does nothing", run([a, b], mouse: 0.2...0.26).on == false)
    note("\(mode): a stroke while it's on is kept, without Control", run([a, b], mouse: 1...1.5) == (true, 1, 0))
    note("\(mode): also a fast one", run([a, b], mouse: 1...1.08) == (true, 1, 0))
    note("\(mode): but not a tiny one", run([a, b], mouse: 1...1.5, length: 8).marks == 0)
    note("\(mode): esc turns it off", run([a, b], then: { $0.stopDrawMode() }).on == false)
    note("\(mode): ⌥⇧D turns it off", run([a, b], then: { $0.toggleDrawMode() }).on == false)
    note("\(mode): stopping the recording turns it off", run([a, b], then: { $0.close() }).on == false)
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
