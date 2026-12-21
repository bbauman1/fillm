import AppKit
import AVFoundation
import os

/// Checks setup without showing a window or asking macOS for anything.
/// `open -g -n -W build/Fillm.app --args --setup-check <folder>`
@MainActor
enum SetupCheck {
    static func run(writingTo folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var lines: [String] = []
        func note(_ what: String, _ ok: Bool) { lines.append("\(ok ? "ok  " : "FAIL") \(what)") }

        let new = Permissions(microphone: .notDetermined, hasMicrophone: true, screen: false, accessibility: false)
        Permissions.pretended = new
        let model = SetupModel(step: .permissions, live: false)
        var madeRoomFor: [Permissions.Kind] = []
        model.onSettings = { madeRoomFor.append($0) }
        model.turnOn(.microphone)
        note("the microphone's button only asks for the microphone", Permissions.pretendedToOpen == [.microphone] && madeRoomFor == [.microphone] && !model.askedForScreen)
        model.turnOn(.screen)
        note("the screen's button only asks for the screen", Permissions.pretendedToOpen == [.microphone, .screen] && model.askedForScreen)
        note("the first click lets macOS ask", Permissions.nextForScreen(asked: false, promptIsOpen: false) == .ask)
        note("while macOS asks, System Settings stays closed", Permissions.nextForScreen(asked: true, promptIsOpen: true) == .showPrompt)
        note("after that, the button opens System Settings", Permissions.nextForScreen(asked: true, promptIsOpen: false) == .openSettings)
        let last = SetupModel(step: .record, live: false)
        var finished = 0
        last.onDone = { finished += 1 }
        last.back()
        last.next()
        note("going through the pages doesn't finish setup", finished == 0 && last.step == .record)
        last.next()
        note("only Done on the last page does", finished == 1)
        Shortcuts.shared.start([.voiceNote: { _ in }])
        note("a voice note without the permission: \(Shortcuts.shared.howToStartNote ?? "")", Shortcuts.shared.howToStartNote == "press ⌥⇧V")
        Permissions.pretended?.accessibility = true
        Shortcuts.shared.refresh()
        note("with the permission: \(Shortcuts.shared.howToStartNote ?? "")", Shortcuts.shared.howToStartNote == "hold right ⌘")

        for (name, step, state) in [("welcome", SetupStep.welcome, CohereModel.State.downloading(0.08, left: 100)), ("privacy", .privacy, .downloading(0.42, left: 55)),
                                    ("permissions", .permissions, .downloading(0.61, left: 40)), ("record", .record, .ready), ("done", .record, .ready)] {
            CohereModel.shared.pretend(state)
            let model = SetupModel(step: step, live: false)
            model.permissions = new
            if name == "done" { (model.guide, model.isCopied) = (.done, true) }
            let window = SetupWindow(model: model) {}.window
            guard let view = window.contentView else { continue }
            window.appearance = NSAppearance(named: .aqua)
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            // Drawn by the app itself, so it's never on the screen.
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("setup-\(name).png"))
            }
        }
        try (lines.joined(separator: "\n") + "\n").write(to: folder.appendingPathComponent("setup-check.txt"), atomically: true, encoding: .utf8)
    }

    /// Downloads the speech model into `folder`. To be stopped halfway and started again.
    static func download(into folder: URL) async throws {
        CohereFiles.folder = folder
        let log = folder.deletingLastPathComponent().appendingPathComponent("download-check.txt")
        let note: @Sendable (String) -> Void = { s in
            let old = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            try? (old + s + "\n").write(to: log, atomically: true, encoding: .utf8)
        }
        note("starts with \(CohereFiles.have) of \(CohereFiles.total) bytes")
        let isFirst = OSAllocatedUnfairLock(initialState: true)
        try await CohereFiles.download { have in
            let first = isFirst.withLock { first in defer { first = false }; return first }
            if first { note("first progress: \(have)") }
        }
        note("done, every checksum right, missing: \(CohereFiles.missing.count)")
    }
}
