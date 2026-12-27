import AppKit
import QuartzCore
import Symbols

final class Stage: Flipped {
    var radius: CGFloat = 0 { didSet { layer?.cornerRadius = radius } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class Pane: Flipped {
    let stage = Stage()
    private let glass = NSGlassEffectView()

    var radius: CGFloat = 0 {
        didSet {
            guard radius != oldValue else { return }
            glass.cornerRadius = radius
            stage.radius = radius
        }
    }

    init(radius: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        glass.contentView = stage
        glass.autoresizingMask = [.width, .height]
        addSubview(glass)
        self.radius = radius
        glass.cornerRadius = radius
        stage.radius = radius
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        glass.frame = bounds
        stage.frame = glass.bounds
    }
}

extension NSTextField {
    static func keys(_ string: String = "", _ size: CGFloat = 11, _ weight: NSFont.Weight = .medium, alpha: CGFloat = 0.62) -> NSTextField {
        let field = NSTextField.text("", size, weight, rounded: true)
        field.alphaValue = alpha
        field.spell(string)
        field.setAccessibilityElement(false)
        return field
    }

    func spell(_ string: String) {
        attributedStringValue = NSAttributedString(string: string, attributes: [.kern: 0.5, .font: font ?? .systemFont(ofSize: 11), .foregroundColor: textColor ?? .labelColor])
    }
}

final class Keycap: Flipped {
    private let label: NSTextField

    init(_ keys: String) {
        label = .keys(keys, 10, .semibold, alpha: 0.7)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        label.translatesAutoresizingMaskIntoConstraints = true
        addSubview(label)
        setAccessibilityElement(false)
        setFrameSize(fit)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor }

    var fit: CGSize { CGSize(width: label.fit.width + 10, height: 17) }

    override func layout() {
        super.layout()
        let size = label.fit
        label.put(CGRect(x: 5, y: (bounds.height - size.height) / 2, width: size.width, height: size.height))
    }
}

final class RoundButton: Press {
    private let fill: NSColor
    private let icon: Icon
    private var wasDown = false

    init(_ symbol: String, fill: NSColor, size: CGFloat = 28, label: String) {
        self.fill = fill
        icon = Icon(symbol, size * 0.4, .heavy, color: .white)
        super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
        layer?.cornerRadius = size / 2
        icon.translatesAutoresizingMaskIntoConstraints = true
        addSubview(icon)
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { frame.size }

    func show(_ symbol: String, label: String, animated: Bool = false) {
        let image = NSImage.symbol(symbol, bounds.width * 0.4, .heavy)
        if animated, !Pace.still, window?.isVisible == true { icon.setSymbolImage(image, contentTransition: .replace.downUp) } else { icon.image = image }
        setAccessibilityLabel(label)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let size = icon.fit
        icon.frame = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    override func restyle(animated: Bool) {
        layer?.fill(hover ? fill.blended(withFraction: 0.14, of: .white) ?? fill : fill, animated: animated)
        if down != wasDown {
            wasDown = down
            scale(down ? 0.9 : 1, duration: 0.15)
        }
    }
}

final class BarButton: Press {
    private let icon = Icon("circle", 12, .bold)
    private let title = NSTextField.text("", 13, .medium)
    private let keys = NSTextField.keys()
    private var on = false
    private var symbol: String?
    private var wasEnabled = true
    var tint: NSColor?

    init(symbol: String? = nil, title: String, keys: String? = nil) {
        super.init(frame: .zero)
        layer?.cornerRadius = 15
        for view in [icon, self.title, self.keys] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
        }
        show(symbol: symbol, title: title, keys: keys, on: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(symbol: String?, title: String, keys: String?, on: Bool, animated: Bool = false) {
        if symbol != self.symbol, let symbol { icon.show(symbol, 12, .bold) }
        self.symbol = symbol
        icon.isHidden = symbol == nil
        let moves = animated && (keys == nil) == self.keys.isHidden
        self.title.morph(title, animated: moves)
        self.keys.morph(keys ?? "", animated: moves) { [label = self.keys] in label.spell($0) }
        self.keys.isHidden = keys == nil
        setAccessibilityLabel(title)
        if on != self.on {
            self.on = on
            restyle(animated: true)
            if on, animated, !Pace.still, window?.isVisible == true { icon.addSymbolEffect(.bounce, options: .nonRepeating) }
        }
        if !animated { setFrameSize(fit) }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private var parts: [(NSView, CGSize)] {
        var all: [(NSView, CGSize)] = []
        if !icon.isHidden { all.append((icon, icon.fit)) }
        all.append((title, title.fit))
        if !keys.isHidden { all.append((keys, keys.fit)) }
        return all
    }

    var fit: CGSize {
        let parts = parts
        return CGSize(width: 20 + parts.reduce(0) { $0 + $1.1.width } + CGFloat(parts.count - 1) * 5, height: 30)
    }

    override var intrinsicContentSize: NSSize { fit }

    override func layout() {
        super.layout()
        var x: CGFloat = 10
        for (view, size) in parts {
            let left = view === keys ? max(x, bounds.width - 10 - size.width) : x
            let rect = CGRect(x: left, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
            if let label = view as? NSTextField { label.put(rect) } else { view.frame = rect }
            x += size.width + 5
        }
    }

    override func restyle(animated: Bool) {
        let lit = on ? tint : nil
        layer?.fill(lit?.withAlphaComponent(hover ? 0.3 : 0.22) ?? NSColor.labelColor.withAlphaComponent(on ? 0.16 : hover && isEnabled ? 0.1 : 0), animated: animated)
        icon.contentTintColor = lit ?? .labelColor
        let alpha: CGFloat = !isEnabled ? 0.4 : down ? 0.7 : 1
        if isEnabled != wasEnabled {
            wasEnabled = isEnabled
            fade(to: alpha, 0.18)
        } else {
            alphaValue = alpha
        }
    }
}

final class RowButton: Press {
    private let icon: Icon
    private let title: NSTextField
    private let cap: Keycap

    init(symbol: String, title: String, keys: String) {
        icon = Icon(symbol, 12, .bold)
        self.title = .text(title, 13, .medium)
        cap = Keycap(keys)
        super.init(frame: .zero)
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        for view in [icon, self.title, cap] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
        }
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let mark = icon.fit, text = title.fit, key = cap.fit
        icon.frame = CGRect(x: 8 + (18 - mark.width) / 2, y: (bounds.height - mark.height) / 2, width: mark.width, height: mark.height)
        cap.frame = CGRect(x: bounds.width - 7 - key.width, y: (bounds.height - key.height) / 2, width: key.width, height: key.height)
        title.put(CGRect(x: 35, y: ((bounds.height - text.height) / 2).rounded(), width: min(text.width, cap.frame.minX - 43), height: text.height))
    }

    override func restyle(animated: Bool) {
        layer?.fill(NSColor.labelColor.withAlphaComponent(down ? 0.18 : hover ? 0.1 : 0), animated: animated && !down)
    }
}

final class ProgressRing: NSView {
    private let track = CAShapeLayer()
    private let bar = CAShapeLayer()

    var part: Double = 0 {
        didSet {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.2)
            bar.strokeEnd = CGFloat(min(1, max(0, part)))
            CATransaction.commit()
        }
    }

    init(part: Double = 0, size: CGFloat = 14) {
        super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        for shape in [track, bar] {
            shape.fillColor = nil
            shape.lineWidth = 2.5
            shape.lineCap = .round
            layer?.addSublayer(shape)
        }
        bar.strokeEnd = CGFloat(part)
        self.part = part
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        track.strokeColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
        bar.strokeColor = Look.red.cgColor
    }

    override func layout() {
        super.layout()
        let radius = min(bounds.width, bounds.height) / 2 - 2.5
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: radius, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        for shape in [track, bar] {
            shape.frame = bounds
            shape.path = path
        }
    }
}

final class StatusLabel: NSStackView {
    private let icon = Icon("checkmark.circle.fill", 13, .regular, color: .systemGreen)
    private let label = NSTextField.text("On", 13, color: .secondaryLabelColor)

    var on: Bool = true {
        didSet {
            icon.show(on ? "checkmark.circle.fill" : "circle.dashed", 13)
            icon.contentTintColor = on ? .systemGreen : .secondaryLabelColor
            label.stringValue = on ? "On" : "Off"
            setAccessibilityLabel(on ? "On" : "Off")
        }
    }

    init(on: Bool) {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 5
        translatesAutoresizingMaskIntoConstraints = false
        addArrangedSubview(icon)
        addArrangedSubview(label)
        setHuggingPriority(.required, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        self.on = on
        if !on { icon.show("circle.dashed", 13); icon.contentTintColor = .secondaryLabelColor; label.stringValue = "Off" }
        setAccessibilityLabel(on ? "On" : "Off")
    }

    required init?(coder: NSCoder) { fatalError() }
}
