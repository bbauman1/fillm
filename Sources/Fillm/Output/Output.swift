import AppKit
import Synchronization

/// The files of one recording, ready to share.
struct Recording: Sendable {
    let folder: URL
    let videoURL: URL
    let transcriptURL: URL
    /// The pictures of the key moments. A single PDF if they were made as one.
    let frameURLs: [URL]
    /// All the pictures in one PDF, if there are too many for some apps.
    let pdfURL: URL?
    let duration: TimeInterval
    var prompt: RecordingPrompt?
    /// A failed render or atomic replacement must not expose stale pictures from a previous export.
    var picturesReady = true
    /// Builds the transcript. Pass the video's file name if the video goes along with it.
    let makeTranscript: @Sendable (_ videoName: String?, _ pictures: Pictures) -> String

    /// How the agent gets the pictures.
    enum Pictures: Sendable {
        case attached, pdf
        /// Not attached. The agent opens them from the recording's folder.
        case inFolder
    }

    /// The files to copy or drag, at most `limit` if that's possible. The transcript that
    /// goes with the PDF is its own file, as the other one may still be on the clipboard.
    func filesToShare(limit: Int = PasteStyle.fewestFiles, includeVideo: Bool = Settings.shared.includeVideo) -> [URL] {
        let video = includeVideo ? [videoURL] : []
        let pdf = video.count + 1 + frameURLs.count > limit ? pdfURL : nil
        let transcript = pdf == nil ? transcriptURL : transcriptURL.deletingPathExtension().appendingPathExtension("pdf.md")
        do {
            try makeTranscript(video.first?.lastPathComponent, pdf == nil ? .attached : .pdf)
                .write(to: transcript, atomically: true, encoding: .utf8)
        } catch { return [] }
        return video + [transcript] + (pdf.map { [$0] } ?? frameURLs)
    }

    /// Everything as text, for agents in a terminal. It always names the video, as that
    /// costs nothing unless the agent needs it.
    var textWithPaths: String { makeTranscript(videoURL.lastPathComponent, .inFolder) }
}

