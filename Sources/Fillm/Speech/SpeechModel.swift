import Foundation
import Observation
import Speech

/// Whether macOS has Apple's speech model, the backup for Cohere's. Fillm never downloads it.
@MainActor @Observable
final class SpeechModel {
    enum State: Equatable {
        case checking, ready
        /// Why speech can't be recognized with it on this Mac.
        case unavailable(String)
    }

    static let shared = SpeechModel()
    private(set) var state = State.checking
    @ObservationIgnored private var task: Task<Void, Never>?

    /// For pictures: as if this was how it is.
    func pretend(_ state: State) { self.state = state }

    func load() {
        guard task == nil else { return }
        let locale = SpeechLanguage.wanted
        guard #available(macOS 26.0, *) else {
            state = SFBackend.onDeviceRecognizer(for: locale) == nil ? .unavailable(SFBackend.notOnDevice(locale).explanation) : .ready
            return
        }
        task = Task {
            do {
                _ = try await AnalyzerBackend.Module(for: locale)
                state = .ready
            } catch let error as SpeechLanguage.NotSupported {
                state = .unavailable(error.explanation)
            } catch {
                state = .unavailable("Apple's speech model for \(SpeechLanguage.name(of: locale)) isn't on this Mac, and Fillm doesn't download it. Your recordings will include pictures and marks, but no transcript.")
            }
            task = nil
        }
    }
}
