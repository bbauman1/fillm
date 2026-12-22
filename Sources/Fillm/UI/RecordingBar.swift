import AppKit
import AVFoundation
import Carbon
import Observation
import SwiftUI

/// A borderless window that never takes the keyboard from the app in front.
class FloatingPanel: NSPanel {
    init(_ view: some View) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false // the glass has its own
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = FirstMouseHost(rootView: AnyView(view))
    }

    override var canBecomeKey: Bool { false }
}

/// Buttons react to the first click, as the window is never the active one.
private final class FirstMouseHost: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// One bar at the top of the screen for a whole recording: the controls, then a moment of
/// finishing, then where it went. It changes shape in place.
@MainActor @Observable
final class BarModel {
    enum Phase: Int { case recording, finishing, result }

    struct Action: Identifiable {
        let symbol: String, title: String, keys: String
        /// The shortcut, which only works while the pointer is on the bar.
        let keyCode: Int, modifiers: UInt32
        let run: () -> Void
        var id: String { title }
    }

    var phase = Phase.recording

    // While recording
    var seconds = 0
    /// The last few levels, oldest first. From 0 to 1.
    var levels = [CGFloat](repeating: 0, count: 5)
    var drawing = false
    /// Without holding Control, until it's turned off.
    var drawingStays = false
    /// Recording without a microphone.
    var silent = false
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

    init(showsClear: Bool, voiceNote: Bool = false) {
        self.showsClear = showsClear
        self.voiceNote = voiceNote
    }
}

/// Its size goes smoothly from one subview's size to another's.
private struct Morph: Layout {
    var weights: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>
    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { weights }
        set { weights = newValue }
    }

    init(_ shown: Int) {
        let w = (0..<3).map { $0 == shown ? CGFloat(1) : 0 }
        weights = AnimatablePair(w[0], AnimatablePair(w[1], w[2]))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        zip(subviews, [weights.first, weights.second.first, weights.second.second]).reduce(CGSize.zero) { sum, part in
            let size = part.0.sizeThatFits(.unspecified)
            return CGSize(width: sum.width + size.width * part.1, height: sum.height + size.height * part.1)
        }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for s in subviews { s.place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top, proposal: .unspecified) }
    }
}

struct BarView: View {
    let model: BarModel
    private var shortcuts: Shortcuts { .shared }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// To see it without the system setting: `-reduceMotion YES`
    static let reduced = UserDefaults.standard.bool(forKey: "reduceMotion")

