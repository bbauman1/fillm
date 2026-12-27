import CoreGraphics
import Foundation

struct MarkShape: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable { case circle, rectangle, underline, line, arrow, scribble }

    var kind: Kind
    var tip: CGPoint?

    func moved(_ place: (CGPoint) -> CGPoint) -> MarkShape { MarkShape(kind: kind, tip: tip.map(place)) }

    static func read(_ points: [CGPoint]) -> MarkShape? {
        guard points.count >= 3, let first = points.first, let last = points.last else { return nil }
        var length: CGFloat = 0
        var box = CGRect(origin: first, size: .zero)
        for (a, b) in zip(points, points.dropFirst()) {
            length += hypot(b.x - a.x, b.y - a.y)
            box = box.union(CGRect(origin: b, size: .zero))
        }
        let span = max(box.width, box.height)
        guard length >= 30, span >= 20 else { return nil }

        if let tip = arrowTip(points, length: length) { return MarkShape(kind: .arrow, tip: tip) }

        let reach = hypot(last.x - first.x, last.y - first.y)
        if reach > 0, length / reach < 1.12 {
            let flat = abs(last.y - first.y) < abs(last.x - first.x) * 0.2
            return MarkShape(kind: flat ? .underline : .line)
        }
        if isLoop(points, box: box) { return MarkShape(kind: .circle) }
        if reversals(points) >= 4, length > 2.2 * (box.width + box.height) { return MarkShape(kind: .scribble) }
        return nil
    }

    private static func arrowTip(_ points: [CGPoint], length: CGFloat) -> CGPoint? {
        let first = points[0]
        var far = 0, reach: CGFloat = 0, shaft: CGFloat = 0, run: CGFloat = 0
        for i in 1..<points.count {
            run += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
            let d = hypot(points[i].x - first.x, points[i].y - first.y)
            if d > reach { reach = d; far = i; shaft = run }
        }
        guard reach >= 40, far < points.count - 1, shaft / reach < 1.1 else { return nil }
        let tip = points[far], head = length - shaft
        guard head >= max(14, reach * 0.12), head <= reach * 1.3 else { return nil }
        let ux = (tip.x - first.x) / reach, uy = (tip.y - first.y) / reach
        var aside: CGFloat = 0
        for p in points[(far + 1)...] {
            guard hypot(p.x - tip.x, p.y - tip.y) <= reach * 0.5 else { return nil }
            aside = max(aside, abs((p.x - first.x) * uy - (p.y - first.y) * ux))
        }
        return aside >= max(6, reach * 0.06) ? tip : nil
    }

    private static func isLoop(_ points: [CGPoint], box: CGRect) -> Bool {
        let center = CGPoint(x: box.midX, y: box.midY)
        let near = min(box.width, box.height) / 2 * 0.25
        var turned: CGFloat = 0, inside = 0
        var before = atan2(points[0].y - center.y, points[0].x - center.x)
        for p in points {
            if hypot(p.x - center.x, p.y - center.y) < near { inside += 1 }
            let angle = atan2(p.y - center.y, p.x - center.x)
            var step = angle - before
            if step > .pi { step -= 2 * .pi }
            if step < -.pi { step += 2 * .pi }
            turned += step
            before = angle
        }
        return abs(turned) >= 1.75 * .pi && inside * 20 <= points.count && CGFloat(reversals(points)) <= abs(turned) / .pi + 1.5
    }

    private static func reversals(_ points: [CGPoint]) -> Int {
        func count(_ value: (CGPoint) -> CGFloat) -> Int {
            var turns = 0, heading = 0, high = value(points[0]), low = high
            for p in points {
                let v = value(p)
                high = max(high, v)
                low = min(low, v)
                if heading >= 0, high - v >= 8 {
                    if heading > 0 { turns += 1 }
                    heading = -1
                    low = v
                } else if heading <= 0, v - low >= 8 {
                    if heading < 0 { turns += 1 }
                    heading = 1
                    high = v
                }
            }
            return turns
        }
        return max(count(\.x), count(\.y))
    }
}

extension MarkShape {
    init(_ shape: CleanShape) {
        switch shape {
        case let .line(a, b): self.init(kind: abs(b.y - a.y) < abs(b.x - a.x) * 0.2 ? .underline : .line)
        case let .arrow(_, to, _): self.init(kind: .arrow, tip: to)
        case .rectangle: self.init(kind: .rectangle)
        case .ellipse: self.init(kind: .circle)
        }
    }
}

struct InkPoint {
    var at: CGPoint
    var width: CGFloat
    var run: CGFloat
}

enum Ink {
    static let wide: CGFloat = 6.4
    static let thin: CGFloat = 3.6
    static let step: CGFloat = 2.5

    private static let round: [CGPoint] = (0..<16).map { i in
        let turn = -CGFloat(i) / 16 * 2 * .pi
        return CGPoint(x: cos(turn), y: sin(turn))
    }

    static func width(speed: CGFloat) -> CGFloat {
        let slow: CGFloat = 150, fast: CGFloat = 1800
        let part = min(1, max(0, (speed - slow) / (fast - slow)))
        return wide - (wide - thin) * part
    }

    static func lead(_ run: CGFloat) -> CGFloat { min(1, 0.5 + run / 28) }

    static func dot(_ path: CGMutablePath, _ p: InkPoint) {
        let r = p.width / 2
        path.addLines(between: round.map { CGPoint(x: p.at.x + $0.x * r, y: p.at.y + $0.y * r) })
        path.closeSubpath()
    }

    static func piece(_ path: CGMutablePath, _ a: InkPoint, _ b: InkPoint) {
        let dx = b.at.x - a.at.x, dy = b.at.y - a.at.y, d = hypot(dx, dy)
        if d > 0.01 {
            let nx = -dy / d, ny = dx / d, ra = a.width / 2, rb = b.width / 2
            path.addLines(between: [CGPoint(x: a.at.x + nx * ra, y: a.at.y + ny * ra), CGPoint(x: b.at.x + nx * rb, y: b.at.y + ny * rb),
                                    CGPoint(x: b.at.x - nx * rb, y: b.at.y - ny * rb), CGPoint(x: a.at.x - nx * ra, y: a.at.y - ny * ra)])
            path.closeSubpath()
        }
        dot(path, b)
    }

    static func whole(_ points: [InkPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first, let total = points.last?.run else { return path }
        func eased(_ p: InkPoint) -> InkPoint {
            var p = p
            p.width *= min(1, 0.45 + (total - p.run) / 32)
            return p
        }
        dot(path, eased(first))
        for (a, b) in zip(points, points.dropFirst()) { piece(path, eased(a), eased(b)) }
        return path
    }
}
