#if os(iOS)
import AppIntents
import WidgetKit
import os

/// Resync & transport intents run as `LiveActivityIntent` in the containing
/// app process so they sample the real player (Apple Music or Spotify) AFTER
/// transport commands settle, write fresh state to `SharedWidgetStore`, update
/// the Live Activity locally, and reload widgets under `chronod`'s intent
/// budget exemption.

struct ResyncWidgetIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Resync Caraoke Lyrics"
    static let description = IntentDescription("Refreshes widget and Live Activity lyrics.")

    func perform() async throws -> IntentResultContainer<String, Never, Never, Never> {
        Logger(subsystem: "com.caraoke.poc", category: "widgetintent")
            .notice("resync requested")
#if !CARAOKE_WIDGET_EXTENSION
        let isOn = await MainActor.run { AppModel.shared.ride.isOn }
        guard isOn else {
            // Respect an explicitly stopped ride instead of restarting it.
            await WidgetResync.run()
            return .result(value: "stopped")
        }
        await AppModel.shared.ride.resyncIfRunning()
        await SharedWidgetStore.flushWrites()
        SharedWidgetStore.requestReload(reason: "manual-resync")
        let token = await SharedWidgetStore.beginRefreshSession()
        return .result(value: String(token), opensIntent: RefreshLyricsIntent(sessionToken: token))
#else
        await WidgetResync.run()
        return .result(value: "stopped")
#endif
    }
}

struct PreviousTrackIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Previous Track"
    static let description = IntentDescription("Skips to the previous song.")

    func perform() async throws -> some IntentResult {
        let outcome = await TransportControl.perform(.previous)
        if case .performed = outcome {
            try? await Task.sleep(for: .milliseconds(450))
            await syncAfterTransport(reason: "tap-prev")
        }
        return .result()
    }
}

struct PlayPauseIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let description = IntentDescription("Plays or pauses the current song.")

    func perform() async throws -> some IntentResult {
        let outcome = await TransportControl.perform(.playPause)
        if case .performed = outcome {
            try? await Task.sleep(for: .milliseconds(250))
            await syncAfterTransport(reason: "tap-playpause")
        }
        return .result()
    }
}

struct NextTrackIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Next Track"
    static let description = IntentDescription("Skips to the next song.")

    func perform() async throws -> some IntentResult {
        let outcome = await TransportControl.perform(.next)
        if case .performed = outcome {
            try? await Task.sleep(for: .milliseconds(450))
            await syncAfterTransport(reason: "tap-next")
        }
        return .result()
    }
}

private func syncAfterTransport(reason: String) async {
#if !CARAOKE_WIDGET_EXTENSION
    let isOn = await MainActor.run { AppModel.shared.ride.isOn }
    if isOn {
        await AppModel.shared.ride.resyncIfRunning()
        await SharedWidgetStore.flushWrites()
        SharedWidgetStore.requestReload(reason: reason)
        return
    }
#endif
    await WidgetResync.run()
}
#endif
