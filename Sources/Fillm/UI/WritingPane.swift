import AppKit
import QuartzCore
import Symbols
import UniformTypeIdentifiers

final class Bubble: NSView {
    private let gradient = CAGradientLayer()
    private let outline = CAShapeLayer()
    private let tail: CGFloat = 4
    let label = NSTextField.text("", 13, color: .white, wraps: true)

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        gradient.colors = [NSColor(srgbRed: 0.16, green: 0.58, blue: 1, alpha: 1).cgColor, NSColor(srgbRed: 0, green: 0.48, blue: 1, alpha: 1).cgColor]
        gradient.startPoint = CGPoint(x: 0.5, y: 1)
        gradient.endPoint = CGPoint(x: 0.5, y: 0)
        gradient.mask = outline
        layer?.addSublayer(gradient)
        label.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        pin(label, NSEdgeInsets(top: 7, left: 12, bottom: 7, right: 12 + tail))
        setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        let w = bounds.width, h = bounds.height, r = min(17, h / 2), k = r * 0.4476, edge = w - tail
        let path = CGMutablePath()
        path.move(to: CGPoint(x: edge - 18, y: 0))
        path.addLine(to: CGPoint(x: r, y: 0))
        path.addCurve(to: CGPoint(x: 0, y: r), control1: CGPoint(x: k, y: 0), control2: CGPoint(x: 0, y: k))
        path.addLine(to: CGPoint(x: 0, y: h - r))
        path.addCurve(to: CGPoint(x: r, y: h), control1: CGPoint(x: 0, y: h - k), control2: CGPoint(x: k, y: h))
        path.addLine(to: CGPoint(x: edge - r, y: h))
        path.addCurve(to: CGPoint(x: edge, y: h - r), control1: CGPoint(x: edge - k, y: h), control2: CGPoint(x: edge, y: h - k))
        path.addLine(to: CGPoint(x: edge, y: 11))
        path.addCurve(to: CGPoint(x: w, y: 0), control1: CGPoint(x: edge, y: 1), control2: CGPoint(x: w, y: 0))
        path.addCurve(to: CGPoint(x: edge - 7.04, y: 4.04), control1: CGPoint(x: edge - 0.07, y: -0.43), control2: CGPoint(x: edge - 4.16, y: 1.06))
        path.addCurve(to: CGPoint(x: edge - 18, y: 0), control1: CGPoint(x: edge - 12, y: 0), control2: CGPoint(x: edge - 15, y: 0))
        path.closeSubpath()
        outline.frame = bounds
        outline.path = path
        CATransaction.commit()
    }
}

final class StylePreview: NSView {
    private let bubble = Bubble()
    private let spark = Icon("sparkles", 13, .semibold, color: Look.spark)
    private var style: WritingStyle?
    private var rewritten: [WritingStyle: String] = [:]
    private var task: Task<Void, Never>?
    private let live: Bool

    init(live: Bool = true) {
        self.live = live
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let wave = Icon("waveform", 12, color: .secondaryLabelColor)
        wave.setAccessibilityElement(true)
        wave.setAccessibilityLabel("You say")
        let heard = NSTextField.text(WritingStyle.sample, 12, color: .secondaryLabelColor, wraps: true)
        heard.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        spark.isHidden = true
        spark.setAccessibilityLabel("Rewriting")
        let said = row([wave, heard], spacing: 8, alignment: .firstBaseline)
        let written = row([spacer(), spark, bubble], spacing: 6, alignment: .bottom)
        let column = Column(spacing: 10)
        column.add(said)
        column.add(written)
        pin(column, NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0))
        bubble.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.78).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { task?.cancel() }
    }

    func show(_ next: WritingStyle, animated: Bool) {
        guard next != style else { return }
        style = next
        task?.cancel()
        think(false)
        write(animated: animated)
        guard live, next.rewrite, Rewriter.isReady, rewritten[next] == nil else { return }
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }
            self?.think(true)
            let better = await Rewriter.rewrite(next.tidy(WritingStyle.sample), style: next)
            if Task.isCancelled { return }
            guard let self else { return }
            if let better { self.rewritten[next] = next.format(better) }
            self.think(false)
            self.write(animated: true)
        }
    }

    private func think(_ on: Bool) {
        guard spark.isHidden == on else { return }
        spark.isHidden = !on
        if on, !Pace.still { spark.addSymbolEffect(.variableColor.iterative, options: .repeating) } else { spark.removeAllSymbolEffects() }
    }

    private func write(animated: Bool) {
        guard let style else { return }
        let text = (style.rewrite ? rewritten[style] : nil) ?? style.apply(to: WritingStyle.sample)
        guard text != bubble.label.stringValue || text.isEmpty else { return }
        bubble.setAccessibilityLabel("Fillm writes: \(text)")
        if animated, !Pace.still, window?.isVisible == true {
            bubble.layer?.add(CATransition.fade(0.3), forKey: "text")
            animate(self, 0.3) { self.bubble.label.stringValue = text }
        } else {
            bubble.label.stringValue = text
        }
    }
}

