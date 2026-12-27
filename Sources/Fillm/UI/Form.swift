import AppKit
import QuartzCore

final class Column: NSStackView {
    init(spacing: CGFloat = 0) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        self.spacing = spacing
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    func add(_ view: NSView, inset: CGFloat = 0) {
        let item = inset == 0 ? view : Inset(view, NSEdgeInsets(top: 0, left: inset, bottom: 0, right: inset))
        item.translatesAutoresizingMaskIntoConstraints = false
        addArrangedSubview(item)
        item.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    func clear() {
        for view in arrangedSubviews {
            removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }
}

final class Inset: NSView {
    let inner: NSView

    init(_ inner: NSView, _ insets: NSEdgeInsets) {
        self.inner = inner
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        pin(inner, insets)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isHidden: Bool {
        didSet { inner.isHidden = isHidden }
    }
}

@MainActor func row(_ views: [NSView], spacing: CGFloat = 8, alignment: NSLayoutConstraint.Attribute = .centerY) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = .horizontal
    stack.spacing = spacing
    stack.alignment = alignment
    stack.translatesAutoresizingMaskIntoConstraints = false
    return stack
}

@MainActor func spacer() -> NSView {
    let view = NSView()
    view.translatesAutoresizingMaskIntoConstraints = false
    view.setContentHuggingPriority(.init(1), for: .horizontal)
    view.setContentCompressionResistancePriority(.init(1), for: .horizontal)
    return view
}

@MainActor func animate(_ view: NSView?, _ duration: TimeInterval = 0.25, _ changes: () -> Void) {
    guard let view, !Pace.still, view.window?.isVisible == true else { return changes() }
    NSAnimationContext.runAnimationGroup { context in
        context.duration = duration
        context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        context.allowsImplicitAnimation = true
        changes()
        view.window?.contentView?.layoutSubtreeIfNeeded()
    }
}

final class Toggle: NSSwitch {
    private var work: (Bool) -> Void = { _ in }

    convenience init(_ work: @escaping (Bool) -> Void) {
        self.init(frame: .zero)
        self.work = work
        controlSize = .small
        target = self
        action = #selector(changed)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    var isOn: Bool {
        get { state == .on }
        set { if newValue != isOn { state = newValue ? .on : .off } }
    }

    @objc private func changed() { work(state == .on) }
}

final class Choice: NSPopUpButton {
    private var work: (Int) -> Void = { _ in }
    private var titles: [String] = []

    convenience init(_ titles: [String] = [], _ work: @escaping (Int) -> Void) {
        self.init(frame: .zero, pullsDown: false)
        self.work = work
        target = self
        action = #selector(changed)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.init(740), for: .horizontal)
        show(titles, picked: 0)
    }

    func show(_ next: [String], picked: Int?) {
        if next != titles {
            titles = next
            removeAllItems()
            addItems(withTitles: next)
        }
        if let picked, picked != indexOfSelectedItem, next.indices.contains(picked) { selectItem(at: picked) }
    }

    @objc private func changed() { work(indexOfSelectedItem) }
}

final class Field: NSTextField, NSTextFieldDelegate {
    private var work: (String) -> Void = { _ in }

    convenience init(_ hint: String, label: String, wraps: Bool = false, _ work: @escaping (String) -> Void) {
        self.init(frame: .zero)
        self.work = work
        placeholderString = hint
        isBezeled = true
        bezelStyle = .roundedBezel
        font = .systemFont(ofSize: 13)
        delegate = self
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.init(1), for: .horizontal)
        setAccessibilityLabel(label)
        if wraps {
            usesSingleLineMode = false
            cell?.wraps = true
            cell?.isScrollable = false
            maximumNumberOfLines = 5
            lineBreakMode = .byWordWrapping
        } else {
            usesSingleLineMode = true
            cell?.isScrollable = true
        }
    }

    func show(_ text: String) {
        if text != stringValue, currentEditor() == nil { stringValue = text }
    }

    func controlTextDidChange(_ notification: Notification) {
        invalidateIntrinsicContentSize()
        work(stringValue)
    }
}

final class Dot: NSView {
    init(_ size: CGFloat = 6) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = size / 2
        layer?.backgroundColor = Look.red.cgColor
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Changed")
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class FormRow: NSView {
    let title = NSTextField.text("", 13, wraps: true)
    let detail = NSTextField.text("", 11, color: .secondaryLabelColor, wraps: true)
    let warn = NSTextField.text("", 11, color: .systemOrange, wraps: true)
    let dot = Dot()
    private let line = NSBox()
    private let texts = Column(spacing: 2)
    private(set) var accessory: NSView?

    init(_ name: String, detail note: String? = nil, lead: NSView? = nil, _ accessory: NSView? = nil) {
        self.accessory = accessory
        super.init(frame: .zero)
        title.stringValue = name
        dot.isHidden = true
        warn.isHidden = true
        let heading = row([dot, title], spacing: 6)
        heading.setHuggingPriority(.init(1), for: .horizontal)
        texts.addArrangedSubview(heading)
        texts.addArrangedSubview(detail)
        texts.addArrangedSubview(warn)
        for label in [title, detail, warn] {
            label.setContentCompressionResistancePriority(.init(250), for: .horizontal)
            label.setContentHuggingPriority(.init(1), for: .horizontal)
        }
        texts.setHuggingPriority(.init(1), for: .horizontal)
        say(note)
        let all = row([lead, texts, accessory].compactMap { $0 }, spacing: 12)
        setUp(all, NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12))
    }

