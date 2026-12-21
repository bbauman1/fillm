import Foundation

/// How full the level bar is. Loudness is heard in decibels, so a plain 0...1 peak would
/// leave the bar almost empty for normal speech, which peaks around -25 dB.
struct MicLevel {
    static let quietest: Float = -55, loudest: Float = -10
    /// Seconds for the bar to fall from full to empty.
    static let release: TimeInterval = 1.2

    private(set) var fill: Float = 0

    static func fill(peak: Float) -> Float {
        min(1, max(0, (20 * log10(max(peak, 1e-6)) - quietest) / (loudest - quietest)))
    }

    /// Rises at once and falls slowly. `peak` is the loudest sample since the last update.
    mutating func update(peak: Float, elapsed: TimeInterval) {
        fill = max(Self.fill(peak: peak), fill - Float(elapsed / Self.release))
    }
}
