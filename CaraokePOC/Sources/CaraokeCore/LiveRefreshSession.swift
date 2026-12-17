import Foundation

struct LiveRefreshState: Codable, Equatable, Sendable {
    static let inactive = Self(sessionToken: 0)
    let sessionToken: Int
    var isActive: Bool { sessionToken != 0 }
}

enum LiveRefreshSchedule {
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
