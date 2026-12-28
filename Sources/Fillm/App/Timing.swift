import Foundation

extension Timer {
    /// A timer whose block runs on the main actor. In the `.common` mode it also fires while
    /// a menu is open or something is being dragged.
    @MainActor @discardableResult
    static func onMain(every seconds: TimeInterval, repeats: Bool = true, mode: RunLoop.Mode = .common, _ block: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: repeats) { _ in MainActor.assumeIsolated(block) }
        RunLoop.main.add(timer, forMode: mode)
        return timer
    }
}

struct Laps: Sendable {
    private var last = Date()
    private var all: [String] = []

    mutating func lap(_ name: String) {
        let now = Date()
        all.append("\(name) \(Int((now.timeIntervalSince(last) * 1000).rounded())) ms")
        last = now
    }

    var text: String { all.joined(separator: ", ") }
}

@MainActor
func onNextTurn(_ work: @escaping @MainActor () -> Void) {
    RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated(work) }
}

/// Does `work` on the main actor after this many seconds.
@MainActor
func after(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) {
    Task {
        try? await Task.sleep(for: .seconds(seconds))
        work()
    }
}

/// Waits for `work`, but not longer than this. Returns nil if it took too long, and lets the
/// work go on by itself.
func within<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async -> T) async -> T? {
    let (answers, answer) = AsyncStream<T?>.makeStream(bufferingPolicy: .bufferingOldest(1))
    Task.detached { answer.yield(await work()) }
    let timer = Task.detached {
        try? await Task.sleep(for: .seconds(seconds))
        answer.yield(nil)
    }
    defer { timer.cancel() }
    for await first in answers { return first }
    return nil
}
