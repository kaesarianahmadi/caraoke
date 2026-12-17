import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Only the Live Activity and the two lyric CarPlay tiles use this viewport.
/// Three fixed slots keep the active lyric centered even at song boundaries.
struct CompactLyricsView: View {
    let currentLine: String
    let previousLines: [String]
    let upcomingLines: [String]
    let title: String
    let artist: String
    let status: LyricStatus
    var fontSize: CGFloat = 15
    var foreground: Color = .white
    var boldText: Bool = true
    var topInset: CGFloat = 0
    var slideTransitions = false
    var lineIndex: Int? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var bold: Bool { boldText }

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 16)
            let height = max(1, geometry.size.height - 12 - topInset)
            let rowHeight = (status == .playing || status == .paused) ? max(1, (height - 8) / 3) : height
            let needsRoom = slideTransitions && measuredHeight(activeText, width: width, font: 12) > rowHeight
            let rows = lyricRows.filter { !needsRoom || $0.slot == 0 }
            let activeFont = fittedFont(hero: activeText, width: width, height: needsRoom ? height : rowHeight)
            let slide = slideTransitions && !reduceMotion
            ZStack {
                ForEach(rows) { row in
                    let font = row.slot == 0 ? activeFont : min(activeFont, fittedFont(hero: row.text, width: width, height: rowHeight))
                    Text(row.text)
                        .font(.system(size: font, weight: bold ? .semibold : .regular))
                        .foregroundStyle(foreground.opacity(row.slot == 0 ? 1 : 0.6))
                        .multilineTextAlignment(.center)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: width)
                        .offset(y: CGFloat(row.slot) * (rowHeight + 4))
                        .transition(slide ? .push(from: .bottom) : .identity)
                }
            }
            .animation(slide ? .easeInOut(duration: 0.3) : nil, value: rows)
            .transaction { transaction in
                if !slide { transaction.disablesAnimations = true; transaction.animation = nil }
            }
            .frame(width: geometry.size.width, height: max(0, geometry.size.height - topInset), alignment: .center)
            .padding(.top, topInset)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0),
                    .init(color: .black, location: 0.04),
                    .init(color: .black, location: 0.96),
                    .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(activeText.isEmpty ? identity : activeText)
    }

    private var activeText: String {
        switch status {
        case .idle: return "Play a song to see lyrics"
        case .loading: return title.isEmpty ? "Finding lyrics…" : identity
        case .noLyrics: return title.isEmpty ? "No lyrics found" : identity
        case .stale, .expired: return "Lyrics out of date · Tap to resync"
        case .playing, .paused:
            if !currentLine.isEmpty { return currentLine }
            // Instrumental break / outro: keep neighbors visible without flashing title mid-song.
            return previousLines.isEmpty ? identity : ""
        }
    }

    private var identity: String {
        artist.isEmpty ? title : "\(title) - \(artist)"
    }

    private struct Row: Identifiable, Equatable {
        let id: Int
        let text: String
        let slot: Int
    }

    private var lyricRows: [Row] {
        let showContext = status == .playing || status == .paused
        let index = lineIndex ?? -1
        return [showContext ? previousLines.last : nil, activeText, showContext ? upcomingLines.first : nil]
            .enumerated().compactMap { offset, text in
                guard let text, !text.isEmpty else { return nil }
                let slot = offset - 1
                return Row(id: index + slot, text: text, slot: slot)
            }
    }

    /// Bounded search avoids repeatedly measuring in half-point increments.
    private func fittedFont(hero: String, width: CGFloat, height: CGFloat) -> CGFloat {
        func fits(_ font: CGFloat) -> Bool {
            measuredHeight(hero, width: width, font: font) <= height
        }
        var high = max(12, fontSize)
        if fits(high) { return high }
        var low: CGFloat = 1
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

    private func measuredHeight(_ text: String, width: CGFloat, font: CGFloat) -> CGFloat {
#if canImport(UIKit)
        let face = UIFont.systemFont(ofSize: font, weight: bold ? .semibold : .regular)
#else
        let face = NSFont.systemFont(ofSize: font, weight: bold ? .semibold : .regular)
#endif
        let bounds = (text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: face], context: nil)
        return ceil(bounds.height) + 2
    }
}
