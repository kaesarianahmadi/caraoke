import SwiftUI
import WidgetKit
import os

// MARK: - Timeline Entry

/// One rendered lyric state. Built by `WidgetTimelineBuilder` (CaraokeCore)
/// from the shared payload, so the widget advances line by line on its own
/// schedule without needing the app to poke it.
struct CaraokeWidgetEntry: TimelineEntry {
    let date: Date
    let lineIndex: Int?
    let currentLine: String
    let previousLines: [String]
    let nextLine: String?
    let upcomingLines: [String]
    let progress: Double
    let title: String
    let artist: String
    let isPlaying: Bool
    let status: LyricStatus
    let artworkData: Data?
    let artworkColorHex: String?
    /// Cover opacity for this entry — below 1 while a resync pulses.
    let resyncPulse: Double
    let settings: SharedWidgetSettings
    var density: WidgetDisplayDensity = .focused
    /// Diagnostics burned into the rendered tile. Nil unless the tester turned
    /// on `SharedWidgetSettings.debugStamp`. Read it off the car screen to tell
    /// a short bake from a stalled CarPlay from reload churn — see the doc
    /// comment on `WidgetDebugStamp` for what each reading means.
    let debugStamp: WidgetDebugStamp?
}

/// Values captured at bake time, rendered into a corner of the tile.
///
/// Every field is computed when the timeline is *built*, never inside a view
/// body — a view body runs when the system archives the entry, not when it is
/// displayed, so a live clock there would read as permanently fresh.
struct WidgetDebugStamp {
    /// Position of this entry in the bake, 0-based.
    let index: Int
    let total: Int
    /// The entry's own schedule date — what WidgetKit compares against the
    /// clock to decide when to show it.
    let entryDate: Date
    /// When the timeline containing this entry was built.
    let builtAt: Date
    /// The playback anchor the bake was derived from, as epoch millis. The
    /// only field the screen does not show: it is for correlating against the
    /// app's log, not for reading in a photo.
    let anchorMs: Int
    /// How stale that anchor already was when the bake happened.
    let anchorAgeSec: TimeInterval

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// One line, legible in a photograph of the car screen: which entry of
    /// how many, when it was scheduled to appear, when the bake happened, and
    /// how old the anchor was. Wall-clock times, not epoch — a human reads
    /// this off a photo, and the sub-second correlation lives in the log.
    var line: String {
        "\(index + 1)/\(total) e\(Self.clock.string(from: entryDate)) b\(Self.clock.string(from: builtAt)) -\(Int(anchorAgeSec))s"
    }

    /// Millisecond-precision form for log lines, where the stamp has to line
    /// up with the app's reload requests.
    var logLine: String {
        let entryMs = Int(entryDate.timeIntervalSince1970 * 1000)
        let builtMs = Int(builtAt.timeIntervalSince1970 * 1000)
        return "\(index + 1)/\(total) entryMs=\(entryMs) builtMs=\(builtMs) anchorMs=\(anchorMs) anchorAgeSec=\(Int(anchorAgeSec))"
    }
}

// MARK: - Timeline Provider

struct CaraokeWidgetProvider: TimelineProvider {
    var playerOnly = false

    /// Boundary diagnostics. Readable on device with Console.app (or
    /// `log collect --predicate 'subsystem == "com.caraoke.poc"'`), which is
    /// the only way to tell "the app stopped reloading" apart from "the reload
    /// was throttled" — they look identical on screen and need different fixes.
    private static let log = Logger(subsystem: "com.caraoke.poc", category: "widget")

