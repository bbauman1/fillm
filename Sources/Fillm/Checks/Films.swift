import AppKit
import ScreenCaptureKit

@MainActor
enum Films {
    static func run(in folder: URL) async throws {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        guard let display = screen.displayID, CGPreflightScreenCaptureAccess() else { throw CocoaError(.featureUnsupported) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let only = UserDefaults.standard.string(forKey: "only"), root = Output.cacheRoot
        Settings.shared.resultStay = .long
        Output.cacheRoot = folder.appendingPathComponent("library", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: Output.cacheRoot)
            Output.cacheRoot = root
        }
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let set = FilmSet(screen: screen, display: display, folder: folder, mode: dark ? "dark" : "light")
            try await Task.sleep(for: .milliseconds(400))
            if only == nil || only == "recording" { try await set.recording() }
            if only == nil || only == "screenshot" { try await set.screenshot() }
            if only == nil || only == "area" { try await set.area() }
            if only == nil || only == "voice-note" { try await set.voiceNote() }
            set.close()
        }
    }
}

@MainActor
final class FilmSet {
    private let screen: NSScreen
    private let display: CGDirectDisplayID
    private let folder: URL
    private let mode: String
    private let backdrop: NSWindow
    private let pointer: NSWindow
    private let size: CGSize
    private var at = CGPoint.zero
    private var follow: (CGPoint) -> Void = { _ in }
    private var draws = false
    private var ring = true
    private var pausedAt: Date?
    private var skipped = 0.0
    private var began = Date()
    private var result: CGImage?

