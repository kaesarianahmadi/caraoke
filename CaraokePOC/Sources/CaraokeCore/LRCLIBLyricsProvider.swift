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
actor LRCLIBLyricsProvider: LyricsRepository {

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

        func matches(_ track: TrackSignature) -> Bool {
            guard TrackMatcher.titlesMatch(trackName, track.title),
                  TrackMatcher.artistsMatch(artistName, track.artist) else { return false }
            guard let ms = track.durationMs, ms > 0 else { return true }
            guard let duration, duration >= 0 else { return false }
            return abs(duration * 1000 - Double(ms)) <= 3000
        }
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
        let key = "lrclib|" + track.cacheKey

        let entry = cache.retrieve(for: key)
        let cached = entry.flatMap { entry -> LyricTrack? in
            guard let response = try? JSONDecoder().decode(TrackResponse.self, from: entry.body), response.matches(track),
                  let parsed = try? Self.parseLyrics(from: entry.body), parsed.isUsable(durationMs: track.durationMs) else { return nil }
            return parsed
        }
        if let entry, cache.isFresh(entry, now: now()), let lyrics = cached {
            return lyrics
        }

        if let until = nextAllowedRequestAt, now() < until {
            if let cached { return cached }
            throw LyricsError.rateLimited(until: until)
        }

        do {
            var lineOnlyExact: (body: Data, track: LyricTrack)?
            if let body = try await fetchExact(track), let parsed = try Self.parseLyrics(from: body), parsed.isUsable(durationMs: track.durationMs) {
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
                do {
                    searchBody = try await fetchSearch(track, requireWordSync: true)
                } catch {
                    try Task.checkCancellation()
                    if case LyricsError.rateLimited(let until) = error { nextAllowedRequestAt = until }
                    // An interrupted upgrade must not cache line-only data for 30 days.
                    return lineOnlyExact?.track
                }
            } else {
                searchBody = try await fetchSearch(track, requireWordSync: false)
            }
            if let searchBody, let parsed = try Self.parseLyrics(from: searchBody),
               lineOnlyExact.map({ parsed.isBetter(than: $0.track) }) ?? true {
                cache.store(searchBody, for: key, at: now())
                return parsed
            }
            if let exact = lineOnlyExact {
                cache.store(exact.body, for: key, at: now())
                return exact.track
            }
            return nil
        } catch {
            try Task.checkCancellation()
            if case LyricsError.rateLimited(let until) = error { nextAllowedRequestAt = until }
            if let cached { return cached }
            if let error = error as? LyricsError { throw error }
            throw LyricsError.network(error)
        }
    }

    // MARK: - Endpoints

    private func fetchExact(_ track: TrackSignature) async throws -> Data? {
        if let album = track.album, !album.isEmpty,
           let body = try await fetchOne(at: exactURL(track, album: album), track: track),
           try Self.parseLyrics(from: body) != nil {
            return body
        }
        return try await fetchOne(at: exactURL(track, album: nil), track: track)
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

        var matching = list.filter { $0.matches(track) }
        if let duration = track.durationMs, duration > 0 {
            let seconds = Double(duration) / 1000
            matching.sort { lhs, rhs in
                if let album = track.album?.lowercased() {
                    let a = lhs.albumName?.lowercased() == album, b = rhs.albumName?.lowercased() == album
                    if a != b { return a }
                }
                return abs((lhs.duration ?? 0) - seconds) < abs((rhs.duration ?? 0) - seconds)
            }
        }
        var best: (body: Data, track: LyricTrack)?
        for response in matching {
            try Task.checkCancellation()
            if requireWordSync && response.hasWordSync != true && response.syncedLyrics?.contains("<") != true { continue }
            let encoded = try JSONEncoder().encode(response)
            guard let parsed = try Self.parseLyrics(from: encoded), parsed.isUsable(durationMs: track.durationMs),
                  !requireWordSync || parsed.hasWordTiming else { continue }
            if best.map({ parsed.isBetter(than: $0.track) }) ?? true { best = (encoded, parsed) }
        }
        return best?.body
    }

    private func fetchOne(at url: URL, track: TrackSignature) async throws -> Data? {
        let (data, http) = try await perform(url)
        try Self.checkStatus(http, now: now())
        guard http.statusCode == 200,
              let object = try? JSONDecoder().decode(TrackResponse.self, from: data), object.matches(track)
        else { return nil }
        return try JSONEncoder().encode(object)
    }

    private func perform(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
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
        let synced = object.syncedLyrics.flatMap { LRCParser.parseTrack($0) }
        guard object.hasWordSync == true, let yaml = object.lyricsfile,
              let timed = LyricsFileParser.parse(yaml), timed.hasWordTiming || synced == nil else { return synced }
        if let synced, synced.isBetter(than: timed) { return synced }
        return timed
    }
}
