#if os(iOS)
import AppIntents
import Foundation
import os

/// On-device Live Activity & CarPlay widget sync loop (Dynamic Lyrics
/// `RefreshAppIntent` architecture).
///
/// Runs inside the containing app process as a `LiveActivityIntent`, which
/// grants a non-media RunningBoard assertion so `liveactivitiesd` permits
/// local on-device `Activity.update(...)` calls (bypassing APNs's 240/hr cap
/// and the "only playing background media" rejection) and `chronod` grants
/// budget-exempt CarPlay widget reloads on lyric boundaries.
///
/// Each hop holds a 25-second `ContinuousClock` window, waking at exact lyric
/// boundaries. Uses Apple's iOS 18.2+ / iOS 26 erased continuation container
/// (`IntentResultContainer<String, Never, Never, Never>`, matching Dynamic
/// Lyrics's binary signature): active sessions return `.result(value:opensIntent:)`,
/// while stopped/superseded/cancelled hops return plain `.result(value: "stopped")`
/// — never mutating `result.opensIntent = nil` (Build 90's 35 Hz spin) and never
/// throwing into LinkServices (Build 82's `chronod` crash).
struct RefreshLyricsIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Sync Caraoke Live Lyrics"
    static let isDiscoverable = false

    @Parameter(title: "Session Token", default: 0) var sessionToken: Int

    init() {}

    init(sessionToken: Int) {
        self.sessionToken = sessionToken
    }

    func perform() async throws -> IntentResultContainer<String, Never, Never, Never> {
#if !CARAOKE_WIDGET_EXTENSION
        let log = Logger(subsystem: "com.caraoke.poc", category: "widgetintent")
        guard sessionToken != 0,
              await SharedWidgetStore.isRefreshSessionActive(token: sessionToken) else {
            return .result(value: "stopped")
        }

        let isRideOn = await MainActor.run { AppModel.shared.ride.isOn }
        guard isRideOn else {
            await SharedWidgetStore.endRefreshSession()
            return .result(value: "stopped")
        }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(LiveRefreshSchedule.windowSeconds))
        var lastWidgetTrackKey = ""
        var lastWidgetLine = ""
        var lastWidgetPlaying = false
        var lastWidgetReloadAt = Date.distantPast

        while clock.now < deadline {
            if Task.isCancelled {
                return .result(value: "stopped")
            }
            guard await SharedWidgetStore.isRefreshSessionActive(token: sessionToken) else {
                return .result(value: "stopped")
            }

            let pulse = await MainActor.run { AppModel.shared.ride.pulseFromRefreshIntent() }
            guard pulse.isOn else {
                await SharedWidgetStore.endRefreshSession()
                return .result(value: "stopped")
            }

            let elapsed = Date().timeIntervalSince(lastWidgetReloadAt)
            let decision = LiveRefreshSchedule.widgetReloadDecision(
                previousTrackKey: lastWidgetTrackKey,
                previousLine: lastWidgetLine,
                previousPlaying: lastWidgetPlaying,
                currentTrackKey: pulse.trackKey,
                currentLine: pulse.currentLine,
                currentPlaying: pulse.isPlaying,
                elapsedSinceLastReload: elapsed
            )
            if decision.reload, !pulse.trackKey.isEmpty {
                await SharedWidgetStore.flushWrites()
                let kinds: Set<SharedWidgetStore.Kind> = decision.allSurfaces
                    ? Set(SharedWidgetStore.Kind.allCases)
                    : SharedWidgetStore.Kind.carPlayLyricSurfaces
                SharedWidgetStore.requestReload(
                    reason: decision.allSurfaces ? "intent-track" : "intent-line",
                    kinds: kinds
                )
                lastWidgetTrackKey = pulse.trackKey
                lastWidgetLine = pulse.currentLine
                lastWidgetPlaying = pulse.isPlaying
                lastWidgetReloadAt = Date()
            }

            let delay: TimeInterval
            if let liveDelay = pulse.nextBoundaryDelay {
                delay = liveDelay
            } else {
                let payload = await SharedWidgetStore.read()
                delay = LiveRefreshSchedule.nextWakeDelay(
                    payload: payload,
                    now: Date()
                )
            }
            let wakeAt = min(deadline, clock.now.advanced(by: .seconds(delay)))
            if wakeAt <= clock.now { break }
            do {
                try await clock.sleep(until: wakeAt, tolerance: .milliseconds(50))
            } catch {
                return .result(value: "stopped")
            }
        }

        let stillActive = await SharedWidgetStore.isRefreshSessionActive(token: sessionToken)
        let stillOn = await MainActor.run { AppModel.shared.ride.isOn }
        guard stillActive, stillOn else {
            return .result(value: "stopped")
        }

        log.notice("refresh hop continuing session=\(sessionToken, privacy: .public)")
        return .result(value: String(sessionToken), opensIntent: RefreshLyricsIntent(sessionToken: sessionToken))
#else
        return .result(value: "stopped")
#endif
    }
}
#endif
