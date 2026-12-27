import AppKit

/// What our floating windows have in common.
enum Look {
    static let red = NSColor(srgbRed: 1, green: 0.16, blue: 0.32, alpha: 1)
    /// Space around the glass in its window, for the shadow.
    static let margin: CGFloat = 14
    static let spark = NSColor(srgbRed: 0.62, green: 0.45, blue: 1, alpha: 1)
    static let fills: [String: NSColor] = [
        "checkmark.circle.fill": .systemGreen,
        "exclamationmark.triangle.fill": .systemOrange,
        "mic.slash.circle.fill": .systemOrange,
        "pause.circle.fill": .systemGray,
        "minus.circle.fill": .systemGray,
    ]
}
