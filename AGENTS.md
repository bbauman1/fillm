# Working on Fillm

Fillm is a native macOS menu bar app (Swift, SwiftPM, no Xcode project). It records the screen and microphone, lets you draw on the screen, transcribes on the Mac, and copies or pastes a transcript and pictures of key moments for coding agents. `README.md` describes what it does for users; read it first.

## Build and run

- macOS 26+ on Apple silicon, Xcode 26+ command line tools. It only builds on a Mac.
- `./scripts/build-app.sh` builds `build/Fillm.app` and installs it to /Applications. `INSTALL=0` only builds. Don't run it while a recording is in progress.
- `swift build` alone is fine for checking that the code compiles.
- Release builds refuse to make a DMG if `/Users/` or the user's name appears in the app, so never hardcode a home folder path.

## Checks

There are no unit tests. Each `scripts/*-check.sh` runs a copy of the app with its own bundle ID and settings, and prints PASS or FAIL lines:

- `setup-check.sh`: setup pages, drawn to `build/setup-check`
- `permission-check.sh`: behaviour with permissions off or taken away
- `shortcut-check.sh`: shortcuts, with made-up key events
- `draw-check.sh`: rough shapes and rectangles, drawn to `build/draw-check.png`
- `reopen-check.sh`: setup coming back after a quit
- `update-check.sh`: an old version updating itself from a feed on this Mac, with a key made for the check
- `waiting-check.sh`: recording while the speech model downloads (needs the model on the Mac)
- `style-check.sh`: how voice notes are written at each formality. `-rewrite YES` also asks Apple Intelligence, which takes a few seconds for each case
- `ink-check.sh`: what a drawing is called, and a picture of the ink in `build/ink-check.png`
- `shot-check.sh`: the screenshot editor with made-up clicks and keys (drawing, notes, undo, the saved picture), and a picture of the result in `build/shot-check.png`. It takes no screenshot and leaves the clipboard alone
- `films.sh`: short films and stills of the recording bar, drawing, picking an area, the screenshot editor and a voice note, in light and dark, over a made-up window, written to `build/films`. For pull requests and the README. It needs Screen Recording for the copy it runs, and records only its own made-up screen
- `parts-check.sh`: pausing (with made-up frames, so nothing is recorded), positions when only an area is recorded, the transcript's lines for apps, pauses and areas, and that the pill goes on to the result while an alert is open
- `speed-check.sh`: how long the speech model takes to load and to transcribe made-up voice files, and how long you wait after the last word, with and without starting on it early. `-rewrite YES` also times the Apple Intelligence rewrite. It prints times, not PASS or FAIL, and needs the speech model on the Mac
- `window-check.sh`: the recording bar in every size and place, drawn to `build/window-check`. It needs `backdrop-light.png` and `backdrop-dark.png` there, and Screen Recording for the copy it runs

Run the ones that touch what you changed. Some briefly show the recording bar on screen. Don't run anything that records, pastes or uses the clipboard on someone's Mac without asking them first, because it can disturb what they're doing.

## Layout

