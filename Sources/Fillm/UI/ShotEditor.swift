import AppKit
import Carbon
import QuartzCore

final class ShotPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    @objc func _hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, firstResponder is NSTextView, event.modifierFlags.intersection([.command, .control, .option]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        let action: Selector? = switch Int(event.keyCode) {
        case kVK_ANSI_X: #selector(NSText.cut(_:))
        case kVK_ANSI_C: #selector(NSText.copy(_:))
        case kVK_ANSI_V: #selector(NSText.paste(_:))
        case kVK_ANSI_A: #selector(NSText.selectAll(_:))
        case kVK_ANSI_Z: Selector(("undo:"))
        default: nil
        }
        if let action, NSApp.sendAction(action, to: nil, from: self) { return true }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class ShotEditor {
    let panel: ShotPanel
    let view: ShotView
    private var done: ((CGImage?, Bool) -> Void)?

    init(screen: NSScreen, area: CGRect?, picture: CGImage) {
        panel = ShotPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.setFrame(screen.frame, display: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        view = ShotView(frame: NSRect(origin: .zero, size: screen.frame.size), area: area, picture: picture, scale: screen.backingScaleFactor)
        panel.contentView = view
    }

    func show(_ done: @escaping (CGImage?, Bool) -> Void) {
        self.done = done
        view.onEnd = { [weak self] image, paste in self?.finish(image, paste) }
        guard !Settings.shared.isInvisible else { return }
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(view.canvas)
        view.arrive()
    }

    func finishNow() { view.finish(paste: true) }
    func cancel() { finish(nil, false) }

    private func finish(_ image: CGImage?, _ paste: Bool) {
        guard let done else { return }
        self.done = nil
        NSCursor.arrow.set()
        if image == nil, !Pace.still, panel.isVisible {
            let panel = panel
            panel.ignoresMouseEvents = true
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; panel.animator().alphaValue = 0 }, completionHandler: { Task { @MainActor in panel.orderOut(nil) } })
        } else {
            panel.orderOut(nil)
        }
        done(image, paste)
    }
}

final class ShotView: NSView {
    var onEnd: (CGImage?, Bool) -> Void = { _, _ in }
    let canvas: ShotCanvas
    let tools = ShotTools()
    private let area: CGRect
    private let flash = CALayer()

    init(frame: NSRect, area picked: CGRect?, picture: CGImage, scale: CGFloat) {
        area = picked ?? NSRect(origin: .zero, size: frame.size)
        canvas = ShotCanvas(frame: area, picture: picture, scale: scale)
        super.init(frame: frame)
        wantsLayer = true
        if picked != nil {
            let dim = CAShapeLayer(), edge = CAShapeLayer(), path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(area)
            dim.frame = bounds
            dim.path = path
            dim.fillRule = .evenOdd
            dim.fillColor = CGColor(gray: 0, alpha: 0.35)
            edge.frame = bounds
            edge.path = CGPath(rect: area.insetBy(dx: -1, dy: -1), transform: nil)
            edge.fillColor = nil
            edge.strokeColor = CGColor(gray: 1, alpha: 0.95)
            edge.lineWidth = 2
            layer?.addSublayer(dim)
            layer?.addSublayer(edge)
        }
        addSubview(canvas)
        flash.frame = canvas.bounds
        flash.backgroundColor = CGColor(gray: 1, alpha: 1)
        flash.opacity = 0
        canvas.layer?.addSublayer(flash)
        addSubview(tools)
        tools.onUndo = { [weak self] in self?.canvas.undo() }
        tools.onCancel = { [weak self] in self?.onEnd(nil, false) }
        tools.onDone = { [weak self] in self?.finish(paste: true) }
        canvas.onChange = { [weak self] in self?.tools.canUndo = self?.canvas.canUndo ?? false }
        canvas.onEnd = { [weak self] paste in
            if let paste { self?.finish(paste: paste) } else { self?.onEnd(nil, false) }
        }
        let size = tools.fit, gap: CGFloat = 12, room = bounds.insetBy(dx: gap, dy: gap)
        var y = area.minY - gap - size.height
        if y < room.minY { y = area.maxY + gap }
        if y + size.height > room.maxY {
            y = Settings.shared.barPlace == .top ? area.maxY - 44 - size.height : area.minY + 24
        }
        let x = min(max(area.midX - size.width / 2, room.minX), room.maxX - size.width)
        tools.frame = CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    required init?(coder: NSCoder) { fatalError() }

    func arrive() {
        guard !Pace.still else { return }
        tools.alphaValue = 0
        tools.fade(to: 1, 0.16, delay: 0.06)
        tools.scale(1, from: 0.86, duration: 0.3, bounce: 0.24, delay: 0.06)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.45
        fade.toValue = 0
        fade.duration = 0.32
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        flash.add(fade, forKey: "flash")
    }

    func finish(paste: Bool) { onEnd(canvas.rendered(), paste) }
}

final class ShotTools: Flipped {
    var onUndo: () -> Void = {}
    var onCancel: () -> Void = {}
    var onDone: () -> Void = {}
    var canUndo = false { didSet { undo.isEnabled = canUndo } }

