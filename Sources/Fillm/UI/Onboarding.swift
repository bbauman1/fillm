import AppKit
import ApplicationServices
import AVFoundation
import ScreenCaptureKit
import Speech
import SwiftUI

enum SetupStep: Int, CaseIterable { case welcome, privacy, permissions, record }

@MainActor
final class SetupModel: ObservableObject {
    /// The first recording, which is a real one. Setup follows along.
    enum Guide: Int { case start, draw, stop, done }

    @Published var step: SetupStep { didSet { if live { Settings.shared.setupStep = step.rawValue } } }
    @Published var permissions = Permissions.now
    @Published var guide = Guide.start
    @Published var hasDrawn = false
    /// The first recording is on the clipboard, with its words.
    @Published var isCopied = false
    /// Set once macOS was asked for Screen Recording.
    @Published var askedForScreen = false
    /// Screen Recording is on, but macOS only tells this app once it's opened again.
    @Published var needsRestart = false
    /// Back from System Settings for a while, and Screen Recording is still off.
    @Published var showsListHint = false
    private var sawSettings = false, secondsBack = 0.0, asking = false
    /// System Settings is opening, so make room for it.
    var onSettings: (Permissions.Kind) -> Void = { _ in }
    /// Something was just turned on.
    var onAllowed: () -> Void = {}
    var onDone: () -> Void = {}
    /// False for screenshots, which show made-up states.
    private let live: Bool
    private var timer: Timer?

    init(step: SetupStep, live: Bool = true) {
        self.step = step
        self.live = live
        guard live else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = Permissions.now
                Shortcuts.shared.refresh()
                if self.askedForScreen, !now.screen { self.lookForTrouble() }
                guard now != self.permissions else { return }
                let old = self.permissions
                self.permissions = now
                if (now.screen && !old.screen) || (now.accessibility && !old.accessibility) { self.onAllowed() }
            }
        }
    }

    func close() { timer?.invalidate() }

    /// Twice a second after asking for Screen Recording, until it's on.
    private func lookForTrouble() {
        if needsRestart {
            // Only while you're looking at setup, and once. If it doesn't help, the button stays.
            let last = Settings.shared.restartedForScreen
            if NSApp.isActive, last.map({ Date().timeIntervalSince($0) > 600 }) ?? true {
                Settings.shared.restartedForScreen = Date()
                Self.reopen()
            }
            return
        }
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences" { sawSettings = true }
        if sawSettings, NSApp.isActive { secondsBack += 0.5 }
        if secondsBack >= 10, Permissions.openedScreenListItself { showsListHint = true }
        guard sawSettings, !asking else { return }
        asking = true
        Task { @MainActor in
            if await ScreenAccess.newProcessHasIt() { needsRestart = true }
            try? await Task.sleep(for: .seconds(1.5))
            asking = false
        }
    }

    /// A recording started.
    func begin() {
        (guide, hasDrawn, isCopied) = (.draw, false, false)
    }

    func drew() {
        guard guide == .draw else { return }
        hasDrawn = true
        guide = .stop
    }

    func next() {
        if let s = SetupStep(rawValue: step.rawValue + 1) { step = s } else { onDone() }
    }

    func back() {
        if let s = SetupStep(rawValue: step.rawValue - 1) { step = s }
    }

    func turnOn(_ kind: Permissions.Kind) {
        Permissions.turnOn(kind)
        if kind == .screen { askedForScreen = true }
        onSettings(kind)
    }

    /// Opens the app again once this one has quit.
    static func reopen() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; open \"$0\"", Bundle.main.bundlePath, "\(ProcessInfo.processInfo.processIdentifier)"]
        try? p.run()
        NSApp.terminate(nil)
    }
}

@MainActor
final class SetupWindow: NSObject, NSWindowDelegate {
    let model: SetupModel
    let window: ClosableWindow
    /// The steps in a corner, while recording.
    private(set) var corner: FloatingPanel?
    private var moving: Task<Void, Never>?
    private let onClose: () -> Void

