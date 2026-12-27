import AppKit

final class AcknowledgementsView: NSView {
    private static var window: ClosableWindow?

    static func show() {
        if window == nil {
            window = ClosableWindow(Hold(AcknowledgementsView(), size: NSSize(width: 560, height: 480)))
            window?.title = "Acknowledgements"
        }
        window?.makeKeyAndOrderFront(nil)
    }

    private static let text = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 560, height: 480))
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.drawsBackground = false
            view.textContainerInset = NSSize(width: 16, height: 20)
            view.font = .systemFont(ofSize: 12)
            view.textColor = .labelColor
            view.string = Self.text
        }
        pin(scroll)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 560),
            heightAnchor.constraint(equalToConstant: 480),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
