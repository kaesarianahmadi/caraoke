import SwiftUI

/// Unified Surface Studio (Widgets, CarPlay Stack, Lock Screen & Dynamic Island).
struct WidgetSettingsView: View {
    var model: RideModeViewModel? = nil

    enum SurfaceFamily: String, CaseIterable, Identifiable {
        case widget = "Widget"
        case carPlay = "CarPlay"
        case lockIsland = "Lock & Island"
        var id: String { rawValue }
    }

    @State private var family: SurfaceFamily = .widget
    @AppStorage("widget.theme") private var themeRaw = WidgetTheme.artwork.rawValue
    @AppStorage("widget.coverStyle") private var coverRaw = WidgetCoverStyle.vinyl.rawValue
    @AppStorage("widget.vinylMotion") private var vinylMotionRaw = WidgetVinylMotion.staticDisc.rawValue
    @State private var offsetMs: Int = 0
    @State private var showHelp = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var theme: WidgetTheme { WidgetTheme(rawValue: themeRaw) ?? .artwork }
    private var coverStyle: WidgetCoverStyle { WidgetCoverStyle(rawValue: coverRaw) ?? .vinyl }
    private var vinylMotion: WidgetVinylMotion { WidgetVinylMotion(rawValue: vinylMotionRaw) ?? .staticDisc }

    private var coverBinding: Binding<WidgetCoverStyle> {
        Binding(
            get: { WidgetCoverStyle(rawValue: coverRaw) ?? .vinyl },
            set: { coverRaw = $0.rawValue }
        )
    }

    private var vinylMotionBinding: Binding<WidgetVinylMotion> {
        Binding(
            get: { WidgetVinylMotion(rawValue: vinylMotionRaw) ?? .staticDisc },
            set: { vinylMotionRaw = $0.rawValue }
        )
    }

    var body: some View {
        ZStack {
            AppTheme.bg(scheme).ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    AnimatedSegmentedBar(
                        options: SurfaceFamily.allCases,
                        selection: $family
                    ) { $0.rawValue }

                    // Gallery Preview Well (adapts cleanly to Light & Dark Mode)
                    ZStack {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .fill(
                                scheme == .dark
                                    ? LinearGradient(colors: [Color(hex: 0x16161A), Color(hex: 0x0A0A0C)], startPoint: .topLeading, endPoint: .bottomTrailing)
                                    : LinearGradient(colors: [Color(hex: 0xEBEBF0), Color(hex: 0xDFDFE6)], startPoint: .topLeading, endPoint: .bottomTrailing)
                            )

                        previewCard
                            .id(family)
                            .transition(.blurCrossfade(reduceMotion: reduceMotion))
                            .padding(16)
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: family)
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .stroke(AppTheme.rim(scheme), lineWidth: 0.75)
                    )

                    // Tactile Circular Theme Swatches (live blurred artwork swatch!)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Theme")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.muted(scheme))
                            .padding(.leading, 4)

                        HStack(spacing: 0) {
                            ForEach(WidgetTheme.allCases, id: \.rawValue) { item in
                                swatchButton(for: item)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .padding(.vertical, 14)
                        .padding(.horizontal, 8)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(AppTheme.surface(scheme)))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(AppTheme.rim(scheme), lineWidth: 0.75))
                    }

                    // Cover Style & Bluetooth/CarPlay Timing Offset
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Style & Timing")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.muted(scheme))
                            .padding(.leading, 4)

                        VStack(spacing: 0) {
                            HStack(spacing: 12) {
                                Text("Cover Style")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundColor(AppTheme.fg(scheme))
                                Spacer()
                                AnimatedSegmentedBar(
                                    options: [WidgetCoverStyle.vinyl, WidgetCoverStyle.picture],
                                    selection: coverBinding
                                ) { $0 == .vinyl ? "Vinyl" : "Square" }
                                .frame(width: 156)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)

                            if coverStyle == .vinyl {
                                Divider().overlay(AppTheme.rim(scheme))

                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Widget Vinyl Spin")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundColor(AppTheme.fg(scheme))
                                        Text("Public timer-mask · Test on Home Screen")
                                            .font(.caption2)
                                            .foregroundColor(AppTheme.muted(scheme))
                                    }
                                    Spacer(minLength: 4)
                                    AnimatedSegmentedBar(
                                        options: WidgetVinylMotion.allCases,
                                        selection: vinylMotionBinding
                                    ) { $0.shortLabel }
                                    .frame(width: 168)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            }

