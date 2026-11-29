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
        let key = "krc-v1|" + TrackMatcher.signature(title: track.title, artist: track.artist, durationMs: track.durationMs)
        if let cache, let entry = cache.retrieve(for: key), cache.isFresh(entry),
           let b64 = String(data: entry.body, encoding: .utf8),
           let parsed = KRCParser.parse(base64Content: b64, title: track.title, artist: track.artist) {
            return parsed
        }

        guard let candidate = try await searchCandidate(for: track) else { return nil }
        guard let b64 = try await downloadKRC(id: candidate.id, accesskey: candidate.accesskey) else { return nil }
        guard let parsed = KRCParser.parse(base64Content: b64, title: track.title, artist: track.artist) else { return nil }

        if let cache, let data = b64.data(using: .utf8) {
            cache.store(data, for: key)
        }
        return parsed
    }

    private func searchCandidate(for track: TrackSignature) async throws -> Candidate? {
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
        guard let url = components.url else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.setValue("Caraoke/0.1", forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(SearchResponse.self, from: data),
              let candidates = decoded.candidates, !candidates.isEmpty else {
            return nil
        }

        let wantTitle = TrackMatcher.normalizeTitle(track.title)
        let matched = candidates.filter { cand in
            let candTitle = TrackMatcher.normalizeTitle(cand.song ?? "")
            guard !candTitle.isEmpty, (candTitle == wantTitle || candTitle.contains(wantTitle)) else { return false }
            if let singer = cand.singer, !singer.trimmingCharacters(in: .whitespaces).isEmpty {
                guard TrackMatcher.artistsMatch(singer, track.artist) else { return false }
            }
            if let wantedDur = track.durationMs, wantedDur > 0, let candDur = cand.duration, candDur > 0 {
                return abs(candDur - wantedDur) <= 8_000
            }
            // Allow `duration == 0` candidates only on exact normalized title + artist match.
            return candTitle == wantTitle
        }

        return matched.max { lhs, rhs in
            let lScore = scoreCandidate(lhs, wantedDurationMs: track.durationMs)
            let rScore = scoreCandidate(rhs, wantedDurationMs: track.durationMs)
            return lScore < rScore
        }
    }

    private func scoreCandidate(_ cand: Candidate, wantedDurationMs: Int?) -> Int {
        var points = cand.score ?? 0
        if let wanted = wantedDurationMs, wanted > 0, let dur = cand.duration, dur > 0 {
            let diffSec = abs(dur - wanted) / 1000
            points += max(0, 20 - diffSec * 2)
        }
        return points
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