    private let pane = Pane(radius: 18)
    private let hint = NSTextField.text("Drag to draw, click to type", 13, .medium, color: .secondaryLabelColor)
    private let undo = BarButton(symbol: "arrow.uturn.backward", title: "Undo", keys: "⌘Z")
    private let cancel = RoundButton("xmark", fill: .systemGray, label: "Cancel")
    private let done = RoundButton("checkmark", fill: .systemGreen, label: "Done")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(pane)
        hint.translatesAutoresizingMaskIntoConstraints = true
        for view in [hint, undo, cancel, done] as [NSView] { pane.stage.addSubview(view) }
        undo.isEnabled = false
        undo.toolTip = "Take back the last drawing or text"
        cancel.toolTip = "Cancel (esc)"
        done.toolTip = (Settings.shared.autoPaste ? "Copy and paste" : "Copy") + " (↩)"
        undo.onPress = { [weak self] in self?.onUndo() }
        cancel.onPress = { [weak self] in self?.onCancel() }
        done.onPress = { [weak self] in self?.onDone() }
    }

    required init?(coder: NSCoder) { fatalError() }

    var fit: CGSize { CGSize(width: (14 + hint.fit.width + 8 + undo.fit.width + 8 + 28 + 6 + 28 + 4).even, height: 36) }

    override func layout() {
        super.layout()
        pane.frame = bounds
        let text = hint.fit, button = undo.fit
        var x: CGFloat = 14
        hint.put(CGRect(x: x, y: ((bounds.height - text.height) / 2).rounded(), width: text.width, height: text.height))
        x += text.width + 8
        undo.frame = CGRect(x: x, y: (bounds.height - button.height) / 2, width: button.width, height: button.height)
        x += button.width + 8
        cancel.frame = CGRect(x: x, y: 4, width: 28, height: 28)
        done.frame = CGRect(x: x + 34, y: 4, width: 28, height: 28)
    }
}

