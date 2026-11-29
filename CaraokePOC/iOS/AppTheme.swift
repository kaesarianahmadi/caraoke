import SwiftUI
import UIKit
import CoreImage

/// App design tokens: Pure OLED Black & Zinc for dark mode, clean Ivory White
/// for light mode, paired with Caraoke Stage Amber (`#FF9845` / `#C85A00`).
enum AppTheme {

    // MARK: - Dark palette (Pure OLED Black)
    static let darkBG              = Color(hex: 0x000000)
    static let darkSurface         = Color(hex: 0x121214)
    static let darkSurfaceElevated = Color(hex: 0x1A1A1E)
    static let darkFG              = Color(hex: 0xFFFFFF)
    static let darkMuted           = Color(hex: 0x9898A0)
    static let darkSubtle          = Color(hex: 0x5A5A62)
    static let darkBorder          = Color(hex: 0x27272A)
    static let darkAccent          = Color(hex: 0xFF9845)

    // MARK: - Light palette (Ivory White)
    static let lightBG              = Color(hex: 0xF7F7F8)
    static let lightSurface         = Color(hex: 0xFFFFFF)
    static let lightSurfaceElevated = Color(hex: 0xF0F0F3)
    static let lightFG              = Color(hex: 0x09090B)
    static let lightMuted           = Color(hex: 0x6E6E77)
    static let lightSubtle          = Color(hex: 0xA1A1AA)
    static let lightBorder          = Color(hex: 0xE4E4E7)
    static let lightAccent          = Color(hex: 0xC85A00)

    // State colors
    static let ok   = Color(hex: 0x34C759)
    static let warn = Color(hex: 0xFF9F0A)
    static let err  = Color(hex: 0xFF453A)

    /// Signature Stage Amber gradient for hero brand accents and CTAs.
    static let stageAmberGradient = LinearGradient(
        colors: [Color(hex: 0xFF9845), Color(hex: 0xFF6B2C)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    // Adaptive accessors
    static func bg(_ scheme: ColorScheme) -> Color { scheme == .dark ? darkBG : lightBG }
    static func surface(_ scheme: ColorScheme) -> Color { scheme == .dark ? darkSurface : lightSurface }
    static func surfaceElevated(_ scheme: ColorScheme) -> Color { scheme == .dark ? darkSurfaceElevated : lightSurfaceElevated }
    static func fg(_ scheme: ColorScheme) -> Color { scheme == .dark ? darkFG : lightFG }
    static func muted(_ scheme: ColorScheme) -> Color { scheme == .dark ? darkMuted : lightMuted }
    static func subtle(_ scheme: ColorScheme) -> Color { scheme == .dark ? darkSubtle : lightSubtle }
    static func border(_ scheme: ColorScheme) -> Color { scheme == .dark ? darkBorder : lightBorder }
    static func accent(_ scheme: ColorScheme) -> Color { scheme == .dark ? darkAccent : lightAccent }

    /// Accessible foreground ink placed on top of `accent(scheme)` fills.
    /// Dark Stage Amber (`#FF9845`) pairs with black ink; Light Burnt Amber (`#C85A00`) pairs with white ink.
    static func onAccent(_ scheme: ColorScheme) -> Color { scheme == .dark ? .black : .white }

    /// Optical 0.5pt top-rim / glass stroke replacing heavy 1pt gray box borders.
    static func rim(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.07)
    }

    static func background(_ scheme: ColorScheme) -> some View {
        bg(scheme).ignoresSafeArea()
    }
}

// MARK: - Song-Adaptive Contrast Palette & Off-Main-Thread Artwork Processing

/// Three luminance-clamped tones extracted once per track off the main thread
/// so GPU `MeshGradient` surfaces deliver rich per-song contrast while keeping
/// white lyric text comfortably above WCAG AA/AAA readability.
struct ArtworkPalette: Equatable, Sendable {
    struct RGB: Equatable, Sendable {
        let r: Double
        let g: Double
        let b: Double

        var color: Color {
            Color(.sRGB, red: r, green: g, blue: b, opacity: 1)
        }

        func mixed(with other: RGB, amount: Double) -> RGB {
            let t = max(0, min(1, amount))
            return RGB(
                r: r + (other.r - r) * t,
                g: g + (other.g - g) * t,
                b: b + (other.b - b) * t
            )
        }
    }

