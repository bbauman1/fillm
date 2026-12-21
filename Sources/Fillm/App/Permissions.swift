import AppKit
import ApplicationServices
import AVFoundation
import Speech
import Synchronization

/// The permissions the app has right now.
struct Permissions: Equatable, Sendable {
    enum Kind: String, Sendable { case microphone, screen, accessibility, speech }

    var microphone: AVAuthorizationStatus
    var hasMicrophone: Bool
    var screen: Bool
    var accessibility: Bool
    /// Only macOS 15 asks for this.
    var speech = SFSpeechRecognizerAuthorizationStatus.authorized

    static var now: Permissions {
        pretended ?? Permissions(microphone: AVCaptureDevice.authorizationStatus(for: .audio),
                                 hasMicrophone: AVCaptureDevice.default(for: .audio) != nil,
                                 screen: CGPreflightScreenCaptureAccess(), accessibility: AXIsProcessTrusted(), speech: speechStatus)
    }

    static var canPaste: Bool { pretended?.accessibility ?? AXIsProcessTrusted() }

    private static let pretending = Mutex<Permissions?>(nil)
    /// For checks, which then never ask macOS for anything.
    static var pretended: Permissions? {
        get { pretending.withLock { $0 } }
        set { pretending.withLock { $0 = newValue } }
    }
    /// What a check would have opened.
    @MainActor static var pretendedToOpen: [Kind] = []

    /// Turned off, by the user or by whoever manages this Mac. macOS doesn't ask again.
    var microphoneIsOff: Bool { microphone == .denied || microphone == .restricted }
    var canHear: Bool { microphone == .authorized && hasMicrophone }

    /// What to say in the menu about what recording needs and doesn't have.
    var missing: String? {
        let voice = microphone == .authorized || (microphoneIsOff && Settings.shared.recordWithoutVoice)
        switch (screen, voice) {
        case (true, true): return nil
        case (false, true): return "Screen Recording Is Off. Fix…"
        case (true, false): return "The Microphone Is Off. Fix…"
        case (false, false): return "Screen Recording and the Microphone Are Off. Fix…"
        }
    }

    // MARK: Turning them on

    /// Asks, if macOS still does. Otherwise opens the right page in System Settings.
    @MainActor
    static func turnOn(_ kind: Kind) {
        if pretended != nil { return pretendedToOpen.append(kind) }
        switch kind {
        case .microphone:
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else { return openSettings(kind) }
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                if #unavailable(macOS 26) { SFSpeechRecognizer.requestAuthorization { _ in } }
            }
        case .screen:
            // macOS (seen on 27.2) only puts the app in the list once its own prompt is answered, and
            // the prompt's button opens the list. So never open the list over a prompt.
            switch nextForScreen(asked: askedForScreen, promptIsOpen: screenPromptIsOpen) {
            case .showPrompt: bringPromptForward()
            case .openSettings: openScreenSettings()
            case .ask:
                askedForScreen = true
                // Other apps' prompts look the same to us, so only a new one counts.
                let before = Set(SetupWindow.windows(of: promptApp).map(\.id))
                _ = CGRequestScreenCaptureAccess()
                Task { @MainActor in
                    for _ in 0..<8 {
                        try? await Task.sleep(for: .milliseconds(250))
                        if CGPreflightScreenCaptureAccess() { return }
                        if let new = SetupWindow.windows(of: promptApp).first(where: { !before.contains($0.id) }) {
                            screenPrompt = new.id
                            return bringPromptForward()
                        }
                    }
                    // It was answered before, so macOS doesn't ask again.
                    openScreenSettings()
                }
            }
        case .speech:
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined { SFSpeechRecognizer.requestAuthorization { _ in } } else { openSettings(kind) }
        case .accessibility:
            // Reading the status already put the app in the list, so there's no need for macOS's prompt.
            openSettings(kind)
        }
    }

    private static let promptApp = "com.apple.accessibility.universalAccessAuthWarn"
    /// Whether this process asked. macOS shows its prompt only for the first time.
    @MainActor private static var askedForScreen = false
    /// The window of macOS's question about Screen Recording for this app.
    @MainActor private static var screenPrompt: Int?
    /// macOS didn't ask, so the list was opened without it. Only then may the app be missing there.
    @MainActor private(set) static var openedScreenListItself = false

    enum ScreenStep { case ask, showPrompt, openSettings }

    static func nextForScreen(asked: Bool, promptIsOpen: Bool) -> ScreenStep { !asked ? .ask : promptIsOpen ? .showPrompt : .openSettings }

    @MainActor
    static var screenPromptIsOpen: Bool {
        guard let screenPrompt else { return false }
        return SetupWindow.windows(of: promptApp).contains { $0.id == screenPrompt }
    }

    @MainActor
    private static func openScreenSettings() {
        openedScreenListItself = screenPrompt == nil
        openSettings(.screen)
    }

    /// It may be behind other windows.
    @MainActor
    static func bringPromptForward() {
        guard let prompt = SetupWindow.windows(of: promptApp).first(where: { $0.id == screenPrompt })?.frame,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: promptApp).first else { return }
        if let settings = SetupWindow.frame(of: "com.apple.systempreferences"), settings.intersects(prompt) {
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first?.hide()
        }
        NSApp.yieldActivation(to: app)
        app.activate(from: .current)
    }

    @MainActor
    static func openSettings(_ kind: Kind) {
        if pretended != nil { return pretendedToOpen.append(kind) }
        let pane = switch kind {
        case .microphone: "Privacy_Microphone"
        case .screen: "Privacy_ScreenCapture"
        case .accessibility: "Privacy_Accessibility"
        case .speech: "Privacy_SpeechRecognition"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    }

    private static var speechStatus: SFSpeechRecognizerAuthorizationStatus {
        if #available(macOS 26, *) { return .authorized }
        return SFSpeechRecognizer.authorizationStatus()
    }
}