    init(model: SetupModel, onClose: @escaping () -> Void) {
        self.model = model
        self.onClose = onClose
        window = ClosableWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 560), styleMask: [.titled, .closable, .fullSizeContentView],
                                backing: .buffered, defer: false)
        super.init()
        window.title = "Fillm Setup"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        let content = NSHostingView(rootView: SetupView(model: model))
        content.safeAreaRegions = [] // it goes up behind the title bar
        window.contentView = content
        window.delegate = self
        window.center()
        model.onSettings = { [weak self] in self?.moveAside(for: $0) }
        model.onAllowed = { [weak self] in self?.show() }
    }

    /// Next to System Settings once that's open, if there's room. Otherwise it stays behind it.
    private func moveAside(for kind: Permissions.Kind) {
        moving?.cancel()
        moving = Task { @MainActor [weak self] in
            var prompted = false, moved = false
            // Long enough to read macOS's prompt first.
            for _ in 0..<400 {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self, self.window.isVisible else { return }
                // Only what was clicked: the microphone's button must never show the prompt about the screen.
                let prompt = kind == .screen && Permissions.screenPromptIsOpen
                if prompt, !prompted { Permissions.bringPromptForward() }
                prompted = prompt
                guard !moved, let settings = Self.frame(of: "com.apple.systempreferences"), settings.intersects(self.window.frame),
                      let area = (NSScreen.screens.first { $0.frame.intersects(settings) })?.visibleFrame else { continue }
                let size = self.window.frame.size, gap: CGFloat = 16
                let right = settings.maxX + gap, left = settings.minX - gap - size.width
                guard let x = right + size.width <= area.maxX ? right : left >= area.minX ? left : nil else { continue }
                let y = max(area.minY, min(settings.maxY, area.maxY) - size.height)
                self.window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
                moved = true
            }
        }
    }

    /// Another app's window. Where it is needs no permission, only what's in it does.
    static func frame(of app: String) -> NSRect? { windows(of: app).first?.frame }

    static func windows(of app: String) -> [(id: Int, frame: NSRect)] {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: app).first?.processIdentifier,
              let top = NSScreen.screens.first?.frame.maxY,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return windows.compactMap { w in
            guard w[kCGWindowOwnerPID as String] as? pid_t == pid, w[kCGWindowLayer as String] as? Int == 0, let id = w[kCGWindowNumber as String] as? Int,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: bounds), r.height > 100 else { return nil }
            return (id, NSRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height))
        }
    }

    /// Out of the way while recording, with only the steps in a corner. They let clicks and drawings
    /// through, and like the bar they aren't in the video.
    func makeRoom(on screen: NSScreen) {
        corner?.orderOut(nil)
        window.orderOut(nil)
        let panel = FloatingPanel(CornerGuide(model: model)), size = NSSize(width: 430, height: 180), area = screen.visibleFrame
        panel.ignoresMouseEvents = true
        panel.setFrame(NSRect(x: area.maxX - size.width, y: area.maxY - size.height, width: size.width, height: size.height), display: false)
        if !Settings.shared.isInvisible { panel.orderFrontRegardless() }
        corner = panel
    }

    func comeBack() {
        guard corner != nil else { return }
        corner?.orderOut(nil)
        corner = nil
        show()
    }

    func show() {
        if Settings.shared.isInvisible {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            return window.orderBack(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // When macOS reopens the app, System Settings may stay the active one, and this would be behind it.
        window.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        corner?.orderOut(nil)
        corner = nil
        model.close()
        onClose()
    }
}

struct SetupView: View {
    @ObservedObject var model: SetupModel
    @ObservedObject private var shortcuts = Shortcuts.shared
    @ObservedObject private var cohere = CohereModel.shared

    var body: some View {
        VStack(spacing: 0) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // The last page says it itself.
            if !isDone { SpeechPill().padding(.bottom, 16) }
            HStack {
                if model.step != .welcome { Button("Back") { model.back() }.look(prominent: false) }
                Spacer()
                primary
            }
            .controlSize(.large)
            .overlay {
                HStack(spacing: 7) {
                    ForEach(SetupStep.allCases, id: \.self) { s in
                        Circle().fill(s == model.step ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary)).frame(width: 6, height: 6)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("Step \(model.step.rawValue + 1) of \(SetupStep.allCases.count)")
            }
        }
        .padding(EdgeInsets(top: 48, leading: 24, bottom: 24, trailing: 24))
        .frame(width: 500, height: 560)
        .tint(Look.red)
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .welcome:
            page(nil, "Show your agent what to change", nil) {
                points {
                    point("record.circle", "Record while you talk", "\(shortcuts.how(.record).capitalizedFirst) to start, and again to stop.")
                    point("pencil.tip.crop.circle", "Draw on the screen", "\(shortcuts.howToDraw.capitalizedFirst) to draw.")
                    point("text.bubble", "It lands in your agent's chat", "As a transcript with pictures of what you pointed at.")
                }
            }
        case .privacy:
            page("laptopcomputer", "Everything stays on your Mac", nil) {
                points {
                    point("icloud.slash", "Your recordings are never uploaded")
                    point("waveform", "Transcription happens in real time on your Mac")
                    point("trash", "Automatically deleted after \(days)")
                }
            }
        case .permissions:
            page("hand.raised.fill", "Let it see and hear", "Everything stays on your Mac.", .blue) {
                VStack(spacing: 0) {
                    permission("mic", "Microphone", microphoneText, on: p.microphone == .authorized, warns: p.microphoneIsOff || (p.microphone == .authorized && !p.hasMicrophone)) {
                        Button(p.microphone == .notDetermined ? "Allow…" : "Open Settings") { model.turnOn(.microphone) }
                    }
                    Divider().padding(.leading, 54)
                    permission("rectangle.dashed.badge.record", "Screen Recording", screenText, on: p.screen, help: model.showsListHint && !model.needsRestart && !p.screen) {
                        if model.needsRestart {
                            Button("Restart Fillm") { SetupModel.reopen() }
                        } else {
                            Button(model.askedForScreen ? "Open Settings" : "Allow…") { model.turnOn(.screen) }
                        }
                    }
                    Divider().padding(.leading, 54)
                    permission("command", usesLoneKey ? "Shortcuts and pasting" : "Paste for you", pasteText, on: p.accessibility) {
                        Button("Open Settings") { model.turnOn(.accessibility) }
                    }
                }
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                if p.screen, p.microphone == .authorized, !p.accessibility {
                    Button("Skip, and \(usesLoneKey ? "use \(Shortcuts.Action.voiceNote.combination.label) and ⌘V" : "press ⌘V") instead") { model.next() }.buttonStyle(.link)
                }
                if p.screen, p.microphoneIsOff {
                    Button("Continue Without Voice") { model.next() }
                }
            }
        case .record:
            if isDone {
                page("checkmark.circle.fill", "Done", doneText, .green) { EmptyView() }
            } else {
                page("record.circle", "Make your first recording", "Say what you'd change about something on your screen.") { GuideSteps(model: model) }
            }
        }
    }

    private var isDone: Bool { model.step == .record && model.guide == .done }

    private var doneText: String {
        if model.isCopied { return "It's on your clipboard. Paste it into your agent's chat." }
        switch cohere.state {
        case .downloading(let part, _): return "Your words will be added as soon as\nthe speech model finishes (\(Int(part * 100))%)."
        case .preparing: return "Your words will be added as soon as the speech model is ready."
        case .off, .ready, .failed: return "It's almost on your clipboard."
        }
    }

    private var p: Permissions { model.permissions }
    private var days: String { Settings.shared.keepDays == 1 ? "1 day" : "\(Settings.shared.keepDays) days" }

    private var microphoneText: String {
        if p.microphone == .restricted { return "It isn't allowed on this Mac. Ask whoever manages it." }
        if p.microphone == .denied { return "It's turned off for Fillm in System Settings." }
        if p.microphone == .authorized, !p.hasMicrophone { return "No microphone found. Plug one in." }
        return "So your agent knows what you said."
    }

    private var usesLoneKey: Bool { shortcuts.set[.voiceNote]?.isLone == true }

    private var pasteText: String {
        let what = shortcuts.set[.voiceNote].map { $0.isLone ? "Lets \($0.label) work, and pastes for you." : "" } ?? ""
        return "Recommended. \(what.isEmpty ? "Or press ⌘V yourself." : what) macOS calls this \(pasteName)."
    }

    /// The name of the page in System Settings.
    private var pasteName: String {
        if #available(macOS 27, *) { "Device Control and Data Access" } else { "Accessibility" }
    }

    private var screenText: String {
        if model.needsRestart { return "It's on. Fillm has to restart to use it." }
        return model.askedForScreen && !p.screen ? "Turn on Fillm in System Settings." : "So your agent can see what you see."
    }

    /// One button that always goes on, to the next missing permission first.
    @ViewBuilder private var primary: some View {
        switch model.step {
        case .welcome, .privacy: button("Continue") { model.next() }
        case .permissions:
            if p.microphone != .authorized {
                button(p.microphone == .notDetermined ? "Allow Microphone" : "Open System Settings") { model.turnOn(.microphone) }
            } else if !p.screen, model.needsRestart {
                button("Restart Fillm") { SetupModel.reopen() }
            } else if !p.screen {
                button(model.askedForScreen ? "Open System Settings" : "Allow Screen Recording") { model.turnOn(.screen) }
            } else if !p.accessibility {
                button("Open System Settings") { model.turnOn(.accessibility) }
            } else {
                button("Continue") { model.next() }
            }
        case .record:
            if isDone { button("Done") { model.next() } } else { Button("Skip") { model.next() }.buttonStyle(.plain).foregroundStyle(.secondary) }
        }
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(minWidth: 72) }.keyboardShortcut(.defaultAction).look(prominent: true)
    }

    private func page(_ symbol: String?, _ title: String, _ text: String?, _ color: Color = Look.red, @ViewBuilder _ more: () -> some View) -> some View {
        VStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 46, weight: .medium)).symbolRenderingMode(.hierarchical)
                    .foregroundStyle(color).frame(height: 64).accessibilityHidden(true)
            } else {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).accessibilityHidden(true)
            }
            Text(title).font(.title.bold()).multilineTextAlignment(.center)
            if let text { Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 400) }
            VStack(spacing: 14) { more() }.padding(.top, 10)
        }
    }

    private func points(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 18) { content() }
    }

    private func point(_ symbol: String, _ title: String, _ text: String? = nil) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(Look.red).frame(width: 34).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if let text { Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func permission(_ symbol: String, _ title: String, _ text: String, on: Bool, warns: Bool = false, help: Bool = false, @ViewBuilder _ action: () -> some View) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(.secondary).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(warns ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).fixedSize(horizontal: false, vertical: true)
                if help {
                    Text("Not in the list? Click + there and choose Fillm.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Show Fillm in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }.buttonStyle(.link).font(.callout)
                }
            }
            Spacer(minLength: 8)
            if on { StatusLabel(on: true) } else { action() }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

}