    let primary: RGB
    let secondary: RGB
    let deep: RGB

    /// Default warm Stage Amber & obsidian palette when idle or artwork is absent.
    static let stageDefault = ArtworkPalette(
        primary: RGB(r: 0.34, g: 0.16, b: 0.06),
        secondary: RGB(r: 0.14, g: 0.10, b: 0.16),
        deep: RGB(r: 0.04, g: 0.04, b: 0.05)
    )

    static func fallback(hex: String?) -> ArtworkPalette {
        guard let hex, hex.count == 6, let val = UInt32(hex, radix: 16) else {
            return .stageDefault
        }
        let r = Double((val >> 16) & 0xFF) / 255.0
        let g = Double((val >> 8) & 0xFF) / 255.0
        let b = Double(val & 0xFF) / 255.0
        let primary = clampLuminance(boostSaturation(RGB(r: r, g: g, b: b), factor: 1.35), minL: 0.16, maxL: 0.44)
        let secondary = clampLuminance(RGB(r: primary.r * 0.72 + 0.05, g: primary.g * 0.58 + 0.04, b: primary.b * 0.85 + 0.08), minL: 0.08, maxL: 0.28)
        let deep = clampLuminance(RGB(r: primary.r * 0.28, g: primary.g * 0.24, b: primary.b * 0.32), minL: 0.03, maxL: 0.11)
        return ArtworkPalette(primary: primary, secondary: secondary, deep: deep)
    }

    /// Downscales `cgImage` into an 8×8 RGBA bitmap (< 0.1 ms) and picks
    /// vivid contrasting primary, secondary, and deep anchor colors.
    static func extract(from cgImage: CGImage) -> ArtworkPalette {
        let size = 8
        let bytesPerPixel = 4
        let bytesPerRow = size * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: size * size * bytesPerPixel)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return .stageDefault
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        var samples: [(rgb: RGB, sat: Double, lum: Double)] = []
        samples.reserveCapacity(size * size)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255.0
            let g = Double(pixels[i + 1]) / 255.0
            let b = Double(pixels[i + 2]) / 255.0
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC > 0 ? (maxC - minC) / maxC : 0
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            samples.append((RGB(r: r, g: g, b: b), sat, lum))
        }

        // Primary: highest saturation * mid-luminance weight (gives vivid album identity).
        let primarySample = samples.max { lhs, rhs in
            let lScore = lhs.sat * (1.0 - abs(lhs.lum - 0.45))
            let rScore = rhs.sat * (1.0 - abs(rhs.lum - 0.45))
            return lScore < rScore
        }?.rgb ?? stageDefault.primary

        // Secondary: most color-distant sample from primary with moderate saturation.
        let secondarySample = samples.max { lhs, rhs in
            let lDist = colorDistance(lhs.rgb, primarySample) * (0.4 + lhs.sat)
            let rDist = colorDistance(rhs.rgb, primarySample) * (0.4 + rhs.sat)
            return lDist < rDist
        }?.rgb ?? primarySample

        // Deep: darkest non-clipped region blended toward primary for cohesive dark vignette.
        let darkest = samples.min { $0.lum < $1.lum }?.rgb ?? RGB(r: 0.04, g: 0.04, b: 0.05)

        let primary = clampLuminance(boostSaturation(primarySample, factor: 1.32), minL: 0.18, maxL: 0.48)
        let secondary = clampLuminance(boostSaturation(secondarySample, factor: 1.18), minL: 0.10, maxL: 0.34)
        let deep = clampLuminance(darkest.mixed(with: primary, amount: 0.25), minL: 0.03, maxL: 0.11)
        return ArtworkPalette(primary: primary, secondary: secondary, deep: deep)
    }

    private static func colorDistance(_ a: RGB, _ b: RGB) -> Double {
        let dr = a.r - b.r
        let dg = a.g - b.g
        let db = a.b - b.b
        return sqrt(dr * dr + dg * dg + db * db)
    }

    private static func boostSaturation(_ c: RGB, factor: Double) -> RGB {
        let avg = (c.r + c.g + c.b) / 3.0
        return RGB(
            r: max(0, min(1, avg + (c.r - avg) * factor)),
            g: max(0, min(1, avg + (c.g - avg) * factor)),
            b: max(0, min(1, avg + (c.b - avg) * factor))
        )
    }

    private static func clampLuminance(_ c: RGB, minL: Double, maxL: Double) -> RGB {
        let lum = max(0.001, 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b)
        if lum < minL {
            let lift = minL - lum
            let scale = minL / lum
            if scale < 2.6 {
                return RGB(r: min(1, c.r * scale), g: min(1, c.g * scale), b: min(1, c.b * scale))
            }
            return RGB(r: min(1, c.r + lift), g: min(1, c.g + lift), b: min(1, c.b + lift))
        }
        if lum > maxL {
            let scale = maxL / lum
            return RGB(r: c.r * scale, g: c.g * scale, b: c.b * scale)
        }
        return c
    }
}

