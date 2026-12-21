import SwiftUI

/// The licenses of what others made, from `Resources/Acknowledgements.txt`.
struct AcknowledgementsView: View {
    private static var window: ClosableWindow?

    static func show() {
        if window == nil {
            window = ClosableWindow(NSHostingController(rootView: AcknowledgementsView()))
            window?.title = "Acknowledgements"
        }
        window?.makeKeyAndOrderFront(nil)
    }

    private static let text = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    var body: some View {
        ScrollView {
            Text(Self.text).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }
        .frame(width: 560, height: 480)
    }
}
