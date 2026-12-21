import AppKit

if CommandLine.arguments.dropFirst().first == ScreenAccess.flag { ScreenAccess.answer() }
// Before anything reads the settings.
OldName.migrate()
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let arguments = CommandLine.arguments
// Top-level code runs on the main thread, but the compiler doesn't treat it as
// main-actor isolated in Swift 5 mode. Kept global because `delegate` is weak.
let delegate = MainActor.assumeIsolated { AppDelegate() }
let checks: [String: @MainActor (URL) async throws -> Void] = [
    "--check-capture": { try await CaptureFilter.check(writingTo: $0) },
    "--finder-picture": { try await SetupPictures.finder(to: $0) },
    "--window-check": { try await WindowCheck.run(in: $0, delegate: delegate) },
    "--icon-check": { try await MenuBarIcon.check(writingTo: $0) },
    "--settings-check": { try await SettingsCheck.run(writingTo: $0) },
    "--permission-check": { try await PermissionCheck.run(writingTo: $0, delegate: delegate) },
    "--screen-access-check": { try await ScreenAccess.check(writingTo: $0) },
    "--speech-check": { try await SpeechLanguage.check(writingTo: $0) },
    "--transcribe-check": { try await SpeechCheck.transcribe(writingTo: $0) },
    "--check-recording": { try await SpeechCheck.recording(writingTo: $0) },
    "--note-check": { try await NoteCheck.run(writingTo: $0, delegate: delegate) },
    "--shortcut-check": { try ShortcutCheck.run(writingTo: $0) },
    "--microphone-check": { try await NoteCheck.microphone(writingTo: $0) },
    "--model-check": { try await SpeechCheck.model(writingTo: $0) },
    "--setup-check": { try await SetupCheck.run(writingTo: $0) },
    "--waiting-check": { try await WaitingCheck.run(writingTo: $0, delegate: delegate) },
    "--download-check": { try await SetupCheck.download(into: $0) },
    "--setup-pictures": { try await SetupPictures.write(to: $0) },
]
if arguments.count >= 3, let check = checks[arguments[1]] {
    Task { @MainActor in
        do { try await check(URL(fileURLWithPath: arguments[2])) } catch { NSLog("Fillm: check failed: \(error)") }
        exit(0)
    }
} else {
    app.delegate = delegate
}
app.run()
