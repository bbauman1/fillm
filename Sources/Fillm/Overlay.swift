import AppKit
import QuartzCore

/// Something that happened on screen, for the agent-readable timeline.
/// Positions are normalized to 0...1 with the origin at the top-left of the frame.
struct TimelineEvent {
    enum Kind {
        /// The event's `time` is when the stroke started; `end` is when it was finished.
        case mark(number: Int, bounds: CGRect, end: TimeInterval)
        /// `count` is more than 1 for a burst of clicks in one spot.
        case click(CGPoint, count: Int = 1)
        case clearInk
    }
    let time: TimeInterval
    let kind: Kind
}

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A transparent full-screen window above everything. It is included in the
/// recording, so the cursor ring, click pulses and ink end up in the video.
final class OverlayController {
    let screen: NSScreen
    let panel: OverlayPanel
    let view: OverlayView

    var clock: () -> TimeInterval = { 0 }
    var onEvent: (TimelineEvent) -> Void = { _ in }
    /// The mark with this number was an accident after all.
    var onMarkDropped: (Int) -> Void = { _ in }
    /// Whether it's drawing, and whether that stays on without holding Control.
    var onDrawModeChange: (_ on: Bool, _ stays: Bool) -> Void = { _, _ in }

    /// Cursor position sampled about 10 times per second (time, normalized point).
    private(set) var cursorSamples: [(TimeInterval, CGPoint)] = []

    private var timer: Timer?
    private var drawToggle = false
    /// Control doesn't matter for a stroke that was started like that.
    private var strokeToggled = false
    private var drawKey = DrawKey()
    private let holds = Settings.shared.holdToDraw, doubleTaps = Settings.shared.doubleTapToDraw, modifier = Settings.shared.drawKey
    private var lastButtons = 0
    private var strokeStart: TimeInterval = 0
    private var lastSampleTime: TimeInterval = -1

    init(screen: NSScreen) {
        self.screen = screen
        panel = OverlayPanel(contentRect: screen.frame,
                             styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered,
                             defer: false)
        panel.setFrame(screen.frame, display: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        view = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.contentsScale = screen.backingScaleFactor
        panel.contentView = view

        view.onStrokeStarted = { [weak self] in
            guard let self else { return }
            self.strokeStart = self.clock()
            self.strokeToggled = self.drawToggle
        }
        view.keepsStroke = { [weak self] in
            guard let self else { return true }
            return self.strokeToggled || self.drawKey.held >= DrawKey.shortestHold
        }
        view.onStrokeDropped = { [weak self] number in self?.onMarkDropped(number) }
        view.onStrokeFinished = { [weak self] number, rect in
            guard let self else { return }
            self.onEvent(TimelineEvent(time: self.strokeStart,
                                       kind: .mark(number: number, bounds: self.normalize(rect), end: self.clock())))
        }
    }

    var isDrawing: Bool { drawToggle || holds && drawKey.isDrawing }

    func show() {
        view.fadeAfter = Settings.shared.inkFadeSeconds
        if !Settings.shared.isInvisible { panel.orderFrontRegardless() }
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func close() {
        timer?.invalidate()
        timer = nil
        stopDrawMode()
        panel.orderOut(nil)
    }

    func toggleDrawMode() {
        drawToggle.toggle()
        updateInteractivity()
    }

    func stopDrawMode() {
        if drawToggle { toggleDrawMode() }
    }

    func clearInk() {
        view.clearInk()
        onEvent(TimelineEvent(time: clock(), kind: .clearInk))
    }

    private func tick() {
        // Hold Control (alone) to draw, or tap it twice, if that's on. It can also be another modifier. Polling the modifiers and the number of key presses
        // needs no permissions, and doesn't tell us which keys they were.
        let mods = NSEvent.modifierFlags
        updateDrawKey(control: (holds || doubleTaps) && mods.contains(modifier.flag), otherModifiers: !mods.isDisjoint(with: modifier.others),
                      keys: CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown),
                      mouseDown: NSEvent.pressedMouseButtons != 0, now: ProcessInfo.processInfo.systemUptime)

        let global = NSEvent.mouseLocation
        let local = NSPoint(x: global.x - screen.frame.minX, y: global.y - screen.frame.minY)
        let onThisScreen = view.bounds.contains(local)
        view.moveCursor(to: local, visible: onThisScreen, drawing: isDrawing)

        // Detect clicks by polling, so no Accessibility permission is needed.
        let buttons = NSEvent.pressedMouseButtons
        if buttons & 1 == 1, lastButtons & 1 == 0, !isDrawing, onThisScreen {
            view.ripple(at: local)
            onEvent(TimelineEvent(time: clock(), kind: .click(normalize(local))))
        }
        lastButtons = buttons

        let t = clock()
        if onThisScreen, t - lastSampleTime >= 0.1 {
            lastSampleTime = t
            cursorSamples.append((t, normalize(local)))
        }
    }

    func updateDrawKey(control: Bool, otherModifiers: Bool, keys: UInt32, mouseDown: Bool, now: TimeInterval) {
        let before = drawKey, wasDrawing = isDrawing
        drawKey.update(control: control, otherModifiers: otherModifiers, keys: keys, mouseDown: mouseDown, now: now)
        if holds, before.isDrawing, drawKey.isShortcut, !drawToggle, !strokeToggled, let pressed = drawKey.pressedAt {
            // Not what was finished a while before the shortcut: that was on purpose.
            view.dropStrokes(finishedSince: max(pressed, now - 0.5))
        }
        let toggles = doubleTaps && drawKey.isDoubleTap
        if toggles { drawToggle.toggle() }
        if isDrawing != wasDrawing || toggles { updateInteractivity() }
    }

    private func updateInteractivity() {
        panel.ignoresMouseEvents = !isDrawing
        onDrawModeChange(isDrawing, drawToggle)
    }

    func normalize(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x / view.bounds.width, y: 1 - p.y / view.bounds.height)
    }

