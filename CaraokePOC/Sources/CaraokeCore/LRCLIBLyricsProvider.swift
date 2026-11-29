import Foundation

/// LRCLIB-backed `LyricsRepository` (https://lrclib.net — free, keyless, open
/// to all applications per its own API docs).
///
/// Lookup order:
/// 1. fresh disk cache (≤ TTL) → return without network,
/// 2. `GET /api/get` (exact match, retrying without album if needed). If it
///    carries verified word-level timing (`hasWordSync`), return immediately.
/// 3. `GET /api/search` (structured query, then `q=` fallback) — upgrades a
///    line-only `/api/get` hit whenever a `hasWordSync` YAML entry exists, or
///    rescues `/api/get` 404 / multi-artist / punctuation misses.
/// 4. network failure → serve stale cache if available.
final class LRCLIBLyricsProvider: LyricsRepository {

    struct TrackResponse: Codable, Equatable {
        let id: Int
        let trackName: String
        let artistName: String
        let albumName: String?
        let duration: Double?
        let instrumental: Bool?
        let plainLyrics: String?
        let syncedLyrics: String?
        let hasWordSync: Bool?
        let lyricsfile: String?
    }

    static let defaultBase = URL(string: "https://lrclib.net")!

    private let base: URL
    private let session: URLSession
    private let cache: LyricsDiskCache
    private let timeout: TimeInterval
    let userAgent: String
    var now: () -> Date
    private var nextAllowedRequestAt: Date?

    init(session: URLSession = .shared,
         cache: LyricsDiskCache = LyricsDiskCache(directory: LyricsDiskCache.defaultDirectory()),
         base: URL = LRCLIBLyricsProvider.defaultBase,
         timeout: TimeInterval = 15,
         userAgent: String = "Caraoke/0.1 (https://github.com/caraoke/caraoke)",
         now: @escaping () -> Date = { Date() }) {
        self.base = base
        self.session = session
        self.cache = cache
        self.timeout = timeout
        self.userAgent = userAgent
        self.now = now
    }

    func lyrics(for track: TrackSignature) async throws -> LyricTrack? {
        let signature = TrackMatcher.signature(title: track.title, artist: track.artist, durationMs: track.durationMs)
        let key = "timed-v3|" + signature

        if let entry = cache.retrieve(for: key), cache.isFresh(entry, now: now()),
           let lyrics = try Self.parseLyrics(from: entry.body) {
            return lyrics
        }

        if let until = nextAllowedRequestAt, now() < until {
            if let entry = cache.retrieve(for: key) ?? cache.retrieve(for: "timed-v2|" + signature) ?? cache.retrieve(for: signature) {
                return try Self.parseLyrics(from: entry.body)
            }
            throw LyricsError.rateLimited(until: until)
        }

        do {
            var lineOnlyExact: (body: Data, track: LyricTrack)?
            if let body = try await fetchExact(track), let parsed = try Self.parseLyrics(from: body) {
                if parsed.hasWordTiming {
                    cache.store(body, for: key, at: now())
                    return parsed
                }
                lineOnlyExact = (body, parsed)
            }

            // If /api/get missed or only returned line-level LRC, check /api/search
            // for a verified word-synced YAML entry (or synced fallback on miss).
            let searchBody: Data?
            if lineOnlyExact != nil {
                searchBody = try? await fetchSearch(track, requireWordSync: true)
            } else {
                searchBody = try await fetchSearch(track, requireWordSync: false)
            }
            if let searchBody, let parsed = try Self.parseLyrics(from: searchBody) {
                cache.store(searchBody, for: key, at: now())
                return parsed
            }
            if let exact = lineOnlyExact {
                cache.store(exact.body, for: key, at: now())
                return exact.track
            }
            return nil
        } catch let error as LyricsError {
            if case .rateLimited(let until) = error {
                nextAllowedRequestAt = until
                if let entry = cache.retrieve(for: key) ?? cache.retrieve(for: "timed-v2|" + signature) ?? cache.retrieve(for: signature) {
                    return try Self.parseLyrics(from: entry.body)
                }
            }
            throw error
        } catch {
            if let entry = cache.retrieve(for: key) ?? cache.retrieve(for: "timed-v2|" + signature) ?? cache.retrieve(for: signature) {
                return try Self.parseLyrics(from: entry.body)
            }
            throw LyricsError.network(error)
        }
    }

    // MARK: - Endpoints

