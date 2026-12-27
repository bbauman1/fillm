import AppKit

final class ShortcutBox: Press {
    private let label = NSTextField.text("", 12, .medium, rounded: true, digits: true)
    private var active = false
    private(set) var wasTyping = false
    var isTyping: () -> Bool = { false }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        label.alignment = .center
        addSubview(label)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 104),
            heightAnchor.constraint(equalToConstant: 22),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
        ])
        toolTip = "Click, then press the new shortcut. Esc keeps this one, delete removes it."
        setAccessibilityHelp("Press to change it")
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String, quiet: Bool, active: Bool) {
        label.stringValue = text
        label.textColor = quiet ? .secondaryLabelColor : .labelColor
        if active != self.active {
            self.active = active
            restyle(animated: true)
        }
    }

    override func mouseDown(with event: NSEvent) {
        wasTyping = isTyping()
        super.mouseDown(with: event)
    }

    override func restyle(animated: Bool) {
        layer?.fill(NSColor.labelColor.withAlphaComponent(hover && !active ? 0.11 : 0.07), animated: animated)
        layer?.borderWidth = active ? 2 : 0.5
        layer?.borderColor = (active ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.12)).cgColor
        alphaValue = down ? 0.7 : 1
    }
}

final class ShortcutField: NSView {
    private let action: Shortcuts.Action
    private let typing = ShortcutTyping()
    private let box = ShortcutBox()
    private let objection = NSTextField.text("", 11, color: .systemOrange, wraps: true)
    private var watch: Watch?
    private var ready = false

    init(action: Shortcuts.Action) {
        self.action = action
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        objection.alignment = .right
        objection.isHidden = true
        objection.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        let column = NSStackView(views: [box, objection])
        column.orientation = .vertical
        column.alignment = .trailing
        column.spacing = 4
        pin(column)
        objection.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
        setContentHuggingPriority(.required, for: .horizontal)
        box.isTyping = { [typing] in typing.isOn }
        box.onPress = { [weak self] in
            guard let self else { return }
            if self.box.wasTyping { self.typing.stop() } else { self.typing.start(self.action) }
        }
        watch = Watch { [weak self] in self?.render() }
        ready = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { typing.stop() }
    }

    private func render() {
        let set = Shortcuts.shared.set[action], on = typing.isOn
        box.show(on ? typing.held.isEmpty ? "Press keys…" : typing.held : set?.label ?? "None", quiet: on || set == nil, active: on)
        box.setAccessibilityLabel("\(action.title): \(set?.label ?? "none")")
        let no = typing.objection
        if let no { objection.stringValue = no }
        guard objection.isHidden == (no != nil) else { return }
        if ready { animate(self, 0.2) { self.objection.isHidden = no == nil } } else { objection.isHidden = no == nil }
    }
}
