import SwiftUI

/// What to say about the speech model, in setup, Settings and the menu.
@MainActor
struct SpeechStatus {
    enum Kind { case busy(Double?), ready, problem }
    let kind: Kind
    let text: String
    /// Whether trying again could help.
    var canRetry = false
    /// More about the problem.
    var detail: String?

    /// Nil if there's nothing to say.
    static var now: SpeechStatus? {
        switch CohereModel.shared.state {
        case .downloading(let part, let left):
            return .init(kind: .busy(part), text: "Downloading speech model · \(Int(part * 100))%" + (left.map { " · " + time($0) } ?? ""))
        case .preparing: return .init(kind: .busy(nil), text: "Preparing speech model…")
        case .ready: return .init(kind: .ready, text: "Speech model ready")
        case .failed(let why): return .init(kind: .problem, text: "Speech model not ready", canRetry: true, detail: why)
        case .off: return apple
        }
    }

    /// If only Apple's model is used.
    private static var apple: SpeechStatus? {
        switch SpeechModel.shared.state {
        case .checking: return nil
        case .ready: return .init(kind: .ready, text: "Speech model ready")
        case .unavailable(let why): return .init(kind: .problem, text: "No transcripts", detail: why)
        }
    }

    static func retry() { CohereModel.shared.download() }

    private static func time(_ seconds: Double) -> String {
        seconds < 50 ? "less than 1 min left" : "\(Int((seconds / 60).rounded(.up))) min left"
    }
}

/// On every page of setup: how far the speech model is. Says more when it's clicked.
struct SpeechPill: View {
    @ObservedObject private var cohere = CohereModel.shared
    @ObservedObject private var apple = SpeechModel.shared
    @State var explains = false

    var body: some View {
        if let status = SpeechStatus.now {
            HStack(spacing: 8) {
                Button { explains.toggle() } label: {
                    HStack(spacing: 7) {
                        icon(status.kind).frame(width: 14, height: 14)
                        Text(status.text).monospacedDigit()
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Says more about the speech model")
                .popover(isPresented: $explains, arrowEdge: .top) { SpeechExplanation(status: status) }
                if status.canRetry { Button("Retry") { SpeechStatus.retry() }.buttonStyle(.link) }
            }
            .font(.callout)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.quaternary.opacity(0.5), in: Capsule(style: .continuous))
        }
    }

    @ViewBuilder private func icon(_ kind: SpeechStatus.Kind) -> some View {
        switch kind {
        case .busy(let part?):
            ProgressRing(part: part)
        case .busy(nil): ProgressView().controlSize(.mini)
        case .ready: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .problem: Image(systemName: "pause.circle.fill").foregroundStyle(.secondary)
        }
    }

}

struct ProgressRing: View {
    let part: Double

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 2.5)
            Circle().trim(from: 0, to: part).stroke(Look.red, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
        }
        .padding(1.25)
    }
}

struct SpeechExplanation: View {
    let status: SpeechStatus
    @ObservedObject private var cohere = CohereModel.shared
    @ObservedObject private var apple = SpeechModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let detail = status.detail { Text(detail).bold() }
            if cohere.state != .off {
                Text("Fillm downloads its speech model once (\(CohereModel.size)). It turns your voice into text on this Mac, in 14 languages. Your recordings never leave it.")
                if cohere.state != .ready { Text(untilThen).foregroundStyle(.secondary) }
            } else if status.detail == nil {
                Text("Apple's speech model turns your voice into text on this Mac. Your recordings never leave it.")
            }
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true).frame(width: 280, alignment: .leading).padding(14)
    }

    private var untilThen: String {
        if cohere.isOnItsWay { return "You can go on and record. What you say is kept, and becomes text once it's ready." }
        return apple.state == .ready ? "Until then, Fillm uses the speech model of your Mac." : "Until then, recordings have pictures and marks, but no transcript."
    }
}
