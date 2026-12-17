import Foundation

/// Ported from DriveVerse `Core/Lyrics/LRCParser.swift` (MIT © 2026 Praveet
/// Gupta, see THIRD_PARTY_NOTICES.md). The standard LRC dialect complements
/// Caraoke's own TSV fixture format: licensed lyric providers and user
/// imports both speak LRC.

struct LRCLine: Equatable, Hashable {
    let timeMs: Int
    let text: String
    /// Optional translation of this line (only some providers supply one).
    var translation: String? = nil
    /// Optional vocal end timestamp in milliseconds (clears long instrumental breaks).
    var endMs: Int? = nil
}

/// Pure LRC parser. No I/O, no state.
enum LRCParser {
    /// Parses LRC text into time-sorted, non-empty lyric lines.
    ///
    /// Supports multiple timestamp tags per line (`[00:10.00][00:45.00]Chorus`),
    /// `[mm:ss]`, `[mm:ss.x]`–`[mm:ss.xxx]`, and `[mm:ss:xx]` timestamps, and the
    /// `[offset:±ms]` tag (positive offset shifts lyrics earlier, per LRC
    /// convention). Metadata tags (`[ar:]`, `[ti:]`, `[al:]`, …) are ignored.
    static func parse(_ raw: String) -> [LRCLine] {
        var offsetMs = 0
        var entries: [(timeMs: Int, text: String)] = []

        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("[") else { continue }

            var times: [Int] = []
            var rest = Substring(line)
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                rest = rest[rest.index(after: close)...]
                if let ms = timestampMs(tag) {
                    times.append(ms)
                } else if let offset = offsetValue(tag) {
                    offsetMs = offset
                }
                // else: metadata tag — ignore
            }