/// Thread-safe decoded `UIImage` cache keyed by data byte signature so SwiftUI
/// views never re-decode JPEGs on main-thread redraw ticks.
final class ArtworkImageCache {
    static let shared = ArtworkImageCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 12
    }

    func image(for data: Data?) -> UIImage? {
        guard let data, !data.isEmpty else { return nil }
        let key = cacheKey(for: data)
        if let hit = cache.object(forKey: key) {
            return hit
        }
        guard let decoded = UIImage(data: data) else { return nil }
        cache.setObject(decoded, forKey: key)
        return decoded
    }

    func store(_ image: UIImage, for data: Data) {
        cache.setObject(image, forKey: cacheKey(for: data))
    }

    private func cacheKey(for data: Data) -> NSString {
        var hash: UInt64 = 14695981039346656037
        let sampleCount = min(data.count, 64)
        for i in 0..<sampleCount {
            hash ^= UInt64(data[i])
            hash &*= 1099511628211
        }
        if data.count > 64 {
            let tailStart = data.count - 32
            for i in tailStart..<data.count {
                hash ^= UInt64(data[i])
                hash &*= 1099511628211
            }
        }
        return "\(data.count)-\(hash)" as NSString
    }
}

/// Shared off-main-thread CoreImage & thumbnail processor (one static `CIContext`,
/// zero per-track allocations or main-thread hitches).
enum ArtworkProcessor {
    private static let ciContext = CIContext(options: [.workingColorSpace: kCFNull as Any])

    static func processWidgetArtwork(from image: UIImage) -> (data: Data, hex: String?)? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(1, 160 / max(image.size.width, image.size.height))
        let thumbnailSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let thumbnail = UIGraphicsImageRenderer(size: thumbnailSize, format: format).jpegData(withCompressionQuality: 0.8) { _ in
            image.draw(in: CGRect(origin: .zero, size: thumbnailSize))
        }
        return (thumbnail, averageColorHex(of: image))
    }

    static func processWidgetArtwork(data: Data) -> (data: Data, hex: String?)? {
        guard let image = UIImage(data: data) else { return nil }
        return processWidgetArtwork(from: image)
    }

    static func decodeAndExtract(data: Data, fallbackHex: String?) -> (image: UIImage, palette: ArtworkPalette)? {
        guard let image = UIImage(data: data) else { return nil }
        ArtworkImageCache.shared.store(image, for: data)
        let palette: ArtworkPalette
        if let cgImage = image.cgImage {
            palette = ArtworkPalette.extract(from: cgImage)
        } else {
            palette = ArtworkPalette.fallback(hex: fallbackHex)
        }
        return (image, palette)
    }

    static func averageColorHex(of image: UIImage) -> String? {
        guard let input = CIImage(image: image),
              let filter = CIFilter(name: "CIAreaAverage", parameters: [
                kCIInputImageKey: input,
                kCIInputExtentKey: CIVector(cgRect: input.extent)
              ]), let output = filter.outputImage else { return nil }
        var rgba = [UInt8](repeating: 0, count: 4)
        ciContext.render(
            output, toBitmap: &rgba, rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8, colorSpace: nil
        )
        return String(format: "%02X%02X%02X", rgba[0], rgba[1], rgba[2])
    }
}

// MARK: - Cover & Turntable Views (Shared with CaraokeWidgets)

struct CoverArtworkView: View {
    var artworkData: Data? = nil
    var artworkImage: UIImage? = nil
    var cornerRadius: CGFloat = 12
    var showsVinylFallback: Bool = false
    var artworkColorHex: String? = nil

