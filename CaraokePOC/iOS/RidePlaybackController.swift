import Foundation
import Combine
import UIKit
import WidgetKit
import os

/// Real playback pipeline:
///   AppleMusicSource / SpotifySource → NowPlayingCoordinator → SyncEngine →
///   UI + on-device Live Activity (`RefreshLyricsIntent`) + Widgets.
@MainActor
final class RidePlaybackController: ObservableObject {

    @Published private(set) var currentLine = ""
    @Published private(set) var currentLineIndex: Int? = nil
    @Published private(set) var currentTranslation: String?
    @Published private(set) var previousLines: [String] = []
    @Published private(set) var nextLine: String?
    @Published private(set) var upcomingLines: [String] = []
    @Published private(set) var allLines: [LyricLine] = []
    @Published private(set) var trackTitle = ""
    @Published private(set) var trackArtist = ""
    @Published private(set) var artworkData: Data?
    @Published private(set) var artworkColorHex: String?
    @Published private(set) var appleMusicAuthDenied = false
    @Published private(set) var spotifyNeedsAllowlist = false
    @Published private(set) var isPlayerPlaying = false

    /// Delivered on 4 Hz sync ticks without triggering `objectWillChange` on
    /// parent containers — only leaf clock views observe `PlaybackClock`.
    var onClockTick: ((Int, Int?, LyricStatus) -> Void)?

    var currentSource: MusicSource? { engine.anchor?.source }
    private(set) var lyricState: LyricStatus = .idle

    private let activity: CaraokeActivityController
    private let audioKeeper = RideAudioKeeper()
    private let provider: any LyricsRepository
    private let apple: AppleMusicSource
    let spotifyAuth: SpotifyAuth
    private let spotify: SpotifySource
    private let coordinator: NowPlayingCoordinator
    private let engine: SyncEngine
    private var cancellables: Set<AnyCancellable> = []
    private var isRunning = false
    private var lyricsFetchTask: Task<Void, Never>?
    private var artworkFetchTask: Task<Void, Never>?
    private var lastTrack: LyricTrack?

    /// Tracks wall-clock start anchor to detect genuine user seeks (> 3 s)
    /// and immediately re-anchor widget timelines.
    private var lastTrackedStartMs: Int?
    private var lastTrackedIsPlaying: Bool?
    private let seekThresholdMs = 3000

    private var syncHeartbeatTask: Task<Void, Never>?
    private static let syncDriftThresholdMs = 2000
    private var forceWidgetReload = false

    private var chainedTrack: LyricTrack?
    private var chainedNext: TransportControl.QueuedTrack?
    private var chainTask: Task<Void, Never>?
    private var chainedArtwork: Data?
    private var chainedArtworkHex: String?

    private static let log = Logger(subsystem: "com.caraoke.poc", category: "ride")
    private var pendingWidgetReloadTask: Task<Void, Never>?
    private var pendingReloadKinds: Set<SharedWidgetStore.Kind> = []
    private var lastWidgetReloadDate: Date = .distantPast
    private let minWidgetReloadInterval: TimeInterval = 1.0
    private let widgetReloadDebounce: TimeInterval = 0.2
    private var lastReloadedTrackStartMs = 0

    private struct Bake {
        var coverageEndMs = 0
        var staticWhilePlaying = false
        var stamps: [(dateMs: Int, lineIndex: Int)] = []
    }
    private var pendingBake = Bake()
    private var reloadedBake = Bake()
    private var selfHealFiredCoverageMs = 0
    private var selfHealFiredStatic = false
    private var selfHealFiredDivergence = false
    private var lastWidgetBoldText: Bool?
    private var lastSpotifyRefreshTick: Date = .distantPast
    private var resyncGeneration: UInt64 = 0
    private var playbackGeneration: UInt64 = 0

