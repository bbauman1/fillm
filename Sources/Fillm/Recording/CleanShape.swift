import CoreGraphics
import Foundation

/// The shape that a rough stroke was meant to be. Drawing by hand is hard on a trackpad.
/// When in doubt there is none, and the stroke stays as it was drawn.
enum CleanShape: Equatable {
    case line(CGPoint, CGPoint)
    /// `head` is how long the two short lines at the tip are.
    case arrow(from: CGPoint, to: CGPoint, head: CGFloat)
    case rectangle(CGRect)
    case ellipse(CGRect)

    init?(_ stroke: [CGPoint]) {
        guard stroke.count > 1 else { return nil }
        let points = Self.dense(stroke)
        // The head may also have been drawn first.
        if let arrow = Self.arrow(points) ?? Self.arrow(points.reversed()) {
            self = arrow
        } else if Self.isStraight(points[...], within: 0.06) {
            self = Self.level(points[0], points[points.count - 1])
        } else if let closed = Self.closed(points) {
            self = closed
        } else {
            return nil
        }
    }

    /// An arrow whose head was drawn separately, in one stroke or two.
    init?(shaft: [CGPoint], head: [[CGPoint]]) {
        guard shaft.count > 1, !head.contains(where: \.isEmpty) else { return nil }
        for line in [shaft, shaft.reversed()] {
            if let arrow = Self.arrow(Self.dense(line + head.joined()), head: head.map(Self.dense)) {
                self = arrow
                return
            }
        }
        return nil
    }

    var path: CGPath {
        let path = CGMutablePath()
        switch self {
        case let .line(a, b): path.addLines(between: [a, b])
        case let .arrow(from, to, head):
            let back = atan2(from.y - to.y, from.x - to.x)
            let sides = [back - .pi / 6, back + .pi / 6].map { CGPoint(x: to.x + head * cos($0), y: to.y + head * sin($0)) }
            path.addLines(between: [from, to])
            path.addLines(between: [sides[0], to, sides[1]])
        case let .rectangle(r): path.addRect(r)
        case let .ellipse(r): path.addEllipse(in: r)
        }
        return path
    }

