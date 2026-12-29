import AppKit
import AVFoundation
import QuartzCore
import Symbols

final class Dots: NSView {
    private let dots: [CALayer]
    var step = 0 {
        didSet {
            guard step != oldValue else { return }
            setAccessibilityLabel("Step \(step + 1) of \(dots.count)")
            paint(animated: true)
        }
    }

    init(count: Int) {
        dots = (0..<count).map { _ in CALayer() }
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        for (i, dot) in dots.enumerated() {
            dot.frame = CGRect(x: CGFloat(i) * 13, y: 0, width: 6, height: 6)
            dot.cornerRadius = 3
            layer?.addSublayer(dot)
        }
        widthAnchor.constraint(equalToConstant: CGFloat(count) * 13 - 7).isActive = true
        heightAnchor.constraint(equalToConstant: 6).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Step 1 of \(count)")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { paint(animated: false) }

    private func paint(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated || Pace.still)
        CATransaction.setAnimationDuration(0.25)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for (i, dot) in dots.enumerated() { dot.backgroundColor = NSColor.labelColor.withAlphaComponent(i == step ? 1 : 0.18).cgColor }
        }
        CATransaction.commit()
    }
}

final class SoftBox: NSView {
    init(radius: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor }
}

final class GuideSteps: NSView {
    private let model: SetupModel
    private let column = Column(spacing: 10)
    private var lines: [(step: SetupModel.Guide, icon: Icon, label: NSTextField, line: NSStackView)] = []
    private var done: [SetupModel.Guide: Bool] = [:]
    private var watch: Watch?
    private var ready = false
    var onFit: () -> Void = {}

    init(model: SetupModel, width: CGFloat) {
        self.model = model
        super.init(frame: .zero)
        pin(column)
        for step in [SetupModel.Guide.start, .draw, .stop] {
            let icon = Icon("circle", 13, color: .tertiaryLabelColor)
            let label = NSTextField.text("", 13, wraps: true)
            label.preferredMaxLayoutWidth = width - 26
            label.setContentCompressionResistancePriority(.init(250), for: .horizontal)
            let line = row([icon, label], spacing: 9, alignment: .firstBaseline)
            line.setAccessibilityElement(true)
            line.setAccessibilityRole(.staticText)
            column.addArrangedSubview(line)
            lines.append((step, icon, label, line))
        }
        watch = Watch { [weak self] in self?.render() }
        ready = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private func render() {
        let shortcuts = Shortcuts.shared, guide = model.guide
        let texts: [SetupModel.Guide: String] = [
            .start: "\(shortcuts.press(.record) ?? "Choose Start Recording in Fillm's menu") to start your first recording",
            .draw: "\(shortcuts.howToDraw.capitalizedFirst) to draw on your screen",
            .stop: shortcuts.press(.record).map { "\($0) again to stop" } ?? "Choose Stop Recording in Fillm's menu",
        ]
        var reveals: [NSView] = []
        for item in lines {
            let isDone = item.step.rawValue < guide.rawValue, shown = item.step.rawValue <= guide.rawValue
            item.label.stringValue = texts[item.step] ?? ""
            item.label.font = .systemFont(ofSize: 13, weight: isDone ? .regular : .semibold)
            item.label.textColor = isDone ? .secondaryLabelColor : .labelColor
            if done[item.step] != isDone {
                let image = NSImage.symbol(isDone ? "checkmark.circle.fill" : "circle", 13)
                if ready, done[item.step] != nil, !Pace.still, window?.isVisible == true {
                    item.icon.setSymbolImage(image, contentTransition: .replace)
                } else {
                    item.icon.image = image
                }
                item.icon.contentTintColor = isDone ? .systemGreen : .tertiaryLabelColor
                done[item.step] = isDone
            }
            item.line.setAccessibilityLabel("\(isDone ? "Done" : "To do"): \(texts[item.step] ?? "")")
            if item.line.isHidden == shown {
                item.line.isHidden = !shown
                if shown { reveals.append(item.line) }
            }
        }
        if ready {
            for line in reveals {
                line.alphaValue = 0
                line.fade(to: 1, 0.3, delay: 0.1)
            }
        }
        onFit()
    }
}

final class CornerGuide: Flipped {
    private let pane = Pane(radius: 20)
    private let steps: GuideSteps
    private var fitted = CGRect.zero