- `Sources/Fillm/`: the app, in one folder for each part.
  - `App/`: the entry points `main.swift` and `AppDelegate.swift`, `Settings.swift`, `Permissions.swift`, `ScreenAccess.swift`, `Updates.swift` (Sparkle), and `Timing.swift` (timers and waits on the main actor, and the times that go to the log once a recording or voice note is done)
  - `Recording/`: `Recorder.swift` (an actor on the queue that ScreenCaptureKit delivers to), `RecordingSession.swift`, `Microphone.swift` and `VoiceNote.swift` (voice notes), `Microphones.swift` (which microphone is used), `Overlay.swift` (ink and cursor ring), `CleanShape.swift` (what a rough stroke was meant to be), `InkShape.swift` (the ink's outline, and naming circles, arrows and the like), `FrontWatch.swift` (which app and window is in front while recording, and pauses), `CaptureFilter.swift`, `AudioSilencer.swift`, `EventLog.swift`, `RecordingLibrary.swift`, `Screenshot.swift` (taking, saving and copying a screenshot)
  - `Output/`: `Output.swift`, `Transcript.swift`, `Keyframes.swift`, `Compact.swift`, `Motion.swift`, `MotionStrip.swift`, `Storyboard.swift`, `PasteStyle.swift`, `AutoPaste.swift`, `Selection.swift` (the selected text of the app in front, for changing it by voice)
  - `Writing/`: `WritingStyle.swift` (formality and the rules that tidy what was said) and `Rewriter.swift` (the rewrite with Apple Intelligence and what it must not change, and changing selected text by voice)
  - `Speech/`: `LiveTranscriber.swift`, `CohereBackend.swift`, `AppleBackends.swift`, `CohereModel.swift` and `CohereFiles.swift` (pinned model download with checksums), `SpeechCutter.swift`, `SpeechSound.swift`, `SpeechModel.swift`, `SpeechLanguage.swift`, `SpeechStatus.swift`
  - `UI/`: `RecordingBar.swift` (bar model and panel), `BarView.swift` (recording bar and result pill), `SetupModel.swift`, `SetupWindow.swift`, `SetupView.swift`, `SettingsWindow.swift`, `SettingsPanes.swift`, `WritingPane.swift`, `Form.swift` (settings rows and sections), `ShortcutField.swift`, `ShortcutBox.swift`, `AreaPicker.swift` (picking a window or an area to record or take a picture of), `ShotEditor.swift` (drawing and typing on a screenshot), `SpeechPill.swift`, `Counter.swift` (the timer, whose digits roll like SwiftUI numeric text), `Kit.swift` (springs, observation, shared helpers), `Controls.swift` (glass panes and buttons), `MenuBarIcon.swift`, `Look.swift`
  - `Shortcuts/`: `HotKeys.swift`, `Shortcuts.swift`, `LoneKey.swift` (modifier keys by themselves), `DrawKey.swift`
  - `Checks/`: the code behind the check scripts
  - `App/OldName.swift`: moves settings and recordings over from when the app was called Agent Recorder. Keep it.
- `Resources/`: Info.plist, entitlements, icons, and `Acknowledgements.txt` (update it when adding a dependency)
- `scripts/`: build, release, publish, checks, and `art/` (draws the app icon and DMG background)
- `evals/`: measures how well agents understand each output format; see `evals/README.md`. Changes to the output should be checked here.

## Conventions

- Everything stays on the Mac, the Apple Intelligence rewrite too. No network calls except the speech model download and the daily look for an update, and no analytics or accounts. Don't add any without the maintainer agreeing.
- Swift 6 language mode with strict concurrency. The app is AppKit throughout, with no SwiftUI. The windows use Liquid Glass. macOS only draws real glass in the key window and gives the others a frosted kind, so `FloatingPanel`, which is never key, answers `_hasActiveAppearanceIgnoringKeyFocus` with true. That is a private AppKit method: if it goes away, the bar is frosted again and nothing else breaks.
- The build has no warnings. Keep it that way.
- Concurrency: UI types are `@MainActor`, and models that views read are `@Observable`. State shared between threads sits in a `Mutex`. Work that must stay off the main thread is `@concurrent`, as a plain `async` function runs on its caller's actor here. Don't reach for `@unchecked Sendable` or `nonisolated(unsafe)` without a comment that says why it's safe.
- Keep dependencies few and pinned to exact versions.
- Commit messages are one plain sentence about what changes for the user, like "Double-tap right ⌘ for a voice note, and tap it once to stop". No prefixes like `feat:`.
- User-facing text is short, plain and friendly.
- Update `README.md` when behaviour, shortcuts or settings change.

## Releasing (maintainer only)

`scripts/release.sh` makes a signed, notarized DMG and `scripts/publish.sh` puts it on GitHub Releases. For each release, raise both `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist` (updates compare the second one), and write `docs/release-notes/<version>.md`. Both scripts need the maintainer's Apple Developer ID, and publishing needs the private key for updates (see the top of `publish.sh`). Never change `SUPublicEDKey`: people who have Fillm couldn't update anymore. Both are only run when the maintainer asks.
