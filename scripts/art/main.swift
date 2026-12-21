// Draws the app icon and the background of the install window.
//   art <output folder>     writes AppIcon.icns, dmg-background.tiff and previews
import AppKit
import SwiftUI

let red = CGColor(red: 1, green: 0.16, blue: 0.32, alpha: 1)      // the app's ink
let yellow = CGColor(red: 1, green: 0.80, blue: 0, alpha: 1)      // the app's cursor ring
let dark = CGColor(red: 0.13, green: 0.12, blue: 0.15, alpha: 1)
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
func gray(_ w: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(red: w, green: w, blue: w, alpha: a) }

func draw(_ w: Int, _ h: Int, scale: CGFloat = 1, _ body: (CGContext) -> Void) -> CGImage {
    let c = CGContext(data: nil, width: Int(CGFloat(w) * scale), height: Int(CGFloat(h) * scale), bitsPerComponent: 8, bytesPerRow: 0,
                      space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: scale, y: scale)
    c.interpolationQuality = .high
    body(c)
    return c.makeImage()!
}

func png(_ image: CGImage, _ url: URL, points: NSSize? = nil) {
    let rep = NSBitmapImageRep(cgImage: image)
    if let points { rep.size = points }
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

/// A circle as drawn by hand: a bit wobbly, and it overshoots where it began.
func loop(_ center: CGPoint, _ rx: CGFloat, _ ry: CGFloat, from: CGFloat = 2.2, turns: CGFloat = 1.12, wobble: CGFloat = 1) -> CGPath {
    let p = CGMutablePath(), n = 140
    for i in 0...n {
        let t = CGFloat(i) / CGFloat(n), a = from - t * turns * 2 * .pi
        let r = 1 + wobble * (0.035 * sin(a * 2 + 0.6) + 0.02 * sin(a * 3 + 2)) + 0.11 * (t - 0.35) * wobble
        let q = CGPoint(x: center.x + cos(a) * rx * r, y: center.y + sin(a) * ry * r)
        if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
    }
    return p
}

func ink(_ c: CGContext, _ path: CGPath, _ width: CGFloat) {
    c.saveGState()
    c.setLineCap(.round); c.setLineJoin(.round); c.setLineWidth(width); c.setStrokeColor(red)
    c.addPath(path); c.strokePath()
    c.restoreGState()
}

/// The macOS arrow, with its tip at `tip`.
func cursor(_ c: CGContext, _ tip: CGPoint, _ s: CGFloat) {
    let pts: [(CGFloat, CGFloat)] = [(0, 0), (0, -17), (3.9, -13.4), (6.5, -19.4), (9.3, -18.2), (6.7, -12.3), (12, -12)]
    let p = CGMutablePath()
    p.addLines(between: pts.map { CGPoint(x: tip.x + $0.0 * s, y: tip.y + $0.1 * s) }); p.closeSubpath()
    c.saveGState()
    // Shadows don't scale with the drawing on their own.
    c.setShadow(offset: CGSize(width: 0, height: -1.2 * s * c.ctm.a), blur: 2.5 * s * c.ctm.a, color: gray(0, 0.35))
    c.setLineJoin(.round); c.setLineWidth(2.6 * s); c.setStrokeColor(gray(1)); c.addPath(p); c.strokePath()
    c.restoreGState()
    c.setFillColor(dark); c.addPath(p); c.fillPath()
}

func ring(_ c: CGContext, _ center: CGPoint, _ r: CGFloat) {
    let box = CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
    c.setFillColor(yellow.copy(alpha: 0.32)!); c.fillEllipse(in: box)
    c.setStrokeColor(yellow); c.setLineWidth(r * 0.15); c.strokeEllipse(in: box)
}

func icon(_ c: CGContext) {
    let box = CGRect(x: 100, y: 100, width: 824, height: 824)
    // Continuous corners, like every other corner in the app.
    let shape = Path(roundedRect: box, cornerRadius: 186, style: .continuous).cgPath
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -12 * c.ctm.a), blur: 28 * c.ctm.a, color: gray(0, 0.3))
    c.setFillColor(gray(1)); c.addPath(shape); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(shape); c.clip()
    let colors = [CGColor(red: 1, green: 1, blue: 1, alpha: 1), CGColor(red: 0.95, green: 0.935, blue: 0.91, alpha: 1)] as CFArray
    c.drawLinearGradient(CGGradient(colorsSpace: srgb, colors: colors, locations: [0, 1])!, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ring(c, CGPoint(x: 506, y: 520), 122)
    ink(c, loop(CGPoint(x: 506, y: 518), 268, 250), 58)
    cursor(c, CGPoint(x: 500, y: 532), 13.5)
    c.restoreGState()
}

// The install window. Icons are 128 wide, centered at (170, 180) and (490, 180) from the top left.
let size = NSSize(width: 660, height: 400), iconY: CGFloat = 180, appX: CGFloat = 170, folderX: CGFloat = 490

