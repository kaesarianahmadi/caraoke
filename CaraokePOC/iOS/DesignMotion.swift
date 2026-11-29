import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Haptic Feedback Engine

@MainActor
enum Haptics {
    static func light() {
        #if canImport(UIKit)
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.prepare()
        gen.impactOccurred()
        #endif
    }

    static func soft() {
        #if canImport(UIKit)
        let gen = UIImpactFeedbackGenerator(style: .soft)
        gen.prepare()
        gen.impactOccurred(intensity: 0.7)
        #endif
    }

    static func selection() {
        #if canImport(UIKit)
        let gen = UISelectionFeedbackGenerator()
        gen.prepare()
        gen.selectionChanged()
        #endif
    }

    static func success() {
        #if canImport(UIKit)
        let gen = UINotificationFeedbackGenerator()
        gen.prepare()
        gen.notificationOccurred(.success)
        #endif
    }
}

// MARK: - Tactile Press Button Style (emil-design-eng + 60fps.design 027)

/// Instant pointer-down compression (`0.965` in `95ms` ease-out) followed by a
/// critically damped spring release (`0.28 / 0.85`) paired with same-frame haptic.
struct TactileButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.965
    var haptic: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let animation: Animation? = reduceMotion
            ? nil
            : (configuration.isPressed
                ? Animation.easeOut(duration: 0.095)
                : Animation.spring(response: 0.28, dampingFraction: 0.85))
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(animation, value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed && haptic {
                    Task { @MainActor in Haptics.light() }
                }
            }
    }
}

// MARK: - Animated Segmented Bar (motion-primitives AnimatedBackground)

/// Sliding capsule segmented bar driven by `@Namespace` `matchedGeometryEffect`
/// with selection haptics and Reduce Motion fallback.
struct AnimatedSegmentedBar<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String

    @Namespace private var pillNamespace
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options) { option in
                let isSelected = selection == option
                Button {
                    guard selection != option else { return }
                    Haptics.selection()
                    if reduceMotion {
                        selection = option
                    } else {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            selection = option
                        }
                    }
                } label: {
                    Text(label(option))
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        .foregroundColor(isSelected ? AppTheme.fg(scheme) : AppTheme.muted(scheme))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 34)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(AppTheme.surfaceElevated(scheme))
                                    .overlay(Capsule().stroke(AppTheme.rim(scheme), lineWidth: 0.5))
                                    .shadow(color: .black.opacity(scheme == .dark ? 0.28 : 0.06), radius: 4, y: 1)
                                    .matchedGeometryEffect(id: "segmentedPill", in: pillNamespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(
            Capsule()
                .fill(scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.05))
        )
    }
}

// MARK: - Blur Crossfade Transition (motion-primitives TransitionPanel)

extension AnyTransition {
    /// Subtle 180ms-feel blurred entrance/exit with micro-scale & 4pt rise.
    static func blurCrossfade(reduceMotion: Bool) -> AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .opacity
                .combined(with: .scale(scale: 0.985))
                .combined(with: .offset(y: 4)),
            removal: .opacity
                .combined(with: .scale(scale: 0.985))
        )
    }
}

// MARK: - GPU MeshGradient Song-Adaptive Backdrop (iOS 26)

/// High-contrast, `< 0.2 ms`/frame GPU `MeshGradient` driven by 3 luminance-clamped
/// colors extracted from the current album cover, with gentle ambient drift when
/// playing and instant static freeze under Reduce Motion or OLED Black mode.
struct ArtworkMeshBackdrop: View {
    let palette: ArtworkPalette
    var isPlaying: Bool = false
    var oledBlack: Bool = false
    var intensity: Double = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if oledBlack {
            Color(hex: 0x050507)
        } else {
            let animate = isPlaying && !reduceMotion
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animate)) { timeline in
                let t = animate ? timeline.date.timeIntervalSinceReferenceDate * 0.22 : 0.0
                let dx = Float(sin(t) * 0.08)
                let dy = Float(cos(t * 0.8) * 0.07)

                let c0 = palette.primary.color
                let c1 = palette.secondary.color
                let c2 = palette.deep.color
                let mid = palette.primary.mixed(with: palette.secondary, amount: 0.5).color
                let warmAnchor = palette.deep.mixed(with: palette.primary, amount: 0.35).color

                ZStack {
                    MeshGradient(
                        width: 3,
                        height: 3,
                        points: [
                            SIMD2<Float>(0.0, 0.0), SIMD2<Float>(0.5 + dx * 0.5, 0.0), SIMD2<Float>(1.0, 0.0),
                            SIMD2<Float>(0.0, 0.5 - dy * 0.5), SIMD2<Float>(0.5 + dx, 0.48 + dy), SIMD2<Float>(1.0, 0.5 + dy * 0.5),
                            SIMD2<Float>(0.0, 1.0), SIMD2<Float>(0.5 - dx * 0.5, 1.0), SIMD2<Float>(1.0, 1.0)
                        ],
                        colors: [
                            c0, mid, c1,
                            warmAnchor, c0, c2,
                            c2, warmAnchor, c2
                        ]
                    )
                    .opacity(intensity)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.65), value: palette)

                    // Subtle contrast vignette keeps lyrics crisp across bright album covers
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.18),
                            Color.black.opacity(0.28),
                            Color.black.opacity(0.56)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
        }
    }
}