    /// Converts a view rect (bottom-left origin) into a normalized top-left-origin rect.
    func normalize(_ r: CGRect) -> CGRect {
        let w = view.bounds.width, h = view.bounds.height
        return CGRect(x: r.minX / w, y: 1 - r.maxY / h, width: r.width / w, height: r.height / h)
    }
}

final class OverlayView: NSView {
    var onStrokeStarted: (() -> Void)?
    var onStrokeFinished: ((Int, CGRect) -> Void)?
    /// A stroke that had finished was an accident after all.
    var onStrokeDropped: ((Int) -> Void)?
    /// Asked when a stroke ends. If not, it was an accident.
    var keepsStroke: () -> Bool = { true }
    var fadeAfter: Double = 3
    var contentsScale: CGFloat = 2

    static let inkColor = CGColor(red: 1.0, green: 0.16, blue: 0.32, alpha: 1)
    static let haloColor = CGColor(red: 1.0, green: 0.84, blue: 0.0, alpha: 1)

    private let halo = CAShapeLayer()
    private let inkRoot = CALayer()
    private var currentPath: CGMutablePath?
    private var currentLayer: CAShapeLayer?
    private var currentGroup: CALayer?
    private var currentStart: CGPoint = .zero
    private var currentLength: CGFloat = 0
    /// Strokes with a shorter path are accidents.
    private static let minLength: CGFloat = 12
    /// The last few strokes, in order.
    private var finished: [(number: Int, time: TimeInterval, group: CALayer)] = []
    private var currentBounds = CGRect.null
    private var markCount = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()
        layer?.addSublayer(inkRoot)
        inkRoot.frame = bounds

        let d: CGFloat = 40
        halo.bounds = CGRect(x: 0, y: 0, width: d, height: d)
        halo.path = CGPath(ellipseIn: halo.bounds.insetBy(dx: 2, dy: 2), transform: nil)
        halo.fillColor = Self.haloColor.copy(alpha: 0.28)
        halo.strokeColor = Self.haloColor.copy(alpha: 0.95)
        halo.lineWidth = 3
        // Below the ink. A circle ends where it began, so the ring would cover its badge.
        layer?.insertSublayer(halo, below: inkRoot)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func moveCursor(to p: CGPoint, visible: Bool, drawing: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        halo.isHidden = !visible
        halo.position = p
        let color = drawing ? Self.inkColor : Self.haloColor
        halo.strokeColor = color.copy(alpha: 0.95)
        halo.fillColor = color.copy(alpha: drawing ? 0.15 : 0.28)
        CATransaction.commit()
    }

