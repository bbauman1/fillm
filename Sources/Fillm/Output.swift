import AppKit
import Foundation

struct Recording {
    let folder: URL
    let videoURL: URL
    let transcriptURL: URL
    /// The pictures of the key moments. A single PDF if they were made as one.
    let frameURLs: [URL]
    /// All the pictures in one PDF, if there are too many for some apps.
    let pdfURL: URL?
    let duration: TimeInterval
    /// Builds the transcript. Pass the video's file name if the video goes along with it.
    let makeTranscript: (_ videoName: String?, _ pictures: Pictures) -> String

    /// How the agent gets the pictures.
    enum Pictures {
        case attached, pdf
        /// Not attached. The agent opens them from the recording's folder.
        case inFolder
    }

    private var videoName: String? { Settings.shared.includeVideo ? videoURL.lastPathComponent : nil }

    /// The files to copy or drag, at most `limit` if that's possible. The transcript that
    /// goes with the PDF is its own file, as the other one may still be on the clipboard.
    func filesToShare(limit: Int = PasteStyle.fewestFiles) -> [URL] {
        let video = Settings.shared.includeVideo ? [videoURL] : []
        let pdf = video.count + 1 + frameURLs.count > limit ? pdfURL : nil
        let transcript = pdf == nil ? transcriptURL : transcriptURL.deletingPathExtension().appendingPathExtension("pdf.md")
        try? makeTranscript(videoName, pdf == nil ? .attached : .pdf).write(to: transcript, atomically: true, encoding: .utf8)
        return video + [transcript] + (pdf.map { [$0] } ?? frameURLs)
    }

    /// Everything as text, for agents in a terminal. It always names the video, as that
    /// costs nothing unless the agent needs it.
    var textWithPaths: String { makeTranscript(videoURL.lastPathComponent, .inFolder) }
}

enum Output {
    /// Recordings live here and are deleted after some days. See `Settings.keepDays`.
    static var cacheRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Fillm", isDirectory: true)
    /// Where recordings are copied to. Checks use their own.
    static var pasteboard = NSPasteboard.general

    static func newRecordingFolder(_ kind: String = "feedback") throws -> (folder: URL, stem: String) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        let stem = "\(kind)-\(f.string(from: Date()))"
        let folder = cacheRoot.appendingPathComponent(stem, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (folder, stem)
    }