    private var resolvedImage: UIImage? {
        artworkImage ?? ArtworkImageCache.shared.image(for: artworkData)
    }

    var body: some View {
        Group {
            if let image = resolvedImage {
                Image(uiImage: image).resizable().scaledToFill()
            } else if showsVinylFallback {
                vinyl
            } else {
                placeholder
            }
        }
    }

    private var placeholder: some View {
        ZStack {
            (artworkColorHex.flatMap(Color.init(hexString:)) ?? AppTheme.darkSurfaceElevated)
            Image(systemName: "music.note")
                .font(.system(size: max(12, cornerRadius * 1.1), weight: .semibold))
                .foregroundStyle(.white.opacity(0.68))
        }
    }

    private var vinyl: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [.black, Color(white: 0.16), .black],
                                         center: .center, startRadius: 6, endRadius: 60))
            ForEach(0..<6, id: \.self) { index in
                Circle().stroke(.white.opacity(0.07), lineWidth: 0.5)
                    .padding(CGFloat(index * 8 + 6))
            }
            (artworkColorHex.flatMap(Color.init(hexString:)) ?? Color(white: 0.45))
                .frame(width: 83, height: 83)
                .clipShape(Circle())
            Circle().fill(.white.opacity(0.5)).frame(width: 7, height: 7)
        }
    }
}

/// Minimalist metallic turntable tonearm (`21:86` proportions matching classic vinyl players).
/// Pivots gently onto the disc while playing; stays stationary as the record spins beneath.
struct VinylTonearmView: View {
    var height: CGFloat = 64
    var isPlaying: Bool = true
    var animatePivot: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let width = height * (21.0 / 86.0)
        ZStack(alignment: .top) {
            // Pivot mounting plate
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color(white: 0.85), Color(white: 0.42)],
                        center: .topLeading,
                        startRadius: 1,
                        endRadius: width * 0.7
                    )
                )
                .frame(width: width * 0.72, height: width * 0.72)
                .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.4), radius: 2, y: 1)

            // Tapered wand + angled stylus cartridge
            TonearmWandShape()
                .stroke(
                    LinearGradient(
                        colors: [Color(white: 0.92), Color(white: 0.62)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    style: StrokeStyle(lineWidth: max(1.8, width * 0.13), lineCap: .round, lineJoin: .round)
                )
                .frame(width: width, height: height)
                .shadow(color: .black.opacity(0.45), radius: 2.5, x: -1, y: 2)

            // Headshell tip
            RoundedRectangle(cornerRadius: max(1.5, width * 0.1), style: .continuous)
                .fill(Color(hex: 0x26262B))
                .overlay(
                    RoundedRectangle(cornerRadius: max(1.5, width * 0.1), style: .continuous)
                        .stroke(Color.white.opacity(0.28), lineWidth: 0.5)
                )
                .frame(width: width * 0.34, height: height * 0.17)
                .rotationEffect(.degrees(22))
                .offset(x: -width * 0.24, y: height * 0.78)
                .shadow(color: .black.opacity(0.45), radius: 2, y: 1.5)
        }
        .frame(width: width, height: height, alignment: .top)
        .rotationEffect(.degrees(isPlaying ? 12 : -4), anchor: UnitPoint(x: 0.5, y: 0.1))
        .animation(animatePivot && !reduceMotion ? .spring(response: 0.42, dampingFraction: 0.82) : nil, value: isPlaying)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct TonearmWandShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let start = CGPoint(x: rect.midX, y: rect.height * 0.10)
        let bend = CGPoint(x: rect.midX + rect.width * 0.04, y: rect.height * 0.64)
        let tip = CGPoint(x: rect.midX - rect.width * 0.22, y: rect.height * 0.84)
        path.move(to: start)
        path.addLine(to: bend)
        path.addLine(to: tip)
        return path
    }
}

/// Realistic vinyl disc with concentric grooves, centered cover label, optional
/// turntable tonearm, and smooth angle-preserving spin (app-only).
struct VinylRecordView: View {
    var artworkData: Data? = nil
    var artworkImage: UIImage? = nil
    var diameter: CGFloat = 126
    var labelDiameter: CGFloat = 88
    var isSpinning: Bool = false
    var showsTonearm: Bool = false
    var isPlaying: Bool = true
    var animateTonearm: Bool = false

