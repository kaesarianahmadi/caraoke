import Compression
import Foundation

/// Pure-Swift Kugou KRC (`krc1`) word-timed lyrics decoder and parser.
///
/// Format:
/// - Base64 payload → 4-byte ASCII magic `"krc1"` + XOR-obfuscated zlib stream
/// - 16-byte XOR key (public KRC spec) → standard zlib (2-byte header + raw deflate)
/// - Header tags include `[offset:±ms]`
/// - Decoded UTF-8 lines: `[lineStartMs,lineDurationMs]<wordOffsetMs,wordDurationMs,0>token...`
enum KRCParser {
    private static let magic: [UInt8] = [0x6B, 0x72, 0x63, 0x31] // "krc1"
    private static let xorKey: [UInt8] = [
        0x40, 0x47, 0x61, 0x77, 0x5E, 0x32, 0x74, 0x47,
        0x51, 0x36, 0x31, 0x2D, 0xCE, 0xD2, 0x6E, 0x69
    ]

    /// Decodes a Base64-encoded `krc1` payload into a word-timed `LyricTrack`.
    static func parse(base64Content: String,
                      title: String? = nil,
                      artist: String? = nil,
                      maxWords: Int = 4) -> LyricTrack? {
        guard let raw = Data(base64Encoded: base64Content, options: .ignoreUnknownCharacters),
              let decodedText = decodeKRCBytes(raw) else { return nil }
        return parseDecoded(decodedText, title: title, artist: artist, maxWords: maxWords)
    }

    /// Decrypts & inflates raw `krc1` bytes into UTF-8 KRC text.
    static func decodeKRCBytes(_ data: Data) -> String? {
        guard data.count > 10 else { return nil }
        let bytes = Array(data)
        guard Array(bytes[0..<4]) == magic else { return nil }

        var xored = [UInt8](repeating: 0, count: bytes.count - 4)
        for i in 0..<xored.count {
            xored[i] = bytes[i + 4] ^ xorKey[i % xorKey.count]
        }
        guard let inflated = inflateZlib(xored) else { return nil }
        return String(data: inflated, encoding: .utf8)
    }