// MARK: - Marquee Lyric Text (Dynamic Lyrics ScrollText craft)

/// Smoothly glides long single-line lyrics inside narrow containers (e.g. Dynamic
/// Island preview) with feathered left/right fades; stays static when text fits
/// or when Reduce Motion is enabled.
struct MarqueeLyricText: View {
    let text: String
    var font: Font = .system(size: 13, weight: .semibold)
    var color: Color = .white
    var speed: Double = 28 // points per second

    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var offsetX: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var overflow: CGFloat { max(0, textWidth - containerWidth) }
    private var shouldScroll: Bool { overflow > 6 && !reduceMotion }

    var body: some View {
        GeometryReader { geo in
            let cw = geo.size.width
            ZStack(alignment: .leading) {
                Text(text)
                    .font(font)
                    .foregroundColor(color)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .background(
                        GeometryReader { textGeo in
                            Color.clear
                                .onAppear { textWidth = textGeo.size.width }
                                .onChange(of: text) { _, _ in
                                    textWidth = textGeo.size.width
                                }
                                .onChange(of: textGeo.size.width) { _, w in
                                    textWidth = w
                                }
                        }
                    )
                    .offset(x: shouldScroll ? offsetX : 0)
            }
            .frame(width: cw, alignment: .leading)
            .clipped()
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: shouldScroll ? .clear : .black, location: 0),
                        .init(color: .black, location: shouldScroll ? 0.06 : 0),
                        .init(color: .black, location: shouldScroll ? 0.92 : 1),
                        .init(color: shouldScroll ? .clear : .black, location: 1)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .onAppear { containerWidth = cw }
            .onChange(of: cw) { _, w in containerWidth = w }
            .task(id: "\(text)|\(Int(overflow))|\(reduceMotion)") {
                offsetX = 0
                guard shouldScroll else { return }
                let travel = overflow + 14
                let duration = max(2.2, Double(travel) / speed)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1.2))
                    guard !Task.isCancelled else { return }
                    withAnimation(.linear(duration: duration)) {
                        offsetX = -travel
                    }
                    try? await Task.sleep(for: .seconds(duration + 1.0))
                    guard !Task.isCancelled else { return }
                    offsetX = 0
                }
            }
        }
        .frame(height: 18)
    }
}

// MARK: - Text Shimmer (motion-primitives TextShimmer)

/// Sweeping highlight over loading strings (e.g. "Finding synced lyrics…").
struct TextShimmer: View {
    let text: String
    var font: Font = .system(size: 18, weight: .semibold)
    var baseColor: Color = .white.opacity(0.45)
    var highlightColor: Color = .white
    @State private var phase: CGFloat = -0.6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(text)
            .font(font)
            .foregroundColor(baseColor)
            .overlay {
                if !reduceMotion {
                    GeometryReader { geo in
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: highlightColor, location: 0.5),
                                .init(color: .clear, location: 1)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: geo.size.width * 0.55)
                        .offset(x: phase * geo.size.width)
                        .onAppear {
                            phase = -0.6
                            withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) {
                                phase = 1.2
                            }
                        }
                    }
                    .mask(Text(text).font(font))
                }
            }
    }
}

// MARK: - Rolling Tabular Time / Number Text (number-flow)

struct RollingTimeText: View {
    let text: String
    var countsDown: Bool = false
    var font: Font = .caption2.weight(.semibold)
    var color: Color = .white.opacity(0.66)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(text)
            .font(font.monospacedDigit())
            .foregroundColor(color)
            .contentTransition(reduceMotion ? ContentTransition.identity : ContentTransition.numericText(countsDown: countsDown))
            .animation(reduceMotion ? nil : Animation.snappy(duration: 0.22), value: text)
    }
}

// MARK: - Sonner Toast Banner (ask-sonner + 60fps.design 005)

struct SonnerToastItem: Equatable, Identifiable {
    let id = UUID()
    let icon: String
    let message: String
    let tint: Color
    let undoTitle: String?
    let undoAction: (() -> Void)?

    static func == (lhs: SonnerToastItem, rhs: SonnerToastItem) -> Bool {
        lhs.id == rhs.id
    }
}