/// What to do in the first recording. The next step shows up once the one before is done.
struct GuideSteps: View {
    @ObservedObject var model: SetupModel
    @ObservedObject private var shortcuts = Shortcuts.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            step(.start, "\(shortcuts.press(.record) ?? "Choose Start Recording in Fillm's menu") to start your first recording")
            step(.draw, "\(shortcuts.howToDraw.capitalizedFirst) to draw on your screen")
            step(.stop, shortcuts.press(.record).map { "\($0) again to stop" } ?? "Choose Stop Recording in Fillm's menu")
        }
    }

    @ViewBuilder private func step(_ step: SetupModel.Guide, _ text: String) -> some View {
        if step.rawValue <= model.guide.rawValue {
            let isDone = step.rawValue < model.guide.rawValue
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: isDone ? "checkmark.circle.fill" : "circle").foregroundStyle(isDone ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                    .contentTransition(.symbolEffect(.replace)).accessibilityLabel(isDone ? "Done" : "To do")
                Text(text).fontWeight(isDone ? .regular : .semibold).foregroundStyle(isDone ? .secondary : .primary).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .transition(.opacity)
        }
    }
}

struct CornerGuide: View {
    @ObservedObject var model: SetupModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GuideSteps(model: model).font(.system(size: 13))
            .padding(.horizontal, 16).padding(.vertical, 14).frame(maxWidth: 400, alignment: .leading).fixedSize(horizontal: true, vertical: false)
            .pane(20).padding(Look.margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: model.guide)
    }
}