    private var image: UIImage? {
        artworkImage ?? ArtworkImageCache.shared.image(for: artworkData)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            disc
                .vinylSpin(isSpinning)

            if showsTonearm {
                VinylTonearmView(
                    height: diameter * 0.68,
                    isPlaying: isPlaying,
                    animatePivot: animateTonearm
                )
                .offset(x: diameter * 0.06, y: -diameter * 0.02)
            }
        }
        .frame(width: diameter, height: diameter)
    }

    private var disc: some View {
        ZStack {
            Circle().fill(
                RadialGradient(
                    colors: [.black, Color(white: 0.16), .black],
                    center: .center,
                    startRadius: max(4, diameter * 0.06),
                    endRadius: diameter / 2
                )
            )
            // Subtle specular record sheen
            Circle()
                .fill(
                    AngularGradient(
                        colors: [.clear, .white.opacity(0.06), .clear, .white.opacity(0.04), .clear],
                        center: .center
                    )
                )
            ForEach(0..<7, id: \.self) { index in
                Circle()
                    .stroke(.white.opacity(0.07), lineWidth: 0.5)
                    .padding(CGFloat(index) * (diameter * 0.055) + diameter * 0.04)
            }
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Circle()
                        .fill(Color(white: 0.22))
                        .overlay(
                            Image(systemName: "music.note")
                                .font(.system(size: labelDiameter * 0.32, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.65))
                        )
                }
            }
            .frame(width: labelDiameter, height: labelDiameter)
            .clipShape(Circle())
            .overlay(Circle().stroke(.white.opacity(0.16), lineWidth: 0.75))

            Circle()
                .fill(Color.black.opacity(0.85))
                .frame(width: max(6, diameter * 0.075), height: max(6, diameter * 0.075))
                .overlay(Circle().stroke(.white.opacity(0.45), lineWidth: 0.75))
        }
        .frame(width: diameter, height: diameter)
        .shadow(color: .black.opacity(0.32), radius: 8, y: 4)
    }
}

