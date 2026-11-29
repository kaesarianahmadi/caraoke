import Compression
import Foundation

/// Pure-Swift Kugou KRC (`krc1`) word-timed lyrics decoder and parser.
///
/// Format:
/// - Base64 payload → 4-byte ASCII magic `"krc1"` + XOR-obfuscated zlib stream
/// - 16-byte XOR key (public KRC spec) → standard zlib (2-byte header + raw deflate)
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

    /// Parses decoded KRC UTF-8 text into full lines + 4-word millisecond phrases,
    /// stripping intro credit banners (`Title - Artist`, `Lyrics by：...`, `Composed by：...`).
    static func parseDecoded(_ text: String,
                             title: String? = nil,
                             artist: String? = nil,
                             maxWords: Int = 4) -> LyricTrack? {
        struct RawLine {
            let startMs: Int
            let endMs: Int
            let fullText: String
            let tokens: [(startMs: Int, endMs: Int, text: String)]
        }

        var rows: [RawLine] = []
        for rawRow in text.components(separatedBy: .newlines) {
            let trimmed = rawRow.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("["),
                  let closeBracket = trimmed.firstIndex(of: "]") else { continue }
            let header = trimmed[trimmed.index(after: trimmed.startIndex)..<closeBracket]
            let comps = header.split(separator: ",")
            guard comps.count == 2,
                  let lineStart = Int(comps[0]),
                  let lineDur = Int(comps[1]),
                  lineStart >= 0, lineDur >= 0 else { continue }

            let body = String(trimmed[trimmed.index(after: closeBracket)...])
            let tokens = parseWordTokens(body, lineStartMs: lineStart)
            let reconstructed: String
            if !tokens.isEmpty {
                reconstructed = normalizeSpaces(tokens.map(\.text).joined())
            } else {
                reconstructed = normalizeSpaces(body)
            }
            guard !reconstructed.isEmpty else { continue }
            rows.append(RawLine(
                startMs: lineStart,
                endMs: lineStart + max(1, lineDur),
                fullText: reconstructed,
                tokens: tokens
            ))
        }
        guard !rows.isEmpty else { return nil }

        // Strip credit lines and leading "Title - Artist" intro banner.
        var filtered = LRCParser.filterCredits(rows) { $0.fullText }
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

            // Group KRC tokens into whole words (preserving multi-token words / CJK).
            let words = assembleWords(from: row.tokens)
            if words.count >= 2 {
                usedWordTiming = true
                var chunkWords: [(startMs: Int, endMs: Int, text: String)] = []
                for word in words {
                    if chunkWords.count == limit {
                        appendChunk(chunkWords, to: &compact)
                        chunkWords.removeAll(keepingCapacity: true)
                    }
                    chunkWords.append(word)
                }
                if !chunkWords.isEmpty {
                    appendChunk(chunkWords, to: &compact)
                }
            } else {
                let start = compact.last.map { max($0.startMs + 1, lineStart) } ?? lineStart
                compact.append(LyricLine(startMs: start, text: row.fullText, endMs: max(start + 1, lineEnd)))
            }
        }

        guard !fullLines.isEmpty else { return nil }
        let phrases = usedWordTiming ? compact : LyricSegmenter.segmentTimedLines(fullLines, maxWords: limit)
        return LyricTrack(lines: fullLines, compactPhrases: phrases, hasWordTiming: usedWordTiming)
    }

    // MARK: - Internals

    private static func appendChunk(_ chunk: [(startMs: Int, endMs: Int, text: String)], to out: inout [LyricLine]) {
        guard let first = chunk.first, let last = chunk.last else { return }
        let text = chunk.map(\.text).joined(separator: " ")
        guard !text.isEmpty else { return }
        let start = out.last.map { max($0.startMs + 1, first.startMs) } ?? first.startMs
        let end = max(start + 1, last.endMs)
        out.append(LyricLine(startMs: start, text: text, endMs: end))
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

    /// Merges syllable/whitespace KRC tokens into whole words with accurate start/end times.
    private static func assembleWords(from tokens: [(startMs: Int, endMs: Int, text: String)]) -> [(startMs: Int, endMs: Int, text: String)] {
        var words: [(startMs: Int, endMs: Int, text: String)] = []
        var current = ""
        var currentStart = 0
        var currentEnd = 0

        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                words.append((currentStart, max(currentStart + 1, currentEnd), trimmed))
            }
            current = ""
        }

        for token in tokens {
            let raw = token.text
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                flush()
                continue
            }
            let leadingSpace = raw.first?.isWhitespace == true
            let trailingSpace = raw.last?.isWhitespace == true
            if leadingSpace { flush() }
            if current.isEmpty { currentStart = token.startMs }
            current.append(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            currentEnd = token.endMs
            if trailingSpace { flush() }
        }
        flush()
        return words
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
                        if !na.isEmpty && TrackMatcher.normalizeArtist(text).contains(na) || text.lowercased().contains(na) {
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

    private static func normalizeSpaces(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Inflates a standard RFC 1950 zlib byte stream using Apple's native `Compression`
    /// framework (`COMPRESSION_ZLIB` operates on the raw deflate payload after the 2-byte header).
    private static func inflateZlib(_ bytes: [UInt8]) -> Data? {
        guard bytes.count > 6 else { return nil }
        // Standard zlib header starts with CMF=0x78 (deflate, 32K window)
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
