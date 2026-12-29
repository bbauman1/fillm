import AppKit
import AVFoundation
import Carbon
import Observation

/// A borderless window that never takes the keyboard from the app in front.
class FloatingPanel: NSPanel {
    init(_ view: NSView) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false // the glass has its own
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = view
    }

    override var canBecomeKey: Bool { false }

    @objc func _hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
}

/// One bar at the top of the screen for a whole recording: the controls, then a moment of
/// finishing, then where it went. It changes shape in place.
@MainActor @Observable
final class BarModel {
    enum Phase: Int { case recording, finishing, result }

    enum Step: Int {
        case transcribing, polishing, editing, packing

        var title: String {
            switch self {
            case .transcribing: "Transcribing…"
            case .polishing: "Polishing…"
            case .editing: "Changing the text…"
            case .packing: "Picking the moments…"
            }
        }

        var symbol: String {
            switch self {
            case .transcribing: "waveform"
            case .polishing: "sparkles"
            case .editing: "wand.and.sparkles"
            case .packing: "photo.stack"
            }
        }
    }

    struct Action: Identifiable {
        let symbol: String, title: String, keys: String
        /// The shortcut, which only works while the pointer is on the bar.
        let keyCode: Int, modifiers: UInt32
        let run: () -> Void
        var id: String { title }
    }

    var phase = Phase.recording
    var step = Step.transcribing
    var shown = true
    let place: BarPlace

    // While recording
    var seconds = 0
    /// The last few levels, oldest first. From 0 to 1.
    var levels = [CGFloat](repeating: 0, count: 7)
    var drawing = false
    /// Without holding Control, until it's turned off.
    var drawingStays = false
    /// Recording without a microphone.
    var silent = false
    var paused = false
    var canPause = false
    @ObservationIgnored var onPause: () -> Void = {}
    /// Records the voice only, so there's nothing to draw on.
    let voiceNote: Bool
    /// Only useful if drawings stay. The shortcut always works.
    let showsClear: Bool
    @ObservationIgnored var onDraw: () -> Void = {}
    @ObservationIgnored var onClear: () -> Void = {}
    @ObservationIgnored var onStop: () -> Void = {}

    // Finishing
    /// Until the speech model is there.
    var waiting = false
    @ObservationIgnored var onSkip: () -> Void = {}
    @ObservationIgnored var onCancel: () -> Void = {}

    // Afterwards
    var title = " "
    var detail = " "
    var picture: NSImage?
    /// The voice is missing from what was copied.
    var warning = false
    /// Shows what else can be done.
    var open = false
    var actions: [Action] = []
    @ObservationIgnored var files: () -> [URL] = { [] }

    /// Where the glass is in its window, from the top left.
    @ObservationIgnored var frame = CGRect.zero

    init(showsClear: Bool, voiceNote: Bool = false, place: BarPlace = Settings.shared.barPlace) {
        self.showsClear = showsClear
        self.voiceNote = voiceNote
        self.place = place
    }
}

/// Shows the bar. It isn't in the video.
@MainActor
final class FloatingBar {
    let panel: FloatingPanel
    let model: BarModel
    let view: BarView
    /// Called when the result goes away, by itself or with Close.
    var onClose: () -> Void = {}
    /// Explains why the voice is missing.
    var onProblem: (String) -> Void = { _ in }

    var elapsed: () -> TimeInterval = { 0 }
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    /// The loudest sample since the level was last drawn.
    private var peak: Float = 0
    private var micLevel = MicLevel()
    private var timer: Timer?
    private var ticks = 0
    private let keys = HotKeyCenter.Group()

    /// When the pointer was last on the result.
    private var lastSeen = Date()
    private var linger: TimeInterval = 20
    private var fading = false
    /// Where the pointer was when the result appeared. If it was there by chance, or from
    /// clicking Stop, that must not open it, as it would take shortcuts like ⌘C from the app in front.
    private var resting: NSPoint?

    init(screen: NSScreen, voiceNote: Bool = false, place: BarPlace = Settings.shared.barPlace,
         onDraw: @escaping () -> Void = {}, onClear: @escaping () -> Void = {}, onStop: @escaping () -> Void) {
        model = BarModel(showsClear: Settings.shared.inkFadeSeconds == 0, voiceNote: voiceNote, place: place)
        model.onDraw = onDraw
        model.onClear = onClear
        model.onStop = onStop
        view = BarView(model: model)
        panel = FloatingPanel(view)
        panel.isMovableByWindowBackground = true
        // Large enough for every shape. What's outside the glass lets clicks through.
        let vf = screen.visibleFrame, size = NSSize(width: 520, height: 330)
        let y = place == .top ? vf.maxY - size.height + Look.margin - 10 : vf.minY - Look.margin + 10
        panel.setFrame(NSRect(x: vf.midX - size.width / 2, y: y, width: size.width, height: size.height), display: false)
    }

