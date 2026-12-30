import AppKit
import QuartzCore

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A transparent full-screen window above everything. It is included in the
/// recording, so the cursor ring, click pulses and ink end up in the video.
@MainActor
final class OverlayController {
    let screen: NSScreen
    let panel: OverlayPanel
    let view: OverlayView

    var clock: () -> TimeInterval = { 0 }
    var onSample: () -> Void = {}
    var onEvent: (TimelineEvent) -> Void = { _ in }
    /// The mark with this number was an accident after all.
    var onMarkDropped: (Int) -> Void = { _ in }
    /// Whether it's drawing, and whether that stays on without holding Control.
    var onDrawModeChange: (_ on: Bool, _ stays: Bool) -> Void = { _, _ in }

    private(set) var area: CGRect?
    private(set) var isPaused = false

    /// Cursor position sampled about 10 times per second (time, normalized point).
    private(set) var cursorSamples: [(TimeInterval, CGPoint)] = []

    private var timer: Timer?
    private var drawToggle = false
    /// Control doesn't matter for a stroke that was started like that.
    private var strokeToggled = false
    private var drawKey = DrawKey()
    private let holds = Settings.shared.holdToDraw, doubleTaps = Settings.shared.doubleTapToDraw, modifier = Settings.shared.drawKey
    private var lastButtons = 0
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
            guard let self else { return 0 }
            self.strokeToggled = self.drawToggle
            return self.clock()
        }
        view.keepsStroke = { [weak self] in
            guard let self else { return true }
            return self.strokeToggled || self.drawKey.held >= DrawKey.shortestHold
        }
        view.onStrokeDropped = { [weak self] number in self?.onMarkDropped(number) }
        view.onStrokeFinished = { [weak self] number, start, rect, shape in
            guard let self else { return }
            guard !self.isPaused else { return }
            self.onEvent(TimelineEvent(time: start,
                                       kind: .mark(number: number, bounds: self.normalize(rect), end: self.clock()),
                                       shape: shape?.moved { self.normalize($0) }))
        }
    }

    var isDrawing: Bool { !isPaused && (drawToggle || holds && drawKey.isDrawing) }

    func record(only area: CGRect) {
        self.area = area
        view.shade(outside: area)
    }

    func setPaused(_ paused: Bool) {
        if paused { stopDrawMode() }
        isPaused = paused
        updateInteractivity()
    }

    func show() {
        view.fadeAfter = Settings.shared.inkFadeSeconds
        view.cleansShapes = Settings.shared.cleanShapes
        if !Settings.shared.isInvisible { panel.orderFrontRegardless() }
        timer = .onMain(every: 1.0 / 60.0) { [weak self] in self?.tick() }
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
        updateDrawKey(control: (holds || doubleTaps) && mods.contains(modifier.flag), otherModifiers: !mods.isDisjoint(with: modifier.others), shift: mods.contains(.shift),
                      keys: CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown),
                      mouseDown: NSEvent.pressedMouseButtons != 0, now: ProcessInfo.processInfo.systemUptime)

        let global = NSEvent.mouseLocation
        let local = NSPoint(x: global.x - screen.frame.minX, y: global.y - screen.frame.minY)
        let onThisScreen = view.bounds.contains(local), recorded = onThisScreen && !isPaused && area?.contains(local) != false
        view.moveCursor(to: local, visible: onThisScreen && !isPaused, drawing: isDrawing)

        // Detect clicks by polling, so no Accessibility permission is needed.
        let buttons = NSEvent.pressedMouseButtons
        if buttons & 1 == 1, lastButtons & 1 == 0, !isDrawing, recorded {
            view.ripple(at: local)
            onEvent(TimelineEvent(time: clock(), kind: .click(normalize(local))))
        }
        lastButtons = buttons

        let t = clock()
        if !isPaused, t - lastSampleTime >= 0.1 {
            lastSampleTime = t
            let point = normalize(local)
            if recorded, cursorSamples.last?.1 != point { cursorSamples.append((t, point)) }
            onSample()
        }
    }

    func updateDrawKey(control: Bool, otherModifiers: Bool, shift: Bool = false, keys: UInt32, mouseDown: Bool, now: TimeInterval) {
        let before = drawKey, wasDrawing = isDrawing
        drawKey.update(control: control, otherModifiers: otherModifiers, shift: shift, keys: keys, mouseDown: mouseDown, now: now)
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
        let whole = area ?? view.bounds
        return CGPoint(x: (p.x - whole.minX) / whole.width, y: 1 - (p.y - whole.minY) / whole.height)
    }

    /// Converts a view rect (bottom-left origin) into a normalized top-left-origin rect.
    func normalize(_ r: CGRect) -> CGRect {
        guard let area else {
            let w = view.bounds.width, h = view.bounds.height
            return CGRect(x: r.minX / w, y: 1 - r.maxY / h, width: r.width / w, height: r.height / h)
        }
        let inside = r.intersection(area), kept = inside.isNull ? CGRect(x: min(max(r.midX, area.minX), area.maxX), y: min(max(r.midY, area.minY), area.maxY), width: 0, height: 0) : inside
        return CGRect(x: (kept.minX - area.minX) / area.width, y: 1 - (kept.maxY - area.minY) / area.height, width: kept.width / area.width, height: kept.height / area.height)
    }
}