    /// Only deletes recordings, and only in the app's own folder. Saved copies are elsewhere.
    static func cleanupOld(in root: URL = cacheRoot, days: Int = Settings.shared.keepDays) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-Double(days) * 24 * 3600)
        for item in items where item.lastPathComponent.hasPrefix("feedback-") || item.lastPathComponent.hasPrefix("voice-") {
            let created = (try? item.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantFuture
            if created < cutoff { try? fm.removeItem(at: item) }
        }
    }

    /// Copies either all the files or, if one is missing, the text with paths. Never leaves
    /// the clipboard empty or with only some of the files. Not for Universal Clipboard, which
    /// would offer it to your other devices.
    static func copyToClipboard(_ recording: Recording, asText: Bool, limit: Int = PasteStyle.fewestFiles, to pb: NSPasteboard = pasteboard) {
        if !asText {
            let urls = recording.filesToShare(limit: limit)
            if urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) {
                pb.prepareForNewContents(with: .currentHostOnly)
                if pb.writeObjects(urls.map { $0 as NSURL }), pb.pasteboardItems?.count == urls.count { return }
            }
            NSLog("Fillm: could not copy the files, copying text instead")
        }
        let text = recording.textWithPaths
        pb.prepareForNewContents(with: .currentHostOnly)
        pb.setString(text, forType: .string)
    }

    /// Makes the files to share in the style that's set.
    static func make(_ transcript: Transcript, motions: [Motion], video: URL, folder: URL, stem: String) async -> Recording {
        Settings.shared.fullSizePictures
            ? await package(transcript, motions: motions, video: video, folder: folder, stem: stem)
            : await compact(transcript, motions: motions, video: video, folder: folder, stem: stem)
    }

    // MARK: Transcript

    static func stamp(_ t: TimeInterval) -> String {
        let t = max(0, t)
        let m = Int(t) / 60
        let s = t - Double(m * 60)
        return String(format: "%02d:%04.1f", m, s)
    }

    static func pct(_ p: CGPoint) -> String {
        "x \(Int((p.x * 100).rounded()))%, y \(Int((p.y * 100).rounded()))%"
    }

    static func region(_ p: CGPoint) -> String {
        let v = p.y < 0.33 ? "top" : (p.y > 0.67 ? "bottom" : "middle")
        let h = p.x < 0.33 ? "left" : (p.x > 0.67 ? "right" : "center")
        if v == "middle" && h == "center" { return "center" }
        return "\(v) \(h)"
    }

    static func cursor(at t: TimeInterval, in samples: [(TimeInterval, CGPoint)]) -> CGPoint? {
        guard !samples.isEmpty else { return nil }
        // samples are sorted by time; take the last sample at or before t
        var lo = 0, hi = samples.count - 1, best = 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            if samples[mid].0 <= t { best = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return samples[best].1
    }

    /// Turns a finished recording into the files to share: the transcript plus small pictures of what matters.
    static func compact(_ transcript: Transcript, motions: [Motion], video: URL, folder: URL, stem: String,
                        options: Compact.Options = Compact.Options()) async -> Recording {
        var transcript = transcript
        (transcript.events, transcript.motions) = Keyframes.collapseClicks(transcript.events, motions: Motion.joiningHovers(motions, speech: transcript.speech))
        let pictures = await Compact.make(transcript, video: video, options: options)
        let images = pictures.images.enumerated().map { i, data -> URL in
            let url = folder.appendingPathComponent("\(stem)-\(String(format: "%02d", i + 1)).jpg")
            try? data.write(to: url)
            return url
        }
        let names = images.map(\.lastPathComponent)
        let pdf = folder.appendingPathComponent("\(stem)-pictures.pdf")
        // Leaves room for the transcript and the video.
        let hasPDF = images.count + 2 > PasteStyle.fewestFiles && Compact.writePDF(pictures.images, to: pdf)
        return Recording(folder: folder, videoURL: video, transcriptURL: folder.appendingPathComponent("\(stem)-transcript.md"),
                         frameURLs: images, pdfURL: hasPDF ? pdf : nil, duration: transcript.duration) { [transcript] videoName, place in
            transcript.compactText(pictures, fileNames: place == .pdf ? names.indices.map { "\(pdf.lastPathComponent), page \($0 + 1)" } : names,
                                   folder: place == .inFolder ? folder : nil, videoName: videoName)
        }
    }

    /// Like `compact`, but with every picture showing the whole screen at full size, and
    /// one PDF if there are many.
    static func package(_ transcript: Transcript, motions: [Motion], video: URL, folder: URL, stem: String,
                        maxSeparateImages: Int = Keyframes.maxSeparateImages) async -> Recording {
        var transcript = transcript
        (transcript.events, transcript.motions) = Keyframes.collapseClicks(transcript.events, motions: Motion.joiningHovers(motions, speech: transcript.speech))
        let stills = await Keyframes.make(events: transcript.events, speech: transcript.speech,
                                          motions: transcript.motions, cursorSamples: transcript.cursorSamples,
                                          duration: transcript.duration, video: video, maxSeparateImages: maxSeparateImages)
        transcript.framesLimited = stills.limited

        var urls: [URL] = [], names: [String] = [], pageCount: Int?
        var style = Transcript.FrameStyle.images
        if stills.asPages {
            let pdf = folder.appendingPathComponent("\(stem)-storyboard.pdf")
            let pages = stills.frames.map { Storyboard.Page(frame: $0.frame, jpeg: $0.jpeg) }
            if let made = Storyboard.write(pages, transcript: transcript, nearest: stills.nearest, to: pdf) {
                urls = [pdf]
                names = made.framePages.map { "page \($0) of \(pdf.lastPathComponent)" }
                pageCount = made.pageCount
                style = .storyboard(pdf.lastPathComponent)
            } else {
                NSLog("Fillm: could not write the storyboard, saving images instead")
            }
        }
        if pageCount == nil {
            for (i, still) in stills.frames.enumerated() {
                let time = stamp(still.frame.primary.lineTime).replacingOccurrences(of: ":", with: "m")
                let url = folder.appendingPathComponent("\(stem)-f\(String(format: "%02d", i + 1))-\(time)s.jpg")
                try? still.jpeg.write(to: url)
                urls.append(url)
                names.append("frame: \(url.lastPathComponent)")
            }
        }

        var refs: [LineID: String] = [:]
        for (i, still) in stills.frames.enumerated() {
            for m in still.frame.moments { refs[m.id] = names[i] }
        }
        for (id, i) in stills.nearest { refs[id] = "\(names[i]) (nearest)" }
        return Recording(folder: folder,
                         videoURL: video,
                         transcriptURL: folder.appendingPathComponent("\(stem)-transcript.md"),
                         frameURLs: urls,
                         pdfURL: nil,
                         duration: transcript.duration) { [transcript, refs, style] videoName, place in
            (place == .inFolder ? "The files named below are in \(folder.path). Open them before you act.\n\n" : "")
                + transcript.text(videoName: videoName, refs: refs, style: style)
        }
    }
}