    init(activity: CaraokeActivityController,
         provider: any LyricsRepository = FallbackLyricsProvider(),
         spotifyAuth: SpotifyAuth? = nil) {
        self.activity = activity
        self.provider = provider
        self.apple = AppleMusicSource()
        self.spotifyAuth = spotifyAuth ?? SpotifyAuth()
        self.spotify = SpotifySource(tokenProvider: self.spotifyAuth)
        self.coordinator = NowPlayingCoordinator(
            applePublisher: apple.statePublisher,
            spotifyPublisher: spotify.statePublisher,
            pin: .auto
        )
        self.engine = SyncEngine()
        spotify.emitIdle()
        wire()
    }

    func start() {
        isRunning = true
        audioKeeper.start()
        apple.start()
        if FeatureFlags.spotifyEnabled {
            spotify.start()
        }
        engine.startTicking()
        startSyncHeartbeat()
        scheduleWidgetReload(reason: "ride-mode-start")
    }

    private var lastWidgetIsPlaying: Bool?
    private var lastWidgetStatus: String?
    private var lastWidgetTrackKey: String?
    private var lastWidgetPausedPositionMs: Int?
    private var lastPlayerPayload: SharedWidgetPayload?
    private var trackStartEpochMs = 0

    func stop() {
        isRunning = false
        resyncGeneration &+= 1
        apple.stop()
        spotify.stop()
        engine.stopTicking()
        syncHeartbeatTask?.cancel()
        syncHeartbeatTask = nil
        pendingWidgetReloadTask?.cancel()
        pendingWidgetReloadTask = nil
        pendingReloadKinds = []
        audioKeeper.stop()
        clearTrack()
        lyricsFetchTask = nil
        artworkFetchTask = nil
        chainTask = nil
        forceWidgetReload = false
        lastWidgetIsPlaying = nil
        lastWidgetStatus = nil
        lastWidgetTrackKey = nil
        lastWidgetPausedPositionMs = nil
        lastPlayerPayload = nil
        trackStartEpochMs = 0
        lastReloadedTrackStartMs = 0
        pendingBake = Bake()
        reloadedBake = Bake()
        selfHealFiredCoverageMs = 0
        selfHealFiredStatic = false
        selfHealFiredDivergence = false
        lastWidgetBoldText = nil
        lastTrackedStartMs = nil
        lastTrackedIsPlaying = nil
        if trackTitle != "" { trackTitle = "" }
        if trackArtist != "" { trackArtist = "" }
        lyricState = .idle
        onClockTick?(0, nil, .idle)
        SharedWidgetStore.write(nil, reloadReason: "ride-mode-stop")
    }

    func setSourcePin(_ pin: SourcePin) {
        coordinator.pin = pin
        if pin != .appleMusic { spotify.pollNow() }
    }

    func setLyricOffsetMs(_ ms: Int) {
        let clamped = max(-5000, min(5000, ms))
        SharedWidgetStore.updateSettings { $0.lyricOffsetMs = clamped }
        engine.setLyricOffsetMs(clamped)
        recordSeekBaseline()
        forceWidgetReload = true
        render(engine.positionSubject.value)
    }

    func ensureRunning() {
        guard isRunning else { return }
        audioKeeper.start()
    }

    /// Drives one on-device refresh pulse from `RefreshLyricsIntent` and returns
    /// the exact delay until the next lyric/word-timed boundary in memory.
    func tickForRefreshIntent() -> TimeInterval? {
        guard isRunning else { return nil }
        audioKeeper.start()
        if coordinator.pin != .spotify {
            apple.refresh()
        }
        // Rescue stalled Spotify polls when the OS suspended background tasks
        // between intent wakes.
        if FeatureFlags.spotifyEnabled,
           coordinator.pin != .appleMusic,
           spotifyAuth.isConnected {
            let now = Date()
            let anchorAge = engine.anchor.map { now.timeIntervalSince($0.capturedAt) } ?? .infinity
            if anchorAge >= 3.5, now.timeIntervalSince(lastSpotifyRefreshTick) >= 3.0 {
                lastSpotifyRefreshTick = now
                Task { [weak self] in _ = await self?.spotify.pollOnce() }
            }
        }
        engine.tick()
        return engine.nextBoundaryDelaySeconds()
    }

