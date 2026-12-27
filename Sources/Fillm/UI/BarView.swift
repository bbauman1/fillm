import AppKit
import QuartzCore
import Symbols

class BarPage: Flipped {
    private(set) var active = false
    private var turn = 0
    var onFit: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        alphaValue = 0
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func natural(_ open: CGFloat) -> CGSize { .zero }
    func arrange(_ open: CGFloat) {}
    var fills: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { active ? super.hitTest(point) : nil }

    func setActive(_ on: Bool, animated: Bool) {
        guard on != active else { return }
        active = on
        turn += 1
        let now = turn
        if on {
            isHidden = false
            if animated {
                fade(to: 1, 0.2, delay: 0.06)
                scale(1, from: 0.94, duration: 0.3, delay: 0.06)
            } else {
                alphaValue = 1
            }
        } else if animated, !Pace.still {
            fade(to: 0, 0.1)
            after(0.14) { [weak self] in
                if let self, self.turn == now { self.isHidden = true }
            }
        } else {
            alphaValue = 0
            isHidden = true
        }
    }
}

extension CGFloat {
    var even: CGFloat { (self / 2).rounded(.up) * 2 }
    var unit: CGFloat { Swift.min(1, Swift.max(0, self)) }
}

final class BarView: Flipped {
    let model: BarModel
    static let reduced = Pace.reduced

    private let holder = Flipped()
    private let pane = Pane(radius: 18)
    private let controls: ControlsPage
    private let finishing: FinishingPage
    private let result: ResultPage
    private let shape = Spring([0, 0, 0])
    private let arrival = Spring([1], duration: 0.3, bounce: 0.24)
    private var watch: Watch?
    private var ready = false
    private(set) var shows = BarModel.Phase.recording

    init(model: BarModel) {
        self.model = model
        controls = ControlsPage(model)
        finishing = FinishingPage(model)
        result = ResultPage(model)
        super.init(frame: .zero)
        wantsLayer = true
        holder.wantsLayer = true
        addSubview(holder)
        holder.addSubview(pane)
        for page in pages {
            pane.stage.addSubview(page)
            page.onFit = { [weak self] in self?.retarget() }
        }
        shape.onStep = { [weak self] in self?.place() }
        arrival.onStep = { [weak self] in self?.arrive() }
        watch = Watch { [weak self] in self?.render() }
        ready = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private var pages: [BarPage] { [controls, finishing, result] }

    private func page(_ phase: BarModel.Phase) -> BarPage {
        switch phase {
        case .recording: controls
        case .finishing: finishing
        case .result: result
        }
    }

    private func render() {
        let phase = model.phase
        shows = phase
        _ = model.open
        for page in pages { page.setActive(page === self.page(phase), animated: ready) }
        retarget()
        let shown = model.shown
        arrival.set([shown ? 1 : 0.86], in: self, animated: ready && (shown || window?.alphaValue != 0))
    }

    private func retarget() {
        let open: CGFloat = model.phase == .result && model.open ? 1 : 0
        let size = page(model.phase).natural(open)
        shape.set([size.width, size.height, open], in: self, animated: ready)
    }

    override func layout() {
        super.layout()
        holder.frame = bounds
        place()
        arrive()
    }

    private func place() {
        let w = shape.value[0], h = shape.value[1], open = shape.value[2], top = model.place == .top
        let rect = CGRect(x: (bounds.width - w) / 2, y: top ? Look.margin : bounds.height - Look.margin - h, width: w, height: h)
        pane.frame = rect
        pane.radius = min(18 + 4 * open.unit, h / 2)
        pane.layoutSubtreeIfNeeded()
        for page in pages {
            let size = page.natural(open), wide = page.fills ? w : size.width
            page.frame = CGRect(x: (w - wide) / 2, y: top ? 0 : h - size.height, width: wide, height: size.height)
            page.arrange(open)
        }
        model.frame = rect
    }

    private func arrive() {
        let scale = arrival.value[0], top = model.place == .top
        let anchor = CGPoint(x: bounds.midX, y: top ? Look.margin : bounds.height - Look.margin)
        var transform = CGAffineTransform(translationX: anchor.x, y: anchor.y)
        transform = transform.scaledBy(x: scale, y: scale).translatedBy(x: -anchor.x, y: -anchor.y)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        holder.layer?.setAffineTransform(abs(scale - 1) < 0.0005 ? .identity : transform)
        CATransaction.commit()
    }
}

final class Waves: NSView {
    private var bars: [CALayer] = []
    private var levels: [CGFloat] = []
    static let size = CGSize(width: 36, height: 18)

