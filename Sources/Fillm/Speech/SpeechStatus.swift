import AppKit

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
