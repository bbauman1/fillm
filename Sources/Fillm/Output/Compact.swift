import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Makes the smallest pictures that still show what matters: a close-up of what each
/// moment is about at full size, and the whole screen, small, when it has changed.
/// The numbered pictures are packed onto a few sheets.
enum Compact {
    struct Options {
        /// Width of the pictures that show the whole screen.
        var contextWidth: CGFloat = 640
        /// Width of the whole screen just before and during a change.
        var beforeWidth: CGFloat = 400
        /// The most moments to show, or nil to go by the length. Marks are kept even beyond this.
        var maxMoments: Int?
        /// Leaves out the "before" of a change to the whole screen if an earlier picture shows it.
        var skipsKnownBefore = true
        /// One file per moment instead of sheets.
        var separate = false
        var quality = 0.6
    }

    struct Result {
        var images: [Data] = []
        var complete = true
        var frames: [Keyframes.Frame] = []
        /// What to look at for a transcript line, like "#3".
        var refs: [LineID: String] = [:]
        /// The sheet, from 0, that each numbered picture is on.
        var sheetOf: [Int] = []
        var limited = false
        /// Changes after which the screen looked like before.
        var undone: Set<LineID> = []
    }

    /// Pictures of this size aren't scaled down by any of the models we looked at.
    static let sheetSize = CGSize(width: 1536, height: 1024)
    private static let gap: CGFloat = 8, band: CGFloat = 22
    private static let minCrop = CGSize(width: 480, height: 300)
    /// Thumbnail cells that have to change before the whole screen is shown again. About 4%.
    private static let newScreenCells = 110

    /// One picture of a moment.
    private struct Tile {
        let time: TimeInterval
        let region: CGRect
        let scale: CGFloat
        let caption: String?
    }

    /// 12 for a minute, and one more for every 15 seconds after that.
    static func limit(for duration: TimeInterval) -> Int { min(30, 12 + max(0, Int((duration - 60) / 15))) }

    private struct Item {
        let number: Int
        let image: CGImage
    }

    @concurrent
    static func make(_ transcript: Transcript, video: URL, options: Options = Options()) async -> Result {
        let plan = await Keyframes.choose(events: transcript.events, speech: transcript.speech, motions: transcript.motions,
                                          cursorSamples: transcript.cursorSamples, duration: transcript.duration,
                                          video: video, maxFrames: options.maxMoments ?? limit(for: transcript.duration))
        let size = transcript.size
        var result = Result()
        result.limited = !plan.dropped.isEmpty

        // Decide what to show for each moment.
        var shown: Keyframes.Thumbnail?
        var moments: [(frame: Keyframes.Frame, tiles: [Tile])] = []
        for c in plan.kept {
            let isNew = c.frame.showsEnd || Keyframes.change(shown, c.thumbnail, ignoringCursor: true).cells > newScreenCells
            let knowsBefore = options.skipsKnownBefore && Keyframes.change(shown, c.before, ignoringCursor: true).cells <= Keyframes.sameMotionCells
            // A long change is shown before and after. If those are the same, like for a window
            // that opened and closed again, show what happened in between instead of after.
            var peak: TimeInterval?
            if let motion = c.frame.motion, motion.isLong, Keyframes.change(c.before, c.thumbnail, ignoringCursor: true).cells <= Keyframes.sameMotionCells {
                peak = await Keyframes.peak(of: motion, before: c.before, in: video, cursorSamples: transcript.cursorSamples)
                if peak != nil { result.undone.insert(c.frame.primary.id) }
            }
            let tiles = self.tiles(for: c.frame, peak: peak, knowsBefore: knowsBefore, newScreen: isNew, transcript: transcript, size: size, options: options)
            if tiles.contains(where: { $0.region.width > 0.95 && $0.region.height > 0.95 && $0.time >= c.frame.primary.frameTime - 0.01 }) { shown = c.thumbnail }
            if tiles.isEmpty {
                // Nothing new to see. The line points at the picture before it.
                if !moments.isEmpty { moments[moments.count - 1].frame.moments += c.frame.moments }
                continue
            }
            moments.append((c.frame, tiles))
        }

        let wanted = moments.enumerated().flatMap { i, m in m.tiles.map { (moment: i, tile: $0) } }
        let pictures = await Keyframes.images(at: wanted.map(\.tile.time), in: video) { i, image in
            crop(image, to: wanted[i].tile.region, scale: wanted[i].tile.scale)
        }
        result.complete = !moments.isEmpty && pictures.count == wanted.count
        var items: [Item] = []
        for (i, m) in moments.enumerated() {
            let own = wanted.indices.filter { wanted[$0].moment == i }.compactMap { j in pictures[j].map { (wanted[j].tile, $0) } }
            guard let image = compose(own, title: "#\(items.count + 1)  \(m.frame.label)") else { continue }
            result.frames.append(m.frame)
            items.append(Item(number: items.count + 1, image: image))
            for moment in m.frame.moments { result.refs[moment.id] = "#\(items.count)" }
        }
        // Each at its own time: a dropped frame can also stand for lines that came much later.
        for moment in plan.dropped.flatMap(\.moments) {
            let before = moments.lastIndex { $0.frame.primary.frameTime <= moment.frameTime + 0.05 } ?? 0
            if before < items.count { result.refs[moment.id] = "#\(before + 1)?" }
        }

        if options.separate {
            result.images = items.compactMap { jpeg($0.image, options.quality) }
            result.sheetOf = Array(items.indices)
        } else {
            for (i, sheet) in pack(items).enumerated() {
                guard let data = jpeg(sheet.image, options.quality) else { continue }
                result.images.append(data)
                result.sheetOf += Array(repeating: i, count: sheet.count)
            }
        }
        result.complete = result.complete && items.count == moments.count && result.sheetOf.count == items.count
            && result.sheetOf.allSatisfy { result.images.indices.contains($0) }
        return result
    }