extension CoverArtworkView {
    static func wash(_ hex: String?) -> LinearGradient? {
        guard let hex, let color = Color(hexString: hex) else { return nil }
        return LinearGradient(
            colors: [color.opacity(0.52), color.opacity(0.24), Color(white: 0.04)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static func controlledStageWash(_ hex: String?, enabled: Bool) -> LinearGradient? {
        guard enabled, let hex, let color = Color(hexString: hex) else { return nil }
        return LinearGradient(
            colors: [color.opacity(0.42), color.opacity(0.18), Color(hex: 0x09090B)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

enum CockpitMetrics {
    static let cardRadius: CGFloat = 22
    static let cardPadding: CGFloat = 14
    static let innerRadius: CGFloat = 14
    static let consoleRadius: CGFloat = 22
    static let consolePadding: CGFloat = 10
    static let hitTarget: CGFloat = 44
}

enum LyricsBackdropStyle: String, CaseIterable, Identifiable {
    case ambientCover = "ambient_cover"
    case oledBlack = "oled_black"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .ambientCover: return "Ambient Cover"
        case .oledBlack: return "OLED Pitch Black"
        }
    }
}

enum ExternalSurfaceTab: String, CaseIterable, Identifiable {
    case island = "Island"
    case lock = "Lock"
    case carPlay = "CarPlay"
    case widget = "Widget"

    var id: String { rawValue }
}

/// Angle-preserving vinyl spin driven by `TimelineView(.animation(paused:))`
/// so pausing freezes at the exact live angle with zero jump/snap.
private struct SmoothVinylSpin: ViewModifier {
    let isSpinning: Bool
    @State private var accumulatedDegrees: Double = 0
    @State private var spinStartDate: Date? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let degreesPerSecond: Double = 45 // 8 s per revolution

    func body(content: Content) -> some View {
        let active = isSpinning && !reduceMotion
        TimelineView(.animation(paused: !active)) { timeline in
            let delta = active ? spinStartDate.map { max(0, timeline.date.timeIntervalSince($0)) * Self.degreesPerSecond } ?? 0 : 0
            content.rotationEffect(.degrees(accumulatedDegrees + delta))
        }
        .onAppear {
            if active { spinStartDate = Date() }
        }
        .onChange(of: active) { _, spinning in
            if spinning {
                spinStartDate = Date()
            } else if let start = spinStartDate {
                let elapsed = max(0, Date().timeIntervalSince(start))
                accumulatedDegrees = (accumulatedDegrees + elapsed * Self.degreesPerSecond).truncatingRemainder(dividingBy: 360)
                spinStartDate = nil
            }
        }
    }
}

extension View {
    /// Spins smoothly while `isSpinning` (and not Reduce Motion), freezing seamlessly on pause.
    func vinylSpin(_ isSpinning: Bool) -> some View {
        modifier(SmoothVinylSpin(isSpinning: isSpinning))
    }
}

/// Widget theme options. Raw values are stable storage keys shared with widgets.
enum WidgetTheme: String, CaseIterable, Codable {
    case artwork
    case pitchBlack
    case simpleSlate
    case ivoryWhite

    var displayName: String {
        switch self {
        case .artwork: return "Follow Cover"
        case .pitchBlack: return "Pitch Black"
        case .simpleSlate: return "Simple Slate"
        case .ivoryWhite: return "Ivory White"
        }
    }

    var backgroundColor: Color {
        switch self {
        case .artwork: return Color(hex: 0x243047)
        case .pitchBlack: return Color(hex: 0x000000)
        case .simpleSlate: return Color(hex: 0x18181B)
        case .ivoryWhite: return Color(hex: 0xF5F4F0)
        }
    }

    var textColor: Color {
        switch self {
        case .artwork, .pitchBlack, .simpleSlate: return .white
        case .ivoryWhite: return Color(hex: 0x09090B)
        }
    }

    var mutedTextColor: Color {
        switch self {
        case .artwork, .pitchBlack, .simpleSlate: return Color(hex: 0xA1A1AA)
        case .ivoryWhite: return Color(hex: 0x6E6E77)
        }
    }
}

enum WidgetCoverStyle: String, CaseIterable, Codable, Identifiable {
    case picture
    case vinyl

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .picture: return "Picture"
        case .vinyl: return "Vinyl Disc"
        }
    }
}

/// Home Screen medium widget vinyl rotation mode (100% public SwiftUI API).
enum WidgetVinylMotion: String, CaseIterable, Codable, Identifiable {
    case staticDisc = "static"
    case step1Hz = "step1Hz"
    case smooth4Hz = "smooth4Hz"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .staticDisc: return "Static"
        case .step1Hz: return "1 Hz"
        case .smooth4Hz: return "4 Hz"
        }
    }
}

/// Caches one pre-rendered circular vinyl disc `UIImage` per (artwork, diameter)
/// so multi-frame widget animations never duplicate SwiftUI groove/gradient trees.
private final class VinylDiscImageCache: @unchecked Sendable {
    static let shared = VinylDiscImageCache()
    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 4
        return c
    }()

    func image(artworkData: Data?, artworkImage: UIImage?, diameter: CGFloat) -> UIImage {
        let px = max(24, Int(diameter.rounded()))
        let fingerprint: String
        if let artworkData {
            fingerprint = "\(artworkData.count):\(artworkData.prefix(24).base64EncodedString())"
        } else if artworkImage != nil {
            fingerprint = "mem"
        } else {
            fingerprint = "none"
        }
        let key = "\(fingerprint):\(px)" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let resolved = artworkImage ?? ArtworkImageCache.shared.image(for: artworkData)
        let rendered = Self.renderDisc(artwork: resolved, diameter: CGFloat(px))
        cache.setObject(rendered, forKey: key)
        return rendered
    }

