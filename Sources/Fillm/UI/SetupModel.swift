import AppKit
import Observation

enum SetupStep: Int, CaseIterable { case welcome, privacy, permissions, record }

/// What setup shows, and how far it is.
@MainActor @Observable
final class SetupModel {
    /// The first recording, which is a real one. Setup follows along.
    enum Guide: Int { case start, draw, stop, done }

    var step: SetupStep { didSet { if live { Settings.shared.setupStep = step.rawValue } } }
    var permissions = Permissions.now
    var guide = Guide.start
    var hasDrawn = false
    /// The first recording is on the clipboard, with its words.
    var isCopied = false
    /// Set once macOS was asked for Screen Recording.
    var askedForScreen = false
    /// Screen Recording is on, but macOS only tells this app once it's opened again.
    var needsRestart = false
    /// Back from System Settings for a while, and Screen Recording is still off.
    var showsListHint = false
    @ObservationIgnored private var sawSettings = false
    @ObservationIgnored private var secondsBack = 0.0
    @ObservationIgnored private var asking = false
    /// System Settings is opening, so make room for it.
    @ObservationIgnored var onSettings: (Permissions.Kind) -> Void = { _ in }
    /// Something was just turned on.
    @ObservationIgnored var onAllowed: () -> Void = {}
    @ObservationIgnored var onDone: () -> Void = {}
    /// False for screenshots, which show made-up states.
    private let live: Bool
    @ObservationIgnored private var timer: Timer?

    init(step: SetupStep, live: Bool = true) {
        self.step = step
        self.live = live
        guard live else { return }
        timer = .onMain(every: 0.5) { [weak self] in self?.look() }
    }

    /// Permissions are turned on in System Settings, which doesn't tell.
    private func look() {
        let now = Permissions.now
        Shortcuts.shared.refresh()
        if askedForScreen, !now.screen { lookForTrouble() }
        guard now != permissions else { return }
        let old = permissions
        permissions = now
        if (now.screen && !old.screen) || (now.accessibility && !old.accessibility) { onAllowed() }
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
