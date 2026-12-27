import AppKit
import Carbon.HIToolbox

@MainActor
enum ShotCheck {
    static func run(writingTo url: URL) async throws {
        var lines: [String] = []
        func check(_ what: String, _ ok: Bool, _ got: @autoclosure () -> String = "") {
            lines.append(ok ? "ok   \(what)" : "FAIL \(what)\(ok || got().isEmpty ? "" : ": \(got())")")
        }
        let size = CGSize(width: 480, height: 300), scale: CGFloat = 2
        let wide = Int(size.width * scale), high = Int(size.height * scale)
        func board() -> CGContext? {
            CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard let paper = board() else { throw CocoaError(.featureUnsupported) }
        paper.setFillColor(CGColor(gray: 0.9, alpha: 1))
        paper.fill(CGRect(x: 0, y: 0, width: wide, height: high))
        guard let picture = paper.makeImage() else { throw CocoaError(.featureUnsupported) }

        let canvas = ShotCanvas(frame: CGRect(origin: .zero, size: size), picture: picture, scale: scale)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        var ended: [Bool?] = []
        canvas.onEnd = { ended.append($0) }

        var clock: TimeInterval = 10
        func mouse(_ type: NSEvent.EventType, _ p: CGPoint) {
            clock += 1.0 / 120
            guard let event = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: clock, windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            default: canvas.mouseUp(with: event)
            }
        }
        func drag(_ points: [CGPoint]) {
            guard let first = points.first, let last = points.last else { return }
            mouse(.leftMouseDown, first)
            for p in points.dropFirst() { mouse(.leftMouseDragged, p) }
            mouse(.leftMouseUp, last)
            clock += 2
        }
        func key(_ code: Int, _ typed: String, _ held: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: held, timestamp: clock, windowNumber: window.windowNumber, context: nil,
                                               characters: typed, charactersIgnoringModifiers: typed, isARepeat: false, keyCode: UInt16(code)) else { return }
            canvas.keyDown(with: event)
        }
        func colour(_ image: CGImage?, _ p: CGPoint) -> [Int] {
            guard let image, let copy = board() else { return [] }
            copy.draw(image, in: CGRect(x: 0, y: 0, width: wide, height: high))
            guard let data = copy.data else { return [] }
            let x = min(wide - 1, Int(p.x * scale)), y = min(high - 1, max(0, high - 1 - Int(p.y * scale)))
            let at = data.advanced(by: y * copy.bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
            return [Int(at[0]), Int(at[1]), Int(at[2])]
        }
        func red(_ c: [Int]) -> Bool { c.count == 3 && c[0] > 170 && c[0] - c[1] > 70 }
        func inked(_ image: CGImage?) -> Bool { stride(from: CGFloat(100), through: 220, by: 0.5).contains { red(colour(image, CGPoint(x: $0, y: 200))) } }

        check("there is nothing to undo at first", !canvas.canUndo)
        drag((0...60).map { i in
            let a = CGFloat(i) / 60 * 2.1 * .pi
            return CGPoint(x: 120 + cos(a) * 60, y: 200 + sin(a) * 45)
        })
        check("a drag draws", canvas.canUndo && canvas.notes.isEmpty)

        drag([CGPoint(x: 300, y: 100)])
        check("a click starts a note", canvas.notes.count == 1, "\(canvas.notes.count) notes")
        canvas.type("Fix this")
        canvas.commit()
        check("and keeps what was typed", canvas.notes.first?.text == "Fix this", canvas.notes.first?.text ?? "no note")

        drag([CGPoint(x: 300, y: 240)])
        canvas.commit()
        check("an empty note goes away", canvas.notes.count == 1, "\(canvas.notes.count) notes")

        if let note = canvas.notes.first {
            let from = note.frame, grab = CGPoint(x: from.midX, y: from.midY)
            drag([grab, CGPoint(x: grab.x + 20, y: grab.y + 15), CGPoint(x: grab.x + 40, y: grab.y + 30)])
            check("a note can be dragged", abs(note.frame.minX - from.minX - 40) < 1 && abs(note.frame.minY - from.minY - 30) < 1, "\(note.frame.origin)")
            check("and dragging it does not open it", canvas.notes.count == 1 && window.firstResponder === canvas)
        }

        let drawn = canvas.rendered()
        check("the picture keeps its size", drawn?.width == wide && drawn?.height == high, "\(drawn?.width ?? 0) × \(drawn?.height ?? 0)")
        check("with the drawing on it", inked(drawn))
        if let note = canvas.notes.first {
            check("and the note", red(colour(drawn, CGPoint(x: note.frame.minX + 5, y: note.frame.midY))), "\(colour(drawn, CGPoint(x: note.frame.minX + 5, y: note.frame.midY)))")
        }
        let corner = colour(drawn, CGPoint(x: 12, y: 12))
        check("and nothing else changed", corner.allSatisfy { abs($0 - 230) < 6 } && corner.count == 3, "\(corner)")
        if let drawn, let data = NSBitmapImageRep(cgImage: drawn).representation(using: .png, properties: [:]) {
            try data.write(to: url.deletingPathExtension().appendingPathExtension("png"))
        }

        key(kVK_ANSI_H, "H")
        check("typing starts a note too", canvas.notes.count == 2 && canvas.notes.last?.text == "H", canvas.notes.last?.text ?? "no note")
        canvas.commit()
        key(kVK_ANSI_Z, "z", .command)
        check("undo takes the last thing away", canvas.notes.count == 1, "\(canvas.notes.count) notes")
        key(kVK_Delete, "\u{7F}")
        check("then the one before", canvas.notes.isEmpty && canvas.canUndo)
        canvas.undo()
        check("then the drawing", !canvas.canUndo && !inked(canvas.rendered()))
        canvas.undo()
        check("and more undo does no harm", !canvas.canUndo)

        key(kVK_Return, "\r")
        key(kVK_ANSI_C, "c", .command)
        key(kVK_Escape, "\u{1B}")
        check("↩ pastes, ⌘C only copies, Esc cancels", ended == [true, false, nil], "\(ended)")

        let root = Output.cacheRoot
        Output.cacheRoot = url.deletingLastPathComponent().appendingPathComponent("shot-check-library", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: Output.cacheRoot)
            Output.cacheRoot = root
        }
        if let drawn {
            let shot = try await Screenshot.save(drawn)
            check("a screenshot is saved as a PNG", FileManager.default.fileExists(atPath: shot.file.path) && shot.file.pathExtension == "png")
            let listed = RecordingLibrary.recent().first
            check("and is in the recent list", listed?.shot?.file == shot.file && listed?.title.hasSuffix("Screenshot") == true, listed?.title ?? "nothing listed")
            let small = await shot.thumbnail()
            check("with a small picture of it", small.map { max($0.width, $0.height) <= 480 && $0.width > 0 } == true)
        } else {
            check("a screenshot is saved as a PNG", false, "nothing was drawn")
        }
        try lines.joined(separator: "\n").appending("\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