final class Slide: NSSlider {
    private var work: (Int) -> Void = { _ in }

    convenience init(stops: Int, label: String, _ work: @escaping (Int) -> Void) {
        self.init(value: 0, minValue: 0, maxValue: Double(stops - 1), target: nil, action: nil)
        self.work = work
        numberOfTickMarks = stops
        allowsTickMarkValuesOnly = true
        isContinuous = true
        target = self
        action = #selector(changed)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityLabel(label)
    }

    @objc private func changed() { work(integerValue) }
}

final class Ticks: Flipped {
    let labels: [NSTextField]

    init(_ titles: [String]) {
        labels = titles.map { NSTextField.text($0, 10) }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        for label in labels {
            label.translatesAutoresizingMaskIntoConstraints = true
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        heightAnchor.constraint(equalToConstant: 14).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let inset: CGFloat = 10, step = (bounds.width - 2 * inset) / CGFloat(max(1, labels.count - 1))
        for (i, label) in labels.enumerated() {
            let size = label.fit
            let x = min(max(0, inset + CGFloat(i) * step - size.width / 2), bounds.width - size.width)
            label.put(CGRect(x: x.rounded(), y: 0, width: size.width, height: size.height))
        }
    }
}

extension ActionButton {
    static func symbol(_ name: String, label: String, color: NSColor = .secondaryLabelColor, _ work: @escaping () -> Void) -> ActionButton {
        let button = ActionButton("", work)
        button.isBordered = false
        button.image = .symbol(name, 13)
        button.imagePosition = .imageOnly
        button.contentTintColor = color
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }
}

final class Check: NSButton {
    private var work: (Bool) -> Void = { _ in }

    convenience init(_ title: String, _ work: @escaping (Bool) -> Void) {
        self.init(checkboxWithTitle: title, target: nil, action: nil)
        self.work = work
        target = self
        action = #selector(changed)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
    }

    @objc private func changed() { work(state == .on) }
}

extension SettingsPaneView {
    private final class Words {
        var ids: [UUID] = []
        var fields: [(heard: Field, written: Field)] = []
    }

    private final class Apps {
        var ids: [String] = []
        var controls: [(formality: Choice, paragraphs: Check)] = []
    }