    /// Parses decoded KRC UTF-8 text into full lines + true word-timed phrases,
    /// applying `[offset:±ms]` and stripping intro credit banners.
    static func parseDecoded(_ text: String,
                             title: String? = nil,
                             artist: String? = nil,
                             maxWords: Int = 4) -> LyricTrack? {
        struct RawLine {
            let startMs: Int
            let endMs: Int
            let fullText: String
            let words: [TimedWord]
            let isCJK: Bool
        }

        var offsetMs = 0
        var rows: [RawLine] = []

        for rawRow in text.components(separatedBy: .newlines) {
            let trimmed = rawRow.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("["),
                  let closeBracket = trimmed.firstIndex(of: "]") else { continue }
            let header = trimmed[trimmed.index(after: trimmed.startIndex)..<closeBracket]

            if let parsedOffset = parseOffsetTag(header) {
                offsetMs = parsedOffset
                continue
            }

            let comps = header.split(separator: ",")
            guard comps.count == 2,
                  let lineStart = Int(comps[0]),
                  let lineDur = Int(comps[1]),
                  lineStart >= 0, lineDur >= 0 else { continue }

            let body = String(trimmed[trimmed.index(after: closeBracket)...])
            let tokens = parseWordTokens(body, lineStartMs: lineStart)
            let assembled = assembleTimedWords(from: tokens)
            let reconstructed: String
            if !assembled.words.isEmpty {
                reconstructed = joinWords(assembled.words.map(\.text), isCJK: assembled.isCJK)
            } else {
                reconstructed = cleanPlainText(body)
            }
            guard !reconstructed.isEmpty else { continue }
            rows.append(RawLine(
                startMs: lineStart,
                endMs: lineStart + max(1, lineDur),
                fullText: reconstructed,
                words: assembled.words,
                isCJK: assembled.isCJK
            ))
        }
        guard !rows.isEmpty else { return nil }

        // Apply [offset:±ms] (positive shifts earlier, matching LRC convention).
        let shifted = rows.map { row -> RawLine in
            let s = max(0, row.startMs - offsetMs)
            let e = max(s + 1, row.endMs - offsetMs)
            let shiftedWords = row.words.map { w -> TimedWord in
                let ws = max(0, w.startMs - offsetMs)
                return TimedWord(startMs: ws, endMs: max(ws + 1, w.endMs - offsetMs), text: w.text)
            }
            return RawLine(startMs: s, endMs: e, fullText: row.fullText, words: shiftedWords, isCJK: row.isCJK)
        }

        // Strip credit lines and leading "Title - Artist" intro banner.
        var filtered = LRCParser.filterCredits(shifted) { $0.fullText }
        if filtered.count > 1, let first = filtered.first,
           isTitleBanner(first.fullText, startMs: first.startMs, title: title, artist: artist) {
            filtered.removeFirst()
        }
        filtered.sort { $0.startMs < $1.startMs }

        var fullLines: [LyricLine] = []
        var compact: [LyricLine] = []
        var usedWordTiming = false
        let limit = max(1, maxWords)

        for row in filtered {
            let lineStart = fullLines.last.map { max($0.startMs + 1, row.startMs) } ?? row.startMs
            let lineEnd = max(lineStart + 1, row.endMs)
            fullLines.append(LyricLine(startMs: lineStart, text: row.fullText, endMs: lineEnd))

            let chunkLimit = row.isCJK ? limit * 2 : limit
            if row.words.count >= 2 {
                usedWordTiming = true
                var chunkWords: [TimedWord] = []
                for word in row.words {
                    if chunkWords.count == chunkLimit {
                        appendChunk(chunkWords, isCJK: row.isCJK, to: &compact)
                        chunkWords.removeAll(keepingCapacity: true)
                    }
                    chunkWords.append(word)
                }
                if !chunkWords.isEmpty {
                    appendChunk(chunkWords, isCJK: row.isCJK, to: &compact)
                }
            } else {
                let start = compact.last.map { max($0.startMs + 1, lineStart) } ?? lineStart
                compact.append(LyricLine(startMs: start, text: row.fullText, endMs: max(start + 1, lineEnd)))
            }
        }

        guard !fullLines.isEmpty else { return nil }
        return LyricTrack(
            lines: fullLines,
            compactPhrases: usedWordTiming ? compact : fullLines,
            hasWordTiming: usedWordTiming
        )
    }

    // MARK: - Shared Word Assembly (used by both KRCParser and LRCParser)

    struct TimedWord {
        var startMs: Int
        var endMs: Int
        var text: String
    }

    /// Merges raw syllable/character tokens into whole words while preserving natural spacing:
    /// - Splits multi-word tokens containing internal spaces.
    /// - Re-attaches standalone punctuation (`","`, `"!"`, `"?"`, `"."`) and English
    ///   contraction suffixes (`"'m"`, `"'t"`, `"'s"`, `"'re"`, `"'ve"`, `"'ll"`, `"'d"`)
    ///   to the previous word with zero stray space.
    /// - Attaches opening brackets/quotes (`"("`, `"["`) to the following word.
    /// - Keeps CJK tokens unspaced when the line has no whitespace boundaries.
    static func assembleTimedWords(
        from tokens: [(startMs: Int, endMs: Int, text: String)]
    ) -> (words: [TimedWord], isCJK: Bool) {
        guard !tokens.isEmpty else { return ([], false) }

        let combined = tokens.map(\.text).joined()
        let hasSpaces = combined.contains(where: { $0.isWhitespace })
        let cjkLine = !hasSpaces && containsCJK(combined)

        if cjkLine {
            let units = tokens.compactMap { token -> TimedWord? in
                let t = token.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return nil }
                return TimedWord(startMs: token.startMs, endMs: max(token.startMs + 1, token.endMs), text: t)
            }
            return (units, true)
        }

