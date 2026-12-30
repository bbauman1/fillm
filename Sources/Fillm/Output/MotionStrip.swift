import CoreGraphics
import CoreText
import Foundation

/// Draws a motion as one picture: the changed region before, during and after.
enum MotionStrip {
    private static let band = 22, gap = 8

    /// Makes the strips for the given motions, keyed by the index that came with each.
    @concurrent
    static func make(_ motions: [(index: Int, motion: Motion)], in video: URL) async -> [Int: CGImage] {
        let tiles = motions.flatMap { item in item.motion.tileTimes.map { (index: item.index, motion: item.motion, time: $0) } }
        let crops = await Keyframes.images(at: tiles.map(\.time), in: video) { i, image in
            // Copied, so the full frames can be freed.
            crop(image, to: region(tiles[i].motion.bounds))
        }
        var out: [Int: CGImage] = [:]
        for (index, motion) in motions {
            let own = tiles.indices.filter { tiles[$0].index == index }.compactMap { i in crops[i].map { (tiles[i].time, $0) } }
            if own.count == motion.tileTimes.count, let strip = compose(own) { out[index] = strip }
        }
        return out
    }

    /// The changed region with some room around it, so it's clear what it belongs to.
    private static func region(_ b: CGRect) -> CGRect {
        let dx = max(b.width * 0.15, 0.03), dy = max(b.height * 0.15, 0.03)
        return b.insetBy(dx: -dx, dy: -dy).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    private static func crop(_ image: CGImage, to r: CGRect) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let rect = CGRect(x: r.minX * w, y: r.minY * h, width: r.width * w, height: r.height * h).integral
        guard let part = image.cropping(to: rect) else { return nil }
        // Half size if it's most of the screen; the tiles together are then about one screen.
        let scale: CGFloat = r.width * r.height > 0.6 ? 0.5 : 1
        guard let ctx = context(Int(rect.width * scale), Int(rect.height * scale)) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        return ctx.makeImage()
    }

    private static func compose(_ tiles: [(time: TimeInterval, image: CGImage)]) -> CGImage? {
        guard let first = tiles.first?.image else { return nil }
        let w = first.width, h = first.height + band
        // The grid with the shortest long edge: wide regions stack up, tall ones sit side by side.
        let options = Set([1, tiles.count, (tiles.count + 1) / 2]).map { columns -> (columns: Int, rows: Int) in
            (columns, (tiles.count + columns - 1) / columns)
        }
        func longEdge(_ o: (columns: Int, rows: Int)) -> Int { max(o.columns * (w + gap), o.rows * (h + gap)) }
        guard let grid = options.min(by: { (longEdge($0), $0.columns) < (longEdge($1), $1.columns) }),
              let ctx = context(grid.columns * (w + gap) - gap, grid.rows * (h + gap) - gap)
        else { return nil }
        ctx.setFillColor(CGColor(gray: 0.08, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        for (i, tile) in tiles.enumerated() {
            let x = (i % grid.columns) * (w + gap), top = ctx.height - (i / grid.columns) * (h + gap)
            ctx.draw(tile.image, in: CGRect(x: x, y: top - h, width: tile.image.width, height: tile.image.height))
            let role = i == 0 ? "before" : i == tiles.count - 1 ? "after" : "during"
            Keyframes.drawText("\(Output.stamp(tile.time)) \(role)", at: CGPoint(x: x + 8, y: top - band + 6), size: 14, ctx)
        }
        return ctx.makeImage()
    }

    private static func context(_ w: Int, _ h: Int) -> CGContext? {
        CGColorSpace(name: CGColorSpace.sRGB).flatMap {
            CGContext(data: nil, width: max(1, w), height: max(1, h), bitsPerComponent: 8, bytesPerRow: 0, space: $0,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        }
    }
}