    func placeholder(in context: Context) -> CaraokeWidgetEntry {
        CaraokeWidgetEntry(
            date: Date(),
            lineIndex: nil,
            currentLine: "Play a song to see lyrics",
            previousLines: ["Sing along in real time"],
            nextLine: "Synced for CarPlay & Lock Screen",
            upcomingLines: [
                "Ultra-low latency lyric engine",
                "Works with Spotify and Apple Music"
            ],
            progress: 0.35,
            title: "Caraoke",
            artist: "Live Lyrics",
            isPlaying: false,
            status: .idle,
            artworkData: nil,
            artworkColorHex: nil,
            resyncPulse: 1,
            settings: SharedWidgetSettings(),
            debugStamp: nil
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (CaraokeWidgetEntry) -> Void) {
        Task {
            let settings = await SharedWidgetStore.readSettings()
            let empty = { context.isPreview ? placeholder(in: context) : idleEntry(settings: settings) }
            guard let payload = await SharedWidgetStore.read(), !payload.title.isEmpty else {
                completion(empty())
                return
            }
            let now = Date()
            let entries = playerOnly ? WidgetTimelineBuilder.playerEntries(for: payload, now: now)
                : WidgetTimelineBuilder.entries(for: payload, now: now, limit: 1)
            completion(entries.first.map { entry(from: $0, payload: payload, settings: settings) } ?? empty())
        }
    }

    private func idleEntry(settings: SharedWidgetSettings) -> CaraokeWidgetEntry {
        CaraokeWidgetEntry(date: Date(), lineIndex: nil, currentLine: "Play a song to see lyrics",
                           previousLines: [], nextLine: nil, upcomingLines: [], progress: 0,
                           title: "", artist: "", isPlaying: false, status: .idle, artworkData: nil,
                           artworkColorHex: nil, resyncPulse: 1, settings: settings,
                           debugStamp: nil)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CaraokeWidgetEntry>) -> Void) {
        Task {
            let settings = await SharedWidgetStore.readSettings()
            let density: WidgetDisplayDensity
            if !playerOnly {
                density = await SharedWidgetStore.readDisplayDensity()
                await SharedWidgetStore.recordTimelineRendered()
            } else {
                density = .focused
            }
            guard let payload = await SharedWidgetStore.read() else {
                completion(idleTimeline(retry: false, settings: settings))
                return
            }
            // An expired track, stuck loading payload, or idle Spotify session can repair itself.
            let stuckLoading = payload.status == LyricStatus.loading.rawValue && payload.lines.isEmpty
            guard payload.title.isEmpty || stuckLoading || WidgetTimelineBuilder.isExpired(payload: payload, now: Date()) else {
                completion(timeline(for: payload, settings: settings, density: density))
                return
            }
            let started = Date()
            let outcome = await WidgetResync.refreshAutomatically(timeout: 6)
            Self.log.notice("getTimeline self-fetch took=\(Date().timeIntervalSince(started), privacy: .public)s")
            switch outcome {
            case .updated(let current):
                completion(timeline(for: current, settings: settings, density: density))
            case .idle:
                completion(idleTimeline(retry: true, settings: settings))
            case .unavailable:
                let current = await SharedWidgetStore.read()
                if let current, !current.title.isEmpty {
                    completion(timeline(for: current, settings: settings, density: density))
                } else {
                    completion(idleTimeline(retry: current != nil, settings: settings))
                }
            }
        }
    }

    private func idleTimeline(retry: Bool, settings: SharedWidgetSettings) -> Timeline<CaraokeWidgetEntry> {
        Timeline(entries: [idleEntry(settings: settings)], policy: retry ? .after(Date().addingTimeInterval(60)) : .never)
    }

