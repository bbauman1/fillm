import AppKit

/// Draws rough shapes with made-up mouse events, on an overlay that isn't on the screen.
@MainActor
enum DrawCheck {
    /// Without any window, input or clipboard: scripts/draw-check.sh
    static func run(writingTo url: URL) throws {
        var lines = ["## drawing"], pictures: [(raw: [[CGPoint]], shape: CleanShape?)] = []
        func note(_ what: String, _ ok: Bool) { lines.append("\(ok ? "ok  " : "FAIL") \(what)") }

        // Always the same ones.
        var seed: UInt64 = 7
        func random(_ range: ClosedRange<CGFloat>) -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return range.lowerBound + (range.upperBound - range.lowerBound) * CGFloat(seed >> 33) / CGFloat(1 << 31)
        }
        /// Through these points with an unsteady hand, moved and turned.
        func rough(_ corners: [CGPoint], _ wobble: CGFloat, turn: CGFloat = 0) -> [CGPoint] {
            let phases = (0..<6).map { _ in random(0...6.28) }
            var points: [CGPoint] = []
            for (a, b) in zip(corners, corners.dropFirst()) {
                let n = max(1, Int(hypot(a.x - b.x, a.y - b.y) / 5))
                for i in 0..<n { points.append(CGPoint(x: a.x + (b.x - a.x) * CGFloat(i) / CGFloat(n), y: a.y + (b.y - a.y) * CGFloat(i) / CGFloat(n))) }
            }
            points.append(corners[corners.count - 1])
            return points.enumerated().map { i, p in
                let t = 6.28 * CGFloat(i) / CGFloat(points.count)
                @MainActor func off(_ k: Int) -> CGFloat { (0..<3).reduce(0) { $0 + wobble * sin(phases[k + $1] + t * (1.7 * CGFloat($1) + 1)) / CGFloat($1 + 1) } + random(-0.7...0.7) }
                let q = CGPoint(x: p.x + off(0), y: p.y + off(3))
                return CGPoint(x: 700 + q.x * cos(turn) - q.y * sin(turn), y: 500 + q.x * sin(turn) + q.y * cos(turn))
            }
        }
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func rectangle() -> [CGPoint] {
            let w = random(80...500), h = random(40...300)
            var c = [p(0, 0), p(w, 0), p(w, h), p(0, h)].map { p($0.x + random(-0.03...0.03) * w, $0.y + random(-0.05...0.05) * h) }
            c.append(p(c[0].x + random(-8...8), c[0].y + random(-8...8)))
            return rough(c, min(w, h) * 0.02 + 1, turn: random(-0.04...0.04))
        }
        func oval() -> [CGPoint] {
            let w = random(60...500), h = random(40...300), from = random(0...6.28), turns = random(0.95...1.1)
            return rough((0...60).map { let a = from + 6.28 * turns * CGFloat($0) / 60; return p(w / 2 * cos(a), h / 2 * sin(a)) }, min(w, h) * 0.02 + 1)
        }
        func arrow(_ corners: (CGPoint, CGPoint, CGPoint, CGPoint) -> [CGPoint]) -> [CGPoint] {
            let l = random(70...500), h = min(random(16...45), l * 0.45), a = random(0.45...0.9), b = random(0.45...0.9)
            return rough(corners(p(0, 0), p(l, 0), p(l - h * cos(a), h * sin(a)), p(l - h * cos(b), -h * sin(b))), 1.5, turn: random(0...6.28))
        }
        func share(_ name: String, _ make: () -> [CGPoint], _ isRight: (CleanShape?) -> Bool, atLeast: Int = 95) {
            let strokes = (0..<100).map { _ in make() }, shapes = strokes.map { CleanShape($0) }, right = shapes.count(where: isRight)
            for i in 0..<3 { pictures.append(([strokes[i]], shapes[i])) }
            note("\(name): \(right) of 100", right >= atLeast)
        }
        share("rough rectangles", rectangle, { if case .rectangle = $0 { return true } else { return false } })
        share("rough circles and ovals", oval, { if case .ellipse = $0 { return true } else { return false } })
        let isArrow: (CleanShape?) -> Bool = { if case .arrow = $0 { return true } else { return false } }
        share("arrows in one stroke", { arrow { [$0, $1, $2, $1, $3] } }, isArrow)
        share("arrows with a triangle", { arrow { [$0, $1, $2, $3, $1] } }, isArrow)
        share("arrows with the head first", { arrow { [$2, $1, $3, $1, $0] } }, isArrow, atLeast: 90)
        share("lines", { rough([p(0, 0), p(random(60...500), 0)], 1.5, turn: random(0...6.28)) }, { if case .line = $0 { return true } else { return false } })
        for (name, corners) in [("a tick", [p(0, 0), p(40, -45), p(120, 70)]), ("a zigzag", [p(0, 0), p(40, 80), p(80, 0), p(120, 80), p(160, 0)]),
                                ("a cross", [p(0, 0), p(100, 100), p(100, 0), p(0, 100)]), ("an L", [p(0, 120), p(0, 0), p(120, 0)]),
                                ("a triangle", [p(0, 0), p(160, 0), p(80, 130), p(0, 0)]), ("a U", [p(0, 120), p(0, 0), p(120, 0), p(120, 120)])] {
            share("\(name) stays as it is", { rough(corners, 2) }, { $0 == nil })
        }
        note("a dot or nothing at all is no shape", CleanShape([p(3, 3), p(3, 3)]) == nil && CleanShape([]) == nil && CleanShape([p(3, 3)]) == nil)