enum Output {
    private static let root = Mutex(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Fillm", isDirectory: true))
    /// Recordings live here and are deleted after some days. See `Settings.keepDays`. Checks use their own.
    static var cacheRoot: URL {
        get { root.withLock { $0 } }
        set { root.withLock { $0 = newValue } }
    }
    /// Where recordings are copied to. Checks use their own.
    @MainActor static var pasteboard = NSPasteboard.general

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
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-Double(days) * 24 * 3600)
        for item in items where item.lastPathComponent.hasPrefix("feedback-") || item.lastPathComponent.hasPrefix("voice-") || item.lastPathComponent.hasPrefix(Screenshot.prefix) {
            // The folder is created at the start. The last files arrive when recording ends.
            guard let dates = try? item.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]),
                  let created = dates.creationDate, max(created, dates.contentModificationDate ?? created) < cutoff else { continue }
            try? fm.removeItem(at: item)
        }
    }

    /// Makes the files to share in the style that's set.
    @concurrent
    static func make(_ transcript: Transcript, motions: [Motion], video: URL, folder: URL, stem: String) async -> Recording {
        let style = Settings.shared.promptStyle
        let fullSize = Settings.shared.fullSizePictures
        var recording = fullSize
            ? await package(transcript, motions: motions, video: video, folder: folder, stem: stem, promptStyle: style)
            : await compact(transcript, motions: motions, video: video, folder: folder, stem: stem, promptStyle: style)
        if recording.prompt != nil {
            // Smart references must work even when no file export is requested.
            do {
                try recording.makeTranscript(video.lastPathComponent, .attached)
                    .write(to: recording.transcriptURL, atomically: true, encoding: .utf8)
            } catch { recording.picturesReady = false }
        }
        await RecordingLibrary.remember(recording, style: style, fullSize: fullSize)
        return recording
    }

    /// A different app can still be reading the last export. Only replace it
    /// after Core Graphics has closed the new PDF and all pages can be found.
    static func publishPDF(_ temporary: URL, pages: Int, to destination: URL) -> Bool {
        guard pages > 0, CGPDFDocument(temporary as CFURL)?.numberOfPages == pages else { return false }
        return rename(temporary.path, destination.path) == 0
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
    @concurrent
    static func compact(_ transcript: Transcript, motions: [Motion], video: URL, folder: URL, stem: String,
                        options: Compact.Options = Compact.Options(), promptStyle: PromptStyle = .detailed) async -> Recording {
        var transcript = transcript
        (transcript.events, transcript.motions) = Keyframes.collapseClicks(transcript.events, motions: Motion.joiningHovers(motions, speech: transcript.speech))
        var pictures = await Compact.make(transcript, video: video, options: options)
        var ready = pictures.complete
        let images = pictures.images.enumerated().map { i, data -> URL in
            let url = folder.appendingPathComponent("\(stem)-\(String(format: "%02d", i + 1)).jpg")
            do { try data.write(to: url, options: .atomic) } catch { ready = false }
            return url
        }
        let names = images.map(\.lastPathComponent)
        let pdf = folder.appendingPathComponent("\(stem)-pictures.pdf")
        // Leaves room for the transcript and the video.
        let hasPDF = images.count + 2 > PasteStyle.fewestFiles && Compact.writePDF(pictures.images, to: pdf)
        let moments = zip(pictures.frames, pictures.sheetOf).enumerated().compactMap { i, item -> RecordingPrompt.Picture? in
            guard images.indices.contains(item.1) else { return nil }
            return .init(frame: item.0, file: images[item.1], label: "#\(i + 1)")
        }
        let prompt = promptStyle == .detailed ? nil : RecordingPrompt(transcript, pictures: moments, style: promptStyle)
        // The transcript needs references and sheet numbers, not the encoded pixels.
        pictures.images = []
        return Recording(folder: folder, videoURL: video, transcriptURL: folder.appendingPathComponent("\(stem)-transcript.md"),
                         frameURLs: images, pdfURL: hasPDF ? pdf : nil, duration: transcript.duration, prompt: prompt, picturesReady: ready) { [transcript, pictures] videoName, place in
            transcript.compactText(pictures, fileNames: place == .pdf ? names.indices.map { "\(pdf.lastPathComponent), page \($0 + 1)" } : names,
                                   folder: place == .inFolder ? folder : nil, videoName: videoName)
        }
    }

    /// Like `compact`, but with every picture showing the whole screen at full size, and
    /// one PDF if there are many.
    @concurrent
    static func package(_ transcript: Transcript, motions: [Motion], video: URL, folder: URL, stem: String,
                        maxSeparateImages: Int = Keyframes.maxSeparateImages, promptStyle: PromptStyle = .detailed) async -> Recording {
        var transcript = transcript
        (transcript.events, transcript.motions) = Keyframes.collapseClicks(transcript.events, motions: Motion.joiningHovers(motions, speech: transcript.speech))
        let stills = await Keyframes.make(events: transcript.events, speech: transcript.speech,
                                          motions: transcript.motions, cursorSamples: transcript.cursorSamples,
                                          duration: transcript.duration, video: video, maxSeparateImages: maxSeparateImages)
        transcript.framesLimited = stills.limited
        var ready = stills.complete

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
                do { try still.jpeg.write(to: url, options: .atomic) } catch { ready = false }
                urls.append(url)
                names.append("frame: \(url.lastPathComponent)")
            }
        }

        var refs: [LineID: String] = [:]
        for (i, still) in stills.frames.enumerated() {
            for m in still.frame.moments { refs[m.id] = names[i] }
        }
        for (id, i) in stills.nearest { refs[id] = "\(names[i]) (nearest)" }
        // A full-size storyboard has no separate files. Reuse its JPEGs for the
        // selected attachments without seeking through the movie a second time.
        var prompt: RecordingPrompt?
        if promptStyle != .detailed {
            let moments = stills.frames.enumerated().map { i, still in
                let url = pageCount == nil ? urls[i] : folder.appendingPathComponent("\(stem)-moment-\(i + 1).jpg")
                return RecordingPrompt.Picture(frame: still.frame, file: url, label: url.lastPathComponent)
            }
            let made = RecordingPrompt(transcript, pictures: moments, style: promptStyle)
            if pageCount != nil {
                for (i, moment) in moments.enumerated() where made.images.contains(moment.file) {
                    do { try stills.frames[i].jpeg.write(to: moment.file, options: .atomic) } catch { ready = false }
                }
            }
            prompt = made
        }
        return Recording(folder: folder,
                         videoURL: video,
                         transcriptURL: folder.appendingPathComponent("\(stem)-transcript.md"),
                         frameURLs: urls,
                         pdfURL: nil,
                         duration: transcript.duration, prompt: prompt, picturesReady: ready) { [transcript, refs, style] videoName, place in
            (place == .inFolder ? "The files named below are in \(folder.path). Open them before you act.\n\n" : "")
                + transcript.text(videoName: videoName, refs: refs, style: style)
        }
    }
}