    func ripple(at p: CGPoint) {
        let d: CGFloat = 40
        let ring = CAShapeLayer()
        ring.bounds = CGRect(x: 0, y: 0, width: d, height: d)
        ring.position = p
        ring.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 2, dy: 2), transform: nil)
        ring.fillColor = nil
        ring.strokeColor = Self.inkColor
        ring.lineWidth = 4
        ring.opacity = 0
        layer?.addSublayer(ring)

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.6
        scale.toValue = 2.0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.6
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.add(group, forKey: "ripple")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { ring.removeFromSuperlayer() }
    }

    // MARK: Ink

    override func mouseDown(with event: NSEvent) {
        onStrokeStarted?()
        let p = convert(event.locationInWindow, from: nil)
        let path = CGMutablePath()
        path.move(to: p)
        path.addLine(to: p)

        let group = CALayer()
        group.frame = bounds
        let shape = CAShapeLayer()
        shape.frame = bounds
        shape.path = path
        shape.fillColor = nil
        shape.strokeColor = Self.inkColor
        shape.lineWidth = 5
        shape.lineCap = .round
        shape.lineJoin = .round
        // A light halo keeps the ink visible on both dark and light UIs.
        shape.shadowColor = CGColor(gray: 1, alpha: 1)
        shape.shadowOpacity = 0.9
        shape.shadowRadius = 1.5
        shape.shadowOffset = .zero
        group.addSublayer(shape)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        inkRoot.addSublayer(group)
        CATransaction.commit()

        currentPath = path
        currentLayer = shape
        currentGroup = group
        currentStart = p
        currentLength = 0
        currentBounds = CGRect(origin: p, size: .zero)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let path = currentPath, let shape = currentLayer else { return }
        let p = convert(event.locationInWindow, from: nil)
        currentLength += hypot(p.x - path.currentPoint.x, p.y - path.currentPoint.y)
        path.addLine(to: p)
        currentBounds = currentBounds.union(CGRect(origin: p, size: .zero))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.path = path
        CATransaction.commit()
    }

    override func mouseUp(with event: NSEvent) {
        guard let group = currentGroup else { return }
        defer {
            currentPath = nil
            currentLayer = nil
            currentGroup = nil
        }
        guard currentLength >= Self.minLength, keepsStroke() else { return fadeOut(group, duration: 0.15) }
        markCount += 1
        addBadge(number: markCount, near: currentStart, to: group)
        finished = finished.suffix(4) + [(markCount, event.timestamp, group)]
        onStrokeFinished?(markCount, currentBounds)

        if fadeAfter > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + fadeAfter) { [weak group] in
                if let group { self.fadeOut(group, duration: 0.6) }
            }
        }
    }

    /// Takes back the stroke being drawn, and those that have just ended.
    func dropStrokes(finishedSince time: TimeInterval) {
        if let currentGroup { fadeOut(currentGroup, duration: 0.15) }
        currentPath = nil
        currentLayer = nil
        currentGroup = nil
        while let last = finished.last, last.time >= time {
            finished.removeLast()
            fadeOut(last.group, duration: 0.15)
            // The next mark gets this number.
            markCount = last.number - 1
            onStrokeDropped?(last.number)
        }
    }

    private func fadeOut(_ group: CALayer, duration: TimeInterval) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setCompletionBlock { group.removeFromSuperlayer() }
        group.opacity = 0
        CATransaction.commit()
    }

    private func addBadge(number: Int, near p: CGPoint, to group: CALayer) {
        let size: CGFloat = 24
        let badge = CALayer()
        badge.frame = CGRect(x: p.x - size - 4, y: p.y + 4, width: size, height: size)
        badge.backgroundColor = Self.inkColor
        badge.cornerRadius = size / 2
        badge.borderColor = CGColor(gray: 1, alpha: 1)
        badge.borderWidth = 2

        let text = CATextLayer()
        text.string = "\(number)"
        text.font = NSFont.systemFont(ofSize: 13, weight: .bold)
        text.fontSize = 13
        text.foregroundColor = CGColor(gray: 1, alpha: 1)
        text.alignmentMode = .center
        text.contentsScale = contentsScale
        text.frame = CGRect(x: 0, y: (size - 16) / 2, width: size, height: 16)
        badge.addSublayer(text)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        group.addSublayer(badge)
        CATransaction.commit()
    }

    func clearInk() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        inkRoot.sublayers?.forEach { $0.removeFromSuperlayer() }
        CATransaction.commit()
    }
}
