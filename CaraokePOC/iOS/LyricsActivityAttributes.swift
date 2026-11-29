import ActivityKit
import Foundation

/// Shared payload for the Live Activity. Deliberately tiny: ActivityKit
/// serializes `ContentState` on every update, so we carry only what the UI
/// renders — title, artist, current + neighbor lines, playing state, progress,
/// timing numbers, bold preference, and dominant artwork hex.
struct LyricsActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var title: String
        var artist: String
        var currentLine: String
        var currentTranslation: String? = nil
        var previousLines: [String]?
        var nextLine: String?
        var upcomingLines: [String]?
        var isPlaying: Bool
        var progress: Double
        /// Which of the 5 live states (playing/paused/nolyr/loading/stale)
        /// this content renders.
        var status: String?
        /// Elapsed / track-length for the tabular times row.
        var positionMs: Int?
        var durationMs: Int?
        /// App Settings → "Bold Text". Crosses into the widget-extension
        /// render process inside the state.
        var boldText: Bool?
        /// Song-adaptive dominant artwork hex (`RRGGBB`) for subtle Lock Screen tinting.
        var artworkColorHex: String? = nil
        /// Wall-clock track bounds enabling native 60 fps `ProgressView(timerInterval:)`
        /// and live `Text(timerInterval:)` timers with zero app wakeups.
        var trackStartDate: Date? = nil
        var trackEndDate: Date? = nil
    }
}