        // With the overlay.
        let screen = NSScreen.main ?? NSScreen.screens[0]
        /// Draws strokes 0.4 s apart, or `pause`. Returns the marks that were kept and where they are, in points.
        func draw(_ strokes: [[CGPoint]], shift: Bool = false, pause: TimeInterval = 0.4, clean: Bool = true) -> [(number: Int, start: TimeInterval, bounds: CGRect)] {
            let overlay = OverlayController(screen: screen), size = overlay.view.bounds.size
            var marks: [(number: Int, start: TimeInterval, bounds: CGRect)] = [], now = 100.0
            overlay.clock = { now }
            overlay.view.cleansShapes = clean
            overlay.onEvent = { e in
                guard case let .mark(n, b, _) = e.kind else { return }
                marks.append((n, e.time, CGRect(x: b.minX * size.width, y: (1 - b.maxY) * size.height, width: b.width * size.width, height: b.height * size.height)))
            }
            overlay.onMarkDropped = { n in marks.removeAll { $0.number == n } }
            overlay.toggleDrawMode()
            for stroke in strokes {
                for (i, point) in stroke.enumerated() {
                    let types: [NSEvent.EventType] = (i == 0 ? [.leftMouseDown] : [.leftMouseDragged]) + (i == stroke.count - 1 ? [.leftMouseUp] : [])
                    for type in types {
                        guard let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: shift ? .shift : [], timestamp: now,
                                                         windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                        switch type {
                        case .leftMouseDown: overlay.view.mouseDown(with: e)
                        case .leftMouseDragged: overlay.view.mouseDragged(with: e)
                        default: overlay.view.mouseUp(with: e)
                        }
                    }
                    now += 0.01
                }
                now += pause
            }
            overlay.close()
            return marks
        }
        func near(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.maxX - b.maxX) + abs(a.maxY - b.maxY) < 1 }
        let area = CGRect(x: 200, y: 250, width: 300, height: 120)
        for (from, to) in [(p(200, 250), p(500, 370)), (p(500, 250), p(200, 370)), (p(500, 370), p(200, 250))] {
            let marks = draw([[from, p(600, 600), to]], shift: true)
            note("shift draws a rectangle from \(from) to \(to)", marks.count == 1 && near(marks[0].bounds, area))
        }
        note("but not a tiny one", draw([[p(200, 200), p(300, 300), p(205, 205)]], shift: true).isEmpty)
        let shaft = rough([p(-200, 0), p(0, 0)], 1), head = rough([p(-28, 22), p(0, 0), p(-28, -22)], 1), halves = [rough([p(0, 0), p(-28, 22)], 0.5), rough([p(0, 0), p(-28, -22)], 0.5)]
        pictures.append(([shaft, head], CleanShape(shaft: shaft, head: [head])))
        pictures.append(([shaft] + halves, CleanShape(shaft: shaft, head: halves)))
        let two = draw([shaft, head]), three = draw([shaft] + halves)
        note("a line and its head are one arrow", two.count == 1 && two[0].number == 1 && two[0].start == 100)
        note("also if the head is two strokes", three.count == 1 && three[0].number == 1 && three[0].start == 100)
        note("also if the line was drawn from the tip", draw([shaft.reversed(), head]).count == 1)
        note("the next mark is number 2", draw([shaft, head, [p(100, 100), p(300, 100)]]).map(\.number) == [1, 2])
        note("not if the head comes much later", draw([shaft, head], pause: 3).count == 2)
        note("not if it's elsewhere", draw([shaft, head.map { p($0.x + 90, $0.y + 90) }]).count == 2)
        note("not if shapes aren't cleaned up", draw([shaft, head], clean: false).count == 2)
        note("two lines stay two", draw([shaft, shaft.map { p($0.x, $0.y - 40) }]).count == 2)

        // Shift along with Control.
        func isDrawing(shift: Bool, other: Bool = false, keys: UInt32 = 0) -> Bool {
            var key = DrawKey()
            key.update(control: true, otherModifiers: false, keys: 0, mouseDown: false, now: 1)
            key.update(control: true, otherModifiers: other, shift: shift, keys: keys, mouseDown: false, now: 1.1)
            return key.isDrawing
        }
        note("⌃⇧ draws", isDrawing(shift: true))
        note("⌃⇧⌘ and ⌃⇧ with a letter don't", !isDrawing(shift: true, other: true) && !isDrawing(shift: true, keys: 1))

        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        try picture(pictures).write(to: url.deletingPathExtension().appendingPathExtension("png"))
    }

    /// Each stroke in gray, and what it becomes in red.
    private static func picture(_ all: [(raw: [[CGPoint]], shape: CleanShape?)]) throws -> Data {
        let tile: CGFloat = 220, columns = 6, rows = (all.count + columns - 1) / columns
        guard let context = CGContext(data: nil, width: Int(tile) * columns, height: Int(tile) * rows, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CocoaError(.featureUnsupported) }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill([CGRect(x: 0, y: 0, width: tile * CGFloat(columns), height: tile * CGFloat(rows))])
        for (i, item) in all.enumerated() {
            let drawn = CGMutablePath()
            item.raw.forEach { drawn.addLines(between: $0) }
            let box = drawn.boundingBoxOfPath, scale = min(1, (tile - 40) / max(box.width, box.height))
            context.saveGState()
            context.translateBy(x: tile * (CGFloat(i % columns) + 0.5), y: tile * (CGFloat(rows - 1 - i / columns) + 0.5))
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -box.midX, y: -box.midY)
            context.setLineWidth(3 / scale)
            context.setStrokeColor(gray: 0.6, alpha: 1)
            context.addPath(drawn)
            context.strokePath()
            if let shape = item.shape {
                context.setStrokeColor(OverlayView.inkColor)
                context.addPath(shape.path)
                context.strokePath()
            }
            context.restoreGState()
        }
        guard let image = context.makeImage(), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return png
    }
}
