import AppKit
import AVFoundation
import Carbon
import Observation
import ServiceManagement
import SwiftUI

/// What the settings window shows. Every change is saved at once.
@MainActor @Observable
final class SettingsModel {
    @MainActor struct Values: Equatable {
        var autoPaste = Settings.shared.autoPaste
        var pasteStyle = Settings.shared.pasteStyle
        var includeVideo = Settings.shared.includeVideo
        var fullSize = Settings.shared.fullSizePictures
        var fade = Settings.shared.inkFadeSeconds
        var cleanShapes = Settings.shared.cleanShapes
        var quality = Settings.shared.quality
        var silence = Settings.shared.silenceAudio
        var holdToDraw = Settings.shared.holdToDraw
        var doubleTapToDraw = Settings.shared.doubleTapToDraw
        var drawKey = Settings.shared.drawKey
        var keepDays = Settings.shared.keepDays
        var appleSpeech = Settings.shared.appleSpeechOnly
        var login = SMAppService.mainApp.status == .enabled
        var updates = Updates.shared.isAutomatic
    }

    var values = Values() { didSet { save(oldValue, values) } }
    var loginError: String?
    /// Opens the setup window.
    @ObservationIgnored var onSetup: () -> Void = {}
    /// Deletes old recordings, after they may be kept for shorter.
    @ObservationIgnored var onKeepDays: () -> Void = {}

    private func save(_ old: Values, _ new: Values) {
        let s = Settings.shared
        if new.autoPaste != old.autoPaste { s.autoPaste = new.autoPaste }
        if new.pasteStyle != old.pasteStyle { s.pasteStyle = new.pasteStyle }
        if new.includeVideo != old.includeVideo { s.includeVideo = new.includeVideo }
        if new.fullSize != old.fullSize { s.fullSizePictures = new.fullSize }
        if new.fade != old.fade { s.inkFadeSeconds = new.fade }
        if new.cleanShapes != old.cleanShapes { s.cleanShapes = new.cleanShapes }
        if new.quality != old.quality { s.quality = new.quality }
        if new.silence != old.silence { s.silenceAudio = new.silence }
        if new.holdToDraw != old.holdToDraw { s.holdToDraw = new.holdToDraw }
        if new.doubleTapToDraw != old.doubleTapToDraw { s.doubleTapToDraw = new.doubleTapToDraw }
        if new.drawKey != old.drawKey { s.drawKey = new.drawKey }
        if new.updates != old.updates { Updates.shared.isAutomatic = new.updates }
        if new.appleSpeech != old.appleSpeech {
            s.appleSpeechOnly = new.appleSpeech
            CohereModel.shared.load()
        }
        if new.keepDays != old.keepDays {
            s.keepDays = new.keepDays
            onKeepDays()
        }
        if new.login != old.login, new.login != (SMAppService.mainApp.status == .enabled) {
            do {
                if new.login { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                loginError = nil
            } catch {
                loginError = "That didn't work: \(error.localizedDescription)"
                values.login = SMAppService.mainApp.status == .enabled
            }
        }
    }
}

enum SettingsPane: String, CaseIterable {
    case general, shortcuts, recording, speech, sharing, privacy

    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .shortcuts: return "keyboard"
        case .recording: return "record.circle"
        case .speech: return "waveform"
        case .sharing: return "doc.on.clipboard"
        case .privacy: return "hand.raised"
        }
    }
}

/// The panes, in the toolbar that settings windows have. The title is the pane's, and the
/// window takes its size. It opens where it was last.
final class SettingsTabs: NSTabViewController {
    private static let key = "settingsPane"
    private var remembers = false

    convenience init(_ model: SettingsModel, pane: SettingsPane? = nil) {
        self.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        for p in SettingsPane.allCases {
            let host = NSHostingController(rootView: SettingsPaneView(model: model, pane: p))
            host.sizingOptions = .preferredContentSize
            host.title = p.title
            let item = NSTabViewItem(viewController: host)
            item.identifier = p.rawValue
            item.label = p.title
            item.image = NSImage(systemSymbolName: p.symbol, accessibilityDescription: nil)
            addTabViewItem(item)
        }
        let first = pane?.rawValue ?? UserDefaults.standard.string(forKey: Self.key)
        selectedTabViewItemIndex = SettingsPane.allCases.firstIndex { $0.rawValue == first } ?? 0
        remembers = pane == nil
    }

    override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(tabView, didSelect: item)
        if remembers, let id = item?.identifier as? String { UserDefaults.standard.set(id, forKey: Self.key) }
        guard let window = view.window, let size = item?.viewController?.view.fittingSize, size.height > 0 else { return }
        // Grows and shrinks at the bottom, so that the toolbar stays where it is.
        var f = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        f.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - f.height)
        window.setFrame(f, display: true, animate: window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
}

struct SettingsPaneView: View {
    private var speech: SpeechModel { .shared }
    private var cohere: CohereModel { .shared }
    @Bindable var model: SettingsModel
    private var shortcuts: Shortcuts { .shared }
    let pane: SettingsPane
    @State var permissions = Permissions.now
    /// False for pictures, which show made-up states.
    var live = true

