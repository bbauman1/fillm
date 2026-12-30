import AppKit
import AVFoundation
import QuartzCore

final class SettingsTabs: NSSplitViewController {
    static let key = "settingsPane"
    static let size = NSSize(width: 760, height: 560)

    private let model: SettingsModel
    private var pane: SettingsPane
    private let remembers: Bool
    private let rail = SettingsRail()
    private let detail = SettingsDetail()

    init(_ model: SettingsModel, pane: SettingsPane? = nil, height: CGFloat = SettingsTabs.size.height) {
        self.model = model
        self.pane = pane ?? SettingsPane(rawValue: UserDefaults.standard.string(forKey: Self.key) ?? "") ?? .general
        remembers = pane == nil
        super.init(nibName: nil, bundle: nil)
        title = self.pane.title
        preferredContentSize = NSSize(width: Self.size.width, height: height)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        let side = NSSplitViewItem(sidebarWithViewController: rail)
        side.canCollapse = false
        side.minimumThickness = 200
        side.maximumThickness = 200
        let content = NSSplitViewItem(viewController: detail)
        content.minimumThickness = 420
        addSplitViewItem(side)
        addSplitViewItem(content)
        rail.picked = { [weak self] in self?.pick($0) }
        rail.select(pane)
        detail.show(SettingsPaneView(model: model, pane: pane), animated: false)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.title = pane.title
    }

    private func pick(_ picked: SettingsPane) {
        guard picked != pane else { return }
        pane = picked
        if remembers { UserDefaults.standard.set(picked.rawValue, forKey: Self.key) }
        title = picked.title
        view.window?.title = picked.title
        detail.show(SettingsPaneView(model: model, pane: picked), animated: true)
    }
}

final class SettingsDetail: NSViewController {
    private var shown: NSView?

    override func loadView() { view = NSView() }

    func show(_ next: NSView, animated: Bool) {
        let old = shown
        shown = next
        view.pin(next)
        guard animated, !Pace.still, view.window?.isVisible == true else {
            old?.removeFromSuperview()
            return
        }
        next.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            old?.animator().alphaValue = 0
            next.animator().alphaValue = 1
        } completionHandler: {
            MainActor.assumeIsolated { old?.removeFromSuperview() }
        }
    }
}

final class SettingsTile: NSView {
    private let gradient = CAGradientLayer()
    private let icon: Icon

    init(_ pane: SettingsPane, size: CGFloat = 20) {
        icon = Icon(pane.symbol, 11, .semibold, color: .white)
        super.init(frame: .zero)
        wantsLayer = true
        gradient.colors = [(pane.color.blended(withFraction: 0.22, of: .white) ?? pane.color).cgColor, pane.color.cgColor]
        gradient.cornerRadius = 5
        gradient.cornerCurve = .continuous
        layer?.addSublayer(gradient)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        gradient.frame = bounds
    }
}

final class SettingsRail: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let panes = SettingsPane.allCases
    private var quiet = false
    var picked: (SettingsPane) -> Void = { _ in }

    override func loadView() {
        let scroll = NSScrollView()
        let column = NSTableColumn(identifier: .init("pane"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.style = .sourceList
        table.headerView = nil
        table.focusRingType = .none
        table.rowHeight = 32
        table.intercellSpacing = .zero
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Settings")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let version = NSTextField.text("Fillm \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")", 11, color: .tertiaryLabelColor)
        let root = NSView()
        root.addSubview(scroll)
        root.addSubview(version)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: version.topAnchor, constant: -8),
            version.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            version.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        ])
        view = root
    }

    func select(_ pane: SettingsPane) {
        _ = view
        guard let index = panes.firstIndex(of: pane), table.selectedRow != index else { return }
        quiet = true
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        quiet = false
    }

    func numberOfRows(in tableView: NSTableView) -> Int { panes.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let pane = panes[row], cell = NSTableCellView()
        let tile = SettingsTile(pane), title = NSTextField.text(pane.title, 13)
        cell.textField = title
        cell.addSubview(tile)
        cell.addSubview(title)
        NSLayoutConstraint.activate([
            tile.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            tile.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            title.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 8),
            title.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
            title.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        cell.setAccessibilityLabel(pane.title)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !quiet, panes.indices.contains(table.selectedRow) else { return }
        picked(panes[table.selectedRow])
    }
}

