import AppKit
import Observation
import QuartzCore

@MainActor
final class Watch {
    private let work: @MainActor () -> Void
    private var live = true

    init(_ work: @escaping @MainActor () -> Void) {
        self.work = work
        run()
    }

    func stop() { live = false }

    private func run() {
        guard live else { return }
        withObservationTracking { work() } onChange: { [weak self] in
            Task { @MainActor in self?.run() }
        }
    }
}

enum Pace {
    static let reduced = UserDefaults.standard.bool(forKey: "reduceMotion")
    @MainActor static var still: Bool { reduced || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

@MainActor
final class Spring: NSObject {
    private(set) var value: [CGFloat]
    private(set) var target: [CGFloat]
    private var speed: [CGFloat]
    private let stiffness: CGFloat
    private let damping: CGFloat
    private var link: CADisplayLink?
    private weak var view: NSView?
    var onStep: () -> Void = {}

    init(_ value: [CGFloat], duration: CGFloat = 0.36, bounce: CGFloat = 0.16) {
        self.value = value
        target = value
        speed = value.map { _ in 0 }
        stiffness = pow(2 * .pi / duration, 2)
        damping = 4 * .pi * (1 - bounce) / duration
    }

    var isMoving: Bool { link != nil }

    func set(_ target: [CGFloat], in view: NSView, animated: Bool) {
        self.target = target
        self.view = view
        guard animated, !Pace.still, view.window?.isVisible == true else { return jump() }
        guard link == nil, target != value else { return }
        let link = view.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func jump() {
        link?.invalidate()
        link = nil
        value = target
        speed = value.map { _ in 0 }
        onStep()
    }

    @objc private func step(_ link: CADisplayLink) {
        guard view?.window != nil else { return jump() }
        let passed = min(max(link.targetTimestamp - link.timestamp, 1.0 / 240), 1.0 / 20)
        let parts = max(1, Int((passed * 480).rounded(.up))), dt = CGFloat(passed) / CGFloat(parts)
        var resting = true
        for i in value.indices {
            for _ in 0..<parts {
                speed[i] += (-stiffness * (value[i] - target[i]) - damping * speed[i]) * dt
                value[i] += speed[i] * dt
            }
            if abs(value[i] - target[i]) > 0.002 || abs(speed[i]) > 0.02 { resting = false }
        }
        if resting { jump() } else { onStep() }
    }
}

extension NSFont {
    static func look(_ size: CGFloat, _ weight: NSFont.Weight = .regular, rounded: Bool = false, digits: Bool = false) -> NSFont {
        var font = digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        if rounded, let design = font.fontDescriptor.withDesign(.rounded) {
            var descriptor = design
            if digits {
                descriptor = design.addingAttributes([.featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                                                                          NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]]])
            }
            font = NSFont(descriptor: descriptor, size: size) ?? font
        }
        return font
    }
}

extension NSTextField {
    static func text(_ string: String = "", _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular, color: NSColor = .labelColor,
                     rounded: Bool = false, digits: Bool = false, wraps: Bool = false) -> NSTextField {
        let field = wraps ? NSTextField(wrappingLabelWithString: string) : NSTextField(labelWithString: string)
        field.font = .look(size, weight, rounded: rounded, digits: digits)
        field.textColor = color
        field.isSelectable = false
        if !wraps { field.lineBreakMode = .byTruncatingTail }
        field.translatesAutoresizingMaskIntoConstraints = false
        return field
    }

    var fit: CGSize {
        let size = intrinsicContentSize
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }

    func put(_ rect: CGRect) { frame = frame(forAlignmentRect: rect) }

    func show(_ string: String, fading: Bool) {
        guard string != stringValue else { return }
        if fading, !Pace.still, window?.isVisible == true { layer?.add(CATransition.fade(0.18), forKey: "text") }
        stringValue = string
    }

    func morph(_ string: String, animated: Bool, _ write: ((String) -> Void)? = nil) {
        guard string != stringValue else { return }
        let old = attributedStringValue, was = frame, rest = alphaValue
        if let write { write(string) } else { stringValue = string }
        guard animated, !Pace.still, window?.isVisible == true, !isHidden, old.length > 0, let superview, let layer else { return }
        let ghost = NSTextField(labelWithAttributedString: old)
        ghost.font = font
        ghost.textColor = textColor
        ghost.lineBreakMode = lineBreakMode
        ghost.translatesAutoresizingMaskIntoConstraints = true
        ghost.frame = was
        ghost.alphaValue = rest
        ghost.wantsLayer = true
        ghost.setAccessibilityElement(false)
        superview.addSubview(ghost, positioned: .below, relativeTo: self)
        ghost.fade(to: 0, 0.1)
        ghost.scale(0.94, duration: 0.2)
        after(0.22) { ghost.removeFromSuperview() }
        let appear = CABasicAnimation(keyPath: "opacity")
        appear.fromValue = 0
        appear.toValue = Float(rest)
        appear.duration = 0.2
        appear.beginTime = CACurrentMediaTime() + 0.05
        appear.fillMode = .backwards
        appear.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(appear, forKey: "fade")
        scale(1, from: 0.94, duration: 0.3, delay: 0.05)
    }
}

extension CATransition {
    static func fade(_ duration: CFTimeInterval) -> CATransition {
        let transition = CATransition()
        transition.type = .fade
        transition.duration = duration
        transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return transition
    }
}

extension NSImage {
    static func symbol(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSImage {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage()
        var look = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        if let fill = Look.fills[name] { look = look.applying(.init(paletteColors: [.white, fill])) }
        return image.withSymbolConfiguration(look) ?? image
    }
}

final class Icon: NSImageView {
    init(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular, color: NSColor = .labelColor) {
        super.init(frame: .zero)
        image = .symbol(name, size, weight)
        contentTintColor = color
        imageScaling = .scaleNone
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { true }

    func show(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular) { image = .symbol(name, size, weight) }

    var fit: CGSize {
        let size = image?.size ?? .zero
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }
}

class Flipped: NSView {
    override var isFlipped: Bool { true }
}

extension NSView {
    func fade(to alpha: CGFloat, _ duration: TimeInterval, delay: TimeInterval = 0) {
        guard let layer, !Pace.still, window?.isVisible == true, duration > 0 else {
            alphaValue = alpha
            return
        }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = layer.presentation()?.opacity ?? layer.opacity
        animation.toValue = Float(alpha)
        animation.duration = duration
        animation.beginTime = CACurrentMediaTime() + delay
        animation.fillMode = .backwards
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        alphaValue = alpha
        layer.add(animation, forKey: "fade")
    }