final class OverlayView: NSView {
    /// Gives the time in the recording.
    var onStrokeStarted: (() -> TimeInterval)?
    /// Its number, when it started, and where it is.
    var onStrokeFinished: ((Int, TimeInterval, CGRect, MarkShape?) -> Void)?
    /// A stroke that had finished was an accident after all.
    var onStrokeDropped: ((Int) -> Void)?
    /// Asked when a stroke ends. If not, it was an accident.
    var keepsStroke: () -> Bool = { true }
    var fadeAfter: Double = 3
    /// Whether rough shapes become clean ones when they're finished.
    var cleansShapes = true
    var contentsScale: CGFloat = 2
    var numbers = true
    var onTap: ((CGPoint) -> Void)?
    var onStrokeLayer: ((Int, CALayer) -> Void)?

    static let inkColor = CGColor(red: 1.0, green: 0.16, blue: 0.32, alpha: 1)
    static let haloColor = CGColor(red: 1.0, green: 0.84, blue: 0.0, alpha: 1)

    private let halo = CAShapeLayer()
    private var haloDraws = false
    private var haloShows = false
    private let inkRoot = CALayer()
    private var shade: CAShapeLayer?
    private var currentPath: CGMutablePath?
    private var currentLayer: CAShapeLayer?
    private var ink: [InkPoint] = []
    private var lastMove: TimeInterval = 0
    private var lastSeen: CGPoint = .zero
    private var lastWidth = Ink.wide
    private var currentGroup: CALayer?
    private var currentPoints: [CGPoint] = []
    private var currentStart: TimeInterval = 0
    private var currentPressed: TimeInterval = 0
    /// Dragged from corner to corner, like a screenshot of an area.
    private var currentIsBox = false
    private var currentLength: CGFloat = 0
    /// Strokes with a shorter path are accidents.
    private static let minLength: CGFloat = 12
    /// The head of an arrow may be drawn this long after the rest of it.
    private static let longestPause: TimeInterval = 1.5

    private struct Stroke {
        let number: Int
        /// In the recording.
        let start: TimeInterval
        /// When the mouse button went down and up, on the clock of the events.
        let pressed: TimeInterval, time: TimeInterval
        /// As it was drawn. Empty if it can't be the start of an arrow.
        let points: [CGPoint]
        let bounds: CGRect
        let group: CALayer
    }
    /// The last few strokes, in order.
    private var finished: [Stroke] = []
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
        halo.opacity = 0
        // Below the ink. A circle ends where it began, so the ring would cover its badge.
        layer?.insertSublayer(halo, below: inkRoot)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func shade(outside area: CGRect) {
        shade?.removeFromSuperlayer()
        let dim = CAShapeLayer(), edge = CAShapeLayer(), path = CGMutablePath()
        path.addRect(bounds)
        path.addRect(area)
        dim.frame = bounds
        dim.path = path
        dim.fillRule = .evenOdd
        dim.fillColor = CGColor(gray: 0, alpha: 0.3)
        edge.frame = bounds
        edge.path = CGPath(rect: area.insetBy(dx: -1.5, dy: -1.5), transform: nil)
        edge.fillColor = nil
        edge.strokeColor = CGColor(gray: 1, alpha: 0.9)
        edge.lineWidth = 2
        dim.addSublayer(edge)
        layer?.insertSublayer(dim, at: 0)
        shade = dim
        if !Pace.still {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.2
            dim.add(fade, forKey: "opacity")
        }
    }

