import AppIntents
import SwiftUI
import WidgetKit

/// The Live Activity widget. One `ActivityConfiguration` for the Lock Screen
/// banner plus the Dynamic Island; `.supplementalActivityFamilies([.small])`
/// is what makes the same view render as the CarPlay small-family tile
/// (iOS 17.2+ mirrors Lock Screen Live Activities onto CarPlay).
///
/// Design: design/screens/live-activity.html — 5 states × every family, one
/// status driver. Always dark glass; the tile itself carries its own glass
/// background, and `.activityBackgroundTint(.black)` supplies the
/// system-level tint the CarPlay mirror needs.
struct LyricsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LyricsActivityAttributes.self) { context in
            // The CarPlay small family is exposed via the environment, not
            // on the context (ActivityFamily reads only work inside a View).
            FamilyAdaptiveTile(context: context)
                .environment(\.legibilityWeight, .regular)
                .activityBackgroundTint(.black)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    IslandLeadingGlyph(status: status(of: context.state))
                        .environment(\.legibilityWeight, .regular)
                }
                DynamicIslandExpandedRegion(.center) {
                    IslandCenter(context: context)
                        .environment(\.legibilityWeight, .regular)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    IslandBottom(context: context)
                        .environment(\.legibilityWeight, .regular)
                }
            } compactLeading: {
                IslandLeadingGlyph(status: status(of: context.state))
                    .environment(\.legibilityWeight, .regular)
            } compactTrailing: {
                IslandCompactText(context: context)
                    .environment(\.legibilityWeight, .regular)
            } minimal: {
                IslandMinimal(context: context)
                    .environment(\.legibilityWeight, .regular)
            }
        }
        .supplementalActivityFamilies([.small])
    }
}

// MARK: - Status derivation (one driver for every family)

/// Derives status from explicit state or falls back to playing/paused/loading/idle.
func status(of state: LyricsActivityAttributes.ContentState) -> LyricStatus {
    if let explicit = LyricStatus(raw: state.status) {
        return explicit
    }
    if !state.currentLine.isEmpty {
        return state.isPlaying ? .playing : .paused
    }
    return state.isPlaying ? .loading : .idle
}

// MARK: - Family-adaptive host

/// Reads the presentation family from the environment inside a real View,
/// then adapts the shared tile: CarPlay / Watch Smart Stack get the compact
/// small-family layout, everything else the full Lock Screen banner with subtle
/// song-adaptive cover tinting, bilingual translation, and progress bar.
private struct FamilyAdaptiveTile: View {
    let context: ActivityViewContext<LyricsActivityAttributes>
    @Environment(\.activityFamily) private var activityFamily

