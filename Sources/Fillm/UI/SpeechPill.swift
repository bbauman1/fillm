import AppKit

final class SpeechPill: Press, NSPopoverDelegate {
    private let ring = ProgressRing()
    private let spinner = NSProgressIndicator()
    private let mark = Icon("checkmark.circle.fill", 13, color: .systemGreen)
    private let label = NSTextField.text("", 12, digits: true)
    private let retry = ActionButton.link("Retry", color: Look.red, size: 12) { SpeechStatus.retry() }
    private var popover: NSPopover?
    private var watch: Watch?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        spinner.style = .spinning
        spinner.controlSize = .mini
        spinner.translatesAutoresizingMaskIntoConstraints = false
        let slot = NSView()
        slot.translatesAutoresizingMaskIntoConstraints = false
        for view in [ring, spinner, mark] as [NSView] {
            slot.addSubview(view)
            view.centerXAnchor.constraint(equalTo: slot.centerXAnchor).isActive = true
            view.centerYAnchor.constraint(equalTo: slot.centerYAnchor).isActive = true
        }
        slot.widthAnchor.constraint(equalToConstant: 14).isActive = true
        slot.heightAnchor.constraint(equalToConstant: 14).isActive = true
        pin(row([slot, label, retry], spacing: 7), NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12))
        setAccessibilityHelp("Says more about the speech model")
        onPress = { [weak self] in self?.explain() }
        watch = Watch { [weak self] in self?.render() }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    override func restyle(animated: Bool) {
        layer?.fill(NSColor.labelColor.withAlphaComponent(down ? 0.12 : hover ? 0.08 : 0.05), animated: animated)
    }

    private func render() {
        guard let status = SpeechStatus.now else {
            isHidden = true
            return
        }
        isHidden = false
        label.stringValue = status.text
        setAccessibilityLabel(status.text)
        retry.isHidden = !status.canRetry
        var part: Double?, spins = false, symbol: String?
        switch status.kind {
        case .busy(let done?): part = done
        case .busy(nil): spins = true
        case .ready: symbol = "checkmark.circle.fill"
        case .problem: symbol = "pause.circle.fill"
        }
        ring.isHidden = part == nil
        if let part { ring.part = part }
        spinner.isHidden = !spins
        if spins { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        mark.isHidden = symbol == nil
        if let symbol {
            mark.show(symbol, 13)
            mark.contentTintColor = symbol.hasPrefix("check") ? .systemGreen : .secondaryLabelColor
        }
    }

    private func explain() {
        if let popover {
            popover.close()
            return
        }
        guard let status = SpeechStatus.now else { return }
        let next = NSPopover()
        next.behavior = .transient
        next.delegate = self
        next.contentViewController = Hold(SpeechExplanation(status: status))
        next.show(relativeTo: bounds, of: self, preferredEdge: .minY)
        popover = next
    }

    func popoverDidClose(_ notification: Notification) { popover = nil }
}

final class SpeechExplanation: NSView {
    private let column = Column(spacing: 8)
    private let detail: String?
    private var watch: Watch?

    init(status: SpeechStatus) {
        detail = status.detail
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        pin(column, NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14))
        column.widthAnchor.constraint(equalToConstant: 280).isActive = true
        watch = Watch { [weak self] in self?.render() }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func render() {
        let cohere = CohereModel.shared, apple = SpeechModel.shared
        var lines: [(String, NSFont.Weight, NSColor)] = []
        if let detail { lines.append((detail, .bold, .labelColor)) }
        if cohere.state != .off {
            lines.append(("Fillm downloads its speech model once (\(CohereModel.size)). It turns your voice into text on this Mac, in 14 languages. Your recordings never leave it.", .regular, .labelColor))
            if cohere.state != .ready {
                let until = cohere.isOnItsWay ? "You can go on and record. What you say is kept, and becomes text once it's ready."
                    : apple.state == .ready ? "Until then, Fillm uses the speech model of your Mac." : "Until then, recordings have pictures and marks, but no transcript."
                lines.append((until, .regular, .secondaryLabelColor))
            }
        } else if detail == nil {
            lines.append(("Apple's speech model turns your voice into text on this Mac. Your recordings never leave it.", .regular, .labelColor))
        }
        column.clear()
        for (text, weight, color) in lines {
            let label = NSTextField.text(text, 12, weight, color: color, wraps: true)
            label.setContentCompressionResistancePriority(.init(250), for: .horizontal)
            label.preferredMaxLayoutWidth = 280
            column.add(label)
        }
    }
}
