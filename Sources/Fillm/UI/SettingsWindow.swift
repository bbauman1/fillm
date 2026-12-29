import AppKit
import AVFoundation
import Carbon
import Observation
import ServiceManagement

/// What the settings window shows. Every change is saved at once.
@MainActor @Observable
final class SettingsModel {
    @MainActor struct Values: Equatable {
        var autoPaste = Settings.shared.autoPaste
        var promptStyle = Settings.shared.promptStyle
        var pasteStyle = Settings.shared.pasteStyle
        var includeVideo = Settings.shared.includeVideo
        var fullSize = Settings.shared.fullSizePictures
        var fade = Settings.shared.inkFadeSeconds
        var cleanShapes = Settings.shared.cleanShapes
        var quality = Settings.shared.quality
        var silence = Settings.shared.silenceAudio
        var microphone = Settings.shared.microphone
        var holdToDraw = Settings.shared.holdToDraw
        var doubleTapToDraw = Settings.shared.doubleTapToDraw
        var drawKey = Settings.shared.drawKey
        var keepDays = Settings.shared.keepDays
        var appleSpeech = Settings.shared.appleSpeechOnly
        var login = SMAppService.mainApp.status == .enabled
        var style = Settings.shared.writingStyle
        var barPlace = Settings.shared.barPlace
        var resultStay = Settings.shared.resultStay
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
        if new.promptStyle != old.promptStyle { s.promptStyle = new.promptStyle }
        if new.pasteStyle != old.pasteStyle { s.pasteStyle = new.pasteStyle }
        if new.includeVideo != old.includeVideo { s.includeVideo = new.includeVideo }
        if new.fullSize != old.fullSize { s.fullSizePictures = new.fullSize }
        if new.fade != old.fade { s.inkFadeSeconds = new.fade }
        if new.cleanShapes != old.cleanShapes { s.cleanShapes = new.cleanShapes }
        if new.quality != old.quality { s.quality = new.quality }
        if new.silence != old.silence { s.silenceAudio = new.silence }
        if new.microphone != old.microphone { s.microphone = new.microphone }
        if new.holdToDraw != old.holdToDraw { s.holdToDraw = new.holdToDraw }
        if new.doubleTapToDraw != old.doubleTapToDraw { s.doubleTapToDraw = new.doubleTapToDraw }
        if new.drawKey != old.drawKey { s.drawKey = new.drawKey }
        if new.style != old.style { s.writingStyle = new.style }
        if new.barPlace != old.barPlace { s.barPlace = new.barPlace }
        if new.resultStay != old.resultStay { s.resultStay = new.resultStay }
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
    case general, writing, shortcuts, recording, speech, sharing, privacy

    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .writing: return "text.bubble.fill"
        case .shortcuts: return "keyboard.fill"
        case .recording: return "record.circle.fill"
        case .speech: return "waveform"
        case .sharing: return "doc.on.clipboard.fill"
        case .privacy: return "hand.raised.fill"
        }
    }

    var color: NSColor {
        switch self {
        case .general: return .systemGray
        case .writing: return Look.spark
        case .shortcuts: return NSColor(white: 0.35, alpha: 1)
        case .recording: return Look.red
        case .speech: return .systemBlue
        case .sharing: return .systemGreen
        case .privacy: return .systemIndigo
        }
    }
}

/// Closes with ⌘W and esc, which needs some help as the app has no menu bar of its own.
final class ClosableWindow: NSWindow {
    /// For pictures: drawn like the window in front, without taking the focus from anyone.
    var looksActive = false

    convenience init(_ content: NSViewController) {
        self.init(contentViewController: content)
        if content is SettingsTabs {
            styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            toolbar = NSToolbar(identifier: "settings")
            toolbar?.displayMode = .iconOnly
            toolbarStyle = .unified
            setContentSize(content.preferredContentSize)
            contentMinSize = NSSize(width: 640, height: 400)
        } else {
            styleMask = [.titled, .closable]
            toolbarStyle = .preference
        }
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
        if event.type == .keyDown, let editor = firstResponder as? NSTextView, editor.isFieldEditor {
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            switch (flags, event.charactersIgnoringModifiers?.lowercased()) {
            case (.command, "a"): editor.selectAll(nil)
            case (.command, "c"): editor.copy(nil)
            case (.command, "x"): editor.cut(nil)
            case (.command, "v"): editor.paste(nil)
            case (.command, "z"): editor.undoManager?.undo()
            case ([.command, .shift], "z"): editor.undoManager?.redo()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { performClose(nil) }
}
