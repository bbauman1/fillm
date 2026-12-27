import AppKit

struct FrontWindow: Codable, Equatable, Sendable {
    var time: TimeInterval
    var app: String
    var window: String?

    var text: String { window.map { "\(app), window “\($0)”" } ?? app }
}

struct Pause: Codable, Equatable, Sendable {
    var time: TimeInterval
    var length: TimeInterval

    var text: String {
        let seconds = max(1, Int(length.rounded()))
        return "PAUSED for " + (seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min" + (seconds % 60 == 0 ? "" : " \(seconds % 60) s")) + ". The screen may have changed meanwhile."
    }
}

@MainActor
final class FrontWatch {
    var clock: () -> TimeInterval = { 0 }
    var isPaused = false
    private(set) var seen: [FrontWindow] = []
    private var timer: Timer?
    private var last: FrontWindow?
    private var candidate: FrontWindow?
    private static let most = 60

    func start() {
        look()
        timer = .onMain(every: 1) { [weak self] in self?.look() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func look() {
        guard !isPaused, seen.count < Self.most, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier, let name = app.localizedName else { return }
        let now = FrontWindow(time: clock(), app: name, window: Self.title(of: app.processIdentifier))
        if let last, last.app == now.app {
            if last.window == now.window {
                candidate = nil
                return
            }
            guard candidate?.window == now.window, candidate != nil else {
                candidate = now
                return
            }
        }
        candidate = nil
        last = now
        seen.append(now)
    }

    static func title(of process: pid_t) -> String? {
        guard let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let front = all.first { ($0[kCGWindowOwnerPID as String] as? pid_t) == process && ($0[kCGWindowLayer as String] as? Int) == 0 }
        let title = (front?[kCGWindowName as String] as? String)?.swapping(#"\s+"#, with: " ").trimmingCharacters(in: .whitespaces) ?? ""
        return title.isEmpty ? nil : title.count > 80 ? title.prefix(80) + "…" : title
    }
}
