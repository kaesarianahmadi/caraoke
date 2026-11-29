import AppIntents
import SwiftUI
import UIKit

/// Full-screen Portrait Karaoke Stage with GPU MeshGradient cover backdrop,
/// interactive 1:1 drag-to-dismiss, progressive line blur, inline morphing
/// Bluetooth sync offset control, and Sonner 1-tap Undo toast.
struct LyricsPageView: View {
    @ObservedObject var model: RideModeViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage(AppearanceSettings.boldTextKey) private var boldText = true
    @AppStorage(AppearanceSettings.backdropStyleKey) private var backdropRaw = LyricsBackdropStyle.ambientCover.rawValue
    @AppStorage(AppearanceSettings.showTranslationsKey) private var showTranslations = true

    @State private var userScrolled = false
    @State private var offsetExpanded = false
    @State private var dismissDragY: CGFloat = 0
    @State private var toast: SonnerToastItem? = nil
    @Namespace private var activeBarNamespace

    private var backdropStyle: LyricsBackdropStyle { LyricsBackdropStyle(rawValue: backdropRaw) ?? .ambientCover }
    private var useBoldLyrics: Bool { boldText }

    var body: some View {
        let dragProgress = min(1, max(0, dismissDragY / 280))
        let scale = reduceMotion ? 1.0 : (1.0 - dragProgress * 0.055)
        let cornerRadius: CGFloat = dismissDragY > 2 ? 32 : 0

        ZStack(alignment: .bottom) {
            ArtworkMeshBackdrop(
                palette: model.artworkPalette,
                isPlaying: model.isPlaybackActive,
                oledBlack: backdropStyle == .oledBlack
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                dragHandleZone

                lyricsScrollArea

                LyricsTimelineFooter(
                    clock: model.clock,
                    isPlaybackActive: model.isPlaybackActive,
                    transportError: model.transportError,
                    onTransport: { action in
                        Task { await model.transport(action) }
                    }
                )
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .padding(.bottom, 18)
            }

            SonnerToastBanner(toast: $toast)
                .padding(.horizontal, 18)
                .padding(.bottom, 118)
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .scaleEffect(scale)
        .offset(y: dismissDragY)
        .environment(\.legibilityWeight, .regular)
        .preferredColorScheme(.dark)
    }

    // MARK: - Interactive 1:1 Drag-to-Dismiss Header Zone

    private var dragHandleZone: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.white.opacity(0.32))
                .frame(width: 38, height: 5)
                .padding(.top, 10)
                .padding(.bottom, 6)

