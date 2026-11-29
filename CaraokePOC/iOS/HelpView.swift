import SwiftUI
import UIKit

/// Visual setup & troubleshooting guide with animated topic pills, BlurCrossfade
/// transitions, Light Mode-safe diagrams, accurate on-device sync copy, and Sonner toast.
struct HelpView: View {
    enum Topic: String, CaseIterable, Identifiable {
        case quickStart = "Quick Start"
        case carPlay = "CarPlay"
        case lockedPhone = "Locked Phone"
        case spotify = "Spotify"
        case widgets = "Widgets"
        var id: String { rawValue }
    }

    @State private var topic: Topic = .quickStart
    @State private var toast: SonnerToastItem? = nil
    @Namespace private var topicPillNS
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            AppTheme.bg(scheme).ignoresSafeArea()

            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Topic.allCases) { item in
                            let selected = topic == item
                            Button {
                                guard topic != item else { return }
                                Haptics.selection()
                                if reduceMotion {
                                    topic = item
                                } else {
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                                        topic = item
                                    }
                                }
                            } label: {
                                Text(item.rawValue)
                                    .font(.caption.weight(selected ? .bold : .medium))
                                    .foregroundColor(selected ? AppTheme.onAccent(scheme) : AppTheme.fg(scheme))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background {
                                        if selected {
                                            Capsule()
                                                .fill(AppTheme.accent(scheme))
                                                .matchedGeometryEffect(id: "helpTopicPill", in: topicPillNS)
                                        } else {
                                            Capsule()
                                                .fill(AppTheme.surface(scheme))
                                                .overlay(Capsule().stroke(AppTheme.rim(scheme), lineWidth: 0.75))
                                        }
                                    }
                            }
                            .buttonStyle(TactileButtonStyle(pressedScale: 0.94, haptic: false))
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                }

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        topicDiagram
                        topicSteps
                        docsLink
                    }
                    .id(topic)
                    .transition(.blurCrossfade(reduceMotion: reduceMotion))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .padding(.bottom, 54)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: topic)
            }

            SonnerToastBanner(toast: $toast)
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
        }
        .navigationTitle("Setup & Help")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var topicDiagram: some View {
        switch topic {
        case .quickStart:
            diagramCard(title: "Home Overview") {
                VStack(spacing: 8) {
                    HStack {
                        Text("Live Lyrics")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                        Spacer()
                        Capsule().fill(AppTheme.darkAccent).frame(width: 34, height: 18)
                    }
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .frame(height: 44)
                        .overlay(Text("Surface Preview · Island / Lock / CarPlay / Widget").font(.caption2).foregroundColor(.white.opacity(0.78)))
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.12))
                        .frame(height: 32)
                        .overlay(Text("Bottom Player Bar · Tap for Full Lyrics").font(.caption2).foregroundColor(.white.opacity(0.85)))
                }
            }

        case .carPlay:
            diagramCard(title: "CarPlay Dashboard Split-Screen") {
                HStack(spacing: 10) {
                    VStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.14)).frame(width: 46, height: 46)
                        Text("Player Tile").font(.caption2).foregroundColor(.white.opacity(0.75))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06)))

                    ZStack(alignment: .topTrailing) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Current lyric").font(.caption.weight(.bold)).foregroundColor(.white)
                            Text("Next line").font(.caption2).foregroundColor(.white.opacity(0.6))
                            Spacer(minLength: 4)
                            Text("Tap tile to resync").font(.system(size: 10)).foregroundColor(AppTheme.darkAccent)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.black))

                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(AppTheme.darkAccent)
                            .padding(6)
                    }
                }
            }

        case .lockedPhone:
            diagramCard(title: "On-Device Sync + Resync") {
                HStack(spacing: 12) {
                    Image(systemName: "lock.iphone")
                        .font(.title2)
                        .foregroundColor(AppTheme.darkAccent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("On-device Live Activity sync while locked")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                        Text("Switched songs from the steering wheel? Tap any widget tile or the Lock Screen refresh icon to re-anchor.")
                            .font(.caption2)
                            .foregroundColor(.white.opacity(0.72))
                    }
                }
            }

        case .spotify:
            diagramCard(title: "Canonical Redirect URI") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(SpotifyAuth.redirectURI)
                        .font(.subheadline.weight(.bold).monospaced())
                        .foregroundColor(Color(hex: 0x1DB954))
                    Button {
                        UIPasteboard.general.string = SpotifyAuth.redirectURI
                        Haptics.success()
                        toast = SonnerToastItem(
                            icon: "checkmark.circle.fill",
                            message: "Copied Redirect URI",
                            tint: Color(hex: 0x1DB954),
                            undoTitle: nil,
                            undoAction: nil
                        )
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "doc.on.doc")
                            Text("Copy Redirect URI")
                        }
                        .font(.caption.weight(.bold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color(hex: 0x1DB954)))
                    }
                    .buttonStyle(TactileButtonStyle(haptic: false))
                }
            }

        case .widgets:
            diagramCard(title: "Small, Medium & Large Widgets") {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.1)).frame(width: 48, height: 48)
                        .overlay(Text("S").font(.caption.weight(.bold)).foregroundColor(.white))
                    RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.1)).frame(width: 96, height: 48)
                        .overlay(Text("M · Vinyl").font(.caption.weight(.bold)).foregroundColor(.white))
                    RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.1)).frame(width: 64, height: 64)
                        .overlay(Text("L").font(.caption.weight(.bold)).foregroundColor(.white))
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private var topicSteps: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch topic {
            case .quickStart:
                step("1", "Pick Apple Music or Spotify from the bottom player bar or Settings → Music Sources.")
                step("2", "Turn Live Lyrics ON at the top of Home.")
                step("3", "Allow Live Activities in iOS Settings → Caraoke → Live Activities.")
            case .carPlay:
                step("1", "Connect iPhone via wired or wireless CarPlay and open the CarPlay Dashboard.")
                step("2", "Add Caraoke widgets in iOS Settings → General → CarPlay → Your Car → Widgets.")
                step("3", "On touchscreen CarPlay, tap any lyric/hybrid tile or the player cover to resync.")
                step("4", "If wireless CarPlay audio lags behind lyrics, adjust Bluetooth Sync Offset (±0.25s) in Full-Screen Lyrics or Surface Studio.")
            case .lockedPhone:
                step("1", "Turn Live Lyrics ON before locking so Caraoke's on-device sync session keeps Dynamic Island, Lock Screen, and CarPlay moving.")
                step("2", "If you skip or pause from the steering wheel while locked, tap a widget tile or the Lock Screen refresh icon to resync.")
                step("3", "For Apple Music, full track resync runs inside Caraoke; Spotify widgets can self-repair directly.")
            case .spotify:
                step("1", "Open Settings → Music Sources → Spotify (or tap the bottom player bar source badge) and tap Connect with Spotify.")
                step("2", "If you hit the 5-user beta limit (HTTP 403), expand 'Use your own free Client ID' inside Spotify Setup.")
                step("3", "In developer.spotify.com/dashboard, add Redirect URI: \(SpotifyAuth.redirectURI)")
                step("4", "Paste your Client ID and tap Save Custom ID & Connect.")
            case .widgets:
                step("1", "Long-press Home Screen → Edit → Add Widget → search Caraoke (Small, Medium, or Large).")
                step("2", "Customize Cover vs OLED/Slate/Ivory swatches and Vinyl vs Square art in Surface Studio (Home → Tune ›).")
                step("3", "You can also add Caraoke's Resync Lyrics button directly to Control Center.")
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(AppTheme.surface(scheme)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(AppTheme.rim(scheme), lineWidth: 0.75))
    }

    private var docsLink: some View {
        Link(destination: URL(string: "https://caraokeapp.com/docs")!) {
            HStack {
                Text("Open full web guide (caraokeapp.com/docs)")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: "arrow.up.right.square")
            }
            .foregroundColor(AppTheme.accent(scheme))
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(AppTheme.surface(scheme)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(AppTheme.rim(scheme), lineWidth: 0.75))
        }
    }

    private func diagramCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundColor(AppTheme.darkAccent)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(hex: 0x121215)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.5))
    }

    private func step(_ num: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(num)
                .font(.caption.weight(.bold))
                .foregroundColor(AppTheme.onAccent(scheme))
                .frame(width: 22, height: 22)
                .background(Circle().fill(AppTheme.accent(scheme)))
            Text(text)
                .font(.subheadline)
                .foregroundColor(AppTheme.fg(scheme))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