    init(custom view: NSView, insets: NSEdgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)) {
        super.init(frame: .zero)
        setUp(view, insets)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setUp(_ content: NSView, _ insets: NSEdgeInsets) {
        translatesAutoresizingMaskIntoConstraints = false
        pin(content, insets)
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 38),
            line.topAnchor.constraint(equalTo: topAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            line.heightAnchor.constraint(equalToConstant: 1),
        ])
    }

    var showsLine: Bool {
        get { !line.isHidden }
        set { line.isHidden = !newValue }
    }

    func say(_ note: String?, color: NSColor = .secondaryLabelColor) {
        detail.stringValue = note ?? ""
        detail.textColor = color
        detail.isHidden = note?.isEmpty != false
    }

    func warn(_ note: String?) {
        warn.stringValue = note ?? ""
        warn.isHidden = note?.isEmpty != false
    }

    var isEnabled: Bool = true {
        didSet {
            (accessory as? NSControl)?.isEnabled = isEnabled
            title.textColor = isEnabled ? .labelColor : .tertiaryLabelColor
        }
    }
}

final class Card: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.045) : NSColor.black.withAlphaComponent(0.03)).cgColor
        layer?.borderColor = (dark ? NSColor.white.withAlphaComponent(0.06) : NSColor.black.withAlphaComponent(0.06)).cgColor
    }
}

final class FormSection: NSView {
    private let head = NSTextField.text("", 13, .semibold)
    private let foot = NSTextField.text("", 12, color: .secondaryLabelColor, wraps: true)
    private let card = Card()
    private let list = Column()
    private let column = Column(spacing: 8)
    private var footHolder: NSView?

    var rows: [FormRow] {
        didSet {
            list.clear()
            rows.forEach { list.add($0) }
            tidy()
        }
    }

    convenience init(footer: String? = nil, _ rows: [FormRow]) { self.init(nil, footer: footer, rows) }

    init(_ header: String?, footer: String? = nil, _ rows: [FormRow]) {
        self.rows = rows
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        pin(column)
        if let header {
            head.stringValue = header
            column.add(head, inset: 10)
        }
        card.pin(list)
        column.add(card)
        foot.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        column.add(foot, inset: 10)
        footHolder = column.arrangedSubviews.last
        self.footer(footer)
        rows.forEach { list.add($0) }
        tidy()
    }

    required init?(coder: NSCoder) { fatalError() }

    func footer(_ text: String?) {
        foot.stringValue = text ?? ""
        footHolder?.isHidden = text?.isEmpty != false
    }

    func tidy() {
        var first = true
        for row in rows where !row.isHidden {
            row.showsLine = !first
            first = false
        }
        card.isHidden = first
    }

    func show(_ row: FormRow, _ shown: Bool, animated: Bool) {
        guard row.isHidden == shown else { return }
        let change = {
            row.isHidden = !shown
            self.tidy()
        }
        if animated { animate(self, 0.25, change) } else { change() }
    }
}

final class FormPage: NSScrollView {
    private let paper = Flipped()
    private let column = Column(spacing: 20)

    init(_ items: [NSView]) {
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        automaticallyAdjustsContentInsets = true
        paper.translatesAutoresizingMaskIntoConstraints = false
        documentView = paper
        paper.addSubview(column)
        items.forEach { column.add($0) }
        let wide = column.widthAnchor.constraint(equalTo: paper.widthAnchor, constant: -40)
        wide.priority = .init(900)
        NSLayoutConstraint.activate([
            paper.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            paper.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            paper.topAnchor.constraint(equalTo: contentView.topAnchor),
            column.topAnchor.constraint(equalTo: paper.topAnchor, constant: 6),
            column.bottomAnchor.constraint(equalTo: paper.bottomAnchor, constant: -20),
            column.centerXAnchor.constraint(equalTo: paper.centerXAnchor),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: 720),
            column.widthAnchor.constraint(lessThanOrEqualTo: paper.widthAnchor, constant: -40),
            wide,
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