func background(_ c: CGContext) {
    let colors = [CGColor(red: 1, green: 1, blue: 1, alpha: 1), CGColor(red: 0.965, green: 0.95, blue: 0.925, alpha: 1)] as CFArray
    c.drawLinearGradient(CGGradient(colorsSpace: srgb, colors: colors, locations: [0, 1])!, start: CGPoint(x: 330, y: 400), end: CGPoint(x: 330, y: 0), options: [])
    let y = size.height - iconY
    // The arrow from the app to the folder, as if someone just drew it while recording.
    let arrow = CGMutablePath()
    arrow.move(to: CGPoint(x: 252, y: y + 8))
    arrow.addCurve(to: CGPoint(x: 322, y: y + 30), control1: CGPoint(x: 268, y: y + 42), control2: CGPoint(x: 300, y: y + 54))
    arrow.addCurve(to: CGPoint(x: 296, y: y + 16), control1: CGPoint(x: 340, y: y + 8), control2: CGPoint(x: 304, y: y - 8))
    arrow.addCurve(to: CGPoint(x: 384, y: y + 14), control1: CGPoint(x: 290, y: y + 46), control2: CGPoint(x: 356, y: y + 50))
    ink(c, arrow, 6)
    let head = CGMutablePath()
    head.addLines(between: [CGPoint(x: 360, y: y + 13), CGPoint(x: 385, y: y + 13), CGPoint(x: 381, y: y + 39)])
    ink(c, head, 6)
    // Circled, with the cursor still on it.
    ink(c, loop(CGPoint(x: folderX, y: y - 13), 94, 101, from: 2.5), 6)
    let badge = CGRect(x: folderX - 104, y: y + 62, width: 24, height: 24)
    c.setFillColor(red); c.fillEllipse(in: badge)
    c.setStrokeColor(gray(1)); c.setLineWidth(2); c.strokeEllipse(in: badge)
    text(c, "1", .systemFont(ofSize: 13, weight: .bold), gray(1), centeredAt: badge.midX, baseline: badge.midY - 4.6)
    ring(c, CGPoint(x: folderX + 93, y: y - 76), 20)
    cursor(c, CGPoint(x: folderX + 92, y: y - 74), 1.15)
}

func text(_ c: CGContext, _ s: String, _ font: NSFont, _ color: CGColor, centeredAt x: CGFloat, baseline y: CGFloat) {
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: NSColor(cgColor: color)!]))
    c.textPosition = CGPoint(x: x - CTLineGetTypographicBounds(line, nil, nil, nil) / 2, y: y)
    CTLineDraw(line, c)
}

let out = URL(fileURLWithPath: CommandLine.arguments[1]), fm = FileManager.default
func run(_ tool: String, _ args: [String]) { let p = try! Process.run(URL(fileURLWithPath: tool), arguments: args); p.waitUntilExit(); precondition(p.terminationStatus == 0, tool) }

let set = out.appendingPathComponent("AppIcon.iconset")
try! fm.createDirectory(at: set, withIntermediateDirectories: true)
for s in [16, 32, 128, 256, 512] {
    for k in [1, 2] {
        png(draw(1024, 1024, scale: CGFloat(s * k) / 1024, icon), set.appendingPathComponent("icon_\(s)x\(s)\(k == 2 ? "@2x" : "").png"))
    }
}
run("/usr/bin/iconutil", ["-c", "icns", set.path, "-o", out.appendingPathComponent("AppIcon.icns").path])
let one = out.appendingPathComponent("dmg-background.png"), two = out.appendingPathComponent("dmg-background@2x.png")
png(draw(660, 400, background), one, points: size)
png(draw(660, 400, scale: 2, background), two, points: size)
run("/usr/bin/tiffutil", ["-cathidpicheck", one.path, two.path, "-out", out.appendingPathComponent("dmg-background.tiff").path])
// How both look together.
png(draw(660, 400, scale: 2) { c in
    background(c)
    c.draw(draw(1024, 1024, scale: 0.25, icon), in: CGRect(x: appX - 64, y: 400 - iconY - 64, width: 128, height: 128))
    let folder = NSWorkspace.shared.icon(forFile: "/Applications"); folder.size = NSSize(width: 128, height: 128)
    var r = CGRect(x: 0, y: 0, width: 256, height: 256)
    if let image = folder.cgImage(forProposedRect: &r, context: nil, hints: nil) { c.draw(image, in: CGRect(x: folderX - 64, y: 400 - iconY - 64, width: 128, height: 128)) }
}, out.appendingPathComponent("layout.png"))
png(draw(900, 300) { c in
    c.setFillColor(gray(0.75)); c.fill(CGRect(x: 0, y: 0, width: 900, height: 300))
    var x: CGFloat = 10
    for s in [256, 128, 64, 32, 16] as [CGFloat] { c.draw(draw(1024, 1024, scale: s * 2 / 1024, icon), in: CGRect(x: x, y: 20, width: s, height: s)); x += s + 20 }
}, out.appendingPathComponent("icon-sizes.png"))
