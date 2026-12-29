import Foundation

enum QualityPreset: String, CaseIterable, Sendable {
    case compact, balanced, sharp

    var title: String {
        switch self {
        case .compact: return "Compact (max 1280px, 8 fps)"
        case .balanced: return "Balanced (1x screen, 10 fps)"
        case .sharp: return "Sharp (max 2560px, 15 fps)"
        }
    }

    /// Longest edge of the encoded video, in pixels.
    var maxLongEdge: Int {
        switch self {
        case .compact: return 1280
        case .balanced: return 1920
        case .sharp: return 2560
        }
    }

    var fps: Int {
        switch self {
        case .compact: return 8
        case .balanced: return 10
        case .sharp: return 15
        }
    }

    /// Target bits per pixel per frame. Screen content compresses very well,
    /// so this stays low while keeping UI text readable.
    var bitsPerPixel: Double {
        switch self {
        case .compact: return 0.05
        case .balanced: return 0.05
        case .sharp: return 0.06
        }
    }
}

enum BarPlace: String, CaseIterable, Sendable {
    case top, bottom

    var title: String { self == .top ? "Top of the screen" : "Bottom of the screen" }
}

enum ResultStay: String, CaseIterable, Sendable {
    case none, brief, long

    var title: String {
        switch self {
        case .none: "Goes away at once"
        case .brief: "Stays for a moment"
        case .long: "Stays for 20 seconds"
        }
    }
}

/// What's chosen in Settings, and what the app remembers. Read and written from any thread,
/// which `UserDefaults` allows, though it isn't marked that way.
final class Settings: @unchecked Sendable {
    static let shared = Settings()
    private let d = UserDefaults.standard

    var quality: QualityPreset {
        get { QualityPreset(rawValue: d.string(forKey: "quality") ?? "") ?? .balanced }
        set { d.set(newValue.rawValue, forKey: "quality") }
    }

    /// Seconds before ink fades. 0 means ink stays until cleared.
    var inkFadeSeconds: Double {
        get { d.object(forKey: "inkFade") == nil ? 3 : d.double(forKey: "inkFade") }
        set { d.set(newValue, forKey: "inkFade") }
    }

    /// If true, a rough rectangle, circle, arrow or line becomes a clean one.
    var cleanShapes: Bool {
        get { d.object(forKey: "cleanShapes") == nil ? true : d.bool(forKey: "cleanShapes") }
        set { d.set(newValue, forKey: "cleanShapes") }
    }

    /// Whether holding `drawKey` draws while recording, and whether tapping it twice does until it's tapped twice again.
    var holdToDraw: Bool {
        get { d.object(forKey: "holdToDraw") == nil ? true : d.bool(forKey: "holdToDraw") }
        set { d.set(newValue, forKey: "holdToDraw") }
    }
    var doubleTapToDraw: Bool {
        get { d.object(forKey: "doubleTapToDraw") == nil ? true : d.bool(forKey: "doubleTapToDraw") }
        set { d.set(newValue, forKey: "doubleTapToDraw") }
    }
    var drawKey: DrawModifier {
        get { DrawModifier(rawValue: d.string(forKey: "drawKey") ?? "") ?? .control }
        set { d.set(newValue.rawValue, forKey: "drawKey") }
    }

