import AppKit
import Carbon

@MainActor
final class AreaPicker {
    struct Choice {
        let screen: NSScreen
        var area: CGRect?
        var name: String?
    }

    struct Seen {
        let frame: CGRect
        let app: String
    }

    private let screen: NSScreen
    let panel: OverlayPanel
    private let esc = HotKeyCenter.Group()
    private var done: ((Choice?) -> Void)?
    private let stays: Bool

    static let recording = "Drag an area or click a window to record it. Esc cancels."
    static let picture = "Drag an area or click a window to take a picture of it. Esc cancels."

    let view: AreaView

    init(screen: NSScreen, hint: String = AreaPicker.recording, stays: Bool = false, windows: [Seen]? = nil) {
        self.stays = stays
        self.screen = screen
        panel = OverlayPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.setFrame(screen.frame, display: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        view = AreaView(frame: NSRect(origin: .zero, size: screen.frame.size), windows: windows ?? Self.windows(on: screen), hint: hint)
        panel.contentView = view
    }

    func pick(_ done: @escaping (Choice?) -> Void) {
        self.done = done
        let screen = screen
        view.onPick = { [weak self] area, name in self?.finish(Choice(screen: screen, area: area, name: name)) }
        esc.register(keyCode: kVK_Escape, modifiers: 0) { [weak self] in self?.finish(nil) }
        if !Settings.shared.isInvisible {
            panel.alphaValue = Pace.still ? 1 : 0
            panel.orderFrontRegardless()
            if !Pace.still { NSAnimationContext.runAnimationGroup { $0.duration = 0.14; panel.animator().alphaValue = 1 } }
        }
        view.hover(at: panel.mouseLocationOutsideOfEventStream)
    }

    func close() {
        esc.removeAll()
        panel.orderOut(nil)
        NSCursor.arrow.set()
    }

    func cancel() { finish(nil) }

    var window: CGWindowID { CGWindowID(panel.windowNumber) }

    private func finish(_ choice: Choice?) {
        guard let done else { return }
        self.done = nil
        esc.removeAll()
        if stays, choice != nil {
            view.settle()
        } else if choice == nil, !Pace.still, panel.isVisible {
            let panel = panel
            NSCursor.arrow.set()
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; panel.animator().alphaValue = 0 }, completionHandler: { Task { @MainActor in panel.orderOut(nil) } })
        } else {
            close()
        }
        done(choice)
    }

    static func windows(on screen: NSScreen) -> [Seen] {
        guard let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let own = ProcessInfo.processInfo.processIdentifier, top = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        let whole = CGRect(origin: .zero, size: screen.frame.size)
        return all.compactMap { window in
            guard (window[kCGWindowLayer as String] as? Int) == 0, (window[kCGWindowOwnerPID as String] as? pid_t) != own,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let box = window[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: box) else { return nil }
            let local = CGRect(x: rect.minX - screen.frame.minX, y: top - rect.maxY - screen.frame.minY, width: rect.width, height: rect.height).intersection(whole)
            guard !local.isNull, local.width >= 80, local.height >= 60 else { return nil }
            return Seen(frame: local.integral, app: window[kCGWindowOwnerName as String] as? String ?? "")
        }
    }
}

final class AreaView: NSView {
    var onPick: (CGRect?, String?) -> Void = { _, _ in }
    private let windows: [AreaPicker.Seen]
    private let dim = CAShapeLayer()
    private let edge = CAShapeLayer()
    private let hint: NSTextField
    private let plate = NSView()
    private let size = NSTextField.text("", 12, .semibold, color: .white, digits: true)
    private var start: CGPoint?
    private var dragged: CGRect?
    private var hovered: AreaPicker.Seen?
    private var pointer = CGPoint.zero
    private var shown: CGRect?
    private static let smallest: CGFloat = 40

