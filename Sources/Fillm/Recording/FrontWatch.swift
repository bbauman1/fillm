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
    var isPaused = false {
        didSet {
            lookup?.cancel()
            lookup = nil
            candidate = nil
        }
    }
    private(set) var seen: [FrontWindow] = []
    private var timer: Timer?
    private var last: FrontWindow?
    private var candidate: FrontWindow?
    private static let most = 60

    private var capture: CGRect = .null
    private var lookup: Task<Void, Never>?

    func start(in rect: CGRect) {
        capture = rect
        look()
        timer = .onMain(every: 1) { [weak self] in self?.look() }
    }

    func stop() {
        lookup?.cancel()
        lookup = nil
        timer?.invalidate()
        timer = nil
    }

    private func look() {
        guard !isPaused, lookup == nil, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier, let name = app.localizedName else { return }
        let now = FrontWindow(time: clock(), app: name)
        guard seen.count < Self.most else { return observe(now) }
        let pid = app.processIdentifier
        lookup = Task { [weak self, capture] in
            let title = await Task.detached(priority: .utility) { Self.title(of: pid, in: capture) }.value
            guard let self, !Task.isCancelled else { return }
            lookup = nil
            guard !isPaused, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            observe(FrontWindow(time: now.time, app: name, window: title))
        }
    }

    func observe(_ change: FrontWindow) {
        var now = change
        if seen.count >= Self.most { now.window = nil }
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

    nonisolated static func title(of process: pid_t, in capture: CGRect = .infinite) -> String? {
        guard let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        return title(of: process, in: capture, windows: all)
    }

    nonisolated static func title(of process: pid_t, in capture: CGRect, windows: [[String: Any]]) -> String? {
        let front = windows.first { ($0[kCGWindowOwnerPID as String] as? pid_t) == process && ($0[kCGWindowLayer as String] as? Int) == 0 }
        guard let front, let bounds = front[kCGWindowBounds as String] as? [String: Any],
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
              frame.intersects(capture) else { return nil }
        let title = (front[kCGWindowName as String] as? String)?.swapping(#"\s+"#, with: " ").trimmingCharacters(in: .whitespaces) ?? ""
        return title.isEmpty ? nil : title.count > 80 ? title.prefix(80) + "…" : title
    }
}