    private func fetchExact(_ track: TrackSignature) async throws -> Data? {
        if let album = track.album, !album.isEmpty,
           let body = try await fetchOne(at: exactURL(track, album: album)),
           try Self.parseLyrics(from: body) != nil {
            return body
        }
        return try await fetchOne(at: exactURL(track, album: nil))
    }

    private func exactURL(_ track: TrackSignature, album: String?) -> URL {
        var components = URLComponents(url: base.appendingPathComponent("api/get"),
                                       resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist),
        ]
        if let album, !album.isEmpty {
            items.append(URLQueryItem(name: "album_name", value: album))
        }
        if let ms = track.durationMs, ms > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int((Double(ms) / 1000).rounded()))))
        }
        components.queryItems = items
        return components.url!
    }

    private func fetchSearch(_ track: TrackSignature, requireWordSync: Bool) async throws -> Data? {
        let primary = TrackMatcher.primaryArtist(track.artist)
        let query = "\(track.title) \(primary.isEmpty ? track.artist : primary)"
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if requireWordSync {
            // Single lightweight full-text search when /api/get already matched line-only.
            guard !query.isEmpty else { return nil }
            return try await runSearch(
                queryItems: [URLQueryItem(name: "q", value: query)],
                track: track,
                requireWordSync: true
            )
        }
        let structuredItems = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: primary.isEmpty ? track.artist : primary),
        ]
        if let match = try await runSearch(queryItems: structuredItems, track: track, requireWordSync: false) {
            return match
        }
        guard !query.isEmpty else { return nil }
        return try await runSearch(
            queryItems: [URLQueryItem(name: "q", value: query)],
            track: track,
            requireWordSync: false
        )
    }

    private func runSearch(queryItems: [URLQueryItem],
                           track: TrackSignature,
                           requireWordSync: Bool) async throws -> Data? {
        var components = URLComponents(url: base.appendingPathComponent("api/search"),
                                       resolvingAgainstBaseURL: false)!
        components.queryItems = queryItems
        let (data, http) = try await perform(components.url!)
        try Self.checkStatus(http, now: now())
        guard http.statusCode == 200,
              let list = try? JSONDecoder().decode([TrackResponse].self, from: data)
        else { return nil }

        let toleranceMs = 5_000
        let matching = list.filter { response in
            guard TrackMatcher.titlesMatch(response.trackName, track.title),
                  TrackMatcher.artistsMatch(response.artistName, track.artist) else { return false }
            guard let duration = track.durationMs else { return true }
            guard let seconds = response.duration, seconds.isFinite, seconds >= 0,
                  seconds <= Double(Int.max / 1000) else { return false }
            return abs(Int(seconds * 1000) - duration) <= toleranceMs
        }
        for response in matching where response.hasWordSync == true {
            let encoded = try JSONEncoder().encode(response)
            if let parsed = try Self.parseLyrics(from: encoded), parsed.hasWordTiming { return encoded }
        }
        guard !requireWordSync else { return nil }
        for response in matching {
            let encoded = try JSONEncoder().encode(response)
            if try Self.parseLyrics(from: encoded) != nil { return encoded }
        }
        return nil
    }

    private func fetchOne(at url: URL) async throws -> Data? {
        let (data, http) = try await perform(url)
        try Self.checkStatus(http, now: now())
        guard http.statusCode == 200,
              let object = try? JSONDecoder().decode(TrackResponse.self, from: data)
        else { return nil }
        return try JSONEncoder().encode(object)
    }

    private func perform(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LyricsError.networkUnderlying("LRCLIB returned a non-HTTP response")
        }
        return (data, http)
    }

    private static func checkStatus(_ http: HTTPURLResponse, now: Date) throws {
        switch http.statusCode {
        case 200, 404:
            return
        case 429:
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After")
                .flatMap { Double($0) } ?? 60
            throw LyricsError.rateLimited(until: now.addingTimeInterval(retryAfter))
        default:
            throw LyricsError.networkUnderlying("LRCLIB HTTP \(http.statusCode)")
        }
    }

    static func parseLyrics(from body: Data) throws -> LyricTrack? {
        let object = try JSONDecoder().decode(TrackResponse.self, from: body)
        guard !(object.instrumental ?? false) else { return nil }
        if object.hasWordSync == true, let yaml = object.lyricsfile,
           let timed = LyricsFileParser.parse(yaml) {
            return timed
        }
        guard let synced = object.syncedLyrics, !synced.isEmpty else { return nil }
        return LRCParser.parseTrack(synced)
    }
}
