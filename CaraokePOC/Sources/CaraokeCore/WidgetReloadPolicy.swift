import Foundation

/// Adaptive CarPlay lyric density mode driven by live WidgetKit render telemetry
/// (inspired by `hsuwillson/CarplayLyrics` `WidgetReloadPolicy`).
///
/// - `.focused`: default centered 3-slot layout (`prev` / active / `next`)
/// - `.verse`: triggered automatically if `chronod` drops consecutive reload
///   requests on CarPlay, expanding upcoming lines so passengers can read ahead
///   smoothly during OS cooldown until renders resume.
enum WidgetDisplayDensity: String, Codable, Equatable, Sendable {
    case focused
    case verse
}

/// Cross-process render telemetry persisted in `telemetry.json` inside the App Group.
struct WidgetRenderTelemetry: Codable, Equatable, Sendable {
    static let empty = Self()

    var renderCount: Int = 0
    var lastRenderEpochMs: Int = 0
    var lastObservedRenderCount: Int = 0
    var droppedStreak: Int = 0
    var verseModeUntilEpochMs: Int = 0
}

enum WidgetReloadPolicy {
    /// Consecutive unrendered lyric reload requests before switching to `.verse`.
    static let droppedThreshold = 3
    /// Duration to hold `.verse` density before probing `.focused` again (2 min).
    static let verseCooldownMs = 120_000

    /// Records a reload request emitted by the app / `RefreshLyricsIntent`.
    /// Only triggers throttle detection once at least one widget render has been
    /// observed (`renderCount > 0`) so uninstalled widgets never trip false alarms.
    static func noteReloadRequested(_ telemetry: inout WidgetRenderTelemetry, nowMs: Int) {
        guard telemetry.renderCount > 0 else { return }
        if telemetry.renderCount > telemetry.lastObservedRenderCount {
            telemetry.lastObservedRenderCount = telemetry.renderCount
            telemetry.droppedStreak = 0
            telemetry.verseModeUntilEpochMs = 0
        } else {
            telemetry.droppedStreak += 1
            if telemetry.droppedStreak >= droppedThreshold {
                telemetry.verseModeUntilEpochMs = max(telemetry.verseModeUntilEpochMs, nowMs + verseCooldownMs)
            }
        }
    }

    /// Records a real `getTimeline` bake inside `CaraokeWidgets`.
    static func noteTimelineRendered(_ telemetry: inout WidgetRenderTelemetry, nowMs: Int) {
        telemetry.renderCount &+= 1
        telemetry.lastRenderEpochMs = nowMs
        telemetry.lastObservedRenderCount = telemetry.renderCount
        telemetry.droppedStreak = 0
        telemetry.verseModeUntilEpochMs = 0
    }

    static func density(for telemetry: WidgetRenderTelemetry, nowMs: Int) -> WidgetDisplayDensity {
        nowMs < telemetry.verseModeUntilEpochMs ? .verse : .focused
    }
}