/// Presses setup's two System Settings buttons and writes down which windows are in front.
/// `open -g -n "Fillm.app" --args --settings-check <folder>`
@MainActor
enum SettingsCheck {
    static func run(writingTo folder: URL) async throws {
        let model = SetupModel(step: .permissions, live: false)
        let setup = SetupWindow(model: model) {}
        setup.show()
        var lines: [String] = []
        func note(_ what: String) {
            lines.append("\(what): screen \(CGPreflightScreenCaptureAccess()), accessibility \(AXIsProcessTrusted())")
            let names = ["Fillm", "System Settings", "universalAccessAuthWarn", "UserNotificationCenter"]
            for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [] {
                guard let name = w[kCGWindowOwnerName as String] as? String, names.contains(name), let b = w[kCGWindowBounds as String] as? [String: Any] else { continue }
                lines.append("  \(name) layer \(w[kCGWindowLayer as String] ?? 0) x \(b["X"] ?? 0) y \(b["Y"] ?? 0) \(b["Width"] ?? 0)x\(b["Height"] ?? 0)")
            }
            // Drawn by the app itself, as there's no Screen Recording yet.
            if let view = setup.window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("settings-check-\(what.replacingOccurrences(of: " ", with: "-")).png"))
            }
        }
        try await Task.sleep(for: .seconds(2))
        note("setup open")
        model.turnOn(.accessibility)
        try await Task.sleep(for: .seconds(5))
        note("paste button")
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first?.hide()
        setup.window.center()
        setup.show()
        try await Task.sleep(for: .seconds(1))
        model.turnOn(.screen)
        try await Task.sleep(for: .seconds(3))
        note("screen button")
        model.turnOn(.screen)
        try await Task.sleep(for: .seconds(4))
        note("screen button again")
        try lines.joined(separator: "\n").write(to: folder.appendingPathComponent("settings-check.txt"), atomically: true, encoding: .utf8)
    }
}