    init() {
        super.init(frame: CGRect(origin: .zero, size: Waves.size))
        wantsLayer = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { bars.forEach { $0.backgroundColor = NSColor.systemGreen.cgColor } }

    func show(_ next: [CGFloat], animated: Bool) {
        guard next != levels else { return }
        if bars.count != next.count {
            bars.forEach { $0.removeFromSuperlayer() }
            bars = next.map { _ in
                let bar = CALayer()
                bar.cornerRadius = 1.5
                bar.backgroundColor = NSColor.systemGreen.cgColor
                layer?.addSublayer(bar)
                return bar
            }
        }
        let fresh = levels.count != next.count
        levels = next
        CATransaction.begin()
        CATransaction.setDisableActions(fresh || !animated)
        CATransaction.setAnimationDuration(0.1)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
        for (i, bar) in bars.enumerated() {
            let height = 3 + 15 * next[i].unit
            bar.frame = CGRect(x: CGFloat(i) * 5.5, y: (Waves.size.height - height) / 2, width: 3, height: height)
        }
        CATransaction.commit()
    }
}

final class ControlsPage: BarPage {
    private let model: BarModel
    private let counter = Counter()
    private let waves = Waves()
    private let muted = Icon("mic.slash.circle.fill", 17, .semibold, color: .systemOrange)
    private let draw = BarButton(symbol: "pencil.tip", title: "Draw")
    private let clear = BarButton(symbol: "eraser", title: "Clear")
    private let stop = RoundButton("stop.fill", fill: Look.red, label: "Stop")
    private let pause = RoundButton("pause.fill", fill: .systemGray, label: "Pause")
    private let resting = NSTextField.text("Paused", 13, .medium, color: .secondaryLabelColor)
    private var paused: Bool?
    private var size = CGSize.zero
    private var watch: Watch?
    private var ready = false