    private static func renderDisc(artwork: UIImage?, diameter: CGFloat) -> UIImage {
        let size = CGSize(width: diameter, height: diameter)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false

        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            let rect = CGRect(origin: .zero, size: size)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let radius = diameter / 2

            cg.saveGState()
            UIBezierPath(ovalIn: rect).addClip()

            // Base vinyl disc + radial sheen
            UIColor.black.setFill()
            cg.fill(rect)
            let colors = [
                UIColor.black.cgColor,
                UIColor(white: 0.16, alpha: 1).cgColor,
                UIColor.black.cgColor
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: colors,
                                         locations: [0, 0.55, 1]) {
                cg.drawRadialGradient(gradient,
                                      startCenter: center,
                                      startRadius: max(4, diameter * 0.06),
                                      endCenter: center,
                                      endRadius: radius,
                                      options: [.drawsAfterEndLocation])
            }

            // Asymmetric specular highlight wedge so rotation reads even without artwork
            cg.saveGState()
            cg.move(to: center)
            cg.addArc(center: center, radius: radius, startAngle: -.pi * 0.35, endAngle: -.pi * 0.10, clockwise: false)
            cg.closePath()
            cg.move(to: center)
            cg.addArc(center: center, radius: radius, startAngle: .pi * 0.65, endAngle: .pi * 0.88, clockwise: false)
            cg.closePath()
            UIColor.white.withAlphaComponent(0.08).setFill()
            cg.fillPath()
            cg.restoreGState()

            // Concentric vinyl grooves
            UIColor.white.withAlphaComponent(0.075).setStroke()
            cg.setLineWidth(0.5)
            for index in 0..<7 {
                let inset = CGFloat(index) * (diameter * 0.055) + diameter * 0.04
                let groove = rect.insetBy(dx: inset, dy: inset)
                if groove.width > 0 { cg.strokeEllipse(in: groove) }
            }

            // Center album cover label
            let labelDiameter = diameter * 0.68
            let labelRect = CGRect(x: (diameter - labelDiameter) / 2,
                                   y: (diameter - labelDiameter) / 2,
                                   width: labelDiameter,
                                   height: labelDiameter)
            cg.saveGState()
            UIBezierPath(ovalIn: labelRect).addClip()
            if let artwork, artwork.size.width > 0, artwork.size.height > 0 {
                let scale = max(labelDiameter / artwork.size.width, labelDiameter / artwork.size.height)
                let drawSize = CGSize(width: artwork.size.width * scale, height: artwork.size.height * scale)
                let drawRect = CGRect(x: labelRect.midX - drawSize.width / 2,
                                      y: labelRect.midY - drawSize.height / 2,
                                      width: drawSize.width,
                                      height: drawSize.height)
                artwork.draw(in: drawRect)
            } else {
                UIColor(white: 0.22, alpha: 1).setFill()
                cg.fill(labelRect)
                let noteConfig = UIImage.SymbolConfiguration(pointSize: labelDiameter * 0.32, weight: .semibold)
                if let note = UIImage(systemName: "music.note", withConfiguration: noteConfig)?
                    .withTintColor(UIColor.white.withAlphaComponent(0.65), renderingMode: .alwaysOriginal) {
                    let noteRect = CGRect(x: labelRect.midX - note.size.width / 2,
                                          y: labelRect.midY - note.size.height / 2,
                                          width: note.size.width,
                                          height: note.size.height)
                    note.draw(in: noteRect)
                }
            }
            cg.restoreGState()

            UIColor.white.withAlphaComponent(0.16).setStroke()
            cg.setLineWidth(0.75)
            cg.strokeEllipse(in: labelRect)

            // Spindle hole
            let holeSize = max(6, diameter * 0.075)
            let holeRect = CGRect(x: center.x - holeSize / 2,
                                  y: center.y - holeSize / 2,
                                  width: holeSize,
                                  height: holeSize)
            UIColor.black.withAlphaComponent(0.85).setFill()
            cg.fillEllipse(in: holeRect)
            UIColor.white.withAlphaComponent(0.45).setStroke()
            cg.strokeEllipse(in: holeRect)

            cg.restoreGState()
        }
    }
}

/// Public-API `Text(date, style: .timer)` digit mask clipped strictly to the
/// trailing units-of-seconds character (`CaraokeTimerMask5` / `CaraokeTimerMask2`).
private struct TimerDigitMask: View {
    let fontName: String
    let referenceDate: Date
    let diameter: CGFloat

    var body: some View {
        Text(referenceDate, style: .timer)
            .font(.custom(fontName, fixedSize: diameter))
            .foregroundStyle(.white)
            .multilineTextAlignment(.trailing)
            .lineLimit(1)
            .frame(width: diameter * 16, height: diameter * 1.4, alignment: .trailing)
            .frame(width: diameter, height: diameter, alignment: .trailing)
            .clipped()
            .environment(\.locale, Locale(identifier: "en_US_POSIX"))
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityHidden(true)
    }
}