    init(model: SetupModel) {
        steps = GuideSteps(model: model, width: 368)
        super.init(frame: .zero)
        addSubview(pane)
        steps.translatesAutoresizingMaskIntoConstraints = true
        pane.stage.addSubview(steps)
        steps.onFit = { [weak self] in self?.fit(animated: true) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        fit(animated: false)
    }

    private func fit(animated: Bool) {
        guard bounds.width > 0 else { return }
        let inner = steps.fittingSize, size = CGSize(width: min(inner.width, 368), height: inner.height)
        let rect = CGRect(x: bounds.width - Look.margin - size.width - 32, y: Look.margin, width: size.width + 32, height: size.height + 28)
        steps.frame = CGRect(origin: CGPoint(x: 16, y: 14), size: size)
        guard rect != fitted else { return }
        let moves = animated && fitted != .zero && !Pace.still && window?.isVisible == true
        fitted = rect
        if moves {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                context.allowsImplicitAnimation = true
                pane.frame = rect
                pane.layoutSubtreeIfNeeded()
            }
        } else {
            pane.frame = rect
        }
    }
}

final class SetupView: NSView {
    let model: SetupModel
    private let stage = NSView()
    private let pill = SpeechPill()
    private let pillBox = NSView()
    private let dots = Dots(count: SetupStep.allCases.count)
    private let slot = Slot()
    private var back: ActionButton!
    private var primary: ActionButton!
    private var skip: ActionButton!
    private var page: NSView?
    private var center: NSLayoutConstraint?
    private var body: NSTextField?
    private var shownStep: SetupStep?
    private var shownKey = ""
    private var watch: Watch?
    private var ready = false

    private var shortcuts: Shortcuts { .shared }
    private var p: Permissions { model.permissions }

