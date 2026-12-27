import AppKit

@MainActor
enum InkCheck {
    static func run(writingTo url: URL) throws {
        var lines: [String] = []
        let size = CGSize(width: 1100, height: 520)
        let view = OverlayView(frame: CGRect(origin: .zero, size: size))
        view.fadeAfter = 0
        var seen: [Int: MarkShape?] = [:]
        view.onStrokeFinished = { number, _, _, shape in seen[number] = .some(shape) }
        var clock: TimeInterval = 10, count = 0

        func draw(_ points: [CGPoint], pace: (Int) -> TimeInterval = { _ in 1.0 / 120 }) -> MarkShape? {
            func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: clock, windowNumber: 0, context: nil,
                                   eventNumber: 0, clickCount: 1, pressure: 1)
            }
            guard let first = points.first, let last = points.last, let down = event(.leftMouseDown, first) else { return nil }
            view.mouseDown(with: down)
            for (i, p) in points.enumerated().dropFirst() {
                clock += pace(i)
                if let e = event(.leftMouseDragged, p) { view.mouseDragged(with: e) }
            }
            if let up = event(.leftMouseUp, last) { view.mouseUp(with: up) }
            clock += 2
            count += 1
            return seen[count] ?? nil
        }
        func wanted(_ what: String, _ shape: MarkShape?, _ kind: MarkShape.Kind?) {
            lines.append(shape?.kind == kind ? "ok   \(what)" : "FAIL \(what): got \(shape.map { $0.kind.rawValue } ?? "nothing")")
        }
        func path(_ n: Int, _ at: (CGFloat) -> CGPoint) -> [CGPoint] { (0...n).map { at(CGFloat($0) / CGFloat(n)) } }
        func wobble(_ t: CGFloat) -> CGFloat { sin(t * 37) * 2.5 }

        let circle = path(70) { t in
            let a = 1.9 + t * 2.15 * .pi
            return CGPoint(x: 150 + cos(a) * (90 + wobble(t)), y: 380 + sin(a) * (60 + wobble(t)))
        }
        wanted("a circle", draw(circle) { i in i < 20 ? 1.0 / 60 : 1.0 / 200 }, .circle)

        let box = path(80) { t in
            let side = min(3, Int(t * 4)), u = t * 4 - CGFloat(side)
            let corners = [CGPoint(x: 300, y: 320), CGPoint(x: 480, y: 320), CGPoint(x: 480, y: 440), CGPoint(x: 300, y: 440), CGPoint(x: 300, y: 320)]
            let a = corners[side], b = corners[side + 1]
            return CGPoint(x: a.x + (b.x - a.x) * u, y: a.y + (b.y - a.y) * u + wobble(t) * 0.4)
        }
        wanted("a box is a rectangle", draw(box), .rectangle)

        wanted("an underline", draw(path(40) { t in CGPoint(x: 540 + t * 220, y: 330 + wobble(t)) }) { _ in 1.0 / 300 }, .underline)
        wanted("a line", draw(path(40) { t in CGPoint(x: 560 + t * 120, y: 370 + t * 90 + wobble(t)) }), .line)

        let arrow = path(40) { t in CGPoint(x: 820 + t * 180, y: 440 - t * 100) }
            + path(10) { t in CGPoint(x: 1000 - t * 42, y: 340 + t * 4) }
            + path(10) { t in CGPoint(x: 958 + t * 42, y: 344 - t * 4) }
            + path(10) { t in CGPoint(x: 1000 - t * 8, y: 340 + t * 40) }
        let pointed = draw(arrow)
        wanted("an arrow", pointed, .arrow)
        let tip = pointed?.tip ?? .zero
        lines.append(hypot(tip.x - 1000, tip.y - 340) < 6 ? "ok   the arrow's tip is where it points" : "FAIL the arrow's tip is at \(tip)")

        let scribble = path(120) { t in
            let pass = t * 6, back = Int(pass) % 2 == 1, u = pass - floor(pass)
            return CGPoint(x: 80 + (back ? 1 - u : u) * 190, y: 250 - t * 70)
        }
        wanted("a scribble", draw(scribble) { _ in 1.0 / 400 }, .scribble)

        wanted("a wavy line has no name", draw(path(80) { t in CGPoint(x: 340 + t * 300, y: 200 + sin(t * 2.2 * .pi) * 60) }) { i in i % 30 < 15 ? 1.0 / 50 : 1.0 / 400 }, nil)
        wanted("a tick has no name", draw(path(15) { t in CGPoint(x: 700 + t * 30, y: 190 - t * 40) } + path(30) { t in CGPoint(x: 730 + t * 70, y: 150 + t * 110) }), nil)
        wanted("a spiral is a scribble, not a circle", draw(path(100) { t in
            let a = t * 5 * .pi
            return CGPoint(x: 950 + cos(a) * t * 70, y: 180 + sin(a) * t * 70)
        }), .scribble)
        wanted("going round twice is still a circle", draw(path(120) { t in
            let a = t * 4.1 * .pi
            return CGPoint(x: 150 + cos(a) * (70 + wobble(t)), y: 90 + sin(a) * (50 + t * 8))
        }), .circle)
        wanted("a dot is too small for one", MarkShape.read(path(10) { t in CGPoint(x: 10 + t * 6, y: 10 + sin(t * 9) * 3) }), nil)

        var whole = Transcript(duration: 9, size: CGSize(width: 1000, height: 600), fps: 30, recordedAt: Date(timeIntervalSince1970: 0), speech: [],
                               events: [], cursorSamples: [], transcriptionNote: nil)
        let bounds = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)
        whole.events = [
            TimelineEvent(time: 1, kind: .mark(number: 1, bounds: bounds, end: 2), shape: MarkShape(kind: .circle)),
            TimelineEvent(time: 3, kind: .mark(number: 2, bounds: bounds, end: 4), shape: MarkShape(kind: .arrow, tip: CGPoint(x: 0.4, y: 0.25))),
            TimelineEvent(time: 5, kind: .mark(number: 3, bounds: bounds, end: 6)),
        ]
        let text = whole.lines(refs: [:]).map(\.text)
        func says(_ what: String, _ line: Int, _ part: String, _ yes: Bool = true) {
            lines.append(text.indices.contains(line) && text[line].contains(part) == yes ? "ok   \(what)" : "FAIL \(what): \(text.indices.contains(line) ? text[line] : "no line")")
        }
        says("the transcript names a circle", 0, "): a circle, around top left")
        says("and where an arrow points", 1, "): an arrow pointing at x 40%, y 25%, around")
        says("and nothing for other ink", 2, "): around top left")

        let kept = EventLog(whole, motions: [], inkFade: 3)
        let again = try JSONDecoder().decode(EventLog.self, from: JSONEncoder().encode(kept)).restored().transcript.events
        lines.append(again.map(\.shape) == whole.events.map(\.shape) ? "ok   a saved recording keeps them" : "FAIL a saved recording keeps them")
        let old = #"{"number":1,"start":1,"end":2,"bounds":[[0,0],[1,1]]}"#
        lines.append((try? JSONDecoder().decode(EventLog.Mark.self, from: Data(old.utf8)))?.shape == nil
            && (try? JSONDecoder().decode(EventLog.Mark.self, from: Data(old.utf8))) != nil ? "ok   an older recording still opens" : "FAIL an older recording still opens")

        let scale: CGFloat = 2
        if let layer = view.layer,
           let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            context.scaleBy(x: scale, y: scale)
            context.setFillColor(CGColor(gray: 0.96, alpha: 1))
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(CGColor(gray: 0.12, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height / 2 + 30))
            layer.render(in: context)
            if let image = context.makeImage(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                try data.write(to: url.deletingPathExtension().appendingPathExtension("png"))
            }
        }
        try lines.joined(separator: "\n").appending("\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