    func moveCursor(to p: CGPoint, visible: Bool, drawing: Bool) {
        let color = drawing ? Self.inkColor : Self.haloColor
        let stroke = color.copy(alpha: 0.95), fill = color.copy(alpha: drawing ? 0.15 : 0.28)
        let turns = drawing != haloDraws, shows = visible != haloShows, moves = !Pace.still && haloShows && visible
        (haloDraws, haloShows) = (drawing, visible)
        if turns, moves {
            for (key, from, to) in [("strokeColor", halo.presentation()?.strokeColor ?? halo.strokeColor, stroke), ("fillColor", halo.presentation()?.fillColor ?? halo.fillColor, fill)] {
                let change = CABasicAnimation(keyPath: key)
                change.fromValue = from
                change.toValue = to
                change.duration = 0.16
                change.timingFunction = CAMediaTimingFunction(name: .easeOut)
                halo.add(change, forKey: key)
            }
            let pop = CASpringAnimation(perceptualDuration: 0.28, bounce: 0.3)
            pop.keyPath = "transform.scale"
            pop.fromValue = drawing ? 1.25 : 0.8
            pop.toValue = 1
            pop.duration = pop.settlingDuration
            halo.add(pop, forKey: "pop")
        }
        if shows, !Pace.still {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = halo.presentation()?.opacity ?? halo.opacity
            fade.toValue = visible ? 1 : 0
            fade.duration = 0.14
            halo.add(fade, forKey: "opacity")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        halo.opacity = visible ? 1 : 0
        halo.position = p
        halo.strokeColor = stroke
        halo.fillColor = fill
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
        after(0.65) { ring.removeFromSuperlayer() }
    }

    // MARK: Ink

    override func mouseDown(with event: NSEvent) {
        currentStart = onStrokeStarted?() ?? 0
        let p = convert(event.locationInWindow, from: nil)
        let start = InkPoint(at: p, width: Ink.wide * Ink.lead(0), run: 0)
        let path = CGMutablePath()
        Ink.dot(path, start)

        let group = CALayer()
        group.frame = bounds
        let shape = CAShapeLayer()
        shape.frame = bounds
        shape.path = path.copy()
        shape.fillColor = Self.inkColor
        shape.strokeColor = nil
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
        currentPoints = [p]
        currentPressed = event.timestamp
        currentIsBox = event.modifierFlags.contains(.shift)
        currentLength = 0
        currentBounds = CGRect(origin: p, size: .zero)
        if currentIsBox {
            outline(shape)
            shape.path = CGPath(rect: currentBounds, transform: nil)
        }
        lastSeen = p
        ink = [start]
        lastMove = event.timestamp
        lastWidth = Ink.wide
    }

    override func mouseDragged(with event: NSEvent) {
        guard let path = currentPath, let shape = currentLayer, let start = currentPoints.first, let before = currentPoints.last, let tail = ink.last else { return }
        let p = convert(event.locationInWindow, from: nil)
        let shown: CGMutablePath
        if currentIsBox {
            currentLength = hypot(p.x - start.x, p.y - start.y)
            currentBounds = CGRect(x: min(p.x, start.x), y: min(p.y, start.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
            shown = CGMutablePath()
            shown.addRect(currentBounds)
        } else {
            currentLength += hypot(p.x - lastSeen.x, p.y - lastSeen.y)
            lastSeen = p
            currentBounds = currentBounds.union(CGRect(origin: p, size: .zero))
            let moved = hypot(p.x - before.x, p.y - before.y)
            guard moved >= 1 else { return }
            let passed = event.timestamp - lastMove
            if passed > 0 { lastWidth += (Ink.width(speed: moved / passed) - lastWidth) * 0.25 }
            lastMove = event.timestamp
            currentPoints.append(p)
            if currentPoints.count >= 3 { extend(path, from: tail, around: before, to: CGPoint(x: (before.x + p.x) / 2, y: (before.y + p.y) / 2)) }
            shown = path.mutableCopy() ?? CGMutablePath()
            if let tail = ink.last {
                let run = tail.run + hypot(p.x - tail.at.x, p.y - tail.at.y)
                Ink.piece(shown, tail, InkPoint(at: p, width: lastWidth * Ink.lead(run), run: run))
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.path = shown
        CATransaction.commit()
    }

    private func extend(_ path: CGMutablePath, from tail: InkPoint, around bend: CGPoint, to end: CGPoint) {
        let far = hypot(bend.x - tail.at.x, bend.y - tail.at.y) + hypot(end.x - bend.x, end.y - bend.y)
        let steps = max(1, Int(far / Ink.step))
        let from = tail.width / Ink.lead(tail.run)
        var last = tail
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps), u = 1 - t
            let at = CGPoint(x: u * u * tail.at.x + 2 * u * t * bend.x + t * t * end.x, y: u * u * tail.at.y + 2 * u * t * bend.y + t * t * end.y)
            let run = last.run + hypot(at.x - last.at.x, at.y - last.at.y)
            let next = InkPoint(at: at, width: (from + (lastWidth - from) * t) * Ink.lead(run), run: run)
            Ink.piece(path, last, next)
            ink.append(next)
            last = next
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let group = currentGroup, let layer = currentLayer, let first = currentPoints.first else { return }
        defer {
            currentPath = nil
            currentLayer = nil
            currentGroup = nil
            ink = []
        }
        guard currentLength >= Self.minLength, keepsStroke() else {
            fadeOut(group, duration: 0.15)
            if currentLength < Self.minLength { onTap?(first) }
            return
        }
        var start = currentStart, bounds = currentBounds, badge = first, points = currentIsBox ? [] : currentPoints
        var mark = currentIsBox ? MarkShape(kind: .rectangle) : MarkShape.read(currentPoints)
        if currentIsBox {
            badge = CGPoint(x: bounds.minX, y: bounds.maxY)
        } else {
            var shape = cleansShapes ? CleanShape(points) : nil
            if cleansShapes, let (arrow, strokes) = arrowWithLastStrokes() {
                // One mark, with the number and the start of its first stroke.
                shape = arrow
                start = strokes[0].start
                bounds = strokes.reduce(bounds) { $0.union($1.bounds) }
                points = []
                strokes.forEach { _ in takeBackLast() }
            }
            if let shape {
                replace(layer, with: shape.path)
                // Also where it was drawn at first, as the recording shows that too.
                bounds = bounds.union(shape.path.boundingBoxOfPath)
                switch shape {
                case .arrow(let from, _, _): badge = from
                case .rectangle(let r): badge = CGPoint(x: r.minX, y: r.maxY)
                case .line, .ellipse: break
                }
                mark = MarkShape(shape)
            } else if let tail = ink.last, let end = currentPoints.last {
                let run = tail.run + hypot(end.x - tail.at.x, end.y - tail.at.y)
                ink.append(InkPoint(at: end, width: lastWidth * Ink.lead(run), run: run))
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.path = Ink.whole(ink)
                CATransaction.commit()
            }
        }
        markCount += 1
        if numbers { addBadge(number: markCount, near: badge, to: group) }
        onStrokeLayer?(markCount, group)
        finished = finished.suffix(4) + [Stroke(number: markCount, start: start, pressed: currentPressed, time: event.timestamp, points: points, bounds: bounds, group: group)]
        onStrokeFinished?(markCount, start, bounds, mark)

        if fadeAfter > 0 {
            after(fadeAfter) { [weak self, weak group] in
                if let group { self?.fadeOut(group, duration: 0.6) }
            }
        }
    }

    /// The arrow that this stroke completes, together with the one or two before it.
    private func arrowWithLastStrokes() -> (CleanShape, [Stroke])? {
        var strokes: [Stroke] = [], next = currentPressed
        for last in finished.suffix(2).reversed() {
            // Not one that was cleared or has faded.
            guard !last.points.isEmpty, last.group.superlayer != nil, next - last.time <= Self.longestPause else { return nil }
            strokes.insert(last, at: 0)
            // Pauses only count between strokes.
            next = last.pressed
            if let arrow = CleanShape(shaft: strokes[0].points, head: strokes.dropFirst().map(\.points) + [currentPoints]) { return (arrow, strokes) }
        }
        return nil
    }

    private func replace(_ layer: CAShapeLayer, with path: CGPath) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outline(layer)
        layer.path = path
        CATransaction.commit()
        // Over before the mark's picture is taken, 0.2 s after the stroke.
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.1
        layer.add(fade, forKey: kCATransition)
    }

    private func outline(_ layer: CAShapeLayer) {
        layer.fillColor = nil
        layer.strokeColor = Self.inkColor
        layer.lineWidth = 5
        layer.lineCap = .round
        layer.lineJoin = .round
    }

    /// Takes back the stroke being drawn, and those that have just ended.
    func dropStrokes(finishedSince time: TimeInterval) {
        if let currentGroup { fadeOut(currentGroup, duration: 0.15) }
        currentPath = nil
        currentLayer = nil
        currentGroup = nil
        while let last = finished.last, last.time >= time { takeBackLast() }
    }

    private func takeBackLast() {
        guard let last = finished.popLast() else { return }
        fadeOut(last.group, duration: 0.15)
        // The next mark gets this number.
        markCount = last.number - 1
        onStrokeDropped?(last.number)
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
        // An area may start in the corner of the screen.
        badge.frame = CGRect(x: max(bounds.minX + 2, p.x - size - 4), y: min(bounds.maxY - size - 2, p.y + 4), width: size, height: size)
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

        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = 0.5
        pop.toValue = 1
        pop.damping = 14
        pop.stiffness = 420
        pop.duration = 0.18
        badge.add(pop, forKey: "pop")
    }

    func clearInk() {
        inkRoot.sublayers?.forEach { fadeOut($0, duration: Pace.still ? 0 : 0.2) }
    }
}