    var body: some View {
        let resolvedStatus: LyricStatus = context.isStale ? .stale : status(of: context.state)
        let isSmall = activityFamily == .small
        let showRefreshButton = !isSmall && resolvedStatus != .idle
        let safeProgress: CGFloat = context.state.progress.isFinite ? max(0, min(1, CGFloat(context.state.progress))) : 0

        ZStack {
            if !isSmall, let wash = CoverArtworkView.controlledStageWash(context.state.artworkColorHex, enabled: true) {
                wash
            }

            VStack(spacing: 0) {
                CompactLyricsView(
                    currentLine: context.state.currentLine,
                    currentTranslation: isSmall ? nil : context.state.currentTranslation,
                    previousLines: context.state.previousLines ?? [],
                    upcomingLines: context.state.upcomingLines ?? (context.state.nextLine.map { [$0] } ?? []),
                    title: context.state.title,
                    artist: context.state.artist,
                    status: resolvedStatus,
                    fontSize: isSmall ? 15 : 18,
                    boldText: context.state.boldText ?? true,
                    slideTransitions: true
                )

                if !isSmall && resolvedStatus != .idle {
                    let liveRange: ClosedRange<Date>? = {
                        guard context.state.isPlaying,
                              let start = context.state.trackStartDate,
                              let end = context.state.trackEndDate,
                              end > start else { return nil }
                        return start...end
                    }()

                    HStack(spacing: 8) {
                        if let liveRange {
                            Text(timerInterval: liveRange, countsDown: false)
                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.62))
                                .frame(minWidth: 32, alignment: .leading)

                            ProgressView(timerInterval: liveRange, countsDown: false) {
                                EmptyView()
                            } currentValueLabel: {
                                EmptyView()
                            }
                            .progressViewStyle(.linear)
                            .tint(.white.opacity(0.86))
                            .frame(height: 4)

                            HStack(spacing: 0) {
                                Text("-")
                                Text(timerInterval: liveRange, countsDown: true)
                            }
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.62))
                            .frame(minWidth: 38, alignment: .trailing)
                        } else {
                            if let pos = context.state.positionMs {
                                Text(Self.formatTime(ms: pos))
                                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.56))
                            }

                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.white.opacity(0.18))
                                    Capsule()
                                        .fill(Color.white.opacity(0.82))
                                        .frame(width: max(2, geo.size.width * safeProgress))
                                }
                            }
                            .frame(height: 2.5)

                            if let pos = context.state.positionMs, let dur = context.state.durationMs, dur > 0 {
                                Text("-\(Self.formatTime(ms: max(0, dur - pos)))")
                                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.56))
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                }
            }
        }
        .frame(height: isSmall ? 100 : 144)
        .overlay(alignment: .topTrailing) {
            if showRefreshButton {
                Button(intent: ResyncWidgetIntent()) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(resolvedStatus == .stale || resolvedStatus == .expired ? 0.95 : 0.45))
                        .padding(6)
                        .background(.white.opacity(resolvedStatus == .stale || resolvedStatus == .expired ? 0.22 : 0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(8)
                .accessibilityLabel("Resync Live Lyrics")
            }
        }
    }

    private static func formatTime(ms: Int) -> String {
        let sec = max(0, ms / 1000)
        return String(format: "%d:%02d", sec / 60, sec % 60)
    }
}

// MARK: - Dynamic Island regions

/// Leading glyph: animated Stage Amber waveform while playing, crisp pause when paused.
private struct IslandLeadingGlyph: View {
    let status: LyricStatus

    var body: some View {
        Group {
            if status == .playing {
                Image(systemName: "waveform")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(AppTheme.darkAccent)
                    .symbolEffect(.variableColor.iterative, isActive: true)
            } else {
                Image(systemName: status == .paused ? "pause.fill" : "music.note")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.9))
            }
        }
        .frame(minWidth: 24, minHeight: 24)
    }
}

/// Compact trailing slot — the design's compact pill content: the hero line
/// (or its per-state stand-in) in 13px semibold white, ellipsized.
private struct IslandCompactText: View {
    let context: ActivityViewContext<LyricsActivityAttributes>
    private var bold: Bool { context.state.boldText ?? true }

    var body: some View {
        Text(Self.text(for: status(of: context.state), context: context))
            .font(.system(size: 13, weight: LyricType.chromeWeight(.semibold, boldText: bold)))
            .foregroundColor(.white)
            .lineLimit(1)
    }

    /// Per-state line shown in the compact/minimal slots and, via `IslandCenter`,
    /// the expanded panel's hero — one driver so every Island slot agrees on what
    /// is on. The default case used to answer "Play a song to see lyrics" for any
    /// empty line, which is wrong during a song's instrumental intro: the song IS
    /// playing, it simply has no active line yet, so the identity is what is on.
    static func text(for status: LyricStatus,
                     context: ActivityViewContext<LyricsActivityAttributes>) -> String {
        let line = context.state.currentLine
        switch status {
        case .loading: return "Finding lyrics…"
        case .stale: return "Ride ended"
        case .idle: return "Play a song to see lyrics"
        case .noLyrics:
            return line.isEmpty ? context.state.title : line
        case .playing, .paused, .expired:
            return line.isEmpty ? identity(context) : line
        }
    }