    var body: some View {
        let moves: Animation? = reduceMotion || Self.reduced ? nil : .spring(duration: 0.3, bounce: 0.12)
        let shape = RoundedRectangle(cornerRadius: model.open ? 22 : 20, style: .continuous)
        Morph(model.phase.rawValue) {
            page(.recording) { controls }
            page(.finishing) { finishing }
            page(.result) { result }
        }
        .clipShape(shape)
        .pane(model.open ? 22 : 20)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.frame = $0 }
        .animation(moves, value: model.phase)
        .animation(moves, value: model.open)
        .animation(moves, value: model.waiting)
        .padding(Look.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func page(_ phase: BarModel.Phase, @ViewBuilder _ content: () -> some View) -> some View {
        let shown = model.phase == phase
        return content().fixedSize()
            // What was there goes first, so that two texts are never on top of each other.
            // Only the opacity: with Reduce Motion, nothing may slide.
            .animation(shown ? .easeOut(duration: 0.18).delay(0.09) : .easeOut(duration: 0.1)) { $0.opacity(shown ? 1 : 0) }
            .allowsHitTesting(shown).accessibilityHidden(!shown)
    }

    // MARK: Recording

    private var controls: some View {
        HStack(spacing: 2) {
            HStack(spacing: 8) {
                if model.voiceNote {
                    Image(systemName: "mic.fill").font(.system(size: 13, weight: .medium)).foregroundStyle(Look.red).accessibilityLabel("Recording a voice note")
                } else {
                    Circle().fill(Look.red).frame(width: 9, height: 9).accessibilityLabel("Recording")
                }
                Text(String(format: "%d:%02d", model.seconds / 60, model.seconds % 60))
                    .font(.system(size: 14, weight: .semibold, design: .rounded)).monospacedDigit()
                if model.silent {
                    Image(systemName: "mic.slash.fill").font(.system(size: 12)).foregroundStyle(.orange)
                        .accessibilityLabel("Without your voice").help("Recording without your voice")
                } else {
                    HStack(spacing: 2.5) {
                        ForEach(model.levels.indices, id: \.self) { i in
                            Capsule().fill(.green).frame(width: 3, height: 3 + 13 * model.levels[i])
                        }
                    }
                    .frame(height: 16).animation(.linear(duration: 0.1), value: model.levels).accessibilityHidden(true)
                }
            }
            .padding(.leading, 10).padding(.trailing, 8)
            if !model.voiceNote { drawing }
            Button(action: model.onStop) { label("stop.fill", "Stop", shortcuts.label(model.voiceNote ? .voiceNote : .record), on: .white) }
                .buttonStyle(BarButton(fill: Look.red)).padding(.leading, 4).help(model.voiceNote ? "Stop and copy the text" : "Stop and copy")
        }
        .padding(5)
    }

    @ViewBuilder private var drawing: some View {
        Button(action: model.onDraw) { label("pencil.tip", model.drawing ? "Drawing" : "Draw", model.drawingStays ? "esc" : shortcuts.drawKeys) }
            .buttonStyle(BarButton(on: model.drawing))
            .help(model.drawingStays ? "Clicks draw. Hold ⇧ for a rectangle. Press esc to stop drawing" : "\(shortcuts.howToDraw.capitalizedFirst) to draw. \(shortcuts.howToDrawRectangle)")
        if model.showsClear {
            Button(action: model.onClear) { label("eraser", "Clear", shortcuts.label(.clear)) }.buttonStyle(BarButton()).help("Clear what you drew")
        }
    }

    private func label(_ symbol: String, _ title: String, _ keys: String?, on: Color? = nil) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: on == nil ? 12 : 10, weight: .medium))
            Text(title).fixedSize()
            if let keys { Keys(keys, on: on) }
        }
    }

    // MARK: Finishing

    @ViewBuilder private var finishing: some View {
        if model.waiting {
            HStack(spacing: 2) {
                WaitingForSpeech().padding(.leading, 10).padding(.trailing, 8)
                // A voice note is nothing but words.
                if !model.voiceNote {
                    Button("Send Without Words", action: model.onSkip).buttonStyle(BarButton()).help("Copies the pictures and marks now")
                }
                Button("Cancel", action: model.onCancel).buttonStyle(BarButton()).help(model.voiceNote ? "Deletes the voice note" : "Deletes the recording")
            }
            .padding(5)
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Finishing…").font(.system(size: 13, weight: .semibold))
            }
            .padding(.horizontal, 16).frame(height: 40)
        }
    }

    // MARK: Result

    private var result: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                if let picture = model.picture {
                    Image(nsImage: picture).resizable().scaledToFill().frame(width: 48, height: 30)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.title).font(.system(size: 13, weight: .semibold))
                    if model.open { Text(model.detail).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.65)) }
                }
                .lineLimit(1)
                if model.open { Spacer(minLength: 0) }
                Image(systemName: model.warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").font(.system(size: 15))
                    .foregroundStyle(model.warning ? .orange : .green).accessibilityHidden(true)
            }
            .padding(.horizontal, 5).frame(height: 34)
            .overlay { if !model.voiceNote { DragArea(model: model).help("Drag into your agent's chat") } }
            // The actions open below, so that what's under the pointer stays where it is.
            if model.open {
                Divider().padding(.horizontal, 8)
                VStack(spacing: 0) {
                    ForEach(model.actions) { a in
                        Button(action: a.run) {
                            HStack(spacing: 9) {
                                Image(systemName: a.symbol).font(.system(size: 12, weight: .medium)).frame(width: 18)
                                Text(a.title)
                                Spacer(minLength: 20)
                                Keycap(a.keys)
                            }
                        }
                        .buttonStyle(RowButton())
                    }
                }
            }
        }
        .padding(.horizontal, 6).padding(.vertical, model.open ? 6 : 3).frame(width: model.open ? 280 : nil)
    }
}

/// How far the speech model is, for someone who has already said something.
struct WaitingForSpeech: View {
    private var cohere: CohereModel { .shared }

    var body: some View {
        HStack(spacing: 8) {
            if case .downloading(let part, _) = cohere.state {
                ProgressRing(part: part).frame(width: 14, height: 14)
                Text("Waiting for speech model · \(Int(part * 100))%").monospacedDigit()
            } else {
                ProgressView().controlSize(.small)
                Text("Preparing speech model…")
            }
        }
        .font(.system(size: 13, weight: .semibold)).fixedSize()
    }
}

/// Drags the files out of the pill.
private struct DragArea: NSViewRepresentable {
    let model: BarModel

    func makeNSView(context: Context) -> DragView { DragView(model: model) }
    func updateNSView(_ view: DragView, context: Context) {}

    final class DragView: NSView, NSDraggingSource {
        let model: BarModel

        init(model: BarModel) {
            self.model = model
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {}

        override func mouseDragged(with event: NSEvent) {
            let start = convert(event.locationInWindow, from: nil)
            let items: [NSDraggingItem] = model.files().enumerated().map { i, url in
                let item = NSDraggingItem(pasteboardWriter: url as NSURL), shift = CGFloat(min(i, 4)) * 5
                let frame = NSRect(x: start.x - 40 + shift, y: start.y - 25 - shift, width: 80, height: 50)
                item.setDraggingFrame(frame, contents: i == 0 ? model.picture : NSWorkspace.shared.icon(forFile: url.path))
                return item
            }
            if !items.isEmpty { beginDraggingSession(with: items, event: event, source: self) }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    }
}

/// Shows the bar. It isn't in the video.
@MainActor
final class FloatingBar {
    let panel: FloatingPanel
    let model: BarModel
    /// Called when the result goes away, by itself or with Close.
    var onClose: () -> Void = {}
    /// Explains why the voice is missing.
    var onProblem: (String) -> Void = { _ in }