    private func appStyles() -> FormSection {
        let model = model, apps = Apps()
        let add = ActionButton.link("Add an App…") {
            let panel = NSOpenPanel()
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
            panel.allowedContentTypes = [.application]
            panel.allowsMultipleSelection = false
            panel.prompt = "Add"
            guard panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url)?.bundleIdentifier,
                  !model.values.style.apps.contains(where: { $0.bundle == bundle }) else { return }
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            model.values.style.apps.append(.init(bundle: bundle, name: name, formality: model.values.style.formality, paragraphs: model.values.style.paragraphs))
        }
        add.image = .symbol("plus", 11, .semibold)
        add.imagePosition = .imageLeading
        let adding = FormRow(custom: row([add, spacer()]))
        let section = FormSection("In these apps", footer: "A voice note that's pasted into one of these is written its own way. Everywhere else, it's written as set above.", [adding])
        updates.append { animated in
            let list = model.values.style.apps
            if list.map(\.id) != apps.ids {
                apps.ids = list.map(\.id)
                apps.controls = []
                let lines: [FormRow] = list.map { item in
                    let id = item.id
                    @MainActor func change(_ edit: (inout WritingStyle.AppStyle) -> Void) {
                        if let i = model.values.style.apps.firstIndex(where: { $0.id == id }) { edit(&model.values.style.apps[i]) }
                    }
                    let picture = NSImageView()
                    picture.translatesAutoresizingMaskIntoConstraints = false
                    picture.image = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? .symbol("app.dashed", 16)
                    picture.setAccessibilityElement(false)
                    NSLayoutConstraint.activate([picture.widthAnchor.constraint(equalToConstant: 20), picture.heightAnchor.constraint(equalToConstant: 20)])
                    let formality = Choice(Formality.allCases.map(\.title)) { picked in change { $0.formality = Formality(rawValue: picked) ?? .natural } }
                    formality.setAccessibilityLabel("Formality in \(item.name)")
                    let paragraphs = Check("Paragraphs") { on in change { $0.paragraphs = on } }
                    let remove = ActionButton.symbol("minus.circle.fill", label: "Remove \(item.name)") { model.values.style.apps.removeAll { $0.id == id } }
                    apps.controls.append((formality, paragraphs))
                    return FormRow(custom: row([picture, NSTextField.text(item.name), spacer(), paragraphs, formality, remove]), insets: NSEdgeInsets(top: 7, left: 12, bottom: 7, right: 12))
                }
                let change = { section.rows = lines + [adding] }
                if animated { animate(section, 0.25, change) } else { change() }
            }
            for (controls, item) in zip(apps.controls, list) {
                controls.formality.show(Formality.allCases.map(\.title), picked: item.formality.rawValue)
                controls.paragraphs.state = item.paragraphs ? .on : .off
            }
        }
        return section
    }