        var words: [TimedWord] = []
        var current = ""
        var currentStart = 0
        var currentEnd = 0
        var pendingPrefix = ""
        var pendingPrefixStart: Int?

        func emitWord(_ text: String, start: Int, end: Int) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }

            if isOpeningPunctuation(trimmed) {
                if pendingPrefix.isEmpty { pendingPrefixStart = start }
                pendingPrefix.append(trimmed)
                return
            }

            if (isClosingPunctuation(trimmed) || isContractionSuffix(trimmed)), !words.isEmpty, pendingPrefix.isEmpty {
                words[words.count - 1].text.append(trimmed)
                words[words.count - 1].endMs = max(words[words.count - 1].endMs, end)
                return
            }

            let finalStart = pendingPrefixStart ?? start
            let finalText = pendingPrefix + trimmed
            pendingPrefix = ""
            pendingPrefixStart = nil
            words.append(TimedWord(startMs: finalStart, endMs: max(finalStart + 1, end), text: finalText))
        }

        func flush() {
            if !current.isEmpty {
                emitWord(current, start: currentStart, end: currentEnd)
                current = ""
            }
        }

        for token in tokens {
            let raw = token.text
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                flush()
                continue
            }

            let leadingSpace = raw.first?.isWhitespace == true
            let trailingSpace = raw.last?.isWhitespace == true
            let pieces = raw.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard !pieces.isEmpty else {
                flush()
                continue
            }

            if leadingSpace { flush() }

            if pieces.count == 1 {
                if current.isEmpty { currentStart = token.startMs }
                current.append(pieces[0])
                currentEnd = token.endMs
                if trailingSpace { flush() }
            } else {
                // Multi-word token (e.g. "in the "): split cleanly across internal spaces.
                let span = max(1, token.endMs - token.startMs)
                for (idx, piece) in pieces.enumerated() {
                    let pieceStart = token.startMs + (span * idx) / pieces.count
                    let pieceEnd = token.startMs + (span * (idx + 1)) / pieces.count
                    if idx == 0 {
                        if current.isEmpty { currentStart = pieceStart }
                        current.append(piece)
                        currentEnd = max(currentStart + 1, pieceEnd)
                        flush()
                    } else if idx == pieces.count - 1 {
                        currentStart = pieceStart
                        current = piece
                        currentEnd = max(pieceStart + 1, token.endMs)
                        if trailingSpace { flush() }
                    } else {
                        emitWord(piece, start: pieceStart, end: max(pieceStart + 1, pieceEnd))
                    }
                }
            }
        }
        flush()

        if !pendingPrefix.isEmpty {
            if !words.isEmpty {
                words[words.count - 1].text.append(pendingPrefix)
            } else {
                let s = pendingPrefixStart ?? tokens[0].startMs
                words.append(TimedWord(startMs: s, endMs: s + 1, text: pendingPrefix))
            }
        }

        return (words, false)
    }

    static func joinWords(_ words: [String], isCJK: Bool) -> String {
        if isCJK { return words.joined() }
        return words.joined(separator: " ")
    }

    // MARK: - Internals

    private static func appendChunk(_ chunk: [TimedWord], isCJK: Bool, to out: inout [LyricLine]) {
        guard let first = chunk.first, let last = chunk.last else { return }
        let text = joinWords(chunk.map(\.text), isCJK: isCJK)
        guard !text.isEmpty else { return }
        let start = out.last.map { max($0.startMs + 1, first.startMs) } ?? first.startMs
        let end = max(start + 1, last.endMs)
        out.append(LyricLine(startMs: start, text: text, endMs: end))
    }

    private static func parseOffsetTag(_ tag: Substring) -> Int? {
        let lower = tag.lowercased()
        guard lower.hasPrefix("offset:") else { return nil }
        return Int(tag.dropFirst("offset:".count).trimmingCharacters(in: .whitespaces))
    }

    private static func parseWordTokens(_ body: String, lineStartMs: Int) -> [(startMs: Int, endMs: Int, text: String)] {
        guard body.contains("<"), body.contains(">") else { return [] }
        var out: [(Int, Int, String)] = []
        var cursor = body.startIndex
        while cursor < body.endIndex {
            guard let open = body[cursor...].firstIndex(of: "<"),
                  let close = body[open...].firstIndex(of: ">") else { break }
            let tag = body[body.index(after: open)..<close]
            let afterClose = body.index(after: close)
            let nextOpen = body[afterClose...].firstIndex(of: "<") ?? body.endIndex
            let parts = tag.split(separator: ",")
            if parts.count >= 2, let offsetMs = Int(parts[0]), let durMs = Int(parts[1]), offsetMs >= 0 {
                let tokenText = String(body[afterClose..<nextOpen])
                if !tokenText.isEmpty {
                    let s = lineStartMs + offsetMs
                    out.append((s, s + max(1, durMs), tokenText))
                }
            }
            cursor = nextOpen
        }
        return out
    }

    private static func isClosingPunctuation(_ s: String) -> Bool {
        let closing = CharacterSet(charactersIn: ",.!?;:)]}…、。！？，；：）》】")
        return !s.isEmpty && s.unicodeScalars.allSatisfy { closing.contains($0) }
    }

    private static func isOpeningPunctuation(_ s: String) -> Bool {
        let opening = CharacterSet(charactersIn: "([{（《【")
        return !s.isEmpty && s.unicodeScalars.allSatisfy { opening.contains($0) }
    }

    private static func isContractionSuffix(_ s: String) -> Bool {
        guard let first = s.first, first == "'" || first == "’" else { return false }
        let suffix = s.dropFirst().lowercased()
        return ["m", "s", "t", "re", "ve", "ll", "d", "n", "em"].contains(suffix)
    }

    private static func containsCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3040...0x30FF).contains(scalar.value)
                || (0xAC00...0xD7AF).contains(scalar.value)
        }
    }

    private static func cleanPlainText(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func isTitleBanner(_ text: String, startMs: Int, title: String?, artist: String?) -> Bool {
        guard startMs <= 3_500 else { return false }
        let normLine = TrackMatcher.normalizeTitle(text)
        if let title, !title.isEmpty {
            let nt = TrackMatcher.normalizeTitle(title)
            if text.contains(" - ") || text.contains(" — ") {
                if !nt.isEmpty && (normLine == nt || text.lowercased().contains(nt)) {
                    if let artist, !artist.isEmpty {
                        let na = TrackMatcher.normalizeArtist(artist)
                        if !na.isEmpty && (TrackMatcher.normalizeArtist(text).contains(na) || text.lowercased().contains(na)) {
                            return true
                        }
                    } else {
                        return true
                    }
                }
            }
        }
        return false
    }

    /// Inflates a standard RFC 1950 zlib byte stream using Apple's native `Compression`
    /// framework (`COMPRESSION_ZLIB` operates on the raw deflate payload after the 2-byte header).
    private static func inflateZlib(_ bytes: [UInt8]) -> Data? {
        guard bytes.count > 6 else { return nil }
        let hasZlibHeader = bytes[0] == 0x78
        let startOffset = hasZlibHeader ? 2 : 0
        let endOffset = hasZlibHeader ? bytes.count - 4 : bytes.count
        guard endOffset > startOffset else { return nil }
        let payload = Array(bytes[startOffset..<endOffset])

        var capacity = max(16_384, payload.count * 6)
        while capacity <= 2_097_152 {
            var dst = [UInt8](repeating: 0, count: capacity)
            let decodedCount = payload.withUnsafeBytes { srcBuf -> Int in
                guard let srcPtr = srcBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(&dst, capacity, srcPtr, payload.count, nil, COMPRESSION_ZLIB)
            }
            if decodedCount == 0 {
                return nil
            }
            if decodedCount < capacity {
                return Data(dst.prefix(decodedCount))
            }
            capacity *= 2
        }
        return nil
    }
}