    init(_ model: BarModel) {
        self.model = model
        super.init(frame: .zero)
        muted.translatesAutoresizingMaskIntoConstraints = true
        muted.toolTip = "Recording without your voice"
        resting.translatesAutoresizingMaskIntoConstraints = true
        for view in [muted, resting] as [NSView] { view.wantsLayer = true }
        resting.alphaValue = 0
        resting.setAccessibilityElement(false)
        draw.tint = Look.red
        for view in [counter, waves, muted, resting, draw, clear, pause, stop] as [NSView] { addSubview(view) }
        pause.onPress = { [weak self] in self?.model.onPause() }
        draw.isHidden = model.voiceNote
        clear.isHidden = model.voiceNote || !model.showsClear
        clear.toolTip = "Clear what you drew"
        draw.onPress = { [weak self] in self?.model.onDraw() }
        clear.onPress = { [weak self] in self?.model.onClear() }
        stop.onPress = { [weak self] in self?.model.onStop() }
        watch = Watch { [weak self] in self?.render() }
        ready = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func natural(_ open: CGFloat) -> CGSize { size }
    override var fills: Bool { active }

    private func render() {
        let shortcuts = Shortcuts.shared, seconds = model.seconds
        counter.show(String(format: "%d:%02d", seconds / 60, seconds % 60), animated: ready)
        counter.setAccessibilityLabel("\(model.voiceNote ? "Recording a voice note" : "Recording"), \(seconds) seconds")
        waves.show(model.levels, animated: ready)
        waves.isHidden = model.silent
        muted.isHidden = !model.silent
        pause.isHidden = !model.canPause
        if paused != model.paused {
            let moves = ready && paused != nil
            paused = model.paused
            resting.setAccessibilityElement(model.paused)
            for (view, on) in [(resting, model.paused), (waves, !model.paused), (muted, !model.paused)] as [(NSView, Bool)] {
                if moves { view.fade(to: on ? 1 : 0, on ? 0.2 : 0.1, delay: on ? 0.06 : 0) } else { view.alphaValue = on ? 1 : 0 }
            }
            pause.show(model.paused ? "play.fill" : "pause.fill", label: model.paused ? "Resume" : "Pause", animated: moves)
            pause.toolTip = (model.paused ? "Go on recording" : "Pause the recording") + (shortcuts.label(.pause).map { " (\($0))" } ?? "")
            draw.isEnabled = !model.paused
        }
        if !model.voiceNote {
            draw.show(symbol: "pencil.tip", title: model.drawing ? "Drawing" : "Draw", keys: model.drawingStays ? "esc" : shortcuts.drawKeys, on: model.drawing, animated: ready)
            draw.toolTip = model.drawingStays ? "Clicks draw. Hold ⇧ for a rectangle. Press esc to stop drawing" : "\(shortcuts.howToDraw.capitalizedFirst) to draw. \(shortcuts.howToDrawRectangle)"
            clear.show(symbol: "eraser", title: "Clear", keys: shortcuts.label(.clear), on: false, animated: ready)
        }
        let keys = shortcuts.label(model.voiceNote ? .voiceNote : .record)
        stop.toolTip = (model.voiceNote ? "Stop and copy the text" : "Stop and copy") + (keys.map { " (\($0))" } ?? "")
        fit()
    }

    private func fit() {
        var width: CGFloat = 14 + counter.fit.width + 8 + (model.paused ? resting.fit.width : model.silent ? muted.fit.width : Waves.size.width) + 8
        if !draw.isHidden { width += draw.fit.width + 8 }
        if !clear.isHidden { width += clear.fit.width + 8 }
        if !pause.isHidden { width += 28 + 8 }
        let next = CGSize(width: (width + 28 + 4).even, height: 36)
        if next != size {
            size = next
            onFit()
        }
        arrange(0)
    }

    override func arrange(_ open: CGFloat) {
        let height = size.height, slack = active && bounds.width > 0 ? bounds.width - size.width : 0
        var x: CGFloat = 14
        func put(_ view: NSView, _ size: CGSize, grows: CGFloat = 0) {
            let rect = CGRect(x: x, y: ((height - size.height) / 2).rounded(), width: max(size.height, size.width + grows), height: size.height)
            if let label = view as? NSTextField { label.put(rect) } else { view.frame = rect }
            x += size.width + grows + 8
        }
        put(counter, counter.fit)
        let slot = x
        for (view, size) in [(resting, resting.fit), (muted, muted.fit), (waves, Waves.size)] as [(NSView, CGSize)] {
            x = slot
            put(view, size)
        }
        x = slot + (model.paused ? resting.fit.width : model.silent ? muted.fit.width : Waves.size.width) + 8
        if draw.isHidden { x += slack } else { put(draw, draw.fit, grows: slack) }
        if !clear.isHidden { put(clear, clear.fit) }
        if !pause.isHidden { put(pause, CGSize(width: 28, height: 28)) }
        put(stop, CGSize(width: 28, height: 28))
    }
}

final class WaitingForSpeech: Flipped {
    private let ring = ProgressRing()
    private let spinner = NSProgressIndicator()
    private let label = NSTextField.text("", 13, .semibold, digits: true)
    private var watch: Watch?
    private(set) var fit = CGSize.zero
    var onFit: () -> Void = {}

    init() {
        super.init(frame: .zero)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        ring.translatesAutoresizingMaskIntoConstraints = true
        label.translatesAutoresizingMaskIntoConstraints = true
        for view in [ring, spinner, label] as [NSView] { addSubview(view) }
        watch = Watch { [weak self] in self?.render() }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { true }

    private func render() {
        var mark: CGFloat = 16
        if case .downloading(let part, _) = CohereModel.shared.state {
            ring.part = part
            label.stringValue = "Waiting for speech model · \(Int(part * 100))%"
            ring.isHidden = false
            spinner.isHidden = true
            spinner.stopAnimation(nil)
            mark = 14
        } else {
            label.stringValue = "Preparing speech model…"
            ring.isHidden = true
            spinner.isHidden = false
            spinner.startAnimation(nil)
        }
        let text = label.fit, height: CGFloat = 20
        ring.frame = CGRect(x: 0, y: (height - 14) / 2, width: 14, height: 14)
        spinner.frame = CGRect(x: 0, y: (height - 16) / 2, width: 16, height: 16)
        label.put(CGRect(x: mark + 8, y: ((height - text.height) / 2).rounded(), width: text.width, height: text.height))
        let next = CGSize(width: mark + 8 + text.width, height: height)
        if next != fit {
            fit = next
            setFrameSize(next)
            onFit()
        }
    }
}

final class FinishingPage: BarPage {
    private let model: BarModel
    private let steps = Flipped()
    private let icon = Icon("waveform", 14, .heavy)
    private let title = NSTextField.text("", 13, .semibold)
    private let waiting = Flipped()
    private let speech = WaitingForSpeech()
    private let skip = BarButton(title: "Send Without Words")
    private let cancel = BarButton(title: "Cancel")
    private var step: BarModel.Step?
    private var waits: Bool?
    private var size = CGSize.zero
    private var watch: Watch?
    private var ready = false

