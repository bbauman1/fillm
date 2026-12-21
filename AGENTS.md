# Working on Fillm

Fillm is a native macOS menu bar app (Swift, SwiftPM, no Xcode project). It records the screen and microphone, lets you draw on the screen, transcribes on the Mac, and copies or pastes a transcript and pictures of key moments for coding agents. `README.md` describes what it does for users; read it first.

## Build and run

- macOS 15+ on Apple silicon, Xcode 26+ command line tools. It only builds on a Mac.
- `./scripts/build-app.sh` builds `build/Fillm.app` and installs it to /Applications. `INSTALL=0` only builds. Don't run it while a recording is in progress.
- `swift build` alone is fine for checking that the code compiles.
- Release builds refuse to make a DMG if `/Users/` or the user's name appears in the app, so never hardcode a home folder path.

## Checks

There are no unit tests. Each `scripts/*-check.sh` runs a copy of the app with its own bundle ID and settings, and prints PASS or FAIL lines:

- `setup-check.sh`: setup pages, drawn to `build/setup-check`
- `permission-check.sh`: behaviour with permissions off or taken away
- `shortcut-check.sh`: shortcuts, with made-up key events
- `reopen-check.sh`: setup coming back after a quit
- `waiting-check.sh`: recording while the speech model downloads (needs the model on the Mac)

Run the ones that touch what you changed. Some briefly show the recording bar on screen. Don't run anything that records, pastes or uses the clipboard on someone's Mac without asking them first, because it can disturb what they're doing.

## Layout

- `Sources/Fillm/`: the app. Entry points are `main.swift` and `AppDelegate.swift`.
  - Recording: `Recorder.swift`, `RecordingSession.swift`, `Overlay.swift` (ink and cursor ring), `EventLog.swift`
  - Output: `Output.swift`, `Keyframes.swift`, `Compact.swift`, `Motion.swift`, `MotionStrip.swift`, `Storyboard.swift`, `PasteStyle.swift`, `AutoPaste.swift`
  - Speech: `Transcriber.swift`, `CohereBackend.swift`, `CohereModel.swift` (pinned model download with checksums), `SpeechModel.swift`, `SpeechLanguage.swift`
  - UI: `HUD.swift` (recording bar and result pill), `Onboarding.swift`, `SettingsWindow.swift`, `MenuBarIcon.swift`, `Look.swift`
  - Shortcuts: `HotKeys.swift`, `Shortcuts.swift`, `LoneKey.swift` (modifier keys by themselves), `DrawKey.swift`
  - `*Check.swift`: the code behind the check scripts
  - `OldName.swift`: moves settings and recordings over from when the app was called Agent Recorder. Keep it.
- `Resources/`: Info.plist, entitlements, icons, and `Acknowledgements.txt` (update it when adding a dependency)
- `scripts/`: build, release, publish, checks, and `art/` (draws the app icon and DMG background)
- `evals/`: measures how well agents understand each output format; see `evals/README.md`. Changes to the output should be checked here.

## Conventions

- Everything stays on the Mac. No network calls except the speech model download, and no analytics, accounts or update checks. Don't add any without the maintainer agreeing.
- Swift 5 language mode, AppKit with SwiftUI for windows. Liquid Glass on macOS 26+, with a frosted fallback on macOS 15.
- Keep dependencies few and pinned to exact versions.
- Commit messages are one plain sentence about what changes for the user, like "Double-tap right ⌘ for a voice note, and tap it once to stop". No prefixes like `feat:`.
- User-facing text is short, plain and friendly.
- Update `README.md` when behaviour, shortcuts or settings change.

## Releasing (maintainer only)

`scripts/release.sh` makes a signed, notarized DMG and `scripts/publish.sh` puts it on GitHub Releases. Both need the maintainer's Apple Developer ID and are only run when the maintainer asks.
