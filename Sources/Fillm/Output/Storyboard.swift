import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// One PDF for long recordings: the transcript first, then a page per frame with
/// the narration that goes with it. All text is real text, so agents that only
/// extract text from PDFs still get everything in order.
enum Storyboard {
    struct Page {
        let frame: Keyframes.Frame
        let jpeg: Data
    }

    /// Writes the PDF. Returns the page number of each frame and the page count, or nil if it failed.
    static func write(_ pages: [Page], transcript: Transcript, nearest: [LineID: Int],
                      to url: URL) -> (framePages: [Int], pageCount: Int)? {
        let images = pages.compactMap { page -> CGImage? in
            // Drawing an image made straight from JPEG data puts that data in the PDF as is.
            CGDataProvider(data: page.jpeg as CFData).flatMap {
                CGImage(jpegDataProviderSource: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            }
        }
        guard !images.isEmpty, images.count == pages.count, transcript.size.width > 0 else { return nil }
        let width = transcript.size.width, screenHeight = transcript.size.height
        let margin: CGFloat = 32, heading: CGFloat = 44
        let textWidth = width - margin * 2
        let maxTextHeight = screenHeight * 0.5
        let textPageHeight = heading + screenHeight

        // The text under each frame: timeline lines from its time up to the next frame's.
        let lines = transcript.lines(refs: [:])
        let captions = pages.indices.map { i -> [NSAttributedString] in
            let from = i == 0 ? -1 : pages[i].frame.primary.lineTime
            let to = i + 1 < pages.count ? pages[i + 1].frame.primary.lineTime : .infinity
            let text = lines.filter { $0.time >= from && $0.time < to }.map(\.text).joined(separator: "\n")
            return split(styled(text), CGSize(width: textWidth, height: maxTextHeight))
        }

        // The timeline names page numbers, which depend on how many pages the timeline
        // itself takes, so lay it out until that settles.
        var framePages: [Int] = [], intro: [NSAttributedString] = [], introCount = 1
        for _ in 0..<5 {
            var next = introCount + 1
            framePages = captions.map { caption in
                defer { next += max(1, caption.count) }
                return next
            }
            var refs: [LineID: String] = [:]
            for (i, page) in pages.enumerated() {
                for m in page.frame.moments { refs[m.id] = "page \(framePages[i])" }
            }
            for (id, i) in nearest { refs[id] = "page \(framePages[i]) (nearest)" }
            intro = split(styled(transcript.text(videoName: nil, refs: refs, style: .pages)),
                          CGSize(width: textWidth, height: textPageHeight - margin * 2))
            if intro.count == introCount { break }
            introCount = intro.count
        }
        guard intro.count == introCount else { return nil }

        let temporary = url.appendingPathExtension(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let pdf = CGContext(temporary as CFURL, mediaBox: nil, nil) else { return nil }
        func page(_ height: CGFloat, _ body: () -> Void) {
            var box = CGRect(x: 0, y: 0, width: width, height: height)
            pdf.beginPage(mediaBox: &box)
            body()
            pdf.endPage()
        }
        for text in intro {
            page(textPageHeight) { draw(text, in: CGRect(x: margin, y: margin, width: textWidth, height: textPageHeight - margin * 2), pdf) }
        }
        for (i, image) in images.enumerated() {
            let caption = captions[i].first
            let textHeight = caption.map { height(of: $0, width: textWidth) + margin } ?? 0
            let title = pages[i].frame.label
            // Motion strips keep their own size unless they are wider than the page.
            let scale = min(1, width / CGFloat(image.width))
            let imageWidth = CGFloat(image.width) * scale, imageHeight = CGFloat(image.height) * scale
            // Heading, then the frame, then its lines.
            page(heading + imageHeight + textHeight) {
                draw(styled(title, bold: true), in: CGRect(x: margin, y: textHeight + imageHeight, width: textWidth, height: heading - 8), pdf)
                pdf.draw(image, in: CGRect(x: 0, y: textHeight, width: imageWidth, height: imageHeight))
                if let caption { draw(caption, in: CGRect(x: margin, y: margin / 2, width: textWidth, height: textHeight - margin / 2 - 8), pdf) }
            }
            for more in captions[i].dropFirst() {
                let textHeight = height(of: more, width: textWidth) + margin
                page(heading + textHeight) {
                    draw(styled("\(title) (continued)", bold: true), in: CGRect(x: margin, y: textHeight, width: textWidth, height: heading - 8), pdf)
                    draw(more, in: CGRect(x: margin, y: margin / 2, width: textWidth, height: textHeight - margin / 2 - 8), pdf)
                }
            }
        }
        pdf.closePDF()
        let count = introCount + captions.reduce(0) { $0 + max(1, $1.count) }
        guard Output.publishPDF(temporary, pages: count, to: url) else { return nil }
        return (framePages, count)
    }

    // MARK: Text

    private static func styled(_ text: String, bold: Bool = false) -> NSAttributedString {
        let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, bold ? 22 : 18, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        return NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ])
    }

    /// Breaks text into pieces that each fit the size. Empty text gives no pieces.
    private static func split(_ text: NSAttributedString, _ size: CGSize) -> [NSAttributedString] {
        let setter = CTFramesetterCreateWithAttributedString(text)
        var out: [NSAttributedString] = [], start = 0
        while start < text.length {
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: start, length: 0), CGPath(rect: CGRect(origin: .zero, size: size), transform: nil), nil)
            let length = CTFrameGetVisibleStringRange(frame).length
            guard length > 0 else { break }
            out.append(text.attributedSubstring(from: NSRange(location: start, length: length)))
            start += length
        }
        return out
    }

    private static func height(of text: NSAttributedString, width: CGFloat) -> CGFloat {
        let setter = CTFramesetterCreateWithAttributedString(text)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: width, height: .greatestFiniteMagnitude), nil)
        return ceil(size.height) + 4
    }

    private static func draw(_ text: NSAttributedString, in rect: CGRect, _ ctx: CGContext) {
        ctx.textMatrix = .identity
        let setter = CTFramesetterCreateWithAttributedString(text)
        CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: rect, transform: nil), nil), ctx)
    }
}