    private static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

    private static func tiles(for frame: Keyframes.Frame, peak: TimeInterval?, knowsBefore: Bool, newScreen: Bool, transcript: Transcript, size: CGSize, options: Options) -> [Tile] {
        let time = frame.primary.frameTime
        let context = Tile(time: time, region: whole, scale: min(1, options.contextWidth / size.width), caption: nil)

        if let motion = frame.motion {
            let b = motion.bounds
            let region = b.insetBy(dx: -max(b.width * 0.15, 0.03), dy: -max(b.height * 0.15, 0.03)).intersection(whole)
            let large = region.width * region.height > 0.4
            let r = large ? whole : atLeast(minCrop, region, size)
            // No part of the screen gets more pixels than the whole screen does, down to half size.
            func scale(_ width: CGFloat) -> CGFloat {
                let whole = width / size.width
                return large ? min(1, whole) : min(1, max(0.5, whole / sqrt(r.width * r.height)))
            }
            // Before and during only have to show what moved, so they can be smaller.
            let after = scale(options.contextWidth), before = scale(options.beforeWidth)
            let times = peak.map { [motion.before, $0] } ?? (motion.tileTimes.count > 3 ? [motion.tileTimes[0], motion.tileTimes[1], motion.tileTimes[3]] : motion.tileTimes)
            return times.enumerated().dropFirst((large || motion.isLong) && knowsBefore ? 1 : 0).map { i, t in
                let last = i == times.count - 1
                return Tile(time: t, region: r, scale: last ? after : before, caption: i == 0 ? "before" : last && peak == nil ? "after" : "during")
            }
        }

        // What the moment is about.
        var regions: [CGRect] = [], pointing = false
        for m in frame.moments {
            switch m.id {
            case .mark(let n):
                for case let .mark(number, bounds, _) in transcript.events.map(\.kind) where number == n { regions.append(bounds) }
            case .click(let i):
                if case let .click(p, _) = transcript.events[i].kind { regions.append(CGRect(origin: p, size: .zero)) }
            case .say(let i):
                if transcript.speech[i].text.range(of: Keyframes.pointingWords, options: [.regularExpression, .caseInsensitive]) != nil { pointing = true }
            case .motion, .end: break
            }
        }
        if regions.isEmpty, pointing, let c = Output.cursor(at: time, in: transcript.cursorSamples) {
            regions = [CGRect(origin: c, size: .zero)]
        }
        guard var region = regions.first else { return newScreen ? [context] : [] }
        region = regions.dropFirst().reduce(region) { $0.union($1) }
        // The margin also has to fit the badge, which is up to 30 points outside of the stroke.
        region = region.insetBy(dx: -max(region.width * 0.2, 44 / size.width), dy: -max(region.height * 0.2, 44 / size.height)).intersection(whole)
        region = atLeast(minCrop, region, size)
        // A close-up of most of the screen is a picture of the whole screen, so make that one sharper.
        if region.width * region.height > 0.5 {
            return [Tile(time: time, region: whole, scale: min(1, 1024 / size.width), caption: nil)]
        }
        let close = Tile(time: time, region: region, scale: min(1, 900 / (region.width * size.width)), caption: newScreen ? "close-up" : nil)
        return newScreen ? [context, close] : [close]
    }

