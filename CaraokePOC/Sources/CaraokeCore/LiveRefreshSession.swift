import Foundation

struct LiveRefreshState: Codable, Equatable, Sendable {
    static let inactive = Self(sessionToken: 0)
    let sessionToken: Int
    var isActive: Bool { sessionToken != 0 }
}

enum LiveRefreshSchedule {
    /// Reuse a healthy chain on transport taps. A saved token alone cannot
    /// distinguish an active intent from one that iOS stopped dispatching.
    static func needsRestart(lastPulse: Date?, now: Date) -> Bool {
        guard let lastPulse else { return true }
        let age = now.timeIntervalSince(lastPulse)
        return age < 0 || age > 6
    }

    // Recheck the live clock after a seek, track change or late lyrics fetch.
    static func delay(nextBoundary: TimeInterval?, playing: Bool) -> TimeInterval {
        let ceiling = playing ? 1.0 : 3.0
        return max(0.05, min(nextBoundary ?? ceiling, ceiling))
    }
}

/// One owner per ride, independent of how many times iOS dispatches the intent.
struct WidgetPlaybackState: Equatable {
    let trackKey: String
    let playing: Bool
    let status: String
}