            headerBar
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 10)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in
                    let dy = value.translation.height
                    if dy >= 0 {
                        dismissDragY = dy
                    } else {
                        // Subtle upward rubber-band resistance
                        dismissDragY = -sqrt(abs(dy)) * 3.5
                    }
                }
                .onEnded { value in
                    let dy = value.translation.height
                    let projected = value.predictedEndTranslation.height
                    if dy > 115 || projected > 240 {
                        Haptics.soft()
                        dismiss()
                    } else {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.85)) {
                            dismissDragY = 0
                        }
                    }
                }
        )
    }

    // MARK: - Header (Zero Status Dots + Inline Morph Offset Control)

    private var headerBar: some View {
        HStack(spacing: 10) {
            if !offsetExpanded {
                CoverArtworkView(
                    artworkData: model.artworkData,
                    artworkImage: model.artworkImage,
                    cornerRadius: 10,
                    artworkColorHex: model.artworkColorHex
                )
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.5)
                )
                .transition(.opacity.combined(with: .scale(scale: 0.92)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(model.trackTitle.isEmpty ? "No Track Playing" : model.trackTitle)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(headerSubtitle)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white.opacity(0.68))
                        .lineLimit(1)
                }
                .transition(.opacity)
            }

            Spacer(minLength: 4)

            InlineMorphOffsetControl(
                offsetMs: model.lyricOffsetMs,
                isExpanded: $offsetExpanded,
                onAdjust: { delta in
                    let previous = model.lyricOffsetMs
                    model.adjustLyricOffset(by: delta)
                    showOffsetToast(previousMs: previous, newMs: model.lyricOffsetMs)
                },
                onReset: {
                    let previous = model.lyricOffsetMs
                    model.resetLyricOffset()
                    showOffsetToast(previousMs: previous, newMs: 0)
                }
            )

            if !offsetExpanded {
                Button(intent: ResyncWidgetIntent()) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TactileButtonStyle(pressedScale: 0.9))
                .simultaneousGesture(TapGesture().onEnded {
                    toast = SonnerToastItem(
                        icon: "arrow.clockwise",
                        message: "Resyncing lyrics",
                        tint: AppTheme.darkAccent,
                        undoTitle: nil,
                        undoAction: nil
                    )
                })
                .accessibilityLabel("Resync lyrics")
            }

            Button {
                Haptics.soft()
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white.opacity(0.14)))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(TactileButtonStyle(pressedScale: 0.9, haptic: false))
            .accessibilityLabel("Close lyrics")
        }
        .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86), value: offsetExpanded)
    }

    private var headerSubtitle: String {
        if !model.trackArtist.isEmpty {
            if model.lyricStatus == .paused {
                return "\(model.trackArtist) · Paused"
            }
            return model.trackArtist
        }
        return model.lyricStatus == .playing ? "Playing" : model.lyricStatus.homeBadge
    }

    private func showOffsetToast(previousMs: Int, newMs: Int) {
        let formatted = newMs == 0 ? "0.0s" : String(format: "%+.2gs", Double(newMs) / 1000.0)
        toast = SonnerToastItem(
            icon: "timer",
            message: newMs == 0 ? "Sync offset reset" : "Sync offset \(formatted)",
            tint: AppTheme.darkAccent,
            undoTitle: "Undo",
            undoAction: {
                model.setLyricOffset(to: previousMs)
            }
        )
    }

    // MARK: - Lyrics Scroll Area

    private var lyricsScrollArea: some View {
        ZStack(alignment: .bottom) {
            if model.allLines.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    if model.lyricStatus == .loading {
                        TextShimmer(
                            text: emptyLyricsTitle,
                            font: .title3.weight(.bold),
                            baseColor: .white.opacity(0.45),
                            highlightColor: .white
                        )
                    } else {
                        Text(emptyLyricsTitle)
                            .font(.title3.weight(.bold))
                            .foregroundColor(.white.opacity(0.88))
                    }
                    Text(emptyLyricsSubtitle)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.58))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 36)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            Color.clear.frame(height: 68)

                            ForEach(Array(model.allLines.enumerated()), id: \.offset) { index, line in
                                lyricRow(line: line, index: index)
                                    .id(index)
                                    .onTapGesture {
                                        if userScrolled {
                                            Haptics.selection()
                                            userScrolled = false
                                            scrollToCurrent(proxy: proxy, animated: !reduceMotion)
                                        }
                                    }
                            }

                            Color.clear.frame(height: 130)
                        }
                        .padding(.horizontal, 24)
                    }
                    .simultaneousGesture(
                        DragGesture().onChanged { _ in
                            if !userScrolled { userScrolled = true }
                        }
                    )
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .black, location: 0.08),
                                .init(color: .black, location: 0.88),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .onAppear {
                        scrollToCurrent(proxy: proxy, animated: false)
                    }
                    .onChange(of: model.currentLineIndex) { _, _ in
                        guard !userScrolled else { return }
                        scrollToCurrent(proxy: proxy, animated: !reduceMotion)
                    }
                    .onChange(of: userScrolled) { _, scrolled in
                        if !scrolled {
                            scrollToCurrent(proxy: proxy, animated: !reduceMotion)
                        }
                    }
                }
            }

            if userScrolled && !model.allLines.isEmpty {
                Button {
                    Haptics.selection()
                    userScrolled = false
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.to.line")
                        Text("Resume live sync")
                    }
                    .font(.caption.weight(.bold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(AppTheme.darkAccent))
                    .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
                }
                .buttonStyle(TactileButtonStyle(haptic: false))
                .transition(
                    reduceMotion
                        ? AnyTransition.opacity
                        : AnyTransition.move(edge: .bottom).combined(with: .opacity)
                )
                .padding(.bottom, 14)
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86), value: userScrolled)
    }

    private func scrollToCurrent(proxy: ScrollViewProxy, animated: Bool) {
        let target = model.currentLineIndex ?? 0
        guard model.allLines.indices.contains(target) else { return }
        if animated {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.88)) {
                proxy.scrollTo(target, anchor: .center)
            }
        } else {
            proxy.scrollTo(target, anchor: .center)
        }
    }

    private func lyricRow(line: LyricLine, index: Int) -> some View {
        let active = model.currentLineIndex ?? -1
        let distance = active >= 0 ? abs(index - active) : index + 1
        let isCurrent = index == active
        let fontSize: CGFloat = isCurrent ? 29 : (distance == 1 ? 24 : (distance == 2 ? 22 : 20))
        let weight: Font.Weight = isCurrent ? (useBoldLyrics ? .bold : .semibold) : .medium
        let opacity: Double = isCurrent ? 1.0 : (userScrolled ? 0.65 : (distance == 1 ? 0.56 : (distance == 2 ? 0.34 : 0.20)))
        let blurRadius: CGFloat = (isCurrent || userScrolled || reduceMotion) ? 0 : (distance == 1 ? 0.5 : (distance == 2 ? 1.1 : 1.7))

        return HStack(alignment: .top, spacing: 12) {
            ZStack {
                if isCurrent {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(AppTheme.darkAccent)
                        .frame(width: 3.5)
                        .padding(.vertical, 4)
                        .matchedGeometryEffect(id: "activeLyricBar", in: activeBarNamespace)
                }
            }
            .frame(width: isCurrent ? 4 : 0)

            VStack(alignment: .leading, spacing: 5) {
                Text(line.text)
                    .font(.system(size: fontSize, weight: weight))
                    .foregroundColor(.white.opacity(opacity))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if showTranslations, let tr = line.translation, !tr.isEmpty {
                    Text(tr)
                        .font(.system(size: fontSize * 0.72, weight: .medium))
                        .foregroundColor(.white.opacity(opacity * 0.72))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .blur(radius: blurRadius)
        }
        .scaleEffect(isCurrent ? 1.0 : 0.97, anchor: .leading)
        .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: model.currentLineIndex)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: userScrolled)
    }

    private var emptyLyricsTitle: String {
        switch model.lyricStatus {
        case .loading: return "Finding synced lyrics…"
        case .noLyrics: return "No synced lyrics found"
        case .idle: return "Waiting for playback"
        default: return "Instrumental"
        }
    }

    private var emptyLyricsSubtitle: String {
        switch model.lyricStatus {
        case .noLyrics: return "Enjoy the music — playback controls stay ready below."
        case .idle: return "Start playing a track in Apple Music or Spotify."
        default: return "Checking LRCLIB and YouTube Music."
        }
    }
}