    init(_ model: BarModel) {
        self.model = model
        super.init(frame: .zero)
        for box in [steps, waiting] {
            box.wantsLayer = true
            addSubview(box)
        }
        icon.translatesAutoresizingMaskIntoConstraints = true
        title.translatesAutoresizingMaskIntoConstraints = true
        title.wantsLayer = true
        steps.addSubview(icon)
        steps.addSubview(title)
        for view in [speech, skip, cancel] as [NSView] { waiting.addSubview(view) }
        skip.isHidden = model.voiceNote
        skip.toolTip = "Copies the pictures and marks now"
        cancel.toolTip = model.voiceNote ? "Deletes the voice note" : "Deletes the recording"
        skip.onPress = { [weak self] in self?.model.onSkip() }
        cancel.onPress = { [weak self] in self?.model.onCancel() }
        speech.onFit = { [weak self] in self?.fit() }
        if !Pace.still { icon.addSymbolEffect(.variableColor.iterative, options: .repeating) }
        watch = Watch { [weak self] in self?.render() }
        ready = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func natural(_ open: CGFloat) -> CGSize { size }

    private func render() {
        let next = model.step, waits = model.waiting
        if next != step {
            let image = NSImage.symbol(next.symbol, 14, .heavy)
            if ready, step != nil, !Pace.still, window?.isVisible == true {
                icon.setSymbolImage(image, contentTransition: .replace)
            } else {
                icon.image = image
            }
            icon.contentTintColor = next == .polishing ? Look.spark : .labelColor
            title.morph(next.title, animated: ready)
            step = next
        }
        if waits != self.waits {
            let animated = ready && self.waits != nil
            self.waits = waits
            for (box, on) in [(steps, !waits), (waiting, waits)] {
                box.isHidden = false
                if animated { box.fade(to: on ? 1 : 0, on ? 0.2 : 0.1, delay: on ? 0.08 : 0) } else { box.alphaValue = on ? 1 : 0 }
            }
        }
        fit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { waits == true ? super.hitTest(point) : nil }

    private func fit() {
        let text = title.fit, mark = icon.fit
        let step = CGSize(width: (16 + 20 + 8 + text.width + 16).even, height: 36)
        icon.frame = CGRect(x: 16 + (20 - mark.width) / 2, y: ((36 - mark.height) / 2).rounded(), width: mark.width, height: mark.height)
        title.put(CGRect(x: 44, y: ((36 - text.height) / 2).rounded(), width: text.width, height: text.height))

        var x: CGFloat = 15
        speech.frame.origin = CGPoint(x: x, y: 10)
        x += speech.fit.width + 8
        for button in [skip, cancel] where !button.isHidden {
            x += 2
            button.frame = CGRect(origin: CGPoint(x: x, y: 5), size: button.fit)
            x += button.fit.width
        }
        let wait = CGSize(width: (x + 5).even, height: 40)

        let next = waits == true ? wait : step
        steps.frame = CGRect(x: (next.width - step.width) / 2, y: (next.height - step.height) / 2, width: step.width, height: step.height)
        waiting.frame = CGRect(x: (next.width - wait.width) / 2, y: (next.height - wait.height) / 2, width: wait.width, height: wait.height)
        if next != size {
            size = next
            onFit()
        }
    }
}

final class Thumbnail: NSView {
    var image: NSImage? {
        didSet { layer?.contents = image }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspectFill
        layer?.masksToBounds = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class DragHeader: Flipped, NSDraggingSource {
    private let model: BarModel

    init(_ model: BarModel) {
        self.model = model
        super.init(frame: .zero)
        if !model.voiceNote { toolTip = "Drag into your agent's chat" }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        guard !model.voiceNote else { return }
        let start = convert(event.locationInWindow, from: nil)
        let items: [NSDraggingItem] = model.files().enumerated().map { i, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL), shift = CGFloat(min(i, 4)) * 5
            let frame = NSRect(x: start.x - 40 + shift, y: start.y - 25 - shift, width: 80, height: 50)
            item.setDraggingFrame(frame, contents: i == 0 ? model.picture : NSWorkspace.shared.icon(forFile: url.path))
            return item
        }
        if !items.isEmpty { beginDraggingSession(with: items, event: event, source: self) }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}

final class ResultPage: BarPage {
    private let model: BarModel
    private let header: DragHeader
    private let picture = Thumbnail()
    private let icon = Icon("checkmark.circle.fill", 16, .heavy, color: .systemGreen)
    private let title = NSTextField.text(" ", 13, .semibold)
    private let detail = NSTextField.text(" ", 11)
    private let line = NSBox()
    private let list = Flipped()
    private var rows: [RowButton] = []
    private var names: [String] = []
    private var closed = CGSize(width: 60, height: 36)
    private var opened = CGSize(width: 280, height: 59)
    private var watch: Watch?
    private var ready = false

    init(_ model: BarModel) {
        self.model = model
        header = DragHeader(model)
        super.init(frame: .zero)
        line.boxType = .separator
        detail.alphaValue = 0
        list.wantsLayer = true
        title.wantsLayer = true
        for view in [icon, title, detail] as [NSView] { view.translatesAutoresizingMaskIntoConstraints = true }
        for view in [picture, icon, title, detail] as [NSView] { header.addSubview(view) }
        for view in [header, line, list] as [NSView] { addSubview(view) }
        watch = Watch { [weak self] in self?.render() }
        ready = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private var top: Bool { model.place == .top }

    override func natural(_ open: CGFloat) -> CGSize {
        CGSize(width: closed.width + (opened.width - closed.width) * open, height: closed.height + (opened.height - closed.height) * open)
    }

    override func setActive(_ on: Bool, animated: Bool) {
        let was = active
        super.setActive(on, animated: animated)
        if on, !was, animated, !Pace.still { icon.addSymbolEffect(.bounce, options: .nonRepeating) }
    }

    private func render() {
        title.morph(model.title, animated: ready && active)
        detail.stringValue = model.detail
        detail.textColor = .secondaryLabelColor
        picture.image = model.picture
        picture.isHidden = model.picture == nil
        icon.show(model.warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill", 16, .heavy)
        icon.contentTintColor = model.warning ? .systemOrange : .systemGreen
        let actions = model.actions
        if actions.map(\.title) != names {
            names = actions.map(\.title)
            rows.forEach { $0.removeFromSuperview() }
            rows = actions.enumerated().map { i, action in
                let row = RowButton(symbol: action.symbol, title: action.title, keys: action.keys)
                row.frame = CGRect(x: 0, y: CGFloat(i) * 30, width: 268, height: 30)
                list.addSubview(row)
                return row
            }
        }
        for (row, action) in zip(rows, actions) { row.onPress = action.run }
        let lead: CGFloat = model.picture == nil ? 6 : 3
        let width = 3 + lead + (model.picture == nil ? 0 : 57) + icon.fit.width + 9 + title.fit.width + 8 + 3
        let next = (CGSize(width: width.even, height: 36), CGSize(width: 280, height: 59 + 30 * CGFloat(rows.count)))
        if next != (closed, opened) {
            (closed, opened) = next
            onFit()
        }
        needsLayout = true
    }

    override func arrange(_ open: CGFloat) {
        let shown = open.unit, pad = 3 + 3 * open, height = 30 + 4 * open, size = bounds.size
        let listHeight = 30 * CGFloat(rows.count)
        header.frame = CGRect(x: pad, y: top ? pad : size.height - pad - height, width: max(0, size.width - 2 * pad), height: height)
        var x: CGFloat = model.picture == nil ? 6 : 3
        if model.picture != nil {
            picture.frame = CGRect(x: x, y: (height - 30) / 2, width: 48, height: 30)
            x += 57
        }
        let mark = icon.fit, text = title.fit, more = detail.fit
        icon.frame = CGRect(x: x, y: (height - mark.height) / 2, width: mark.width, height: mark.height)
        x += mark.width + 9
        let room = max(0, header.frame.width - x - 8)
        let alone = (height - text.height) / 2, stacked = (height - text.height - 1 - more.height) / 2
        let y = alone + (stacked - alone) * shown
        title.put(CGRect(x: x, y: y, width: min(text.width, max(room, text.width * (1 - shown))), height: text.height))
        detail.put(CGRect(x: x, y: y + text.height + 1, width: room, height: more.height))
        detail.alphaValue = ((shown - 0.3) / 0.7).unit
        line.frame = CGRect(x: 14, y: top ? pad + height + 6 : 6 + listHeight + 6, width: max(0, size.width - 28), height: 1)
        line.alphaValue = shown
        list.frame = CGRect(x: 6, y: top ? pad + height + 13 : 6, width: 268, height: listHeight)
        list.alphaValue = shown
        list.isHidden = shown < 0.02
        line.isHidden = list.isHidden
    }
}
