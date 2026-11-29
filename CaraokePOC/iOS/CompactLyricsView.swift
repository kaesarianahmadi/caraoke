import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Compact lyric stage for the Live Activity (Lock Screen + CarPlay Dashboard)
/// and the CarPlay Lyrics / Hybrid widget tiles.
///
/// Active lyrics are always anchored in Row 2 (vertical center) between a
/// dimmed previous slot above and upcoming slot(s) below — matching Dynamic
/// Lyrics's `VerticalScrollLyricsView` depth hierarchy (opacity + scale +
/// subtle blur + gradient mask + upward `.push(from: .bottom)` transition).
/// Non-playing states (`.expired`, `.stale`, `.idle`, `.loading`, `.noLyrics`)
/// swap with `.identity` so status text never collides over old lyric rows.
struct CompactLyricsView: View {
    let currentLine: String
    var currentTranslation: String? = nil
    let previousLines: [String]
    let upcomingLines: [String]
    let title: String
    let artist: String
    let status: LyricStatus
    var fontSize: CGFloat = 15
    var foreground: Color = .white
    var boldText: Bool = true
    var topInset: CGFloat = 0
    var slideTransitions = true
    var density: WidgetDisplayDensity = .focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    private var animateTransitions: Bool { !reduceMotion && !isLuminanceReduced }
    private var heroWeight: Font.Weight { boldText ? .bold : .medium }
    private var neighborWeight: Font.Weight { boldText ? .semibold : .regular }

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 16)
            let availableHeight = max(1, geometry.size.height - topInset)
            let contentHeight = max(1, availableHeight - 10)

            Group {
                if status == .playing || status == .paused {
                    let verseMode = density == .verse
                    let showPreviousSlot = !verseMode || contentHeight >= 116
                    let hero = activeText
                    let heroFont = fittedFont(hero: hero, width: width, maxHeight: contentHeight * (verseMode ? 0.40 : 0.46))
                    let neighborFont = max(11, heroFont - 1.5)
                    let previous = showPreviousSlot
                        ? previousLines.last?.trimmingCharacters(in: .whitespacesAndNewlines)
                        : nil
                    let cleanedUpcoming = upcomingLines
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let next = cleanedUpcoming.first
                    let secondNext = (contentHeight >= 116 || verseMode) ? cleanedUpcoming.dropFirst().first : nil

                    // Balanced 3-slot stack: equal flexible top/bottom frames lock
                    // the active lyric permanently in Row 2 (vertical center), or
                    // shift to active + 2 upcoming lines during `.verse` throttle fallback.
                    VStack(spacing: contentHeight >= 116 ? 5 : 3) {
                        if showPreviousSlot {
                            Group {
                                if let previous, !previous.isEmpty {
                                    Text(previous)
                                        .font(.system(size: neighborFont, weight: neighborWeight))
                                        .foregroundStyle(foreground.opacity(0.45))
                                        .multilineTextAlignment(.center)
                                        .lineLimit(1)
                                        .scaleEffect(0.92)
                                        .blur(radius: isLuminanceReduced ? 0 : 0.35)
                                } else {
                                    Color.clear
                                }
                            }
                            .frame(maxWidth: width, maxHeight: .infinity, alignment: .bottom)
                        }

                        VStack(spacing: 2) {
                            Text(hero)
                                .font(.system(size: heroFont, weight: heroWeight))
                                .foregroundStyle(foreground)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .minimumScaleFactor(0.92)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(width: width)

                            if let translation = currentTranslation?.trimmingCharacters(in: .whitespacesAndNewlines),
                               !translation.isEmpty, contentHeight >= 110 {
                                Text(translation)
                                    .font(.system(size: max(11, heroFont * 0.72), weight: .medium))
                                    .foregroundStyle(foreground.opacity(0.68))
                                    .multilineTextAlignment(.center)
                                    .lineLimit(1)
                                    .frame(width: width)
                            }
                        }

                        VStack(spacing: 3) {
                            if let next {
                                Text(next)
                                    .font(.system(size: neighborFont, weight: neighborWeight))
                                    .foregroundStyle(foreground.opacity(0.62))
                                    .multilineTextAlignment(.center)
                                    .lineLimit(1)
                                    .scaleEffect(0.94)
                                    .blur(radius: isLuminanceReduced ? 0 : 0.2)
                            }
                            if let secondNext {
                                Text(secondNext)
                                    .font(.system(size: max(11, neighborFont - 1), weight: neighborWeight))
                                    .foregroundStyle(foreground.opacity(0.34))
                                    .multilineTextAlignment(.center)
                                    .lineLimit(1)
                                    .scaleEffect(0.88)
                                    .blur(radius: isLuminanceReduced ? 0 : 0.45)
                            }
                            if next == nil {
                                Color.clear
                            }
                        }
                        .frame(maxWidth: width, maxHeight: .infinity, alignment: .top)
                    }
                    .frame(width: width, height: contentHeight)
                    .id("lyric|\(hero)")
                    .transition(slideTransitions && animateTransitions ? AnyTransition.push(from: .bottom) : AnyTransition.opacity)
                    .animation(animateTransitions ? .easeInOut(duration: 0.32) : nil, value: hero)
                } else {
                    Text(activeText)
                        .font(.system(size: fittedFont(hero: activeText, width: width, maxHeight: contentHeight),
                                      weight: heroWeight))
                        .foregroundStyle(foreground.opacity(status == .expired || status == .stale ? 0.85 : 0.92))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: width, height: contentHeight, alignment: .center)
                        .id("status|\(status.rawValue)")
                        .transition(AnyTransition.identity)
                        .contentTransition(.identity)
                }
            }
            .frame(width: geometry.size.width, height: availableHeight, alignment: .center)
            .padding(.top, topInset)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0),
                    .init(color: .black, location: 0.08),
                    .init(color: .black, location: 0.92),
                    .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(activeText)
    }

    private var activeText: String {
        switch status {
        case .idle: return "Play a song to see lyrics"
        case .loading: return title.isEmpty ? "Finding lyrics…" : identity
        case .noLyrics: return title.isEmpty ? "No lyrics found" : identity
        case .stale, .expired: return "Lyrics out of date · Tap to resync"
        case .playing, .paused: return currentLine.isEmpty ? identity : currentLine
        }
    }

    private var identity: String {
        artist.isEmpty ? title : "\(title) - \(artist)"
    }

    /// Bounded binary search fits the hero cleanly within 2 lines without shrinking
    /// below a legible floor (`>= 13 pt` on CarPlay, `>= 15 pt` on Lock Screen).
    private func fittedFont(hero: String, width: CGFloat, maxHeight: CGFloat) -> CGFloat {
        let floorSize: CGFloat = fontSize >= 18 ? 15 : 13
        func fits(_ font: CGFloat) -> Bool {
            let size = measure(hero, width: width, font: font)
            return size.height <= maxHeight && size.lines <= 2
        }
        var high = max(floorSize, fontSize)
        if fits(high) { return high }
        var low: CGFloat = floorSize
        while high - low > 0.5 {
            let candidate = (low + high) / 2
            if fits(candidate) {
                low = candidate
            } else {
                high = candidate
            }
        }
        return low
    }

    private func measure(_ text: String, width: CGFloat, font: CGFloat) -> (height: CGFloat, lineHeight: CGFloat, lines: Int) {
#if canImport(UIKit)
        let face = UIFont.systemFont(ofSize: font, weight: boldText ? .bold : .medium)
        let lineHeight = face.lineHeight
#else
        let face = NSFont.systemFont(ofSize: font, weight: boldText ? .bold : .medium)
        let lineHeight = face.ascender - face.descender + face.leading
#endif
        let bounds = (text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: face], context: nil)
        return (ceil(bounds.height) + 2, lineHeight, max(1, Int(ceil(bounds.height / lineHeight))))
    }
}
