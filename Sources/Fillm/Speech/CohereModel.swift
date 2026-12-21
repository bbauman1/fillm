import Foundation
import Network
import Observation
import os

/// Fillm's own speech model: Cohere Transcribe 2 Nano, made for the Neural Engine by FluidInference.
/// Downloaded once, in the background, from the first time the app opens.
@MainActor @Observable
final class CohereModel {
    enum State: Equatable {
        /// Removed, or only Apple's model is wanted.
        case off
        /// From 0 to 1, and how many seconds are left once that's known.
        case downloading(Double, left: Double?)
        /// macOS makes it ready for this Mac, which takes about half a minute, once.
        case preparing
        case ready
        case failed(String)
    }

    static let shared = CohereModel()
    /// Where it's downloaded from. The files come from that site's download servers.
    nonisolated static let host = "huggingface.co"
    nonisolated static let size = "\(CohereFiles.total / 1_000_000) MB"
    /// The languages it knows, and detects by itself.
    nonisolated static let languages: Set<String> = ["ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"]

    private(set) var state = State.off
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The one before, which may take a moment to end.
    @ObservationIgnored private var stopping: Task<Void, Never>?
    /// How often in a row the download stopped without getting any further.
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var rate = Rate(0)
    @ObservationIgnored private let defaults = UserDefaults.standard

    /// What it was made ready for. macOS forgets that when it's updated.
    private static var preparedFor: String { "\(CohereFiles.revision) \(ProcessInfo.processInfo.operatingSystemVersionString)" }

    /// Worth waiting for.
    var isOnItsWay: Bool {
        switch state {
        case .downloading, .preparing: return true
        case .off, .ready, .failed: return false
        }
    }

    var isDownloaded: Bool { CohereFiles.missing.isEmpty }

    /// For checks and pictures: as if it had got this far.
    func pretend(_ state: State) { self.state = state }

    /// Goes on with whatever is still to do: downloading, making it ready or nothing.
    func load() {
        guard !Settings.shared.appleSpeechOnly, !Settings.shared.speechModelRemoved else { return stop() }
        guard task == nil, state != .ready else { return }
        if isDownloaded, defaults.string(forKey: "speechPreparedFor") == Self.preparedFor { state = .ready; return }
        // At once, so that nothing else shows first.
        if isDownloaded { state = .preparing } else { show(CohereFiles.have, left: nil) }
        let before = stopping
        task = Task {
            // Two at once would write into the same file.
            await before?.value
            if !Task.isCancelled { await run() }
            // Otherwise `task` is already the next one.
            if !Task.isCancelled { task = nil }
        }
    }

    /// Asked for with a button.
    func download() {
        Settings.shared.speechModelRemoved = false
        stop()
        load()
    }

    func remove() {
        Settings.shared.speechModelRemoved = true
        stop()
        defaults.removeObject(forKey: "speechPreparedFor")
        try? FileManager.default.removeItem(at: CohereFiles.folder)
    }

    private func stop() {
        if let task {
            task.cancel()
            stopping = task
        }
        task = nil
        state = .off
    }

    private func run() async {
        // So that macOS doesn't slow it down while no window is open.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: "Getting the speech model")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        var best = CohereFiles.have
        failures = 0
        while !CohereFiles.missing.isEmpty {
            do {
                try CohereFiles.checkSpace()
                if failures < 2 { show(CohereFiles.have, left: nil) }
                speechLog.notice("speech model download goes on at \(CohereFiles.have) bytes")
                rate = Rate(CohereFiles.have)
                try await CohereFiles.download { [weak self] have in
                    Task { @MainActor in self?.arrived(have) }
                }
            } catch {
                if Task.isCancelled { return }
                let have = CohereFiles.have
                failures = have > best ? 1 : failures + 1
                best = max(best, have)
                speechLog.error("speech model download stopped at \(have) bytes: \(String(describing: error), privacy: .public)")
                let problem = Self.explain(error)
                if failures > 1 || problem.offline || error is CohereFiles.Problem { state = .failed(problem.text) }
                // By itself: after a while, or as soon as there's a connection again.
                await Self.waitForConnection(atMost: problem.offline ? 300 : [2, 5, 15, 30, 60][min(failures - 1, 4)], needsNew: problem.offline)
                if Task.isCancelled { return }
            }
        }
        if Task.isCancelled { return }
        state = .preparing
        do {
            let began = Date()
            _ = try await CohereBackend.loadModels()
            if Task.isCancelled { return }
            speechLog.notice("speech model ready after \(Date().timeIntervalSince(began)) s")
            defaults.set(Self.preparedFor, forKey: "speechPreparedFor")
            state = .ready
        } catch {
            if Task.isCancelled { return }
            speechLog.error("speech model doesn't load: \(String(describing: error), privacy: .public)")
            state = .failed("The speech model doesn't work on this Mac.")
        }
    }

    private func arrived(_ have: Int64) {
        guard task != nil else { return }
        failures = 0
        show(have, left: rate.secondsLeft(at: have))
    }

    private func show(_ have: Int64, left: Double?) { state = .downloading(Double(have) / Double(CohereFiles.total), left: left) }

    private static func explain(_ error: any Error) -> (text: String, offline: Bool) {
        switch error {
        case let e as CohereFiles.Problem: return (e.text, false)
        case let e as URLError where [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .cannotFindHost, .dnsLookupFailed].contains(e.code):
            return ("There's no internet connection. The download goes on once there is.", e.code != .networkConnectionLost)
        default: return ("\(host) didn't answer. Fillm keeps trying.", false)
        }
    }

    /// With `needsNew`, only ends early if there was no connection and now there is.
    private nonisolated static func waitForConnection(atMost seconds: Double, needsNew: Bool) async {
        let changes = AsyncStream<Bool> { c in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { c.yield($0.status == .satisfied) }
            c.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: .global())
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await Task.sleep(for: .seconds(seconds)) }
            group.addTask {
                var was = true
                for await on in changes {
                    if needsNew, on, !was { return }
                    was = on
                }
            }
            await group.next()
            group.cancelAll()
        }
    }

    /// How fast it was in the last few seconds.
    private struct Rate {
        private var points: [(Date, Int64)]
        init(_ have: Int64) { points = [(Date(), have)] }

        mutating func secondsLeft(at have: Int64) -> Double? {
            points.append((Date(), have))
            while points.count > 2, Date().timeIntervalSince(points[0].0) > 12 { points.removeFirst() }
            let time = Date().timeIntervalSince(points[0].0), bytes = have - points[0].1
            return time > 5 && bytes > 0 ? Double(CohereFiles.total - have) / (Double(bytes) / time) : nil
        }
    }
}