/// Pictures of every setup step and settings pane, in made-up states, light and dark:
/// `open -g -n "Fillm.app" --args --setup-pictures <folder>`
@MainActor
enum SetupPictures {
    static func write(to folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let new = Permissions(microphone: .notDetermined, hasMicrophone: true, screen: false, accessibility: false)
        let all = Permissions(microphone: .authorized, hasMicrophone: true, screen: true, accessibility: true)
        var denied = new, half = new, needed = all, unplugged = all
        denied.microphone = .denied
        half.microphone = .authorized
        needed.accessibility = false
        unplugged.hasMicrophone = false
        let states: [(String, SetupStep, Permissions, (SetupModel) -> Void)] = [
            ("1-welcome", .welcome, new, { _ in }),
            ("2-privacy", .privacy, new, { _ in }),
            ("3-permissions", .permissions, new, { _ in }), ("3-permissions-denied", .permissions, denied, { _ in }),
            ("3-permissions-microphone-on", .permissions, half, { _ in }), ("3-permissions-asked-for-screen", .permissions, half, { $0.askedForScreen = true }),
            ("3-permissions-not-in-the-list", .permissions, half, { $0.askedForScreen = true; $0.showsListHint = true }),
            ("3-permissions-restart", .permissions, half, { $0.askedForScreen = true; $0.needsRestart = true }),
            ("3-permissions-needed-on", .permissions, needed, { _ in }), ("3-permissions-all-on", .permissions, all, { _ in }),
            ("3-permissions-no-microphone", .permissions, unplugged, { _ in }),
            ("2-privacy-downloading", .privacy, new, { _ in CohereModel.shared.state = .downloading(0.42, left: 55) }),
            ("2-privacy-preparing", .privacy, new, { _ in CohereModel.shared.state = .preparing }),
            ("2-privacy-no-internet", .privacy, new, { _ in CohereModel.shared.state = .failed("There's no internet connection. The download goes on once there is.") }),
            ("3-permissions-no-internet", .permissions, half, { $0.askedForScreen = true; $0.showsListHint = true; CohereModel.shared.state = .failed("") }),
            ("4-record", .record, all, { _ in }),
            ("4-record-downloading", .record, all, { _ in CohereModel.shared.state = .downloading(0.42, left: 130) }),
            ("4-record-no-internet", .record, all, { _ in CohereModel.shared.state = .failed("There's no internet connection. The download goes on once there is.") }),
            ("5-done", .record, all, { $0.guide = .done; $0.isCopied = true }),
            ("5-done-downloading", .record, all, { $0.guide = .done; CohereModel.shared.state = .downloading(0.7, left: 40) }),
        ]
        for (mode, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: name)
            let suffix = mode + (Frosted.forced ? "-macos15" : "")
            func shoot(_ window: ClosableWindow, _ name: String) async throws {
                window.looksActive = true
                // Behind everything, so that it isn't in the way. The picture is of the window alone.
                window.level = .normal
                window.orderBack(nil)
                window.becomeKey()
                window.becomeMain()
                try await Task.sleep(for: .milliseconds(450))
                let url = folder.appendingPathComponent("onboarding-settings-\(name)-\(suffix).png")
                // Another build than the installed one isn't allowed to, and asking would put macOS's prompt on the screen.
                if CGPreflightScreenCaptureAccess() { try await picture(of: CGWindowID(window.windowNumber), to: url) } else { try drawing(of: window, to: url) }
                window.close()
            }
            for (name, step, permissions, change) in states {
                SpeechModel.shared.state = .ready
                CohereModel.shared.state = step == .welcome ? .downloading(0.08, left: 100) : .ready
                let model = SetupModel(step: step, live: false)
                model.permissions = permissions
                change(model)
                let setup = SetupWindow(model: model) {}
                try await shoot(setup.window, "setup-" + name)
            }
            for (name, guide) in [("draw", SetupModel.Guide.draw), ("stop", .stop)] {
                let model = SetupModel(step: .record, live: false)
                model.guide = guide
                let window = ClosableWindow(contentRect: NSRect(x: 0, y: 0, width: 430, height: 180), styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = NSHostingView(rootView: CornerGuide(model: model))
                window.center()
                try await shoot(window, "corner-" + name)
            }
            for (name, state) in [("downloading", CohereModel.State.downloading(0.42, left: 55)), ("failed", .failed("There's no internet connection. The download goes on once there is.")), ("removed", .off)] {
                CohereModel.shared.state = state
                try await shoot(ClosableWindow(SettingsTabs(SettingsModel(), pane: .speech)), "settings-speech-" + name)
            }
            for (name, state) in [("downloading", CohereModel.State.downloading(0.42, left: 55)), ("failed", .failed("There's no internet connection. The download goes on once there is.")), ("ready", .ready)] {
                CohereModel.shared.state = state
                try await shoot(ClosableWindow(NSHostingController(rootView: SpeechExplanation(status: SpeechStatus.now!))), "speech-explanation-" + name)
            }
            try await shoot(ClosableWindow(NSHostingController(rootView: AcknowledgementsView())), "acknowledgements")
            let mine = Shortcuts.shared, suite = "app.fillm.pictures"
            for (name, allowed) in [("right-command", true), ("not-allowed", false)] {
                guard let own = UserDefaults(suiteName: suite) else { continue }
                Permissions.pretended = all
                Permissions.pretended?.accessibility = allowed
                Shortcuts.shared = Shortcuts(defaults: own)
                Shortcuts.shared.start([.voiceNote: { _ in }])
                Shortcuts.shared.change(.voiceNote, to: Shortcut(keyCode: 54))
                try await shoot(ClosableWindow(SettingsTabs(SettingsModel(), pane: .shortcuts)), "settings-shortcuts-" + name)
                Shortcuts.shared.pause(true)
                own.removePersistentDomain(forName: suite)
            }
            Permissions.pretended = nil
            Shortcuts.shared = mine
            for pane in SettingsPane.allCases {
                try await shoot(ClosableWindow(SettingsTabs(SettingsModel(), pane: pane)), "settings-" + pane.rawValue)
            }
        }
    }

    /// A picture of the window in front in Finder: `--finder-picture <png>`
    static func finder(to url: URL) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let window = content.windows.first { $0.owningApplication?.bundleIdentifier == "com.apple.finder" && $0.windowLayer == 0 && $0.title == "Fillm" }
        if let window { try await picture(of: window.windowID, to: url) }
    }

    /// Needs no permission, but there's no glass in it.
    private static func drawing(of window: NSWindow, to url: URL) throws {
        guard let view = window.contentView?.superview ?? window.contentView, let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        image.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func picture(of id: CGWindowID, to url: URL) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == id }) else { return }
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width * 2)
        config.height = Int(window.frame.height * 2)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config)
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }
}