    var writingStyle: WritingStyle {
        get { d.data(forKey: "writingStyle").flatMap { try? JSONDecoder().decode(WritingStyle.self, from: $0) } ?? WritingStyle() }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "writingStyle") }
    }

    var microphone: String? {
        get { d.string(forKey: "microphone") }
        set { d.set(newValue, forKey: "microphone") }
    }

    var microphoneName: String? {
        get { d.string(forKey: "microphoneName") }
        set { d.set(newValue, forKey: "microphoneName") }
    }

    var barPlace: BarPlace {
        get { BarPlace(rawValue: d.string(forKey: "barPlace") ?? "") ?? .top }
        set { d.set(newValue.rawValue, forKey: "barPlace") }
    }

    var resultStay: ResultStay {
        get { ResultStay(rawValue: d.string(forKey: "resultStay") ?? "") ?? .brief }
        set { d.set(newValue.rawValue, forKey: "resultStay") }
    }

    /// If true, music is paused and the speakers are muted while recording.
    var silenceAudio: Bool {
        get { d.object(forKey: "silenceAudio") == nil ? true : d.bool(forKey: "silenceAudio") }
        set { d.set(newValue, forKey: "silenceAudio") }
    }

    /// If true, the copied files are pasted into the app in front when recording stops.
    var autoPaste: Bool {
        get { d.object(forKey: "autoPaste") == nil ? true : d.bool(forKey: "autoPaste") }
        set { d.set(newValue, forKey: "autoPaste") }
    }

    /// When setup last opened the app again for Screen Recording.
    var restartedForScreen: Date? {
        get { d.object(forKey: "restartedForScreen") as? Date }
        set { d.set(newValue, forKey: "restartedForScreen") }
    }

    /// When the bar last had a button to turn on pasting.
    var offeredAutoPaste: Date? {
        get { d.object(forKey: "offeredAutoPaste") as? Date }
        set { d.set(newValue, forKey: "offeredAutoPaste") }
    }

    /// Set with "Always record without voice" while the microphone is off.
    var recordWithoutVoice: Bool {
        get { d.bool(forKey: "recordWithoutVoice") }
        set { d.set(newValue, forKey: "recordWithoutVoice") }
    }

    /// For scripts/reopen-check.sh: everything runs as usual, but nothing can be seen or comes to the front.
    var isInvisible: Bool { d.bool(forKey: "invisibleForCheck") }

    /// False while the setup is open, so that it comes back if macOS reopens the app for a permission.
    var setupDone: Bool {
        get { d.bool(forKey: "setupDone") }
        set { d.set(newValue, forKey: "setupDone") }
    }

    /// Where to go on then.
    var setupStep: Int {
        get { d.integer(forKey: "setupStep") }
        set { d.set(newValue, forKey: "setupStep") }
    }

    /// If true, Cohere's model is neither downloaded nor used.
    var appleSpeechOnly: Bool {
        get { d.bool(forKey: "appleSpeechOnly") }
        set { d.set(newValue, forKey: "appleSpeechOnly") }
    }

    /// Removed in Settings, so it isn't downloaded again until it's asked for.
    var speechModelRemoved: Bool {
        get { d.bool(forKey: "speechModelRemoved") }
        set { d.set(newValue, forKey: "speechModelRemoved") }
    }

    /// How long recordings that weren't saved elsewhere are kept.
    var keepDays: Int {
        get { d.object(forKey: "keepDays") == nil ? 7 : max(1, d.integer(forKey: "keepDays")) }
        set { d.set(newValue, forKey: "keepDays") }
    }

    var promptStyle: PromptStyle {
        get { PromptStyle(rawValue: d.string(forKey: "promptStyle") ?? "") ?? .smart }
        set { d.set(newValue.rawValue, forKey: "promptStyle") }
    }

    /// Whether to copy files, or text with their paths.
    var pasteStyle: PasteStyle {
        get { PasteStyle(rawValue: d.string(forKey: "pasteStyle") ?? "") ?? .automatic }
        set { d.set(newValue.rawValue, forKey: "pasteStyle") }
    }

    /// If true, every moment is a full-size picture of the whole screen. Uses several times the tokens.
    var fullSizePictures: Bool {
        get { d.bool(forKey: "fullSizePictures") }
        set { d.set(newValue, forKey: "fullSizePictures") }
    }

    /// If true, the video is copied along with the transcript and frames.
    var includeVideo: Bool {
        get { d.bool(forKey: "includeVideo") }
        set { d.set(newValue, forKey: "includeVideo") }
    }
}
