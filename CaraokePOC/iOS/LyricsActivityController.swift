import ActivityKit
import Foundation
import os

/// Ported from DriveVerse `LiveActivityController` (MIT © 2026 Praveet Gupta,
/// see THIRD_PARTY_NOTICES.md), adapted to Caraoke's `LyricSnapshot` model and
/// renamed. This replaces the PoC's original thin start/update/end wrapper.
///
/// One activity spans the whole ride. Track changes update its content;
/// only explicit start/stop requests change its lifecycle.
@MainActor
final class CaraokeActivityController {
    /// Coalesce rapid changes locally. ActivityKit controls actual delivery.
    /// Track changes and play/pause flips always send immediately.
    static let minLineUpdateInterval = SyncEngine.tickInterval

    private static let log = Logger(subsystem: "com.caraoke.poc", category: "activity")

    private var activity: Activity<LyricsActivityAttributes>?
    private var lifecycleTask: Task<Void, Never>?
    private var startSnapshot: LyricSnapshot?
    private var needsTeardown = false
    private var policy = ActivityUpdatePolicy()
    private var throttle = ActivityUpdateThrottle(minInterval: CaraokeActivityController.minLineUpdateInterval)
    private var stateWatcher: Task<Void, Never>?
    private var pendingTask: Task<Void, Never>?
    private var deliveryTask: Task<Void, Never>?
    private var queuedContent: LyricsActivityAttributes.ContentState?
    private var pendingContent: LyricsActivityAttributes.ContentState?
    private var lastSentTrackKey: String?
    private var lastSentIsPlaying: Bool?
    private var nextDeliveryCheck = Date.distantPast
    private var nextStartAttempt = Date.distantPast

    /// Human-readable status for the ride screen. Every path that could
    /// silently prevent the activity from appearing reports here — a no-show
    /// with zero feedback cost us a device-test round-trip (build 4).
    var onDiagnostic: ((String) -> Void)?
    var onAvailabilityChange: ((Bool, String?) -> Void)?

    var isActive: Bool { activity?.activityState == .active }

    private static func canReuse(_ activity: Activity<LyricsActivityAttributes>) -> Bool {
        switch activity.activityState {
        case .active, .pending, .stale: return true
        case .ended, .dismissed: return false
        @unknown default: return false
        }
    }

    /// True when the system-level Live Activities toggle for this app is off
    /// (design state D) — the Home gate banner and "Needs attention" row key
    /// off this.
    var authorizationDenied: Bool {
        !ActivityAuthorizationInfo().areActivitiesEnabled
    }

    init() {}

    /// Single entry point, called on every snapshot change. Gates everything
    /// through policy + throttle. Playback pauses do NOT end the activity
    /// (the passenger may pause at a red light; the paused snapshot keeps the
    /// tile accurate instead). It ends only when Ride Mode stops (endNow) or
    /// the system ends it.
    func sync(snapshot: LyricSnapshot) {
        if startSnapshot != nil { startSnapshot = snapshot }
        guard let activity, Self.canReuse(activity), !needsTeardown else { return }
        // The normal player clock can outlive an intent continuation.
        if Date() >= nextDeliveryCheck { reconcileDelivery() }
        let key = Self.trackKey(for: snapshot)
        guard policy.shouldUpdate(trackKey: key, lineIndex: snapshot.lineIndex, isPlaying: snapshot.isPlaying,
                                  status: snapshot.status.rawValue, currentLine: snapshot.currentLine,
                                  previousLine: snapshot.previousLines.last, nextLine: snapshot.nextLine,
                                  positionMs: snapshot.positionMs) else { return }

        let critical = key != lastSentTrackKey || snapshot.isPlaying != lastSentIsPlaying
        lastSentTrackKey = key
        lastSentIsPlaying = snapshot.isPlaying
        let content = Self.content(from: snapshot)

        switch throttle.decide(critical: critical, now: Date()) {
        case .sendNow:
            cancelPendingUpdate() // superseded by newer content
            submit(content, to: activity)
        case .coalesce(let fireIn):
            pendingContent = content
            armPendingUpdate(after: fireIn, on: activity)
        }
    }

    /// Eager, always-on start: request the Live Activity the moment Ride Mode
    /// turns on, with a placeholder. Lyrics fill in as soon as a song plays —
    /// the user no longer has to play a song BEFORE enabling Ride Mode, and
    /// the tile persists across backgrounding (requesting here happens in the
    /// foreground where Activity.request is allowed).
    func startIdle(explicit: Bool = false) {
        if explicit { nextStartAttempt = .distantPast }
        if let activity {
            if Self.canReuse(activity) { return }
            detach()
        }
        guard startSnapshot == nil, Date() >= nextStartAttempt else { return }
        startSnapshot = LyricSnapshot(
            title: "Ride Mode",
            artist: "",
            currentLine: "Play a song to see lyrics",
            nextLine: nil,
            isPlaying: false,
            progress: 0,
            status: .idle,
            positionMs: 0,
            durationMs: nil,
            lineIndex: nil
        )
        reconcileLifecycle()
    }

