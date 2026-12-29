import AppKit
import AVFoundation
import Carbon
import ScreenCaptureKit
import os

let appLog = Logger(subsystem: "app.fillm.mac", category: "app")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private(set) var session: RecordingSession?
    private(set) var voiceNote: VoiceNoteSession?
    private var voiceNoteKey = VoiceNoteKey()
    private var busy = false
    private var picker: AreaPicker?
    private(set) var shot: ShotEditor?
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
    var ask: (NSAlert) -> NSApplication.ModalResponse = {
        $0.window.collectionBehavior.formUnion([.canJoinAllSpaces, .fullScreenAuxiliary])
        return $0.runModal()
    }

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
        Updates.shared.isBusy = { [weak self] in self.map { $0.busy || $0.session != nil || $0.voiceNote != nil || $0.shot != nil } ?? false }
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
            .area: onTap { $0.pickArea() }, .screenshot: onTap { $0.takeScreenshot() }, .pause: onTap { $0.togglePause() }, .edit: onTap { $0.toggleEdit() }, .pasteAgain: onTap { $0.pasteAgain() },
        ])
    }

    private func voiceNoteAction(_ action: LoneKey.Action) {
        let step = voiceNoteKey.step(action, isRunning: voiceNote != nil && !busy, canStart: !busy && session == nil && shot == nil)
        if let step { appLog.notice("voice note key \(String(describing: action), privacy: .public): \(String(describing: step), privacy: .public)") }
        switch step {
        case .start: startVoiceNote()
        case .stop: stopVoiceNote()
        case .discard: discardVoiceNote()
        case nil: break
        }
    }

    private func discardVoiceNote() {
        guard let v = voiceNote, !busy else { return }
        voiceNote = nil
        updateIcon()
        v.discard()
    }

    private func cleanUp() {
        guard session == nil, voiceNote == nil else { return }
        Task.detached(priority: .utility) { Output.cleanupOld() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AudioSilencer.shared.endNow()
    }

    /// Opening the app again (Spotlight, Raycast, Dock) toggles recording.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        appLog.notice("opened again")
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
        (session != nil ? "recording " : "") + (session?.isPaused == true ? "paused " : "") + (picker != nil ? "picking " : "") + (shot != nil ? "shot " : "") + (voiceNote != nil ? "note " : "") + (busy ? "busy " : "") + (setup.map { "setup:\($0.model.step) " } ?? "") + (resultBar != nil ? "result" : "")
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
        appLog.notice("recording toggled while \(self.state, privacy: .public)")
        picker?.cancel()
        if session != nil { stopRecording() } else if !busy, voiceNote == nil, shot == nil { startRecording() }
    }

    @objc func pickArea() {
        appLog.notice("area asked while \(self.state, privacy: .public)")
        if let picker { return picker.cancel() }
        guard session == nil, voiceNote == nil, shot == nil, !busy else { return }
        let permissions = Permissions.now
        guard permissions.screen, permissions.microphone != .notDetermined else { return showSetup(.permissions) }
        resultBar?.close()
        resultBar = nil
        let mouse = NSEvent.mouseLocation
        let picker = AreaPicker(screen: NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0])
        self.picker = picker
        picker.pick { [weak self] choice in
            guard let self else { return }
            self.picker = nil
            if let choice, self.session == nil, self.voiceNote == nil, !self.busy { self.startRecording(only: choice) }
        }
    }

    @objc func takeScreenshot() {
        appLog.notice("screenshot asked while \(self.state, privacy: .public)")
        if let shot { return shot.finishNow() }
        if let picker { return picker.cancel() }
        guard session == nil, voiceNote == nil, !busy else { return }
        guard Permissions.now.screen else { return showSetup(.permissions) }
        resultBar?.close()
        resultBar = nil
        let target = AutoPaste.currentTarget(), mouse = NSEvent.mouseLocation
        let picker = AreaPicker(screen: NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0], hint: AreaPicker.picture, stays: true)
        self.picker = picker
        picker.pick { [weak self] choice in
            guard let self else { return }
            guard let choice else { return self.picker = nil }
            guard self.session == nil, self.voiceNote == nil, !self.busy else {
                picker.close()
                return self.picker = nil
            }
            self.busy = true
            Task { @MainActor in
                let screen = choice.screen
                let part = choice.area.map { CGRect(x: $0.minX, y: screen.frame.height - $0.maxY, width: $0.width, height: $0.height) }
                let picture = try? await Screenshot.capture(display: screen.displayID, part: part, scale: screen.backingScaleFactor)
                self.busy = false
                self.picker = nil
                guard let picture else {
                    picker.close()
                    return self.showError("Couldn't take the screenshot", RecorderError.writer("macOS didn't give Fillm a picture of the screen. Try again."))
                }
                self.edit(picture, of: choice, for: target)
                picker.close()
            }
        }
    }

    private func edit(_ picture: CGImage, of choice: AreaPicker.Choice, for target: NSRunningApplication?) {
        let editor = ShotEditor(screen: choice.screen, area: choice.area, picture: picture), screen = choice.screen
        shot = editor
        editor.show { [weak self] image, paste in self?.finish(image, paste: paste, into: target, on: screen) }
    }

    private func finish(_ image: CGImage?, paste: Bool, into target: NSRunningApplication?, on screen: NSScreen) {
        shot = nil
        guard let image else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            guard let saved = try? await Screenshot.save(image) else {
                return showError("Couldn't save the screenshot", RecorderError.writer("Check that your disk isn't full, then try again."), needsScreen: false)
            }
            let asText = Settings.shared.pasteStyle.usesText(for: target?.bundleIdentifier)
            saved.copy(asText: asText)
            let outcome = paste ? await AutoPaste.paste(into: target) : AutoPaste.Outcome.copiedOnly
            if asText, case .pasted = outcome, Settings.shared.pasteStyle == .automatic { restore(saved) }
            if case .pasted = outcome, Settings.shared.resultStay == .none { return }
            show(saved, outcome, asText: asText, on: screen)
        }
    }

    private func show(_ shot: Screenshot, _ outcome: AutoPaste.Outcome, asText: Bool, on screen: NSScreen? = nil) {
        let bar = FloatingBar(screen: screen ?? NSScreen.main ?? NSScreen.screens[0], onStop: {})
        adopt(bar)
        bar.show(shot, outcome: outcome, asText: asText)
        bar.show()
    }

    private func restore(_ shot: Screenshot) {
        let count = Output.pasteboard.changeCount
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if Output.pasteboard.changeCount == count { shot.copy(asText: false) }
        }
    }

    @objc func togglePause() {
        guard let session, !busy else { return }
        session.togglePause()
        appLog.notice("recording \(session.isPaused ? "paused" : "resumed", privacy: .public)")
    }

    private func startRecording(only picked: AreaPicker.Choice? = nil) {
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
        let s = RecordingSession(microphone: permissions.canHear, only: picked?.area == nil ? nil : picked)
        s.onStopRequested = { [weak self] in
            appLog.notice("the bar or the recorder asked to stop")
            self?.stopRecording()
        }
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
                (outcome, asText) = await deliver(recording, into: target, mayPaste: mayPaste, waited: s.waited)
                s.laps.lap("paste")
            }
            appLog.notice("recording done: \(s.laps.text, privacy: .public)")
            session = nil
            updateIcon()
            busy = false
            guideIsDone(recording != nil, copied: true)
            guard let recording else {
                s.bar.close()
                showError("Nothing was recorded", stopError ?? RecorderError.writer("The video could not be saved. Check that your disk isn't full, then try again."))
                return
            }
            showResult(recording, outcome, asText: asText, problem: s.transcriptionProblem, bundle: target?.bundleIdentifier, in: s.bar)
            if let stopError {
                showError("The recording stopped early", RecorderError.writer("What you recorded until then was copied.\n\n\(stopError.localizedDescription)"))
            }
        }
    }

    // MARK: Voice notes

    @objc func toggleVoiceNote() {
        appLog.notice("voice note toggled while \(self.state, privacy: .public)")
        if voiceNote != nil { stopVoiceNote() } else if !busy, session == nil, shot == nil { startVoiceNote() }
    }

    @objc func toggleEdit() {
        appLog.notice("edit toggled while \(self.state, privacy: .public)")
        if voiceNote != nil { return stopVoiceNote() }
        guard !busy, session == nil, picker == nil, shot == nil else { return }
        guard Permissions.canPaste else { return tell("Fillm can't read your selection yet", "Turn on Accessibility for Fillm") }
        if let why = Rewriter.whyNot { return tell("This needs Apple Intelligence", why) }
        let target = AutoPaste.currentTarget()
        busy = true
        Task { @MainActor in
            let selection = await Selection.read(in: target)
            busy = false
            guard session == nil, voiceNote == nil else { return }
            guard let selection else { return tell("Select some text first", "Then say what to change") }
            guard selection.text.split(whereSeparator: \.isWhitespace).count <= Rewriter.longestEdit else { return tell("That's too much text", "Select up to \(Rewriter.longestEdit) words") }
            startVoiceNote(editing: selection)
        }
    }

    private func tell(_ title: String, _ detail: String) {
        let bar = FloatingBar(screen: NSScreen.main ?? NSScreen.screens[0], voiceNote: true, onStop: {})
        adopt(bar, voiceNote: true)
        bar.say(title, detail)
        bar.show()
    }

    @objc func pasteAgain() {
        appLog.notice("paste again asked while \(self.state, privacy: .public)")
        guard session == nil, voiceNote == nil, !busy, picker == nil, shot == nil, let item = RecordingLibrary.recent(1).first else { return }
        let target = AutoPaste.currentTarget(), app = target?.bundleIdentifier
        let quiet = Settings.shared.resultStay == .none
        busy = true
        Task { @MainActor in
            defer { busy = false }
            if let shot = item.shot {
                let asText = Settings.shared.pasteStyle.usesText(for: app)
                shot.copy(asText: asText)
                let outcome = await AutoPaste.paste(into: target, always: true)
                if asText, case .pasted = outcome, Settings.shared.pasteStyle == .automatic { restore(shot) }
                if case .pasted = outcome, quiet { return }
                return show(shot, outcome, asText: asText)
            }
            if let note = item.note {
                note.copy()
                let outcome = await AutoPaste.paste(into: target, always: true)
                if case .pasted = outcome, quiet { return }
                let bar = FloatingBar(screen: NSScreen.main ?? NSScreen.screens[0], voiceNote: true, onStop: {})
                adopt(bar, voiceNote: true)
                bar.show(note, file: item.file, outcome: outcome)
                return bar.show()
            }
            do {
                let recording = try await RecordingLibrary.open(item)
                let (outcome, asText) = await deliver(recording, into: target, always: true)
                if case .pasted = outcome, quiet { return }
                let bar = FloatingBar(screen: NSScreen.main ?? NSScreen.screens[0], onStop: {})
                showResult(recording, outcome, asText: asText, bundle: target?.bundleIdentifier, in: bar)
                bar.show()
            } catch {
                showError("Couldn't open that recording", error)
            }
        }
    }

    /// Never looks at the screen, so it doesn't need Screen Recording.
    private func startVoiceNote(editing selection: Selection? = nil) {
        let permissions = Permissions.now
        if permissions.microphone == .notDetermined {
            if Permissions.pretended != nil { return Permissions.turnOn(.microphone) }
            busy = true
            Task { @MainActor in
                let allowed = await AVCaptureDevice.requestAccess(for: .audio)
                busy = false
                if allowed { startVoiceNote(editing: selection) }
            }
            return
        }
        guard permissions.canHear else { return explainNoMicrophone(permissions) }
        picker?.cancel()
        resultBar?.close()
        resultBar = nil
        let v = VoiceNoteSession(editing: selection)
        v.onStopRequested = { [weak self] in
            appLog.notice("the bar or the microphone asked to stop")
            self?.stopVoiceNote()
        }
        v.onDiscardRequested = { [weak self] in self?.discardVoiceNote() }
        do { try v.start() } catch { return showError("Couldn't start the voice note", error, needsScreen: false) }
        voiceNote = v
        updateIcon()
    }

    private func stopVoiceNote() {
        guard let v = voiceNote, !busy else { return }
        busy = true
        updateIcon(finishing: true)
        let target = v.pasteTarget(inFront: AutoPaste.currentTarget())
        Task { @MainActor in
            let (note, problem) = await v.stop(for: target?.bundleIdentifier)
            var outcome = AutoPaste.Outcome.copiedOnly
            if let note {
                note.copy()
                outcome = await AutoPaste.paste(into: target, onlyIfInFront: v.waited || v.isEdit, always: v.isEdit)
                v.laps.lap("paste")
            }
            appLog.notice("voice note done: \(v.laps.text, privacy: .public)")
            voiceNote = nil
            updateIcon()
            busy = false
            if v.isCanceled { return v.bar.close() }
            adopt(v.bar, voiceNote: true)
            if let failure = v.failure { return v.bar.say(failure.title, failure.detail) }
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

    private func deliver(_ recording: Recording, into target: NSRunningApplication?, mayPaste: Bool = true,
                         waited: Bool = false, always: Bool = false) async -> (AutoPaste.Outcome, Bool) {
        let bundle = target?.bundleIdentifier
        guard let share = recording.share(for: bundle) else {
            let asText = recording.copy(for: bundle)
            let outcome = mayPaste ? await AutoPaste.paste(into: target, onlyIfInFront: waited, always: always) : .copiedOnly
            if asText, case .pasted = outcome, Settings.shared.pasteStyle == .automatic { restoreFiles(of: recording) }
            return (outcome, asText)
        }
        let board = Output.pasteboard
        let auto = mayPaste && (always || Settings.shared.autoPaste)
        share.copy(to: board, rich: !auto || !Permissions.canPaste || target == nil)
        guard auto else { return (.copiedOnly, share.pathsOnly) }
        let count = board.changeCount
        let field = Permissions.canPaste && !share.attachments.isEmpty ? target.flatMap(AutoPaste.focus) : nil
        let outcome = await AutoPaste.paste(into: target, onlyIfInFront: true, always: always, changeCount: count, field: field)
        guard case .pasted = outcome, let target else { return (outcome, share.pathsOnly) }
        if share.pathsOnly {
            if Settings.shared.pasteStyle == .automatic { restoreFiles(of: recording) }
        } else if !share.attachments.isEmpty {
            // Most chat composers take either files or text from a paste. Give the
            // first event time to read its text, then attach to that same editor.
            var destination = field
            let attached = await share.attach(to: board, after: count, stillFocused: {
                guard AutoPaste.isFrontmost(target) else { return false }
                guard let field else { return true }
                destination = AutoPaste.attachmentField(in: target, from: field, prompt: share.text)
                return destination != nil
            }) { files in
                let result = await AutoPaste.paste(into: target, onlyIfInFront: true, always: always, changeCount: files, field: destination)
                if case .pasted = result { return true }
                return false
            }
            if !attached {
                appLog.notice("recording attachment paste interrupted")
                return (.promptOnly, false)
            }
            appLog.notice("recording attachment paste dispatched")
        }
        return (outcome, share.pathsOnly)
    }

    private func restoreFiles(of recording: Recording) {
        let count = Output.pasteboard.changeCount
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            // Not if something else was copied since.
            if Output.pasteboard.changeCount == count { Output.copyToClipboard(recording, asText: false) }
        }
    }

    private func showResult(_ recording: Recording, _ outcome: AutoPaste.Outcome, asText: Bool, problem: String? = nil, bundle: String?, in bar: FloatingBar) {
        adopt(bar)
        bar.show(recording, outcome: outcome, asText: asText, problem: problem, bundle: bundle)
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
        onNextTurn { [weak self] in
            guard let self else { return }
            NSApp.activate(ignoringOtherApps: true)
            guard ask(alert) == .alertSecondButtonReturn else { return }
            // If macOS still tells us it's on, setup would too.
            if allowed { Permissions.openSettings(.screen) } else { showSetup(.permissions) }
        }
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
            fix.image = .symbol("exclamationmark.triangle.fill", 13)
            fix.image?.accessibilityDescription = "Warning"
            menu.addItem(fix)
            menu.addItem(.separator())
        }
        if voiceNote == nil { shortcut(session == nil ? "Start Recording" : "Stop Recording", #selector(toggleRecording), .record) }
        if voiceNote == nil, session == nil {
            shortcut("Record a Window or an Area…", #selector(pickArea), .area)
            shortcut(shot == nil ? "Take a Screenshot…" : "Copy the Screenshot", #selector(takeScreenshot), .screenshot)
        }
        if let session {
            shortcut(session.isPaused ? "Resume Recording" : "Pause Recording", #selector(togglePause), .pause)
            shortcut("Draw", #selector(toggleDraw), .draw)
            shortcut("Clear Drawing", #selector(clearInk), .clear)
        }
        if session == nil {
            let edits = voiceNote?.isEdit == true
            if !edits { shortcut(voiceNote == nil ? "Start Voice Note" : "Stop Voice Note", #selector(toggleVoiceNote), .voiceNote) }
            if voiceNote == nil || edits { shortcut(edits ? "Stop and Change the Text" : "Change Selected Text by Voice", #selector(toggleEdit), .edit) }
            if voiceNote == nil, !RecordingLibrary.recent(1).isEmpty { shortcut("Paste the Last One Again", #selector(pasteAgain), .pasteAgain) }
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
        let writing = Settings.shared.writingStyle, styles = NSMenu()
        for formality in Formality.allCases {
            let i = item(formality.title, #selector(pickFormality))
            i.tag = formality.rawValue
            i.state = writing.formality != formality ? .off : writing.isCustom ? .mixed : .on
            styles.addItem(i)
        }
        styles.addItem(.separator())
        styles.addItem(item("More in Settings…", #selector(openWriting)))
        let style = NSMenuItem(title: "Voice Note Style", action: nil, keyEquivalent: "")
        style.submenu = styles
        menu.addItem(style)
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

    @objc private func pickFormality(_ sender: NSMenuItem) {
        guard let formality = Formality(rawValue: sender.tag) else { return }
        var style = Settings.shared.writingStyle
        style.formality = formality
        style.marks = formality.marks
        Settings.shared.writingStyle = style
        settingsWindow?.close()
    }

    @objc private func openWriting() { showSettings(at: .writing) }
    @objc private func openSettings() { showSettings(at: nil) }

    private func showSettings(at pane: SettingsPane?) {
        SpeechModel.shared.load()
        // Made anew, to show what's set now.
        settingsWindow?.close()
        let model = SettingsModel()
        model.onSetup = { [weak self] in self?.showSetup(.welcome) }
        model.onKeepDays = { [weak self] in self?.cleanUp() }
        settingsWindow = ClosableWindow(SettingsTabs(model, pane: pane))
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
        if let item = sender.representedObject as? RecordingLibrary.Item, let shot = item.shot {
            let asText = Settings.shared.pasteStyle.usesText(for: AutoPaste.currentTarget()?.bundleIdentifier)
            shot.copy(asText: asText)
            guard session == nil, voiceNote == nil, self.shot == nil else { return }
            return show(shot, .copiedOnly, asText: asText)
        }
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
            let asText = r.copy(for: app)
            // Shows that it's done, and offers the other ways to copy.
            // Not over the controls of a recording.
            guard self.session == nil, self.voiceNote == nil else { return }
            let bar = FloatingBar(screen: NSScreen.main ?? NSScreen.screens[0], onStop: {})
            self.showResult(r, .copiedOnly, asText: asText, bundle: app, in: bar)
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
        if let shot = (sender.representedObject as? RecordingLibrary.Item)?.shot { return shot.save() }
        withRecording(sender) { $0.save() }
    }

    @objc private func showAll() { NSWorkspace.shared.open(Output.cacheRoot) }

    @objc private func toggleAutoPaste() {
        Settings.shared.autoPaste.toggle()
        if Settings.shared.autoPaste, !Permissions.canPaste { Permissions.turnOn(.accessibility) }
    }
}
