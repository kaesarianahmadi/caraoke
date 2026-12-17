import SwiftUI
import WidgetKit
import AppIntents

/// The Live Activity widget. One `ActivityConfiguration` for the Lock Screen
/// banner plus the Dynamic Island; `.supplementalActivityFamilies([.small])`
/// is what makes the same view render as the CarPlay small-family tile
/// (iOS 17.2+ mirrors Lock Screen Live Activities onto CarPlay).
struct LyricsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LyricsActivityAttributes.self) { context in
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

private struct FamilyAdaptiveTile: View {
    let context: ActivityViewContext<LyricsActivityAttributes>
    @Environment(\.activityFamily) private var activityFamily

    var body: some View {
        if context.isStale && activityFamily == .small {
            tile(status: .stale)
        } else if context.isStale {
            Button(intent: ResyncWidgetIntent()) {
                tile(status: .stale).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Resync lyrics")
        } else {
            tile(status: status(of: context.state))
        }
    }

    private func tile(status resolvedStatus: LyricStatus) -> some View {
        CompactLyricsView(
            currentLine: context.state.currentLine,
            previousLines: context.state.previousLines ?? [],
            upcomingLines: context.state.upcomingLines ?? (context.state.nextLine.map { [$0] } ?? []),
            title: context.state.title,
            artist: context.state.artist,
            status: resolvedStatus,
            fontSize: activityFamily == .small ? 15 : 18,
            boldText: context.state.boldText ?? true
        )
        .frame(height: activityFamily == .small ? 100 : 138)
    }
}

// MARK: - Dynamic Island regions

/// Leading glyph: music note (or pause when paused) — zero colored status dots.
private struct IslandLeadingGlyph: View {
    let status: LyricStatus

    var body: some View {
        Image(systemName: status == .paused ? "pause.fill" : "music.note")
            .font(.caption)
            .foregroundColor(.white.opacity(0.9))
            .frame(minWidth: 24, minHeight: 24)
    }
}

/// Compact trailing slot: hero line (or per-state stand-in) in 13px semibold white.
private struct IslandCompactText: View {
    let context: ActivityViewContext<LyricsActivityAttributes>
    private var bold: Bool { context.state.boldText ?? true }

    var body: some View {
        Text(Self.text(for: status(of: context.state), context: context))
            .font(.system(size: 13, weight: LyricType.chromeWeight(.semibold, boldText: bold)))
            .foregroundColor(.white)
            .lineLimit(1)
    }

    static func text(for state: LyricStatus,
                     context: ActivityViewContext<LyricsActivityAttributes>) -> String {
        if context.isStale { return "Out of date" }
        switch state {
        case .idle:
            return "Ride Mode"
        case .loading:
            return "Finding lyrics…"
        case .noLyrics:
            return context.state.title.isEmpty ? "No lyrics" : context.state.title
        case .stale, .expired:
            return "Ride ended"
        case .playing, .paused:
            if !context.state.currentLine.isEmpty { return context.state.currentLine }
            if !context.state.title.isEmpty {
                return context.state.artist.isEmpty
                    ? context.state.title
                    : "\(context.state.title) — \(context.state.artist)"
            }
            return "Ride Mode"
        }
    }
}

/// Minimal pill when another Live Activity shares the Island.
private struct IslandMinimal: View {
    let context: ActivityViewContext<LyricsActivityAttributes>
    private var bold: Bool { context.state.boldText ?? true }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: status(of: context.state) == .paused ? "pause.fill" : "music.note")
                .font(.caption2)
            Text(IslandCompactText.text(for: status(of: context.state), context: context))
                .font(.system(size: 11, weight: LyricType.chromeWeight(.medium, boldText: bold)))
        }
        .foregroundColor(.white.opacity(0.85))
        .lineLimit(1)
    }
}

/// Expanded center: hero lyric line + next line.
private struct IslandCenter: View {
    let context: ActivityViewContext<LyricsActivityAttributes>
    private var bold: Bool { context.state.boldText ?? true }

    var body: some View {
        switch context.isStale ? LyricStatus.expired : status(of: context.state) {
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
        case .stale, .expired:
            Text(context.isStale ? "Lyrics out of date" : "Ride ended")
                .font(.system(size: 16, weight: LyricType.chromeWeight(.bold, boldText: bold)))
                .foregroundColor(.white.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
        default:
            VStack(alignment: .leading, spacing: 4) {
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

/// Expanded bottom: source badge + inline 3px progress.
private struct IslandBottom: View {
    let context: ActivityViewContext<LyricsActivityAttributes>
    private var bold: Bool { context.state.boldText ?? true }

    var body: some View {
        let safeProgress: CGFloat = context.state.progress.isFinite ? max(0, min(1, CGFloat(context.state.progress))) : 0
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
