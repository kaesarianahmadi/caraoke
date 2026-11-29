import AppIntents
import SwiftUI
import UIKit

/// Home screen: minimal, de-boxed 3-anchor architecture (Header, Live Surface Showcase,
/// Compact Stage Launcher) seated above a tappable translucent Bottom Player Dock.
struct HomeView: View {
    @ObservedObject var model: RideModeViewModel
    @State private var showSettings = false
    @State private var showSurfaceStudio = false
    @State private var showPaywall = false
    @State private var showSpotifySetup = false
    @State private var showHelp = false
    @State private var showLyricsPage = false
    @State private var didAutoOpen = false
    @State private var selectedSurface: ExternalSurfaceTab = .island
    @State private var toast: SonnerToastItem? = nil
    @StateObject private var purchases = PurchaseManager()
    @Namespace private var stageZoom

    @AppStorage(AppearanceSettings.boldTextKey) private var boldText = true
    @AppStorage(AppearanceSettings.backdropStyleKey) private var backdropRaw = LyricsBackdropStyle.ambientCover.rawValue
    @AppStorage(AppearanceSettings.showTranslationsKey) private var showTranslations = true
    @AppStorage(AppearanceSettings.autoOpenLyricsKey) private var autoOpenLyrics = false
    @AppStorage("widget.theme") private var widgetThemeRaw = WidgetTheme.artwork.rawValue
    @AppStorage("widget.coverStyle") private var widgetCoverRaw = WidgetCoverStyle.vinyl.rawValue

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var backdropStyle: LyricsBackdropStyle { LyricsBackdropStyle(rawValue: backdropRaw) ?? .ambientCover }
    private var widgetTheme: WidgetTheme { WidgetTheme(rawValue: widgetThemeRaw) ?? .artwork }
    private var widgetCoverStyle: WidgetCoverStyle { WidgetCoverStyle(rawValue: widgetCoverRaw) ?? .vinyl }

    var body: some View {
        ZStack(alignment: .bottom) {
            AppTheme.bg(scheme).ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    headerBar
                    alertBanner
                    liveSurfaceSection
                    stageLauncherStrip

                    Text("Use while parked · Designed for passengers")
                        .font(.caption2)
                        .foregroundColor(AppTheme.subtle(scheme))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 2)
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 18)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    SonnerToastBanner(toast: $toast)
                        .padding(.horizontal, 16)

