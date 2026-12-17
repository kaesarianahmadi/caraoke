#if os(iOS)
import AppIntents

/// Ported from DriveVerse `App/DriveModeIntents.swift` (MIT © 2026 Praveet
/// Gupta, see THIRD_PARTY_NOTICES.md), renamed to Caraoke's Ride Mode.
///
/// LiveActivityIntent executes in the app's process — launching it into the
/// background if it isn't running — and is the one context iOS allows
/// Activity.request from without the app being foregrounded. This is the
/// legal background path (the keep-alive alternative driveverse later added
/// — a background location session — is NOT App Store-safe and is deliberate-
/// ly not ported; a store build would use push-updated activities instead).
struct StartRideModeIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Start Ride Mode"
    static let description = IntentDescription(
        "Turns on Ride Mode and starts the lyrics Live Activity for whatever plays next."
    )

    func perform() async throws -> IntentResultContainer<String, Never, Never, Never> {
        await AppModel.shared.startRideSession()
        guard await AppModel.shared.ride.isOn, !Task.isCancelled else { return .result(value: "stopped") }
        let token = await SharedWidgetStore.beginRefreshSession()
        guard token != 0 else { return .result(value: "stopped") }
        return .result(value: String(token), opensIntent: RefreshLyricsIntent(sessionToken: token))
    }
}

struct StopRideModeIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop Ride Mode"
    static let description = IntentDescription(
        "Turns off Ride Mode and ends the lyrics Live Activity."
    )

    func perform() async throws -> some IntentResult {
        await AppModel.shared.stopRideSession()
        return .result()
    }
}

struct CaraokeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartRideModeIntent(),
            phrases: ["Start \(.applicationName) Ride Mode"],
            shortTitle: "Start Ride Mode",
            systemImageName: "car.fill"
        )
        AppShortcut(
            intent: StopRideModeIntent(),
            phrases: ["Stop \(.applicationName) Ride Mode"],
            shortTitle: "Stop Ride Mode",
            systemImageName: "car"
        )
    }
}
#endif