    /// Grows a normalized region to at least the size in pixels, and keeps it on the screen.
    private static func atLeast(_ least: CGSize, _ r: CGRect, _ size: CGSize) -> CGRect {
        let w = min(1, max(r.width, least.width / size.width)), h = min(1, max(r.height, least.height / size.height))
        return CGRect(x: min(max(0, r.midX - w / 2), 1 - w), y: min(max(0, r.midY - h / 2), 1 - h), width: w, height: h)
    }

    private static func crop(_ image: CGImage, to r: CGRect, scale: CGFloat) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let rect = CGRect(x: r.minX * w, y: r.minY * h, width: r.width * w, height: r.height * h).integral
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard let part = image.cropping(to: rect), let ctx = context(rect.width * scale, rect.height * scale) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        return ctx.makeImage()
    }

    /// Puts a moment's pictures together under its title, in whichever layout wastes least.
    private static func compose(_ tiles: [(tile: Tile, image: CGImage)], title: String) -> CGImage? {
        guard !tiles.isEmpty else { return nil }
        let captioned = tiles.contains { $0.tile.caption != nil }
        let cap = captioned ? band : 0
        func row(_ s: ArraySlice<CGSize>, at o: CGPoint) -> [CGRect] {
            var x = o.x
            return s.map { defer { x += $0.width + gap }; return CGRect(origin: CGPoint(x: x, y: o.y), size: $0) }
        }
        func column(_ s: ArraySlice<CGSize>, at o: CGPoint) -> [CGRect] {
            var y = o.y
            return s.map { defer { y += $0.height + gap }; return CGRect(origin: CGPoint(x: o.x, y: y), size: $0) }
        }
        func layouts(_ shrink: CGFloat) -> [[CGRect]] {
            let sizes = tiles.map { CGSize(width: CGFloat($0.image.width) * shrink, height: CGFloat($0.image.height) * shrink + cap) }
            var all = [row(sizes[...], at: .zero), column(sizes[...], at: .zero)]
            if sizes.count > 2 {
                let first = sizes.dropLast(), last = sizes.count - 1
                let left = column(first, at: .zero)
                all.append(left + [CGRect(origin: CGPoint(x: left.map(\.maxX).max()! + gap, y: 0), size: sizes[last])])
                let top = row(first, at: .zero)
                all.append(top + [CGRect(origin: CGPoint(x: 0, y: top.map(\.maxY).max()! + gap), size: sizes[last])])
            }
            return all
        }
        func extent(_ l: [CGRect]) -> CGRect { l.reduce(.zero) { $0.union($1) } }
        func shrink(_ l: [CGRect]) -> CGFloat {
            let e = extent(l)
            return min(1, (sheetSize.width - 20) / e.width, (sheetSize.height - band - 3 * cap - 2 * gap) / (e.height - cap))
        }
        // The layout that stays sharpest for its size. It's shrunk if it doesn't fit on a sheet.
        let options = layouts(1)
        func cost(_ i: Int) -> CGFloat { extent(options[i]).width * extent(options[i]).height / pow(shrink(options[i]), 2) }
        guard let pick = options.indices.min(by: { cost($0) < cost($1) }) else { return nil }
        let best = layouts(shrink(options[pick]))[pick]
        let e = extent(best)
        guard let ctx = context(max(e.width, 260), e.height + band) else { return nil }
        let height = CGFloat(ctx.height)
        ctx.setFillColor(CGColor(gray: 0.08, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(ctx.width), height: height))
        Keyframes.drawText(title, at: CGPoint(x: 6, y: height - band + 6), size: 14, ctx)
        for (rect, t) in zip(best, tiles) {
            let top = height - band - rect.minY
            ctx.interpolationQuality = .high
            ctx.draw(t.image, in: CGRect(x: rect.minX, y: top - rect.height, width: rect.width, height: rect.height - cap))
            if let caption = t.tile.caption {
                Keyframes.drawText("\(Output.stamp(t.tile.time)) \(caption)", at: CGPoint(x: rect.minX + 6, y: top - band + 7), size: 13, ctx)
            }
        }
        return ctx.makeImage()
    }

    /// Fills sheets with the pictures in order, each as high up as it fits.
    private static func pack(_ items: [Item]) -> [(image: CGImage, count: Int)] {
        var sheets: [(image: CGImage, count: Int)] = []
        var rest = items[...]
        while !rest.isEmpty {
            var count = 1
            while count < rest.count, place(rest.prefix(count + 1), width: sheetSize.width) != nil { count += 1 }
            let own = rest.prefix(count)
            let spots = place(own, width: sheetSize.width) ?? own.prefix(1).map { CGRect(x: 0, y: 0, width: $0.image.width, height: $0.image.height) }
            let e = spots.reduce(CGRect.zero) { $0.union($1) }
            if let ctx = context(e.width, e.height) {
                ctx.setFillColor(CGColor(gray: 0.35, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: e.width, height: e.height))
                for (r, item) in zip(spots, own) { ctx.draw(item.image, in: CGRect(x: r.minX, y: e.height - r.maxY, width: r.width, height: r.height)) }
                if let image = ctx.makeImage() { sheets.append((image, count)) }
            }
            rest = rest.dropFirst(count)
        }
        return sheets
    }

    /// Where each picture goes on a sheet of this width, or nil if they don't all fit.
    private static func place(_ items: ArraySlice<Item>, width: CGFloat) -> [CGRect]? {
        var placed: [CGRect] = []
        for item in items {
            let size = CGSize(width: item.image.width, height: item.image.height)
            let xs = ([0] + placed.map { $0.maxX + gap }).sorted(), ys = ([0] + placed.map { $0.maxY + gap }).sorted()
            let spots = ys.lazy.flatMap { y in xs.lazy.map { CGRect(origin: CGPoint(x: $0, y: y), size: size) } }
            guard let spot = spots.first(where: { r in
                r.maxX <= width && r.maxY <= sheetSize.height && !placed.contains { $0.intersects(r.insetBy(dx: -gap / 2, dy: -gap / 2)) }
            }) else { return nil }
            placed.append(spot)
        }
        return placed
    }

    private static func context(_ w: CGFloat, _ h: CGFloat) -> CGContext? {
        CGColorSpace(name: CGColorSpace.sRGB).flatMap {
            CGContext(data: nil, width: max(1, Int(w.rounded())), height: max(1, Int(h.rounded())), bitsPerComponent: 8, bytesPerRow: 0,
                      space: $0, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        }
    }

    /// Writes a PDF with an image on each page.
    static func writePDF(_ images: [Data], to url: URL) -> Bool {
        let temporary = url.appendingPathExtension(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let pdf = CGContext(temporary as CFURL, mediaBox: nil, nil) else { return false }
        for data in images {
            // Made from the JPEG itself, so it's stored as it is.
            guard let provider = CGDataProvider(data: data as CFData),
                  let image = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return false }
            var box = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            pdf.beginPage(mediaBox: &box)
            pdf.draw(image, in: box)
            pdf.endPage()
        }
        pdf.closePDF()
        return Output.publishPDF(temporary, pages: images.count, to: url)
    }

    private static func jpeg(_ image: CGImage, _ quality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}

extension Transcript {
    private static let videoHint = ". The pictures are enough for most things. If you need a moment that they don't show, take frames from this with ffmpeg."

    /// The short transcript that goes with `Compact` pictures. `fileOf` names the file that each numbered picture is in.
    func compactText(_ pictures: Compact.Result, fileNames: [String], folder: URL? = nil, videoName: String? = nil) -> String {
        func percent(_ r: CGRect) -> String {
            "x \(Int((r.minX * 100).rounded()))–\(Int((r.maxX * 100).rounded()))%, y \(Int((r.minY * 100).rounded()))–\(Int((r.maxY * 100).rounded()))%"
        }
        func see(_ id: LineID) -> String { pictures.refs[id].map { " → \($0)" } ?? "" }
        var lines: [(TimeInterval, Int, String)] = []
        for (i, s) in speech.enumerated() {
            let at = Output.cursor(at: s.start, in: cursorSamples).map { " (cursor \(Output.pct($0)))" } ?? ""
            lines.append((s.start, 1, "SAY: \(s.text)\(at)\(see(.say(i)))"))
        }
        for (i, e) in events.enumerated() {
            switch e.kind {
            case let .mark(n, b, end):
                let what = e.shape.map { shape in shape.tip.map { " (arrow to \(Output.pct($0)))" } ?? " (\(shape.kind.rawValue))" } ?? ""
                lines.append((e.time, 0, "MARK \(n)\(what), drawn until \(Output.stamp(end)): \(percent(b))\(see(.mark(n)))"))
            case let .click(p, count): lines.append((e.time, 0, "CLICK\(count > 1 ? " ×\(count)" : "") at \(Output.pct(p))\(see(.click(i)))"))
            case .clearInk: lines.append((e.time, 0, "INK CLEARED"))
            }
        }
        for (i, m) in motions.enumerated() {
            lines.append((m.start, 1, "CHANGE\(m.click != nil ? " after click" : m.isHover ? " while hovering" : "") (\(String(format: "%.1f", m.end - m.before))s\(pictures.undone.contains(.motion(i)) ? ", then back to how it was" : "")): \(percent(m.bounds))\(see(.motion(i)))"))
        }
        for f in fronts { lines.append((f.time, -1, "APP: \(f.text)")) }
        for p in pauses { lines.append((p.time, 3, p.text)) }
        lines.sort { ($0.0, $0.1) < ($1.0, $1.1) }
        let apps = fronts.isEmpty ? "" : " APP is the app in front and the title of its window, each time that changes."
        let only = part.map { " I recorded only \($0), not the whole screen: \"the screen\" here means that part." } ?? ""

        var files = ""
        for (i, name) in fileNames.enumerated() {
            let own = pictures.sheetOf.indices.filter { pictures.sheetOf[$0] == i }.map { $0 + 1 }
            guard let a = own.first, let b = own.last else { continue }
            files += "- \(name): \(a == b ? "#\(a)" : "#\(a)–#\(b)")\n"
        }
        let place = folder.map { "The files are in \($0.path). Open all the pictures before you act, at once if you can.\n\n" } ?? ""
        let limit = pictures.limited ? " \"#3?\" means that moment has no picture of its own, and #3 is the closest one before it." : ""
        let note = transcriptionNote.map { "\nNote: my voice is missing from this text (\($0)). Go by the pictures, marks and clicks.\n" }
            ?? (speech.isEmpty ? "\nNote: I didn't say anything.\n" : speechNote.map { "\nNote: \($0)\n" } ?? "")
        return """
        # Screen recording with my feedback (\(Output.stamp(duration)) long, \(Int(size.width))x\(Int(size.height)))

        I recorded my screen while talking, clicking and drawing. Look at the pictures before you act: "this" and "here" mean what my cursor (yellow ring) is on. A red pulse is a click. Red ink is a mark I drew, with its number in a badge.

        Pictures are numbered #1, #2… in order of time, and lines below point to them with →. Each is headed with its time. A picture is either the whole screen, made smaller, or a close-up at full size. CHANGE is something that moved or changed on screen, shown before, during and after. If the picture before it already shows the "before", that is left out. A line that points to an earlier picture means the screen looked like that again.\(limit)\(apps)\(only) Positions are percentages of the screen from its top left.

        \(place)\(files)\(videoName.map { "- \($0): the whole recording\(folder == nil ? "" : Self.videoHint)\n" } ?? "")
        ## Timeline

        \(lines.map { "\(Output.stamp($0.0)) \($0.2)" }.joined(separator: "\n"))
        \(note)
        """
    }
}