    // Never let a slow update finish after a newer seek, pause or track change.
    private func submit(_ content: LyricsActivityAttributes.ContentState, to target: Activity<LyricsActivityAttributes>) {
        queuedContent = content
        guard deliveryTask == nil else { return }
        deliveryTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.activity?.id == target.id, let next = self.queuedContent {
                self.queuedContent = nil
                await target.update(ActivityContent(state: next, staleDate: Self.staleDate(forContent: next)))
            }
            if !Task.isCancelled { self.deliveryTask = nil }
        }
    }

    func flushDelivery() async {
        await pendingTask?.value
        await deliveryTask?.value
    }

    private func armPendingUpdate(after delay: TimeInterval, on activity: Activity<LyricsActivityAttributes>) {
        guard pendingTask == nil else { return } // armed — content already replaced
        pendingTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, let content = self.pendingContent else { return }
            self.pendingContent = nil
            self.pendingTask = nil
            self.throttle.noteSent(now: Date())
            self.submit(content, to: activity)
        }
    }

    private func cancelPendingUpdate() {
        pendingTask?.cancel()
        pendingTask = nil
        pendingContent = nil
    }

    private func reconcileLifecycle() {
        guard lifecycleTask == nil else { return }
        lifecycleTask = Task { [weak self] in
            guard let self else { return }
            defer { self.lifecycleTask = nil }
            while self.needsTeardown || self.startSnapshot != nil {
                if self.needsTeardown {
                    self.needsTeardown = false
                    for activity in Activity<LyricsActivityAttributes>.activities {
                        await activity.end(nil, dismissalPolicy: .immediate)
                    }
                    continue
                }
                await self.beginSession()
            }
        }
    }

    private func beginSession() async {
        let activities = Activity<LyricsActivityAttributes>.activities
        let existing = activities.first { $0.activityState == .active } ?? activities.first(where: Self.canReuse)
        for other in activities where other.id != existing?.id && other.activityState != .dismissed {
            await other.end(nil, dismissalPolicy: .immediate)
            if needsTeardown { return }
        }

        guard !needsTeardown, let snapshot = startSnapshot else { return }
        startSnapshot = nil
        guard !authorizationDenied else {
            onAvailabilityChange?(false, nil)
            return
        }
        if let existing, Self.canReuse(existing) {
            attach(existing, snapshot: snapshot)
            if existing.activityState != .pending {
                submit(Self.content(from: snapshot), to: existing)
                await flushDelivery()
            }
            return
        }
        do {
            let requested = try Activity.request(
                attributes: LyricsActivityAttributes(),
                content: ActivityContent(state: Self.content(from: snapshot),
                                         staleDate: Self.staleDate(for: snapshot, at: Date()))
            )
            onDiagnostic?("Live Activity started (on-device sync)")
            attach(requested, snapshot: snapshot)
        } catch {
            nextStartAttempt = Date().addingTimeInterval(15)
            Self.log.error("Activity.request failed: \(error.localizedDescription, privacy: .public)")
            onAvailabilityChange?(false, "Couldn’t start the Live Activity. Try switching Live Lyrics off and back on.")
        }
    }

    private func attach(_ activity: Activity<LyricsActivityAttributes>, snapshot: LyricSnapshot) {
        self.activity = activity
        watch(activity)
        throttle.noteSent(now: Date())
        let key = Self.trackKey(for: snapshot)
        lastSentTrackKey = key
        lastSentIsPlaying = snapshot.isPlaying
        policy.seed(trackKey: key, lineIndex: snapshot.lineIndex, isPlaying: snapshot.isPlaying,
                    status: snapshot.status.rawValue, currentLine: snapshot.currentLine,
                    previousLine: snapshot.previousLines.last, nextLine: snapshot.nextLine, positionMs: snapshot.positionMs)
        reportState(activity.activityState)
    }

    /// The system can end or dismiss the activity without asking us (user
    /// swipe, system policy). Without this watcher we'd keep "updating" a
    /// corpse while believing everything is fine.
    private func watch(_ requested: Activity<LyricsActivityAttributes>) {
        stateWatcher?.cancel()
        stateWatcher = Task { [weak self] in
            for await state in requested.activityStateUpdates {
                guard !Task.isCancelled, let self, self.activity?.id == requested.id else { return }
                self.reportState(state)
                if state == .stale { self.nextDeliveryCheck = .distantPast }
                if state == .ended || state == .dismissed {
                    // Respect user dismissal until another explicit start.
                    if state == .dismissed { self.nextStartAttempt = .distantFuture }
                    Self.log.warning("activity ended outside the app — reopen Caraoke to restart Ride Mode")
                    self.detach()
                    return
                }
            }
        }
    }

    private func reportState(_ state: ActivityState) {
        switch state {
        case .active: onAvailabilityChange?(true, nil)
        case .pending: onAvailabilityChange?(false, nil)
        case .stale: onAvailabilityChange?(false, "Live Activity is out of date. Keep Caraoke open to refresh it.")
        case .ended, .dismissed: onAvailabilityChange?(false, "Live Activity ended. Switch Live Lyrics off and back on to restart it.")
        @unknown default: onAvailabilityChange?(false, nil)
        }
    }

    func endNow() {
        startSnapshot = nil
        needsTeardown = true
        detach()
        onAvailabilityChange?(false, nil)
        reconcileLifecycle()
    }

    func waitForLifecycle() async {
        await lifecycleTask?.value
    }

    /// Forces the next `sync(snapshot:)` call to emit a fresh `ContentState`
    /// even when the lyric line index hasn't changed (e.g. toggling Bold Lyrics).
    func invalidatePolicy() {
        policy.reset()
    }

    func reconcileDelivery() {
        guard let activity, pendingTask == nil, deliveryTask == nil, Self.canReuse(activity) else { return }
        nextDeliveryCheck = Date().addingTimeInterval(1)
        let content = activity.content.state
        if policy.reconcile(trackKey: "\(content.title)|\(content.artist)", currentLine: content.currentLine,
                            status: content.status ?? "", isPlaying: content.isPlaying,
                            stale: activity.activityState == .stale, now: Date(), previousLine: content.previousLines?.last,
                            nextLine: content.nextLine, positionMs: content.positionMs) {
            Self.log.notice("retrying stale or mismatched activity")
        }
    }

    private func detach() {
        deliveryTask?.cancel()
        deliveryTask = nil
        queuedContent = nil
        stateWatcher?.cancel()
        stateWatcher = nil
        cancelPendingUpdate()
        activity = nil
        policy.reset()
    }

    // MARK: - Internals

    private static func trackKey(for snapshot: LyricSnapshot) -> String {
        "\(snapshot.title)|\(snapshot.artist)"
    }

    private static func content(from snapshot: LyricSnapshot) -> LyricsActivityAttributes.ContentState {
        let safeProgress = snapshot.progress.isFinite ? max(0, min(1, snapshot.progress)) : 0
        let now = Date()
        let startDate: Date?
        let endDate: Date?
        if let dur = snapshot.durationMs, dur > 0 {
            let start = now.addingTimeInterval(-Double(max(0, snapshot.positionMs)) / 1000.0)
            startDate = start
            endDate = start.addingTimeInterval(Double(dur) / 1000.0)
        } else {
            startDate = nil
            endDate = nil
        }
        return LyricsActivityAttributes.ContentState(
            title: snapshot.title,
            artist: snapshot.artist,
            currentLine: snapshot.currentLine,
            currentTranslation: snapshot.currentTranslation,
            previousLines: Array(snapshot.previousLines.suffix(2)),
            nextLine: snapshot.nextLine,
            upcomingLines: Array(snapshot.upcomingLines.prefix(2)),
            isPlaying: snapshot.isPlaying,
            progress: safeProgress,
            status: snapshot.status.rawValue,
            positionMs: snapshot.positionMs,
            durationMs: snapshot.durationMs,
            boldText: UserDefaults.standard.object(forKey: AppearanceSettings.boldTextKey) as? Bool ?? true,
            artworkColorHex: snapshot.artworkColorHex,
            trackStartDate: startDate,
            trackEndDate: endDate
        )
    }

    /// Bounded freshness window so a stalled activity dims visibly instead of
    /// pretending to be live forever. On-device `RefreshLyricsIntent` updates
    /// refresh this on every lyric boundary while playing.
    private static func staleDate(forContent content: LyricsActivityAttributes.ContentState,
                                  at now: Date = Date()) -> Date {
        let grace: TimeInterval
        if content.isPlaying {
            var cap: TimeInterval = 90
            if let duration = content.durationMs, let positionMs = content.positionMs, duration > 0 {
                let remaining = (Double(duration) - Double(positionMs)) / 1000.0
                cap = min(cap, max(remaining + 30, 20))
            }
            grace = cap
        } else {
            grace = 600
        }
        return now.addingTimeInterval(grace)
    }

    private static func staleDate(for snapshot: LyricSnapshot, at now: Date) -> Date {
        staleDate(forContent: content(from: snapshot), at: now)
    }
}