    init(frame: NSRect, windows: [AreaPicker.Seen], hint text: String) {
        self.windows = windows
        hint = .text(text, 13, .medium, color: .white)
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        dim.fillRule = .evenOdd
        dim.fillColor = CGColor(gray: 0, alpha: 0.35)
        edge.fillColor = nil
        edge.strokeColor = CGColor(gray: 1, alpha: 0.95)
        edge.lineWidth = 2
        layer?.addSublayer(dim)
        layer?.addSublayer(edge)
        plate.wantsLayer = true
        plate.layer?.backgroundColor = CGColor(gray: 0, alpha: 0.86)
        plate.layer?.cornerRadius = 12
        for label in [hint, size] { label.translatesAutoresizingMaskIntoConstraints = true }
        size.alignment = .center
        size.wantsLayer = true
        size.layer?.backgroundColor = CGColor(gray: 0, alpha: 0.72)
        size.layer?.cornerRadius = 5
        addSubview(plate)
        plate.addSubview(hint)
        addSubview(size)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
        let text = hint.fit
        hint.put(CGRect(x: 14, y: 8, width: text.width, height: text.height))
        plate.frame = CGRect(x: ((bounds.width - text.width - 28) / 2).rounded(), y: (bounds.height * 0.9).rounded(), width: text.width + 28, height: text.height + 16)
        show()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    func hover(at point: CGPoint) {
        NSCursor.crosshair.set()
        let next = windows.first { $0.frame.contains(point) }
        pointer = point
        guard start == nil, next?.frame != hovered?.frame else { return }
        hovered = next
        show(animated: true)
    }

    func settle() {
        plate.fade(to: 0, 0.1)
        size.isHidden = true
    }

    override func mouseMoved(with event: NSEvent) { hover(at: convert(event.locationInWindow, from: nil)) }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        dragged = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard hypot(p.x - start.x, p.y - start.y) > 4 || dragged != nil else { return }
        if dragged == nil { plate.fade(to: 0, 0.12) }
        dragged = CGRect(x: min(p.x, start.x), y: min(p.y, start.y), width: abs(p.x - start.x), height: abs(p.y - start.y)).intersection(bounds)
        show()
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        defer {
            start = nil
            dragged = nil
        }
        if let dragged {
            guard dragged.width >= Self.smallest, dragged.height >= Self.smallest else {
                self.dragged = nil
                start = nil
                plate.fade(to: 1, 0.16)
                show(animated: true)
                return hover(at: p)
            }
            return onPick(dragged.integral, "part of the screen")
        }
        guard let window = windows.first(where: { $0.frame.contains(p) }) else { return onPick(nil, nil) }
        onPick(window.frame, window.app.isEmpty ? "one window" : "the \(window.app) window")
    }

    private func show(animated: Bool = false) {
        func paths(_ hole: CGRect) -> (CGPath, CGPath) {
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(hole)
            return (path, CGPath(rect: hole.insetBy(dx: -1, dy: -1), transform: nil))
        }
        let picked = dragged ?? hovered?.frame, spot = CGRect(origin: pointer, size: .zero)
        let (path, line) = paths(picked ?? spot), fresh = shown == nil ? paths(spot) : nil
        shown = picked
        if animated, !Pace.still, window?.isVisible == true {
            for (layer, from, to) in [(dim, fresh?.0, path), (edge, fresh?.1, line)] {
                let move = CABasicAnimation(keyPath: "path")
                move.fromValue = from ?? layer.presentation()?.path ?? layer.path
                move.toValue = to
                move.duration = 0.16
                move.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(move, forKey: "path")
            }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = edge.presentation()?.opacity ?? edge.opacity
            fade.toValue = picked == nil ? 0 : 1
            fade.duration = 0.16
            edge.add(fade, forKey: "opacity")
        } else {
            dim.removeAnimation(forKey: "path")
            edge.removeAnimation(forKey: "path")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dim.frame = bounds
        edge.frame = bounds
        dim.path = path
        edge.path = line
        edge.opacity = picked == nil ? 0 : 1
        CATransaction.commit()
        guard let picked else { return size.isHidden = true }
        size.isHidden = false
        size.stringValue = dragged == nil ? (hovered.map { $0.app.isEmpty ? "Window" : $0.app } ?? "") : "\(Int(picked.width)) × \(Int(picked.height))"
        let fit = CGSize(width: size.fit.width + 16, height: size.fit.height + 4)
        size.frame = CGRect(x: min(max(4, picked.minX + 6), bounds.width - fit.width - 4), y: min(max(4, picked.maxY - fit.height - 6), bounds.height - fit.height - 4), width: fit.width, height: fit.height)
    }
}