            let rawText = rest.trimmingCharacters(in: .whitespaces)
            let text = stripInlineTags(rawText)
            guard !text.isEmpty else { continue }
            for time in times {
                entries.append((time, text))
            }
        }

        let sorted = entries
            .map { LRCLine(timeMs: max(0, $0.timeMs - offsetMs), text: $0.text) }
            .sorted { $0.timeMs < $1.timeMs }

        var normalized: [LRCLine] = []
        normalized.reserveCapacity(sorted.count)
        for line in sorted {
            let nextMs = normalized.last.map { max($0.timeMs + 1, line.timeMs) } ?? line.timeMs
            normalized.append(LRCLine(timeMs: nextMs, text: line.text, translation: line.translation))
        }
        return normalized
    }

    /// Parses standard or Enhanced LRC (`<mm:ss.xx>word`) into a `LyricTrack`
    /// carrying both full lines (for full-screen lyrics) and short timed phrases
    /// (real inline word timestamps when present, otherwise full lines).
    /// Also strips non-lyric production credit lines (matching Dynamic Lyrics's
    /// `filtrate` cleanup) when actual lyric lines remain.
    static func parseTrack(_ raw: String, maxWords: Int = 4) -> LyricTrack? {
        var offsetMs = 0
        struct ParsedRow {
            let timeMs: Int
            let fullText: String
            let words: [(timeMs: Int, text: String)]
        }
        var rows: [ParsedRow] = []

        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("[") else { continue }
            var times: [Int] = []
            var rest = Substring(line)
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                rest = rest[rest.index(after: close)...]
                if let ms = timestampMs(tag) {
                    times.append(ms)
                } else if let offset = offsetValue(tag) {
                    offsetMs = offset
                }
            }
            let rawText = rest.trimmingCharacters(in: .whitespaces)
            let cleaned = stripInlineTags(rawText)
            guard !cleaned.isEmpty, !times.isEmpty else { continue }
            let inlineTokens = parseInlineWordTokens(rawText)
            for time in times {
                let shift = time - times[0]
                let words = inlineTokens.map { (timeMs: $0.timeMs + shift, text: $0.text) }
                rows.append(ParsedRow(timeMs: time, fullText: cleaned, words: words))
            }
        }
        guard !rows.isEmpty else { return nil }

        let shifted = rows
            .map { row in
                ParsedRow(
                    timeMs: max(0, row.timeMs - offsetMs),
                    fullText: row.fullText,
                    words: row.words.map { (max(0, $0.timeMs - offsetMs), $0.text) }
                )
            }
            .sorted { $0.timeMs < $1.timeMs }

        let filtered = filterCredits(shifted) { $0.fullText }
        var fullLines: [LyricLine] = []
        var compact: [LyricLine] = []
        var hasWordTiming = false
        let limit = max(1, maxWords)

        for (index, row) in filtered.enumerated() {
            let fullStart = fullLines.last.map { max($0.startMs + 1, row.timeMs) } ?? row.timeMs
            fullLines.append(LyricLine(startMs: fullStart, text: row.fullText))

            let rawTimedTokens: [(startMs: Int, endMs: Int, text: String)] = row.words.enumerated().map { idx, tok in
                let nextMs = idx + 1 < row.words.count ? row.words[idx + 1].timeMs : tok.timeMs + 250
                return (tok.timeMs, max(tok.timeMs + 1, nextMs), tok.text)
            }
            let assembled = KRCParser.assembleTimedWords(from: rawTimedTokens)
            let chunkLimit = assembled.isCJK ? limit * 2 : limit

            let nextStart = index + 1 < filtered.count ? filtered[index + 1].timeMs : Int.max
            if assembled.words.count >= 2, row.words.first?.timeMs == row.timeMs,
               row.words.allSatisfy({ $0.timeMs < nextStart }),
               Set(assembled.words.map(\.startMs)).count >= 2 {
                hasWordTiming = true
                var chunkWords: [KRCParser.TimedWord] = []
                for word in assembled.words {
                    if let last = chunkWords.last, word.startMs > last.startMs,
                       chunkWords.count >= chunkLimit || !LyricSegmenter.fitsRow(KRCParser.joinWords(chunkWords.map(\.text) + [word.text], isCJK: assembled.isCJK)) {
                        if let first = chunkWords.first {
                            let start = compact.last.map { max($0.startMs + 1, first.startMs) } ?? first.startMs
                            let text = KRCParser.joinWords(chunkWords.map(\.text), isCJK: assembled.isCJK)
                            compact.append(LyricLine(startMs: start, text: text))
                        }
                        chunkWords.removeAll(keepingCapacity: true)
                    }
                    chunkWords.append(word)
                }
                if !chunkWords.isEmpty, let first = chunkWords.first {
                    let start = compact.last.map { max($0.startMs + 1, first.startMs) } ?? first.startMs
                    let text = KRCParser.joinWords(chunkWords.map(\.text), isCJK: assembled.isCJK)
                    compact.append(LyricLine(startMs: start, text: text))
                }
            } else {
                let start = compact.last.map { max($0.startMs + 1, fullStart) } ?? fullStart
                compact.append(LyricLine(startMs: start, text: row.fullText))
            }
        }
        guard !fullLines.isEmpty else { return nil }
        return LyricTrack(
            lines: fullLines,
            compactPhrases: hasWordTiming ? compact : fullLines,
            hasWordTiming: hasWordTiming
        )
    }

    /// Removes credit / metadata lines (e.g. `Producer:`, `Written by:`, `作词:`)
    /// unless doing so would leave the track completely empty.
    static func filterCredits<T>(_ items: [T], text: (T) -> String) -> [T] {
        let kept = items.filter { !isCreditLine(text($0)) }
        return kept.isEmpty ? items : kept
    }

    static func isCreditLine(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        let patterns = [
            #"^(?i)(produced|written|composed|arranged|mixed|mastered|recorded|lyrics|music|vocals|vocal|backing vocals)\s+by\s*[:：∶]"#,
            #"^(?i)(producer|composer|arranger|lyricist|songwriter|publisher|engineer|studio|mixing|mastering|arrangement|vocals|guitar|guitars|bass|drums|keyboard|synths|synthesizer|violin|viola|cello|strings|programming|a&r|op|sp)\s*[:：∶]"#,
            #"^(作词|作曲|编曲|演唱|制作|歌词|翻译|词|曲|制作人|混音|母带|录音|监制)\s*[:：∶]"#,
            #"^(?i)(https?://|www\.)\S+$"#,
        ]
        for pattern in patterns {
            if text.range(of: pattern, options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }

    /// Parses `<mm:ss.xx>token` runs from Enhanced LRC lines preserving raw whitespace
    /// so syllable-timed tags reassemble into natural words without inserting spaces.
    private static func parseInlineWordTokens(_ raw: String) -> [(timeMs: Int, text: String)] {
        guard raw.hasPrefix("<"), raw.contains(">") else { return [] }
        var result: [(Int, String)] = []
        var cursor = raw.startIndex
        while cursor < raw.endIndex {
            guard let open = raw[cursor...].firstIndex(of: "<"),
                  let close = raw[open...].firstIndex(of: ">") else { break }
            let tag = raw[raw.index(after: open)..<close]
            let afterClose = raw.index(after: close)
            let nextOpen = raw[afterClose...].firstIndex(of: "<") ?? raw.endIndex
            if let ms = timestampMs(tag) {
                let tokenText = String(raw[afterClose..<nextOpen])
                if !tokenText.isEmpty {
                    result.append((ms, tokenText))
                }
            }
            cursor = nextOpen
        }
        let nonBlank = result.filter { !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard nonBlank.count >= 2,
              zip(result, result.dropFirst()).allSatisfy({ $0.0 <= $1.0 }) else { return [] }
        return result
    }

    /// Strips `<mm:ss.xx>` inline word tags so full-line displays remain clean.
    private static func stripInlineTags(_ raw: String) -> String {
        guard raw.contains("<"), raw.contains(">") else { return raw }
        var out = ""
        var cursor = raw.startIndex
        while cursor < raw.endIndex {
            if let open = raw[cursor...].firstIndex(of: "<"),
               let close = raw[open...].firstIndex(of: ">"),
               timestampMs(raw[raw.index(after: open)..<close]) != nil {
                out.append(contentsOf: raw[cursor..<open])
                cursor = raw.index(after: close)
            } else {
                out.append(contentsOf: raw[cursor...])
                break
            }
        }
        return out
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    /// `mm:ss`, `mm:ss.frac` (1–3 digits), or `mm:ss:frac`. Returns nil for
    /// anything else, which is how metadata tags are filtered out.
    private static func timestampMs(_ tag: Substring) -> Int? {
        let comps = tag.split(separator: ":")
        guard comps.count == 2 || comps.count == 3, let minutes = Int(comps[0]) else { return nil }

        var secondsPart = comps[1]
        var fracPart: Substring? = comps.count == 3 ? comps[2] : nil
        if fracPart == nil, let dot = secondsPart.firstIndex(of: ".") {
            fracPart = secondsPart[secondsPart.index(after: dot)...]
            secondsPart = secondsPart[..<dot]
        }
        guard let seconds = Int(secondsPart), (0..<1440).contains(minutes), (0..<60).contains(seconds) else { return nil }

        var fracMs = 0
        if let frac = fracPart, !frac.isEmpty {
            let digits = frac.prefix(3)
            guard let value = Int(digits) else { return nil }
            switch digits.count {
            case 1: fracMs = value * 100
            case 2: fracMs = value * 10
            default: fracMs = value
            }
        }
        return (minutes * 60 + seconds) * 1000 + fracMs
    }

    private static func offsetValue(_ tag: Substring) -> Int? {
        let lower = tag.lowercased()
        guard lower.hasPrefix("offset:") else { return nil }
        return Int32(lower.dropFirst("offset:".count).trimmingCharacters(in: .whitespaces)).map(Int.init)
    }
}