                    dockedPlayerBar
                        .padding(.horizontal, 14)
                        .padding(.bottom, 8)
                }
                .background(alignment: .bottom) {
                    ProgressiveEdgeBlur(edge: .bottom, tint: AppTheme.bg(scheme), height: 104)
                        .ignoresSafeArea(edges: .bottom)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(isPresented: $showSettings) {
            SettingsView(
                model: model,
                purchases: purchases,
                presentingPaywall: $showPaywall,
                spotifyAuth: model.spotifyAuth
            )
        }
        .navigationDestination(isPresented: $showSurfaceStudio) {
            WidgetSettingsView(model: model)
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
            .tint(AppTheme.accent(scheme))
            .environment(\.legibilityWeight, .regular)
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView(purchases: purchases, onDismiss: { showPaywall = false })
                .presentationDetents([.large])
                .environment(\.legibilityWeight, .regular)
        }
        .sheet(isPresented: $showSpotifySetup) {
            SpotifySetupView(spotifyAuth: model.spotifyAuth, onConnected: {
                model.selectMusicSource(.spotify)
            })
            .environment(\.legibilityWeight, .regular)
        }
        .fullScreenCover(isPresented: $showLyricsPage) {
            LyricsPageView(model: model)
                .navigationTransition(.zoom(sourceID: "stageCard", in: stageZoom))
        }
        .onAppear {
            if autoOpenLyrics, !didAutoOpen {
                didAutoOpen = true
                showLyricsPage = true
            }
        }
        .onOpenURL { url in
            if url.host == "lyrics" || url.path == "/lyrics" {
                model.seedFromSharedPayload()
                showLyricsPage = true
            }
        }
    }

    // MARK: - Header Bar (SF Pro Display Bold, Zero Telemetry Dots)

    private var headerBar: some View {
        HStack(spacing: 10) {
            CaraokeLogo(size: 30)
            Text("Caraoke")
                .font(.system(size: 32, weight: .bold))
                .tracking(-0.6)
                .foregroundColor(AppTheme.fg(scheme))
                .lineLimit(1)

            Spacer(minLength: 8)

            HStack(spacing: 0) {
                Button {
                    showHelp = true
                } label: {
                    Image(systemName: "questionmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(AppTheme.fg(scheme))
                        .frame(width: CockpitMetrics.hitTarget, height: CockpitMetrics.hitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TactileButtonStyle(pressedScale: 0.92))
                .accessibilityLabel("Help and setup")

                Rectangle()
                    .fill(AppTheme.rim(scheme))
                    .frame(width: 0.5, height: 18)

                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(AppTheme.fg(scheme))
                        .frame(width: CockpitMetrics.hitTarget, height: CockpitMetrics.hitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TactileButtonStyle(pressedScale: 0.92))
                .accessibilityLabel("Settings")
            }
            .background(Capsule().fill(.ultraThinMaterial))
            .overlay(Capsule().stroke(AppTheme.rim(scheme), lineWidth: 0.5))
        }
    }

    // MARK: - Conditional Permission / Beta Callout

    @ViewBuilder
    private var alertBanner: some View {
        if model.appleMusicAuthDenied && model.activeSource != .spotify {
            gateBanner(
                icon: "exclamationmark.triangle.fill",
                tint: AppTheme.warn,
                title: "Media & Apple Music permission denied",
                cta: "Settings"
            ) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        } else if model.spotifyNeedsAllowlist && model.activeSource != .appleMusic {
            gateBanner(
                icon: "key.fill",
                tint: AppTheme.warn,
                title: "Spotify shared beta limit (403) — add your free Client ID",
                cta: "Setup"
            ) {
                showSpotifySetup = true
            }
        } else if let issue = model.liveActivityGateMessage {
            gateBanner(
                icon: "lock.slash.fill",
                tint: AppTheme.err,
                title: "\(issue) — enable Live Activities in iOS Settings",
                cta: "Settings"
            ) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        }
    }

    private func gateBanner(icon: String, tint: Color, title: String, cta: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundColor(tint)
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundColor(AppTheme.fg(scheme))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button(cta, action: action)
                .font(.caption.weight(.bold))
                .foregroundColor(tint == AppTheme.err ? .white : .black)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(tint))
                .buttonStyle(TactileButtonStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(tint.opacity(scheme == .dark ? 0.12 : 0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(tint.opacity(0.28), lineWidth: 0.75)
        )
    }

    // MARK: - Section 1: Unboxed Live Lyrics Surface Showcase

    private var liveSurfaceSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Section header directly on canvas
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Live Lyrics")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundColor(AppTheme.fg(scheme))
                    Text("Dynamic Island, Lock Screen & CarPlay")
                        .font(.caption)
                        .foregroundColor(AppTheme.muted(scheme))
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Button {
                    showSurfaceStudio = true
                } label: {
                    HStack(spacing: 3) {
                        Text("Tune")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(AppTheme.fg(scheme).opacity(0.82))
                    .frame(minHeight: 34)
                    .padding(.horizontal, 12)
                    .background(Capsule().fill(AppTheme.surface(scheme)))
                    .overlay(Capsule().stroke(AppTheme.rim(scheme), lineWidth: 0.5))
                }
                .buttonStyle(TactileButtonStyle())
                .accessibilityLabel("Customize widgets and surfaces")

                Group {
                    if model.isOn {
                        Button(intent: StopRideModeIntent()) {
                            liveToggleCapsule
                        }
                    } else {
                        Button(intent: StartRideModeIntent()) {
                            liveToggleCapsule
                        }
                    }
                }
                .buttonStyle(TactileButtonStyle(pressedScale: 0.94))
                .accessibilityLabel("Live Lyrics")
                .accessibilityValue(model.isOn ? "On" : "Off")
            }

            // Sliding segmented bar (motion-primitives AnimatedBackground)
            AnimatedSegmentedBar(
                options: ExternalSurfaceTab.allCases,
                selection: $selectedSurface
            ) { $0.rawValue }

            // Live Interactive Preview Stage (BlurCrossfade)
            ZStack {
                surfacePreviewStage
                    .id(selectedSurface)
                    .transition(.blurCrossfade(reduceMotion: reduceMotion))
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: selectedSurface)

            // Quiet unboxed footer (no colored status dot)
            HStack(spacing: 8) {
                Text(deckStatusText)
                    .font(.caption.weight(.medium))
                    .foregroundColor(AppTheme.muted(scheme))
                    .lineLimit(1)
                    .contentTransition(reduceMotion ? ContentTransition.identity : ContentTransition.opacity)

                Spacer(minLength: 8)

                Button(intent: ResyncWidgetIntent()) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .bold))
                        Text("Resync")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundColor(AppTheme.accent(scheme))
                    .frame(minHeight: 32)
                    .padding(.horizontal, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(TactileButtonStyle())
                .simultaneousGesture(TapGesture().onEnded {
                    toast = SonnerToastItem(
                        icon: "arrow.clockwise",
                        message: "Resyncing lyrics & widgets",
                        tint: AppTheme.darkAccent,
                        undoTitle: nil,
                        undoAction: nil
                    )
                })
            }
            .padding(.horizontal, 2)
        }
    }

    @ViewBuilder
    private var surfacePreviewStage: some View {
        let previewLine = model.currentLine.isEmpty
            ? (model.trackTitle.isEmpty ? "Play music to light up lyrics" : model.trackTitle)
            : model.currentLine
        let previewNext = model.nextLine ?? (model.trackArtist.isEmpty ? "Synced on-device across every screen" : model.trackArtist)

        switch selectedSurface {
        case .island:
            VStack(spacing: 12) {
                // Miniature Dynamic Island pill + detached circular cover bubble
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: model.isPlaybackActive ? "waveform" : "music.note")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(AppTheme.darkAccent)
                        MarqueeLyricText(
                            text: previewLine,
                            font: .system(size: 13, weight: .semibold),
                            color: .white
                        )
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .frame(maxWidth: .infinity)
                    .background(Capsule().fill(Color.black))
                    .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.5))

                    CoverArtworkView(
                        artworkData: model.artworkData,
                        artworkImage: model.artworkImage,
                        cornerRadius: 18,
                        artworkColorHex: model.artworkColorHex
                    )
                    .frame(width: 36, height: 36)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.5))
                }

                // Vivid song-adaptive 3-line lyric card below the Island
                ZStack(alignment: .bottomTrailing) {
                    ArtworkMeshBackdrop(
                        palette: model.artworkPalette,
                        isPlaying: model.isPlaybackActive,
                        oledBlack: backdropStyle == .oledBlack
                    )

                    VStack(spacing: 6) {
                        if let prev = model.previousLines.last, !prev.isEmpty {
                            Text(prev)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.white.opacity(0.45))
                                .lineLimit(1)
                        }
                        Text(previewLine)
                            .font(.system(size: 17, weight: boldText ? .bold : .semibold))
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                        Text(previewNext)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.white.opacity(0.62))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 22)

                    Button(intent: ResyncWidgetIntent()) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white.opacity(0.75))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(TactileButtonStyle(pressedScale: 0.9))
                    .padding(10)
                    .accessibilityLabel("Resync Live Activity")
                }
                .frame(minHeight: 132)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 0.5)
                )
            }

        case .lock:
            ZStack {
                ArtworkMeshBackdrop(
                    palette: model.artworkPalette,
                    isPlaying: model.isPlaybackActive,
                    oledBlack: backdropStyle == .oledBlack
                )

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        CoverArtworkView(
                            artworkData: model.artworkData,
                            artworkImage: model.artworkImage,
                            cornerRadius: 6,
                            artworkColorHex: model.artworkColorHex
                        )
                        .frame(width: 22, height: 22)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                        Text(model.trackTitle.isEmpty ? "Lock Screen" : "\(model.trackTitle)\(model.trackArtist.isEmpty ? "" : " · \(model.trackArtist)")")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white.opacity(0.76))
                            .lineLimit(1)

                        Spacer()
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        if let prev = model.previousLines.last, !prev.isEmpty {
                            Text(prev)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.white.opacity(0.42))
                                .lineLimit(1)
                        }
                        Text(previewLine)
                            .font(.system(size: 18, weight: boldText ? .bold : .semibold))
                            .foregroundColor(.white)
                            .lineLimit(2)
                        Text(previewNext)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.white.opacity(0.60))
                            .lineLimit(1)
                    }

                    DockedProgressHairline(clock: model.clock, trackColor: .white.opacity(0.18), fillColor: .white.opacity(0.88))
                }
                .padding(16)
            }
            .frame(minHeight: 152)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 0.5)
            )

        case .carPlay:
            // Sleek dark CarPlay dashboard bezel (works cleanly in Light & Dark mode)
            HStack(spacing: 10) {
                // Miniature CarPlay Player Tile
                VStack(spacing: 7) {
                    CoverArtworkView(
                        artworkData: model.artworkData,
                        artworkImage: model.artworkImage,
                        cornerRadius: 10,
                        artworkColorHex: model.artworkColorHex
                    )
                    .frame(width: 54, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 0.5))

                    Text(model.trackTitle.isEmpty ? "CarPlay Player" : model.trackTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    HStack(spacing: 14) {
                        Image(systemName: "backward.fill")
                        Image(systemName: model.isPlaybackActive ? "pause.fill" : "play.fill")
                        Image(systemName: "forward.fill")
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color(hex: 0x16161A))
                )

                // Miniature CarPlay Lyrics Tile
                ZStack {
                    ArtworkMeshBackdrop(
                        palette: model.artworkPalette,
                        isPlaying: model.isPlaybackActive,
                        oledBlack: backdropStyle == .oledBlack,
                        intensity: 0.78
                    )
                    VStack(spacing: 4) {
                        if let prev = model.previousLines.last, !prev.isEmpty {
                            Text(prev)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.white.opacity(0.42))
                                .lineLimit(1)
                        }
                        Text(previewLine)
                            .font(.system(size: 13, weight: boldText ? .bold : .semibold))
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                        Text(previewNext)
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.62))
                            .lineLimit(1)
                    }
                    .padding(12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.10), lineWidth: 0.5))
            }
            .frame(height: 152)
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color(hex: 0x0B0B0D))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(AppTheme.rim(scheme), lineWidth: 0.5)
            )

        case .widget:
            // True-to-ship 2x4 Home Screen Vinyl Widget preview with turntable tonearm
            ZStack {
                if widgetTheme == .artwork {
                    ArtworkMeshBackdrop(
                        palette: model.artworkPalette,
                        isPlaying: model.isPlaybackActive,
                        oledBlack: false
                    )
                } else {
                    widgetTheme.backgroundColor
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(model.trackTitle.isEmpty ? "Home Screen Widget" : "\(model.trackTitle)\(model.trackArtist.isEmpty ? "" : " — \(model.trackArtist)")")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(widgetTheme.mutedTextColor)
                            .lineLimit(1)

                        Spacer(minLength: 0)

                        Text(previewLine)
                            .font(.system(size: 15, weight: boldText ? .bold : .semibold))
                            .foregroundColor(widgetTheme.textColor)
                            .lineLimit(2)
                        Text(previewNext)
                            .font(.system(size: 12))
                            .foregroundColor(widgetTheme.mutedTextColor)
                            .lineLimit(1)

                        Spacer(minLength: 0)

                        HStack(spacing: 18) {
                            Image(systemName: "backward.fill")
                            Image(systemName: model.isPlaybackActive ? "pause.fill" : "play.fill")
                            Image(systemName: "forward.fill")
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(widgetTheme.textColor.opacity(0.88))
                    }

                    Spacer(minLength: 4)

                    if widgetCoverStyle == .vinyl {
                        VinylRecordView(
                            artworkData: model.artworkData,
                            artworkImage: model.artworkImage,
                            diameter: 102,
                            labelDiameter: 66,
                            isSpinning: model.isPlaybackActive,
                            showsTonearm: true,
                            isPlaying: model.isPlaybackActive,
                            animateTonearm: true
                        )
                    } else {
                        CoverArtworkView(
                            artworkData: model.artworkData,
                            artworkImage: model.artworkImage,
                            cornerRadius: 14,
                            artworkColorHex: model.artworkColorHex
                        )
                        .frame(width: 96, height: 96)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 0.5))
                    }
                }
                .padding(16)
            }
            .frame(height: 152)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(AppTheme.rim(scheme), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.08), radius: 12, y: 4)
        }
    }

    private var liveToggleCapsule: some View {
        ZStack(alignment: model.isOn ? .trailing : .leading) {
            Capsule()
                .fill(model.isOn ? AppTheme.accent(scheme) : AppTheme.muted(scheme).opacity(0.28))
            Circle()
                .fill(.white)
                .frame(width: 26, height: 26)
                .padding(2)
                .shadow(color: .black.opacity(0.22), radius: 1.5, y: 1)
        }
        .frame(width: 50, height: 30)
        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84), value: model.isOn)
    }

    private var deckStatusText: String {
        if !model.isOn { return "Off — switch on for Lock Screen & CarPlay" }
        if model.hasActiveActivity { return "Mirroring on Lock Screen & CarPlay" }
        return "Ready — waiting for music playback"
    }

    // MARK: - Section 2: Compact Full-Screen Stage Launcher (No Duplicated Lyric Stack)

    private var stageLauncherStrip: some View {
        Button {
            showLyricsPage = true
        } label: {
            ZStack {
                ArtworkMeshBackdrop(
                    palette: model.artworkPalette,
                    isPlaying: model.isPlaybackActive,
                    oledBlack: backdropStyle == .oledBlack,
                    intensity: 0.92
                )

                HStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(AppTheme.darkAccent)
                        .frame(width: 3, height: 34)

                    VStack(alignment: .leading, spacing: 3) {
                        if model.lyricStatus == .loading && model.currentLine.isEmpty {
                            TextShimmer(
                                text: "Finding synced lyrics…",
                                font: .system(size: 16, weight: .semibold),
                                baseColor: .white.opacity(0.55),
                                highlightColor: .white
                            )
                        } else if model.trackTitle.isEmpty {
                            Text("Full-Screen Stage")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(.white)
                            Text("Tap to open portrait lyrics & Bluetooth offset")
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.66))
                                .lineLimit(1)
                        } else {
                            Text(model.currentLine.isEmpty ? "Instrumental…" : model.currentLine)
                                .font(.system(size: 17, weight: boldText ? .bold : .semibold))
                                .foregroundColor(.white)
                                .lineLimit(2)
                            if showTranslations, let tr = model.currentTranslation, !tr.isEmpty {
                                Text(tr)
                                    .font(.caption.weight(.medium))
                                    .foregroundColor(.white.opacity(0.72))
                                    .lineLimit(1)
                            } else {
                                Text("Tap to open full lyrics & sync offset")
                                    .font(.caption)
                                    .foregroundColor(.white.opacity(0.62))
                                    .lineLimit(1)
                            }
                        }
                    }

                    Spacer(minLength: 8)

                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white.opacity(0.9))
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
            }
            .frame(minHeight: 78)
            .clipShape(RoundedRectangle(cornerRadius: CockpitMetrics.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: CockpitMetrics.cardRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 0.5)
            )
            .matchedTransitionSource(id: "stageCard", in: stageZoom)
        }
        .buttonStyle(TactileButtonStyle(pressedScale: 0.98))
        .accessibilityLabel("Open full-screen lyrics stage")
    }

    // MARK: - Section 3: Tappable Floating Bottom Player Dock

    private var dockedPlayerBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                // Tappable cover + title expands directly into Full-Screen Lyrics
                Button {
                    showLyricsPage = true
                } label: {
                    HStack(spacing: 10) {
                        CoverArtworkView(
                            artworkData: model.artworkData,
                            artworkImage: model.artworkImage,
                            cornerRadius: 10,
                            artworkColorHex: model.artworkColorHex
                        )
                        .frame(width: 42, height: 42)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color.white.opacity(0.10), lineWidth: 0.5)
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.trackTitle.isEmpty ? "Not Playing" : model.trackTitle)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(AppTheme.fg(scheme))
                                .lineLimit(1)
                            Text(model.trackArtist.isEmpty ? "Tap to open lyrics · \(sourceLabel)" : model.trackArtist)
                                .font(.system(size: 12))
                                .foregroundColor(AppTheme.muted(scheme))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(TactileButtonStyle(pressedScale: 0.98))
                .accessibilityLabel("Open full lyrics for \(model.trackTitle.isEmpty ? "current track" : model.trackTitle)")

                HStack(spacing: 0) {
                    Button {
                        Task { await model.transport(.previous) }
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(AppTheme.fg(scheme))
                            .frame(width: 40, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(TactileButtonStyle(pressedScale: 0.88))
                    .accessibilityLabel("Previous track")

                    Button {
                        Task { await model.transport(.playPause) }
                    } label: {
                        Image(systemName: model.isPlaybackActive ? "pause.fill" : "play.fill")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(AppTheme.fg(scheme))
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 40, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(TactileButtonStyle(pressedScale: 0.88))
                    .accessibilityLabel(model.isPlaybackActive ? "Pause" : "Play")

                    Button {
                        Task { await model.transport(.next) }
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(AppTheme.fg(scheme))
                            .frame(width: 40, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(TactileButtonStyle(pressedScale: 0.88))
                    .accessibilityLabel("Next track")
                }

                Menu {
                    Button { model.selectMusicSource(.auto) } label: {
                        Label("Automatic", systemImage: model.activeSource == .auto ? "checkmark" : "sparkles")
                    }
                    Button { model.selectMusicSource(.appleMusic) } label: {
                        Label("Apple Music", systemImage: model.activeSource == .appleMusic ? "checkmark" : "music.note")
                    }
                    Button {
                        if model.spotifyAuth.isConnected {
                            model.selectMusicSource(.spotify)
                        } else {
                            showSpotifySetup = true
                        }
                    } label: {
                        Label(model.spotifyAuth.isConnected ? "Spotify" : "Connect Spotify…",
                              systemImage: model.activeSource == .spotify ? "checkmark" : "dot.radiowaves.left.and.right")
                    }
                } label: {
                    Group {
                        if model.activeSource == .spotify || (model.activeSource == .auto && model.spotifyConnected) {
                            SpotifyLogo(size: 26)
                        } else {
                            AppleMusicLogo(size: 26)
                        }
                    }
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Music source: \(sourceLabel)")
            }
            .padding(.horizontal, CockpitMetrics.consolePadding)
            .padding(.top, 6)
            .padding(.bottom, 5)

            DockedProgressHairline(
                clock: model.clock,
                trackColor: AppTheme.border(scheme).opacity(0.6),
                fillColor: AppTheme.accent(scheme)
            )
            .padding(.horizontal, CockpitMetrics.consolePadding)
            .padding(.bottom, 6)
        }
        .background(
            RoundedRectangle(cornerRadius: CockpitMetrics.consoleRadius, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: CockpitMetrics.consoleRadius, style: .continuous)
                        .fill(AppTheme.surface(scheme).opacity(scheme == .dark ? 0.55 : 0.65))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: CockpitMetrics.consoleRadius, style: .continuous)
                .stroke(AppTheme.rim(scheme), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.10), radius: 16, y: 6)
    }

    private var sourceLabel: String {
        switch model.activeSource {
        case .auto: return model.spotifyConnected ? "Spotify · Auto" : "Apple Music · Auto"
        case .appleMusic: return "Apple Music"
        case .spotify: return "Spotify"
        }
    }
}

/// Isolated 4 Hz progress hairline so HomeView never re-layouts on every sync tick.
private struct DockedProgressHairline: View {
    @ObservedObject var clock: PlaybackClock
    var trackColor: Color
    var fillColor: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(trackColor)
                Capsule()
                    .fill(fillColor)
                    .frame(width: geo.size.width * max(0, min(1, clock.progress)))
            }
        }
        .frame(height: 2)
    }
}
