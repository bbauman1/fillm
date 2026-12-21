import Foundation
import Speech

/// The language that speech is transcribed in. Everything asks here, so this is the place for a choice in Settings.
enum SpeechLanguage {
    static let key = "speechLanguage"

    /// The Mac's language. There's no setting yet, but `-speechLanguage nl_NL` tries another one.
    static var wanted: Locale { UserDefaults.standard.string(forKey: key).map(Locale.init(identifier:)) ?? .current }

    /// The Mac's language, if Cohere's model doesn't know it. Then it's up to Apple's.
    static var beyondCohere: Locale? { CohereModel.languages.contains(wanted.language.languageCode?.identifier ?? "en") ? nil : wanted }

    /// In English, like the rest of the app.
    static func name(of locale: Locale) -> String {
        locale.language.languageCode.flatMap { Locale(identifier: "en").localizedString(forLanguageCode: $0.identifier) } ?? "your language"
    }

    /// What setup, Settings and a recording's note say: `--speech-check <file> -speechLanguage nl_NL`
    @MainActor
    static func check(writingTo url: URL) async throws {
        SpeechModel.shared.load()
        let transcriber = LiveTranscriber()
        Task { await transcriber.prepare() }
        _ = await transcriber.waitUntilReady(timeout: 10)
        for _ in 0..<50 where SpeechModel.shared.state == .checking { try await Task.sleep(for: .milliseconds(100)) }
        try "\(name(of: wanted))\nsetup: \(SpeechModel.shared.state)\nrecording: \(transcriber.failure ?? "ready")\n".write(to: url, atomically: true, encoding: .utf8)
    }

    struct NotSupported: LocalizedError {
        let language: String
        /// On macOS 15, where Dictation may download it.
        var canBeAdded = false
        /// What the recording's note says.
        var errorDescription: String? { "Fillm can't transcribe \(language) yet" }
        /// What setup and Settings say.
        var explanation: String { "Fillm can't transcribe \(language) yet. Your recordings will include pictures and marks, but no transcript." + (canBeAdded ? " Adding the language in System Settings › Keyboard › Dictation may help." : "") }
    }
}
