import Foundation

/// Direct Kugou Music (`lyrics.kugou.com`) word-timed KRC `LyricsRepository`.
/// Keyless public CDN (~130 ms median) that supplies millisecond word-by-word
/// timestamps across Indonesian, Asian, and global catalogs without proxying.
final class KugouLyricsProvider: LyricsRepository {
    static let defaultBase = URL(string: "https://lyrics.kugou.com")!

    private struct SearchResponse: Decodable {
        let candidates: [Candidate]?
    }

    private struct Candidate: Decodable {
        let id: String
        let accesskey: String
        let song: String?
        let singer: String?
        let duration: Int?
        let score: Int?
    }

    private struct DownloadResponse: Decodable {
        let content: String?
    }

    private let base: URL
    private let session: URLSession
    private let cache: LyricsDiskCache?
    private let timeout: TimeInterval

    init(session: URLSession = .shared,
         cache: LyricsDiskCache? = LyricsDiskCache(directory: LyricsDiskCache.defaultDirectory()),
         base: URL = KugouLyricsProvider.defaultBase,
         timeout: TimeInterval = 6) {
        self.session = session
        self.cache = cache
        self.base = base
        self.timeout = timeout
    }

    func lyrics(for track: TrackSignature) async throws -> LyricTrack? {
        let key = "krc|" + track.cacheKey
        if let cache, let entry = cache.retrieve(for: key), cache.isFresh(entry),
           let b64 = String(data: entry.body, encoding: .utf8),
           let parsed = KRCParser.parse(base64Content: b64, title: track.title, artist: track.artist),
           parsed.isUsable(durationMs: track.durationMs) {
            return parsed
        }

        let matches = try await searchCandidates(for: track)
        var lineOnly: LyricTrack?
        for candidate in matches.prefix(2) {
            try Task.checkCancellation()
            guard let b64 = try await downloadKRC(id: candidate.id, accesskey: candidate.accesskey),
                  let parsed = KRCParser.parse(base64Content: b64, title: track.title, artist: track.artist),
                  parsed.isUsable(durationMs: track.durationMs) else { continue }
            guard parsed.hasWordTiming else {
                if lineOnly == nil { lineOnly = parsed }
                continue
            }
            cache?.store(Data(b64.utf8), for: key)
            return parsed
        }
        return lineOnly
    }

    private func searchCandidates(for track: TrackSignature) async throws -> [Candidate] {
        let primary = TrackMatcher.primaryArtist(track.artist)
        let keyword = primary.isEmpty ? track.title : "\(primary) - \(track.title)"
        var components = URLComponents(url: base.appendingPathComponent("search"), resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "man", value: "yes"),
            URLQueryItem(name: "client", value: "pc"),
            URLQueryItem(name: "keyword", value: keyword),
        ]
        if let ms = track.durationMs, ms > 0 {
            items.append(URLQueryItem(name: "duration", value: String(ms)))
        }
        components.queryItems = items
        guard let url = components.url else { return [] }

        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.setValue("Caraoke/0.1", forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(SearchResponse.self, from: data),
              let candidates = decoded.candidates, !candidates.isEmpty else {
            return []
        }

        let matched = candidates.filter { cand in
            guard TrackMatcher.titlesMatch(cand.song ?? "", track.title) else { return false }
            guard let singer = cand.singer, TrackMatcher.artistsMatch(singer, track.artist) else { return false }
            if let wantedDur = track.durationMs, wantedDur > 0 {
                guard let candDur = cand.duration, candDur > 0 else { return false }
                return abs(candDur - wantedDur) <= 3_000
            }
            return true
        }

        return matched.sorted { lhs, rhs in
            if let ms = track.durationMs, let a = lhs.duration, let b = rhs.duration,
               ms > 0, abs(a - ms) != abs(b - ms) { return abs(a - ms) < abs(b - ms) }
            return (lhs.score ?? 0) > (rhs.score ?? 0)
        }
    }

    private func downloadKRC(id: String, accesskey: String) async throws -> String? {
        var components = URLComponents(url: base.appendingPathComponent("download"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "client", value: "pc"),
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "accesskey", value: accesskey),
            URLQueryItem(name: "fmt", value: "krc"),
            URLQueryItem(name: "charset", value: "utf8"),
        ]
        guard let url = components.url else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.setValue("Caraoke/0.1", forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(DownloadResponse.self, from: data),
              let content = decoded.content, !content.isEmpty else {
            return nil
        }
        return content
    }
}
