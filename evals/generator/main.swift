import AVFoundation
import ImageIO
import UniformTypeIdentifiers

// Remakes the app's output in several formats from a recording's video and events file.
//   generate backfill <recording folder>...
//   generate make <output folder> <recording folder>...
//   generate extras <output folder> <recording folder>...
//   generate compact <output folder> <recording folder>...
//   generate app <output folder> <recording folder>...
//   generate motions <recording folder>...
setvbuf(stdout, nil, _IONBF, 0)
let arguments = CommandLine.arguments.dropFirst()
let folders = { (n: Int) in arguments.dropFirst(n).map { URL(fileURLWithPath: $0, isDirectory: true) } }

func load(_ folder: URL) throws -> (stem: String, video: URL, log: EventLog) {
    let stem = folder.lastPathComponent
    return (stem, folder.appendingPathComponent("\(stem).mp4"), try EventLog.read(from: folder.appendingPathComponent("\(stem)-events.json")))
}

switch arguments.first {
case "backfill":
    for folder in folders(1) { try await backfill(folder) }
case "motions":
    for folder in folders(1) {
        let (stem, video, log) = try load(folder)
        let t = log.restored().transcript
        let clock = Date()
        let motions = await MotionDetector.find(in: video, duration: t.duration, screen: t.size, events: t.events,
                                                cursorSamples: t.cursorSamples, inkFade: log.inkFade)
        print("\(stem): \(motions.count) motions in \(String(format: "%.2f", Date().timeIntervalSince(clock)))s")
        for m in motions {
            print("  \(Output.stamp(m.before)) \(Output.stamp(m.start))–\(Output.stamp(m.end)) frames \(m.changes.count)",
                  "x \(Int(m.bounds.minX * 100))-\(Int(m.bounds.maxX * 100)) y \(Int(m.bounds.minY * 100))-\(Int(m.bounds.maxY * 100))",
                  m.isHover ? "hover" : "", m.click.map { "click \(Output.stamp(t.events[$0].time))" } ?? "")
        }
    }
case "make":
    let out = folders(1)[0], fm = FileManager.default
    for folder in folders(2) {
        let (stem, video, log) = try load(folder)
        let (transcript, motions) = log.restored()
        let all: [(name: String, motions: [Motion], images: Int)] = [
            ("TI", [], .max), ("TI-M", motions, .max), ("TP", [], 0), ("TP-M", motions, 0),
        ]
        for c in all {
            let target = out.appendingPathComponent("\(stem)/\(c.name)", isDirectory: true)
            // These are remade every time.
            try? fm.removeItem(at: target)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            let clock = Date()
            let made = await Output.package(transcript, motions: c.motions, video: video, folder: target, stem: stem, maxSeparateImages: c.images)
            let seconds = Date().timeIntervalSince(clock)
            try made.makeTranscript(nil, .attached).write(to: made.transcriptURL, atomically: true, encoding: .utf8)
            let bytes = try made.frameURLs.reduce(0) { try $0 + ($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
            print("\(stem) \(c.name): \(made.frameURLs.count) files, \(String(format: "%.2f MB, %.2fs", Double(bytes) / 1e6, seconds))")
        }
    }
case "extras":
    // Baselines that the app itself doesn't make: T and T-M are text only, FPS1 is one
    // still per second, V is the video.
    let out = folders(1)[0], fm = FileManager.default
    for folder in folders(2) {
        let (stem, video, log) = try load(folder)
        var (transcript, motions) = log.restored()
        func target(_ name: String) throws -> URL {
            let url = out.appendingPathComponent("\(stem)/\(name)", isDirectory: true)
            try? fm.removeItem(at: url)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        func write(_ t: Transcript, _ folder: URL, video: String? = nil) throws {
            try t.text(videoName: video, refs: [:], style: .images)
                .write(to: folder.appendingPathComponent("\(stem)-transcript.md"), atomically: true, encoding: .utf8)
        }
        try write(transcript, try target("T"))
        let v = try target("V")
        try write(transcript, v, video: video.lastPathComponent)
        try fm.copyItem(at: video, to: v.appendingPathComponent(video.lastPathComponent))
        let fps = try target("FPS1")
        try write(transcript, fps)
        let times = Array(stride(from: 0.0, to: transcript.duration, by: 1))
        _ = await Keyframes.images(at: times, in: video) { i, image -> Bool? in
            let url = fps.appendingPathComponent(String(format: "frame-at-%02dm%02ds.jpg", Int(times[i]) / 60, Int(times[i]) % 60))
            guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(d, image, [kCGImageDestinationLossyCompressionQuality: 0.5] as CFDictionary)
            return CGImageDestinationFinalize(d)
        }
        (transcript.events, transcript.motions) = Keyframes.collapseClicks(transcript.events, motions: motions)
        motions = []
        try write(transcript, try target("T-M"))
        print("\(stem): T, T-M, V, FPS1 (\(times.count) frames)")
    }
case "compact":
    // Variants of the small format.
    let out = folders(1)[0], fm = FileManager.default
    // CB is what the app does. The first six were made before changes to the same thing next
    // to each other were scaled down, so making them again gives slightly smaller pictures.
    let variants: [(name: String, options: Compact.Options)] = [
        ("C6", .init(contextWidth: 768, beforeWidth: 480, maxMoments: 6, skipsKnownBefore: false)), ("C12", .init(contextWidth: 768, beforeWidth: 480, maxMoments: 12, skipsKnownBefore: false)),
        ("C20", .init(contextWidth: 768, beforeWidth: 480, maxMoments: 20, skipsKnownBefore: false)), ("C20-S", .init(contextWidth: 768, beforeWidth: 480, maxMoments: 20, skipsKnownBefore: false, separate: true)),
        ("C12-640", .init(contextWidth: 640, beforeWidth: 400, maxMoments: 12, skipsKnownBefore: false)),
        ("C20-1024", .init(contextWidth: 1024, beforeWidth: 640, maxMoments: 20, skipsKnownBefore: false)),
        ("CB", .init()), ("CB-768", .init(contextWidth: 768, beforeWidth: 480)),
    ]
    for folder in folders(2) {
        let (stem, video, log) = try load(folder)
        var (transcript, motions) = log.restored()
        (transcript.events, transcript.motions) = Keyframes.collapseClicks(transcript.events, motions: motions)
        motions = []
        for v in variants {
            let target = out.appendingPathComponent("\(stem)/\(v.name)", isDirectory: true)
            try? fm.removeItem(at: target)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            let clock = Date()
            let made = await Compact.make(transcript, video: video, options: v.options)
            let seconds = Date().timeIntervalSince(clock)
            var names: [String] = []
            for (i, data) in made.images.enumerated() {
                names.append(String(format: "\(stem)-%02d.jpg", i + 1))
                try data.write(to: target.appendingPathComponent(names[i]))
            }
            try transcript.compactText(made, fileNames: names)
                .write(to: target.appendingPathComponent("\(stem)-transcript.md"), atomically: true, encoding: .utf8)
            print("\(stem) \(v.name): \(made.sheetOf.count) pictures in \(names.count) files, \(String(format: "%.2f MB, %.2fs", Double(made.images.reduce(0) { $0 + $1.count }) / 1e6, seconds))")
        }
    }
case "app":
    // Exactly what the app makes: the files for a chat, and the text for a terminal.
    let out = folders(1)[0], fm = FileManager.default
    for folder in folders(2) {
        let (stem, video, log) = try load(folder)
        var (transcript, motions) = log.restored()
        // Finds the motions again, for recordings from before something was added to that.
        if ProcessInfo.processInfo.environment["AGAIN"] != nil {
            motions = await MotionDetector.find(in: video, duration: transcript.duration, screen: transcript.size, events: transcript.events,
                                                cursorSamples: transcript.cursorSamples, inkFade: log.inkFade)
        }
        let target = out.appendingPathComponent(stem, isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let made = await Output.compact(transcript, motions: motions, video: video, folder: target, stem: stem)
        try made.textWithPaths.write(to: target.appendingPathComponent("pasted.txt"), atomically: true, encoding: .utf8)
        for limit in [20, 10] { print("at most \(limit): \(made.filesToShare(limit: limit).count) files") }
        print(made.filesToShare().map(\.path).joined(separator: "\n"))
    }
default:
    print("usage: generate backfill|make|extras|compact|app|motions …")
    exit(2)
}
