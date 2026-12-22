import AppKit
import AVFoundation
import Carbon
import ScreenCaptureKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private(set) var session: RecordingSession?
    private(set) var voiceNote: VoiceNoteSession?
    private var voiceNoteKey = VoiceNoteKey()
    private var busy = false
    /// Shows where the last recording went.
    private(set) var resultBar: FloatingBar?
    private(set) var setup: SetupWindow?
    private var settingsWindow: NSWindow?
    /// Why the recording stopped by itself.
    private var stopError: (any Error)?
    /// Set until the recording runs, which takes long if macOS is asking something.
    private var startingSince: Date?
    /// It ended before it had really started.
    private var endsAtOnce = false
    /// Checks answer these themselves.
    var ask: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if isOnDiskImage { return explainMoving() }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateIcon()
        if Settings.shared.isInvisible { statusItem.isVisible = false }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        registerHotKeys()

        cleanUp()
        // The app can stay open for weeks.
        Timer.onMain(every: 6 * 3600) { [weak self] in self?.cleanUp() }
        AudioSilencer.shared.recover()
        // From the very first time on, so that it's there when setup is done.
        CohereModel.shared.load()
        SpeechModel.shared.load()
        Updates.shared.isBusy = { [weak self] in self.map { $0.busy || $0.session != nil || $0.voiceNote != nil } ?? false }
        Updates.shared.start()
        if !Settings.shared.setupDone {
            showSetup(SetupStep(rawValue: Settings.shared.setupStep) ?? .welcome)
        }
    }

    func registerHotKeys() {
        func onTap(_ run: @escaping (AppDelegate) -> Void) -> (LoneKey.Action) -> Void {
            { [weak self] action in
                guard let self else { return }
                switch action {
                case .press, .tap: run(self)
                case .hold, .release, .cancel: break
                }
            }
        }
        Shortcuts.shared.start([
            .record: onTap { $0.toggleRecording() }, .draw: onTap { $0.session?.toggleDraw() }, .clear: onTap { $0.session?.clearInk() },
            .voiceNote: { [weak self] in self?.voiceNoteAction($0) },
        ])
    }

    private func voiceNoteAction(_ action: LoneKey.Action) {
        switch voiceNoteKey.step(action, isRunning: voiceNote != nil && !busy, canStart: !busy && session == nil) {
        case .start: startVoiceNote()
        case .stop: stopVoiceNote()
        case .discard:
            guard let v = voiceNote else { return }
            voiceNote = nil
            updateIcon()
            v.discard()
        case nil: break
        }
    }

    private func cleanUp() {
        Task.detached(priority: .utility) { Output.cleanupOld() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AudioSilencer.shared.endNow()
    }

    /// Opening the app again (Spotlight, Raycast, Dock) toggles recording.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if voiceNote != nil { stopVoiceNote() } else if let setup, session == nil { setup.show() } else { toggleRecording() }
        return false
    }

    // MARK: Setup

    /// Permissions would go to the copy on the disk image, which is gone once that's ejected.
    private var isOnDiskImage: Bool {
        let path = Bundle.main.bundlePath
        return path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/")
    }

    private func explainMoving() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Move Fillm to Applications first"
        alert.informativeText = "Drag it into the Applications folder, then open it from there."
        alert.addButton(withTitle: "Quit")
        alert.runModal()
        NSApp.terminate(nil)
    }

    func showSetup(_ step: SetupStep) {
        if let setup {
            setup.model.step = step
            return setup.show()
        }
        let model = SetupModel(step: step)
        model.onDone = { [weak self] in
            // It comes back by itself if a permission is missing when recording.
            Settings.shared.setupDone = true
            Settings.shared.setupStep = 0
            self?.setup?.window.close()
        }
        // Closing it doesn't mean it's done: macOS also closes it for its "Quit & Reopen", before quitting.
        let window = SetupWindow(model: model) { [weak self] in self?.setup = nil }
        setup = window
        // Until it's done it comes back on this page, however the app was quit.
        Settings.shared.setupDone = false
        Settings.shared.setupStep = step.rawValue
        window.show()
    }

    /// Setup follows the recordings that are made on its last page.
    private var guide: SetupModel? { setup.map(\.model).flatMap { $0.step == .record ? $0 : nil } }

    /// It starts over if nothing came of the recording.
    private func guideIsDone(_ done: Bool, copied: Bool = false) {
        guard let setup, let guide, guide.guide != .start else { return }
        guide.guide = done ? .done : .start
        guide.isCopied = copied
        setup.comeBack()
    }

    private func updateIcon(finishing: Bool = false) {
        statusItem?.button?.image = (session != nil || voiceNote != nil) && !finishing ? MenuBarIcon.recording : MenuBarIcon.idle
        statusItem?.button?.toolTip = finishing ? "Finishing…" : "Fillm"
    }

    /// For checks: what's on screen right now.
    var state: String {
        (session != nil ? "recording " : "") + (voiceNote != nil ? "note " : "") + (busy ? "busy " : "") + (setup.map { "setup:\($0.model.step) " } ?? "") + (resultBar != nil ? "result" : "")
    }

    func closeEverything() {
        resultBar?.close()
        setup?.window.close()
    }

    /// The menu's texts, as it would open now.
    var menuTitles: [String] {
        let menu = NSMenu()
        menuNeedsUpdate(menu)
        return menu.items.map(\.title)
    }

    // MARK: Recording

    @objc func toggleRecording() {
        if session != nil { stopRecording() } else if !busy, voiceNote == nil { startRecording() }
    }

    private func startRecording() {
        let permissions = Permissions.now
        guard permissions.screen, permissions.microphone != .notDetermined else { return showSetup(.permissions) }
        if permissions.microphone == .authorized { Settings.shared.recordWithoutVoice = false }
        // Whoever is in setup was just told.
        if !permissions.canHear, guide == nil, !confirmWithoutVoice(permissions) { return }
        busy = true
        stopError = nil
        endsAtOnce = false
        startingSince = Date()
        resultBar?.close()
        resultBar = nil
        let s = RecordingSession(microphone: permissions.canHear)
        s.onStopRequested = { [weak self] in self?.stopRecording() }
        s.onFatalError = { [weak self] error in
            guard let self, self.session != nil else { return }
            // Stopping it from the menu bar of macOS is not a failure.
            if (error as? SCStreamError)?.code != .userStopped { self.stopError = error }
            if self.startingSince != nil { self.endsAtOnce = true } else { self.stopRecording() }
        }
        s.onWait = { [weak self] in self?.guideIsDone(true) }
        s.onStroke = { [weak self, weak s] in
            Task { @MainActor in
                // It's dropped if it was only a double-click.
                try? await Task.sleep(for: .milliseconds(500))
                if let s, s.hasMark, self?.session === s { self?.guide?.drew() }
            }
        }
        session = s
        updateIcon()
        // Before what's on the screen is looked at, so that setup isn't in the video.
        if let guide { guide.begin(); setup?.makeRoom(on: s.screen) }
        Task { @MainActor in
            do {
                try await s.start()
            } catch {
                guard session === s else { return } // given up on
                startingSince = nil
                session = nil
                updateIcon()
                busy = false
                guideIsDone(false)
                return showError("Couldn't start recording", error)
            }
            guard session === s else { return await s.discard() }
            startingSince = nil
            busy = false
            if endsAtOnce { stopRecording() }
        }
    }

    private func stopRecording() {
        guard let s = session else { return }
        if let startingSince {
            // Not on a double press, only if it's stuck.
            if Date().timeIntervalSince(startingSince) > 2 { giveUp(s) }
            return
        }
        guard !busy else { return }
        busy = true
        updateIcon(finishing: true)
        let target = AutoPaste.currentTarget()
        // The first time, you may be anywhere, so it only goes where you can type.
        let mayPaste = guide == nil || AutoPaste.isTyping(in: target)
        Task { @MainActor in
            let recording = await s.stop()
            if s.isCanceled {
                s.bar.close()
                session = nil
                updateIcon()
                busy = false
                return guideIsDone(false)
            }
            var outcome = AutoPaste.Outcome.copiedOnly, asText = false
            if let recording {
                asText = Settings.shared.pasteStyle.usesText(for: target?.bundleIdentifier)
                Output.copyToClipboard(recording, asText: asText, limit: PasteStyle.maxFiles(for: target?.bundleIdentifier))
                if mayPaste { outcome = await AutoPaste.paste(into: target, onlyIfInFront: s.waited) }
                if asText, case .pasted = outcome, Settings.shared.pasteStyle == .automatic { restoreFiles(of: recording) }
            }
            session = nil
            updateIcon()
            busy = false
            guideIsDone(recording != nil, copied: true)
            guard let recording else {
                s.bar.close()
                showError("Nothing was recorded", stopError ?? RecorderError.writer("The video could not be saved. Check that your disk isn't full, then try again."))
                return
            }
            showResult(recording, outcome, asText: asText, problem: s.transcriptionProblem, in: s.bar)
            if let stopError {
                showError("The recording stopped early", RecorderError.writer("What you recorded until then was copied.\n\n\(stopError.localizedDescription)"))
            }
        }
    }

    // MARK: Voice notes

    @objc func toggleVoiceNote() {
        if voiceNote != nil { stopVoiceNote() } else if !busy, session == nil { startVoiceNote() }
    }

    /// Never looks at the screen, so it doesn't need Screen Recording.
    private func startVoiceNote() {
        let permissions = Permissions.now
        if permissions.microphone == .notDetermined {
            if Permissions.pretended != nil { return Permissions.turnOn(.microphone) }
            busy = true
            Task { @MainActor in
                let allowed = await AVCaptureDevice.requestAccess(for: .audio)
                busy = false
                if allowed { startVoiceNote() }
            }
            return
        }
        guard permissions.canHear else { return explainNoMicrophone(permissions) }
        resultBar?.close()
        resultBar = nil
        let v = VoiceNoteSession()
        v.onStopRequested = { [weak self] in self?.stopVoiceNote() }
        do { try v.start() } catch { return showError("Couldn't start the voice note", error, needsScreen: false) }
        voiceNote = v
        updateIcon()
    }

    private func stopVoiceNote() {
        guard let v = voiceNote, !busy else { return }
        busy = true
        updateIcon(finishing: true)
        let target = AutoPaste.currentTarget()
        Task { @MainActor in
            let (note, problem) = await v.stop()
            var outcome = AutoPaste.Outcome.copiedOnly
            if let note {
                note.copy()
                outcome = await AutoPaste.paste(into: target, onlyIfInFront: v.waited)
            }
            voiceNote = nil
            updateIcon()
            busy = false
            if v.isCanceled { return v.bar.close() }
            adopt(v.bar, voiceNote: true)
            v.bar.show(note, file: v.file, outcome: outcome, problem: problem)
        }
    }

    private func explainNoMicrophone(_ permissions: Permissions) {
        let alert = NSAlert(), off = permissions.microphoneIsOff
        alert.messageText = off ? "Fillm can't hear you" : "No microphone found"
        alert.informativeText = permissions.microphone == .restricted ? "The microphone isn't allowed on this Mac. Ask whoever manages it."
            : off ? "The microphone is turned off for Fillm in System Settings." : "Plug one in, then try again."
        if permissions.microphone == .denied { alert.addButton(withTitle: "Open System Settings") }
        alert.addButton(withTitle: permissions.microphone == .denied ? "Cancel" : "OK")
        NSApp.activate(ignoringOtherApps: true)
        if ask(alert) == .alertFirstButtonReturn, permissions.microphone == .denied { Permissions.turnOn(.microphone) }
    }

    private func giveUp(_ s: RecordingSession) {
        s.abandon()
        session = nil
        startingSince = nil
        busy = false
        updateIcon()
        guideIsDone(false)
    }

    /// Puts the files on the clipboard once the terminal has read the text, so that
    /// pasting again works in any app.
    private func restoreFiles(of recording: Recording) {
        let count = Output.pasteboard.changeCount
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            // Not if something else was copied since.
            if Output.pasteboard.changeCount == count { Output.copyToClipboard(recording, asText: false) }
        }
    }

    private func showResult(_ recording: Recording, _ outcome: AutoPaste.Outcome, asText: Bool, problem: String? = nil, in bar: FloatingBar) {
        adopt(bar)
        bar.show(recording, outcome: outcome, asText: asText, problem: problem)
    }

    private func adopt(_ bar: FloatingBar, voiceNote: Bool = false) {
        resultBar?.close()
        resultBar = bar
        bar.onProblem = { [weak self] in self?.explain($0, voiceNote: voiceNote) }
        bar.onClose = { [weak self, weak bar] in if self?.resultBar === bar { self?.resultBar = nil } }
    }

    private static func sentence(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() + (s.hasSuffix(".") ? "" : ".") }

    private func explain(_ problem: String, voiceNote: Bool = false) {
        let permissions = Permissions.now
        let off: Permissions.Kind? = permissions.microphone != .authorized ? .microphone : nil
        let alert = NSAlert()
        alert.messageText = voiceNote ? "Your voice wasn't made into text" : "Your voice isn't in this recording"
        alert.informativeText = Self.sentence(problem) + (voiceNote ? "" : "\n\nYour agent still gets the pictures, drawings and clicks, and a note that your voice is missing.")
        alert.addButton(withTitle: "OK")
        if off != nil { alert.addButton(withTitle: "Turn It On…") }
        NSApp.activate(ignoringOtherApps: true)
        if ask(alert) == .alertSecondButtonReturn, let off { Permissions.turnOn(off) }
    }

    /// True if it should record without a microphone.
    private func confirmWithoutVoice(_ permissions: Permissions) -> Bool {
        let off = permissions.microphoneIsOff
        if off, Settings.shared.recordWithoutVoice { return true }
        // Where the recording is pasted later.
        let front = AutoPaste.currentTarget()
        let alert = NSAlert()
        alert.messageText = off ? "Fillm can't hear you" : "No microphone found"
        alert.informativeText = (permissions.microphone == .restricted ? "The microphone isn't allowed on this Mac. Ask whoever manages it."
            : off ? "The microphone is turned off for Fillm in System Settings." : "Plug one in, or record without your voice.")
            + (off ? " Without it, your agent gets pictures, drawings and clicks, but not what you say." : "")
        if permissions.microphone == .denied { alert.addButton(withTitle: "Open System Settings") }
        alert.addButton(withTitle: "Record Without Voice")
        alert.addButton(withTitle: "Cancel")
        if off {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Always record without voice while it's off"
        }
        NSApp.activate(ignoringOtherApps: true)
        let answer = ask(alert).rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        let title = alert.buttons.indices.contains(answer) ? alert.buttons[answer].title : ""
        if title == "Open System Settings" { Permissions.turnOn(.microphone) }
        guard title == "Record Without Voice" else { return false }
        if alert.suppressionButton?.state == .on { Settings.shared.recordWithoutVoice = true }
        front?.activate()
        return true
    }

    private func showError(_ title: String, _ error: any Error, needsScreen: Bool = true) {
        let allowed = Permissions.now.screen || !needsScreen, declined = (error as? SCStreamError)?.code == .userDeclined
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription + (allowed && !declined ? "" : "\n\nScreen Recording is turned off for Fillm in System Settings.")
        alert.addButton(withTitle: "OK")
        if !allowed || declined { alert.addButton(withTitle: "Turn It On…") }
        NSApp.activate(ignoringOtherApps: true)
        guard ask(alert) == .alertSecondButtonReturn else { return }
        // If macOS still tells us it's on, setup would too.
        if allowed { Permissions.openSettings(.screen) } else { showSetup(.permissions) }
    }

    @objc private func fixPermissions() { showSetup(.permissions) }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        Shortcuts.shared.refresh()
        menu.removeAllItems()
        func shortcut(_ title: String, _ action: Selector, _ key: Shortcuts.Action) {
            let i = item(title, action), keys = Shortcuts.shared.current(key)
            if let menuKey = keys?.menuKey {
                i.keyEquivalent = menuKey.key
                i.keyEquivalentModifierMask = menuKey.modifiers
            } else if let keys {
                i.badge = NSMenuItemBadge(string: key == .voiceNote && voiceNote == nil ? "hold \(keys.label)" : keys.label)
            }
            menu.addItem(i)
        }
        if let missing = Permissions.now.missing {
            let fix = item(missing, #selector(fixPermissions))
            fix.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Warning")
            menu.addItem(fix)
            menu.addItem(.separator())
        }
        if voiceNote == nil { shortcut(session == nil ? "Start Recording" : "Stop Recording", #selector(toggleRecording), .record) }
        if session == nil { shortcut(voiceNote == nil ? "Start Voice Note" : "Stop Voice Note", #selector(toggleVoiceNote), .voiceNote) }
        if session != nil {
            shortcut("Draw", #selector(toggleDraw), .draw)
            shortcut("Clear Drawing", #selector(clearInk), .clear)
        }

        let recordings = RecordingLibrary.recent()
        if !recordings.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "Recent"))
            recordings.prefix(5).forEach { menu.addItem(recent($0)) }
            let more = NSMenu()
            recordings.dropFirst(5).forEach { more.addItem(recent($0)) }
            if more.items.isEmpty {
                menu.addItem(item("All Recordings…", #selector(showAll)))
            } else {
                more.addItem(.separator())
                more.addItem(item("All Recordings…", #selector(showAll)))
                let i = NSMenuItem(title: "Earlier", action: nil, keyEquivalent: "")
                i.submenu = more
                menu.addItem(i)
            }
        }

        menu.addItem(.separator())
        if let speech = SpeechStatus.now {
            if case .busy = speech.kind {
                let model = NSMenuItem(title: speech.text, action: nil, keyEquivalent: "")
                model.isEnabled = false
                menu.addItem(model)
            } else if speech.canRetry {
                menu.addItem(item("Speech Model Not Ready. Try Again", #selector(retrySpeechModel)))
            }
        }
        let paste = item("Paste When I Stop", #selector(toggleAutoPaste))
        paste.state = Settings.shared.autoPaste ? .on : .off
        menu.addItem(paste)
        if !busy, session == nil, voiceNote == nil, let title = Updates.shared.title { menu.addItem(item(title, #selector(installUpdate))) }
        let settings = item("Settings…", #selector(openSettings))
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Fillm", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    /// An earlier recording, with what you can do with it.
    private func recent(_ recording: RecordingLibrary.Item) -> NSMenuItem {
        let actions = NSMenu()
        for (title, action) in [("Copy Again", #selector(copyAgain(_:))), ("Open", #selector(openRecording(_:))),
                                ("Show in Finder", #selector(reveal(_:))), ("Save…", #selector(saveRecording(_:)))]
            where recording.note == nil || title != "Save…" {
            let i = item(title, action)
            i.representedObject = recording
            actions.addItem(i)
        }
        let i = NSMenuItem(title: recording.title, action: nil, keyEquivalent: "")
        i.submenu = actions
        return i
    }

    @objc private func openSettings() {
        SpeechModel.shared.load()
        // Made anew, to show what's set now.
        settingsWindow?.close()
        let model = SettingsModel()
        model.onSetup = { [weak self] in self?.showSetup(.welcome) }
        model.onKeepDays = { [weak self] in self?.cleanUp() }
        settingsWindow = ClosableWindow(SettingsTabs(model))
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        return i
    }

    @objc private func installUpdate() { Updates.shared.update() }
    @objc private func retrySpeechModel() { SpeechStatus.retry() }
    @objc private func toggleDraw() { session?.toggleDraw() }
    @objc private func clearInk() { session?.clearInk() }

    /// Remakes the files of an earlier recording, which takes a second or two.
    private func withRecording(_ sender: NSMenuItem, _ body: @escaping @MainActor (Recording) -> Void) {
        guard let item = sender.representedObject as? RecordingLibrary.Item else { return }
        Task { @MainActor in
            do { body(try await RecordingLibrary.open(item)) } catch { showError("Couldn't open that recording", error) }
        }
    }

    @objc private func copyAgain(_ sender: NSMenuItem) {
        if let item = sender.representedObject as? RecordingLibrary.Item, let note = item.note {
            note.copy()
            guard session == nil, voiceNote == nil else { return }
            let bar = FloatingBar(screen: NSScreen.main ?? NSScreen.screens[0], voiceNote: true, onStop: {})
            adopt(bar, voiceNote: true)
            bar.show(note, file: item.file, outcome: .copiedOnly)
            return bar.show()
        }
        let app = AutoPaste.currentTarget()?.bundleIdentifier
        withRecording(sender) { r in
            let asText = Settings.shared.pasteStyle.usesText(for: app)
            Output.copyToClipboard(r, asText: asText, limit: PasteStyle.maxFiles(for: app))
            // Shows that it's done, and offers the other ways to copy.
            // Not over the controls of a recording.
            guard self.session == nil, self.voiceNote == nil else { return }
            let bar = FloatingBar(screen: NSScreen.main ?? NSScreen.screens[0], onStop: {})
            self.showResult(r, .copiedOnly, asText: asText, in: bar)
            bar.show()
        }
    }

    @objc private func openRecording(_ sender: NSMenuItem) {
        if let item = sender.representedObject as? RecordingLibrary.Item { VideoPreview.shared.show(item.file) }
    }

    @objc private func reveal(_ sender: NSMenuItem) {
        if let item = sender.representedObject as? RecordingLibrary.Item { NSWorkspace.shared.activateFileViewerSelecting([item.file]) }
    }

    @objc private func saveRecording(_ sender: NSMenuItem) {
        withRecording(sender) { $0.save() }
    }

    @objc private func showAll() { NSWorkspace.shared.open(Output.cacheRoot) }

    @objc private func toggleAutoPaste() {
        Settings.shared.autoPaste.toggle()
        if Settings.shared.autoPaste, !Permissions.canPaste { Permissions.turnOn(.accessibility) }
    }
}
