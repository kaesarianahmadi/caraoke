import Foundation

/// A lyric result handed to the matcher by any lyrics source — a provider API
/// now, local LRC imports later. Deliberately vendor-agnostic.
struct LyricsCandidate: Equatable {
    let title: String?
    let durationMs: Int?
    let hasSyncedLyrics: Bool
}

/// Title/artist normalization for lyric-provider queries and cache keys.
/// Handles Unicode diacritic folding (e.g. `ROSÉ` → `rose`), curly quotes,
/// punctuation differences, and comma/`&` multi-artist credits.
enum TrackMatcher {
    /// "Song (feat. X) - Remix" → "song"
    static func normalizeTitle(_ raw: String) -> String {
        var s = fold(raw)
        s = stripBracketed(s)
        if let dash = s.range(of: " - ") {
            s = String(s[..<dash.lowerBound])
        }
        s = stripFeatClause(s)
        s = stripPunctuation(s)
        return collapseWhitespace(s)
    }

    /// "Rihanna feat. JAY-Z" → "rihanna", "Feby Putri, Fiersa Besari" → "feby putri"
    static func normalizeArtist(_ raw: String) -> String {
        var s = fold(raw)
        s = stripBracketed(s)
        s = stripFeatClause(s)
        s = splitPrimaryArtist(s)
        s = stripPunctuation(s)
        return collapseWhitespace(s)
    }

    /// Returns the primary credited artist preserving readable casing for search queries.
    static func primaryArtist(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for sep in [",", " & ", " x ", " X ", " / ", " feat. ", " feat ", " featuring ", " ft. ", " ft "] {
            if let r = s.range(of: sep, options: .caseInsensitive) {
                s = String(s[..<r.lowerBound])
            }
        }
        return collapseWhitespace(s)
    }

    static func titlesMatch(_ a: String, _ b: String) -> Bool {
        let na = normalizeTitle(a)
        let nb = normalizeTitle(b)
        return !na.isEmpty && na == nb && recordingVersion(a) == recordingVersion(b)
    }

    // Keep alternate performances out of the studio recording's cache.
    private static func recordingVersion(_ title: String) -> String {
        let normalized = fold(title).replacingOccurrences(of: " - ", with: "(")
        guard let start = normalized.firstIndex(where: { $0 == "(" || $0 == "[" }) else { return "" }
        let markers: Set<String> = ["live", "acoustic", "remix", "mix", "instrumental", "karaoke", "slowed", "sped", "demo", "unplugged", "remaster", "remastered", "edit", "extended", "reverb", "cover", "reprise"]
        return normalized[start...].split(whereSeparator: { "()[]".contains($0) }).compactMap { part -> String? in
            let words = collapseWhitespace(stripPunctuation(String(part))).split(separator: " ").map(String.init)
            guard !markers.isDisjoint(with: words) else { return nil }
            return words.map { $0 == "remastered" ? "remaster" : $0 }.joined(separator: " ")
        }.joined(separator: " ")
    }

    static func artistsMatch(_ a: String, _ b: String) -> Bool {
        let na = normalizeArtist(a)
        let nb = normalizeArtist(b)
        guard !na.isEmpty, !nb.isEmpty else { return false }
        return na == nb
    }

    /// Cache key for a track. Duration is bucketed to 5 s so slightly different
    /// reports of the same track (Apple Music vs Spotify) collide cleanly.
    static func signature(title: String, artist: String, durationMs: Int?) -> String {
        let bucket = durationMs.map { Int((Double($0) / 5000.0).rounded()) } ?? -1
        return "\(normalizeTitle(title))|\(recordingVersion(title))|\(normalizeArtist(artist))|\(bucket)"
    }

    /// Picks the candidate whose normalized title matches and whose duration
    /// is within ±3 s (when ours is known); prefers synced lyrics.
    static func bestMatch(from candidates: [LyricsCandidate],
                          title: String,
                          durationMs: Int?) -> LyricsCandidate? {
        let matches = candidates.filter { candidate in
            guard titlesMatch(candidate.title ?? "", title) else { return false }
            guard let durationMs else { return true }
            guard let duration = candidate.durationMs else { return false }
            return abs(duration - durationMs) <= 3000
        }
        return matches.min { lhs, rhs in
            if lhs.hasSyncedLyrics != rhs.hasSyncedLyrics { return lhs.hasSyncedLyrics }
            guard let durationMs, let a = lhs.durationMs, let b = rhs.durationMs else { return false }
            return abs(a - durationMs) < abs(b - durationMs)
        }
    }

    // MARK: - Helpers

    private static func fold(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func stripBracketed(_ s: String) -> String {
        var out = ""
        var depth = 0
        for ch in s {
            if ch == "(" || ch == "[" {
                depth += 1
            } else if ch == ")" || ch == "]" {
                if depth > 0 { depth -= 1 }
            } else if depth == 0 {
                out.append(ch)
            }
        }
        return out
    }

    private static let featMarkers = [" feat. ", " feat ", " featuring ", " ft. ", " ft "]

    private static func stripFeatClause(_ s: String) -> String {
        var s = s
        for marker in featMarkers {
            if let r = s.range(of: marker) {
                s = String(s[..<r.lowerBound])
            }
        }
        return s
    }

    private static func splitPrimaryArtist(_ s: String) -> String {
        var out = s
        for sep in [",", " & ", " x ", " / "] {
            if let r = out.range(of: sep) {
                out = String(out[..<r.lowerBound])
            }
        }
        return out
    }

    private static func stripPunctuation(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for scalar in s.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || CharacterSet.whitespaces.contains(scalar) {
                out.unicodeScalars.append(scalar)
            } else {
                out.append(" ")
            }
        }
        return out
    }

    private static func collapseWhitespace(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