    func refreshAppearanceSettings() {
        lastWidgetBoldText = nil
        activity.invalidatePolicy()
        guard isRunning else { return }
        forceWidgetReload = true
        engine.tick()
    }

    func resync() async {
        resyncGeneration &+= 1
        let generation = resyncGeneration
        switch coordinator.pin {
        case .appleMusic:
            apple.refresh()
        case .spotify:
            _ = await spotify.pollOnce()
        case .auto:
            apple.refresh()
            if FeatureFlags.spotifyEnabled { _ = await spotify.pollOnce() }
        }
        guard generation == resyncGeneration, !Task.isCancelled else { return }
        if lastTrack == nil, let anchor = engine.anchor {
            handle(anchor, retryLyrics: true)
            return
        }
        guard engine.anchor != nil else {
            scheduleWidgetReload(reason: "manual-resync")
            return
        }
        recordSeekBaseline()
        forceWidgetReload = true
        engine.tick()
    }

    private func wire() {
        Task { @MainActor [weak self] in
            let offset = await SharedWidgetStore.readSettings().lyricOffsetMs
            self?.engine.setLyricOffsetMs(offset)
        }
        coordinator.statePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in self?.handle(state) }
            .store(in: &cancellables)
        engine.positionSubject
            .sink { [weak self] position in self?.render(position) }
            .store(in: &cancellables)
        apple.authStatusSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                let denied = (status == .denied)
                if self?.appleMusicAuthDenied != denied { self?.appleMusicAuthDenied = denied }
            }
            .store(in: &cancellables)
        spotify.availabilityPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] availability in
                let needs = (availability == .needsAllowlist)
                if self?.spotifyNeedsAllowlist != needs { self?.spotifyNeedsAllowlist = needs }
            }
            .store(in: &cancellables)
    }

    private func handle(_ state: NowPlayingState?, retryLyrics: Bool = false) {
        guard isRunning else { return }
        guard let state else {
            guard let previous = engine.anchor else { return }
            clearTrack()
            trackStartEpochMs = 0
            lastTrackedStartMs = nil
            lastTrackedIsPlaying = nil
            pendingBake = Bake()
            lastPlayerPayload = nil
            if trackTitle != "" { trackTitle = "" }
            if trackArtist != "" { trackArtist = "" }
            lyricState = .idle
            onClockTick?(0, nil, .idle)
            SharedWidgetStore.write(previous.source == .spotify ? .spotifyIdle : nil)
            scheduleWidgetReload(reason: "playback-idle")
            return
        }
        let isNewTrack = engine.anchor?.isSameTrack(as: state) != true
        let shouldFetch = isNewTrack || retryLyrics
        if shouldFetch {
            playbackGeneration &+= 1
            clearTrack()
            lastWidgetPausedPositionMs = nil
            trackStartEpochMs = 0
            lastTrackedStartMs = nil
            lastTrackedIsPlaying = nil
            Self.log.info("track change → \(state.title, privacy: .public)")
            lyricState = .loading
        }
        let gen = playbackGeneration
        engine.apply(state)
        guard shouldFetch else {
            reanchorWidgetOnSeekIfNeeded()
            return
        }
        recordSeekBaseline()

        // Process cover art off the main thread (shared CIContext, zero hitch).
        if let rawData = state.artworkData {
            artworkFetchTask = Task { [weak self] in
                let processed = await Task.detached(priority: .userInitiated) {
                    ArtworkProcessor.processWidgetArtwork(data: rawData)
                }.value
                guard !Task.isCancelled, let self, self.playbackGeneration == gen else { return }
                self.setArtwork(processed)
            }
        } else if let url = state.artworkURL {
            artworkFetchTask = Task { [weak self] in
                guard let artwork = await UIImage.fetchWidgetArtwork(url), !Task.isCancelled else { return }
                guard let self, self.playbackGeneration == gen else { return }
                self.setArtwork(artwork)
            }
        }

        let signature = TrackSignature(
            title: state.title, artist: state.artist,
            album: state.album, durationMs: state.durationMs
        )
        lyricsFetchTask = Task { [weak self] in
            guard let self else { return }
            for attempt in 0..<3 {
                if Task.isCancelled || self.playbackGeneration != gen { return }
                let fetched: LyricTrack?
                do {
                    fetched = try await self.provider.lyrics(for: signature)
                } catch {
                    guard !Task.isCancelled, self.playbackGeneration == gen else { return }
                    if attempt < 2 {
                        try? await Task.sleep(for: .seconds(5))
                        continue
                    }
                    if self.lastTrack == nil {
                        self.lyricState = .noLyrics
                        self.engine.tick()
                    }
                    return
                }
                guard !Task.isCancelled, self.playbackGeneration == gen else { return }
                guard let track = fetched else {
                    if self.lastTrack == nil {
                        self.lyricState = .noLyrics
                        self.engine.tick()
                    }
                    return
                }
                self.lastTrack = track
                self.allLines = track.lines
                self.lyricState = .playing
                let compact = track.compactDisplayLines
                self.engine.setLyrics(
                    compact.map { LRCLine(timeMs: $0.startMs, text: $0.text, translation: $0.translation, endMs: $0.endMs) }
                )
                self.recordSeekBaseline()
                Self.log.info("lyrics landed → \(track.lines.count, privacy: .public) lines (\(compact.count, privacy: .public) compact), widget write follows")
                self.startChainFetch()
                return
            }
        }
    }

    private func clearTrack() {
        lyricsFetchTask?.cancel()
        artworkFetchTask?.cancel()
        chainTask?.cancel()
        engine.apply(nil)
        engine.setLyrics([])
        lastTrack = nil
        chainedTrack = nil
        chainedNext = nil
        chainedArtwork = nil
        chainedArtworkHex = nil
        if artworkData != nil { artworkData = nil }
        if artworkColorHex != nil { artworkColorHex = nil }
        if currentLine != "" { currentLine = "" }
        if currentLineIndex != nil { currentLineIndex = nil }
        if currentTranslation != nil { currentTranslation = nil }
        if !previousLines.isEmpty { previousLines = [] }
        if nextLine != nil { nextLine = nil }
        if !upcomingLines.isEmpty { upcomingLines = [] }
        if !allLines.isEmpty { allLines = [] }
    }

    private func startChainFetch() {
        chainTask?.cancel()
        chainedTrack = nil
        chainedNext = nil
        chainedArtwork = nil
        chainedArtworkHex = nil
        guard engine.anchor?.source == .spotify else { return }
        chainTask = Task { [weak self] in
            guard let self else { return }
            guard let queued = await TransportControl.spotifyNextInQueue(),
                  !Task.isCancelled, queued.durationMs > 0 else { return }
            let signature = TrackSignature(title: queued.title, artist: queued.artist,
                                           album: queued.album, durationMs: queued.durationMs)
            guard let next = try? await self.provider.lyrics(for: signature),
                  !Task.isCancelled, !next.lines.isEmpty else { return }
            let art = await UIImage.fetchWidgetArtwork(queued.artworkURL)
            guard !Task.isCancelled else { return }
            self.chainedNext = queued
            self.chainedTrack = next
            self.chainedArtwork = art?.data
            self.chainedArtworkHex = art?.hex
            Self.log.info("chained next → \(queued.title, privacy: .public) (\(next.lines.count, privacy: .public) lines) art=\(art != nil, privacy: .public)")
            self.forceWidgetReload = true
            self.render(self.engine.positionSubject.value)
        }
    }

    private func recordSeekBaseline() {
        guard let anchor = engine.anchor else { return }
        lastTrackedStartMs = Int(anchor.capturedAt.timeIntervalSince1970 * 1000)
            - anchor.positionMs - engine.lyricOffsetMs
        lastTrackedIsPlaying = anchor.isPlaying
    }

    private func reanchorWidgetOnSeekIfNeeded() {
        guard let anchor = engine.anchor, lastTrack != nil else { return }
        let startEpochMs = Int(anchor.capturedAt.timeIntervalSince1970 * 1000)
            - anchor.positionMs - engine.lyricOffsetMs
        let startMoved = lastTrackedStartMs.map { abs($0 - startEpochMs) > seekThresholdMs } ?? false
        let playingChanged = lastTrackedIsPlaying != anchor.isPlaying
        guard startMoved || playingChanged else { return }
        if !anchor.isPlaying && lastTrackedIsPlaying == false { return }
        lastTrackedStartMs = startEpochMs
        lastTrackedIsPlaying = anchor.isPlaying
        if startMoved {
            forceWidgetReload = true
            render(engine.positionSubject.value)
        }
    }

    /// Renders extrapolated position with strict `!=` deduplication so 4 Hz
    /// clock ticks never trigger unnecessary SwiftUI layout passes.
    private func render(_ position: LyricsPosition?) {
        guard let position else { return }
        let line = position.currentLine ?? ""
        if currentLine != line { currentLine = line }
        let fullIndex = lastTrack?.lineIndex(at: position.positionMs) ?? position.lineIndex
        if currentLineIndex != fullIndex { currentLineIndex = fullIndex }
        if currentTranslation != position.currentTranslation { currentTranslation = position.currentTranslation }
        if previousLines != position.previousLines { previousLines = position.previousLines }
        if nextLine != position.nextLine { nextLine = position.nextLine }
        if upcomingLines != position.upcomingLines { upcomingLines = position.upcomingLines }

        let anchor = engine.anchor
        let state: LyricStatus
        switch lyricState {
        case .loading, .noLyrics:
            state = lyricState
        default:
            state = position.isPlaying ? .playing : .paused
        }
        lyricState = state

        let title = anchor?.title ?? ""
        let artist = anchor?.artist ?? ""
        if trackTitle != title { trackTitle = title }
        if trackArtist != artist { trackArtist = artist }
        if isPlayerPlaying != position.isPlaying { isPlayerPlaying = position.isPlaying }
        onClockTick?(position.positionMs, anchor?.durationMs, state)

        let snapshot = LyricSnapshot(
            title: title,
            artist: artist,
            currentLine: line,
            currentTranslation: position.currentTranslation,
            previousLines: position.previousLines,
            nextLine: position.nextLine,
            upcomingLines: position.upcomingLines,
            isPlaying: position.isPlaying,
            progress: position.trackProgress,
            status: state,
            positionMs: position.positionMs,
            durationMs: anchor?.durationMs,
            lineIndex: position.lineIndex,
            artworkColorHex: artworkColorHex
        )
        activity.sync(snapshot: snapshot)
        syncWidget(snapshot: snapshot)
    }

    private func syncWidget(snapshot: LyricSnapshot) {
        guard let anchor = engine.anchor else { return }
        let trackKey = "\(snapshot.title)|\(snapshot.artist)"
        let trackChanged = trackKey != lastWidgetTrackKey
        let playStateChanged = snapshot.isPlaying != lastWidgetIsPlaying
        let statusChanged = snapshot.status.rawValue != lastWidgetStatus
        let pausedPosition = snapshot.isPlaying ? nil : anchor.positionMs
        let pausedSeek = pausedPosition != lastWidgetPausedPositionMs
        let forced = forceWidgetReload
        guard trackChanged || playStateChanged || statusChanged || pausedSeek || forced else { return }
        forceWidgetReload = false
        lastWidgetTrackKey = trackKey
        lastWidgetIsPlaying = snapshot.isPlaying
        lastWidgetStatus = snapshot.status.rawValue
        lastWidgetPausedPositionMs = pausedPosition

        let boldText = UserDefaults.standard.object(forKey: AppearanceSettings.boldTextKey) as? Bool ?? true
        if boldText != lastWidgetBoldText {
            SharedWidgetStore.updateSettings { $0.boldText = boldText }
            lastWidgetBoldText = boldText
        }

        if snapshot.isPlaying || trackStartEpochMs == 0 || playStateChanged || pausedSeek || forced {
            trackStartEpochMs = Int(anchor.capturedAt.timeIntervalSince1970 * 1000)
                - anchor.positionMs - engine.lyricOffsetMs
        }

        // Widgets receive full lines so an entire song fits inside WidgetKit's
        // 80-entry timeline cap and 4×4 / 2×4 widgets display complete natural lines.
        var widgetLines = lastTrack?.lines.map {
            SharedLyricLine(timeMs: $0.startMs, text: $0.text, translation: $0.translation)
        } ?? []
        let spanMs = snapshot.durationMs ?? 0
        var nextStartMs = 0
        var nextDurationMs = 0
        var nextTitle = ""
        var nextArtist = ""
        if let chained = chainedTrack, let queued = chainedNext,
           spanMs > 0, queued.durationMs > 0,
           let lastLine = widgetLines.last, lastLine.timeMs < spanMs {
            widgetLines += chained.lines.map {
                SharedLyricLine(timeMs: spanMs + $0.startMs, text: $0.text, translation: $0.translation)
            }
            nextStartMs = spanMs
            nextDurationMs = queued.durationMs
            nextTitle = queued.title
            nextArtist = queued.artist
        }

        let payload = SharedWidgetPayload(
            title: snapshot.title,
            artist: snapshot.artist,
            album: anchor.album,
            currentLine: snapshot.currentLine,
            currentTranslation: snapshot.currentTranslation,
            previousLines: snapshot.previousLines,
            nextLine: snapshot.nextLine,
            upcomingLines: snapshot.upcomingLines,
            isPlaying: snapshot.isPlaying,
            progress: snapshot.progress,
            status: snapshot.status.rawValue,
            trackStartEpochMs: trackStartEpochMs,
            durationMs: snapshot.durationMs ?? 0,
            lines: widgetLines,
            artworkData: artworkData,
            artworkColorHex: artworkColorHex,
            source: anchor.source.rawValue,
            resyncingUntilMs: 0,
            nextStartMs: nextStartMs,
            nextDurationMs: nextDurationMs,
            nextTitle: nextTitle,
            nextArtist: nextArtist,
            nextArtworkData: chainedArtwork,
            nextArtworkColorHex: chainedArtworkHex,
            generation: playbackGeneration,
            observedAtEpochMs: Int(Date().timeIntervalSince1970 * 1000)
        )
        SharedWidgetStore.write(payload)

        let baked = WidgetTimelineBuilder.entries(for: payload, now: Date(), includeOutro: true)
        var stamps: [(dateMs: Int, lineIndex: Int)] = []
        for entry in baked {
            if let index = entry.lineIndex, (0..<widgetLines.count).contains(index) {
                stamps.append((dateMs: Int(entry.date.timeIntervalSince1970 * 1000), lineIndex: index))
            }
        }
        pendingBake = Bake(
            coverageEndMs: baked.count > 1
                ? Int((baked.last?.date ?? Date()).timeIntervalSince1970 * 1000)
                : 0,
            staticWhilePlaying: payload.isPlaying && !payload.lines.isEmpty && baked.count == 1,
            stamps: stamps
        )

        var causes: [String] = []
        if forced { causes.append("forced") }
        if playStateChanged { causes.append("playstate") }
        if statusChanged { causes.append("status") }
        if pausedSeek, !playStateChanged { causes.append("paused-seek") }
        var kinds = SharedWidgetStore.Kind.lyricSurfaces
        if pausedSeek || lastPlayerPayload?.hasSamePlayerTimeline(as: payload) != true {
            lastPlayerPayload = payload
            kinds.insert(.player)
        }
        scheduleWidgetReload(reason: causes.joined(separator: "+"), kinds: kinds)
        Self.log.notice("widget reload scheduled: lines=\(widgetLines.count, privacy: .public) chain=\(nextStartMs, privacy: .public) forced=\(forced, privacy: .public)")
    }

    private func scheduleWidgetReload(reason: String, kinds: Set<SharedWidgetStore.Kind> = Set(SharedWidgetStore.Kind.allCases)) {
        pendingReloadKinds.formUnion(kinds)
        pendingWidgetReloadTask?.cancel()
        pendingWidgetReloadTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .seconds(self.widgetReloadDebounce))
            guard !Task.isCancelled else { return }

            let elapsed = Date().timeIntervalSince(self.lastWidgetReloadDate)
            if elapsed < self.minWidgetReloadInterval {
                let remaining = self.minWidgetReloadInterval - elapsed
                try? await Task.sleep(for: .seconds(remaining))
                guard !Task.isCancelled else { return }
            }

            await SharedWidgetStore.flushWrites()
            guard !Task.isCancelled else { return }
            self.lastWidgetReloadDate = Date()
            self.pendingWidgetReloadTask = nil
            self.lastReloadedTrackStartMs = self.trackStartEpochMs
            self.reloadedBake = self.pendingBake
            let kinds = self.pendingReloadKinds
            self.pendingReloadKinds.removeAll()
            SharedWidgetStore.requestReload(reason: reason, kinds: kinds)
            Self.log.notice("widget reload executed (coalesced) reason=\(reason, privacy: .public)")
        }
    }

    private func setArtwork(_ artwork: (data: Data, hex: String?)?) {
        guard let artwork else { return }
        if artworkData != artwork.data { artworkData = artwork.data }
        if artworkColorHex != artwork.hex { artworkColorHex = artwork.hex }
        activity.invalidatePolicy()
        forceWidgetReload = true
        render(engine.positionSubject.value)
    }

    private func startSyncHeartbeat() {
        syncHeartbeatTask?.cancel()
        syncHeartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self, let anchor = self.engine.anchor, anchor.isPlaying else { continue }
                self.selfHealWidgetTimeline()
                let engineStartMs = Int(anchor.capturedAt.timeIntervalSince1970 * 1000)
                    - anchor.positionMs - self.engine.lyricOffsetMs
                let widgetStartMs = self.lastReloadedTrackStartMs
                guard widgetStartMs > 0 else { continue }
                if abs(engineStartMs - widgetStartMs) > Self.syncDriftThresholdMs {
                    self.forceWidgetReload = true
                    Self.log.notice("widget anchor stale by \(engineStartMs - widgetStartMs, privacy: .public)ms → forcing widget reload")
                    self.render(self.engine.positionSubject.value)
                }
            }
        }
    }

    private func selfHealWidgetTimeline() {
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        let bake = reloadedBake
        if !bake.staticWhilePlaying { selfHealFiredStatic = false }
        let shownLine = bake.stamps.last(where: { $0.dateMs <= nowMs })?.lineIndex ?? -1
        let diverged = abs((currentLineIndex ?? -1) - shownLine) > 1
        if !diverged { selfHealFiredDivergence = false }

        let cause: String
        if bake.coverageEndMs > 0, nowMs >= bake.coverageEndMs - 10_000,
           selfHealFiredCoverageMs != bake.coverageEndMs {
            selfHealFiredCoverageMs = bake.coverageEndMs
            cause = "coverage end at \(bake.coverageEndMs - nowMs)ms"
        } else if bake.staticWhilePlaying, !selfHealFiredStatic {
            selfHealFiredStatic = true
            cause = "static entry while playing"
        } else if diverged, !selfHealFiredDivergence {
            selfHealFiredDivergence = true
            cause = "line divergence app \(currentLineIndex ?? -1) vs tile \(shownLine)"
        } else {
            return
        }
        Self.log.notice("widget self-heal: \(cause, privacy: .public) → reload")
        scheduleWidgetReload(reason: "selfheal-\(cause)", kinds: SharedWidgetStore.Kind.lyricSurfaces)
    }
}