    // MARK: Recognizing

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    private static func length(_ p: ArraySlice<CGPoint>) -> CGFloat { zip(p, p.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) } }

    /// The same stroke with a point every few pixels, however fast it was drawn.
    private static func dense(_ p: [CGPoint]) -> [CGPoint] { dense(p, step: max(3, length(p[...]) / 500)) }

    private static func dense(_ p: [CGPoint], step: CGFloat) -> [CGPoint] {
        var out = [p[0]]
        for (a, b) in zip(p, p.dropFirst()) where a != b {
            let n = (distance(a, b) / step).rounded(.up)
            for i in 1...Int(n) { out.append(CGPoint(x: a.x + (b.x - a.x) * CGFloat(i) / n, y: a.y + (b.y - a.y) * CGFloat(i) / n)) }
        }
        return out
    }

    /// How far `p` is along the line from `a` to `b`, and to the side of it.
    private static func place(_ p: CGPoint, from a: CGPoint, to b: CGPoint) -> (along: CGFloat, side: CGFloat) {
        let c = distance(a, b), u = CGPoint(x: (b.x - a.x) / c, y: (b.y - a.y) / c)
        return ((p.x - a.x) * u.x + (p.y - a.y) * u.y, (p.x - a.x) * u.y - (p.y - a.y) * u.x)
    }

    private static func isStraight(_ p: ArraySlice<CGPoint>, within limit: CGFloat) -> Bool {
        guard let a = p.first, let b = p.last else { return false }
        let c = distance(a, b)
        return c >= 24 && length(p) <= 1.25 * c && p.allSatisfy { abs(place($0, from: a, to: b).side) <= max(3, limit * c) }
    }

    /// A line, exactly level or upright if it nearly was.
    private static func level(_ a: CGPoint, _ b: CGPoint) -> CleanShape {
        let w = abs(a.x - b.x), h = abs(a.y - b.y), mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        if h < 0.07 * w { return .line(CGPoint(x: a.x, y: mid.y), CGPoint(x: b.x, y: mid.y)) }
        if w < 0.07 * h { return .line(CGPoint(x: mid.x, y: a.y), CGPoint(x: mid.x, y: b.y)) }
        return .line(a, b)
    }

    /// A straight line to the tip, then something that goes back from there on both sides.
    /// `head` are the strokes that must all touch the tip, if the arrow wasn't drawn in one.
    private static func arrow(_ p: [CGPoint], head strokes: [[CGPoint]] = []) -> CleanShape? {
        let start = p[0], far = p.reduce(0) { max($0, distance(start, $1)) }
        guard far >= 30, let near = p.firstIndex(where: { distance(start, $0) >= 0.9 * far }) else { return nil }
        // The furthest it gets before it turns back.
        var t = near
        for i in near..<p.count {
            if distance(start, p[i]) > distance(start, p[t]) { t = i } else if distance(p[t], p[i]) > 6 { break }
        }
        let tip = p[t], shaft = distance(start, tip)
        guard isStraight(p[...t], within: 0.12) else { return nil }
        let head = p[t...].map { place($0, from: start, to: tip) }, size = p[t...].reduce(0) { max($0, distance(tip, $1)) }
        guard size >= 8, size <= 0.65 * shaft,
              let left = head.max(by: { $0.side < $1.side }), let right = head.min(by: { $0.side < $1.side }),
              let front = head.map(\.along).max(), front - shaft <= max(4, 0.35 * size),
              // A tick or an L only has one side.
              left.side >= 0.2 * size, -right.side >= 0.2 * size,
              shaft - left.along >= 0.2 * size, shaft - right.along >= 0.2 * size,
              strokes.allSatisfy({ $0.contains { distance(tip, $0) <= max(12, 0.4 * size) } }) else { return nil }
        return .arrow(from: start, to: tip, head: min(max(size, 16), 44, 0.5 * shaft))
    }

    private static func closed(_ stroke: [CGPoint]) -> CleanShape? {
        guard stroke.count >= 12 else { return nil }
        // It may go on for a bit after it has closed, or start with a hook. Cut where the ends are closest.
        let ends = stroke.count / 8, last = stroke.count - 1
        var cut = (0, last), least = CGFloat.infinity
        for i in stride(from: 0, to: ends, by: 2) {
            for j in stride(from: 0, to: ends, by: 2) {
                let gap = distance(stroke[i], stroke[last - j]) + 0.15 * CGFloat(i + j)
                if gap < least { (cut, least) = ((i, last - j), gap) }
            }
        }
        let p = stroke[cut.0...cut.1], xs = p.map(\.x), ys = p.map(\.y)
        guard let x = xs.min(), let right = xs.max(), let y = ys.min(), let top = ys.max() else { return nil }
        let box = CGRect(x: x, y: y, width: right - x, height: top - y), w = box.width, h = box.height
        // Around twice is fine, but not a scribble.
        guard min(w, h) >= 12, max(w, h) >= 24, length(p) <= 5.2 * (w + h) else { return nil }

        // Compared in a square, so that a flat one is told apart as well.
        func unit(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - x) / w, y: (p.y - y) / h) }
        let drawn = p.map(unit)
        /// How far the stroke is from an outline, and how much of the outline it covers.
        func fit(_ outline: [CGPoint]) -> (off: CGFloat, covered: CGFloat) {
            let outline = dense(outline, step: (w + h) / 60).map(unit)
            func nearest(_ a: CGPoint, _ all: [CGPoint]) -> CGFloat { all.reduce(.infinity) { min($0, distance(a, $1)) } }
            return (drawn.reduce(0) { $0 + nearest($1, outline) } / CGFloat(drawn.count),
                    CGFloat(outline.count { nearest($0, drawn) < 0.16 }) / CGFloat(outline.count))
        }
        let corners = [CGPoint(x: x, y: y), CGPoint(x: right, y: y), CGPoint(x: right, y: top), CGPoint(x: x, y: top)]
        let rectangle = fit(corners + [corners[0]])
        let ellipse = fit((0...96).map { CGPoint(x: box.midX + w / 2 * cos(.pi * CGFloat($0) / 48), y: box.midY + h / 2 * sin(.pi * CGFloat($0) / 48)) })
        // An ellipse stays this far from the corners of its box.
        let ellipseGap: CGFloat = 0.207
        let gap = corners.map(unit).reduce(0) { sum, corner in sum + drawn.reduce(.infinity) { min($0, distance(corner, $1)) } } / 4
        let isRectangle = rectangle.off + gap < ellipse.off + max(0, ellipseGap - gap)
        let best = isRectangle ? rectangle : ellipse
        guard best.off <= 0.075, best.covered >= 0.88 else { return nil }
        if isRectangle { return .rectangle(box) }
        // Nearly round means round. As wide as the longer side, so that it still goes around the same things.
        let d = max(w, h)
        return .ellipse(min(w, h) >= 0.85 * d ? CGRect(x: box.midX - d / 2, y: box.midY - d / 2, width: d, height: d) : box)
    }
}