final class ShotNote: NSView {
    let field = NSTextField(string: "")
    private static let font = NSFont.systemFont(ofSize: 15, weight: .semibold)
    private static let pad = CGSize(width: 9, height: 5)

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        field.font = Self.font
        field.textColor = .white
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.isEditable = false
        field.isSelectable = false
        field.lineBreakMode = .byClipping
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.placeholderAttributedString = NSAttributedString(string: "Type…", attributes: [.font: Self.font, .foregroundColor: NSColor.white.withAlphaComponent(0.6)])
        addSubview(field)
    }

    required init?(coder: NSCoder) { fatalError() }

    var text: String { field.stringValue }

    func fit(in whole: CGRect, at point: CGPoint? = nil) {
        let shown = text.isEmpty ? "Type…" : text.hasSuffix("\n") ? text + " " : text
        let size = NSAttributedString(string: shown, attributes: [.font: Self.font]).size()
        let width = ceil(size.width) + 2 * Self.pad.width + 2, height = ceil(size.height) + 2 * Self.pad.height
        var origin = point.map { CGPoint(x: $0.x - Self.pad.width, y: $0.y - height / 2) } ?? CGPoint(x: frame.minX, y: frame.maxY - height)
        origin.x = max(whole.minX + 2, min(origin.x, whole.maxX - width - 2))
        origin.y = max(whole.minY + 2, min(origin.y, whole.maxY - height - 2))
        frame = CGRect(x: origin.x.rounded(), y: origin.y.rounded(), width: width, height: height)
        field.frame = CGRect(x: Self.pad.width - 2, y: Self.pad.height, width: width - 2 * Self.pad.width + 4, height: height - 2 * Self.pad.height)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let plate = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
        (NSColor(cgColor: OverlayView.inkColor) ?? Look.red).setFill()
        plate.fill()
        NSColor.white.setStroke()
        plate.lineWidth = 2
        plate.stroke()
    }
}

final class ShotCanvas: NSView, NSTextFieldDelegate {
    var onChange: () -> Void = {}
    var onEnd: (Bool?) -> Void = { _ in }
    let ink: OverlayView
    private(set) var notes: [ShotNote] = []

    private enum Step {
        case ink(Int, CALayer)
        case note(ShotNote)
    }

    private let picture: CGImage
    private let image = NSView()
    private var steps: [Step] = []
    private var editing: ShotNote?
    private var moving: (note: ShotNote, grab: CGPoint, moved: Bool)?
    private var skipsTap = false
    private var inking = false

    init(frame: NSRect, picture: CGImage, scale: CGFloat) {
        self.picture = picture
        ink = OverlayView(frame: NSRect(origin: .zero, size: frame.size))
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        image.wantsLayer = true
        image.layer?.contents = picture
        image.layer?.contentsGravity = .resize
        image.frame = bounds
        addSubview(image)
        ink.contentsScale = scale
        ink.numbers = false
        ink.fadeAfter = 0
        ink.cleansShapes = Settings.shared.cleanShapes
        ink.onTap = { [weak self] in self?.tapped($0) }
        ink.onStrokeLayer = { [weak self] number, layer in
            self?.steps.append(.ink(number, layer))
            self?.onChange()
        }
        ink.onStrokeDropped = { [weak self] number in
            self?.steps.removeAll { if case .ink(number, _) = $0 { true } else { false } }
            self?.onChange()
        }
        addSubview(ink)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if let editing, hit.isDescendant(of: editing.field) { return hit }
        return self
    }

