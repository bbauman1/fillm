import AppKit
import AVFoundation
import ScreenCaptureKit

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
            ("2-privacy-downloading", .privacy, new, { _ in CohereModel.shared.pretend(.downloading(0.42, left: 55)) }),
            ("2-privacy-preparing", .privacy, new, { _ in CohereModel.shared.pretend(.preparing) }),
            ("2-privacy-no-internet", .privacy, new, { _ in CohereModel.shared.pretend(.failed("There's no internet connection. The download goes on once there is.")) }),
            ("3-permissions-no-internet", .permissions, half, { $0.askedForScreen = true; $0.showsListHint = true; CohereModel.shared.pretend(.failed("")) }),
            ("4-record", .record, all, { _ in }),
            ("4-record-downloading", .record, all, { _ in CohereModel.shared.pretend(.downloading(0.42, left: 130)) }),
            ("4-record-no-internet", .record, all, { _ in CohereModel.shared.pretend(.failed("There's no internet connection. The download goes on once there is.")) }),
            ("5-done", .record, all, { $0.guide = .done; $0.isCopied = true }),
            ("5-done-downloading", .record, all, { $0.guide = .done; CohereModel.shared.pretend(.downloading(0.7, left: 40)) }),
        ]
        for (mode, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: name)
            let suffix = mode
            let only = UserDefaults.standard.string(forKey: "only")
            var backdrop: NSWindow?
            if let screen = NSScreen.main, let image = NSImage(contentsOf: folder.appendingPathComponent("backdrop-\(mode).png")) {
                let back = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
                back.isReleasedWhenClosed = false
                let view = NSImageView(image: image)
                view.imageScaling = .scaleAxesIndependently
                back.contentView = view
                back.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
                back.ignoresMouseEvents = true
                back.orderFrontRegardless()
                backdrop = back
            }
            defer { backdrop?.orderOut(nil) }
            func shoot(_ window: ClosableWindow, _ name: String) async throws {
                if let only, !name.contains(only) { return window.close() }
                window.looksActive = true
                // Behind everything, so that it isn't in the way. The picture is of the window alone.
                window.level = .normal
                window.orderBack(nil)
                window.becomeKey()
                window.becomeMain()
                try await Task.sleep(for: .milliseconds(450))
                let url = folder.appendingPathComponent("onboarding-settings-\(name)-\(suffix).png")
                // Another build than the installed one isn't allowed to, and asking would put macOS's prompt on the screen.
                if let backdrop, let screen = NSScreen.main, let id = screen.displayID, CGPreflightScreenCaptureAccess() {
                    window.center()
                    try await Task.sleep(for: .milliseconds(150))
                    try await Shots.take([CGWindowID(backdrop.windowNumber), CGWindowID(window.windowNumber)], window.frame.insetBy(dx: -30, dy: -30), frame: screen.frame, id: id, to: url)
                } else if CGPreflightScreenCaptureAccess() { try await picture(of: CGWindowID(window.windowNumber), to: url) } else { try drawing(of: window, to: url) }
                window.close()
            }
            for (name, step, permissions, change) in states {
                SpeechModel.shared.pretend(.ready)
                CohereModel.shared.pretend(step == .welcome ? .downloading(0.08, left: 100) : .ready)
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
                window.contentView = CornerGuide(model: model)
                window.center()
                try await shoot(window, "corner-" + name)
            }
            for (name, state) in [("downloading", CohereModel.State.downloading(0.42, left: 55)), ("failed", .failed("There's no internet connection. The download goes on once there is.")), ("removed", .off)] {
                CohereModel.shared.pretend(state)
                try await shoot(ClosableWindow(SettingsTabs(SettingsModel(), pane: .speech)), "settings-speech-" + name)
            }
            for (name, state) in [("downloading", CohereModel.State.downloading(0.42, left: 55)), ("failed", .failed("There's no internet connection. The download goes on once there is.")), ("ready", .ready)] {
                CohereModel.shared.pretend(state)
                try await shoot(ClosableWindow(Hold(SpeechExplanation(status: SpeechStatus.now!))), "speech-explanation-" + name)
            }
            try await shoot(ClosableWindow(Hold(AcknowledgementsView(), size: NSSize(width: 560, height: 480))), "acknowledgements")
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
            let before = Settings.shared.writingStyle
            var texting = WritingStyle(), custom = WritingStyle(), formal = WritingStyle()
            texting.formality = .texting
            texting.marks = Formality.texting.marks
            custom.formality = .casual
            custom.marks = Formality.casual.marks
            custom.marks.capitals = true
            custom.marks.capitalI = true
            formal.formality = .formal
            formal.rewrite = true
            formal.instructions = "British spelling. No emoji."
            formal.replacements = [.init(heard: "film", written: "Fillm"), .init(heard: "clawed code", written: "Claude Code")]
            formal.paragraphs = true
            formal.apps = [.init(bundle: "com.apple.MobileSMS", name: "Messages", formality: .texting), .init(bundle: "com.apple.mail", name: "Mail", formality: .polished, paragraphs: true)]
            var steps: [(String, WritingStyle, Double)] = [("texting", texting, 580), ("custom", custom, 580), ("formal-whole", formal, 1560)]
            for formality in [Formality.casual, .polished, .formal] {
                var plain = WritingStyle()
                plain.formality = formality
                plain.marks = formality.marks
                steps.append(("\(formality)", plain, 580))
            }
            for (name, style, height) in steps {
                Settings.shared.writingStyle = style
                let fits = min(height, (NSScreen.main?.visibleFrame.height ?? 900) - 90)
                try await shoot(ClosableWindow(SettingsTabs(SettingsModel(), pane: .writing, height: fits)), "settings-writing-" + name)
            }
            Settings.shared.writingStyle = before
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