    var body: some View {
        Form {
            switch pane {
            case .general: general
            case .shortcuts: shortcutList
            case .recording: recording
            case .speech: speechModel
            case .sharing: sharing
            case .privacy: privacy
            }
        }
        .formStyle(.grouped).scrollDisabled(true).frame(width: 500).fixedSize()
        .task {
            // They're turned on and off in System Settings, which doesn't tell.
            guard live else { return }
            while (try? await Task.sleep(for: .seconds(1))) != nil {
                let now = Permissions.now
                if now != permissions { permissions = now }
                shortcuts.refresh()
            }
        }
    }

    @ViewBuilder private var general: some View {
        Section {
            Toggle(isOn: $model.values.login) {
                Text("Open at login")
                if let error = model.loginError { Text(error) }
            }
        }
        if Updates.shared.isAvailable {
            Section {
                Toggle(isOn: $model.values.updates) {
                    Text("Update automatically")
                    Text("Looks for a new version once a day and installs it when Fillm quits.")
                }
                LabeledContent("Fillm \(Updates.version)") { Button("Check for Updates…") { Updates.shared.update() } }
            }
        }
        Section {
            LabeledContent("See the introduction again") { Button("Open Setup…", action: model.onSetup) }
        }
    }

    @ViewBuilder private var shortcutList: some View {
        Section {
            ForEach(Shortcuts.Action.allCases, id: \.self) { action in
                LabeledContent { ShortcutField(action: action) } label: {
                    Text(action.title)
                    if action == .voiceNote { Text("Your words as text, without the screen." + (shortcuts.current(action)?.isLone == true ? " Hold it while you talk, or double-tap to start and tap to stop." : "")) }
                    if shortcuts.taken.contains(action) { Text("Something else uses this, so it may not work.").foregroundStyle(.orange) }
                }
            }
            if !shortcuts.blocked.isEmpty {
                LabeledContent {
                    Button("Fix…") { Permissions.turnOn(.accessibility) }
                } label: {
                    Label("macOS doesn't let Fillm see a key by itself yet", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    let until = Shortcuts.Action.allCases.filter(shortcuts.blocked.contains).compactMap { shortcuts.label($0) }
                    Text("Turn on Fillm in System Settings." + (until.isEmpty ? "" : " Until then, \(until.joined(separator: " and ")) work\(until.count == 1 ? "s" : "")."))
                }
            }
        } footer: {
            Text("Click a shortcut and press another. One of ⌘ ⌥ ⇧ ⌃ on the right side, or fn, also works by itself.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }
        Section {
            Toggle("Draw while holding \(model.values.drawKey.title)", isOn: $model.values.holdToDraw)
            Toggle("Double-tap \(model.values.drawKey.title) to keep drawing on", isOn: $model.values.doubleTapToDraw)
            Picker("Key", selection: $model.values.drawKey) {
                ForEach(DrawModifier.allCases.filter { key in !shortcuts.set.values.contains { $0.isLone && LoneKeyMonitor.keys[$0.keyCode]?.symbol == key.symbol } }, id: \.self) {
                    Text($0 == .function ? "fn" : "\($0.symbol) \($0.title)").tag($0)
                }
            }
            .disabled(!model.values.holdToDraw && !model.values.doubleTapToDraw)
        } header: {
            Text("Drawing while you record")
        } footer: {
            // The model is read so that this changes along with it.
            let _ = (model.values.holdToDraw, model.values.drawKey)
            Text("\(shortcuts.howToDrawRectangle), like a screenshot of an area.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }
        Section {} footer: {
            HStack {
                Spacer()
                Button("Restore Defaults") {
                    shortcuts.restore()
                    (model.values.holdToDraw, model.values.doubleTapToDraw, model.values.drawKey) = (true, true, .control)
                }
                .disabled(shortcuts.isInitial && model.values.holdToDraw && model.values.doubleTapToDraw && model.values.drawKey == .control)
            }
        }
    }

    @ViewBuilder private var recording: some View {
        Section {
            Picker("Video quality", selection: $model.values.quality) {
                ForEach(QualityPreset.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Drawings", selection: $model.values.fade) {
                Text("Fade after 3 seconds").tag(3.0)
                Text("Fade after 6 seconds").tag(6.0)
                Text("Stay until cleared").tag(0.0)
            }
            Toggle(isOn: $model.values.cleanShapes) {
                Text("Clean up shapes")
                Text("A rough rectangle, circle, arrow or line becomes a neat one when you let go.")
            }
            Toggle(isOn: $model.values.silence) {
                Text("Silence other audio")
                Text(AudioSilencer.cantPausePlayers ? "Mutes the speakers while you record. To pause Spotify or Music too, allow it in System Settings › Privacy & Security › Automation."
                    : "Pauses Spotify or Music and mutes the speakers while you record.")
            }
        }
    }

    @ViewBuilder private var speechModel: some View {
        Section {
            LabeledContent {
                HStack(spacing: 12) {
                    if case .downloading(let part, _) = cohere.state { ProgressView(value: part).frame(width: 90) }
                    if cohere.state == .preparing { ProgressView().controlSize(.small) }
                    switch cohere.state {
                    case .off where !model.values.appleSpeech: Button("Download") { cohere.download() }
                    case .failed: Button("Retry") { cohere.download() }
                    case .ready: Button("Remove") { cohere.remove() }
                    case .downloading: Button("Cancel") { cohere.remove() }
                    default: if cohere.isDownloaded, cohere.state == .off { Button("Remove") { cohere.remove() } }
                    }
                }
            } label: {
                Text("Cohere Transcribe 2 Nano")
                Text(cohereText).monospacedDigit().foregroundStyle(cohereFailed ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
            Toggle(isOn: $model.values.appleSpeech) {
                Text("Use Apple's model only")
                Text(canUseApple ? "It writes in the language of your Mac and makes more mistakes." : "It isn't on this Mac.")
            }
            .disabled(!canUseApple && !model.values.appleSpeech)
        } footer: {
            Text("Fillm detects what you speak: Arabic, Chinese, Dutch, English, French, German, Greek, Italian, Japanese, Korean, Polish, Portuguese, Spanish or Vietnamese. If your Mac has Apple's model, that helps out with other languages.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }
        if model.values.appleSpeech || cohere.state == .off, case .unavailable(let why) = speech.state {
            Section {
                Label { Text(why).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
        }
    }

    private var canUseApple: Bool { speech.state == .ready }

    private var cohereFailed: Bool { if case .failed = cohere.state { return true } else { return false } }

    private var cohereText: String {
        switch cohere.state {
        case .off: return cohere.isDownloaded ? "Not used, \(CohereModel.size)" : "Not downloaded, \(CohereModel.size)"
        case .downloading(let part, _): return "Downloading, \(Int(part * 100))% of \(CohereModel.size)"
        case .preparing: return "Preparing it for this Mac…"
        case .ready: return "Ready, \(CohereModel.size)"
        case .failed(let why): return why
        }
    }

    @ViewBuilder private var sharing: some View {
        Section("When you stop") {
            Toggle("Paste into the app you're in", isOn: $model.values.autoPaste)
            if model.values.autoPaste, !permissions.accessibility {
                LabeledContent {
                    Button("Turn On…") { Permissions.turnOn(.accessibility) }
                } label: {
                    Label("macOS doesn't allow it yet, so you press ⌘V", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            Picker("Copy as", selection: $model.values.pasteStyle) {
                ForEach(PasteStyle.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
        Section("What your agent gets") {
            Toggle(isOn: $model.values.includeVideo) {
                Text("Include the video")
                Text("With sound. If this is off, only the transcript and pictures are copied. An agent in a terminal is always told where the video is, so it can open it.")
            }
            Toggle(isOn: $model.values.fullSize) {
                Text("Full-size pictures")
                Text("Uses several times the tokens.")
            }
        }
    }

    @ViewBuilder private var privacy: some View {
        Section {
            Label {
                Text("Everything stays on your Mac")
                Text("Fillm downloads its speech model once, from \(CohereModel.host). If it updates automatically, it asks github.com once a day for a new version, and sends nothing about you. Your screen, voice and transcripts never leave your Mac. An app only gets what you paste or drag into it, or what is pasted for you when you stop. It gets the transcript and pictures, and the video only if you turn that on. An agent in a terminal is told where the video is, and could open it.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "laptopcomputer").foregroundStyle(Look.red)
            }
            Picker("Delete recordings after", selection: $model.values.keepDays) {
                Text("1 day").tag(1)
                Text("7 days").tag(7)
                Text("30 days").tag(30)
            }
        }
        Section {
            LabeledContent("Software that Fillm uses") { Button("Acknowledgements…") { AcknowledgementsView.show() } }
        }
        Section("Permissions") {
            permission("Microphone", permissions.microphone == .authorized, .microphone)
            permission("Screen Recording", permissions.screen, .screen)
            permission("Paste for you", permissions.accessibility, .accessibility)
        }
    }

    private func permission(_ name: String, _ on: Bool, _ kind: Permissions.Kind) -> some View {
        LabeledContent(name) {
            HStack(spacing: 12) {
                StatusLabel(on: on)
                Button(on ? "Open…" : "Turn On…") { if on { Permissions.openSettings(kind) } else { Permissions.turnOn(kind) } }
            }
        }
    }
}

/// Whether a permission is on.
struct StatusLabel: View {
    let on: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: on ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(on ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
            Text(on ? "On" : "Off").foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Closes with ⌘W and esc, which needs some help as the app has no menu bar of its own.
final class ClosableWindow: NSWindow {
    /// For pictures: drawn like the window in front, without taking the focus from anyone.
    var looksActive = false

    convenience init(_ content: NSViewController) {
        self.init(contentViewController: content)
        styleMask = [.titled, .closable]
        toolbarStyle = .preference
        isReleasedWhenClosed = false
        center()
    }

    override var isKeyWindow: Bool { looksActive || super.isKeyWindow }
    override var isMainWindow: Bool { looksActive || super.isMainWindow }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { performClose(nil) }
}
