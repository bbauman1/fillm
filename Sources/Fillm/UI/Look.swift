import AppKit
import SwiftUI

/// What our floating windows have in common.
enum Look {
    static let red = Color(red: 1, green: 0.16, blue: 0.32)
    /// Space around the glass in its window, for the shadow.
    static let margin: CGFloat = 14
}

extension View {
    /// Liquid Glass. A bit of the window color behind it keeps text readable on anything.
    func pane(_ radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(Color(nsColor: .windowBackgroundColor).opacity(0.4), in: shape).glassEffect(.regular, in: shape)
    }

    /// Glass buttons.
    func look(prominent: Bool) -> some View {
        buttonStyle(.glass).buttonBorderShape(.capsule).tint(prominent ? Look.red : nil)
    }
}

/// A shortcut inside a button: quieter than its label.
struct Keys: View {
    let keys: String
    var on: Color?

    init(_ keys: String, on: Color? = nil) {
        self.keys = keys
        self.on = on
    }

    var body: some View {
        Text(keys).font(.system(size: 11, weight: .medium, design: .rounded)).tracking(0.5).fixedSize()
            .foregroundStyle((on ?? .primary).opacity(on == nil ? 0.62 : 0.85))
    }
}

/// A shortcut as a small key.
struct Keycap: View {
    let keys: String
    init(_ keys: String) { self.keys = keys }

    var body: some View {
        Text(keys).font(.system(size: 10, weight: .semibold, design: .rounded)).tracking(0.5).foregroundStyle(.primary.opacity(0.7))
            .padding(.horizontal, 5).frame(height: 17)
            .background(.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

struct BarButton: ButtonStyle {
    var on = false
    var fill: Color?
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: fill == nil ? .medium : .semibold)).foregroundStyle(fill == nil ? Color.primary : .white)
            .padding(.horizontal, fill == nil ? 10 : 13).frame(height: 30)
            .background(fill ?? .primary.opacity(on ? 0.16 : hover ? 0.1 : 0), in: Capsule())
            .brightness(fill != nil && hover ? 0.06 : 0)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
            .onHover { hover = $0 }
    }
}

struct RowButton: ButtonStyle {
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium)).padding(.leading, 8).padding(.trailing, 7).frame(height: 30)
            .background(.primary.opacity(configuration.isPressed ? 0.18 : hover ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
    }
}