    init(screen: NSScreen, display: CGDirectDisplayID, folder: URL, mode: String) {
        (self.screen, self.display, self.folder, self.mode) = (screen, display, folder, mode)
        size = screen.frame.size
        backdrop = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        backdrop.isReleasedWhenClosed = false
        backdrop.contentView = MockScreen(frame: NSRect(origin: .zero, size: size), menu: screen.frame.maxY - screen.visibleFrame.maxY)
        backdrop.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        backdrop.ignoresMouseEvents = true
        backdrop.orderFrontRegardless()
        let arrow = NSCursor.arrow.image
        pointer = NSWindow(contentRect: NSRect(origin: .zero, size: arrow.size), styleMask: .borderless, backing: .buffered, defer: false)
        pointer.isReleasedWhenClosed = false
        pointer.isOpaque = false
        pointer.backgroundColor = .clear
        pointer.hasShadow = false
        pointer.contentView = NSImageView(image: arrow)
        pointer.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 3)
        pointer.ignoresMouseEvents = true
        pointer.orderFrontRegardless()
    }

    func close() {
        backdrop.orderOut(nil)
        pointer.orderOut(nil)
    }

    private var window: CGRect { flip(MockScreen.window(in: size)) }
    private var pay: CGRect { flip(MockScreen.pay(in: size)) }
    private var total: CGRect { flip(MockScreen.total(in: size)) }
    private var wide: NSRect { NSRect(x: screen.frame.minX + window.minX - 70, y: screen.frame.minY + window.minY - 50, width: window.width + 140, height: size.height - window.minY + 50) }
    private var strip: NSRect { NSRect(x: screen.frame.midX - 330, y: screen.frame.maxY - 230, width: 660, height: 230) }

    private func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height) }
    private func global(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + screen.frame.minX, y: p.y + screen.frame.minY) }
    private func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    private func move(to p: CGPoint) {
        at = p
        let spot = NSCursor.arrow.hotSpot, g = global(p)
        pointer.setFrameOrigin(NSPoint(x: g.x - spot.x, y: g.y - pointer.frame.height + spot.y))
        follow(p)
    }

    private func glide(to end: CGPoint, _ seconds: Double, each: (CGPoint) -> Void = { _ in }) async {
        let from = at, steps = max(1, Int(seconds * 60))
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps), eased = t * t * (3 - 2 * t)
            move(to: CGPoint(x: from.x + (end.x - from.x) * eased, y: from.y + (end.y - from.y) * eased))
            each(at)
            await wait(1.0 / 60)
        }
    }

    private func send(_ type: NSEvent.EventType, _ p: CGPoint, to view: NSView, shift: Bool = false) {
        guard let event = NSEvent.mouseEvent(with: type, location: p, modifierFlags: shift ? .shift : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        default: view.mouseUp(with: event)
        }
    }

    private func draw(_ points: [CGPoint], _ seconds: Double, on view: NSView) async {
        guard let first = points.first, let last = points.last else { return }
        let steps = max(2, Int(seconds * 60))
        var sent = 1
        move(to: first)
        send(.leftMouseDown, first, to: view)
        for i in 1...steps {
            let upTo = max(sent, points.count * i / steps)
            for point in points[sent..<upTo] { send(.leftMouseDragged, point, to: view) }
            sent = upTo
            move(to: points[sent - 1])
            await wait(1.0 / 60)
        }
        send(.leftMouseUp, last, to: view)
    }

    private func dense(_ corners: [CGPoint]) -> [CGPoint] {
        var points: [CGPoint] = []
        for (a, b) in zip(corners, corners.dropFirst()) {
            let n = max(1, Int(hypot(b.x - a.x, b.y - a.y) / 4))
            for i in 0..<n {
                let t = CGFloat(i) / CGFloat(n), sway = sin(CGFloat(points.count) * 0.21) * 1.2
                points.append(CGPoint(x: a.x + (b.x - a.x) * t + sway, y: a.y + (b.y - a.y) * t - sway))
            }
        }
        return points + [corners[corners.count - 1]]
    }

    private func loop(around r: CGRect) -> [CGPoint] {
        (0...84).map { i in
            let a = 2.2 + 6.28 * 1.06 * CGFloat(i) / 84, sway = 1 + 0.035 * sin(a * 3 + 1)
            return CGPoint(x: r.midX + (r.width / 2 + 18) * cos(a) * sway, y: r.midY + (r.height / 2 + 14) * sin(a) * sway)
        }
    }

    private func arrow(from a: CGPoint, to b: CGPoint) -> [CGPoint] {
        let length = hypot(b.x - a.x, b.y - a.y), head = min(26, length * 0.3), angle = atan2(b.y - a.y, b.x - a.x)
        func back(_ turn: CGFloat) -> CGPoint { CGPoint(x: b.x - head * cos(angle + turn), y: b.y - head * sin(angle + turn)) }
        return dense([a, b, back(0.6), b, back(-0.6)])
    }

    private func level() -> Float {
        let t = Date().timeIntervalSince(began)
        return Float(0.004 + 0.14 * pow(abs(sin(t * 5.1) * sin(t * 1.7 + 1)), 1.5))
    }

    private func film(_ name: String, _ rect: NSRect, _ scene: () async throws -> Void) async throws {
        let film = try await Film(windows: [], rect: rect, frame: screen.frame, id: display, to: folder.appendingPathComponent("\(name)-\(mode).mov"))
        await wait(0.4)
        try await scene()
        try await film.stop()
        follow = { _ in }
    }

    private func bar(voiceNote: Bool = false) -> FloatingBar {
        let bar = FloatingBar(screen: screen, voiceNote: voiceNote, onDraw: {}, onClear: {}, onStop: {})
        began = Date()
        (pausedAt, skipped) = (nil, 0)
        bar.pointer = { [weak self] in self.map { $0.global($0.at) } ?? .zero }
        bar.elapsed = { [weak self] in self.map { ($0.pausedAt ?? Date()).timeIntervalSince($0.began) - $0.skipped } ?? 0 }
        return bar
    }

    private func center(of bar: FloatingBar) -> CGPoint {
        let f = bar.model.frame, w = bar.panel.frame
        return CGPoint(x: w.minX + f.midX - screen.frame.minX, y: w.maxY - f.minY - 18 - screen.frame.minY)
    }

    func recording() async throws {
        let overlay = OverlayController(screen: screen), bar = bar()
        overlay.view.fadeAfter = 3
        overlay.view.cleansShapes = true
        overlay.view.keepsStroke = { true }
        overlay.panel.orderFrontRegardless()
        bar.model.canPause = true
        (draws, ring) = (false, true)
        let voice = Timer.onMain(every: 1.0 / 30) { [weak self] in
            if let self { bar.heard(self.pausedAt == nil ? self.level() : 0) }
        }
        defer { voice.invalidate() }
        let picture = NSImage(size: size)
        if let view = backdrop.contentView, let copy = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: copy)
            picture.addRepresentation(copy)
        }
        let made = Recording(folder: folder, videoURL: folder.appendingPathComponent("none.mp4"), transcriptURL: folder.appendingPathComponent("none.md"),
                             frameURLs: (0..<4).map { folder.appendingPathComponent("\($0).png") }, pdfURL: nil, duration: 9) { _, _ in "" }
        move(to: CGPoint(x: window.minX + 300, y: window.minY + 150))
        follow = { [weak self] p in
            if let self { overlay.view.moveCursor(to: p, visible: self.ring, drawing: self.draws) }
        }
        try await film("recording", wide) {
            bar.show()
            follow(at)
            await wait(1.2)
            await glide(to: CGPoint(x: pay.midX, y: pay.midY), 0.7)
            await wait(0.2)
            overlay.view.ripple(at: at)
            await wait(0.8)
            draws = true
            bar.setDrawing(true, stays: false)
            follow(at)
            await wait(0.5)
            let circle = loop(around: pay)
            await glide(to: circle[0], 0.25)
            await draw(circle, 0.9, on: overlay.view)
            await wait(0.6)
            let tip = CGPoint(x: total.minX - 12, y: total.midY)
            await glide(to: CGPoint(x: tip.x - 150, y: tip.y - 44), 0.45)
            await draw(arrow(from: at, to: tip), 0.7, on: overlay.view)
            await wait(0.5)
            draws = false
            bar.setDrawing(false, stays: false)
            follow(at)
            await wait(0.9)
            pausedAt = Date()
            bar.model.paused = true
            ring = false
            follow(at)
            await wait(0.7)
            await wait(0.6)
            skipped += Date().timeIntervalSince(pausedAt ?? Date())
            pausedAt = nil
            bar.model.paused = false
            ring = true
            follow(at)
            await wait(1.2)
            ring = false
            follow(at)
            bar.finish()
            overlay.close()
            await wait(1.1)
            bar.step(.packing)
            await wait(1.0)
            bar.model.picture = picture
            bar.show(made, outcome: .pasted(appName: "Claude"), asText: false)
            await wait(1.3)
            await glide(to: center(of: bar), 0.6)
            await wait(1.7)
            await glide(to: CGPoint(x: window.midX + 200, y: window.maxY - 120), 0.5)
            await wait(1.0)
            bar.fade()
            await wait(0.5)
        }
        bar.close()
    }

    func screenshot() async throws {
        let picker = AreaPicker(screen: screen, hint: AreaPicker.picture, stays: true, windows: [.init(frame: window, app: "Store")])
        let shot = folder.appendingPathComponent("mock-\(mode).png")
        try await Shots.take([CGWindowID(backdrop.windowNumber)], NSRect(origin: global(window.origin), size: window.size), frame: screen.frame, id: display, to: shot)
        guard let source = CGImageSourceCreateWithURL(shot as CFURL, nil), let picture = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CocoaError(.fileReadCorruptFile) }
        try? FileManager.default.removeItem(at: shot)
        move(to: CGPoint(x: window.minX - 40, y: window.minY + 60))
        try await film("screenshot", wide) {
            picker.pick { _ in }
            picker.panel.ignoresMouseEvents = true
            follow = { picker.view.hover(at: $0) }
            await wait(0.9)
            await glide(to: CGPoint(x: window.midX - 60, y: window.midY + 90), 0.8)
            await wait(0.5)
            follow = { _ in }
            send(.leftMouseDown, at, to: picker.view)
            send(.leftMouseUp, at, to: picker.view)
            let editor = ShotEditor(screen: screen, area: window, picture: picture), canvas = editor.view.canvas
            editor.panel.ignoresMouseEvents = true
            editor.view.onEnd = { [weak self] image, _ in self?.result = image }
            editor.panel.orderFrontRegardless()
            editor.view.arrive()
            picker.close()
            await wait(1.0)
            let circle = loop(around: pay)
            await glide(to: circle[0], 0.45)
            await draw(circle, 0.9, on: canvas)
            await wait(0.5)
            let note = CGPoint(x: pay.minX - 250, y: pay.midY + 70)
            await glide(to: note, 0.45)
            send(.leftMouseDown, at, to: canvas)
            send(.leftMouseUp, at, to: canvas)
            await wait(0.45)
            let words = "Make this bigger"
            for count in 1...words.count {
                canvas.type(String(words.prefix(count)))
                await wait(0.05)
            }
            await wait(0.35)
            canvas.commit()
            await wait(0.3)
            let from = CGPoint(x: note.x + 150, y: note.y - 14)
            await glide(to: from, 0.3)
            await draw(arrow(from: from, to: CGPoint(x: pay.minX - 26, y: pay.midY + 12)), 0.6, on: canvas)
            await wait(0.8)
            let tools = editor.view.tools.frame
            await glide(to: CGPoint(x: tools.maxX - 18, y: tools.midY), 0.5)
            await wait(0.3)
            editor.view.finish(paste: true)
            editor.panel.orderOut(nil)
            guard let result, let saved = try? await Screenshot.save(result) else { return }
            try? FileManager.default.copyItem(at: saved.file, to: folder.appendingPathComponent("still-screenshot-file-\(mode).png"))
            let bar = bar()
            bar.show(saved, outcome: .pasted(appName: "Claude"), asText: false)
            bar.show()
            await wait(2.4)
            bar.fade()
            await wait(0.5)
            bar.close()
        }
    }

    func area() async throws {
        let picker = AreaPicker(screen: screen, windows: [.init(frame: window, app: "Store")])
        let part = CGRect(x: window.minX + 200, y: window.minY + 20, width: window.width - 220, height: window.height - 84)
        move(to: CGPoint(x: window.minX - 40, y: window.minY + 60))
        try await film("area", wide) {
            picker.pick { _ in }
            picker.panel.ignoresMouseEvents = true
            follow = { picker.view.hover(at: $0) }
            await wait(0.9)
            await glide(to: CGPoint(x: part.minX, y: part.maxY), 0.8)
            await wait(0.5)
            follow = { _ in }
            send(.leftMouseDown, at, to: picker.view)
            await glide(to: CGPoint(x: part.maxX, y: part.minY), 0.9) { send(.leftMouseDragged, $0, to: picker.view) }
            await wait(0.3)
            send(.leftMouseUp, at, to: picker.view)
            let overlay = OverlayController(screen: screen), bar = bar()
            overlay.record(only: part)
            overlay.panel.orderFrontRegardless()
            (draws, ring) = (false, true)
            follow = { [weak self] p in
                if let self { overlay.view.moveCursor(to: p, visible: self.ring, drawing: false) }
            }
            let voice = Timer.onMain(every: 1.0 / 30) { [weak self] in
                if let self { bar.heard(self.level()) }
            }
            bar.model.canPause = true
            bar.show()
            await glide(to: CGPoint(x: part.midX, y: part.midY), 0.6)
            await wait(1.2)
            await wait(0.6)
            voice.invalidate()
            bar.fade()
            overlay.close()
            await wait(0.5)
            bar.close()
        }
    }

    func voiceNote() async throws {
        let bar = bar(voiceNote: true)
        let voice = Timer.onMain(every: 1.0 / 30) { [weak self] in
            if let self { bar.heard(self.level()) }
        }
        move(to: CGPoint(x: window.midX + 200, y: window.maxY - 120))
        try await film("voice-note", strip) {
            bar.show()
            await wait(2.6)
            voice.invalidate()
            bar.finish()
            await wait(1.0)
            bar.step(.polishing)
            await wait(1.1)
            bar.show(VoiceNote(recordedAt: Date(), duration: 3, text: "Make the pay button bigger."), outcome: .pasted(appName: "Claude"))
            await wait(2.2)
            bar.fade()
            await wait(0.5)
        }
        bar.close()
    }
}