/// Everything the agent-readable transcript is made from.
struct Transcript {
    enum FrameStyle {
        case images
        /// Frames are pages of the named PDF.
        case storyboard(String)
        /// This text is itself inside the PDF.
        case pages
    }

    let duration: TimeInterval
    let size: CGSize
    let fps: Int
    let recordedAt: Date
    let speech: [SpeechSegment]
    var events: [TimelineEvent]
    var motions: [Motion] = []
    let cursorSamples: [(TimeInterval, CGPoint)]
    let transcriptionNote: String?
    /// What's unusual about the words, such as another language.
    var speechNote: String?
    var framesLimited = false

    private func stamp(_ t: TimeInterval) -> String { Output.stamp(t) }
    private func pct(_ p: CGPoint) -> String { Output.pct(p) }
    private func region(_ p: CGPoint) -> String { Output.region(p) }

    /// The timeline in order. `refs` says where to find the frame for a line.
    func lines(refs: [LineID: String]) -> [(time: TimeInterval, text: String)] {
        var lines: [(TimeInterval, Int, String)] = [] // time, order, text

        let marks = events.compactMap { e -> (number: Int, start: TimeInterval, end: TimeInterval)? in
            guard case let .mark(number, _, end) = e.kind else { return nil }
            return (number, e.time, end)
        }

        func frame(_ id: LineID) -> String { refs[id].map { " → \($0)" } ?? "" }

        for (i, s) in speech.enumerated() {
            var line = "[\(stamp(s.start))] SAY: \(s.text)"
            if let c = Output.cursor(at: s.start, in: cursorSamples) {
                line += "  (cursor: \(pct(c)), \(region(c)))"
            }
            let drawn = marks.filter { s.start >= $0.start - 0.3 && s.start <= $0.end }.map { "MARK \($0.number)" }
            if !drawn.isEmpty { line += " (while drawing \(drawn.joined(separator: ", ")))" }
            line += frame(.say(i))
            lines.append((s.start, 1, line))
        }
        for (i, e) in events.enumerated() {
            switch e.kind {
            case let .mark(number, b, end):
                let center = CGPoint(x: b.midX, y: b.midY)
                let spanX = "\(Int((b.minX * 100).rounded()))-\(Int((b.maxX * 100).rounded()))%"
                let spanY = "\(Int((b.minY * 100).rounded()))-\(Int((b.maxY * 100).rounded()))%"
                lines.append((e.time, 0, "[\(stamp(e.time))] MARK \(number) (drawn \(stamp(e.time))–\(stamp(end))): around \(region(center)), center \(pct(center)), spanning x \(spanX), y \(spanY)\(frame(.mark(number)))"))
            case let .click(p, count):
                lines.append((e.time, 0, "[\(stamp(e.time))] CLICK\(count > 1 ? " ×\(count)" : "") at \(pct(p)), \(region(p))\(frame(.click(i)))"))
            case .clearInk:
                lines.append((e.time, 0, "[\(stamp(e.time))] INK CLEARED"))
            }
        }
        for (i, m) in motions.enumerated() {
            let x = "\(Int((m.bounds.minX * 100).rounded()))-\(Int((m.bounds.maxX * 100).rounded()))%"
            let y = "\(Int((m.bounds.minY * 100).rounded()))-\(Int((m.bounds.maxY * 100).rounded()))%"
            let length = String(format: "%.1fs", m.end - m.before)
            lines.append((m.start, 1, "[\(stamp(m.start))] MOTION (\(length)\(m.click == nil ? "" : ", after click")): region x \(x), y \(y) changed\(frame(.motion(i)))"))
        }
        if refs[.end] != nil { lines.append((duration, 2, "[\(stamp(duration))] END\(frame(.end))")) }
        lines.sort { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
        return lines.map { ($0.0, $0.2) }
    }

    func text(videoName: String?, refs: [LineID: String], style: FrameStyle) -> String {
        let lines = lines(refs: refs)

        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short

        let info = "\(Int(size.width))x\(Int(size.height)), \(fps) fps, \(stamp(duration)) long"
        let source = videoName.map { "Video: \($0) (\(info))" } ?? "Recording: \(info)"
        var limitNote = ""
        if framesLimited {
            limitNote = "- Frames were limited to \(Keyframes.maxFrames); "
                + (videoName == nil ? "turn on Include Video for the full recording." : "see the video for the full recording.")
                + " Lines marked (nearest) point to the closest earlier frame instead of their own.\n"
        }
        let what = "stills from the recording, one per mark, click, motion and start of a spoken line (moments share one when they are close together or show the same screen), plus the final screen (END) if nothing else shows it."
        let motionNote = motions.isEmpty ? ""
            : "- MOTION lines are moments when part of the screen moved or changed: animations, layout shifts, page changes, scrolling. Their picture is a strip of the changed region, cropped, with each tile's time above it: just before, during (if it took more than one frame) and after. Compare the tiles to see what moved. If the same motion happens again, the line points to the first strip.\n"
        var frameNote = "", below = ""
        if !refs.isEmpty {
            switch style {
            case .images:
                frameNote = "- Frames are \(what) Each is named in its line and labeled with that timestamp in a dark band above the screen. Look at them in order alongside the timeline.\n"
                below = " (below the label band in frames)"
            case .storyboard(let name):
                frameNote = "- Frames are pages of \(name): \(what) Each line names its page, and each page is headed with that timestamp and repeats the lines that go with it. Look at them in order alongside the timeline.\n"
            case .pages:
                frameNote = "- The pages after this timeline each show one frame: \(what) Each line below names its page, and each page is headed with that timestamp and followed by the lines that go with it.\n"
            }
        }

        var out = """
        # Screen recording: design feedback

        \(source), recorded \(f.string(from: recordedAt)).

        How to read this recording:
        - SAY lines are my spoken narration, transcribed with timestamps that match the recording. You don't need to transcribe the audio yourself.
        - The yellow ring is my mouse cursor. A red pulse is a click. When I say "this" or "here", I mean what the cursor is on at that moment; each SAY line notes where the cursor was.
        - Red ink strokes are annotations I drew to point things out. Each one has a numbered badge that matches a MARK line below.
        \(motionNote)\(frameNote)\(limitNote)- Positions are percentages of the screen, measured from its top-left corner\(below).

        ## Timeline

        """
        if lines.isEmpty {
            out += "(No narration, marks or clicks were captured.)\n"
        } else {
            out += lines.map(\.text).joined(separator: "\n") + "\n"
        }
        if let transcriptionNote {
            out += "\nNote: my voice is missing from this text (\(transcriptionNote)). Go by the pictures, marks and clicks.\n"
        } else if speech.isEmpty {
            out += "\nNote: no speech was detected in the narration.\n"
        }
        if let speechNote { out += "\nNote: \(speechNote)\n" }
        return out
    }
}
