import Foundation

/// Decides when holding Control means drawing: at once, until Control turns out to be part of
/// a shortcut like ⌃C. What was drawn by accident is dropped afterwards.
struct DrawKey {
    /// Nobody draws on purpose with a shorter press of Control.
    static let shortestHold: TimeInterval = 0.15

    /// A tap is shorter than this, and the second one starts this soon after the first one did.
    static let longestTap: TimeInterval = 0.2, longestDoubleTap: TimeInterval = 0.35

    private(set) var pressedAt: TimeInterval?
    private var keysBefore: UInt32 = 0
    /// Something else was pressed along with Control, so this press isn't for drawing.
    private(set) var isShortcut = false
    private(set) var isDrawing = false
    /// How long Control is or was held, the last time that it was pressed.
    private(set) var held: TimeInterval = 0
    /// Control was just tapped twice, with nothing else in between. Only true for one update.
    private(set) var isDoubleTap = false
    /// When the first tap started, if this one can be the second.
    private var firstTap: TimeInterval?
    /// Only Control so far.
    private var isAlone = false
    private var keysSeen: UInt32 = 0

    /// `keys` is how many key presses there have been so far, of any key but modifiers.
    /// Shift can go along with Control, to draw a rectangle, but not with a tap.
    mutating func update(control: Bool, otherModifiers: Bool, shift: Bool = false, keys: UInt32, mouseDown: Bool, now: TimeInterval) {
        isDoubleTap = false
        let disturbed = otherModifiers || shift || mouseDown || keys != keysSeen
        keysSeen = keys
        if disturbed {
            firstTap = nil
            isAlone = false
        }
        if control, pressedAt == nil {
            isAlone = !disturbed
            if let first = firstTap, now - first > Self.longestDoubleTap { firstTap = nil }
            pressedAt = now
            keysBefore = keys
        }
        if let pressedAt { held = now - pressedAt }
        guard control else {
            if let pressedAt {
                let isTap = isAlone && held < Self.longestTap
                isDoubleTap = isTap && firstTap != nil
                firstTap = isTap && !isDoubleTap ? pressedAt : nil
            }
            pressedAt = nil
            isShortcut = false
            isDrawing = false
            return
        }
        // The mouse only counts if it was down before Control, as something is being dragged then.
        if otherModifiers || keys != keysBefore || (mouseDown && !isDrawing) { isShortcut = true }
        isDrawing = !isShortcut
    }
}
