import AppKit

/// A shortcut that is one modifier key by itself. Decides whether a press is a tap, the second of two, a hold,
/// or part of something like ⌘C, which must do nothing.
struct LoneKey {
    /// Held longer than this, it's a hold.
    static let shortestHold: TimeInterval = 0.4
    /// Another key this soon after that means it was a shortcut all along. Later, it doesn't throw away what you said.
    static let canCancel: TimeInterval = 1

    enum Action: Equatable {
        /// A normal shortcut, with any other key.
        case press
        case tap(second: Bool)
        case hold
        /// After a hold. Not clean if another key was pressed meanwhile.
        case release(clean: Bool)
        case cancel
    }

    private var pressedAt: TimeInterval?
    private var pressesBefore: UInt32 = 0
    /// When the first tap started, if the next one can be the second.
    private var firstTap: TimeInterval?
    private var isShortcut = false
    private(set) var isHolding = false
    var isDown: Bool { pressedAt != nil }

    /// `presses` is how many keys and mouse buttons were pressed so far.
    mutating func update(down: Bool, otherModifiers: Bool, presses: UInt32, now: TimeInterval) -> Action? {
        if otherModifiers || presses != pressesBefore { firstTap = nil }
        guard let start = pressedAt else {
            pressesBefore = presses
            guard down else { return nil }
            if let first = firstTap, now - first > DrawKey.longestDoubleTap { firstTap = nil }
            (pressedAt, isShortcut, isHolding) = (now, otherModifiers, false)
            return nil
        }
        if !isShortcut, otherModifiers || presses != pressesBefore {
            isShortcut = true
            if isHolding, now - start < Self.shortestHold + Self.canCancel {
                isHolding = false
                return .cancel
            }
        }
        guard down else {
            defer { (pressedAt, pressesBefore, isHolding) = (nil, presses, false) }
            if isHolding { return .release(clean: !isShortcut) }
            let second = firstTap != nil, isShort = now - start < DrawKey.longestTap
            firstTap = isShort && !isShortcut && !second ? start : nil
            return isShortcut ? nil : .tap(second: second && isShort)
        }
        if !isShortcut, !isHolding, now - start > Self.shortestHold {
            isHolding = true
            firstTap = nil
            return .hold
        }
        return nil
    }
}

/// What the voice note's key does. By itself, two taps start a note and one ends it. Held, the note lasts that long.
struct VoiceNoteKey {
    enum Step { case start, stop, discard }

    /// It's held, and started this note.
    private var isHeld = false
    /// The last tap ended a note, so one right after it doesn't start another.
    private var justEnded = false

    /// `canStart` is false while something else is going on.
    mutating func step(_ action: LoneKey.Action, isRunning: Bool, canStart: Bool) -> Step? {
        defer { if action != .hold { isHeld = false } }
        switch action {
        case .press: return isRunning ? .stop : canStart ? .start : nil
        case .tap(let second):
            let ended = justEnded
            justEnded = isRunning
            if isRunning { return .stop }
            return second && !ended && canStart ? .start : nil
        case .hold:
            isHeld = !isRunning && canStart
            return isHeld ? .start : nil
        case .release(let clean): return isRunning && (isHeld || clean) ? .stop : nil
        case .cancel: return isRunning && isHeld ? .discard : nil
        }
    }
}

/// Watches modifier keys in every app. macOS only allows that with Accessibility, the permission for pasting.
/// It's only told about modifiers, never about what you type.
@MainActor
final class LoneKeyMonitor {
    static let shared = LoneKeyMonitor()

    /// The keys that work alone: those on the right, and fn. By key code, with the bit that tells right from left.
    static let keys: [Int: (name: String, symbol: String, bit: UInt)] = [
        54: ("right ⌘", "⌘", 0x10), 61: ("right ⌥", "⌥", 0x40), 60: ("right ⇧", "⇧", 0x04), 62: ("right ⌃", "⌃", 0x2000),
        63: ("fn", "fn", NSEvent.ModifierFlags.function.rawValue),
    ]
    /// Every modifier, left and right.
    private static let allBits: UInt = 0x1 | 0x2 | 0x4 | 0x8 | 0x10 | 0x20 | 0x40 | 0x2000 | NSEvent.ModifierFlags.function.rawValue

    // Checks use their own for these.
    var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var modifiersNow: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    /// Counts presses, without telling which they were. Both ways of counting, as either can miss what other apps catch or send.
    var presses: () -> UInt32 = {
        [CGEventType.keyDown, .leftMouseDown, .rightMouseDown].reduce(UInt32(0)) {
            $0 &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: $1) &+ CGEventSource.counterForEventType(.hidSystemState, eventType: $1)
        }
    }

    private var watched: [Int: (key: LoneKey, handler: (LoneKey.Action) -> Void)] = [:]
    private var monitors: [Any] = []
    private var timer: Timer?
    private var flags: UInt = 0
    /// macOS also says that a modifier is down, so it can be asked when it no longer is.
    private var isConfirmed = false

    /// Without `listens`, a check hands over the changes.
    func watch(_ handlers: [Int: (LoneKey.Action) -> Void], listens: Bool = true) {
        stop()
        guard !handlers.isEmpty else { return }
        watched = handlers.mapValues { (LoneKey(), $0) }
        guard listens else { return }
        let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] e in MainActor.assumeIsolated { self?.changed(e.modifierFlags.rawValue) } }
        let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            MainActor.assumeIsolated { self?.changed(e.modifierFlags.rawValue) }
            return e
        }
        monitors = [global, local].compactMap { $0 }
    }

    private func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        timer?.invalidate()
        timer = nil
        for (_, w) in watched where w.key.isHolding { w.handler(.release(clean: true)) }
        watched = [:]
    }

    func changed(_ raw: UInt) {
        flags = raw & Self.allBits
        update()
        // Only while one is down: to notice a hold, and other keys. Counting presses doesn't tell which they were.
        if watched.values.contains(where: \.key.isDown) {
            guard timer == nil else { return }
            let t = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else {
            timer?.invalidate()
            timer = nil
            isConfirmed = false
        }
    }

    func poll() {
        // In a password field, macOS doesn't tell about the release.
        let none = modifiersNow().isDisjoint(with: [.command, .option, .shift, .control, .function])
        if !none { isConfirmed = true }
        if none, isConfirmed { changed(0) } else { update() }
    }

    private func update() {
        let now = clock(), presses = presses()
        for code in watched.keys {
            guard let bit = Self.keys[code]?.bit, var w = watched[code] else { continue }
            let action = w.key.update(down: flags & bit != 0, otherModifiers: flags & ~bit != 0, presses: presses, now: now)
            watched[code] = w
            if let action { w.handler(action) }
        }
    }
}