    func show() {
        if !Settings.shared.isInvisible {
            let model = model, panel = panel
            model.shown = false
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            panel.contentView?.layoutSubtreeIfNeeded()
            Task { @MainActor in
                model.shown = true
                NSAnimationContext.runAnimationGroup { $0.duration = 0.16; panel.animator().alphaValue = 1 }
            }
        }
        follow(pointer())
        // Often enough to take a click right after the pointer arrives.
        timer = .onMain(every: 1.0 / 30) { [weak self] in self?.tick() }
    }

    /// A level from the microphone.
    func heard(_ level: Float) { peak = max(peak, level) }

    private func tick() {
        follow(pointer())
        ticks += 1
        guard model.phase == .recording, ticks % 3 == 0 else { return }
        let e = Int(elapsed())
        if model.seconds != e { model.seconds = e }
        micLevel.update(peak: peak, elapsed: 0.1)
        peak = 0
        model.levels = model.levels.dropFirst() + [CGFloat(micLevel.fill)]
    }

    func setDrawing(_ on: Bool, stays: Bool) {
        model.drawing = on
        model.drawingStays = stays
    }

    /// The recording has stopped, and its files are being made.
    func finish() { model.phase = .finishing }

    func step(_ step: BarModel.Step) {
        if model.step != step { model.step = step }
    }

    private func stay(pasted: Bool, problem: Bool, note: Bool) -> TimeInterval {
        switch Settings.shared.resultStay {
        case .long: 20
        case .brief: problem ? 6 : pasted ? (note ? 1.8 : 4) : 5
        case .none: problem ? 6 : pasted ? 0 : 5
        }
    }

    private static func isPasted(_ outcome: AutoPaste.Outcome) -> Bool { if case .pasted = outcome { true } else { false } }