/// Isolated 4 Hz progress & rolling time footer so `LyricsPageView`'s scroll tree
/// and GPU mesh backdrop never re-evaluate on clock ticks.
private struct LyricsTimelineFooter: View {
    @ObservedObject var clock: PlaybackClock
    let isPlaybackActive: Bool
    let transportError: String?
    let onTransport: (TransportAction) -> Void

    var body: some View {
        VStack(spacing: 14) {
            if let error = transportError {
                Text(error)
                    .font(.caption.weight(.medium))
                    .foregroundColor(AppTheme.warn)
                    .lineLimit(2)
            }

            VStack(spacing: 6) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.18))
                        Capsule()
                            .fill(Color.white)
                            .frame(width: geo.size.width * max(0, min(1, clock.progress)))
                    }
                }
                .frame(height: 4)

                HStack {
                    RollingTimeText(text: formatTime(ms: clock.positionMs), countsDown: false)
                    Spacer()
                    RollingTimeText(text: remainingTimeText, countsDown: true)
                }
            }

            HStack(spacing: 40) {
                Button { onTransport(.previous) } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 56, height: 56)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TactileButtonStyle(pressedScale: 0.88))
                .accessibilityLabel("Previous track")

                Button { onTransport(.playPause) } label: {
                    Image(systemName: isPlaybackActive ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 56))
                        .foregroundColor(.white)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 64, height: 64)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TactileButtonStyle(pressedScale: 0.9))
                .accessibilityLabel(isPlaybackActive ? "Pause" : "Play")

                Button { onTransport(.next) } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 56, height: 56)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TactileButtonStyle(pressedScale: 0.88))
                .accessibilityLabel("Next track")
            }

            Text("Use while parked · Designed for passengers")
                .font(.caption2)
                .foregroundColor(.white.opacity(0.40))
        }
    }

    private var remainingTimeText: String {
        guard let dur = clock.durationMs, dur > 0 else { return "--:--" }
        let rem = max(0, dur - clock.positionMs)
        return "-\(formatTime(ms: rem))"
    }

    private func formatTime(ms: Int) -> String {
        let totalSec = max(0, ms / 1000)
        return String(format: "%d:%02d", totalSec / 60, totalSec % 60)
    }
}