    init(model: SetupModel) {
        self.model = model
        super.init(frame: NSRect(x: 0, y: 0, width: 500, height: 560))
        let frost = NSVisualEffectView()
        frost.material = .underWindowBackground
        frost.blendingMode = .behindWindow
        frost.state = .active
        pin(frost)
        back = .glass("Back") { [model] in model.back() }
        primary = .glass("Continue", tint: Look.red) { [slot] in slot.run() }
        primary.keyEquivalent = "\r"
        skip = .link("Skip", color: .secondaryLabelColor) { [model] in model.next() }
        let bar = NSView()
        for view in [stage, pillBox, bar] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        pillBox.pin(pill)
        for view in [back!, primary!, skip!, dots] as [NSView] { bar.addSubview(view) }
        let below = stage.bottomAnchor.constraint(equalTo: pillBox.topAnchor, constant: -8)
        below.priority = .init(900)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 500),
            heightAnchor.constraint(equalToConstant: 560),
            stage.topAnchor.constraint(equalTo: topAnchor, constant: 48),
            stage.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            stage.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            below,
            pillBox.centerXAnchor.constraint(equalTo: centerXAnchor),
            pillBox.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -16),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24),
            bar.heightAnchor.constraint(equalToConstant: 36),
            back.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            back.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            primary.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            primary.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            primary.widthAnchor.constraint(greaterThanOrEqualToConstant: 104),
            skip.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -6),
            skip.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            dots.centerXAnchor.constraint(equalTo: bar.centerXAnchor),
            dots.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
        ])
        watch = Watch { [weak self] in self?.render() }
        ready = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private var isDone: Bool { model.step == .record && model.guide == .done }
    private var usesLoneKey: Bool { shortcuts.set[.voiceNote]?.isLone == true }
    private var days: String { Settings.shared.keepDays == 1 ? "1 day" : "\(Settings.shared.keepDays) days" }

    private func render() {
        let step = model.step, done = isDone, key = signature(step)
        if step != shownStep || key != shownKey {
            let direction: CGFloat = shownStep.map { step.rawValue > $0.rawValue ? 1 : step.rawValue < $0.rawValue ? -1 : 0 } ?? 0
            body = nil
            swap(build(step), direction, animated: ready && shownStep != nil)
            (shownStep, shownKey) = (step, key)
        }
        if done { body?.stringValue = doneText }
        pillBox.isHidden = done
        dots.step = step.rawValue
        let hasBack = step != .welcome
        if back.isHidden == hasBack {
            back.isHidden = !hasBack
            if ready, hasBack {
                back.alphaValue = 0
                back.fade(to: 1, 0.25)
            }
        }
        if let (title, run) = next() {
            primary.rename(title)
            slot.run = run
            primary.isHidden = false
            skip.isHidden = true
        } else {
            primary.isHidden = true
            skip.isHidden = false
        }
    }

    private func signature(_ step: SetupStep) -> String {
        switch step {
        case .welcome: "\(shortcuts.how(.record))|\(shortcuts.howToDraw)|\(shortcuts.howToStartNote ?? "")"
        case .privacy: days
        case .permissions: "\(p)|\(model.askedForScreen)|\(model.needsRestart)|\(model.showsListHint)|\(shortcuts.set[.voiceNote]?.label ?? "")|\(usesLoneKey)"
        case .record: isDone ? "done" : "guide"
        }
    }

    private func next() -> (String, () -> Void)? {
        let model = model
        switch model.step {
        case .welcome, .privacy: return ("Continue", { model.next() })
        case .permissions:
            if p.microphone != .authorized {
                return (p.microphone == .notDetermined ? "Allow Microphone" : "Open System Settings", { model.turnOn(.microphone) })
            } else if !p.screen, model.needsRestart {
                return ("Restart Fillm", { SetupModel.reopen() })
            } else if !p.screen {
                return (model.askedForScreen ? "Open System Settings" : "Allow Screen Recording", { model.turnOn(.screen) })
            } else if !p.accessibility {
                return ("Open System Settings", { model.turnOn(.accessibility) })
            }
            return ("Continue", { model.next() })
        case .record: return isDone ? ("Done", { model.next() }) : nil
        }
    }

    private func swap(_ next: NSView, _ direction: CGFloat, animated: Bool) {
        let old = page, oldCenter = center
        next.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(next)
        let middle = next.centerXAnchor.constraint(equalTo: stage.centerXAnchor)
        NSLayoutConstraint.activate([
            middle,
            next.topAnchor.constraint(equalTo: stage.topAnchor),
            next.widthAnchor.constraint(equalTo: stage.widthAnchor),
        ])
        (page, center) = (next, middle)
        guard animated, !Pace.still, window?.isVisible == true else {
            old?.removeFromSuperview()
            return
        }
        let shift = 28 * direction
        middle.constant = shift
        next.alphaValue = 0
        layoutSubtreeIfNeeded()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = direction == 0 ? 0.2 : 0.32
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            context.allowsImplicitAnimation = true
            oldCenter?.constant = -shift
            middle.constant = 0
            old?.animator().alphaValue = 0
            next.animator().alphaValue = 1
            layoutSubtreeIfNeeded()
        } completionHandler: {
            MainActor.assumeIsolated { old?.removeFromSuperview() }
        }
    }

    private func build(_ step: SetupStep) -> NSView {
        let model = model
        switch step {
        case .welcome:
            return sheet(nil, "Show your agent what to change", nil, [points([
                point("record.circle", "Record while you talk", "\(shortcuts.how(.record).capitalizedFirst) to start, and again to stop."),
                point("pencil.tip.crop.circle", "Draw on the screen", "\(shortcuts.howToDraw.capitalizedFirst) to draw."),
                point("text.bubble", "It lands in your agent's chat", "As an editable prompt with pictures of what you pointed at."),
                point("waveform", "Or just say it", "\((shortcuts.howToStartNote ?? "pick Start Voice Note in the menu").capitalizedFirst), talk, and your words are typed for you."),
            ])])
        case .privacy:
            return sheet("laptopcomputer", "Everything stays on your Mac", nil, [points([
                point("icloud.slash", "Your recordings are never uploaded"),
                point("waveform", "Transcription happens in real time on your Mac"),
                point("trash", "Automatically deleted after \(days)"),
            ])])
        case .permissions:
            let box = SoftBox(radius: 16), list = Column()
            box.pin(list)
            list.add(permission("mic", "Microphone", microphoneText, on: p.microphone == .authorized, warns: p.microphoneIsOff || (p.microphone == .authorized && !p.hasMicrophone),
                                ActionButton(p.microphone == .notDetermined ? "Allow…" : "Open Settings") { model.turnOn(.microphone) }))
            list.add(divider())
            list.add(permission("rectangle.dashed.badge.record", "Screen Recording", screenText, on: p.screen, help: model.showsListHint && !model.needsRestart && !p.screen,
                                model.needsRestart ? ActionButton("Restart Fillm") { SetupModel.reopen() }
                                    : ActionButton(model.askedForScreen ? "Open Settings" : "Allow…") { model.turnOn(.screen) }))
            list.add(divider())
            list.add(permission("command", usesLoneKey ? "Shortcuts and pasting" : "Paste for you", pasteText, on: p.accessibility,
                                ActionButton("Open Settings") { model.turnOn(.accessibility) }))
            var more: [NSView] = [box]
            if p.screen, p.microphone == .authorized, !p.accessibility {
                more.append(ActionButton.link("Skip, and \(usesLoneKey ? "use \(Shortcuts.Action.voiceNote.combination.label) and ⌘V" : "press ⌘V") instead", color: Look.red) { model.next() })
            }
            if p.screen, p.microphoneIsOff { more.append(ActionButton("Continue Without Voice") { model.next() }) }
            let made = sheet("hand.raised.fill", "Let it see and hear", "Everything stays on your Mac.", more, color: .systemBlue)
            box.widthAnchor.constraint(equalTo: made.widthAnchor).isActive = true
            return made
        case .record:
            if isDone { return sheet("checkmark.circle.fill", "Done", doneText, [], color: .systemGreen) }
            return sheet("record.circle", "Make your first recording", "Say what you'd change about something on your screen.", [GuideSteps(model: model, width: 420)])
        }
    }

    private var doneText: String {
        if model.isCopied { return "It's on your clipboard. Paste it into your agent's chat." }
        switch CohereModel.shared.state {
        case .downloading(let part, _): return "Your words will be added as soon as\nthe speech model finishes (\(Int(part * 100))%)."
        case .preparing: return "Your words will be added as soon as the speech model is ready."
        case .off, .ready, .failed: return "It's almost on your clipboard."
        }
    }

    private var microphoneText: String {
        if p.microphone == .restricted { return "It isn't allowed on this Mac. Ask whoever manages it." }
        if p.microphone == .denied { return "It's turned off for Fillm in System Settings." }
        if p.microphone == .authorized, !p.hasMicrophone { return "No microphone found. Plug one in." }
        return "So your agent knows what you said."
    }

    private var pasteText: String {
        let what = shortcuts.set[.voiceNote].map { $0.isLone ? "Lets \($0.label) work, and pastes for you." : "" } ?? ""
        return "Recommended. \(what.isEmpty ? "Or press ⌘V yourself." : what) macOS calls this \(pasteName)."
    }

    private var pasteName: String {
        if #available(macOS 27, *) { "Device Control and Data Access" } else { "Accessibility" }
    }

    private var screenText: String {
        if model.needsRestart { return "It's on. Fillm has to restart to use it." }
        return model.askedForScreen && !p.screen ? "Turn on Fillm in System Settings." : "So your agent can see what you see."
    }

    private func sheet(_ symbol: String?, _ title: String, _ text: String?, _ more: [NSView], color: NSColor = Look.red) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        let picture = NSImageView()
        picture.translatesAutoresizingMaskIntoConstraints = false
        picture.setAccessibilityElement(false)
        if let symbol {
            let tint: NSImage.SymbolConfiguration = Look.fills[symbol] != nil ? .init(paletteColors: [.white, color]) : .init(hierarchicalColor: color)
            let look = NSImage.SymbolConfiguration(pointSize: 46, weight: .medium).applying(tint)
            picture.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(look)
            picture.heightAnchor.constraint(equalToConstant: 64).isActive = true
        } else {
            picture.image = NSApp.applicationIconImage
            picture.imageScaling = .scaleProportionallyUpOrDown
            picture.widthAnchor.constraint(equalToConstant: 96).isActive = true
            picture.heightAnchor.constraint(equalToConstant: 96).isActive = true
        }
        stack.addArrangedSubview(picture)
        let heading = NSTextField.text(title, 22, .bold, wraps: true)
        heading.alignment = .center
        heading.preferredMaxLayoutWidth = 440
        stack.addArrangedSubview(heading)
        var last: NSView = heading
        if let text {
            let label = NSTextField.text(text, 13, color: .secondaryLabelColor, wraps: true)
            label.alignment = .center
            label.preferredMaxLayoutWidth = 400
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 400).isActive = true
            stack.addArrangedSubview(label)
            body = label
            last = label
        }
        if !more.isEmpty {
            let extra = NSStackView(views: more)
            extra.orientation = .vertical
            extra.alignment = .centerX
            extra.spacing = 14
            stack.addArrangedSubview(extra)
            stack.setCustomSpacing(22, after: last)
            extra.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    private func points(_ items: [NSView]) -> NSView {
        let stack = NSStackView(views: items)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        return stack
    }

    private func point(_ symbol: String, _ title: String, _ text: String? = nil) -> NSView {
        let icon = Icon(symbol, 22, color: Look.red), slot = NSView()
        slot.translatesAutoresizingMaskIntoConstraints = false
        slot.addSubview(icon)
        NSLayoutConstraint.activate([
            slot.widthAnchor.constraint(equalToConstant: 34),
            slot.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            icon.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
        ])
        let texts = NSStackView(views: [NSTextField.text(title, 13, .bold)])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        if let text {
            let label = NSTextField.text(text, 13, color: .secondaryLabelColor, wraps: true)
            label.preferredMaxLayoutWidth = 390
            label.setContentCompressionResistancePriority(.init(250), for: .horizontal)
            texts.addArrangedSubview(label)
        }
        let line = row([slot, texts], spacing: 14)
        line.setAccessibilityElement(true)
        line.setAccessibilityRole(.staticText)
        line.setAccessibilityLabel([title, text].compactMap { $0 }.joined(separator: ". "))
        return line
    }

    private func divider() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        return Inset(line, NSEdgeInsets(top: 0, left: 54, bottom: 0, right: 0))
    }

    private func permission(_ symbol: String, _ title: String, _ text: String, on: Bool, warns: Bool = false, help: Bool = false, _ action: NSView) -> NSView {
        let icon = Icon(symbol, 18, color: .secondaryLabelColor), slot = NSView()
        slot.translatesAutoresizingMaskIntoConstraints = false
        slot.addSubview(icon)
        NSLayoutConstraint.activate([
            slot.widthAnchor.constraint(equalToConstant: 28),
            slot.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
            icon.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
        ])
        func note(_ string: String, _ color: NSColor) -> NSTextField {
            let label = NSTextField.text(string, 12, color: color, wraps: true)
            label.preferredMaxLayoutWidth = 250
            label.setContentCompressionResistancePriority(.init(250), for: .horizontal)
            label.setContentHuggingPriority(.init(1), for: .horizontal)
            return label
        }
        let texts = NSStackView(views: [NSTextField.text(title, 13, .bold), note(text, warns ? .systemOrange : .secondaryLabelColor)])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        texts.setHuggingPriority(.init(1), for: .horizontal)
        if help {
            texts.addArrangedSubview(note("Not in the list? Click + there and choose Fillm.", .secondaryLabelColor))
            texts.addArrangedSubview(ActionButton.link("Show Fillm in Finder", color: Look.red, size: 12) { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) })
        }
        let line = row([slot, texts, on ? StatusLabel(on: true) : action], spacing: 12)
        return Inset(line, NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
    }
}
