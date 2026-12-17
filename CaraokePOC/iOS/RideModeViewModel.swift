import SwiftUI
import Combine
import os
import UIKit

/// Isolated playback clock so progress bars and rolling
/// timers update smoothly without invalidating full `HomeView` / `LyricsPageView` trees.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published private(set) var positionMs: Int = 0
    @Published private(set) var durationMs: Int?

    var progress: Double {
        guard let durationMs, durationMs > 0 else { return 0 }
        return max(0, min(1, Double(positionMs) / Double(durationMs)))
    }

    func update(positionMs: Int, durationMs: Int?) {
        if self.positionMs != positionMs { self.positionMs = positionMs }
        if self.durationMs != durationMs { self.durationMs = durationMs }
    }

    func reset() {
        update(positionMs: 0, durationMs: nil)
    }
}

/// The ride controller: owns Ride Mode state, cached artwork/palette, and Live Activity.
@MainActor
final class RideModeViewModel: ObservableObject {

    static let useSimulatedPlayback = false

    @Published private(set) var isOn = false
    @Published private(set) var hasActiveActivity = false
    @Published private(set) var liveActivityIssue: String?
    @Published private(set) var elapsedMs = 0
    @Published private(set) var currentLine = ""
    @Published private(set) var currentLineIndex: Int? = nil
    @Published private(set) var currentTranslation: String?
    @Published private(set) var previousLines: [String] = []
    @Published private(set) var nextLine: String?
    @Published private(set) var upcomingLines: [String] = []
    @Published private(set) var allLines: [LyricLine] = []
    @Published private(set) var trackTitle = ""
    @Published private(set) var trackArtist = ""
    @Published private(set) var lyricStatus: LyricStatus = .idle
    @Published private(set) var artworkData: Data?
    @Published private(set) var artworkImage: UIImage?
    @Published private(set) var artworkColorHex: String?
    @Published private(set) var artworkPalette: ArtworkPalette = .stageDefault
    @Published private(set) var appleMusicAuthDenied = false
    @Published private(set) var spotifyNeedsAllowlist = false
    @Published private(set) var isPlayerPlaying = false
    @Published private(set) var lyricOffsetMs: Int = 0

    /// Observed only by progress bars and rolling time readouts.
    let clock = PlaybackClock()

    var positionMs: Int { clock.positionMs }
    var durationMs: Int? { clock.durationMs }
    var progress: Double { clock.progress }

    public enum ActiveMusicSource: String {
        case appleMusic
        case spotify
        case auto
    }

    @Published public var activeSource: ActiveMusicSource = {
        let saved = UserDefaults.standard.string(forKey: "caraoke_active_music_source")
        return ActiveMusicSource(rawValue: saved ?? "") ?? .appleMusic
    }() {
        didSet {
            UserDefaults.standard.set(activeSource.rawValue, forKey: "caraoke_active_music_source")
            switch activeSource {
            case .spotify:
                realPlayback.setSourcePin(.spotify)
            case .appleMusic:
                realPlayback.setSourcePin(.appleMusic)
            case .auto:
                realPlayback.setSourcePin(.auto)
            }
        }
    }

    var appleMusicConnected: Bool {
        switch activeSource {
        case .appleMusic: return true
        case .spotify: return false
        case .auto: return !spotifyConnected
        }
    }

    var spotifyConnected: Bool {
        guard spotifyAuth.isConnected else { return false }
        switch activeSource {
        case .spotify: return true
        case .appleMusic: return false
        case .auto: return realPlayback.currentSource == .spotify
        }
    }

    func selectMusicSource(_ source: ActiveMusicSource) {
        activeSource = source
        let typeStr: String
        switch source {
        case .auto: typeStr = "auto"
        case .spotify: typeStr = "spotify"
        case .appleMusic: typeStr = "apple_music"
        }
        Analytics.signal("playback_source", parameters: ["type": typeStr])
    }

    let spotifyAuth = SpotifyAuth()

    var liveActivityGateMessage: String? {
        guard activity.authorizationDenied else { return nil }
        return "Live Lyrics is off"
    }

