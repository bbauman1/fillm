import AppKit
import AVFoundation
import Carbon

/// Only what you said, without a picture of anything.
struct VoiceNote: Codable, Sendable {
    var recordedAt: Date
    var duration: TimeInterval
    var text: String
    var heard: String?
    var asked: String?

    func write(to folder: URL) {
        let encoder = JSONEncoder(), file = folder.appendingPathComponent(folder.lastPathComponent)
        encoder.dateEncodingStrategy = .iso8601
        do {
            try text.write(to: file.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
            try encoder.encode(self).write(to: file.appendingPathExtension("json"))
        } catch { NSLog("Fillm: could not save the voice note: \(error)") }
    }

    static func read(from folder: URL) -> VoiceNote? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: folder.appendingPathComponent(folder.lastPathComponent).appendingPathExtension("json"))).flatMap { try? decoder.decode(VoiceNote.self, from: $0) }
    }

    @MainActor
    func copy(heard original: Bool = false, to pb: NSPasteboard = Output.pasteboard) {
        pb.prepareForNewContents(with: .currentHostOnly)
        pb.setString(original ? heard ?? text : text, forType: .string)
    }

    /// One paragraph, as a line break could send a message. Chinese and Japanese have no spaces between sentences.
    static func join(_ lines: [String]) -> String {
        var text = ""
        for line in lines {
            let next = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let first = next.unicodeScalars.first else { continue }
            if let last = text.unicodeScalars.last, !hasNoSpaces(last) || !hasNoSpaces(first) { text.append(" ") }
            text.append(next)
        }
        return text
    }

    private static func hasNoSpaces(_ c: Unicode.Scalar) -> Bool {
        (0x3000...0x30FF).contains(c.value) || (0x3400...0x9FFF).contains(c.value) || (0xFF00...0xFFEF).contains(c.value)
    }
}

/// One voice note, from the shortcut to its text.
@MainActor
final class VoiceNoteSession {
    private let draft: VoiceDraft?
    private let transcriber: LiveTranscriber
    private lazy var microphone = Microphone { [weak self, transcriber] buffer, time in
        transcriber.append(buffer, at: time)
        let level = Recorder.peak(buffer)
        Task { @MainActor in self?.bar.heard(level) }
    }

    /// Stays up to show the result. Whoever stops it closes the bar.
    private(set) var bar: FloatingBar!
    private var folder: URL?
    private let began = Date()
    private let esc = HotKeyCenter.Group()
    private let style = Settings.shared.writingStyle
    private let selection: Selection?
    private(set) var failure: (title: String, detail: String)?
    var laps = Laps()
    var isEdit: Bool { selection != nil }
    /// An edit belongs to the app that supplied the selection. Ordinary notes follow focus.
    func pasteTarget(inFront app: NSRunningApplication?) -> NSRunningApplication? {
        guard let selection else { return app }
        return selection.app.isEqual(app) && !selection.app.isTerminated ? selection.app : nil
    }

    /// The text, once it's stopped.
    var file: URL? { folder.map { $0.appendingPathComponent("\($0.lastPathComponent).txt") } }

    /// Canceled while waiting for the speech model.
    private(set) var isCanceled = false
    /// Whether it had to wait for the speech model.
    var waited: Bool { transcriber.waited }

    /// For checks: a sound file to hear in place of the microphone.
    static var voice: AVAudioFile?

    /// Called by the Stop button, or if the microphone is gone.
    var onStopRequested: (() -> Void)?
    var onDiscardRequested: (() -> Void)?

    init(editing selection: Selection? = nil) {
        self.selection = selection
        draft = selection == nil && style.rewrite && Rewriter.isReady
            ? VoiceDraft(style: style.used(in: AutoPaste.currentTarget()?.bundleIdentifier)) : nil
        transcriber = LiveTranscriber(draft: draft)
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        bar = FloatingBar(screen: screen, voiceNote: true, onStop: { [weak self] in self?.onStopRequested?() })
        bar.elapsed = { [began, microphone] in Self.voice == nil ? microphone.elapsed : Date().timeIntervalSince(began) }
        microphone.onGone = { [weak self] in self?.onStopRequested?() }
    }

    func start() throws {
        // From the start, so that an update can tell that a note is being recorded.
        let folder = try Output.newRecordingFolder("voice").folder
        self.folder = folder
        do {
            if let voice = Self.voice { SpeechCheck.play(voice, into: transcriber, clock: { [began] in Date().timeIntervalSince(began) }) } else { try microphone.start() }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        Task { [transcriber] in await transcriber.prepare() }
        if style.rewrite || isEdit { Task { await Rewriter.warmUp() } }
        if Settings.shared.silenceAudio { AudioSilencer.shared.begin() }
        esc.register(keyCode: kVK_Escape, modifiers: 0) { [weak self] in self?.onDiscardRequested?() }
        bar.show()
    }

    /// It was started by accident.
    func discard() {
        esc.removeAll()
        bar.fade()
        AudioSilencer.shared.end()
        if let folder { try? FileManager.default.removeItem(at: folder) }
        Task { [microphone, transcriber, draft] in
            await draft?.cancel()
            await microphone.stop()
            await transcriber.giveUp()
        }
    }

    func cancelWaiting() {
        isCanceled = true
        transcriber.skip()
    }

    /// The note, or why there's no text if it wasn't because nothing was said.
    func stop(for app: String? = nil) async -> (note: VoiceNote?, problem: String?) {
        let duration = bar.elapsed(), style = style.used(in: app)
        esc.removeAll()
        bar.finish()
        laps = Laps()
        await microphone.stop()
        laps.lap("microphone")
        AudioSilencer.shared.end()
        let (speech, problem) = await transcriber.words(heard: microphone.gotSound || Self.voice != nil, length: duration) { [weak self] waiting in
            self?.bar.wait(waiting, onSkip: {}, onCancel: { self?.cancelWaiting() })
        }
        laps.lap("words")
        let heard = await Task.detached(priority: .userInitiated) { VoiceNote.join(speech.map(\.text)) }.value
        if let selection = selection?.text {
            let asked = WritingStyle.neat(heard)
            guard !isCanceled, !asked.isEmpty, let folder else {
                if let folder { try? FileManager.default.removeItem(at: folder) }
                return (nil, problem)
            }
            bar.step(.editing)
            let changed = await Rewriter.edit(selection, as: asked)
            laps.lap("change")
            guard let changed, !isCanceled else {
                try? FileManager.default.removeItem(at: folder)
                failure = ("Couldn't change the text", "Nothing was pasted")
                return (nil, nil)
            }
            let note = VoiceNote(recordedAt: Date(), duration: duration, text: changed, heard: selection, asked: asked)
            note.write(to: folder)
            return (note, nil)
        }
        let text: String
        if isCanceled {
            await draft?.cancel()
            text = ""
        } else if let draft, !heard.isEmpty {
            bar.step(.polishing)
            text = await draft.finish(heard, using: style)
            laps.lap("rewrite")
        } else {
            text = await Task.detached(priority: .userInitiated) { style.apply(to: heard) }.value
        }
        guard !isCanceled, !text.isEmpty, let folder else {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            return (nil, problem)
        }
        let note = VoiceNote(recordedAt: Date(), duration: duration, text: text, heard: heard == text ? nil : heard)
        await Task.detached(priority: .userInitiated) { note.write(to: folder) }.value
        return (note, nil)
    }
}