final class Slot {
    var run: () -> Void = {}
}

final class SettingsPaneView: NSView {
    let model: SettingsModel
    let pane: SettingsPane
    var updates: [(Bool) -> Void] = []
    private var permissions = Permissions.now
    private var microphones: [MicrophoneChoice] = []
    private var watch: Watch?
    private var timer: Timer?
    private var ready = false

    init(model: SettingsModel, pane: SettingsPane) {
        self.model = model
        self.pane = pane
        super.init(frame: .zero)
        let items: [NSView]
        switch pane {
        case .general: items = general()
        case .writing: items = writing()
        case .shortcuts: items = shortcutList()
        case .recording: items = recording()
        case .speech: items = speechModel()
        case .sharing: items = sharing()
        case .privacy: items = privacy()
        }
        pin(FormPage(items))
        watch = Watch { [weak self] in self?.sync() }
        ready = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private func sync() {
        let animated = ready
        for update in updates { update(animated) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        timer = .onMain(every: 1) { [weak self] in
            guard let self else { return }
            let now = Permissions.now
            if now != self.permissions {
                self.permissions = now
                self.sync()
            } else if self.pane == .recording, Microphones.seen != self.microphones {
                self.sync()
            }
            Shortcuts.shared.refresh()
        }
    }

    func toggle(_ path: WritableKeyPath<SettingsModel.Values, Bool>) -> Toggle {
        let model = model
        let control = Toggle { model.values[keyPath: path] = $0 }
        updates.append { _ in control.isOn = model.values[keyPath: path] }
        return control
    }

    func choice<T: Equatable>(_ all: [T], _ path: WritableKeyPath<SettingsModel.Values, T>, _ name: @escaping (T) -> String) -> Choice {
        let model = model
        let control = Choice(all.map(name)) { model.values[keyPath: path] = all[$0] }
        updates.append { _ in control.show(all.map(name), picked: all.firstIndex(of: model.values[keyPath: path])) }
        return control
    }

    private func warning(_ text: String, detail: String? = nil, _ accessory: NSView? = nil) -> FormRow {
        let row = FormRow(text, detail: detail, lead: Icon("exclamationmark.triangle.fill", 13, color: .systemOrange), accessory)
        row.title.textColor = .systemOrange
        return row
    }

    private func general() -> [NSView] {
        let model = model
        let login = FormRow("Open at login", toggle(\.login))
        updates.append { _ in login.say(model.loginError) }
        let bar = FormSection("The bar while you record", [
            FormRow("Where", choice(BarPlace.allCases, \.barPlace) { $0.title }),
            FormRow("Once it's pasted", choice(ResultStay.allCases, \.resultStay) { $0.title }),
        ])
        let setup = FormRow("See the introduction again", ActionButton("Open Setup…") { model.onSetup() })
        guard Updates.shared.isAvailable else { return [FormSection([login]), bar, FormSection([setup])] }
        let newer = FormSection([
            FormRow("Update automatically", detail: "Looks for a new version once a day and installs it when Fillm quits.", toggle(\.updates)),
            FormRow("Fillm \(Updates.version)", ActionButton("Check for Updates…") { Updates.shared.update() }),
        ])
        return [FormSection([login]), newer, bar, FormSection([setup])]
    }

    private func shortcutList() -> [NSView] {
        let model = model
        var rows: [FormRow] = []
        for action in Shortcuts.Action.allCases {
            let row = FormRow(action.title, ShortcutField(action: action))
            updates.append { _ in
                let shortcuts = Shortcuts.shared
                switch action {
                case .voiceNote: row.say("Your words as text, without the screen." + (shortcuts.current(action)?.isLone == true ? " Hold it while you talk, or double-tap to start and tap to stop." : ""))
                case .area: row.say("Then drag an area or click a window.")
                case .screenshot: row.say("Then drag an area or click a window, draw or type on the picture, and press ↩.")
                case .edit: row.say("Select text, press it, say what to change, and press it again. Needs Apple Intelligence.")
                case .pasteAgain: row.say("Your last recording, screenshot or voice note, into the app in front.")
                case .record, .pause, .draw, .clear: break
                }
                row.warn(shortcuts.taken.contains(action) ? "Something else uses this, so it may not work." : nil)
            }
            rows.append(row)
        }
        let blocked = warning("macOS doesn't let Fillm see a key by itself yet", ActionButton("Fix…") { Permissions.turnOn(.accessibility) })
        rows.append(blocked)
        let keys = FormSection(footer: "Click a shortcut and press another. One of ⌘ ⌥ ⇧ ⌃ on the right side, or fn, also works by itself.", rows)
        updates.append { animated in
            let shortcuts = Shortcuts.shared
            let until = Shortcuts.Action.allCases.filter(shortcuts.blocked.contains).compactMap { shortcuts.label($0) }
            blocked.say("Turn on Fillm in System Settings." + (until.isEmpty ? "" : " Until then, \(until.joined(separator: " and ")) work\(until.count == 1 ? "s" : "")."))
            keys.show(blocked, !shortcuts.blocked.isEmpty, animated: animated)
        }

        let hold = FormRow("", toggle(\.holdToDraw)), double = FormRow("", toggle(\.doubleTapToDraw))
        let slot = Slot()
        let picker = Choice { _ in slot.run() }
        let keyRow = FormRow("Key", picker)
        updates.append { _ in
            let shortcuts = Shortcuts.shared, name = model.values.drawKey.title
            hold.title.stringValue = "Draw while holding \(name)"
            double.title.stringValue = "Double-tap \(name) to keep drawing on"
            let free = DrawModifier.allCases.filter { key in !shortcuts.set.values.contains { $0.isLone && LoneKeyMonitor.keys[$0.keyCode]?.symbol == key.symbol } }
            picker.show(free.map { $0 == .function ? "fn" : "\($0.symbol) \($0.title)" }, picked: free.firstIndex(of: model.values.drawKey))
            slot.run = { if free.indices.contains(picker.indexOfSelectedItem) { model.values.drawKey = free[picker.indexOfSelectedItem] } }
            keyRow.isEnabled = model.values.holdToDraw || model.values.doubleTapToDraw
        }
        let drawing = FormSection("Drawing while you record", footer: "\(Shortcuts.shared.howToDrawRectangle), like a screenshot of an area.", [hold, double, keyRow])
        updates.append { _ in
            _ = (model.values.holdToDraw, model.values.drawKey)
            drawing.footer("\(Shortcuts.shared.howToDrawRectangle), like a screenshot of an area.")
        }

        let restore = ActionButton("Restore Defaults") {
            Shortcuts.shared.restore()
            (model.values.holdToDraw, model.values.doubleTapToDraw, model.values.drawKey) = (true, true, .control)
        }
        updates.append { _ in
            restore.isEnabled = !(Shortcuts.shared.isInitial && model.values.holdToDraw && model.values.doubleTapToDraw && model.values.drawKey == .control)
        }
        return [keys, drawing, row([spacer(), restore])]
    }

    private func recording() -> [NSView] {
        let model = model
        let slot = Slot()
        let picker = Choice { _ in slot.run() }
        let microphone = FormRow("Microphone", picker)
        updates.append { [weak self] _ in
            let all = Microphones.all, wanted = model.values.microphone
            self?.microphones = Microphones.seen
            let gone = wanted.flatMap { id in all.contains { $0.id == id } ? nil : MicrophoneChoice(id: id, name: Settings.shared.microphoneName ?? "The one you chose") }
            let list = all + [gone].compactMap { $0 }
            let same = "Same as the Mac" + (Microphones.usual.map { " (\($0.name))" } ?? "")
            picker.show([same] + all.map(\.name) + [gone].compactMap { $0 }.map { "\($0.name), not connected" },
                        picked: wanted.flatMap { id in list.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0)
            slot.run = {
                let picked = picker.indexOfSelectedItem - 1
                if list.indices.contains(picked) { Settings.shared.microphoneName = list[picked].name }
                model.values.microphone = list.indices.contains(picked) ? list[picked].id : nil
            }
            microphone.say(gone == nil ? "For recordings and voice notes." : "It isn't connected, so the Mac's microphone is used for now.")
        }
        let silence = FormRow("Silence other audio", detail: AudioSilencer.cantPausePlayers
            ? "Mutes the speakers while you record. To pause Spotify or Music too, allow it in System Settings › Privacy & Security › Automation."
            : "Pauses Spotify or Music and mutes the speakers while you record.", toggle(\.silence))
        return [FormSection([
            microphone,
            FormRow("Video quality", choice(QualityPreset.allCases, \.quality) { $0.title }),
            FormRow("Drawings", choice([3.0, 6.0, 0.0], \.fade) { $0 == 0 ? "Stay until cleared" : "Fade after \(Int($0)) seconds" }),
            FormRow("Clean up shapes", detail: "A rough rectangle, circle, arrow or line becomes a neat one when you let go.", toggle(\.cleanShapes)),
            silence,
        ])]
    }

    private func speechModel() -> [NSView] {
        let model = model
        let bar = NSProgressIndicator(), spin = NSProgressIndicator(), slot = Slot()
        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        bar.controlSize = .small
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.widthAnchor.constraint(equalToConstant: 90).isActive = true
        spin.style = .spinning
        spin.controlSize = .small
        let button = ActionButton("Download") { slot.run() }
        let cohere = FormRow("Cohere Transcribe 2 Nano", row([bar, spin, button], spacing: 12))
        cohere.detail.font = .look(11, digits: true)
        let apple = FormRow("Use Apple's model only", toggle(\.appleSpeech))
        let problem = warning("")
        problem.title.textColor = .labelColor
        let main = FormSection(footer: "Fillm detects what you speak: Arabic, Chinese, Dutch, English, French, German, Greek, Italian, Japanese, Korean, Polish, Portuguese, Spanish or Vietnamese. If your Mac has Apple's model, that helps out with other languages.", [cohere, apple])
        let trouble = FormSection([problem])
        updates.append { animated in
            let speech = SpeechModel.shared, model2 = CohereModel.shared, state = model2.state
            let canUseApple = speech.state == .ready
            var title: String?
            var failed = false
            var text: String
            switch state {
            case .off: text = model2.isDownloaded ? "Not used, \(CohereModel.size)" : "Not downloaded, \(CohereModel.size)"
            case .downloading(let part, _): text = "Downloading, \(Int(part * 100))% of \(CohereModel.size)"
            case .preparing: text = "Preparing it for this Mac…"
            case .ready: text = "Ready, \(CohereModel.size)"
            case .failed(let why):
                text = why
                failed = true
            }
            switch state {
            case .off where !model.values.appleSpeech: (title, slot.run) = ("Download", { model2.download() })
            case .failed: (title, slot.run) = ("Retry", { model2.download() })
            case .ready: (title, slot.run) = ("Remove", { model2.remove() })
            case .downloading: (title, slot.run) = ("Cancel", { model2.remove() })
            default: if model2.isDownloaded, state == .off { (title, slot.run) = ("Remove", { model2.remove() }) }
            }
            if case .downloading(let part, _) = state {
                bar.doubleValue = part
                bar.isHidden = false
            } else {
                bar.isHidden = true
            }
            spin.isHidden = state != .preparing
            if state == .preparing { spin.startAnimation(nil) } else { spin.stopAnimation(nil) }
            button.isHidden = title == nil
            if let title { button.rename(title) }
            cohere.say(text, color: failed ? .systemOrange : .secondaryLabelColor)
            apple.say(canUseApple ? "It writes in the language of your Mac and makes more mistakes." : "It isn't on this Mac.")
            apple.isEnabled = canUseApple || model.values.appleSpeech
            var why: String?
            if model.values.appleSpeech || state == .off, case .unavailable(let reason) = speech.state { why = reason }
            if let why { problem.title.stringValue = why }
            let change = { trouble.isHidden = why == nil }
            if animated, trouble.isHidden != (why == nil) { animate(trouble, 0.25, change) } else { change() }
        }
        return [main, trouble]
    }

    private func sharing() -> [NSView] {
        let model = model
        let paste = FormRow("Paste into the app you're in", toggle(\.autoPaste))
        let blocked = warning("macOS doesn't allow it yet, so you press ⌘V", ActionButton("Turn On…") { Permissions.turnOn(.accessibility) })
        let style = FormRow("Copy as", choice(PasteStyle.allCases, \.pasteStyle) { $0.title })
        let stop = FormSection("When you stop", [paste, blocked, style])
        updates.append { [weak self] animated in
            guard let self else { return }
            stop.show(blocked, model.values.autoPaste && !self.permissions.accessibility, animated: animated)
        }
        let prompt = FormRow("Recording prompt", detail: model.values.promptStyle.explanation,
                             choice(PromptStyle.allCases, \.promptStyle) { $0.title })
        updates.append { _ in
            prompt.detail.stringValue = model.values.pasteStyle == .files
                ? "Always Files uses the full timeline. Choose Automatic for Smart or Concise prompts."
                : model.values.promptStyle.explanation
        }
        let gets = FormSection("What your agent gets", [
            prompt,
            FormRow("Include the video", detail: "Attach the MP4 with sound. Local references can point to it even when this is off.", toggle(\.includeVideo)),
            FormRow("Full-size pictures", detail: "Uses several times the tokens.", toggle(\.fullSize)),
        ])
        return [stop, gets]
    }

    private func privacy() -> [NSView] {
        let stays = FormRow("Everything stays on your Mac", detail: "Fillm downloads its speech model once, from \(CohereModel.host). If it updates automatically, it asks github.com once a day for a new version, and sends nothing about you. Your screen, voice and transcripts never leave your Mac. An app only gets what you paste or drag into it, or what is pasted for you when you stop. It gets the transcript and pictures, and the video only if you turn that on. Smart prompts in T3 Code and prompts with file paths can also tell an agent where the local video is.",
                            lead: Icon("laptopcomputer", 15, color: Look.red))
        stays.detail.font = .systemFont(ofSize: 12)
        let keep = FormRow("Delete recordings after", choice([1, 7, 30], \.keepDays) { $0 == 1 ? "1 day" : "\($0) days" })
        let thanks = FormRow("Software that Fillm uses", ActionButton("Acknowledgements…") { AcknowledgementsView.show() })
        func permission(_ name: String, _ kind: Permissions.Kind, _ isOn: @escaping (Permissions) -> Bool) -> FormRow {
            let status = StatusLabel(on: false), slot = Slot()
            let button = ActionButton("Turn On…") { slot.run() }
            updates.append { [weak self] _ in
                guard let self else { return }
                let on = isOn(self.permissions)
                if status.on != on { status.on = on }
                button.rename(on ? "Open…" : "Turn On…")
                slot.run = { if on { Permissions.openSettings(kind) } else { Permissions.turnOn(kind) } }
            }
            return FormRow(name, row([status, button], spacing: 12))
        }
        return [
            FormSection([stays, keep]),
            FormSection([thanks]),
            FormSection("Permissions", [
                permission("Microphone", .microphone) { $0.microphone == .authorized },
                permission("Screen Recording", .screen) { $0.screen },
                permission("Paste for you", .accessibility) { $0.accessibility },
            ]),
        ]
    }
}