                            Divider().overlay(AppTheme.rim(scheme))

                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("CarPlay Timing Offset")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundColor(AppTheme.fg(scheme))
                                    Text("Compensates wireless Bluetooth lag")
                                        .font(.caption2)
                                        .foregroundColor(AppTheme.muted(scheme))
                                }
                                Spacer(minLength: 4)

                                HStack(spacing: 4) {
                                    Button {
                                        Haptics.selection()
                                        updateOffset(offsetMs - 250)
                                    } label: {
                                        Image(systemName: "minus")
                                            .font(.system(size: 13, weight: .bold))
                                            .foregroundColor(AppTheme.fg(scheme))
                                            .frame(width: 34, height: 34)
                                            .background(Circle().fill(AppTheme.surfaceElevated(scheme)))
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(TactileButtonStyle(pressedScale: 0.88, haptic: false))
                                    .accessibilityLabel("Shift lyrics 0.25 seconds earlier")

                                    Button {
                                        guard offsetMs != 0 else { return }
                                        Haptics.soft()
                                        updateOffset(0)
                                    } label: {
                                        RollingTimeText(
                                            text: offsetLabel,
                                            font: .subheadline.weight(.bold),
                                            color: AppTheme.accent(scheme)
                                        )
                                        .frame(minWidth: 46, minHeight: 44)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Timing offset \(offsetLabel). Tap to reset.")

                                    Button {
                                        Haptics.selection()
                                        updateOffset(offsetMs + 250)
                                    } label: {
                                        Image(systemName: "plus")
                                            .font(.system(size: 13, weight: .bold))
                                            .foregroundColor(AppTheme.fg(scheme))
                                            .frame(width: 34, height: 34)
                                            .background(Circle().fill(AppTheme.surfaceElevated(scheme)))
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(TactileButtonStyle(pressedScale: 0.88, haptic: false))
                                    .accessibilityLabel("Shift lyrics 0.25 seconds later")
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                        }
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(AppTheme.surface(scheme)))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(AppTheme.rim(scheme), lineWidth: 0.75))
                    }

                    Button {
                        showHelp = true
                    } label: {
                        HStack {
                            Image(systemName: "plus.circle.fill")
                                .foregroundColor(AppTheme.accent(scheme))
                            Text("How to add to CarPlay, Lock Screen & StandBy")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(AppTheme.fg(scheme))
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.bold))
                                .foregroundColor(AppTheme.muted(scheme))
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(AppTheme.surface(scheme)))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(AppTheme.rim(scheme), lineWidth: 0.75))
                    }
                    .buttonStyle(TactileButtonStyle())
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("Surface Studio")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            offsetMs = await SharedWidgetStore.readSettings().lyricOffsetMs
        }
        .onChange(of: themeRaw) { _, newValue in
            SharedWidgetStore.updateSettings(reloadReason: "settings-changed") { $0.theme = newValue }
        }
        .onChange(of: coverRaw) { _, newValue in
            SharedWidgetStore.updateSettings(reloadReason: "settings-changed") { $0.coverStyle = newValue }
        }
        .onChange(of: vinylMotionRaw) { _, newValue in
            SharedWidgetStore.updateSettings(reloadReason: "settings-changed") { $0.vinylMotion = newValue }
        }
        .sheet(isPresented: $showHelp) {
            NavigationStack {
                HelpView()
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { showHelp = false }
                        }
                    }
            }
            .environment(\.legibilityWeight, .regular)
        }
    }

    @ViewBuilder
    private var previewCard: some View {
        let title = (model?.trackTitle.isEmpty == false) ? (model?.trackTitle ?? "Disillusioned") : "Disillusioned"
        let artist = (model?.trackArtist.isEmpty == false) ? (model?.trackArtist ?? "Daniel Caesar") : "Daniel Caesar"
        let line = (model?.currentLine.isEmpty == false) ? (model?.currentLine ?? "Maybe should get together") : "Maybe should get together"
        let next = model?.nextLine ?? "We'll take it all on better"
        let palette = model?.artworkPalette ?? .stageDefault
        let playing = model?.isPlaybackActive ?? false

        switch family {
        case .widget:
            ZStack {
                if theme == .artwork {
                    ArtworkMeshBackdrop(palette: palette, isPlaying: playing)
                } else {
                    theme.backgroundColor
                }

                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(title) — \(artist)")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(theme.mutedTextColor)
                            .lineLimit(1)
                        Text(line)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(theme.textColor)
                            .lineLimit(2)
                        Text(next)
                            .font(.system(size: 13))
                            .foregroundColor(theme.mutedTextColor)
                            .lineLimit(1)
                        HStack(spacing: 18) {
                            Image(systemName: "backward.fill")
                            Image(systemName: playing ? "pause.fill" : "play.fill")
                            Image(systemName: "forward.fill")
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(theme.textColor)
                        .padding(.top, 4)
                    }
                    Spacer(minLength: 4)
                    if coverStyle == .vinyl {
                        if vinylMotion != .staticDisc {
                            TimerAnimatedVinylView(
                                artworkData: model?.artworkData,
                                artworkImage: model?.artworkImage,
                                diameter: 88,
                                motion: vinylMotion,
                                showsTonearm: true,
                                isPlaying: true
                            )
                        } else {
                            VinylRecordView(
                                artworkData: model?.artworkData,
                                artworkImage: model?.artworkImage,
                                diameter: 88,
                                labelDiameter: 56,
                                isSpinning: playing,
                                showsTonearm: true,
                                isPlaying: playing,
                                animateTonearm: true
                            )
                        }
                    } else {
                        CoverArtworkView(
                            artworkData: model?.artworkData,
                            artworkImage: model?.artworkImage,
                            cornerRadius: 12,
                            artworkColorHex: model?.artworkColorHex
                        )
                        .frame(width: 82, height: 82)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .padding(14)
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.white.opacity(0.10), lineWidth: 0.5))

        case .carPlay:
            HStack(spacing: 10) {
                VStack(spacing: 8) {
                    CoverArtworkView(
                        artworkData: model?.artworkData,
                        artworkImage: model?.artworkImage,
                        cornerRadius: 10,
                        artworkColorHex: model?.artworkColorHex
                    )
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Text(title)
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    HStack(spacing: 12) {
                        Image(systemName: "backward.fill")
                        Image(systemName: playing ? "pause.fill" : "play.fill")
                        Image(systemName: "forward.fill")
                    }
                    .font(.caption2)
                    .foregroundColor(.white)
                }
                .frame(maxWidth: .infinity)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(hex: 0x16161A)))

                ZStack {
                    if theme == .artwork {
                        ArtworkMeshBackdrop(palette: palette, isPlaying: playing, intensity: 0.78)
                    } else {
                        theme.backgroundColor
                    }
                    VStack(spacing: 6) {
                        Text(line)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(theme.textColor)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                        Text(next)
                            .font(.system(size: 12))
                            .foregroundColor(theme.mutedTextColor)
                            .lineLimit(1)
                    }
                    .padding(10)
                }
                .frame(maxWidth: .infinity, minHeight: 112)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(hex: 0x0B0B0D)))

        case .lockIsland:
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform")
                            .font(.caption.weight(.bold))
                            .foregroundColor(AppTheme.darkAccent)
                        MarqueeLyricText(text: line, font: .caption.weight(.semibold), color: .white)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(Capsule().fill(Color.black))

                    CoverArtworkView(
                        artworkData: model?.artworkData,
                        artworkImage: model?.artworkImage,
                        cornerRadius: 17,
                        artworkColorHex: model?.artworkColorHex
                    )
                    .frame(width: 34, height: 34)
                    .clipShape(Circle())
                }

                ZStack {
                    ArtworkMeshBackdrop(palette: palette, isPlaying: playing)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(line)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                            .lineLimit(2)
                        Text(next)
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.65))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
    }

    private func swatchButton(for item: WidgetTheme) -> some View {
        let selected = theme == item
        return Button {
            Haptics.selection()
            themeRaw = item.rawValue
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    if item == .artwork, let img = model?.artworkImage {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 44, height: 44)
                            .blur(radius: 4)
                            .clipShape(Circle())
                            .overlay(Circle().fill(Color.black.opacity(0.22)))
                    } else {
                        Circle()
                            .fill(swatchFill(for: item))
                            .frame(width: 44, height: 44)
                    }
                    Circle()
                        .stroke(item == .ivoryWhite ? Color.black.opacity(0.12) : Color.white.opacity(0.22), lineWidth: 0.75)
                        .frame(width: 44, height: 44)
                    if item == .artwork {
                        Image(systemName: "sparkles")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                            .shadow(color: .black.opacity(0.45), radius: 2)
                    }
                }
                .padding(3)
                .overlay(
                    Circle()
                        .stroke(selected ? AppTheme.accent(scheme) : Color.clear, lineWidth: 2)
                        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.85), value: selected)
                )

                Text(swatchShortLabel(for: item))
                    .font(.caption2.weight(selected ? .bold : .medium))
                    .foregroundColor(selected ? AppTheme.fg(scheme) : AppTheme.muted(scheme))
            }
        }
        .buttonStyle(TactileButtonStyle(pressedScale: 0.92, haptic: false))
        .accessibilityLabel("\(item.displayName) theme")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func swatchFill(for item: WidgetTheme) -> LinearGradient {
        switch item {
        case .artwork:
            return LinearGradient(colors: [Color(hex: 0xFF9845), Color(hex: 0x5B21B6)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .pitchBlack:
            return LinearGradient(colors: [Color.black, Color(hex: 0x111113)], startPoint: .top, endPoint: .bottom)
        case .simpleSlate:
            return LinearGradient(colors: [Color(hex: 0x2B2B30), Color(hex: 0x18181B)], startPoint: .top, endPoint: .bottom)
        case .ivoryWhite:
            return LinearGradient(colors: [Color(hex: 0xFAF9F6), Color(hex: 0xE6E4DD)], startPoint: .top, endPoint: .bottom)
        }
    }

    private func swatchShortLabel(for item: WidgetTheme) -> String {
        switch item {
        case .artwork: return "Cover"
        case .pitchBlack: return "OLED"
        case .simpleSlate: return "Slate"
        case .ivoryWhite: return "Ivory"
        }
    }

    private var offsetLabel: String {
        if offsetMs == 0 { return "0.0s" }
        return String(format: "%+.2gs", Double(offsetMs) / 1000.0)
    }

    private func updateOffset(_ raw: Int) {
        let clamped = max(-5000, min(5000, raw))
        offsetMs = clamped
        if let model {
            model.setLyricOffset(to: clamped)
        } else {
            SharedWidgetStore.updateSettings { $0.lyricOffsetMs = clamped }
        }
    }
}
