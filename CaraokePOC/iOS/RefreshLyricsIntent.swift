#if os(iOS)
import AppIntents
import Foundation
import os

/// Each dispatch samples live playback. iOS may suspend or cancel the intent;
/// only a still-current ride can request a continuation after the sleep.
struct RefreshLyricsIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Sync Caraoke Live Lyrics"
    static let isDiscoverable = false

    @Parameter(title: "Session Token", default: 0) var sessionToken: Int

    init() {}
    init(sessionToken: Int) { self.sessionToken = sessionToken }

#if !CARAOKE_WIDGET_EXTENSION
    @MainActor static func continuation() async -> IntentResultContainer<String, Never, Never, Never> {
        guard AppModel.shared.ride.isOn, !Task.isCancelled else { return .result(value: "stopped") }
        let token = await SharedWidgetStore.beginRefreshSession()
        guard token != 0, AppModel.shared.ride.isOn else { return .result(value: "stopped") }
        return .result(value: String(token), opensIntent: RefreshLyricsIntent(sessionToken: token))
    }
#endif

    func perform() async throws -> IntentResultContainer<String, Never, Never, Never> {
#if !CARAOKE_WIDGET_EXTENSION
        let log = Logger(subsystem: "com.caraoke.poc", category: "widgetintent")
        // Keep a bounded window so a rapid chorus cannot start one intent per word.
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(8))
        log.notice("refresh window entered")
        repeat {
            let sampledAt = clock.now
            guard !Task.isCancelled, await SharedWidgetStore.isRefreshSessionActive(token: sessionToken),
                  let delay = await AppModel.shared.ride.pulseFromRefreshIntent() else {
                return .result(value: "stopped")
            }
            do {
                try await clock.sleep(until: min(deadline, sampledAt.advanced(by: .seconds(delay))))
            } catch {
                log.notice("refresh window cancelled")
                return .result(value: "stopped")
            }
        } while clock.now < deadline

        guard await SharedWidgetStore.isRefreshSessionActive(token: sessionToken),
              await AppModel.shared.ride.isOn, !Task.isCancelled else {
            return .result(value: "stopped")
        }
        return .result(value: String(sessionToken), opensIntent: RefreshLyricsIntent(sessionToken: sessionToken))
#else
        return .result(value: "stopped")
#endif
    }
}
#endif