final class MockScreen: NSView {
    private let top: CGFloat

    init(frame: NSRect, menu: CGFloat) {
        top = menu
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    static func window(in size: CGSize) -> CGRect { CGRect(x: ((size.width - 880) / 2).rounded(), y: 170, width: 880, height: 520) }

    static func pay(in size: CGSize) -> CGRect {
        let w = window(in: size)
        return CGRect(x: w.maxX - 32 - 92, y: w.maxY - 34 - 30, width: 92, height: 30)
    }

    static func total(in size: CGSize) -> CGRect {
        let w = window(in: size)
        return CGRect(x: w.maxX - 32 - 78, y: w.minY + 312, width: 78, height: 24)
    }

    private func text(_ string: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular, _ color: NSColor = .labelColor, at point: CGPoint, right: Bool = false) {
        let line = NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
        line.draw(at: CGPoint(x: right ? point.x - line.size().width : point.x, y: point.y))
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let sky = dark ? [NSColor(srgbRed: 0.36, green: 0.22, blue: 0.58, alpha: 1), NSColor(srgbRed: 0.07, green: 0.20, blue: 0.42, alpha: 1)]
            : [NSColor(srgbRed: 0.99, green: 0.80, blue: 0.68, alpha: 1), NSColor(srgbRed: 0.56, green: 0.72, blue: 0.98, alpha: 1)]
        NSGradient(colors: sky)?.draw(in: bounds, angle: -35)
        NSColor.windowBackgroundColor.withAlphaComponent(0.5).setFill()
        CGRect(x: 0, y: 0, width: bounds.width, height: top).fill()
        var x: CGFloat = 22
        for (i, name) in ["Store", "File", "Edit", "View", "Window", "Help"].enumerated() {
            text(name, 13, i == 0 ? .bold : .medium, at: CGPoint(x: x, y: (top - 16) / 2))
            x += NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .bold)]).size().width + 20
        }

        let w = Self.window(in: bounds.size), shape = NSBezierPath(roundedRect: w, xRadius: 14, yRadius: 14)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.6 : 0.28)
        shadow.shadowBlurRadius = 40
        shadow.shadowOffset = NSSize(width: 0, height: -14)
        shadow.set()
        NSColor.windowBackgroundColor.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        CGRect(x: w.minX, y: w.minY, width: 190, height: w.height).fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.separatorColor.setStroke()
        shape.lineWidth = 1
        shape.stroke()
        for (i, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            color.setFill()
            NSBezierPath(ovalIn: CGRect(x: w.minX + 18 + CGFloat(i) * 20, y: w.minY + 18, width: 12, height: 12)).fill()
        }
        for (i, name) in ["Cart", "Checkout", "Orders", "Settings"].enumerated() {
            let row = CGRect(x: w.minX + 12, y: w.minY + 58 + CGFloat(i) * 34, width: 166, height: 28)
            if i == 1 {
                NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
                NSBezierPath(roundedRect: row, xRadius: 7, yRadius: 7).fill()
            }
            text(name, 13, i == 1 ? .semibold : .regular, at: CGPoint(x: row.minX + 12, y: row.minY + 6))
        }
        let left = w.minX + 190 + 36, right = w.maxX - 32
        text("Your order", 24, .bold, at: CGPoint(x: left, y: w.minY + 34))
        text("3 items, arriving Thursday", 13, .regular, .secondaryLabelColor, at: CGPoint(x: left, y: w.minY + 70))
        for (i, item) in [("Wireless keyboard", "$89.00", NSColor.systemIndigo), ("USB-C cable, 2 m", "$14.00", .systemTeal), ("Laptop stand", "$45.00", .systemOrange)].enumerated() {
            let y = w.minY + 112 + CGFloat(i) * 60
            item.2.setFill()
            NSBezierPath(roundedRect: CGRect(x: left, y: y, width: 40, height: 40), xRadius: 9, yRadius: 9).fill()
            text(item.0, 14, .medium, at: CGPoint(x: left + 54, y: y + 3))
            text("In stock", 12, .regular, .secondaryLabelColor, at: CGPoint(x: left + 54, y: y + 22))
            text(item.1, 14, .regular, at: CGPoint(x: right, y: y + 11), right: true)
            NSColor.separatorColor.setFill()
            CGRect(x: left, y: y + 50, width: right - left, height: 1).fill()
        }
        let total = Self.total(in: bounds.size)
        text("Total", 16, .semibold, at: CGPoint(x: left, y: total.minY + 2))
        text("$148.00", 16, .semibold, at: CGPoint(x: right, y: total.minY + 2), right: true)
        let pay = Self.pay(in: bounds.size), coupon = CGRect(x: pay.minX - 12 - 124, y: pay.minY, width: 124, height: 30)
        NSColor.labelColor.withAlphaComponent(0.09).setFill()
        NSBezierPath(roundedRect: coupon, xRadius: 15, yRadius: 15).fill()
        text("Apply coupon", 13, .medium, at: CGPoint(x: coupon.minX + 19, y: coupon.minY + 7))
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: pay, xRadius: 15, yRadius: 15).fill()
        text("Pay now", 13, .semibold, .white, at: CGPoint(x: pay.minX + 20, y: pay.minY + 7))
    }
}