    /// Title — artist, matching the widget header and the Lock Screen intro line.
    static func identity(_ context: ActivityViewContext<LyricsActivityAttributes>) -> String {
        let title = context.state.title
        let artist = context.state.artist
        if artist.isEmpty { return title.isEmpty ? "Caraoke" : title }
        return title.isEmpty ? artist : "\(title) — \(artist)"
    }
}

/// Minimal slot — music note + the line, per the design's `.isl.mini`
/// (11px medium at 0.85, matching the tiny single-capsule width).
private struct IslandMinimal: View {
    let context: ActivityViewContext<LyricsActivityAttributes>
    private var bold: Bool { context.state.boldText ?? true }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "music.note")
                .font(.system(size: 10, weight: .medium))
            Text(IslandCompactText.text(for: status(of: context.state), context: context))
                .font(.system(size: 11, weight: LyricType.chromeWeight(.medium, boldText: bold)))
        }
        .foregroundColor(.white.opacity(0.85))
        .lineLimit(1)
    }
}

/// Expanded center: the hero lyric line + next line (design `.ix-now` /
/// `.ix-next` with the 55 % neighbor fade).
private struct IslandCenter: View {
    let context: ActivityViewContext<LyricsActivityAttributes>
    private var bold: Bool { context.state.boldText ?? true }

    var body: some View {
        switch status(of: context.state) {
        case .loading:
            VStack(alignment: .leading, spacing: 6) {
                skeletonBar(fraction: 0.84)
                skeletonBar(fraction: 0.55)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .noLyrics:
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "music.note")
                        .font(.caption2)
                    Text(context.state.title)
                        .font(.system(size: 15, weight: LyricType.chromeWeight(.bold, boldText: bold)))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
                Text("No lyrics found for this song")
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.55))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .stale:
            Text("Ride ended")
                .font(.system(size: 16, weight: LyricType.chromeWeight(.bold, boldText: bold)))
                .foregroundColor(.white.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
        default:
            VStack(alignment: .leading, spacing: 4) {
                // Same driver as the compact slot, so the intro reads as the
                // identity here too instead of the "nothing playing" placeholder.
                Text(IslandCompactText.text(for: status(of: context.state), context: context))
                    .font(LyricType.font(size: 16, weight: LyricType.heroWeight(boldText: bold)))
                    .foregroundColor(.white)
                    .lineLimit(2)
                if let nextLine = context.state.nextLine, !nextLine.isEmpty {
                    Text(nextLine)
                        .font(LyricType.font(size: 13))
                        .foregroundColor(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func skeletonBar(fraction: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.white.opacity(0.16))
            .frame(height: 12)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.22))
                        .frame(width: geo.size.width * fraction)
                }
            }
    }
}

/// Expanded bottom: the source badge + inline 3px progress (design `.ix-foot`).
/// Zero transport buttons per user direction.
private struct IslandBottom: View {
    let context: ActivityViewContext<LyricsActivityAttributes>
    private var bold: Bool { context.state.boldText ?? true }

    var body: some View {
        let safeProgress: CGFloat = context.state.progress.isFinite ? max(0, min(1, CGFloat(context.state.progress))) : 0
        let liveRange: ClosedRange<Date>? = {
            guard context.state.isPlaying,
                  let start = context.state.trackStartDate,
                  let end = context.state.trackEndDate,
                  end > start else { return nil }
            return start...end
        }()
        return HStack(spacing: 10) {
            HStack(spacing: 4) {
                Image(systemName: "music.note")
                    .font(.system(size: 8))
                Text("Caraoke")
                    .font(.system(size: 10, weight: LyricType.chromeWeight(.medium, boldText: bold)))
            }
            .foregroundColor(.white.opacity(0.66))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1))

            if let liveRange {
                ProgressView(timerInterval: liveRange, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .progressViewStyle(.linear)
                .tint(.white.opacity(0.82))
                .frame(height: 4)
            } else {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.18))
                        Capsule().fill(Color.white.opacity(0.75))
                            .frame(width: max(3, geo.size.width * safeProgress))
                    }
                }
                .frame(height: 3)
            }
        }
    }
}

private extension View {
    /// Render both sources' progress bars in preview canvases.
    func previewProgressBar() -> some View { self }
}