    var canUndo: Bool { !steps.isEmpty || editing != nil }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        skipsTap = editing != nil
        commit()
        if let note = notes.last(where: { $0.frame.contains(p) }) {
            moving = (note, CGPoint(x: p.x - note.frame.minX, y: p.y - note.frame.minY), false)
        } else {
            inking = true
            ink.mouseDown(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard var move = moving else {
            if inking { ink.mouseDragged(with: event) }
            return
        }
        let p = convert(event.locationInWindow, from: nil), size = move.note.frame.size
        let next = CGPoint(x: min(max(p.x - move.grab.x, 2), bounds.width - size.width - 2), y: min(max(p.y - move.grab.y, 2), bounds.height - size.height - 2))
        guard move.moved || hypot(next.x - move.note.frame.minX, next.y - move.note.frame.minY) > 3 else { return }
        move.moved = true
        moving = move
        move.note.setFrameOrigin(next)
    }

    override func mouseUp(with event: NSEvent) {
        if let move = moving {
            moving = nil
            if !move.moved, !skipsTap { edit(move.note) }
        } else if inking {
            inking = false
            ink.mouseUp(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        let held = event.modifierFlags.intersection([.command, .control, .option])
        switch Int(event.keyCode) {
        case kVK_Escape: onEnd(nil)
        case kVK_Return, kVK_ANSI_KeypadEnter: onEnd(true)
        case kVK_ANSI_C where held == .command: onEnd(false)
        case kVK_ANSI_Z where held == .command: undo()
        case kVK_Delete, kVK_ForwardDelete: undo()
        default:
            guard held.isDisjoint(with: [.command, .control]), let typed = event.characters, let first = typed.unicodeScalars.first,
                  first.value >= 0x20, !(0xF700...0xF8FF).contains(first.value), let window else { return }
            let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            add(at: bounds.contains(pointer) ? pointer : CGPoint(x: bounds.midX, y: bounds.midY), text: typed)
        }
    }

    private func tapped(_ point: CGPoint) {
        if !skipsTap { add(at: point) }
    }

    func add(at point: CGPoint, text: String = "") {
        let note = ShotNote()
        note.field.stringValue = text
        note.fit(in: bounds, at: point)
        addSubview(note)
        notes.append(note)
        note.scale(1, from: 0.8, duration: 0.25, bounce: 0.3)
        edit(note)
    }

    private func edit(_ note: ShotNote) {
        editing = note
        note.field.delegate = self
        note.field.isEditable = true
        window?.makeFirstResponder(note.field)
        if let editor = note.field.currentEditor() as? NSTextView {
            editor.insertionPointColor = .white
            editor.selectedRange = NSRange(location: (note.text as NSString).length, length: 0)
        }
        onChange()
    }

    func type(_ text: String) {
        guard let editing else { return }
        editing.field.stringValue = text
        editing.fit(in: bounds)
    }

    func commit() {
        guard let note = editing else { return }
        editing = nil
        note.field.isEditable = false
        note.field.isSelectable = false
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        let known = steps.contains { if case .note(let other) = $0 { other === note } else { false } }
        if note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            steps.removeAll { if case .note(let other) = $0 { other === note } else { false } }
            remove(note)
        } else if !known {
            steps.append(.note(note))
        }
        onChange()
    }

    func undo() {
        if let note = editing, !steps.contains(where: { if case .note(let other) = $0 { other === note } else { false } }) {
            note.field.stringValue = ""
            return commit()
        }
        commit()
        switch steps.popLast() {
        case .ink(_, let layer):
            CATransaction.begin()
            CATransaction.setAnimationDuration(Pace.still ? 0 : 0.15)
            CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
            layer.opacity = 0
            CATransaction.commit()
        case .note(let note): remove(note)
        case nil: break
        }
        onChange()
    }

    private func remove(_ note: ShotNote) {
        notes.removeAll { $0 === note }
        note.fade(to: 0, 0.12)
        after(Pace.still ? 0 : 0.14) { note.removeFromSuperview() }
    }

    func controlTextDidChange(_ obj: Notification) { editing?.fit(in: bounds) }

    func controlTextDidEndEditing(_ obj: Notification) {
        if let editing, obj.object as? NSTextField === editing.field { commit() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.insertTab(_:))].contains(selector) else { return false }
        commit()
        return true
    }

    func rendered() -> CGImage? {
        commit()
        let width = picture.width, height = picture.height
        let spaces = [picture.colorSpace, CGColorSpace(name: CGColorSpace.sRGB)].compactMap { $0 }
        guard let context = spaces.lazy.compactMap({ CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: $0, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) }).first else { return nil }
        context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: CGFloat(width) / bounds.width, y: CGFloat(height) / bounds.height)
        ink.layer?.render(in: context)
        for note in notes {
            guard let copy = note.bitmapImageRepForCachingDisplay(in: note.bounds) else { continue }
            note.cacheDisplay(in: note.bounds, to: copy)
            if let image = copy.cgImage { context.draw(image, in: note.frame) }
        }
        return context.makeImage()
    }
}