    func scale(_ scale: CGFloat, from start: CGFloat? = nil, anchor: CGPoint = CGPoint(x: 0.5, y: 0.5), duration: CFTimeInterval = 0.2, bounce: CGFloat = 0, delay: TimeInterval = 0) {
        guard let layer else { return }
        func transform(_ s: CGFloat) -> CATransform3D {
            let p = CGPoint(x: bounds.width * anchor.x, y: bounds.height * anchor.y)
            return CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(p.x, p.y, 0), s, s, 1), -p.x, -p.y, 0)
        }
        let end = transform(scale)
        if !Pace.still, window?.isVisible == true {
            let animation = CASpringAnimation(perceptualDuration: duration, bounce: bounce)
            animation.keyPath = "transform"
            animation.fromValue = start.map(transform) ?? layer.presentation()?.transform ?? layer.transform
            animation.toValue = end
            animation.duration = animation.settlingDuration
            animation.beginTime = CACurrentMediaTime() + delay
            animation.fillMode = .backwards
            layer.add(animation, forKey: "scale")
        }
        layer.transform = end
    }

    func pin(_ child: NSView, _ insets: NSEdgeInsets = NSEdgeInsetsZero) {
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
            child.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right),
            child.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            child.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insets.bottom),
        ])
    }
}

extension CALayer {
    @MainActor func fill(_ color: NSColor, animated: Bool) {
        let next = color.cgColor
        if animated, !Pace.still {
            let animation = CABasicAnimation(keyPath: "backgroundColor")
            animation.fromValue = presentation()?.backgroundColor ?? backgroundColor
            animation.toValue = next
            animation.duration = 0.14
            add(animation, forKey: "fill")
        }
        backgroundColor = next
    }
}

class Press: NSView {
    var onPress: () -> Void = {}
    var isEnabled = true { didSet { if isEnabled != oldValue { restyle(animated: false) } } }
    private(set) var hover = false
    private(set) var down = false
    private var area: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var wantsUpdateLayer: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateLayer() { restyle(animated: false) }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSButton ? hit : self
    }

    func restyle(animated: Bool) {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(next)
        area = next
    }

    override func viewDidHide() {
        super.viewDidHide()
        settle()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        settle()
    }

    private func settle() {
        guard hover || down else { return }
        (hover, down) = (false, false)
        restyle(animated: false)
    }

    private func set(hover: Bool? = nil, down: Bool? = nil) {
        let before = (self.hover, self.down)
        if let hover { self.hover = hover }
        if let down { self.down = down }
        if before != (self.hover, self.down) { restyle(animated: true) }
    }

    override func mouseEntered(with event: NSEvent) { set(hover: true) }
    override func mouseExited(with event: NSEvent) { set(hover: false) }
    override func mouseDown(with event: NSEvent) { if isEnabled { set(down: true) } }
    override func mouseDragged(with event: NSEvent) { if isEnabled { set(down: bounds.contains(convert(event.locationInWindow, from: nil))) } }

    override func mouseUp(with event: NSEvent) {
        let pressed = down
        set(down: false)
        if pressed, isEnabled { onPress() }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onPress()
        return true
    }
}

final class ActionButton: NSButton {
    private var work: () -> Void = {}

    convenience init(_ title: String, _ work: @escaping () -> Void) {
        self.init(title: title, target: nil, action: nil)
        self.work = work
        target = self
        action = #selector(run)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    static func link(_ title: String, color: NSColor = .linkColor, size: CGFloat = 13, _ work: @escaping () -> Void) -> ActionButton {
        let button = ActionButton(title, work)
        button.isBordered = false
        button.contentTintColor = color
        button.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: color, .font: NSFont.systemFont(ofSize: size)])
        return button
    }

    static func glass(_ title: String, tint: NSColor? = nil, _ work: @escaping () -> Void) -> ActionButton {
        let button = ActionButton(title, work)
        button.bezelStyle = .glass
        button.borderShape = .capsule
        button.controlSize = .large
        button.bezelColor = tint
        return button
    }

    func rename(_ title: String) {
        guard title != self.title else { return }
        if isBordered {
            self.title = title
        } else {
            let old = attributedTitle.attributes(at: 0, effectiveRange: nil)
            attributedTitle = NSAttributedString(string: title, attributes: old)
        }
    }

    @objc private func run() { work() }
}

final class Hold: NSViewController {
    init(_ view: NSView, size: NSSize? = nil) {
        super.init(nibName: nil, bundle: nil)
        self.view = view
        preferredContentSize = size ?? view.fittingSize
    }

    required init?(coder: NSCoder) { fatalError() }
}