    func writing() -> [NSView] {
        let model = model
        let preview = StylePreview()
        updates.append { animated in preview.show(model.values.style, animated: animated) }

        let value = NSTextField.text("", 13, color: .secondaryLabelColor)
        value.wantsLayer = true
        let reset = ActionButton.link("Reset") { model.values.style.marks = model.values.style.formality.marks }
        let slider = Slide(stops: Formality.allCases.count, label: "Formality") { stop in
            let formality = Formality(rawValue: stop) ?? .natural
            model.values.style.formality = formality
            model.values.style.marks = formality.marks
        }
        let ticks = Ticks(Formality.allCases.map(\.title))
        let names = ticks.labels
        let hint = NSTextField.text("", 12, color: .secondaryLabelColor, wraps: true)
        hint.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        let block = Column(spacing: 8)
        block.add(row([NSTextField.text("Formality"), spacer(), value, reset]))
        block.add(slider)
        block.add(ticks)
        block.add(hint)
        updates.append { animated in
            let style = model.values.style
            value.show(style.isCustom ? "Custom" : style.formality.title, fading: animated)
            if reset.isHidden == style.isCustom {
                if animated { animate(block, 0.25) { reset.isHidden = !style.isCustom } } else { reset.isHidden = !style.isCustom }
            }
            if slider.integerValue != style.formality.rawValue { slider.integerValue = style.formality.rawValue }
            slider.setAccessibilityValueDescription(style.formality.title)
            for (i, name) in names.enumerated() {
                name.font = .systemFont(ofSize: 10, weight: i == style.formality.rawValue ? .semibold : .regular)
                name.textColor = i == style.formality.rawValue ? .labelColor : .secondaryLabelColor
            }
            ticks.needsLayout = true
            hint.stringValue = "\(style.formality.title): \(style.formality.hint)."
        }

        func mark(_ title: String, _ text: String, _ key: WritableKeyPath<WritingStyle.Marks, Bool>) -> FormRow {
            let control = Toggle { model.values.style.marks[keyPath: key] = $0 }
            let line = FormRow(title, detail: text, control)
            updates.append { animated in
                let style = model.values.style
                control.isOn = style.marks[keyPath: key]
                let changed = style.marks[keyPath: key] != style.formality.marks[keyPath: key]
                guard line.dot.isHidden == changed else { return }
                if animated { animate(line, 0.2) { line.dot.isHidden = !changed } } else { line.dot.isHidden = !changed }
            }
            return line
        }
        let rules = FormSection(footer: "This is how your voice notes are written. The rules above know English; other languages keep their words and only get the capitals and the full stop.", [
            FormRow(custom: preview),
            FormRow(custom: block),
            mark("Auto-capitalize", "Starts of sentences and names", \.capitals),
            mark("Capitalize I", "i'm and i'll become I'm and I'll", \.capitalI),
            mark("End with a full stop", "Question and exclamation marks always stay", \.period),
            mark("Use apostrophes", "don't, not dont", \.apostrophes),
            FormRow("Leave out filler words", detail: "um, uh, and words you said twice", toggle(\.style.fillers)),
        ])

        let rewrite = FormRow("Rewrite with Apple Intelligence",
                              detail: Rewriter.whyNot ?? "On this Mac, in a second or two. It smooths what you said to match the formality. If it strays from your words, you get the rules above instead.",
                              lead: Icon("sparkles", 14, .medium, color: Look.spark), toggle(\.style.rewrite))
        let instructions = Field("British spelling. No emoji.", label: "Your instructions", wraps: true) { model.values.style.instructions = $0 }
        let asked = FormRow(custom: row([NSTextField.text("Your instructions"), instructions], spacing: 12, alignment: .firstBaseline))
        let smart = FormSection([rewrite, asked])
        updates.append { animated in
            let style = model.values.style
            rewrite.isEnabled = Rewriter.isReady || style.rewrite
            instructions.show(style.instructions)
            let on = style.rewrite && Rewriter.isReady
            let change = { smart.footer(on ? "Every rewrite follows your instructions. Nothing leaves your Mac." : nil) }
            if animated, asked.isHidden == on { animate(smart, 0.25, change) } else { change() }
            smart.show(asked, on, animated: animated)
        }

        let words = Words()
        let add = ActionButton.link("Add a Word") { model.values.style.replacements.append(.init()) }
        add.image = .symbol("plus", 11, .semibold)
        add.imagePosition = .imageLeading
        let adding = FormRow(custom: row([add, spacer()]))
        let swaps = FormSection("Replacements", footer: "For names and words that keep coming out wrong. Leave the right side empty to drop a word.", [adding])
        updates.append { animated in
            let list = model.values.style.replacements
            if list.map(\.id) != words.ids {
                let grew = animated && list.count == words.ids.count + 1
                words.ids = list.map(\.id)
                words.fields = []
                let lines: [FormRow] = list.map { item in
                    let id = item.id
                    @MainActor func change(_ edit: (inout WritingStyle.Replacement) -> Void) {
                        if let i = model.values.style.replacements.firstIndex(where: { $0.id == id }) { edit(&model.values.style.replacements[i]) }
                    }
                    let heard = Field("clawed code", label: "Heard") { text in change { $0.heard = text } }
                    let written = Field("Claude Code", label: "Written") { text in change { $0.written = text } }
                    let arrow = Icon("arrow.right", 11, color: .tertiaryLabelColor)
                    arrow.setAccessibilityElement(true)
                    arrow.setAccessibilityLabel("becomes")
                    let remove = ActionButton.symbol("minus.circle.fill", label: "Remove") { model.values.style.replacements.removeAll { $0.id == id } }
                    let line = FormRow(custom: row([heard, arrow, written, remove]), insets: NSEdgeInsets(top: 7, left: 12, bottom: 7, right: 12))
                    heard.widthAnchor.constraint(equalTo: written.widthAnchor).isActive = true
                    words.fields.append((heard, written))
                    return line
                }
                let change = { swaps.rows = lines + [adding] }
                if animated { animate(swaps, 0.25, change) } else { change() }
                if grew, let last = words.fields.last { last.heard.window?.makeFirstResponder(last.heard) }
            }
            for (fields, item) in zip(words.fields, list) {
                fields.heard.show(item.heard)
                fields.written.show(item.written)
            }
        }

        let tidy = FormSection([FormRow("Tidy recordings too", detail: "What you say in a screen recording loses its filler words and gets your replacements. Nothing else changes there.", toggle(\.style.recordings))])
        let shape = FormSection([FormRow("Paragraphs and lists", detail: "Say “new paragraph” or “new line”. With the rewrite on, a long note is also split up by itself. Never in a terminal, where a line break can run a command.",
                                         toggle(\.style.paragraphs))])
        return [rules, smart, shape, appStyles(), swaps, tidy]
    }
}
