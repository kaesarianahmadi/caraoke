import Foundation

/// Cross-process state coordinating the on-device `RefreshLyricsIntent`
/// (`LiveActivityIntent` + `OpensIntent`) continuation loop.
///
/// Mirrors Dynamic Lyrics's `RefreshAppIntent` architecture:
/// - A single active integer `sessionToken` (`0` = stopped). Any older hop
///   whose parameter != `sessionToken` returns a plain `.result(value: "stopped")`
///   via Apple's erased `IntentResultContainer<String, Never, Never, Never>`
///   (never mutating `result.opensIntent = nil` and never throwing into LinkServices).
/// - Each hop holds its RunningBoard intent assertion for a 25-second
///   `ContinuousClock` window, waking on exact lyric boundaries so local
///   `Activity.update()` runs without APNs push budget limits and CarPlay
///   lyric widgets refresh smoothly past iOS 26's 60-second cached-timeline cap.
struct LiveRefreshState: Codable, Equatable, Sendable {
    static let inactive = Self(sessionToken: 0)

    var sessionToken: Int

    var isActive: Bool { sessionToken != 0 }
}

enum LiveRefreshSchedule {
    /// Duration of one `RefreshLyricsIntent` `ContinuousClock` window before
    /// chaining to the next hop (~25 s stays safely under the ~30 s AppIntent cap).
    static let windowSeconds: Double = 25.0
    static let minSleepSeconds: Double = 0.25
    static let maxPlayingSleepSeconds: Double = 5.0
    static let pausedPollSeconds: Double = 6.0
    static let idlePollSeconds: Double = 5.0

    /// Seconds until the next lyric boundary (or bounded poll interval).
    /// `payload.trackStartEpochMs` already incorporates `lyricOffsetMs`, so
    /// `WidgetTimelineBuilder.positionMs` is offset-adjusted.
    static func nextWakeDelay(payload: SharedWidgetPayload?,
                              now: Date) -> TimeInterval {
        guard let payload, !payload.title.isEmpty else { return idlePollSeconds }
        guard payload.isPlaying else { return pausedPollSeconds }
        guard !payload.lines.isEmpty else { return 2.0 }

        let posMs = WidgetTimelineBuilder.positionMs(for: payload, now: now)
        if let next = payload.lines.first(where: { $0.timeMs > posMs + 50 }) {
            let delta = Double(next.timeMs - posMs) / 1000.0
            return max(minSleepSeconds, min(delta, maxPlayingSleepSeconds))
        }
        return 3.0
    }

    /// Decides whether the current refresh pulse should trigger a widget reload.
    /// Widgets receive complete full-line timelines (≤ 80 entries) that advance
    /// natively inside WidgetKit, so only track changes or play/pause flips
    /// need a reload — never mid-song per-line storms that trigger `chronod`
    /// throttling.
    static func widgetReloadDecision(previousTrackKey: String,
                                     previousLine: String,
                                     previousPlaying: Bool,
                                     currentTrackKey: String,
                                     currentLine: String,
                                     currentPlaying: Bool,
                                     elapsedSinceLastReload: TimeInterval) -> (reload: Bool, allSurfaces: Bool) {
        if currentTrackKey != previousTrackKey || currentPlaying != previousPlaying {
            return (true, true)
        }
        return (false, false)
    }
}