    private static let rideModeKey = "caraoke_ride_mode"
    private var playbackStarted = false
    private var rideModel = RideModeModel()
    private let track = DemoLyrics.track
    private let activity = CaraokeActivityController()
    private var clockTask: Task<Void, Never>?
    private var artworkDecodeTask: Task<Void, Never>?
    private lazy var realPlayback = RidePlaybackController(activity: activity, spotifyAuth: spotifyAuth)
    private var playbackCancellables: Set<AnyCancellable> = []
    private var authCancellables: Set<AnyCancellable> = []

    private let tickInterval: Duration = .seconds(1)

    var isPlaying: Bool { isOn }
    var isPlaybackActive: Bool { isPlayerPlaying || lyricStatus == .playing }

    func adjustLyricOffset(by deltaMs: Int) {
        let next = max(-5000, min(5000, lyricOffsetMs + deltaMs))
        guard next != lyricOffsetMs else { return }
        lyricOffsetMs = next
        realPlayback.setLyricOffsetMs(next)
    }

    func setLyricOffset(to ms: Int) {
        let clamped = max(-5000, min(5000, ms))
        guard clamped != lyricOffsetMs else { return }
        lyricOffsetMs = clamped
        realPlayback.setLyricOffsetMs(clamped)
    }

    func resetLyricOffset() {
        setLyricOffset(to: 0)
    }

    func transport(_ action: TransportAction) async {
        let source: String?
        switch activeSource {
        case .spotify: source = "spotify"
        case .appleMusic: source = "appleMusic"
        case .auto: source = nil
        }
        let outcome = await TransportControl.perform(action, source: source, isPlaying: isPlaybackActive)
        switch outcome {
        case .failed(let msg), .noActivePlayer(let msg):
            transportError = msg
        case .performed:
            transportError = nil
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { await resyncIfRunning() }
        }
    }

    @Published var transportError: String?
    var totalRideMs: Int { rideModel.totalRideMs }

    init() {
        activity.onDiagnostic = { message in
            Logger(subsystem: "com.caraoke.poc", category: "ride").notice("\(message, privacy: .public)")
        }
        activity.onAvailabilityChange = { [weak self] isActive, issue in
            guard let self else { return }
            if self.hasActiveActivity != isActive { self.hasActiveActivity = isActive }
            if self.liveActivityIssue != issue { self.liveActivityIssue = issue }
        }
        spotifyAuth.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &authCancellables)

