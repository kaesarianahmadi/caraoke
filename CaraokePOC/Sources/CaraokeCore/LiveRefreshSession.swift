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
    static let minSleepSeconds: Double = 0.35
    static let maxPlayingSleepSeconds: Double = 10.0
    static let pausedPollSeconds: Double = 8.0
    static let idlePollSeconds: Double = 5.0
    /// Minimum spacing between lyric-boundary CarPlay widget reloads so
    /// CarPlay tiles advance smoothly every 3.5–10 s without Build 90's 1 Hz storm.
    static let minCarPlayWidgetIntervalSeconds: Double = 3.5

    /// Seconds until the next lyric boundary (or bounded poll interval).
    /// `payload.trackStartEpochMs` already incorporates `lyricOffsetMs`, so
    /// `WidgetTimelineBuilder.positionMs` is offset-adjusted.
    static func nextWakeDelay(payload: SharedWidgetPayload?,
                              now: Date) -> TimeInterval {
        guard let payload, !payload.title.isEmpty else { return idlePollSeconds }
        guard payload.isPlaying else { return pausedPollSeconds }
        guard !payload.lines.isEmpty else { return 2.0 }

        let posMs = WidgetTimelineBuilder.positionMs(for: payload, now: now)
        if let next = payload.lines.first(where: { $0.timeMs > posMs + 80 }) {
            let delta = Double(next.timeMs - posMs) / 1000.0
            return max(minSleepSeconds, min(delta, maxPlayingSleepSeconds))
        }
        return 3.0
    }

    /// Decides whether the current boundary should emit a CarPlay/Home widget reload.
    /// Track or play-state flips reload all surfaces immediately; lyric line changes
    /// reload ONLY CarPlay lyric tiles (`CaraokeLyricsWidget` + `CaraokeHybridWidget`)
    /// at bounded cadence (Home widgets walk their own baked timelines cleanly).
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
        if currentLine != previousLine, elapsedSinceLastReload >= minCarPlayWidgetIntervalSeconds {
            return (true, false)
        }
        return (false, false)
    }
}