/// Public-API spinning vinyl disc for Home Screen widgets driven by
/// `Text(date, style: .timer)` + bundled custom mask fonts (`CaraokeTimerMask5`,
/// `CaraokeTimerMask2`). Uses zero private symbols and keeps an unmasked base
/// disc so the artwork never flashes blank if iOS quantizes sub-second timers.
struct TimerAnimatedVinylView: View {
    var artworkData: Data? = nil
    var artworkImage: UIImage? = nil
    var diameter: CGFloat = 126
    var motion: WidgetVinylMotion = .step1Hz
    var showsTonearm: Bool = true
    var isPlaying: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Fixed past epoch so spin phase stays continuous across timeline entries.
    private static let timerEpoch = Date(timeIntervalSince1970: 1_700_000_000)

    var body: some View {
        if reduceMotion || !isPlaying || motion == .staticDisc {
            VinylRecordView(
                artworkData: artworkData,
                artworkImage: artworkImage,
                diameter: diameter,
                labelDiameter: diameter * 0.68,
                isSpinning: false,
                showsTonearm: showsTonearm,
                isPlaying: isPlaying,
                animateTonearm: false
            )
        } else {
            let discImage = VinylDiscImageCache.shared.image(
                artworkData: artworkData,
                artworkImage: artworkImage,
                diameter: diameter
            )
            ZStack(alignment: .topTrailing) {
                ZStack {
                    // Frame 0 (0°) unmasked base guarantees the disc never disappears
                    discFrame(discImage, degrees: 0)

                    switch motion {
                    case .staticDisc:
                        EmptyView()
                    case .step1Hz:
                        // 5-phase clockwise 1 Hz rotation using pure whole-second offsets
                        ForEach(1..<5, id: \.self) { frame in
                            discFrame(discImage, degrees: Double(frame) * 72)
                                .mask {
                                    TimerDigitMask(
                                        fontName: "CaraokeTimerMask5",
                                        referenceDate: Self.timerEpoch.addingTimeInterval(Double(frame)),
                                        diameter: diameter
                                    )
                                }
                        }
                    case .smooth4Hz:
                        // 8-phase clockwise 4 Hz rotation via 0.25 s double-mask windows
                        ForEach(1..<8, id: \.self) { frame in
                            let a = Double(frame) * 0.25
                            discFrame(discImage, degrees: Double(frame) * 45)
                                .mask {
                                    TimerDigitMask(
                                        fontName: "CaraokeTimerMask2",
                                        referenceDate: Self.timerEpoch.addingTimeInterval(a),
                                        diameter: diameter
                                    )
                                }
                                .mask {
                                    TimerDigitMask(
                                        fontName: "CaraokeTimerMask2",
                                        referenceDate: Self.timerEpoch.addingTimeInterval(a - 0.75),
                                        diameter: diameter
                                    )
                                }
                        }
                    }
                }
                .frame(width: diameter, height: diameter)
                .clipShape(Circle())
                .shadow(color: .black.opacity(0.32), radius: 8, y: 4)

                if showsTonearm {
                    VinylTonearmView(
                        height: diameter * 0.68,
                        isPlaying: isPlaying,
                        animatePivot: false
                    )
                    .offset(x: diameter * 0.06, y: -diameter * 0.02)
                }
            }
            .frame(width: diameter, height: diameter)
        }
    }

    private func discFrame(_ image: UIImage, degrees: Double) -> some View {
        Image(uiImage: image)
            .resizable()
            .frame(width: diameter, height: diameter)
            .rotationEffect(.degrees(degrees))
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }

    init?(hexString: String) {
        guard hexString.count == 6, let value = UInt32(hexString, radix: 16) else { return nil }
        self.init(hex: value)
    }
}

extension UIImage {
    /// Nonisolated thumbnail + dominant color extractor using one shared `CIContext`.
    var widgetArtwork: (data: Data, hex: String?)? {
        ArtworkProcessor.processWidgetArtwork(from: self)
    }

    static func fetchWidgetArtwork(_ urlString: String?, timeout: TimeInterval = 6) async -> (data: Data, hex: String?)? {
        guard let urlString, let url = URL(string: urlString), url.scheme == "https" else { return nil }
        let request = URLRequest(url: url, timeoutInterval: timeout)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return await Task.detached(priority: .userInitiated) {
            ArtworkProcessor.processWidgetArtwork(data: data)
        }.value
    }

    var averageColorHex: String? {
        ArtworkProcessor.averageColorHex(of: self)
    }
}