    /// Builds the timeline for a payload, choosing a reload policy that always
    /// leaves the widget a way back to correct lyrics.
    private func timeline(for payload: SharedWidgetPayload,
                          settings: SharedWidgetSettings,
                          density: WidgetDisplayDensity = .focused) -> Timeline<CaraokeWidgetEntry> {
        let now = Date()
        let built = playerOnly
            ? WidgetTimelineBuilder.playerEntries(for: payload, now: now)
            : WidgetTimelineBuilder.entries(for: payload, now: now, includeOutro: true)
        let debug = settings.debugStamp
        // Anchor age is measured once, when the bake happens: how stale the
        // playback reference already was when we derived from it. A value that
        // climbs across bakes is the signature of a reload landing on a payload
        // the app never refreshed.
        let anchorAge = now.timeIntervalSince1970 - Double(payload.trackStartEpochMs) / 1000.0
        let stamp = debug ? WidgetDebugStamp(index: 0,
                                             total: built.count,
                                             entryDate: now,
                                             builtAt: now,
                                             anchorMs: payload.trackStartEpochMs,
                                             anchorAgeSec: anchorAge) : nil
        let covered = !playerOnly && built.contains { $0.lineIndex == payload.lines.count - 1 }
        if let stamp {
            // Millisecond precision here, not on the tile: this line is what
            // lines a bake up against the app's reload requests.
            Self.log.notice("timeline baked entries=\(built.count, privacy: .public) covered=\(covered, privacy: .public) \(stamp.logLine, privacy: .public)")
        }
        let entries = built.enumerated().map { index, item in
            entry(from: item,
                  payload: payload,
                  settings: settings,
                  density: density,
                  debug: stamp.map { s in
                      WidgetDebugStamp(index: index,
                                        total: s.total,
                                        entryDate: item.date,
                                        builtAt: s.builtAt,
                                        anchorMs: s.anchorMs,
                                        anchorAgeSec: s.anchorAgeSec)
                  })
        }

        // "Covered" means this timeline actually reaches the last lyric line —
        // a chained tail counts, because it is in the same array. Deliberately
        // not `built.last`: the trailing outro and expired entries sit past the
        // final line and would make every timeline look complete.
        let policy: TimelineReloadPolicy
        if WidgetTimelineBuilder.isExpired(payload: payload, now: now) {
            // Failed self-repair must not resubmit an already-spent timeline.
            policy = .after(now.addingTimeInterval(60))
        } else if playerOnly {
            policy = .after(WidgetTimelineBuilder.playerReloadDate(for: payload, now: now))
        } else if !payload.isPlaying || payload.lines.isEmpty {
            // A static timeline must not request a reload as soon as it is read.
            policy = .after(now.addingTimeInterval(60))
        } else if covered {
            // A whole song fits in one timeline, so no periodic reload is
            // needed — reloading every few seconds is what exhausted
            // WidgetKit's budget and made the widget stop updating altogether.
            // But the timeline must still ask for a pass once the span it
            // covers runs out: `.never` here meant a single dropped reload left
            // the tile dead on the last line until the user tapped it.
            //
            // The date is deliberately *before* the span runs out. chronod
            // defers a background reload by up to ~160 s, so asking for one
            // after the last entry has already been consumed all but
            // guarantees the tile sits dead until someone taps it — the
            // deferred reload lands on a timeline that ran out minutes ago.
            // Asked with lead time, the same deferral is absorbed while the
            // song is still playing and the replacement is in place before
            // anything expires. One request per bake (~6 min for two songs),
            // so the extra earliness costs no meaningful budget.
            let lead: TimeInterval = 45
            let spanEnd = Date(timeIntervalSince1970: Double(payload.trackStartEpochMs + payload.chainedSpanMs) / 1000.0)
            policy = .after(max(spanEnd.addingTimeInterval(-lead), now.addingTimeInterval(30)))
        } else if let last = entries.last {
            policy = .after(max(now.addingTimeInterval(5), last.date.addingTimeInterval(-10)))
        } else {
            policy = .atEnd
        }
        Self.log.notice("timeline entries=\(entries.count, privacy: .public) covered=\(covered, privacy: .public) density=\(density.rawValue, privacy: .public) policy=\(String(describing: policy), privacy: .public)")

        return Timeline(entries: entries.isEmpty ? [idleEntry(settings: settings)] : entries, policy: policy)
    }

