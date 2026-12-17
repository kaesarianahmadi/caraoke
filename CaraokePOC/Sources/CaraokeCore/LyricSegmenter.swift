import Foundation
import CoreText

/// Presentation only. Source lyrics and provider timing stay on LyricTrack.
enum LyricSegmenter {
    /// Inserts `\n` after every 5th word — at the whitespace that follows
    /// that word, so every original non-newline character and whitespace
    /// character survives exactly (removing the inserted `\n`s gives `text`
    /// back). Words are whitespace-delimited runs, so a run of Latin
    /// letters is never split: a lone long token produces no boundary and
    /// is returned unchanged. Inputs with no 6th word — including blank
    /// text and emoji-only text — are returned unchanged.
    ///
    /// - Parameter text: one source lyric line (it does not span lines).
    /// - Parameter maxWords: whole words per visual line (default 5).
    static func segmentedDisplayText(for text: String, maxWords: Int = 5) -> String {
        let limit = max(1, maxWords)
        var words = 0
        var inWord = false
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for character in text {
            if character.isNewline {
                words = 0
                inWord = false
            } else if character.isWhitespace {
                inWord = false
            } else if !inWord {
                if words == limit {
                    result.append("\n")
                    words = 0
                }
                words += 1
                inWord = true
            }
            result.append(character)
        }
        return result
    }

    // Narrow 162 pt tile, minus insets and rounding. Measure once when loading
    // a track, never on a playback tick. CoreText handles mixed scripts and emoji.
    private static let face = CTFontCreateUIFontForLanguage(.emphasizedSystem, 12, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, 12, nil)
    private static func typesetter(_ text: String) -> CTTypesetter {
        CTTypesetterCreateWithAttributedString(NSAttributedString(string: text,
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): face]))
    }

    static func fitsRow(_ text: String) -> Bool {
        CTTypesetterSuggestLineBreak(typesetter(text), 0, 144) >= text.utf16.count
    }

    /// Display pages only. Keep real cue starts, and never promote an estimated
    /// page turn to provider word timing. Don't stretch a line over a long solo.
    static func segmentTimedLines(_ lines: [LyricLine], maxWords: Int = 4, durationMs: Int? = nil) -> [LyricLine] {
        let limit = max(1, maxWords)
        var out: [LyricLine] = []
        out.reserveCapacity(lines.count)
        for (index, line) in lines.enumerated() {
            let text = line.text
            let layout = typesetter(text)
            var pages: [String] = []
            var start = text.startIndex
            while start < text.endIndex {
                let offset = start.utf16Offset(in: text)
                let length = CTTypesetterSuggestLineBreak(layout, offset, 144)
                let suggested = String.Index(utf16Offset: offset + length, in: text)
                var end = suggested > start && suggested.samePosition(in: text) != nil ? suggested : text.index(after: start)
                let words = text[start..<end].split(whereSeparator: { $0.isWhitespace })
                if words.count > limit { end = words[limit].startIndex }
                let page = text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
                if !page.isEmpty { pages.append(page) }
                start = end
            }
            let next = index + 1 < lines.count ? lines[index + 1].startMs : (durationMs ?? line.startMs + 4_000)
            let span = min(next, line.endMs ?? line.startMs + 7_000) - line.startMs
            guard pages.count > 1, span >= pages.count * 300 else {
                out.append(line)
                continue
            }
            // Reserve readable dwell time, then divide the remainder by text
            // length so a single trailing word doesn't get half the verse.
            let total = pages.reduce(0) { $0 + $1.count }
            let remaining = span - pages.count * 300
            var consumed = 0
            var time = line.startMs
            for (i, page) in pages.enumerated() {
                consumed += page.count
                let boundary = line.startMs + (i + 1) * 300 + remaining * consumed / total
                let end = i + 1 == pages.count ? line.endMs : boundary
                out.append(LyricLine(startMs: time, text: page, translation: line.translation, endMs: end))
                time = boundary
            }
        }
        return out
    }
}