    var elapsed: () -> TimeInterval = { 0 }
    /// The loudest sample since the level was last drawn.
    private var peak: Float = 0
    private var micLevel = MicLevel()
    private var timer: Timer?
    private var ticks = 0
    private let keys = HotKeyCenter.Group()

    /// When the pointer was last on the result.
    private var lastSeen = Date()
    /// Where the pointer was when the result appeared. If it was there by chance, or from
    /// clicking Stop, that must not open it, as it would take shortcuts like ⌘C from the app in front.
    private var resting: NSPoint?

    init(screen: NSScreen, voiceNote: Bool = false, onDraw: @escaping () -> Void = {}, onClear: @escaping () -> Void = {}, onStop: @escaping () -> Void) {
        model = BarModel(showsClear: Settings.shared.inkFadeSeconds == 0, voiceNote: voiceNote)
        model.onDraw = onDraw
        model.onClear = onClear
        model.onStop = onStop
        panel = FloatingPanel(BarView(model: model))
        panel.isMovableByWindowBackground = true
        // Large enough for every shape. What's outside the glass lets clicks through.
        let vf = screen.visibleFrame, size = NSSize(width: 520, height: 330)
        panel.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.maxY - size.height + Look.margin - 10, width: size.width, height: size.height), display: false)
    }

    func show() {
        if !Settings.shared.isInvisible { panel.orderFrontRegardless() }
        follow(NSEvent.mouseLocation)
        // Often enough to take a click right after the pointer arrives.
        timer = .onMain(every: 1.0 / 30) { [weak self] in self?.tick() }
    }

    /// A level from the microphone.
    func heard(_ level: Float) { peak = max(peak, level) }

    private func tick() {
        follow(NSEvent.mouseLocation)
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

    /// The words have to wait until the speech model is there.
    func wait(_ waiting: Bool, onSkip: @escaping () -> Void, onCancel: @escaping () -> Void) {
        model.onSkip = onSkip
        model.onCancel = onCancel
        model.waiting = waiting
    }

    func show(_ recording: Recording, outcome: AutoPaste.Outcome, asText: Bool, problem: String? = nil) {
        let d = Int(recording.duration.rounded()), n = recording.frameURLs.count
        switch outcome {
        case .pasted(let app): showPasted(app)
        case .needsPermission, .copiedOnly:
            model.title = "Copied. Paste with ⌘V"
            model.detail = asText ? "As text, for a terminal" : String(format: "%d:%02d", d / 60, d % 60) + (n == 0 ? "" : ", \(n) picture\(n == 1 ? "" : "s")")
        }
        if problem != nil {
            model.warning = true
            model.detail = "Without your voice"
        }
        model.files = { recording.filesToShare() }

        let command = UInt32(cmdKey), model = model
        var actions: [BarModel.Action] = [
            .init(symbol: "doc.on.doc", title: "Copy Again", keys: "⌘C", keyCode: kVK_ANSI_C, modifiers: command) {
                Output.copyToClipboard(recording, asText: false)
                model.title = "Copied the files"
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
        if case .needsPermission = outcome { actions.insert(turnOnPasting, at: 0) }
        if let problem {
            actions.insert(.init(symbol: "waveform.slash", title: "Why Is My Voice Missing?", keys: "⌘I", keyCode: kVK_ANSI_I, modifiers: command) { [weak self] in self?.onProblem(problem) }, at: 0)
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
            case .needsPermission, .copiedOnly:
                model.title = "Copied. Paste with ⌘V"
                let words = note.text.split(whereSeparator: \.isWhitespace).count
                model.detail = "\(words) word\(words == 1 ? "" : "s")"
            }
            if case .needsPermission = outcome { actions.insert(turnOnPasting, at: 0) }
        } else {
            model.warning = true
            model.title = problem == nil ? "I didn't hear you" : "Your voice wasn't made into text"
            model.detail = "Nothing was copied"
            if let problem {
                actions.insert(.init(symbol: "waveform.slash", title: "Why?", keys: "⌘I", keyCode: kVK_ANSI_I, modifiers: command) { [weak self] in self?.onProblem(problem) }, at: 0)
            }
        }
        showResult(actions)
    }

    private func showPasted(_ app: String) {
        model.title = "Pasted into \(app.count > 24 ? app.prefix(24) + "…" : app)"
        model.detail = "Still on your clipboard"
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
        resting = NSEvent.mouseLocation
        moveOnScreen()
        // Once the new texts are laid out, so that they fade in where they belong.
        Task { @MainActor in model.phase = .result }
    }

    /// If the bar was dragged far down, there's no room to open it.
    private func moveOnScreen() {
        guard let vf = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        var f = panel.frame
        f.origin.y = max(f.origin.y, vf.minY)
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
        } else if now.timeIntervalSince(lastSeen) > 20 {
            close()
            onClose()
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