    private func entry(from built: WidgetTimelineEntry,
                       payload: SharedWidgetPayload,
                       settings: SharedWidgetSettings,
                       density: WidgetDisplayDensity = .focused,
                       debug: WidgetDebugStamp? = nil) -> CaraokeWidgetEntry {
        // `expired` is per-entry, not per-payload: the payload is what the app
        // last knew, and this entry is the one dated past the end of it.
        let status: LyricStatus = built.isExpired || WidgetTimelineBuilder.isExpired(payload: payload, now: built.date)
            ? .expired
            : (LyricStatus(raw: payload.status) ?? .playing)
        // A chained tail belongs to the next song, so the header follows the
        // lyrics across the boundary instead of naming the song that ended.
        let chained = built.isNextTrack
        // The baked tail carries the next song's lyrics, so it has to carry its
        // cover too — otherwise the header switches name at the boundary while
        // the art stays on the song that already ended.
        let cover = payload.cover(forChainedEntry: chained)
        return CaraokeWidgetEntry(
            date: built.date,
            lineIndex: built.lineIndex,
            currentLine: built.currentLine,
            previousLines: built.previousLines,
            nextLine: built.nextLine,
            upcomingLines: built.upcomingLines,
            progress: built.progress,
            title: chained && !payload.nextTitle.isEmpty ? payload.nextTitle : payload.title,
            artist: chained && !payload.nextArtist.isEmpty ? payload.nextArtist : payload.artist,
            isPlaying: payload.isPlaying,
            status: status,
            artworkData: cover.data,
            artworkColorHex: cover.hex,
            resyncPulse: built.resyncPulse,
            settings: settings,
            density: density,
            debugStamp: debug
        )
    }
}

// MARK: - Widget View

struct CaraokeWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    var entry: CaraokeWidgetEntry

    private var surface: LyricTileView.Surface {
        switch family {
        case .systemSmall:
            return .widgetSmall
        case .systemLarge:
            return .widgetLarge
        default:
            return .widgetMedium
        }
    }

    private var theme: WidgetTheme { WidgetTheme(rawValue: entry.settings.theme) ?? .artwork }

    private var widgetPalette: LyricTilePalette {
        LyricTilePalette(
            cardBackground: .clear,
            cardBorder: .clear,
            titleText: theme.textColor,
            artistText: theme.mutedTextColor,
            badgeText: theme.mutedTextColor,
            heroText: theme.textColor,
            nextText: theme.mutedTextColor,
            metaText: theme.mutedTextColor,
            trackBackground: theme.textColor.opacity(0.18),
            // White (theme ink), not the brand orange — the progress bar reads
            // as part of the lyric block, not as an accent.
            trackFill: theme.textColor.opacity(0.92),
            glow: theme.textColor.opacity(0.7)
        )
    }

    var body: some View {
        Group {
            if family == .systemMedium {
                VinylWidgetView(entry: entry)
            } else {
                LyricTileView(
                    title: entry.title,
                    artist: entry.artist,
                    currentLine: entry.currentLine,
                    previousLines: entry.previousLines,
                    nextLine: entry.nextLine,
                    upcomingLines: entry.upcomingLines,
                    isPlaying: entry.isPlaying,
                    progress: entry.progress,
                    status: entry.status,
                    surface: surface,
                    palette: widgetPalette,
                    artworkData: entry.artworkData,
                    resyncPulse: entry.resyncPulse,
                    // Out of sync = anything but a playing, lyric-backed state.
                    needsResync: entry.status != .playing || entry.resyncPulse < 1,
                    boldText: entry.settings.boldText
                )
                .widgetURL(URL(string: "caraoke://lyrics"))
                .containerBackground(for: .widget) {
                    WidgetArtworkBackground(theme: theme, artworkData: entry.artworkData)
                }
            }
        }
        .invalidatableContent()
        .environment(\.legibilityWeight, .regular)
    }
}

// MARK: - Widget Definition

struct CaraokeWidget: Widget {
    let kind = SharedWidgetStore.Kind.home.rawValue

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CaraokeWidgetProvider()) { entry in
            CaraokeWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Caraoke Lyrics")
        .description("Synced lyrics for the Home Screen.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .disfavoredLocations([.carPlay], for: [.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
        // StandBy and CarPlay drop the background and render the tile on
        // black; the widget palette is card-free so the content survives it.
        .containerBackgroundRemovable(true)
    }
}
