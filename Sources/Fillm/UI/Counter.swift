import Accelerate
import AppKit
import QuartzCore

enum Roll {
    static let travel: CGFloat = 0.4427
    static let blur: CGFloat = 0.18
    static let small: CGFloat = 0.37
    static let length: TimeInterval = 0.8
    static let gap: TimeInterval = 0.1188

    static func place(_ t: TimeInterval) -> CGFloat {
        guard t > 0 else { return 0 }
        let damping = 0.56, speed = 15.4, turn = speed * (1 - damping * damping).squareRoot()
        return CGFloat(1 - exp(-damping * speed * t) * (cos(turn * t) + damping * speed / turn * sin(turn * t)))
    }

    static func fade(_ t: TimeInterval, leaving: Bool) -> CGFloat {
        guard t > 0 else { return 0 }
        let speed = leaving ? 17.8 : 18.7
        return CGFloat(1 - exp(-speed * t) * (1 + speed * t))
    }
}

struct GlyphPicture {
    let width: Int
    let height: Int
    let scale: CGFloat
    let alpha: [UInt8]

    init(_ glyph: CGGlyph, font: CTFont, ink: [CGFloat], cell: CGSize, shift: CGFloat, baseline: CGFloat, margin: CGFloat, scale: CGFloat) {
        self.scale = scale
        let wide = Int(((cell.width + shift + 2 * margin) * scale).rounded(.up)), high = Int(((cell.height + 2 * margin) * scale).rounded(.up))
        width = wide
        height = high
        var pixels = [UInt8](repeating: 0, count: wide * high * 4)
        pixels.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.scaleBy(x: scale, y: scale)
            context.setAllowsFontSmoothing(true)
            context.setShouldSmoothFonts(true)
            context.setAllowsFontSubpixelPositioning(true)
            context.setShouldSubpixelPositionFonts(true)
            context.setFillColor(CGColor(srgbRed: ink[0], green: ink[1], blue: ink[2], alpha: 1))
            var glyphs = [glyph], places = [CGPoint(x: margin + shift, y: margin + baseline)]
            CTFontDrawGlyphs(font, &glyphs, &places, 1, context)
        }
        alpha = (0..<wide * high).map { pixels[$0 * 4 + 3] }
    }

    private func soft(_ sigma: CGFloat) -> [UInt8] {
        guard sigma > 0.05 else { return alpha }
        let reach = max(1, Int((sigma * 3).rounded(.up)))
        var kernel = (-reach...reach).map { Float(exp(-Double($0 * $0) / Double(2 * sigma * sigma))) }
        let total = kernel.reduce(0, +)
        kernel = kernel.map { $0 / total }
        var source = alpha, out = [UInt8](repeating: 0, count: alpha.count)
        let size = UInt32(kernel.count)
        source.withUnsafeMutableBytes { from in
            out.withUnsafeMutableBytes { to in
                var a = vImage_Buffer(data: from.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                var b = vImage_Buffer(data: to.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                vImageSepConvolve_Planar8(&a, &b, nil, 0, 0, kernel, size, kernel, size, 0, 0, vImage_Flags(kvImageBackgroundColorFill))
            }
        }
        return out
    }

    func image(blur sigma: CGFloat, ink: [CGFloat]) -> CGImage? {
        let cover = soft(sigma)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let r = Float(ink[0] * ink[3]), g = Float(ink[1] * ink[3]), b = Float(ink[2] * ink[3]), a = Float(ink[3])
        for i in 0..<cover.count where cover[i] != 0 {
            let v = Float(cover[i])
            pixels[i * 4] = UInt8(v * r + 0.5)
            pixels[i * 4 + 1] = UInt8(v * g + 0.5)
            pixels[i * 4 + 2] = UInt8(v * b + 0.5)
            pixels[i * 4 + 3] = UInt8(v * a + 0.5)
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

final class Counter: NSView {
    private struct Drawn {
        let picture: GlyphPicture
        let still: CGImage?
    }

    private struct Spot: Hashable {
        let glyph: CGGlyph
        let face: String
        let rise: Int
        let step: Int
    }

    private struct Mark {
        let glyph: CGGlyph
        let font: CTFont
        let left: CGFloat
        let rise: CGFloat
        let wide: CGFloat

        func same(as other: Mark) -> Bool {
            glyph == other.glyph && CFEqual(font, other.font) && abs(rise - other.rise) < 0.01 && abs(left - other.left) < 0.01
        }
    }

    private final class Glyph {
        let layer = CALayer()
        let drawn: Drawn
        var began: TimeInterval?
        var wait: TimeInterval = 0
        var leaves = false

        init(_ drawn: Drawn) { self.drawn = drawn }
    }

    private struct Cell {
        var mark: Mark
        var glyph: Glyph
    }

    private let font: NSFont
    private let line: CGSize
    private let baseline: CGFloat
    private let margin: CGFloat
    private var cells: [Cell] = []
    private var leaving: [Glyph] = []
    private var drawn: [Spot: Drawn] = [:]
    private var ink: [CGFloat] = [1, 1, 1, 1]
    private var scale: CGFloat = 2
    private var link: CADisplayLink?
    private var text = ""
    private(set) var fit = CGSize.zero
    var speed = 1.0

    init(size: CGFloat = 13) {
        font = .look(size, .semibold, rounded: true, digits: true)
        let high = NSAttributedString(string: "0", attributes: [.font: font]).size().height.rounded(.up)
        line = CGSize(width: 0, height: high)
        baseline = ((high - (font.ascender - font.descender)) / 2 - font.descender).rounded()
        margin = (Roll.blur * size * 3).rounded(.up) + 1
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { settle() } else { refresh() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refresh()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    private func refresh() {
        var next = ink
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if let color = NSColor.labelColor.usingColorSpace(.sRGB) { next = [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent] }
        }
        let size = window?.backingScaleFactor ?? scale
        guard next != ink || size != scale else { return }
        ink = next
        scale = size
        drawn = [:]
        settle()
        let now = text
        text = ""
        cells.forEach { $0.glyph.layer.removeFromSuperlayer() }
        cells = []
        show(now, animated: false)
    }

    private func marks(_ text: String) -> (marks: [Mark], wide: CGFloat) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        var made: [Mark] = []
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: count), places = [CGPoint](repeating: .zero, count: count), steps = [CGSize](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &places)
            CTRunGetAdvances(run, CFRange(), &steps)
            let face = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName].map { $0 as! CTFont } ?? font as CTFont
            for i in 0..<count {
                made.append(Mark(glyph: glyphs[i], font: face, left: places[i].x, rise: places[i].y, wide: steps[i].width))
            }
        }
        return (made.sorted { $0.left < $1.left }, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }

    private func glyph(_ mark: Mark) -> Glyph {
        let snapped = (mark.left * scale).rounded(.down) / scale
        let shift = mark.left - snapped, step = Int((shift * scale * 64).rounded())
        let spot = Spot(glyph: mark.glyph, face: CTFontCopyPostScriptName(mark.font) as String, rise: Int((mark.rise * 64).rounded()), step: step)
        let ready = drawn[spot] ?? {
            let picture = GlyphPicture(mark.glyph, font: mark.font, ink: ink, cell: CGSize(width: mark.wide, height: line.height), shift: shift,
                                       baseline: baseline + mark.rise, margin: margin, scale: scale)
            let made = Drawn(picture: picture, still: picture.image(blur: 0, ink: ink))
            drawn[spot] = made
            return made
        }()
        let made = Glyph(ready)
        let size = CGSize(width: CGFloat(ready.picture.width) / scale, height: CGFloat(ready.picture.height) / scale)
        made.layer.contentsScale = scale
        made.layer.bounds = CGRect(origin: .zero, size: size)
        made.layer.anchorPoint = CGPoint(x: (margin + shift + mark.wide / 2) / size.width, y: (margin + baseline + font.capHeight / 2) / size.height)
        made.layer.position = CGPoint(x: snapped + shift + mark.wide / 2, y: baseline + font.capHeight / 2)
        made.layer.contents = ready.still
        made.layer.actions = ["contents": NSNull(), "opacity": NSNull(), "transform": NSNull(), "position": NSNull(), "bounds": NSNull()]
        return made
    }

    func show(_ next: String, animated: Bool) {
        guard next != text else { return }
        let laid = marks(next)
        let moves = animated && !Pace.still && window?.isVisible == true && !cells.isEmpty
        if !moves { settle() }
        let now = CACurrentMediaTime()
        let count = max(cells.count, laid.marks.count)
        let differs = (0..<count).map { i in !(i < cells.count && i < laid.marks.count && cells[i].mark.same(as: laid.marks[i])) }
        let first = differs.firstIndex(of: true) ?? count, last = differs.lastIndex(of: true) ?? -1
        var kept: [Cell] = []
        for i in 0..<count {
            let old = i < cells.count ? cells[i] : nil, mark = i < laid.marks.count ? laid.marks[i] : nil
            if let old, i < first || i > last {
                kept.append(old)
                continue
            }
            let wait = Double(i - first) * Roll.gap
            if let old {
                if moves {
                    old.glyph.leaves = true
                    old.glyph.began = now
                    old.glyph.wait = wait
                    leaving.append(old.glyph)
                } else {
                    old.glyph.layer.removeFromSuperlayer()
                }
            }
            if let mark {
                let new = glyph(mark)
                if moves {
                    new.began = now
                    new.wait = wait
                    new.layer.opacity = 0
                }
                layer?.addSublayer(new.layer)
                kept.append(Cell(mark: mark, glyph: new))
            }
        }
        cells = kept
        fit = CGSize(width: laid.wide.rounded(.up), height: line.height)
        text = next
        if moves, first <= last, link == nil {
            let made = displayLink(target: self, selector: #selector(step(_:)))
            made.add(to: .main, forMode: .common)
            link = made
        }
    }

    private func settle() {
        link?.invalidate()
        link = nil
        leaving.forEach { $0.layer.removeFromSuperlayer() }
        leaving = []
        for cell in cells where cell.glyph.began != nil { rest(cell.glyph) }
    }

    private func rest(_ glyph: Glyph) {
        glyph.began = nil
        glyph.wait = 0
        glyph.layer.contents = glyph.drawn.still
        glyph.layer.opacity = 1
        glyph.layer.setAffineTransform(.identity)
    }

    private func pose(_ glyph: Glyph, _ t: TimeInterval) {
        guard t > 0 else {
            if glyph.leaves {
                glyph.layer.contents = glyph.drawn.still
                glyph.layer.setAffineTransform(.identity)
            }
            glyph.layer.opacity = glyph.leaves ? 1 : 0
            return
        }
        let place = Roll.place(t), fade = Roll.fade(t, leaving: glyph.leaves), far = Roll.travel * font.pointSize, soft = Roll.blur * font.pointSize * scale
        let rise = glyph.leaves ? far * place : -far * (1 - place)
        let part = glyph.leaves ? 1 - fade : fade
        let size = Roll.small + (1 - Roll.small) * part
        let haze = soft * (1 - part)
        glyph.layer.contents = haze > 0.05 ? glyph.drawn.picture.image(blur: haze, ink: ink) : glyph.drawn.still
        glyph.layer.opacity = Float(part)
        glyph.layer.setAffineTransform(CGAffineTransform(translationX: 0, y: rise).scaledBy(x: size, y: size))
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        var busy = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for cell in cells {
            guard let began = cell.glyph.began else { continue }
            let t = (now - began) * speed - cell.glyph.wait
            if t >= Roll.length {
                rest(cell.glyph)
            } else {
                pose(cell.glyph, t)
                busy = true
            }
        }
        leaving = leaving.filter { glyph in
            let t = (now - (glyph.began ?? now)) * speed - glyph.wait
            if t >= Roll.length || Roll.fade(t, leaving: true) > 0.997 {
                glyph.layer.removeFromSuperlayer()
                return false
            }
            pose(glyph, t)
            return true
        }
        CATransaction.commit()
        if !busy, leaving.isEmpty {
            link.invalidate()
            self.link = nil
        }
    }
}