struct SonnerToastBanner: View {
    @Binding var toast: SonnerToastItem?
    @State private var dragY: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let item = toast {
                HStack(spacing: 10) {
                    Image(systemName: item.icon)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(item.tint)

                    Text(item.message)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(2)

                    if let undoTitle = item.undoTitle, let undoAction = item.undoAction {
                        Spacer(minLength: 4)
                        Button {
                            Haptics.soft()
                            undoAction()
                            dismiss()
                        } label: {
                            Text(undoTitle)
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(AppTheme.darkAccent))
                        }
                        .buttonStyle(TactileButtonStyle(haptic: false))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    Capsule()
                        .fill(Color(hex: 0x16161A).opacity(0.96))
                        .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.75))
                )
                .shadow(color: .black.opacity(0.42), radius: 14, y: 6)
                .offset(y: max(-12, dragY))
                .gesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { value in
                            dragY = value.translation.height > 0 ? value.translation.height : value.translation.height * 0.2
                        }
                        .onEnded { value in
                            if value.translation.height > 28 || value.predictedEndTranslation.height > 56 {
                                dismiss()
                            } else {
                                withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.85)) {
                                    dragY = 0
                                }
                            }
                        }
                )
                .transition(
                    reduceMotion
                        ? AnyTransition.opacity
                        : AnyTransition.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.96))
                )
                .task(id: item.id) {
                    try? await Task.sleep(for: .seconds(item.undoAction != nil ? 4.0 : 2.4))
                    guard !Task.isCancelled, toast?.id == item.id else { return }
                    dismiss()
                }
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86), value: toast?.id)
    }

    private func dismiss() {
        dragY = 0
        toast = nil
    }
}

// MARK: - Inline Morph Offset Control (60fps.design 030 + Toolbar Expandable)

/// Single `±0s` pill that expands smoothly inline into `-0.25s | value | +0.25s | Reset`
/// instead of spawning a detached UIKit popover.
struct InlineMorphOffsetControl: View {
    let offsetMs: Int
    @Binding var isExpanded: Bool
    let onAdjust: (Int) -> Void
    let onReset: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var badgeText: String {
        if offsetMs == 0 { return "±0s" }
        return String(format: "%+.2gs", Double(offsetMs) / 1000.0)
    }

    var body: some View {
        HStack(spacing: isExpanded ? 6 : 0) {
            if isExpanded {
                Button {
                    Haptics.selection()
                    onAdjust(-250)
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(TactileButtonStyle(haptic: false))
                .accessibilityLabel("Shift lyrics 0.25 seconds earlier")

                Button {
                    if offsetMs != 0 {
                        Haptics.soft()
                        onReset()
                    } else {
                        toggle()
                    }
                } label: {
                    RollingTimeText(
                        text: badgeText,
                        font: .system(size: 12, weight: .bold),
                        color: offsetMs == 0 ? .white : AppTheme.darkAccent
                    )
                    .frame(minWidth: 44, minHeight: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(offsetMs == 0 ? "Collapse sync offset" : "Reset sync offset from \(badgeText)")

                Button {
                    Haptics.selection()
                    onAdjust(250)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(TactileButtonStyle(haptic: false))
                .accessibilityLabel("Shift lyrics 0.25 seconds later")

                Button {
                    toggle()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white.opacity(0.75))
                        .frame(width: 30, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Done adjusting sync offset")
            } else {
                Button {
                    toggle()
                } label: {
                    Text(badgeText)
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundColor(offsetMs == 0 ? .white.opacity(0.9) : .black)
                        .padding(.horizontal, 10)
                        .frame(minWidth: 44, minHeight: 34)
                        .background(Capsule().fill(offsetMs == 0 ? Color.white.opacity(0.14) : AppTheme.darkAccent))
                }
                .buttonStyle(TactileButtonStyle())
                .accessibilityLabel("Bluetooth sync offset \(badgeText)")
            }
        }
        .padding(.horizontal, isExpanded ? 5 : 0)
        .frame(minHeight: 40)
        .background(
            Capsule()
                .fill(isExpanded ? Color.black.opacity(0.55) : Color.clear)
                .overlay(
                    Capsule().stroke(isExpanded ? Color.white.opacity(0.16) : Color.clear, lineWidth: 0.75)
                )
        )
        .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86), value: isExpanded)
    }

    private func toggle() {
        Haptics.selection()
        if reduceMotion {
            isExpanded.toggle()
        } else {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                isExpanded.toggle()
            }
        }
    }
}

// MARK: - Progressive Edge Blur Scrim

struct ProgressiveEdgeBlur: View {
    var edge: VerticalEdge = .bottom
    var tint: Color = .black
    var height: CGFloat = 28

    var body: some View {
        LinearGradient(
            stops: edge == .bottom
                ? [
                    .init(color: tint.opacity(0), location: 0),
                    .init(color: tint.opacity(0.55), location: 0.45),
                    .init(color: tint.opacity(0.94), location: 0.82),
                    .init(color: tint, location: 1.0)
                ]
                : [
                    .init(color: tint, location: 0),
                    .init(color: tint.opacity(0.88), location: 0.25),
                    .init(color: tint.opacity(0.45), location: 0.65),
                    .init(color: tint.opacity(0), location: 1.0)
                ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: height)
        .allowsHitTesting(false)
    }
}
