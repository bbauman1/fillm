import AppKit
import AVFoundation
import SwiftUI

/// Records while the speech model is still being downloaded, without showing a window, pasting, or touching
/// your clipboard or settings: scripts/waiting-check.sh
@MainActor
enum WaitingCheck {
    /// `--waiting-check <folder> <audio> <a word that only comes from there>`, where the folder may have `model`, with a part of the model's files.
    static func run(writingTo folder: URL, delegate: AppDelegate) async throws {
        guard Bundle.main.bundleIdentifier == "app.fillm.check", Settings.shared.isInvisible else { throw RecorderError.writer("Run scripts/waiting-check.sh") }
        let fm = FileManager.default, file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[3])), word = CommandLine.arguments[4]
        let length = Double(file.length) / file.processingFormat.sampleRate, cohere = CohereModel.shared
        Output.cacheRoot = folder.appendingPathComponent("recordings")
        let pb = NSPasteboard(name: .init("app.fillm.check"))
        Output.pasteboard = pb
        Settings.shared.silenceAudio = false
        Settings.shared.autoPaste = false
        Permissions.pretended = Permissions(microphone: .authorized, hasMicrophone: true, screen: true, accessibility: false)
        delegate.ask = { _ in .alertFirstButtonReturn }
        RecordingSession.pretend = { try await $0.pretend(to: $1, preset: .balanced, sound: $2) }
        RecordingSession.voice = file
        VoiceNoteSession.voice = file
        let yours = NSPasteboard.general.changeCount
        var log = ""
        func say(_ s: String) { log += s + "\n"; try? log.write(to: folder.appendingPathComponent("waiting-check.txt"), atomically: true, encoding: .utf8) }
        func note(_ what: String, _ ok: Bool) { say("\(ok ? "ok  " : "FAIL") \(what)") }
        func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func until(_ limit: Double = 40, _ done: () -> Bool) async -> Bool {
            let start = Date()
            while !done(), Date().timeIntervalSince(start) < limit { await pause(0.05) }
            return done()
        }
        let half = CohereModel.State.downloading(0.4, left: 30)
        func isWaiting() -> Bool { (delegate.session?.bar ?? delegate.voiceNote?.bar)?.model.waiting == true }
        func idle() -> Bool { delegate.session == nil && delegate.voiceNote == nil && !delegate.state.contains("busy") }
        func copied() -> String {
            let files = pb.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
            return files.first { $0.pathExtension == "md" }.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? pb.string(forType: .string) ?? ""
        }
        func folders() -> Int { ((try? fm.contentsOfDirectory(atPath: Output.cacheRoot.path)) ?? []).count }
        /// Records the file, and stops.
        func take(_ state: CohereModel.State, appleMissing: Bool = true, voiceNote: Bool = false) async {
            delegate.closeEverything()
            pb.clearContents()
            try? fm.removeItem(at: Output.cacheRoot)
            AppleModelMissing.pretended = appleMissing
            cohere.pretend(state)
            file.framePosition = 0
            if voiceNote { delegate.toggleVoiceNote() } else { delegate.toggleRecording() }
            await pause(length + 0.7)
            if voiceNote { delegate.toggleVoiceNote() } else { delegate.toggleRecording() }
        }
        func hasWords() -> Bool { copied().localizedCaseInsensitiveContains(word) }

        for (name, isNote) in [("recording", false), ("voice note", true)] {
            for missing in [true, false] {
                await take(half, appleMissing: missing, voiceNote: isNote)
                let began = await until(10, isWaiting)
                cohere.pretend(.downloading(0.7, left: 10))
                await pause(6)
                note("\(name), Apple's model \(missing ? "missing" : "there"): waits for the download", began && isWaiting() && pb.pasteboardItems?.isEmpty != false)
                if isNote { delegate.toggleVoiceNote() } else { delegate.toggleRecording() }
                cohere.pretend(.preparing)
                await pause(0.5)
                note("  pressing the shortcut again changes nothing, nor does preparing", isWaiting())
                cohere.pretend(.ready)
                let start = Date(), done = await until(60, idle)
                note(String(format: "  then it's transcribed and copied, %.1f s after it was ready", Date().timeIntervalSince(start)), done && hasWords() && !copied().contains("Apple"))
            }
            await take(half, voiceNote: isNote)
            _ = await until(10, isWaiting)
            (delegate.session?.bar ?? delegate.voiceNote?.bar)?.model.onCancel()
            let done = await until(10, idle)
            note("\(name), Cancel: nothing copied, nothing kept", done && pb.pasteboardItems?.isEmpty != false && folders() == 0 && !delegate.state.contains("result"))
        }
        await take(half)
        _ = await until(10, isWaiting)
        delegate.session?.bar.model.onSkip()
        let skipped = Date()
        var done = await until(30, idle)
        note(String(format: "Send Without Words: copied with a note after %.1f s", Date().timeIntervalSince(skipped)), done && copied().contains("the speech model was still downloading") && !hasWords())

        await take(half)
        _ = await until(10, isWaiting)
        cohere.pretend(.failed(""))
        done = await until(10, idle)
        note("the download fails, no Apple model: copied with a note", done && copied().contains("the speech model isn't ready"))
        await take(.failed(""), appleMissing: false)
        done = await until(30, idle)
        note("the download failed, Apple's model is there: Apple's words, with a note", done && hasWords() && copied().contains("transcribed with Apple's speech model"))
        await take(.off)
        done = await until(10, idle)
        note("no Cohere, no Apple model: copied with a note", done && copied().contains("there is no speech model on this Mac"))
        await take(.off, appleMissing: false)
        done = await until(30, idle)
        note("no Cohere, Apple's model is there: Apple's words", done && hasWords())
        await take(.ready)
        var waited = false
        done = await until(30) { waited = waited || isWaiting(); return idle() }
        note("Cohere is there: no waiting", done && !waited && hasWords())

        // Setup
        AppleModelMissing.pretended = true
        func guide() -> SetupModel.Guide? { delegate.setup?.model.guide }
        func isAside() -> Bool { delegate.setup?.corner?.ignoresMouseEvents == true && delegate.setup?.window.isVisible == false }
        for (name, state, ending) in [("ready", CohereModel.State.ready, ""), ("downloading", half, "ready"), ("downloading, Done at once", half, "done"), ("downloading, Cancel", half, "cancel"), ("no model", .failed(""), "")] {
            delegate.closeEverything()
            pb.clearContents()
            cohere.pretend(state)
            file.framePosition = 0
            delegate.showSetup(.record)
            let starts = guide() == .start && delegate.setup?.window.isVisible == true
            delegate.toggleRecording()
            await pause(0.3)
            note("first recording, \(name): setup makes room and asks to draw", starts && isAside() && guide() == .draw)
            let overlay = delegate.session?.overlay
            overlay?.onEvent(TimelineEvent(time: 0.2, kind: .mark(number: 1, bounds: .zero, end: 0.3)))
            overlay?.onMarkDropped(1)
            await pause(0.8)
            note("  a dropped stroke doesn't count", guide() == .draw)
            if ending != "cancel" {
                overlay?.onEvent(TimelineEvent(time: 1, kind: .mark(number: 1, bounds: CGRect(x: 0.2, y: 0.2, width: 0.1, height: 0.1), end: 1.2)))
                await pause(0.8)
                note("  a real one does", guide() == .stop && delegate.setup?.model.hasDrawn == true)
            }
            await pause(length)
            delegate.toggleRecording()
            if state == half {
                let waits = await until(15, isWaiting)
                note("  it ends while the bar waits, with setup back", waits && guide() == .done && delegate.setup?.model.isCopied == false && delegate.setup?.window.isVisible == true && delegate.setup?.corner == nil)
                if ending == "done" { delegate.setup?.model.next() }
                if ending == "cancel" { delegate.session?.bar.model.onCancel() } else { cohere.pretend(.ready) }
            }
            done = await until(40, idle)
            switch ending {
            case "done": note("  Done closes setup, and the words still come", done && delegate.setup == nil && hasWords())
            case "cancel": note("  Cancel goes back to the first step", done && guide() == .start && delegate.setup?.window.isVisible == true && pb.pasteboardItems?.isEmpty != false)
            default:
                note("  it's on the clipboard, and setup says so", done && guide() == .done && delegate.setup?.model.isCopied == true && delegate.setup?.corner == nil && !copied().isEmpty && (hasWords() || state == .failed("")))
                note("  it's kept like any other recording", folders() > 0)
            }
        }
        delegate.closeEverything()

        // The pictures
        for (name, state) in [("waiting", CohereModel.State.downloading(0.7, left: 40)), ("preparing", .preparing)] {
            cohere.pretend(state)
            for isNote in [false, true] {
                let model = BarModel(showsClear: false, voiceNote: isNote)
                model.phase = .finishing
                model.waiting = true
                try await draw(NSHostingView(rootView: BarView(model: model)), NSSize(width: 520, height: 90), folder.appendingPathComponent("bar-\(name)\(isNote ? "-note" : "").png"))
                note("the bar fits while \(name)\(isNote ? ", voice note" : ""): \(Int(model.frame.width)) wide", model.frame.width > 100 && model.frame.width < 500)
            }
            let model = SetupModel(step: .record, live: false)
            model.guide = .done
            try await draw(NSHostingView(rootView: SetupView(model: model)), NSSize(width: 500, height: 560), folder.appendingPathComponent("setup-done-\(name).png"))
        }

        for (name, guide) in [("draw", SetupModel.Guide.draw), ("stop", .stop)] {
            let model = SetupModel(step: .record, live: false)
            model.guide = guide
            try await draw(NSHostingView(rootView: CornerGuide(model: model)), NSSize(width: 430, height: 180), folder.appendingPathComponent("corner-\(name).png"))
        }

        // The real download, from a part of the files
        let part = folder.appendingPathComponent("model")
        if fm.fileExists(atPath: part.path) {
            CohereFiles.folder = part
            UserDefaults.standard.removeObject(forKey: "speechPreparedFor")
            let had = CohereFiles.have
            cohere.pretend(.off)
            cohere.load()
            let starts = cohere.state
            await take(cohere.state)
            let waits = await until(10, isWaiting), start = Date()
            done = await until(400, idle)
            note(String(format: "a real download from \(had) bytes (\(starts)): waited %.0f s, then copied the words", Date().timeIntervalSince(start)), waits && done && CohereFiles.missing.isEmpty && hasWords())
        }
        note("your clipboard wasn't touched", NSPasteboard.general.changeCount == yours)
    }

    /// Drawn by the app itself, so it's never on the screen.
    private static func draw(_ view: NSView, _ size: NSSize, _ url: URL) async throws {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = .white
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