    func fade() {
        guard !fading else { return }
        fading = true
        timer?.invalidate()
        keys.removeAll()
        model.shown = false
        let panel = panel
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; panel.animator().alphaValue = 0 }
        after(0.24) { [weak self] in
            self?.close()
            self?.onClose()
        }
    }

    /// The words have to wait until the speech model is there.
    func wait(_ waiting: Bool, onSkip: @escaping () -> Void, onCancel: @escaping () -> Void) {
        model.onSkip = onSkip
        model.onCancel = onCancel
        model.waiting = waiting
    }

    func show(_ recording: Recording, outcome: AutoPaste.Outcome, asText: Bool, problem: String? = nil, bundle: String? = nil) {
        let share = recording.share(for: bundle)
        let d = Int(recording.duration.rounded()), n = recording.frameURLs.count
        switch outcome {
        case .pasted(let app):
            showPasted(app)
            if let share, !share.attachments.isEmpty { model.detail = "Prompt and attachments" }
        case .promptOnly:
            model.title = "Pasted the prompt"
            model.detail = "Copy attachments with ⌘I"
        case .needsPermission, .copiedOnly:
            model.title = "Copied. Paste with ⌘V"
            model.detail = asText ? "Text with file paths" : String(format: "%d:%02d", d / 60, d % 60) + (n == 0 ? "" : ", \(n) picture\(n == 1 ? "" : "s")")
            if let share, !share.attachments.isEmpty { model.detail = "Attachments with ⌘I" }
        }
        if problem != nil {
            model.warning = true
            model.detail = "Without your voice"
        }
        linger = stay(pasted: Self.isPasted(outcome), problem: problem != nil, note: false)
        model.files = { recording.filesToShare() }

        let command = UInt32(cmdKey), model = model
        var actions: [BarModel.Action] = [
            .init(symbol: "doc.on.doc", title: share == nil ? "Copy Again" : "Copy Prompt", keys: "⌘C", keyCode: kVK_ANSI_C, modifiers: command) {
                if let share {
                    share.copy(to: Output.pasteboard, rich: false)
                    model.title = "Copied the prompt"
                } else {
                    Output.copyToClipboard(recording, asText: false)
                    model.title = "Copied the files"
                }
            },
            .init(symbol: "text.alignleft", title: "Copy as Text", keys: "⌘T", keyCode: kVK_ANSI_T, modifiers: command) {
                Output.copyToClipboard(recording, asText: true)
                model.title = "Copied as text"
            },
            .init(symbol: "square.and.arrow.down", title: "Save…", keys: "⌘S", keyCode: kVK_ANSI_S, modifiers: command) { [weak self] in
                self?.dismiss()
                recording.save()
            },
            .init(symbol: "folder", title: "Show in Finder", keys: "⌘R", keyCode: kVK_ANSI_R, modifiers: command) {
                NSWorkspace.shared.activateFileViewerSelecting(recording.filesToShare())
            },
            closing,
        ]
        if let share, !share.attachments.isEmpty {
            actions.insert(.init(symbol: "photo.on.rectangle", title: "Copy Attachments", keys: "⌘I", keyCode: kVK_ANSI_I, modifiers: command) {
                model.title = share.copyAttachments(to: Output.pasteboard) ? "Copied attachments" : "Attachments unavailable"
            }, at: 1)
        }
        if case .needsPermission = outcome { actions.insert(turnOnPasting, at: 0) }
        if let problem {
            actions.insert(.init(symbol: "waveform.slash", title: "Why Is My Voice Missing?", keys: "⌘M", keyCode: kVK_ANSI_M, modifiers: command) { [weak self] in self?.onProblem(problem) }, at: 0)
        }
        showResult(actions)

        Task { @MainActor in
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: recording.videoURL))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 480, height: 480)
            if let cg = try? await gen.image(at: CMTime(seconds: min(0.5, recording.duration / 2), preferredTimescale: 600)).image {
                model.picture = NSImage(cgImage: cg, size: .zero)
            }
        }
    }

    /// Shows what became of a voice note. Without one, nothing was copied.
    func show(_ note: VoiceNote?, file: URL? = nil, outcome: AutoPaste.Outcome, problem: String? = nil) {
        let command = UInt32(cmdKey), model = model
        var actions = [closing]
        if let note {
            if let file {
                actions.insert(.init(symbol: "folder", title: "Show in Finder", keys: "⌘R", keyCode: kVK_ANSI_R, modifiers: command) {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                }, at: 0)
            }
            actions.insert(.init(symbol: "doc.on.doc", title: "Copy Again", keys: "⌘C", keyCode: kVK_ANSI_C, modifiers: command) {
                note.copy()
                model.title = "Copied"
            }, at: 0)
            switch outcome {
            case .pasted(let app): showPasted(app)
            case .needsPermission, .copiedOnly, .promptOnly:
                model.title = "Copied. Paste with ⌘V"
                let words = note.text.split(whereSeparator: \.isWhitespace).count
                model.detail = "\(words) word\(words == 1 ? "" : "s")"
            }
            if case .needsPermission = outcome { actions.insert(turnOnPasting, at: 0) }
            linger = stay(pasted: Self.isPasted(outcome), problem: false, note: true)
            if note.heard != nil, note.heard != note.text {
                let edited = note.asked != nil
                actions.insert(.init(symbol: edited ? "arrow.uturn.backward" : "quote.bubble", title: edited ? "Copy the Text as It Was" : "Copy as I Said It", keys: "⌘O", keyCode: kVK_ANSI_O, modifiers: command) {
                    note.copy(heard: true)
                    model.title = edited ? "Copied as it was" : "Copied as you said it"
                }, at: 1)
            }
        } else {
            model.warning = true
            linger = stay(pasted: false, problem: true, note: true)
            model.title = problem == nil ? "I didn't hear you" : "Your voice wasn't made into text"
            model.detail = "Nothing was copied"
            if let problem {
                actions.insert(.init(symbol: "waveform.slash", title: "Why?", keys: "⌘I", keyCode: kVK_ANSI_I, modifiers: command) { [weak self] in self?.onProblem(problem) }, at: 0)
            }
        }
        showResult(actions)
    }

    func show(_ shot: Screenshot, outcome: AutoPaste.Outcome, asText: Bool) {
        switch outcome {
        case .pasted(let app): showPasted(app)
        case .needsPermission, .copiedOnly, .promptOnly:
            model.title = "Copied. Paste with ⌘V"
            model.detail = asText ? "As a file path, for a terminal" : "Your screenshot"
        }
        linger = stay(pasted: Self.isPasted(outcome), problem: false, note: false)
        model.files = { [shot.file] }
        let command = UInt32(cmdKey), model = model
        var actions: [BarModel.Action] = [
            .init(symbol: "doc.on.doc", title: "Copy Again", keys: "⌘C", keyCode: kVK_ANSI_C, modifiers: command) {
                shot.copy(asText: false)
                model.title = "Copied"
            },
            .init(symbol: "text.alignleft", title: "Copy the File Path", keys: "⌘T", keyCode: kVK_ANSI_T, modifiers: command) {
                shot.copy(asText: true)
                model.title = "Copied the path"
            },
            .init(symbol: "square.and.arrow.down", title: "Save…", keys: "⌘S", keyCode: kVK_ANSI_S, modifiers: command) { [weak self] in
                self?.dismiss()
                shot.save()
            },
            .init(symbol: "folder", title: "Show in Finder", keys: "⌘R", keyCode: kVK_ANSI_R, modifiers: command) {
                NSWorkspace.shared.activateFileViewerSelecting([shot.file])
            },
            closing,
        ]
        if case .needsPermission = outcome { actions.insert(turnOnPasting, at: 0) }
        showResult(actions)
        Task { @MainActor in
            if let small = await shot.thumbnail() { model.picture = NSImage(cgImage: small, size: .zero) }
        }
    }

    func say(_ title: String, _ detail: String) {
        model.warning = true
        linger = stay(pasted: false, problem: true, note: true)
        model.title = title
        model.detail = detail
        showResult([closing])
    }

    private func showPasted(_ app: String) {
        model.title = "Pasted"
        model.detail = "Into \(app.count > 18 ? app.prefix(18) + "…" : app), and copied"
    }

    private var closing: BarModel.Action {
        .init(symbol: "xmark", title: "Close", keys: "esc", keyCode: kVK_Escape, modifiers: 0) { [weak self] in self?.dismiss() }
    }

    private var turnOnPasting: BarModel.Action {
        .init(symbol: "gearshape", title: "Turn On Auto-Paste…", keys: "⌘,", keyCode: kVK_ANSI_Comma, modifiers: UInt32(cmdKey)) { Permissions.openSettings(.accessibility) }
    }

    private func dismiss() {
        close()
        onClose()
    }

    private func showResult(_ actions: [BarModel.Action]) {
        let model = model
        model.actions = actions
        panel.isMovableByWindowBackground = false // dragging takes the files now
        panel.level = .floating
        lastSeen = Date()
        resting = pointer()
        if linger == 0 { return fade() }
        moveOnScreen()
        // Once the new texts are laid out, so that they fade in where they belong.
        Task { @MainActor in model.phase = .result }
    }

    /// If the bar was dragged far down, there's no room to open it.
    private func moveOnScreen() {
        guard let vf = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        var f = panel.frame
        f.origin.y = model.place == .top ? max(f.origin.y, vf.minY) : min(f.origin.y, vf.maxY - f.height)
        f.origin.x = min(max(f.origin.x, vf.minX - f.width / 2 + 170), vf.maxX - f.width / 2 - 170)
        if f != panel.frame { panel.setFrame(f, display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) }
    }

    /// Takes clicks only on the glass. The result opens while the pointer is on it, and
    /// goes away a while after it was last there.
    func follow(_ mouse: NSPoint) {
        let f = model.frame, w = panel.frame
        let glass = NSRect(x: w.minX + f.minX, y: w.maxY - f.maxY, width: f.width, height: f.height)
        let inside = glass.insetBy(dx: -4, dy: -4).contains(mouse)
        if NSEvent.pressedMouseButtons == 0, panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        guard model.phase == .result else { return }
        if let r = resting {
            if inside, hypot(mouse.x - r.x, mouse.y - r.y) < 12 { return }
            resting = nil
        }
        let now = Date()
        if inside {
            lastSeen = now
            if !model.open { setOpen(true) }
        } else if model.open, now.timeIntervalSince(lastSeen) > 0.3, NSEvent.pressedMouseButtons == 0 {
            setOpen(false)
        } else if now.timeIntervalSince(lastSeen) > linger {
            fade()
        }
    }

    func setOpen(_ open: Bool) {
        model.open = open
        keys.removeAll()
        if open { for a in model.actions { keys.register(keyCode: a.keyCode, modifiers: a.modifiers, handler: a.run) } }
    }

    func close() {
        timer?.invalidate()
        keys.removeAll()
        panel.orderOut(nil)
    }
}

extension Recording {
    /// Asks where to keep a copy.
    @MainActor
    func save() {
        NSApp.activate(ignoringOtherApps: true)
        let sp = NSSavePanel()
        sp.nameFieldStringValue = videoURL.lastPathComponent
        sp.allowedContentTypes = [.mpeg4Movie]
        sp.message = "The transcript and frames are saved next to the video."
        let result = sp.runModal()
        if result == .OK, let dest = sp.url {
            let fm = FileManager.default
            let transcriptDest = dest.deletingPathExtension().appendingPathExtension("md")
            try? fm.removeItem(at: dest)
            try? fm.removeItem(at: transcriptDest)
            try? fm.copyItem(at: videoURL, to: dest)
            try? makeTranscript(dest.lastPathComponent, .attached).write(to: transcriptDest, atomically: true, encoding: .utf8)
            // Keep the original names: the transcript refers to them.
            for image in frameURLs {
                let imageDest = dest.deletingLastPathComponent().appendingPathComponent(image.lastPathComponent)
                try? fm.copyItem(at: image, to: imageDest)
            }
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        }
    }
}