        bindPlayback()
        isOn = UserDefaults.standard.bool(forKey: Self.rideModeKey)
        Task { @MainActor [weak self] in
            let offset = await SharedWidgetStore.readSettings().lyricOffsetMs
            self?.lyricOffsetMs = offset
            self?.realPlayback.setLyricOffsetMs(offset)
        }
    }

    private func bindPlayback() {
        realPlayback.onClockTick = { [weak self] positionMs, durationMs, status in
            guard let self, self.isOn else { return }
            self.clock.update(positionMs: positionMs, durationMs: durationMs)
            if self.lyricStatus != status { self.lyricStatus = status }
        }

        realPlayback.$currentLine
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] val in
                guard let self, self.isOn, self.currentLine != val else { return }
                self.currentLine = val
            }
            .store(in: &playbackCancellables)

        realPlayback.$currentLineIndex
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] val in
                guard let self, self.isOn, self.currentLineIndex != val else { return }
                self.currentLineIndex = val
            }
            .store(in: &playbackCancellables)

        realPlayback.$currentTranslation
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] val in
                guard let self, self.isOn, self.currentTranslation != val else { return }
                self.currentTranslation = val
            }
            .store(in: &playbackCancellables)

        realPlayback.$previousLines
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] val in
                guard let self, self.isOn, self.previousLines != val else { return }
                self.previousLines = val
            }
            .store(in: &playbackCancellables)

        realPlayback.$nextLine
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] val in
                guard let self, self.isOn, self.nextLine != val else { return }
                self.nextLine = val
            }
            .store(in: &playbackCancellables)

        realPlayback.$upcomingLines
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] val in
                guard let self, self.isOn, self.upcomingLines != val else { return }
                self.upcomingLines = val
            }
            .store(in: &playbackCancellables)

        realPlayback.$allLines
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] val in
                guard let self, self.isOn, self.allLines != val else { return }
                self.allLines = val
            }
            .store(in: &playbackCancellables)

        realPlayback.$trackTitle
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] val in
                guard let self, self.isOn, self.trackTitle != val else { return }
                self.trackTitle = val
            }
            .store(in: &playbackCancellables)

        realPlayback.$trackArtist
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] val in
                guard let self, self.isOn, self.trackArtist != val else { return }
                self.trackArtist = val
            }
            .store(in: &playbackCancellables)

        realPlayback.$artworkData
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] val in
                guard let self else { return }
                self.updateArtwork(data: val, hex: self.realPlayback.artworkColorHex)
            }
            .store(in: &playbackCancellables)

        realPlayback.$artworkColorHex
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] val in
                guard let self, self.artworkColorHex != val else { return }
                self.artworkColorHex = val
                if self.artworkImage == nil {
                    self.artworkPalette = ArtworkPalette.fallback(hex: val)
                }
            }
            .store(in: &playbackCancellables)

        realPlayback.$appleMusicAuthDenied
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] val in
                guard let self, self.appleMusicAuthDenied != val else { return }
                self.appleMusicAuthDenied = val
            }
            .store(in: &playbackCancellables)

        realPlayback.$spotifyNeedsAllowlist
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] val in
                guard let self, self.spotifyNeedsAllowlist != val else { return }
                self.spotifyNeedsAllowlist = val
            }
            .store(in: &playbackCancellables)

        realPlayback.$isPlayerPlaying
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] val in
                guard let self, self.isPlayerPlaying != val else { return }
                self.isPlayerPlaying = val
            }
            .store(in: &playbackCancellables)
    }

    private func updateArtwork(data: Data?, hex: String?) {
        artworkDecodeTask?.cancel()
        if artworkData != data { artworkData = data }
        guard let data, !data.isEmpty else {
            if artworkImage != nil { artworkImage = nil }
            let fallback = ArtworkPalette.fallback(hex: hex)
            if artworkPalette != fallback { artworkPalette = fallback }
            return
        }
        artworkDecodeTask = Task { [weak self] in
            let extracted = await Task.detached(priority: .userInitiated) {
                ArtworkProcessor.decodeAndExtract(data: data, fallbackHex: hex)
            }.value
            guard !Task.isCancelled, let self, self.artworkData == data else { return }
            if let extracted {
                self.artworkImage = extracted.image
                if self.artworkPalette != extracted.palette {
                    self.artworkPalette = extracted.palette
                }
            }
        }
    }

    func resetStats() {
        rideModel.resetStats()
    }

    func startRide() {
        guard !isOn else {
            ensureActivity(explicit: true)
            return
        }
        isOn = true
        Analytics.signal("ride_started")
        UserDefaults.standard.set(true, forKey: Self.rideModeKey)
        elapsedMs = 0
        rideModel.start(at: 0)
        activity.startIdle(explicit: true)
        if Self.useSimulatedPlayback {
            startDemoClock()
        } else {
            startRealPlayback()
            playbackStarted = true
        }
    }

    func ensureActivity(explicit: Bool = false) {
        guard isOn else { return }
        if !Self.useSimulatedPlayback {
            if !playbackStarted {
                startRealPlayback()
                playbackStarted = true
            } else {
                realPlayback.ensureRunning()
            }
        }
        guard !activity.isActive else { return }
        activity.startIdle(explicit: explicit)
    }

    func resumeRide() async {
        guard isOn else { return }
        if !playbackStarted { seedFromSharedPayload() }
        ensureActivity()
        await waitForActivityLifecycle()
        guard isOn, !Task.isCancelled else { return }
        await realPlayback.resumePlayback()
        await activity.flushDelivery()
    }

    private(set) var lastRefreshPulse: Date?

    func pulseFromRefreshIntent() async -> TimeInterval? {
        guard isOn else { return nil }
        ensureActivity()
        await waitForActivityLifecycle()
        guard isOn, !Task.isCancelled else { return nil }
        lastRefreshPulse = Date()
        let delay = realPlayback.tickForRefreshIntent()
        await activity.flushDelivery()
        return delay
    }

    func resyncIfRunning() async {
        guard isOn else { return }
        ensureActivity()
        await waitForActivityLifecycle()
        guard isOn, !Self.useSimulatedPlayback else { return }
        await realPlayback.resync()
        await activity.flushDelivery()
    }

    func refreshAppearanceSettings() {
        activity.invalidatePolicy()
        guard isOn, !Self.useSimulatedPlayback else { return }
        realPlayback.refreshAppearanceSettings()
    }

    func seedFromSharedPayload() {
        guard trackTitle.isEmpty else { return }
        Task { [weak self] in
            guard let payload = await SharedWidgetStore.read(), !payload.title.isEmpty,
                  !WidgetTimelineBuilder.isExpired(payload: payload, now: Date()),
                  let self, self.isOn, self.trackTitle.isEmpty,
                  self.activeSource == .auto || self.activeSource.rawValue == payload.source else { return }
            self.seed(from: payload)
        }
    }

    private func seed(from payload: SharedWidgetPayload) {
        guard let entry = WidgetTimelineBuilder.entries(for: payload, now: Date(), limit: 1, includeOutro: true).first else { return }
        trackTitle = entry.isNextTrack ? payload.nextTitle : payload.title
        trackArtist = entry.isNextTrack ? payload.nextArtist : payload.artist
        currentLine = entry.currentLine
        previousLines = entry.previousLines
        nextLine = entry.nextLine
        upcomingLines = entry.upcomingLines
        let duration = entry.isNextTrack ? payload.nextDurationMs : payload.durationMs
        let position = payload.isPlaying ? WidgetTimelineBuilder.positionMs(for: payload, now: Date())
            - (entry.isNextTrack ? payload.nextStartMs : 0) - lyricOffsetMs : Int(payload.progress * Double(duration))
        clock.update(positionMs: max(0, position), durationMs: duration > 0 ? duration : nil)
        let cover = payload.cover(forChainedEntry: entry.isNextTrack)
        artworkColorHex = cover.hex
        updateArtwork(data: cover.data, hex: cover.hex)
        lyricStatus = LyricStatus(raw: payload.status) ?? .idle
    }

    func stopRide() {
        lastRefreshPulse = nil
        activity.endNow()
        guard isOn else { return }
        isOn = false
        UserDefaults.standard.set(false, forKey: Self.rideModeKey)
        playbackStarted = false
        rideModel.stop(at: elapsedMs)
        clockTask?.cancel()
        clockTask = nil
        artworkDecodeTask?.cancel()
        artworkDecodeTask = nil
        if !Self.useSimulatedPlayback {
            realPlayback.stop()
        }
        trackTitle = ""
        trackArtist = ""
        currentLine = ""
        currentLineIndex = nil
        previousLines = []
        nextLine = nil
        upcomingLines = []
        allLines = []
        clock.reset()
        lyricStatus = .idle
        artworkData = nil
        artworkImage = nil
        artworkColorHex = nil
        artworkPalette = .stageDefault
    }

    func waitForActivityLifecycle() async {
        await activity.waitForLifecycle()
    }

    private func startDemoClock() {
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: self?.tickInterval ?? .seconds(1))
                guard let self else { return }
                self.elapsedMs += 1000
                self.pushSnapshot()
            }
        }
        pushSnapshot()
    }

    private func startRealPlayback() {
        switch activeSource {
        case .spotify: realPlayback.setSourcePin(.spotify)
        case .appleMusic: realPlayback.setSourcePin(.appleMusic)
        case .auto: realPlayback.setSourcePin(.auto)
        }
        realPlayback.start()
    }

    private func pushSnapshot() {
        let snapshot = LyricSnapshotBuilder.snapshot(
            track: track,
            title: DemoLyrics.title,
            artist: DemoLyrics.artist,
            positionMs: elapsedMs,
            isPlaying: isPlaying
        )
        currentLine = snapshot.currentLine
        nextLine = snapshot.nextLine
        activity.sync(snapshot: snapshot)
    }
}
