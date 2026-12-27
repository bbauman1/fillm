import AppKit

/// What goes on the clipboard. No app takes both well: chat apps need files, and a
/// terminal would only get a row of file names from those.
enum PasteStyle: String, CaseIterable {
    case automatic, files, text

    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .files: return "Always Files (chat apps)"
        case .text: return "Always Text with File Paths (terminals)"
        }
    }

    private static let terminals: Set = [
        "com.mitchellh.ghostty", "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "dev.warp.Warp-Preview",
        "net.kovidgoyal.kitty", "com.github.wez.wezterm", "org.alacritty",
    ]

    static func isTerminal(_ bundleID: String?) -> Bool { bundleID.map(terminals.contains) ?? false }

    /// How many files to give an app we know nothing about. ChatGPT is said to take 10 in a message.
    static let fewestFiles = 10

    /// The most files to paste into an app. Claude takes 20 in a chat.
    static func maxFiles(for bundleID: String?) -> Int {
        bundleID == "com.anthropic.claudefordesktop" ? 20 : fewestFiles
    }

    /// Whether the app in front should get text instead of files.
    func usesText(for bundleID: String?) -> Bool {
        switch self {
        case .automatic: return bundleID.map(Self.terminals.contains) ?? false
        case .files: return false
        case .text: return true
        }
    }
}
