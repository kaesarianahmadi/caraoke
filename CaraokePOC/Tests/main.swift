import Compression
import Foundation
import Dispatch

/// Runs an async body synchronously for the harness (no XCTest on this
/// machine). Returns (value, error) — exactly one is non-nil on completion.
final class AwaitBox<T> {
    var value: T?
    var error: Error?
}

var awaitResultStep = 0
func awaitResult<T>(_ body: @escaping () async throws -> T) -> (value: T?, error: Error?) {
    let box = AwaitBox<T>()
    let semaphore = DispatchSemaphore(value: 0)
    awaitResultStep += 1
    print("STEP \(awaitResultStep) enter")
    fflush(stdout)
    Task {
        do {
            box.value = try await body()
        } catch {
            box.error = error
        }
        semaphore.signal()
    }
    _ = semaphore.wait(timeout: .now() + 30)
    print("STEP \(awaitResultStep) exit (\(box.error.map { String(describing: $0) } ?? "ok"))")
    fflush(stdout)
    return (box.value, box.error)
}

/// The lyrics providers return an optional themselves, so awaiting them via
/// `awaitResult` produces a double optional. This flattens it.
func awaitLyrics(_ body: @escaping () async throws -> LyricTrack?) -> (value: LyricTrack?, error: Error?) {
    let outcome = awaitResult(body)
    return (outcome.value.flatMap { $0 }, outcome.error)
}

/// URLProtocol mock so the lyrics networking layer is testable without any
/// real network. Standard pattern: injectable handler + request counter.
final class MockURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    static var requestCount = 0
    static var lastQuery: [String: String]?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requestCount += 1
        Self.lastQuery = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
            .map { items in Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a }) }
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    static func reset() {
        handler = nil
        requestCount = 0
        lastQuery = nil
    }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    static func httpResponse(_ status: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://lrclib.net")!,
                        statusCode: status,
                        httpVersion: "HTTP/1.1",
                        headerFields: headers)!
    }

    static func trackJSON(id: Int,
                          synced: String?,
                          plain: String? = "la la la",
                          instrumental: Bool = false,
                          duration: Double = 210,
                          hasWordSync: Bool = false,
                          lyricsfile: String? = nil) -> Data {
        func jsonEscape(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n")
        }
        let syncedValue = synced.map { "\"" + jsonEscape($0) + "\"" } ?? "null"
        let plainValue = plain.map { "\"" + jsonEscape($0) + "\"" } ?? "null"
        let wordSyncField = hasWordSync ? ",\"hasWordSync\":true" : ""
        let yamlField = lyricsfile.map { ",\"lyricsfile\":\"" + jsonEscape($0) + "\"" } ?? ""
        let json = "{\"id\":\(id),\"trackName\":\"Demo Song\",\"artistName\":\"Demo Artist\",\"albumName\":\"Demo Album\",\"duration\":\(duration),\"instrumental\":\(instrumental),\"plainLyrics\":\(plainValue),\"syncedLyrics\":\(syncedValue)\(wordSyncField)\(yamlField)}"
        return Data(json.utf8)
    }

    /// Encodes UTF-8 KRC text into a real Base64 `krc1` binary (header + XOR + zlib).
    static func encodeKRCBase64(_ text: String) -> String {
        let plain = Array(text.utf8)
        let dstCap = max(256, plain.count + 128)
        var rawDeflate = [UInt8](repeating: 0, count: dstCap)
        let deflatedCount = plain.withUnsafeBytes { srcBuf in
            rawDeflate.withUnsafeMutableBytes { dstBuf in
                compression_encode_buffer(
                    dstBuf.bindMemory(to: UInt8.self).baseAddress!, dstCap,
                    srcBuf.bindMemory(to: UInt8.self).baseAddress!, plain.count,
                    nil, COMPRESSION_ZLIB
                )
            }
        }
        // Wrap raw deflate in standard 2-byte zlib header (0x78 0x9C) + 4-byte placeholder adler
        var zlib = [UInt8]([0x78, 0x9C])
        zlib.append(contentsOf: rawDeflate.prefix(deflatedCount))
        zlib.append(contentsOf: [0, 0, 0, 0])
        let xorKey: [UInt8] = [
            0x40, 0x47, 0x61, 0x77, 0x5E, 0x32, 0x74, 0x47,
            0x51, 0x36, 0x31, 0x2D, 0xCE, 0xD2, 0x6E, 0x69
        ]
        var out: [UInt8] = [0x6B, 0x72, 0x63, 0x31] // "krc1"
        for i in 0..<zlib.count {
            out.append(zlib[i] ^ xorKey[i % xorKey.count])
        }
        return Data(out).base64EncodedString()
    }
}

/// Minimal assertion harness so the timing core (and now the lyrics
/// networking layer) can be verified on a CommandLineTools-only machine
/// (no XCTest). Mirrors the XCTest cases in LyricTimingTests.swift, which
/// run inside Xcode. Exits 1 on any failure.
final class TestRunner {
    private var passed = 0
    private var failed = 0
    private var failures: [String] = []

    private var track: LyricTrack {
        LyricTrack(lines: [
            LyricLine(startMs: 0, text: "line one"),
            LyricLine(startMs: 5000, text: "line two"),
            LyricLine(startMs: 10000, text: "line three")
        ])
    }

    private func check(_ name: String, _ condition: @autoclosure () -> Bool) {
        if condition() {
            passed += 1
        } else {
            failed += 1
            failures.append(name)
            print("FAIL: \(name)")
        }
    }

    private func checkEqual<T: Equatable>(_ name: String, _ actual: T?, _ expected: T?) {
        check(name, actual == expected)
        if actual != expected {
            print("      actual=\(String(describing: actual)) expected=\(String(describing: expected))")
        }
    }

    func run() {
        // MARK: lineIndex
        checkEqual("beforeFirstLineIsNil", track.lineIndex(at: -1), nil)
        checkEqual("exactBoundary0", track.lineIndex(at: 0), 0)
        checkEqual("exactBoundary5000", track.lineIndex(at: 5000), 1)
        checkEqual("exactBoundary10000", track.lineIndex(at: 10000), 2)
        checkEqual("withinLine4999", track.lineIndex(at: 4999), 0)
        checkEqual("withinLine7500", track.lineIndex(at: 7500), 1)
        checkEqual("beyondLast", track.lineIndex(at: 999999), 2)

        // empty track
        let empty = LyricTrack(lines: [])
        checkEqual("emptyIndex", empty.lineIndex(at: 0), nil)
        checkEqual("emptyLine", empty.line(at: 0), nil)
        checkEqual("emptyNext", empty.nextLine(after: 0), nil)

        // MARK: current line
        checkEqual("currentAt0", track.line(at: 0)?.text, "line one")
        checkEqual("currentAt4999", track.line(at: 4999)?.text, "line one")
        checkEqual("currentAt5000", track.line(at: 5000)?.text, "line two")
        checkEqual("currentAt12345", track.line(at: 12345)?.text, "line three")
        checkEqual("currentBeforeStart", track.line(at: -1), nil)

        // MARK: next line
        checkEqual("nextDuringFirst", track.nextLine(after: 100)?.text, "line two")
        checkEqual("nextDuringLast", track.nextLine(after: 10000), nil)
        checkEqual("nextAfterEnd", track.nextLine(after: 99999), nil)
        checkEqual("nextBeforeStart", track.nextLine(after: -1), nil)

        // MARK: previous lines (karaoke context row)
        checkEqual("previousBeforeFirstEmpty", track.previousLines(before: 0, limit: 2), [])
        checkEqual("previousDuringFirstEmpty", track.previousLines(before: 100, limit: 2), [])
        checkEqual("previousDuringSecond", track.previousLines(before: 5000, limit: 2), ["line one"])
        checkEqual("previousDuringLast", track.previousLines(before: 12345, limit: 2), ["line one", "line two"])
        checkEqual("previousLimitOne", track.previousLines(before: 12345, limit: 1), ["line two"])

        // MARK: progress
        check("progressBeforeStart0", abs(track.progress(at: -100) - 0) < 0.0001)
        check("progressAtEnd1", abs(track.progress(at: 10000) - 1) < 0.0001)
        check("progressBeyondEnd1", abs(track.progress(at: 50000) - 1) < 0.0001)
        check("progressMidway", abs(track.progress(at: 5000) - 0.5) < 0.0001)

        // MARK: parser + fixture
        let fixture = FixtureLoader.loadDemoTrack()
        check("fixtureNonEmpty", !fixture.lines.isEmpty)
        check("fixtureHasEnoughLines", fixture.lines.count >= 8)
        let starts = fixture.lines.map(\.startMs)
        check("fixtureSorted", starts == starts.sorted())
        check("fixtureStrictlyIncreasing", Set(starts).count == starts.count)
        check("fixtureStartsWithZero", starts.first == 0)

        let parsed = TimedLyricParser.parse("0\thello\n\nbadrow\n\t\n5000\tworld\n")
        checkEqual("parserTexts", parsed.map(\.text), ["hello", "world"])
        checkEqual("parserStarts", parsed.map(\.startMs), [0, 5000])

        let snap = LyricSnapshotBuilder.snapshot(
            track: fixture, title: "Demo", artist: "Caraoke", positionMs: 7000, isPlaying: true
        )
        checkEqual("snapshotCurrent", snap.currentLine, fixture.line(at: 7000)?.text)
        checkEqual("snapshotNext", snap.nextLine, fixture.nextLine(after: 7000)?.text)
        check("snapshotPlaying", snap.isPlaying)
        check("snapshotProgress", abs(snap.progress - fixture.progress(at: 7000)) < 0.0001)
        checkEqual("snapshotStatus", snap.status, LyricStatus.playing)
        checkEqual("snapshotPositionMs", snap.positionMs, 7000)
        checkEqual("snapshotDurationMs", snap.durationMs, fixture.durationMs)

        // MARK: LyricStatus badge labels
        checkEqual("lyricStatusPlayingBadge", LyricStatus.playing.badge, "Playing")
        checkEqual("lyricStatusPausedBadge", LyricStatus.paused.badge, "Paused")
        checkEqual("lyricStatusNoLyricsBadge", LyricStatus.noLyrics.badge, "No lyrics")
        checkEqual("lyricStatusLoadingBadge", LyricStatus.loading.badge, "Finding lyrics…")
        checkEqual("lyricStatusStaleBadge", LyricStatus.stale.badge, "Ride ended")
        checkEqual("lyricStatusIdleBadge", LyricStatus.idle.badge, nil)

        // MARK: Ride Mode
        var model = RideModeModel()
        check("rideInitiallyOff", !model.isOn)
        model.start(at: 1000)
        check("rideOnAfterStart", model.isOn)
        model.stop(at: 7000)
        check("rideOffAfterStop", !model.isOn)
        checkEqual("rideDuration", model.totalRideMs, 6000)

        var model2 = RideModeModel()
        model2.start(at: 1000)
        model2.start(at: 5000)
        model2.stop(at: 9000)
        checkEqual("rideIgnoresDoubleStart", model2.totalRideMs, 8000)

        var model3 = RideModeModel()
        model3.stop(at: 100)
        checkEqual("rideStopNoStart", model3.totalRideMs, 0)

        var model4 = RideModeModel()
        model4.start(at: 0)
        model4.stop(at: 5000)
        model4.resetStats()
        checkEqual("rideReset", model4.totalRideMs, 0)

        // MARK: LRC parser (ported from DriveVerse, tested here)
        let lrc = LRCParser.parse(
            """
            [ti:Demo]
            [ar:Someone]
            [00:01.00]first
            [00:05.5]second
            [00:10.250][00:20.5]repeat
            [offset:500]
            [00:30]late
            """
        )
        checkEqual("lrcCount", lrc.count, 5)
        // [offset:500] shifts every entry 500 ms earlier, including the lines
        // that appeared before the tag in the source text.
        checkEqual("lrcFirst", lrc.first?.timeMs, 500)
        checkEqual("lrcFirstText", lrc.first?.text, "first")
        check("lrcFracOneDigit", lrc.contains { $0.timeMs == 5000 && $0.text == "second" })
        check("lrcMultiTag", lrc.filter { $0.text == "repeat" }.map(\.timeMs) == [9750, 20000])
        check("lrcOffset", lrc.contains { $0.timeMs == 29500 && $0.text == "late" })

        checkEqual("lrcColonFrac", LRCParser.parse("[01:02:30]x").first?.timeMs, 62300)
        checkEqual("lrcEmpty", LRCParser.parse("[ti:x]\n\nno brackets here").count, 0)
        checkEqual("lrcClampNegative", LRCParser.parse("[offset:2000]\n[00:01]x").first?.timeMs, 0)
        checkEqual("lrcNegativeOffset", LRCParser.parse("[offset:-1000]\n[00:01]x").first?.timeMs, 2000)

        let simultaneous = LRCParser.parse("[00:10.00]Lead\n[00:10.00]Backing")
        checkEqual("lrcSimultaneousCount", simultaneous.count, 2)
        check("lrcSimultaneousStrict", simultaneous[0].timeMs < simultaneous[1].timeMs)
        _ = LyricTrack(lines: simultaneous.map { LyricLine(startMs: $0.timeMs, text: $0.text) })

        let clampedIntro = LRCParser.parse("[offset:5000]\n[00:01.00]A\n[00:02.00]B")
        checkEqual("lrcClampedIntroCount", clampedIntro.count, 2)
        check("lrcClampedIntroStrict", clampedIntro[0].timeMs == 0 && clampedIntro[1].timeMs == 1)
        _ = LyricTrack(lines: clampedIntro.map { LyricLine(startMs: $0.timeMs, text: $0.text) })

        // MARK: TrackMatcher (ported from DriveVerse, vendor type decoupled)
        checkEqual("matchTitle", TrackMatcher.normalizeTitle("Song (feat. X) - Remix"), "song")
        checkEqual("matchArtist", TrackMatcher.normalizeArtist("Rihanna feat. JAY-Z"), "rihanna")
        checkEqual("matchWhitespace", TrackMatcher.normalizeTitle("  Hello   World  "), "hello world")
        checkEqual(
            "matchSignatureBucket",
            TrackMatcher.signature(title: "A", artist: "B", durationMs: 100000),
            TrackMatcher.signature(title: "A", artist: "B", durationMs: 102499)
        )
        check(
            "matchSignatureDifferent",
            TrackMatcher.signature(title: "A", artist: "B", durationMs: 100000)
                != TrackMatcher.signature(title: "A", artist: "C", durationMs: 100000)
        )
        let candidates = [
            LyricsCandidate(title: "Song", durationMs: 200_000, hasSyncedLyrics: false),
            LyricsCandidate(title: "Song", durationMs: 201_000, hasSyncedLyrics: true),
            LyricsCandidate(title: "Song", durationMs: 250_000, hasSyncedLyrics: true),
        ]
        check("matchPrefersSyncedWithinTolerance", TrackMatcher.bestMatch(from: candidates, title: "Song (Deluxe)", durationMs: 200_500)?.hasSyncedLyrics == true)
        check("matchRejectsFarDuration", TrackMatcher.bestMatch(from: [candidates[0], candidates[2]], title: "Song", durationMs: 200_500)?.durationMs == 200_000)
        check("matchNoDurationKnown", TrackMatcher.bestMatch(from: candidates, title: "Song", durationMs: nil)?.hasSyncedLyrics == true)
        check("matchNone", TrackMatcher.bestMatch(from: candidates, title: "Other", durationMs: nil) == nil)

        // MARK: ActivityUpdatePolicy (ported from DriveVerse, tested here)
        var policy = ActivityUpdatePolicy()
        check("policyFirstSends", policy.shouldUpdate(trackKey: "a|b", lineIndex: 0, isPlaying: true))
        check("policySameSuppresses", !policy.shouldUpdate(trackKey: "a|b", lineIndex: 0, isPlaying: true))
        check("policyLineChangeSends", policy.shouldUpdate(trackKey: "a|b", lineIndex: 1, isPlaying: true))
        check("policyPauseSends", policy.shouldUpdate(trackKey: "a|b", lineIndex: 1, isPlaying: false))
        check("policyTrackChangeSends", policy.shouldUpdate(trackKey: "c|d", lineIndex: 1, isPlaying: false))
        policy.reset()
        check("policyResetSends", policy.shouldUpdate(trackKey: "c|d", lineIndex: 1, isPlaying: false))
        var seeded = ActivityUpdatePolicy()
        seeded.seed(trackKey: "a|b", lineIndex: 0, isPlaying: true)
        check("policySeedSuppresses", !seeded.shouldUpdate(trackKey: "a|b", lineIndex: 0, isPlaying: true))

        // MARK: ActivityUpdateThrottle (ported from DriveVerse, tested here)
        let base = Date(timeIntervalSince1970: 0)
        var throttle = ActivityUpdateThrottle(minInterval: 1.5)
        checkEqual("throttleFirst", throttle.decide(critical: false, now: base), .sendNow)
        checkEqual(
            "throttleCoalesces",
            throttle.decide(critical: false, now: base.addingTimeInterval(0.5)),
            .coalesce(fireIn: 1.0)
        )
        checkEqual("throttleCriticalAlwaysSends", throttle.decide(critical: true, now: base.addingTimeInterval(0.6)), .sendNow)
        throttle.noteSent(now: base.addingTimeInterval(0.9))
        // TimeInterval subtraction carries float error, so compare with a
        // tolerance instead of exact equality.
        if case .coalesce(let fireIn) = throttle.decide(critical: false, now: base.addingTimeInterval(1.0)) {
            check("throttleNoteSentArms", abs(fireIn - 1.4) < 0.001)
        } else {
            check("throttleNoteSentArms", false)
        }
        checkEqual("throttleIntervalElapsed", throttle.decide(critical: false, now: base.addingTimeInterval(2.5)), .sendNow)

        // MARK: YouTube Music InnerTube fallback & concurrent race
        do {
            MockURLProtocol.reset()
            func makeFallback(cacheDir: URL) -> FallbackLyricsProvider {
                FallbackLyricsProvider(
                    session: MockURLProtocol.makeSession(),
                    lrclib: LRCLIBLyricsProvider(
                        session: MockURLProtocol.makeSession(),
                        cache: LyricsDiskCache(directory: cacheDir)
                    ),
                    ytm: YouTubeMusicLyricsProvider(
                        session: MockURLProtocol.makeSession()
                    )
                )
            }
            func cacheDir(_ name: String) -> URL {
                FileManager.default.temporaryDirectory
                    .appendingPathComponent("ytm-\(name)-\(UUID().uuidString)")
            }
            let sig = TrackSignature(title: "Buyer's Remorse", artist: "Daniel Caesar",
                                     durationMs: 152_000)

            let mismatchSearchJSON = Data("""
            {"contents":{"tabbedSearchResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[{"musicShelfRenderer":{"contents":[{"musicResponsiveListItemRenderer":{"overlay":{"musicItemThumbnailOverlayRenderer":{"content":{"musicPlayButtonRenderer":{"playNavigationEndpoint":{"watchEndpoint":{"videoId":"vidMismatch"}}}}}},"flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Different Song"}]}}},{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Other Artist"},{"text":" • "},{"text":"3:34"}]}}}]}}]}}]}}}}]}}}
            """.utf8)

            let matchSearchJSON = Data("""
            {"contents":{"tabbedSearchResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[{"musicShelfRenderer":{"contents":[{"musicResponsiveListItemRenderer":{"overlay":{"musicItemThumbnailOverlayRenderer":{"content":{"musicPlayButtonRenderer":{"playNavigationEndpoint":{"watchEndpoint":{"videoId":"vid123"}}}}}},"flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Buyer's Remorse"}]}}},{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Daniel Caesar"},{"text":" • "},{"text":"2:32"}]}}}]}}]}}]}}}}]}}}
            """.utf8)

            let nextJSON = Data("""
            {"contents":{"singleColumnMusicWatchNextResultsRenderer":{"tabbedRenderer":{"watchNextTabbedResultsRenderer":{"tabs":[{"tabRenderer":{"title":"Lyrics","endpoint":{"browseEndpoint":{"browseId":"MPLY123"}}}}]}}}}}
            """.utf8)

            let browseJSON = Data("""
            {"contents":{"elementRenderer":{"newElement":{"type":{"componentType":{"model":{"timedLyricsModel":{"lyricsData":{"sourceMessage":"Source: LyricFind","timedLyricsData":[{"lyricLine":"I guess I got what I prayed for","cueRange":{"startTimeMilliseconds":"168","endTimeMilliseconds":"4683"}},{"lyricLine":"Now you're in my bed","cueRange":{"startTimeMilliseconds":"4683","endTimeMilliseconds":"8000"}}]}}}}}}}}}
            """.utf8)

            // Mismatch candidate is rejected
            MockURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("search") {
                    return (MockURLProtocol.httpResponse(200), mismatchSearchJSON)
                }
                return (MockURLProtocol.httpResponse(404), Data("null".utf8))
            }
            check("ytmRejectsMismatch",
                  awaitLyrics { try await makeFallback(cacheDir: cacheDir("a")).lyrics(for: sig) }.value == nil)

            // Matching candidate is resolved with timed lines
            MockURLProtocol.reset()
            MockURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("search") {
                    return (MockURLProtocol.httpResponse(200), matchSearchJSON)
                }
                if path.contains("next") {
                    return (MockURLProtocol.httpResponse(200), nextJSON)
                }
                if path.contains("browse") {
                    return (MockURLProtocol.httpResponse(200), browseJSON)
                }
                return (MockURLProtocol.httpResponse(404), Data("null".utf8))
            }
            let matched = awaitLyrics { try await makeFallback(cacheDir: cacheDir("b")).lyrics(for: sig) }
            check("ytmAcceptsMatch", matched.value?.lines.map(\.text)
                == ["I guess I got what I prayed for", "Now you're in my bed"])
            check("ytmStartMsExact", matched.value?.lines.first?.startMs == 168)

            // Race test: LRCLIB succeeds first
            MockURLProtocol.reset()
            MockURLProtocol.handler = { request in
                let host = request.url?.host ?? ""
                if host.contains("lrclib") {
                    return (MockURLProtocol.httpResponse(200), MockURLProtocol.trackJSON(id: 99, synced: "[00:01.00]from lrclib"))
                }
                return (MockURLProtocol.httpResponse(404), Data("null".utf8))
            }
            let demo = TrackSignature(title: "Demo Song", artist: "Demo Artist", durationMs: 210_000)
            let raceFast = awaitLyrics { try await makeFallback(cacheDir: cacheDir("c")).lyrics(for: demo) }
            check("raceLRCLIBWinsFast", raceFast.value?.lines.map(\.text) == ["from lrclib"])
            check("rejectUnrelatedExactResponse", awaitLyrics { try await makeFallback(cacheDir: cacheDir("wrong")).lyrics(for: sig) }.value == nil)

            MockURLProtocol.reset()
            MockURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
            let offlineFallback = awaitLyrics { try await makeFallback(cacheDir: cacheDir("offline")).lyrics(for: sig) }
            check("fallbackPropagatesNetworkFailure", offlineFallback.error != nil)

            // Race test: LRCLIB 404, YTM rescues
            MockURLProtocol.reset()
            MockURLProtocol.handler = { request in
                let host = request.url?.host ?? ""
                let path = request.url?.path ?? ""
                if host.contains("lrclib") {
                    return (MockURLProtocol.httpResponse(404), Data("{\"error\":\"not found\"}".utf8))
                }
                if path.contains("search") { return (MockURLProtocol.httpResponse(200), matchSearchJSON) }
                if path.contains("next") { return (MockURLProtocol.httpResponse(200), nextJSON) }
                if path.contains("browse") { return (MockURLProtocol.httpResponse(200), browseJSON) }
                return (MockURLProtocol.httpResponse(404), Data("null".utf8))
            }
            let raceRescue = awaitLyrics { try await makeFallback(cacheDir: cacheDir("d")).lyrics(for: sig) }
            check("raceYTMRescuesLRCLIB404", raceRescue.value?.lines.first?.text == "I guess I got what I prayed for")
        }

        // MARK: LRCLIB lyrics provider (mocked network — no real requests)
        do {
            MockURLProtocol.reset()
            let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
            var clock = fixedNow

            func makeProvider(cacheDir: URL) -> LRCLIBLyricsProvider {
                LRCLIBLyricsProvider(
                    session: MockURLProtocol.makeSession(),
                    cache: LyricsDiskCache(directory: cacheDir),
                    userAgent: "Caraoke/0.1 (test suite)",
                    now: { clock }
                )
            }
            let sig = TrackSignature(title: "Demo Song", artist: "Demo Artist",
                                     album: "Demo Album", durationMs: 210_000)
            let syncedJSON = MockURLProtocol.trackJSON(id: 1, synced: "[00:01.00]hello\n[00:05.00]world")

            // /api/get 200 (line-only) → probes /api/search once for word-sync upgrade, falls back cleanly
            var seenUA: String?
            var seenPaths: [String] = []
            var getQuery: [String: String]?
            MockURLProtocol.handler = { request in
                seenUA = request.value(forHTTPHeaderField: "User-Agent")
                let path = request.url?.path ?? ""
                seenPaths.append(path)
                if path == "/api/get" {
                    getQuery = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
                        .map { items in Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a }) }
                    return (MockURLProtocol.httpResponse(200), syncedJSON)
                }
                return (MockURLProtocol.httpResponse(200), Data("[]".utf8))
            }
            let providerA = makeProvider(cacheDir: FileManager.default.temporaryDirectory
                .appendingPathComponent("lrclib-a-\(UUID().uuidString)"))
            let r1 = awaitLyrics { try await providerA.lyrics(for: sig) }
            check("lrclibGetNoThrow", r1.error == nil)
            check("lrclibGetLines", r1.value?.lines.map(\.text) == ["hello", "world"])
            check("lrclibGetStart", r1.value?.lines.first?.startMs == 1000)
            check("lrclibGetUA", seenUA?.contains("Caraoke") == true)
            check("lrclibGetPath", seenPaths == ["/api/get", "/api/search"])
            check("lrclibGetQuery", getQuery?["track_name"] == "Demo Song"
                && getQuery?["artist_name"] == "Demo Artist"
                && getQuery?["duration"] == "210"
                && getQuery?["album_name"] == "Demo Album")

            // fresh cache hit → zero additional network
            let countBeforeCacheHit = MockURLProtocol.requestCount
            _ = awaitLyrics { try await providerA.lyrics(for: sig) }
            check("lrclibFreshCacheSkipsNetwork", MockURLProtocol.requestCount == countBeforeCacheHit)

            // /api/get with hasWordSync YAML → single request (no /api/search probe)
            MockURLProtocol.reset()
            let sampleYAML = """
            version: "1.0"
            metadata:
              instrumental: false
            lines:
              - start_ms: 1000
                end_ms: 2500
                text: "Hello brave new world today"
                words:
                  - text: "Hello "
                    start_ms: 1000
                    end_ms: 1300
                  - text: "brave "
                    start_ms: 1300
                    end_ms: 1600
                  - text: "new "
                    start_ms: 1600
                    end_ms: 1900
                  - text: "world "
                    start_ms: 1900
                    end_ms: 2200
                  - text: "today"
                    start_ms: 2200
                    end_ms: 2500
            """
            let wordSyncedJSON = MockURLProtocol.trackJSON(
                id: 10, synced: "[00:01.00]Hello brave new world today",
                hasWordSync: true, lyricsfile: sampleYAML
            )
            MockURLProtocol.handler = { _ in (MockURLProtocol.httpResponse(200), wordSyncedJSON) }
            let providerWord = makeProvider(cacheDir: FileManager.default.temporaryDirectory
                .appendingPathComponent("lrclib-word-\(UUID().uuidString)"))
            let rWord = awaitLyrics { try await providerWord.lyrics(for: sig) }
            check("lrclibWordSyncSingleRequest", rWord.value?.hasWordTiming == true && MockURLProtocol.requestCount == 1)
            check("lrclibWordSyncEndMs", rWord.value?.lines.first?.endMs == 2500)
            MockURLProtocol.reset()
            let flaky = makeProvider(cacheDir: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            MockURLProtocol.handler = { request in
                if request.url?.path == "/api/get" { return (MockURLProtocol.httpResponse(200), syncedJSON) }
                throw URLError(.timedOut)
            }
            check("partialSearchKeepsLines", awaitLyrics { try await flaky.lyrics(for: sig) }.value?.lines.count == 2)
            MockURLProtocol.handler = { _ in (MockURLProtocol.httpResponse(200), wordSyncedJSON) }
            check("failedUpgradeDoesNotPoisonCache", awaitLyrics { try await flaky.lyrics(for: sig) }.value?.hasWordTiming == true)

            // /api/get line-only + /api/search hasWordSync YAML → upgrades to word timing!
            MockURLProtocol.reset()
            let wordSyncedArray = Data("[" .utf8) + wordSyncedJSON + Data("]".utf8)
            MockURLProtocol.handler = { request in
                if request.url?.path == "/api/get" {
                    return (MockURLProtocol.httpResponse(200), syncedJSON)
                }
                return (MockURLProtocol.httpResponse(200), wordSyncedArray)
            }
            let providerUpgrade = makeProvider(cacheDir: FileManager.default.temporaryDirectory
                .appendingPathComponent("lrclib-upgrade-\(UUID().uuidString)"))
            let rUpgrade = awaitLyrics { try await providerUpgrade.lyrics(for: sig) }
            check("lrclibSearchUpgradesWordSync", rUpgrade.value?.hasWordTiming == true
                && rUpgrade.value?.compactDisplayLines.map(\.text) == ["Hello brave new world", "today"])

            // /api/get 404 → /api/search fallback → best synced within ±3 s
            MockURLProtocol.reset()
            let searchJSON = Data("""
            [{"id":2,"trackName":"Demo Song (Live)","artistName":"Demo Artist","albumName":null,"duration":180,"instrumental":false,"plainLyrics":"x","syncedLyrics":"[00:01.00]live"},
             {"id":3,"trackName":"Demo Song","artistName":"Demo Artist","albumName":null,"duration":211,"instrumental":false,"plainLyrics":null,"syncedLyrics":"[00:02.00]studio"}]
            """.utf8)
            MockURLProtocol.handler = { request in
                let isGet = request.url?.path == "/api/get"
                return (MockURLProtocol.httpResponse(isGet ? 404 : 200),
                        isGet ? Data("null".utf8) : searchJSON)
            }
            let providerB = makeProvider(cacheDir: FileManager.default.temporaryDirectory
                .appendingPathComponent("lrclib-b-\(UUID().uuidString)"))
            let r2 = awaitLyrics { try await providerB.lyrics(for: sig) }
            check("lrclibSearchFallback", r2.value?.lines.map(\.text) == ["studio"])
            check("lrclibSearchFallbackStart", r2.value?.lines.first?.startMs == 2000)
            // exact-with-album 404 → exact-without-album 404 → search 200
            check("lrclibSearchFallbackRequests", MockURLProtocol.requestCount == 3)

            // Exact matches without synchronized lyrics must not mask a valid search result.
            MockURLProtocol.reset()
            MockURLProtocol.handler = { request in
                let body = request.url?.path == "/api/get"
                    ? MockURLProtocol.trackJSON(id: 4, synced: nil)
                    : searchJSON
                return (MockURLProtocol.httpResponse(200), body)
            }
            let providerUnsynced = makeProvider(cacheDir: FileManager.default.temporaryDirectory
                .appendingPathComponent("lrclib-unsynced-\(UUID().uuidString)"))
            let rescued = awaitLyrics { try await providerUnsynced.lyrics(for: sig) }
            check("lrclibUnsyncedExactFallsBackToSearch", rescued.value?.lines.first?.text == "studio")

            // nothing at either endpoint → nil, no throw
            MockURLProtocol.reset()
            MockURLProtocol.handler = { _ in (MockURLProtocol.httpResponse(404), Data("null".utf8)) }
            let providerC = makeProvider(cacheDir: FileManager.default.temporaryDirectory
                .appendingPathComponent("lrclib-c-\(UUID().uuidString)"))
            let r3 = awaitLyrics { try await providerC.lyrics(for: sig) }
            check("lrclibNotFoundNil", r3.value == nil && r3.error == nil)

            // plain-only and instrumental are "no synced lyrics" → nil
            MockURLProtocol.reset()
            MockURLProtocol.handler = { _ in
                (MockURLProtocol.httpResponse(200), MockURLProtocol.trackJSON(id: 4, synced: nil))
            }
            let providerD = makeProvider(cacheDir: FileManager.default.temporaryDirectory
                .appendingPathComponent("lrclib-d-\(UUID().uuidString)"))
            let r4 = awaitLyrics { try await providerD.lyrics(for: sig) }
            check("lrclibPlainOnlyNil", r4.value == nil && r4.error == nil)

            MockURLProtocol.handler = { _ in
                (MockURLProtocol.httpResponse(200), MockURLProtocol.trackJSON(id: 5, synced: nil, instrumental: true))
            }
            let r5 = awaitLyrics { try await providerD.lyrics(for: sig) }
            check("lrclibInstrumentalNil", r5.value == nil && r5.error == nil)

            // 429 → rateLimited honoring Retry-After; backoff short-circuits network
            MockURLProtocol.reset()
            MockURLProtocol.handler = { _ in
                (MockURLProtocol.httpResponse(429, headers: ["Retry-After": "60"]), Data("null".utf8))
            }
            let providerE = makeProvider(cacheDir: FileManager.default.temporaryDirectory
                .appendingPathComponent("lrclib-e-\(UUID().uuidString)"))
            let r6 = awaitResult { try await providerE.lyrics(for: sig) }
            if case LyricsError.rateLimited(let until)? = r6.error {
                check("lrclib429HonorsRetryAfter", until.timeIntervalSince(fixedNow) == 60)
            } else {
                check("lrclib429HonorsRetryAfter", false)
            }
            check("lrclib429OneRequest", MockURLProtocol.requestCount == 1)
            clock = fixedNow.addingTimeInterval(1)
            let r7 = awaitResult { try await providerE.lyrics(for: sig) }
            check("lrclibBackoffShortCircuits", r7.error != nil && MockURLProtocol.requestCount == 1)

            // stale cache + 429 → stale served instead of blanking the ride
            MockURLProtocol.reset()
            let dirF = FileManager.default.temporaryDirectory
                .appendingPathComponent("lrclib-f-\(UUID().uuidString)")
            let cacheF = LyricsDiskCache(directory: dirF)
            cacheF.store(syncedJSON, for: "lrclib|" + sig.cacheKey,
                         at: fixedNow.addingTimeInterval(-31 * 24 * 3600))
            MockURLProtocol.handler = { _ in
                (MockURLProtocol.httpResponse(429, headers: ["Retry-After": "120"]), Data("null".utf8))
            }
            let providerF = makeProvider(cacheDir: dirF)
            let r8 = awaitLyrics { try await providerF.lyrics(for: sig) }
            check("lrclibStaleOn429", r8.value?.lines.map(\.text) == ["hello", "world"] && r8.error == nil)
            check("lrclibStaleOn429OneRequest", MockURLProtocol.requestCount == 1)
            let r9 = awaitLyrics { try await providerF.lyrics(for: sig) }
            check("lrclibBackoffServesStale", r9.value?.lines.map(\.text) == ["hello", "world"] && MockURLProtocol.requestCount == 1)

            // stale cache + healthy network → refetch replaces
            MockURLProtocol.reset()
            clock = fixedNow.addingTimeInterval(10_000)
            MockURLProtocol.handler = { request in
                if request.url?.path == "/api/get" {
                    return (MockURLProtocol.httpResponse(200), MockURLProtocol.trackJSON(id: 6, synced: "[00:03.00]fresh"))
                }
                return (MockURLProtocol.httpResponse(200), Data("[]".utf8))
            }
            let r10 = awaitLyrics { try await providerF.lyrics(for: sig) }
            check("lrclibStaleRefetches", r10.value?.lines.map(\.text) == ["fresh"] && MockURLProtocol.requestCount == 2)

            // network down + no cache → throws
            MockURLProtocol.reset()
            MockURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
            let providerG = makeProvider(cacheDir: FileManager.default.temporaryDirectory
                .appendingPathComponent("lrclib-g-\(UUID().uuidString)"))
            let r11 = awaitLyrics { try await providerG.lyrics(for: sig) }
            check("lrclibNetworkErrorThrows", r11.value == nil && r11.error != nil)
        }

        // MARK: Spotify PKCE / token client / source parsing (mocked network)
        do {
            // RFC 7636 appendix B test vector
            check("spotifyPKCEVector",
                  SpotifyPKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
                      == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
            let verifier = SpotifyPKCE.randomVerifier()
            check("spotifyVerifierLength", verifier.count == 64)
            let challenge = SpotifyPKCE.challenge(for: verifier)
            check("spotifyChallengeShape", challenge.count == 43
                && !challenge.contains("=") && !challenge.contains("+") && !challenge.contains("/"))

            // token policy
            let token = SpotifyToken(accessToken: "a", refreshToken: "r", expiresAt: Date(timeIntervalSince1970: 1000))
            check("spotifyPolicyNil", SpotifyTokenPolicy.action(for: nil, now: Date(timeIntervalSince1970: 0)) == .reauthorize)
            check("spotifyPolicyUseCurrent", SpotifyTokenPolicy.action(for: token, now: Date(timeIntervalSince1970: 400)) == .useCurrent)
            check("spotifyPolicyRefreshNearExpiry", SpotifyTokenPolicy.action(for: token, now: Date(timeIntervalSince1970: 970)) == .refresh)
            check("spotifyPolicyRefreshExpired", SpotifyTokenPolicy.action(for: token, now: Date(timeIntervalSince1970: 2000)) == .refresh)

            // form body: sorted keys, form-encoding of specials
            let form = String(data: SpotifyTokenClient.formBody(["b": "x y+z", "a": "1"]), encoding: .utf8) ?? ""
            check("spotifyFormBody", form == "a=1&b=x%20y%2Bz")

            // token exchange + refresh against a mocked endpoint
            MockURLProtocol.reset()
            let tokenJSON = Data(#"{"access_token":"at1","refresh_token":"rt1","expires_in":3600}"#.utf8)
            MockURLProtocol.handler = { _ in (MockURLProtocol.httpResponse(200), tokenJSON) }
            let tokenClient = SpotifyTokenClient(session: MockURLProtocol.makeSession())
            let fixedNow = Date(timeIntervalSince1970: 5_000)
            let exchanged = awaitResult {
                try await tokenClient.exchangeCode("code", verifier: "v", clientID: "cid", redirectURI: "caraoke://callback", now: fixedNow)
            }
            check("spotifyExchange", exchanged.value?.accessToken == "at1"
                && exchanged.value?.refreshToken == "rt1"
                && exchanged.value?.expiresAt.timeIntervalSince(fixedNow) == 3600)

            // refresh: keeps the old refresh token when Spotify omits rotation
            MockURLProtocol.handler = { _ in
                (MockURLProtocol.httpResponse(200), Data(#"{"access_token":"at2","expires_in":3600}"#.utf8))
            }
            let refreshed = awaitResult { try await tokenClient.refresh(token, clientID: "cid", now: fixedNow) }
            check("spotifyRefreshRotation", refreshed.value?.accessToken == "at2" && refreshed.value?.refreshToken == "r")

            // Only an explicit invalid_grant response requires reconnecting.
            MockURLProtocol.handler = { _ in
                (MockURLProtocol.httpResponse(400), Data(#"{"error":"invalid_grant"}"#.utf8))
            }
            let rejected = awaitResult { try await tokenClient.refresh(token, clientID: "cid") }
            check("spotifyRefreshRejected", (rejected.error as? SpotifyAuthError) == .refreshRejected)
            for status in [400, 401, 429, 503] {
                MockURLProtocol.handler = { _ in
                    (MockURLProtocol.httpResponse(status), Data(#"{"error":"temporarily_unavailable"}"#.utf8))
                }
                let failure = awaitResult { try await tokenClient.refresh(token, clientID: "cid") }
                check("spotifyRefreshRetainsGrantForHTTP\(status)",
                      (failure.error as? SpotifyAuthError) == .http(status))
            }
            MockURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
            let offline = awaitResult { try await tokenClient.refresh(token, clientID: "cid") }
            check("spotifyRefreshOfflineIsNotRevocation", (offline.error as? URLError)?.code == .notConnectedToInternet)

            // currently-playing parsing
            let playingJSON = Data(#"{"progress_ms":45000,"is_playing":true,"item":{"name":"Song X","duration_ms":200000,"artists":[{"name":"Artist X"}],"album":{"name":"Album X","images":[{"url":"https://i.scdn.co/image/example"}]}}}"#.utf8)
            let state: NowPlayingState?
            if case .track(let track)? = try? SpotifyPlayback.decode(playingJSON, statusCode: 200, capturedAt: fixedNow) {
                state = track
            } else { state = nil }
            check("spotifyParsePlaying", state?.title == "Song X"
                && state?.artist == "Artist X"
                && state?.album == "Album X"
                && state?.artworkURL == "https://i.scdn.co/image/example"
                && state?.positionMs == 45000
                && state?.durationMs == 200000
                && state?.isPlaying == true
                && state?.source == .spotify)
            let emptyItemJSON = Data(#"{"progress_ms":null,"is_playing":false,"item":null}"#.utf8)
            if case .idle? = try? SpotifyPlayback.decode(emptyItemJSON, statusCode: 200, capturedAt: fixedNow) {
                check("spotifyParseNoItem", true)
            } else { check("spotifyParseNoItem", false) }
            if case .idle? = try? SpotifyPlayback.decode(Data(), statusCode: 204, capturedAt: fixedNow) {
                check("spotify204ClearsPlayback", true)
            } else { check("spotify204ClearsPlayback", false) }
            if case .unavailable? = try? SpotifyPlayback.decode(Data(), statusCode: 503, capturedAt: fixedNow) {
                check("spotify503DoesNotClearPlayback", true)
            } else { check("spotify503DoesNotClearPlayback", false) }
        }

        // MARK: Entitlement model + cache lifecycle
        do {
            check("entitleAllPlans", CaraokeProducts.isEntitled(productIDs: CaraokeProducts.all))
            check("entitleLifetimeOnly", CaraokeProducts.isEntitled(productIDs: [CaraokeProducts.lifetime]))
            check("entitleEmpty", !CaraokeProducts.isEntitled(productIDs: []))
            check("entitleUnrelated", !CaraokeProducts.isEntitled(productIDs: ["com.vendor.other"]))


            // cache clearAll
            let caDir = FileManager.default.temporaryDirectory.appendingPathComponent("cache-clear-\(UUID().uuidString)")
            let caCache = LyricsDiskCache(directory: caDir)
            let longKey = String(repeating: "アーティスト／アルバム", count: 30)
            caCache.store(Data("long".utf8), for: longKey, at: Date())
            checkEqual("longMultilingualCacheKey", caCache.retrieve(for: longKey)?.body, Data("long".utf8))
            caCache.store(Data("one".utf8), for: "track-a", at: Date())
            caCache.store(Data("two".utf8), for: "track-b", at: Date())
            check("cacheStoresTwo", caCache.retrieve(for: "track-a") != nil && caCache.retrieve(for: "track-b") != nil)
            caCache.clearAll()
            check("cacheClearsAll", caCache.retrieve(for: "track-a") == nil && caCache.retrieve(for: "track-b") == nil)
        }

        // MARK: SyncEngine + now-playing arbiter (ported from DriveVerse)
        do {
            func nowPlayingState(title: String = "S", posMs: Int, playedAgo: TimeInterval, playing: Bool,
                                 at now: Date, source: MusicSource = .spotify, duration: Int? = 100_000) -> NowPlayingState {
                NowPlayingState(title: title, artist: "A", album: nil, durationMs: duration,
                                positionMs: posMs, isPlaying: playing, source: source,
                                capturedAt: now.addingTimeInterval(-playedAgo))
            }
            let t0 = Date(timeIntervalSince1970: 1_000_000)
            // Durations observed in two real word-timed recordings. Exercise
            // every whole-millisecond phase relative to the playback timer.
            let tickMs = Int((SyncEngine.tickInterval * 1000).rounded())
            let fast = [LRCLine(timeMs: 0, text: "first"), LRCLine(timeMs: 241, text: "second"),
                        LRCLine(timeMs: 467, text: "third")]
            check("fastCuesSurviveAllTickPhases", (0..<tickMs).allSatisfy { offset in
                let seen = stride(from: offset, to: 900, by: tickMs).compactMap { SyncEngine.lineIndex(forPositionMs: $0, in: fast) }
                return Set(seen) == [0, 1, 2]
            })

            // position extrapolation
            let playingAnchor = nowPlayingState(posMs: 10_000, playedAgo: 5, playing: true, at: t0)
            check("syncExtrapolate", SyncEngine.extrapolatedPositionMs(anchor: playingAnchor, at: t0) == 15_000)
            check("syncExtrapolatePaused", SyncEngine.extrapolatedPositionMs(
                anchor: nowPlayingState(posMs: 10_000, playedAgo: 5, playing: false, at: t0), at: t0) == 10_000)
            check("syncExtrapolateClamps", SyncEngine.extrapolatedPositionMs(
                anchor: nowPlayingState(posMs: 99_000, playedAgo: 5, playing: true, at: t0), at: t0) == 100_000)

            // binary-search line index
            let lines = [LRCLine(timeMs: 1000, text: "a"), LRCLine(timeMs: 5000, text: "b"), LRCLine(timeMs: 9000, text: "c")]
            check("syncLineBefore", SyncEngine.lineIndex(forPositionMs: 500, in: lines) == nil)
            check("syncLineExact", SyncEngine.lineIndex(forPositionMs: 5000, in: lines) == 1)
            check("syncLineBetween", SyncEngine.lineIndex(forPositionMs: 7000, in: lines) == 1)
            check("syncLineLast", SyncEngine.lineIndex(forPositionMs: 99_999, in: lines) == 2)
            check("syncLineEmpty", SyncEngine.lineIndex(forPositionMs: 0, in: []) == nil)

            // position building
            let pos = SyncEngine.position(atMs: 7000, lines: lines, durationMs: 12_000, isPlaying: true)
            check("syncPosCurrent", pos.currentLine == "b" && pos.nextLine == "c")
            check("syncPosPrevious", pos.previousLines == ["a"])
            check("syncPosPreviousFirstLineEmpty",
                  SyncEngine.position(atMs: 1000, lines: lines, durationMs: 12_000, isPlaying: true).previousLines == [])
            check("syncPosPreviousBeforeStartEmpty",
                  SyncEngine.position(atMs: 0, lines: lines, durationMs: 12_000, isPlaying: true).previousLines == [])
            check("syncPosLineProgress", abs(pos.lineProgress - 0.5) < 0.001)
            check("syncPosTrackProgress", abs(pos.trackProgress - 7000.0 / 12000.0) < 0.001)

            // engine apply semantics: jitter kept, seek snaps, track snaps, pause freezes
            var clock = t0
            let engine = SyncEngine(now: { clock })
            var positions: [LyricsPosition?] = []
            let cancellable = engine.positionSubject.sink { positions.append($0) }
            engine.setLyrics(lines)
            engine.apply(playingAnchor)
            clock = t0
            engine.tick()
            check("syncEngineTickLine", positions.last??.currentLine == "c")

            let jitter = nowPlayingState(posMs: 15_100, playedAgo: 0, playing: true, at: t0)
            engine.apply(jitter)
            check("syncEngineJitterKeptAnchor", engine.anchor?.positionMs == 10_000)

            let drift = nowPlayingState(posMs: 15_700, playedAgo: 0, playing: true, at: t0)
            engine.apply(drift)
            check("syncEngineDriftSlewed", engine.anchor?.positionMs == 15_350)

            // The slew's minimum step: 180 ms residual halves to 90 — below
            // the 100 ms floor — so it lands 100 ms closer in one report
            // instead of parking inside the jitter band.
            let slowDrift = nowPlayingState(posMs: 15_530, playedAgo: 0, playing: true, at: t0)
            engine.apply(slowDrift)
            check("syncEngineSlewHasMinStep", engine.anchor?.positionMs == 15_450)

            let seek = nowPlayingState(posMs: 20_500, playedAgo: 0, playing: true, at: t0)
            engine.apply(seek)
            check("syncEngineSeekSnaps", engine.anchor?.positionMs == 20_500)

            engine.apply(nowPlayingState(title: "T2", posMs: 1_000, playedAgo: 0, playing: true, at: t0))
            check("syncEngineTrackSnaps", engine.anchor?.title == "T2")
            check("syncTrackChangeClearsOldLyrics", positions.last??.currentLine == nil && engine.lines.isEmpty)
            engine.setLyrics(lines)

            engine.apply(nowPlayingState(title: "T2", posMs: 3_000, playedAgo: 0, playing: false, at: t0))
            clock = t0.addingTimeInterval(9)
            engine.tick()
            check("syncEnginePausedFreezes", positions.last??.positionMs == 3_000)
            check("syncEnginePausedLine", positions.last??.currentLine == "a")
            _ = cancellable

            // arbiter
            let applePlaying = nowPlayingState(posMs: 1, playedAgo: 0, playing: true, at: t0, source: .appleMusic)
            let spotifyPlaying = nowPlayingState(title: "Sp", posMs: 2, playedAgo: 0, playing: true, at: t0, source: .spotify)
            check("arbiterAppleWins", NowPlayingArbiter.arbitrate(apple: applePlaying, spotify: spotifyPlaying, pin: .auto)?.title == "S")
            check("arbiterSpotifyWhenAppleIdle", NowPlayingArbiter.arbitrate(apple: nil, spotify: spotifyPlaying, pin: .auto)?.title == "Sp")
            let bothIdle = NowPlayingArbiter.arbitrate(apple: applePlaying.with(isPlaying: false),
                                                       spotify: spotifyPlaying.with(isPlaying: false),
                                                        pin: .auto)
            check("arbiterBothIdle", bothIdle?.title == "S" && bothIdle?.isPlaying == false)
            checkEqual("pausedSpotifyKeepsFocus", NowPlayingArbiter.arbitrate(apple: applePlaying.with(isPlaying: false),
                spotify: spotifyPlaying.with(isPlaying: false), pin: .auto, previousSource: .spotify)?.title, "Sp")
            check("sameTitleDifferentRecording", !applePlaying.isSameTrack(as: nowPlayingState(posMs: 1, playedAgo: 0,
                playing: true, at: t0, source: .appleMusic, duration: 103_000)))
            check("arbiterPinnedSpotify", NowPlayingArbiter.arbitrate(apple: applePlaying, spotify: spotifyPlaying, pin: .spotify)?.title == "Sp")
            check("arbiterPinnedMissing", NowPlayingArbiter.arbitrate(apple: nil, spotify: spotifyPlaying, pin: .appleMusic) == nil)
            check("arbiterNoPlayerClearsTrack", NowPlayingArbiter.arbitrate(apple: nil, spotify: nil, pin: .auto) == nil)
        }

        // MARK: widget timeline (shared payload → WidgetKit entries)
        do {
            let start = Date(timeIntervalSince1970: 1_700_000_000)
            func payload(lines: [SharedLyricLine],
                         playing: Bool = true,
                         status: String = LyricStatus.playing.rawValue,
                         startedSecondsAgo: Double = 6,
                         nextStartMs: Int = 0,
                         nextDurationMs: Int = 0) -> SharedWidgetPayload {
                SharedWidgetPayload(
                    title: "T", artist: "A", currentLine: "ignored",
                    isPlaying: playing, progress: 0,
                    status: status,
                    trackStartEpochMs: Int((start.timeIntervalSince1970 - startedSecondsAgo) * 1000),
                    durationMs: 30_000,
                    lines: lines,
                    source: "spotify",
                    nextStartMs: nextStartMs,
                    nextDurationMs: nextDurationMs
                )
            }
            let lines = [
                SharedLyricLine(timeMs: 0, text: "one"),
                SharedLyricLine(timeMs: 5_000, text: "two", translation: "dua"),
                SharedLyricLine(timeMs: 10_000, text: "three"),
            ]

            let advancing = WidgetTimelineBuilder.entries(for: payload(lines: lines), now: start)
            checkEqual("widgetEntriesFromCurrentLine", advancing.map(\.lineIndex), [1, 2])
            checkEqual("widgetEntryText", advancing.first?.currentLine, "two")
            checkEqual("widgetEntryTranslation", advancing.first?.currentTranslation, "dua")
            checkEqual("widgetEntryNextLine", advancing.first?.nextLine, "three")
            checkEqual("widgetEntryPrevious", advancing.first?.previousLines, ["one"])
            checkEqual("widgetEntryFirstDateIsNow", advancing.first?.date, start)
            let fractional = payload(lines: [SharedLyricLine(timeMs: 29400, text: "boundary")], startedSecondsAgo: 0)
            checkEqual("widgetBoundaryMatchesEngineClock", WidgetTimelineBuilder.entries(for: fractional, now: start).last?.date,
                       start.addingTimeInterval(29.4))
            let preRoll = WidgetTimelineBuilder.entries(for: payload(lines: lines, startedSecondsAgo: -0.5), now: start)
            checkEqual("widgetDelaysZeroTimeLyric", preRoll.first?.currentLine, "")
            checkEqual("widgetDelayedStart", preRoll.dropFirst().first?.date, start.addingTimeInterval(0.5))
            let held = [SharedLyricLine(timeMs: 0, text: "held note", endMs: 12000)]
            let heldEntries = WidgetTimelineBuilder.entries(for: payload(lines: held, startedSecondsAgo: 11), now: start, includeOutro: true)
            checkEqual("widgetHeldFinalNote", heldEntries.first?.currentLine, "held note")
            let outro = WidgetTimelineBuilder.entries(for: payload(lines: held, startedSecondsAgo: 13), now: start, includeOutro: true)
            checkEqual("widgetNoOutroResurrection", outro.first?.currentLine, "")
            checkEqual("widgetOutroPrevious", outro.first?.previousLines, ["held note"])
            let solo = [SharedLyricLine(timeMs: 0, text: "vocal", endMs: 2000), SharedLyricLine(timeMs: 10000, text: "return")]
            let beforeSolo = WidgetTimelineBuilder.entries(for: payload(lines: solo, startedSecondsAgo: 1), now: start)
            checkEqual("plannedInstrumentalBreak", beforeSolo.map(\.currentLine), ["vocal", "", "return"])
            let duringSolo = WidgetTimelineBuilder.entries(for: payload(lines: solo, startedSecondsAgo: 5), now: start)
            checkEqual("noVocalResurrection", duringSolo.map(\.currentLine), ["", "return"])
            checkEqual("instrumentalContext", duringSolo.first?.previousLines, ["vocal"])
            var paused = payload(lines: lines, playing: false)
            paused.pausedLyricPositionMs = 6500
            paused.carPlayLines = [SharedLyricLine(timeMs: 5000, text: "first"), SharedLyricLine(timeMs: 6000, text: "second")]
            checkEqual("pausedHomeKeepsFullLine", WidgetTimelineBuilder.entries(for: paused, now: start).first?.currentLine, "two")
            checkEqual("pausedWidgetKeepsPage", WidgetTimelineBuilder.entries(for: paused.forCarPlay(), now: start.addingTimeInterval(10)).first?.currentLine, "second")
            checkEqual("widgetEntrySecondDate",
                       advancing.last?.date,
                       Date(timeIntervalSince1970: start.timeIntervalSince1970 + 4))

            // Paused / loading / no lines → one static entry, nothing to advance.
            checkEqual("widgetPausedSingleEntry",
                       WidgetTimelineBuilder.entries(for: payload(lines: lines, playing: false), now: start).count, 1)
            checkEqual("widgetLoadingSingleEntry",
                       WidgetTimelineBuilder.entries(
                        for: payload(lines: lines, status: LyricStatus.loading.rawValue), now: start).count, 1)
            checkEqual("widgetNoLinesSingleEntry",
                       WidgetTimelineBuilder.entries(for: payload(lines: [], startedSecondsAgo: 1), now: start).count, 1)

            // A missing track start must not extrapolate from epoch 0.
            var noStart = payload(lines: lines)
            noStart.trackStartEpochMs = 0
            checkEqual("widgetNoStartSingleEntry",
                       WidgetTimelineBuilder.entries(for: noStart, now: start).count, 1)
            checkEqual("widgetPositionMs", WidgetTimelineBuilder.positionMs(for: noStart, now: start), 0)

            // A resync in flight leads with the cover pulse (WidgetKit has no
            // animation, so the fade is alternating entries) and then hands
            // back to the lyric timeline.
            var pulsing = payload(lines: lines)
            pulsing.resyncingUntilMs = Int(start.timeIntervalSince1970 * 1000) + 2_000
            let pulse = WidgetTimelineBuilder.entries(for: pulsing, now: start)
            check("widgetPulseAlternates", pulse.count > 3
                && pulse[0].resyncPulse == 1 && pulse[1].resyncPulse < 1
                && pulse[2].resyncPulse == 1)
            check("widgetPulseHandsBack", pulse.last?.resyncPulse == 1
                && pulse.contains { $0.resyncPulse == 1 && $0.currentLine == "two" })
            checkEqual("widgetPulseExpiredIsNormal",
                       WidgetTimelineBuilder.entries(for: payload(lines: lines), now: start).first?.resyncPulse, 1)

            // Long tracks are capped, and the cap still starts at the current line.
            let many = (0..<200).map { SharedLyricLine(timeMs: $0 * 1_000, text: "l\($0)") }
            let capped = WidgetTimelineBuilder.entries(for: payload(lines: many, startedSecondsAgo: 10), now: start)
            checkEqual("widgetCappedCount", capped.count, WidgetTimelineBuilder.maxEntries)
            checkEqual("widgetCappedStart", capped.first?.lineIndex, 10)

            // Build 56 — the chained next song.
            //
            // The app asks Spotify's queue what plays next and appends those
            // lines to the same array past this song's boundary. One timeline
            // then crosses the song change with no reload, no wake and no
            // WidgetKit budget — which is the only way an uninterrupted drive
            // stays in sync without the app being alive.
            let chainedLines = lines + [
                SharedLyricLine(timeMs: 30_000, text: "next-one"),
                SharedLyricLine(timeMs: 34_000, text: "next-two"),
            ]
            let chained = payload(lines: chainedLines, startedSecondsAgo: 28,
                                  nextStartMs: 30_000, nextDurationMs: 20_000)
            checkEqual("widgetChainedSpan", chained.chainedSpanMs, 50_000)
            checkEqual("widgetUnchainedSpan", payload(lines: lines).chainedSpanMs, 30_000)

            let chainedEntries = WidgetTimelineBuilder.entries(for: chained, now: start, includeOutro: true)
            checkEqual("chainedDoesNotHoldFinishedLyric", chainedEntries.first?.currentLine, "")
            checkEqual("chainedLimitIncludesOutro", WidgetTimelineBuilder.entries(for: chained, now: start, limit: 3, includeOutro: true).count, 3)
            let acrossBoundary = chainedEntries.filter { $0.currentLine.hasPrefix("next-") }
            checkEqual("widgetChainedCrossesBoundary", acrossBoundary.count, 2)
            check("widgetChainedMarksNextTrack", acrossBoundary.allSatisfy { $0.isNextTrack })
            check("widgetChainedFirstLineHasNoPreviousSongLyrics", acrossBoundary.first?.previousLines == [])
            check("widgetChainedOutroKeepsNextTrack", chainedEntries.last?.isNextTrack == true)
            check("widgetChainedKeepsCurrentTrackCurrent",
                  chainedEntries.filter { !$0.currentLine.isEmpty && !$0.currentLine.hasPrefix("next-") }
                      .allSatisfy { !$0.isNextTrack })
            // WidgetKit plays entries in date order; a non-monotonic timeline
            // would render the boundary out of order.
            check("widgetChainedDatesAscend",
                  zip(chainedEntries, chainedEntries.dropFirst()).allSatisfy { $0.date <= $1.date })
            // The bar belongs to the song playing, so it restarts at the
            // boundary instead of sitting pinned at 100 %.
            checkEqual("widgetChainedProgressRestarts", acrossBoundary.first?.progress, 0)
            checkEqual("widgetChainedProgressAtBoundaryEnd", acrossBoundary.last?.progress, 0.2)
            let player = WidgetTimelineBuilder.playerEntries(for: chained, now: start)
            check("playerTimelineIgnoresLyricBoundaries", player.count == 2 && player.allSatisfy { $0.currentLine.isEmpty })
            check("playerTimelineChangesTrackAtBoundary", player.last?.isNextTrack == true
                  && player.last?.date == start.addingTimeInterval(2) && player.last?.progress == 0)
            check("playerTimelineReloadsAfterTrackExpires", WidgetTimelineBuilder.playerReloadDate(for: chained, now: start)
                  == start.addingTimeInterval(42))
            var lyricOnlyChange = chained
            lyricOnlyChange.currentLine = "Another line"
            lyricOnlyChange.lines.removeAll()
            check("playerReloadIgnoresLyricsOnly", chained.hasSamePlayerTimeline(as: lyricOnlyChange))
            lyricOnlyChange.artworkData = Data([1])
            check("playerReloadIncludesArtworkChanges", !chained.hasSamePlayerTimeline(as: lyricOnlyChange))
            checkEqual("widgetProgressUnchained",
                       WidgetTimelineBuilder.progressFraction(for: 15_000, payload: payload(lines: lines)), 0.5)

            // The chained cover. Its failure mode is silent — the header
            // switched to the next song while the art stayed on the one that ended.
            var withArt = chained
            withArt.artworkColorHex = "AAAAAA"
            withArt.nextArtworkData = Data([0x02])
            withArt.nextArtworkColorHex = "BBBBBB"
            checkEqual("widgetCoverTailUsesNextArt", withArt.cover(forChainedEntry: true).hex, "BBBBBB")
            checkEqual("widgetCoverHeadUsesCurrentArt", withArt.cover(forChainedEntry: false).hex, "AAAAAA")
            // A missing cover must not reuse the outgoing track's cover.
            withArt.nextArtworkData = nil
            withArt.nextArtworkColorHex = nil
            checkEqual("widgetCoverTailDoesNotReuseCurrent",
                       withArt.cover(forChainedEntry: true).hex, nil)

            // The terminal entry: built while the payload is still valid, dated
            // past the end of everything it covers, so the tile flips itself to
            // the resync affordance with no reload and no budget spend.
            let expiredEntry = chainedEntries.last
            check("widgetExpiredEntryIsLast", expiredEntry?.isExpired == true)
            checkEqual("widgetExpiredEntryDate", expiredEntry?.date,
                       Date(timeIntervalSince1970: start.timeIntervalSince1970 + 42))
            // Dated strictly past the end of the span, never inside it: a tile
            // must not claim to be out of date while the song is still playing.
            let plannedExpiry = WidgetTimelineBuilder.entries(for: payload(lines: lines), now: start, includeOutro: true)
                .first { $0.isExpired }
            checkEqual("widgetExpiredEntrySitsPastSpan", plannedExpiry?.date,
                       Date(timeIntervalSince1970: start.timeIntervalSince1970 + 44))
            // Snapshots are built without the outro, so they never carry it.
            check("widgetSnapshotHasNoExpiredEntry",
                  !WidgetTimelineBuilder.entries(for: payload(lines: lines), now: start)
                      .contains { $0.isExpired })
            // A timeline truncated by the entry cap is refilled long before this
            // date, so claiming "out of date" on it would be a lie.
            check("widgetCappedHasNoExpiredEntry",
                  !WidgetTimelineBuilder.entries(for: payload(lines: many, startedSecondsAgo: 10),
                                                 now: start, includeOutro: true).contains { $0.isExpired })

            // `isExpired` is what gates the provider's self-repair, so it must
            // be false for a song still playing and false for a payload with no
            // clock to reason about.
            check("widgetExpiredGatesSelfFetch",
                  WidgetTimelineBuilder.isExpired(payload: payload(lines: chainedLines, startedSecondsAgo: 90,
                                                                  nextStartMs: 30_000, nextDurationMs: 20_000),
                                                  now: start))
            check("widgetNotExpiredMidSong",
                  !WidgetTimelineBuilder.isExpired(payload: payload(lines: lines), now: start))
            check("widgetNotExpiredAtSongStart",
                  !WidgetTimelineBuilder.isExpired(payload: payload(lines: lines, startedSecondsAgo: 0), now: start))

            // Pre-lyric intro entry: song starts at 0, first lyric at 8000 ms.
            let introLines = [
                SharedLyricLine(timeMs: 8_000, text: "intro-first"),
                SharedLyricLine(timeMs: 14_000, text: "intro-second"),
            ]
            let introPayload = payload(lines: introLines, startedSecondsAgo: 2)
            let introEntries = WidgetTimelineBuilder.entries(for: introPayload, now: start)
            check("widgetIntroEntryEmitted", introEntries.first?.currentLine == "" && introEntries.first?.lineIndex == nil)
            checkEqual("widgetIntroNextLine", introEntries.first?.nextLine, "intro-first")
            checkEqual("widgetIntroUpcoming", introEntries.first?.upcomingLines, ["intro-first", "intro-second"])
            // 2 s into a 30 s song: the bar tracks the intro instead of sitting
            // pinned at zero and jumping when the first lyric lands.
            let introProgress = introEntries.first?.progress ?? 0
            check("widgetIntroProgressTracksIntro", introProgress > 0.05 && introProgress < 0.09)

            // Chained next track with intro before first lyric
            let chainedWithIntroLines = lines + [
                SharedLyricLine(timeMs: 35_000, text: "next-delayed"),
            ]
            let chainedWithIntro = payload(lines: chainedWithIntroLines, startedSecondsAgo: 28,
                                           nextStartMs: 30_000, nextDurationMs: 20_000)
            let chainedIntroEntries = WidgetTimelineBuilder.entries(for: chainedWithIntro, now: start, includeOutro: true)
            let nextIntro = chainedIntroEntries.first { $0.isNextTrack && $0.currentLine.isEmpty }
            check("widgetChainedNextIntroEmitted", nextIntro != nil)
            checkEqual("widgetChainedNextIntroDate", nextIntro?.date,
                       Date(timeIntervalSince1970: start.timeIntervalSince1970 + 2))
            let midIntro = WidgetTimelineBuilder.entries(for: chainedWithIntro, now: start.addingTimeInterval(4)).first
            check("widgetRebakeInsideNextIntroHasNoOldLyrics", midIntro?.isNextTrack == true
                  && midIntro?.currentLine.isEmpty == true && midIntro?.nextLine == "next-delayed")
            var noClock = payload(lines: lines)
            noClock.trackStartEpochMs = 0
            check("widgetNotExpiredWithoutStart", !WidgetTimelineBuilder.isExpired(payload: noClock, now: start))
            check("widgetNotExpiredPaused",
                  !WidgetTimelineBuilder.isExpired(payload: payload(lines: lines, playing: false), now: start))

            // The mid-song freeze regression: a span smaller than the lines
            // (a wobbling player-reported duration does this) used to collapse
            // the whole bake to one static entry the moment position passed
            // duration+5s — the tile that shows one picture and never slides.
            // A playing payload with timed lines must always bake one dated
            // entry per remaining line; expiry is `isExpired`'s job.
            let overrun = payload(lines: [
                SharedLyricLine(timeMs: 0, text: "one"),
                SharedLyricLine(timeMs: 20_000, text: "two"),
                SharedLyricLine(timeMs: 40_000, text: "three"),
            ], startedSecondsAgo: 36)
            let midSong = WidgetTimelineBuilder.contentEntries(for: overrun, now: start)
            check("widgetMidSongNeverCollapses", midSong.count > 1)
            check("widgetMidSongEntriesAreDated", midSong.allSatisfy { $0.date >= start })
            check("widgetMidSongShowsRemainingLines", midSong.map(\.currentLine).contains("three"))

            // One bake must carry later lyrics at their actual playback times.
            let bake = WidgetTimelineBuilder.entries(for: overrun, now: start, includeOutro: true)
            checkEqual("widgetBakeAdvancesLyricsWithoutReload",
                       bake.first(where: { $0.currentLine == "three" })?.date,
                       start.addingTimeInterval(4))

            // Relay-free replay, assuming execution and on-time WidgetKit refills.
            // Exercise repeated lyrics, timing fractions, solos and timeline caps.
            let cues = (0..<350).map { i in
                LyricLine(startMs: 6000 * i + 400, text: "one two three four five six", endMs: 6000 * i + 2000)
            }
            let pages = LyricTrack(lines: cues).displayPages(durationMs: 2_100_000)
            var replay = payload(lines: pages.map { SharedLyricLine($0) }, startedSecondsAgo: 0)
            replay.durationMs = 2_100_000
            var clock = start
            let engine = SyncEngine(now: { clock })
            engine.setLyrics(pages.map { LRCLine(timeMs: $0.startMs, text: $0.text, endMs: $0.endMs) })
            engine.apply(NowPlayingState(title: "T", artist: "A", album: nil, durationMs: replay.durationMs,
                                         positionMs: 0, isPlaying: true, source: .spotify, capturedAt: start))
            var timeline = WidgetTimelineBuilder.entries(for: replay, now: start, includeOutro: true)
            var seen = Set<Int>()
            var mismatches = 0
            for ms in stride(from: 0, to: replay.durationMs, by: Int(SyncEngine.tickInterval * 1000)) {
                clock = start.addingTimeInterval(Double(ms) / 1000)
                engine.tick()
                if let end = timeline.last, clock >= end.date && !end.isExpired {
                    timeline = WidgetTimelineBuilder.entries(for: replay, now: clock, includeOutro: true)
                }
                let position = engine.positionSubject.value
                if let i = position?.lineIndex, position?.currentLine != nil { seen.insert(i) }
                if timeline.last(where: { $0.date <= clock })?.currentLine != (position?.currentLine ?? "") { mismatches += 1 }
            }
            checkEqual("replay35MinutesEveryPage", seen.count, pages.count)
            checkEqual("replay35MinutesWidgetAgreement", mismatches, 0)
        }

        // MARK: Lyric layout budget (build 41, revised build 46)
        //
        // Build 40's regression, mechanically: every surface rendered lyrics at
        // its own font size and shrank the text with `minimumScaleFactor` when a
        // line overran, and the large widget asked for ~450 pt of lyrics inside
        // a ~262 pt block, then clipped the overflow. These checks assert the
        // opposite: ONE size per surface, never a per-row size, and a row budget
        // that provably fits.
        //
        // Build 46 added the one deliberate exception: CarPlay's mirrored tile
        // renders at `LyricType.carPlayLyric` (12 pt) because the dashboard tile
        // is the smallest surface and 18 pt overran it. The rule that survives
        // is the one that matters — no row inside a surface may have its own
        // size, and nothing scales at render time.
        do {
            // One type scale PER SURFACE. This is the "text consistency"
            // requirement, expressed as a number.
            for surface in LyricSurface.allCases {
                let sizes = Set(surface.budgets.map(\.font))
                check("layoutSingleFont_\(surface.rawValue)",
                      sizes == [surface.lyricFont])
            }
            // Build 54 raised the 4x4 widget only — the shared scale is 18.
            checkEqual("layoutFontIs18", LyricType.lyric, 18)
            checkEqual("layoutWidgetLargeFontIs20", LyricType.widgetLargeLyric, 20)

            // There are exactly three exceptions to the shared size, and they pull
            // in opposite directions: the two CarPlay surfaces use their own sizes
            // (13 for the mirrored activity, 15 for the Lyrics tile, which spends
            // its whole box on lyrics) and the 4x4 widget rises to 20. Every other
            // surface renders the shared 18.
            //
            // Per-surface sizing is the INTENT. What would be a regression is two
            // sizes visible inside one surface at one instant — which is what
            // `layoutSingleFont_*` above and the `budget.font` plumbing exist to
            // prevent.
            checkEqual("layoutCarPlayFontIs13", LyricType.carPlayLyric, 13)
            checkEqual("layoutCarPlaySurfaceFont",
                       LyricSurface.carPlaySmall.lyricFont, LyricType.carPlayLyric)
            checkEqual("layoutCarPlayTileFontIs15", LyricType.carPlayLyricTile, 15)
            checkEqual("layoutCarPlayTileSurfaceFont",
                       LyricSurface.carPlayLyrics.lyricFont, LyricType.carPlayLyricTile)
            checkEqual("layoutWidgetLargeSurfaceFont",
                       LyricSurface.widgetLarge.lyricFont, LyricType.widgetLargeLyric)
            checkEqual("layoutOnlyThreeSurfacesLeaveScale",
                  LyricSurface.allCases.filter { $0.lyricFont != LyricType.lyric },
                  [.carPlaySmall, .carPlayLyrics, .widgetLarge])

            // The active line carries emphasis, and the dimmed context lines
            // carry none. Build 53 records the direction this replaces: the
            // active line was `.regular` (build 50), and `.medium` for one
            // revision before the user chose bold on the strength of the
            // rendered comparison in design/font-comparison.html.
            check("layoutHeroIsBold", LyricType.lyricHeroWeight == .bold)

            // On the lyric surfaces the neighbours are the SAME weight as the
            // hero, not lighter — their hierarchy is opacity alone (`nextText`
            // at 0.36–0.82, `previousLines` fading 0.70 → 0.38). The assertion
            // that matters is therefore that the neighbour never outweighs the
            // hero, which would invert the hierarchy the fade is drawing.
            check("layoutNeighboursNeverOutweighHero",
                  LyricType.rank(LyricType.lyricNeighborWeight)
                      <= LyricType.rank(LyricType.lyricHeroWeight))

            // The lyric face is standard San Francisco, chosen by the user from
            // the rendered comparison in design/font-comparison.html. iOS picks
            // the Text optical size below 20 pt and the Display one above it, so
            // this one value covers both the widget rows and the 28 pt page.
            check("layoutLyricsAreSystemFace", LyricType.lyricDesign == .default)

            // The lyrics page takes the shared hero weight and reads its
            // hierarchy from size plus its non-hero lines dropping to
            // `.regular`. That only works while the hero actually outranks
            // regular — so the shared weight may never be diluted to `.regular`
            // without the page losing its active line.
            check("pageHeroStillOutranksRegular",
                  LyricType.rank(LyricType.lyricHeroWeight)
                      > LyricType.rank(.regular))

            // The budget exists in the first place — a surface must offer at
            // least the active line.
            check("layoutEverySurfaceHasBudget",
                  LyricSurface.allCases.allSatisfy { !$0.budgets.isEmpty })

            // The core assertion: the richest row set a surface offers must fit
            // the space that surface grants, worst case.
            for surface in LyricSurface.allCases {
                guard let richest = surface.budgets.first else { continue }
                check("layoutFits_\(surface.rawValue)",
                      richest.worstCaseHeight <= surface.blockHeight)
            }

            // The block may not outgrow the surface it sits in. `hostHeight` is the
            // host's height where that height is a documented size, and this is the
            // check that would have caught the table it replaces: a `chromeHeight`
            // that was read by nobody and that claimed 119 pt of block plus 53 pt of
            // chrome against a 158 pt CarPlay tile.
            for surface in LyricSurface.allCases {
                guard let host = surface.hostHeight else { continue }
                check("layoutBlockFitsHost_\(surface.rawValue)",
                      surface.blockHeight <= host)
            }

            // The CarPlay Lyrics tile is the whole padded tile: 158 pt of widget
            // minus 8 pt of padding top and bottom. Spelled out because that is
            // where the number comes from — it is NOT the banner's inherited 119,
            // which left a quarter of the car's tile unused.
            checkEqual("layoutCarPlayTileFillsHost",
                       LyricSurface.carPlayLyrics.blockHeight + 16,
                       LyricSurface.carPlayLyrics.hostHeight ?? 0)
            check("layoutCarPlayTileOutgrowsBannerBlock",
                  LyricSurface.carPlayLyrics.blockHeight > LyricSurface.lockBanner.blockHeight)
            // Same three-row shape as the banner, at this tile's own size.
            check("layoutCarPlayTileShowsThreeRows",
                  (LyricSurface.carPlayLyrics.budgets.first?.rowCount ?? 0) >= 3)

            // The 2x4 Home Screen widget is its own layout (`VinylWidgetView`), not
            // a `LyricTileView`, so its tiers need their own arithmetic. Both halves
            // matter: the tiers must sum to the tile exactly (or the transport row is
            // pushed off the bottom), and the lyric tier must hold the worst case (or
            // the clip eats the bottom line — which is exactly what a 135 pt width
            // cap plus a 3-line hero allowance produced).
            checkEqual("mediumTiersExactlyFillTile",
                       MediumWidgetTiers.declaredHeight, MediumWidgetTiers.innerHeight)
            check("mediumLyricWorstCaseFitsTier",
                  MediumWidgetTiers.lyricWorstCaseHeight <= MediumWidgetTiers.lyricHeight)
            checkEqual("mediumTierFonts",
                       [MediumWidgetTiers.heroFont, MediumWidgetTiers.neighborFont], [15, 13])
            check("mediumLyricColumnIsMostOfTheTile",
                  MediumWidgetTiers.lyricColumnFraction > 0.55
                      && MediumWidgetTiers.lyricColumnFraction < 0.70)
            // Two rows each. Three hero rows plus two next rows is 95 pt against an
            // 82 pt tier, so raising either cap has to move this check with it.
            check("mediumAllowancesStayInsideTheTier",
                  MediumWidgetTiers.heroRows == 2 && MediumWidgetTiers.neighborRows == 2)

            // Not just fits — useful. The large widget must beat build 40's two
            // visible lines; the small widget and the Lock Screen must reach
            // three rows.
            check("layoutLargeShowsFourRows",
                  (LyricSurface.widgetLarge.budgets.first?.rowCount ?? 0) >= 4)
            check("layoutSmallShowsThreeRows",
                  (LyricSurface.widgetSmall.budgets.first?.rowCount ?? 0) >= 3)
            check("layoutLockBannerShowsThreeRows",
                  (LyricSurface.lockBanner.budgets.first?.rowCount ?? 0) >= 3)

            // Build 46 — CarPlay. The mirrored dashboard tile keeps the same
            // three-row shape (active line centred, a neighbour above or below)
            // but has to hold its rows at 12 pt, so its hero allowance grows to
            // three rows: the rule is that text which does not fit carries onto
            // the next row instead of being cut.
            check("layoutCarPlayShowsThreeRows",
                  (LyricSurface.carPlaySmall.budgets.first?.rowCount ?? 0) >= 3)
            check("layoutCarPlayHasCentredHero",
                  (LyricSurface.carPlaySmall.budgets.first?.previousShown ?? 0) >= 1)
            check("layoutCarPlayHeroCarriesThreeRows",
                  (LyricSurface.carPlaySmall.budgets.first?.heroRows ?? 0) >= 3)
            // Worst case at 12 pt must clear the box the tile pins itself to,
            // which is what stops the tile clipping the active line.
            check("layoutCarPlayFitsAtCarPlayFont",
                  (LyricSurface.carPlaySmall.budgets.first?.worstCaseHeight ?? .infinity)
                      <= LyricSurface.carPlaySmall.blockHeight)

            // Regression guard. Build 40's large widget asked for 9 rows
            // (1 hero + 2 past + 6 upcoming) with a 3-row hero allowance, inside
            // a box that only fits 12 row-heights and was `.clipped()`. The new
            // budget asks for 7 rows and wraps only into space that exists.
            let large = LyricSurface.widgetLarge.budgets.first
            check("layoutLargeBudgetShrank", (large?.rowCount ?? 99) < 9)

            // A line longer than the tile is wide WRAPS instead of being
            // truncated: every surface must allow the hero at least two rows.
            for surface in LyricSurface.allCases {
                check("layoutHeroWraps_\(surface.rawValue)",
                      (surface.budgets.first?.heroRows ?? 0) >= 2)
            }

            // Degenerate input must not produce negative geometry.
            let single = LyricRowBudget(heroRows: 1, previousShown: 0, upcomingShown: 0)
            checkEqual("layoutZeroRowsHeight", single.height(rows: 0), 0)
            checkEqual("layoutSingleRowHeight", single.height(rows: 1), LyricType.lyric)

            // The ladder must be richest-first, never growing as it descends —
            // `ViewThatFits` relies on the order.
            for surface in LyricSurface.allCases {
                let counts = surface.budgets.map(\.rowCount)
                check("layoutLadderDescends_\(surface.rawValue)", counts == counts.sorted(by: >))
            }
        }

        // MARK: shared widget settings — tolerant decode
        //
        // The widget extension reads these from the keychain. Adding a field
        // without `decodeIfPresent` makes the synthesised initializer throw on
        // any blob written before that field existed, and
        // `SharedWidgetStore.readSettings()` maps a throw to *defaults* — so the
        // failure is not "the new field is missing", it is the user's theme and
        // cover style silently resetting. Guard every added field.
        do {
            let older = "{\"theme\":\"spooky\",\"coverStyle\":\"cd\",\"boldText\":false}"
            if let data = older.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(SharedWidgetSettings.self, from: data) {
                checkEqual("settingsKeepsThemeAcrossAddedField", decoded.theme, "spooky")
                checkEqual("settingsKeepsCoverStyleAcrossAddedField", decoded.coverStyle, "cd")
                checkEqual("settingsKeepsBoldTextAcrossAddedField", decoded.boldText, false)
            } else {
                check("settingsDecodesOlderBlob", false)
            }

            let fresh = SharedWidgetSettings(theme: "midnight", coverStyle: "cd",
                                             boldText: false, debugStamp: false)
            if let data = try? JSONEncoder().encode(fresh),
               let back = try? JSONDecoder().decode(SharedWidgetSettings.self, from: data) {
                checkEqual("settingsRoundTrips", back, fresh)
            } else {
                check("settingsRoundTrips", false)
            }
        }

        // MARK: widget payload expiry — the paused-corpse regression
        //
        // Device logs (2026-10-25): the app died while paused, the payload
        // stayed isPlaying=false forever, isExpired returned false forever, and
        // every CarPlay wake baked one static entry from a 21-hour-old anchor —
        // all three tiles frozen on a line from the previous day. A pause must
        // hold the tile for a red-light pause, not forever.
        do {
            let nowMs = 1_792_940_000_000
            let now = Date(timeIntervalSince1970: Double(nowMs) / 1000)
            func pausedPayload(startMs: Int) -> SharedWidgetPayload {
                SharedWidgetPayload(title: "t", artist: "a", currentLine: "line",
                                    isPlaying: false, progress: 0.4,
                                    status: LyricStatus.paused.rawValue,
                                    trackStartEpochMs: startMs, durationMs: 200_000)
            }
            // Fresh pause — well inside the song and the hold — keeps the tile.
            check("pausedFreshNotExpired",
                  !WidgetTimelineBuilder.isExpired(
                    payload: pausedPayload(startMs: nowMs - 100_000), now: now))
            // A pause that outlived the song by more than pausedHoldMs is dead.
            let hold = WidgetTimelineBuilder.pausedHoldMs
            check("pausedCorpseExpires",
                  WidgetTimelineBuilder.isExpired(
                    payload: pausedPayload(startMs: nowMs - 200_000 - hold - 1_000), now: now))
            // Just inside the hold: still holds (no flap at the boundary).
            check("pausedJustInsideHoldNotExpired",
                  !WidgetTimelineBuilder.isExpired(
                    payload: pausedPayload(startMs: nowMs - 200_000 - hold + 1_000), now: now))
            // Playing payloads keep the old semantics exactly.
            check("playingPastSpanExpires",
                  WidgetTimelineBuilder.isExpired(
                    payload: SharedWidgetPayload(title: "t", artist: "a", currentLine: "line",
                                                 isPlaying: true, progress: 0.4,
                                                 status: LyricStatus.playing.rawValue,
                                                 trackStartEpochMs: nowMs - 300_000,
                                                 durationMs: 200_000),
                    now: now))
            check("playingMidSongNotExpired",
                  !WidgetTimelineBuilder.isExpired(
                    payload: SharedWidgetPayload(title: "t", artist: "a", currentLine: "line",
                                                 isPlaying: true, progress: 0.4,
                                                 status: LyricStatus.playing.rawValue,
                                                 trackStartEpochMs: nowMs - 100_000,
                                                 durationMs: 200_000),
                    now: now))
            // No span known: never expires (guard preserved).
            check("noSpanNeverExpires",
                  !WidgetTimelineBuilder.isExpired(
                    payload: SharedWidgetPayload(title: "t", artist: "a", currentLine: "line",
                                                 isPlaying: false, progress: 0.4,
                                                 status: LyricStatus.paused.rawValue),
                    now: now))
        }

        do {
            let result = awaitResult { () -> Bool in
                actor Fetches {
                    var count = 0
                    func fetch() async -> WidgetRepairOutcome {
                        count += 1
                        try? await Task.sleep(for: .milliseconds(150))
                        return .updated(SharedWidgetPayload(title: "New track", artist: "Artist", currentLine: "Line",
                                                            isPlaying: true, progress: 0, status: LyricStatus.playing.rawValue))
                    }
                }
                let repair = AutomaticWidgetRepair()
                let fetches = Fetches()
                let outcomes = await withTaskGroup(of: WidgetRepairOutcome.self) { group -> [WidgetRepairOutcome] in
                    for _ in 0..<5 { group.addTask { await repair.refresh { await fetches.fetch() } } }
                    var outcomes: [WidgetRepairOutcome] = []
                    for await outcome in group { outcomes.append(outcome) }
                    return outcomes
                }
                let count = await fetches.count
                let now = Date(timeIntervalSince1970: 1_000)
                let failed = await repair.refresh(now: { now }) { .unavailable }
                let early = await repair.refresh(now: { now.addingTimeInterval(4) }) { .idle }
                let retried = await repair.refresh(now: { now.addingTimeInterval(5) }) { .idle }
                guard case .updated(let payload)? = outcomes.first, payload.title == "New track" else { return false }
                return count == 1 && outcomes == Array(repeating: .updated(payload), count: 5)
                    && failed == .unavailable && early == .unavailable && retried == .idle
            }
            check("automaticRepairSharesResultAndRetriesFailure", result.value == true)
        }
        do {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let files = WidgetStateFiles(directory: directory)
            let cover = Data([1, 2, 3])
            let first = SharedWidgetPayload(title: "First", artist: "Artist", currentLine: "Line", isPlaying: true,
                                            progress: 0.2, status: "playing", artworkData: cover, nextArtworkData: cover)
            do {
                try files.write(first)
                let coverDirectory = directory.appendingPathComponent("covers")
                checkEqual("widgetFilesRoundTrip", try files.read(), first)
                checkEqual("widgetFilesDeduplicateCovers", try FileManager.default.contentsOfDirectory(atPath: coverDirectory.path).count, 1)
                let stateJSON = try String(contentsOf: directory.appendingPathComponent("state.json"), encoding: .utf8)
                check("widgetFilesKeepCoverDataOutOfJSON", !stateJSON.contains(cover.base64EncodedString()))
                var next = first
                next.title = "Next"
                try files.write(next)
                checkEqual("widgetFilesRejectStaleRepair", try files.replace(first, with: .spotifyIdle), next)
                checkEqual("widgetFilesReplaceCurrentPayload", try files.replace(next, with: .spotifyIdle), .spotifyIdle)
                checkEqual("widgetFilesRemoveUnreferencedCovers", try FileManager.default.contentsOfDirectory(atPath: coverDirectory.path).count, 0)
                let settings = SharedWidgetSettings(theme: "midnight", boldText: false)
                try files.updateSettings { $0 = settings }
                checkEqual("widgetFilesSettingsRoundTrip", try files.readSettings(), settings)
                try files.write(nil)
                try files.write(nil)
                let cleared = try files.read()
                check("widgetFilesClearPayload", cleared == nil)
            } catch {
                check("widgetFiles: \(error)", false)
            }
        }

        // MARK: display segmentation (provider sentences chunked for tiles)
        //
        // Long provider lines arrive as whole sentences; the renderer wraps
        // them past its row budget and sheds neighbours. Segmentation is
        // display-only: it inserts newlines at whole-word boundaries and
        // changes no timing — the source line keeps its one timestamp.
        do {
            let text = "I guess I got what I prayed for"
            let shown = LyricSegmenter.segmentedDisplayText(for: text)
            check("segmentWordBoundaries", shown.split(separator: "\n").allSatisfy { $0.split(whereSeparator: { $0.isWhitespace }).count <= 5 })
            checkEqual("segmentPreservesSource", shown.replacingOccurrences(of: "\n", with: ""), text)
            let long = LyricSegmenter.segmentedDisplayText(for: "Now you're in my bed forever and ever tonight")
            check("segmentLongChunksBounded", long.split(separator: "\n").allSatisfy { $0.split(whereSeparator: { $0.isWhitespace }).count <= 5 })
            checkEqual("segmentKeepsPunctuation", LyricSegmenter.segmentedDisplayText(for: "Great balls of fire, …"), "Great balls of fire, …")
            checkEqual("segmentKeepsEmoji", LyricSegmenter.segmentedDisplayText(for: "🎶 everywhere 🎶"), "🎶 everywhere 🎶")
            let spaced = "  a  b\tc d e f"
            checkEqual("segmentKeepsWhitespace", LyricSegmenter.segmentedDisplayText(for: spaced).replacingOccurrences(of: "\n", with: ""), spaced)
            checkEqual("segmentResetsAtSourceNewline", LyricSegmenter.segmentedDisplayText(for: "a b c d e\nf g h i j"), "a b c d e\nf g h i j")
            checkEqual("segmentNeverSplitsToken", LyricSegmenter.segmentedDisplayText(for: "supercalifragilisticexpialidocious"), "supercalifragilisticexpialidocious")
        }

        do {
            let yaml = """
            version: '1.0'
            metadata: { title: Demo, artist: Artist }
            lines:
              - text: 'one two three four five six'
                start_ms: 1000
                end_ms: 5000
                words:
                  - { text: 'one ', start_ms: 1000 }
                  - { text: 'two ', start_ms: 1300 }
                  - { text: 'three ', start_ms: 1700 }
                  - { text: 'four ', start_ms: 2100 }
                  - { text: 'five ', start_ms: 3300 }
                  - { text: 'six', start_ms: 4200 }
              - { text: 'next', start_ms: 6000 }
            """
            let track = LyricsFileParser.parse(yaml)
            checkEqual("fullLinesPreserved", track?.lines.map(\.text), ["one two three four five six", "next"])
            checkEqual("wordPhraseText", track?.compactPhrases.map(\.text), ["one two three four", "five six", "next"])
            checkEqual("wordPhraseSourceTimes", track?.compactPhrases.map(\.startMs), [1000, 3300, 6000])
            let tied = yaml.replacingOccurrences(of: "start_ms: 3300", with: "start_ms: 2100")
            let tiedTrack = LyricsFileParser.parse(tied)
            checkEqual("tiedWordsStayTogether", tiedTrack?.compactPhrases.map(\.text), ["one two three", "four five six", "next"])
            checkEqual("tiedWordsKeepSourceClock", tiedTrack?.compactPhrases.map(\.startMs), [1000, 2100, 6000])
            let compactTrack = track.map { LyricTrack(lines: $0.compactPhrases, hasWordTiming: $0.hasWordTiming) }
            checkEqual("wordPhraseBeforeBoundary", compactTrack?.line(at: 3299)?.text, "one two three four")
            checkEqual("wordPhraseAtBoundary", compactTrack?.line(at: 3300)?.text, "five six")
            let broken = yaml.replacingOccurrences(of: "start_ms: 3300", with: "start_ms: 100")
            let overlapping = LyricsFileParser.parse(yaml.replacingOccurrences(of: "end_ms: 5000", with: "end_ms: 6800"))
            check("overlappingVocalsKeepTiming", overlapping?.hasWordTiming == true && overlapping?.compactPhrases[1].endMs == 6000)
            checkEqual("invalidWordTimingKeepsWholeLine", LyricsFileParser.parse(broken)?.lines.first?.text, "one two three four five six")
            let duplicate = yaml.replacingOccurrences(of: "version: '1.0'", with: "version: '1.0'\nversion: '2.0'")
            check("duplicateYAMLKeyRejected", LyricsFileParser.parse(duplicate) == nil)
        }

        // MARK: Enhanced LRC word timing + credit filtering + compactDisplayLines
        do {
            let enhanced = """
            [ti:Demo]
            [00:01.00]Producer: Alex Smith
            [00:02.00]作词：张三
            [00:05.00]<00:05.00>One <00:05.50>two <00:06.00>three <00:06.50>four <00:07.00>five <00:07.50>six
            [00:10.00]Just a regular full lyric line with many words here
            [00:14.00]https://example.com/credits
            """
            let track = LRCParser.parseTrack(enhanced, maxWords: 4)
            check("enhancedLRCTrackParsed", track != nil)
            checkEqual("enhancedLRCCreditsStripped", track?.lines.map(\.text), [
                "One two three four five six",
                "Just a regular full lyric line with many words here",
            ])
            check("enhancedLRCHasWordTiming", track?.hasWordTiming == true)
            let widgetPages = track.map { $0.widgetLines(from: $0.displayPages(durationMs: 30000)) } ?? []
            checkEqual("widgetUsesRealPhrases", Array(widgetPages.prefix(2)), Array(track!.compactPhrases.prefix(2)))
            var payload = SharedWidgetPayload(title: "Demo", artist: "Artist", currentLine: "", isPlaying: true,
                                              progress: 0, status: "playing", trackStartEpochMs: 100000, durationMs: 30000,
                                              lines: track?.lines.map { SharedLyricLine(timeMs: $0.startMs, text: $0.text) } ?? [])
            payload.carPlayLines = widgetPages.map { SharedLyricLine($0) }
            let atPhrase = Date(timeIntervalSince1970: 107)
            checkEqual("carPlayAtRealPhrase", WidgetTimelineBuilder.entries(for: payload.forCarPlay(), now: atPhrase).first?.currentLine, "five six")
            checkEqual("homeStillShowsFullLine", WidgetTimelineBuilder.entries(for: payload, now: atPhrase).first?.currentLine, "One two three four five six")
            let repeatLine = LRCParser.parseTrack("[00:01][00:10]<00:01>One <00:02>two", maxWords: 1)
            checkEqual("repeatedInlineTimestamps", repeatLine?.compactDisplayLines.map(\.startMs), [1000, 2000, 10000, 11000])
            let partial = LRCParser.parseTrack("[00:01]Never <00:02>drop <00:03>this")
            checkEqual("partialTimingKeepsPrefix", partial?.compactDisplayLines.first?.text, "Never drop this")
            let dense = LyricTrack(lines: [LyricLine(startMs: 0, text: "full")],
                                   compactPhrases: (0..<100).map { LyricLine(startMs: $0 * 500, text: "part") }, hasWordTiming: true)
            checkEqual("widgetPreservesCoverage", dense.widgetLines(from: dense.compactPhrases), dense.lines)
            let verses = (0..<40).map { LyricLine(startMs: $0 * 2000, text: "verse \($0)") }
            let phrases = (0..<80).map { LyricLine(startMs: $0 * 1000, text: "word \($0)") }
            let mixed = LyricTrack(lines: verses, compactPhrases: phrases, hasWordTiming: true).widgetLines(from: phrases)
            checkEqual("denseUsesSpareEntries", mixed.count, 76)
            check("denseCoversEveryVerse", Set(verses.map(\.startMs)).isSubset(of: Set(mixed.map(\.startMs))))
            checkEqual("enhancedLRCCompactPhrases", track?.compactDisplayLines.map(\.text), [
                "One two three four",
                "five six",
                "Just a regular full lyric line with many words here",
            ])
            checkEqual("enhancedLRCCompactTimestamps", track?.compactDisplayLines.map(\.startMs), [
                5000, 7000, 10000,
            ])
            // Standard line-timed track preserves full lines without fake linear chunking
            let standard = """
            [00:01.00]Written by: Someone
            [00:04.00]We were driving down the midnight highway together
            [00:10.00]Short line
            """
            let stdTrack = LRCParser.parseTrack(standard, maxWords: 4)
            check("standardLRCHasNoWordTiming", stdTrack?.hasWordTiming == false)
            checkEqual("standardLRCFullPreserved", stdTrack?.lines.map(\.text), [
                "We were driving down the midnight highway together",
                "Short line",
            ])
            checkEqual("standardLRCCompactNotFakeSplit", stdTrack?.compactDisplayLines, stdTrack?.lines)
            let pages = stdTrack!.displayPages(durationMs: 15_000)
            check("compactPagesKeepLineBoundaries", pages.first?.startMs == 4000 && pages.last?.startMs == 10000 && pages.count > 2)
            checkEqual("compactPagesKeepWords", pages.dropLast().map(\.text).joined(separator: " "), stdTrack?.lines.first?.text)
            for sample in ["明天会更好我们一起去海边看星星", String(repeating: "👨‍👩‍👧‍👦", count: 18), String(repeating: "W", count: 46)] {
                let parts = LyricSegmenter.segmentTimedLines([LyricLine(startMs: 10, text: sample, endMs: 3500)])
                check("compactGraphemes", parts.count > 1 && parts.map(\.text).joined() == sample && parts.allSatisfy { LyricSegmenter.fitsRow($0.text) })
            }
            let tight = [LyricLine(startMs: 0, text: "a b c d e f"), LyricLine(startMs: 20, text: "next")]
            checkEqual("noSyntheticBoundaryPastNextCue", LyricSegmenter.segmentTimedLines(tight), tight)

            // Enhanced LRC syllable-timed tags merge syllables cleanly without inserting stray spaces
            let syllableLRC = "[00:01.00]<00:01.00>hel<00:01.20>lo <00:01.50>wor<00:01.70>ld <00:02.00>I <00:02.20>'m <00:02.40>here<00:02.60>!"
            let sylTrack = LRCParser.parseTrack(syllableLRC, maxWords: 4)
            check("syllableLRCHasWordTiming", sylTrack?.hasWordTiming == true)
            checkEqual("syllableLRCNoBrokenSpaces", sylTrack?.compactDisplayLines.map(\.text), ["hello world I'm here!"])
            // Credit filter never empties a track if all lines match credit patterns
            let allCredits = ["Producer: A", "Written by: B"]
            checkEqual("creditFilterNeverEmpties", LRCParser.filterCredits(allCredits, text: { $0 }), allCredits)
            check("creditLineDetectsEnglish", LRCParser.isCreditLine("Mixed by: Engineer"))
            check("creditLineDetectsCJK", LRCParser.isCreditLine("编曲：李四"))
            check("creditLineDetectsURL", LRCParser.isCreditLine("https://lrclib.net"))
            check("creditLineKeepsLyrics", !LRCParser.isCreditLine("I am the producer of my own dreams"))
        }

        // MARK: LiveRefreshSession & WidgetStateFiles refresh.json round-trip
        do {
            let active = LiveRefreshState(sessionToken: 42)
            check("refreshStateActive", active.isActive)
            check("refreshStateInactive", !LiveRefreshState.inactive.isActive)

            checkEqual("refreshFastBoundary", LiveRefreshSchedule.delay(nextBoundary: 0.12, playing: true), 0.12)
            checkEqual("refreshRechecksLongGap", LiveRefreshSchedule.delay(nextBoundary: 15, playing: true), 1)
            checkEqual("refreshIdleWakeDelay", LiveRefreshSchedule.delay(nextBoundary: nil, playing: false), 3)
            let state = WidgetPlaybackState(trackKey: "A", playing: true, status: "playing")
            check("refreshTrackFlip", state != WidgetPlaybackState(trackKey: "B", playing: true, status: "playing"))
            check("refreshPlayFlip", state != WidgetPlaybackState(trackKey: "A", playing: false, status: "playing"))
            check("refreshLyricsReady", state != WidgetPlaybackState(trackKey: "A", playing: true, status: "loading"))
            var delivery = ActivityUpdatePolicy()
            let now = Date()
            delivery.seed(trackKey: "A", lineIndex: 1, isPlaying: true, currentLine: "line")
            check("refreshRestartOnColdLaunch", LiveRefreshSchedule.needsRestart(lastPulse: nil, now: now))
            check("refreshRetainHealthyChain", !LiveRefreshSchedule.needsRestart(lastPulse: now.addingTimeInterval(-3), now: now))
            check("refreshReplaceStalledChain", LiveRefreshSchedule.needsRestart(lastPulse: now.addingTimeInterval(-7), now: now))
            check("retryRejectedActivity", delivery.reconcile(trackKey: "A", currentLine: "old", status: "", isPlaying: true, stale: false, now: now))
            check("retrySameLine", delivery.shouldUpdate(trackKey: "A", lineIndex: 1, isPlaying: true, currentLine: "line"))
            check("noRetryStorm", !delivery.reconcile(trackKey: "A", currentLine: "old", status: "", isPlaying: true, stale: true, now: now))
            check("retryStaleActivity", delivery.reconcile(trackKey: "A", currentLine: "line", status: "", isPlaying: true, stale: true, now: now.addingTimeInterval(4)))
            delivery.seed(trackKey: "A", lineIndex: 1, isPlaying: false, currentLine: "repeat", nextLine: "next", positionMs: 2000)
            check("pausedSeekSameLine", delivery.shouldUpdate(trackKey: "A", lineIndex: 1, isPlaying: false, currentLine: "repeat", nextLine: "next", positionMs: 3000))
            check("retryWrongChorusContext", delivery.reconcile(trackKey: "A", currentLine: "repeat", status: "", isPlaying: false, stale: false, now: now.addingTimeInterval(9), nextLine: "wrong", positionMs: 3000))
            delivery.seed(trackKey: "A", lineIndex: 1, isPlaying: true, currentLine: "", previousLine: "last")
            check("outroClearsPreviousContext", delivery.shouldUpdate(trackKey: "A", lineIndex: 1, isPlaying: true, currentLine: ""))
            check("playingClockDoesNotFlood", !delivery.shouldUpdate(trackKey: "A", lineIndex: 1, isPlaying: true, currentLine: "", positionMs: 5000))

            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: dir) }
            let files = WidgetStateFiles(directory: dir)
            do {
                checkEqual("refreshFileDefaultsInactive", try files.readRefreshState(), .inactive)
                try files.writeRefreshState(active)
                checkEqual("refreshFileRoundTrip", try files.readRefreshState(), active)
                try files.writeRefreshState(.inactive)
                checkEqual("refreshFileCleared", try files.readRefreshState(), .inactive)
            } catch {
                check("refreshFileRoundTrip: \(error)", false)
            }
        }

        // MARK: TrackMatcher multi-artist / diacritic / punctuation matching
        do {
            checkEqual("matcherPrimaryArtistComma", TrackMatcher.primaryArtist("ROSÉ, Bruno Mars"), "ROSÉ")
            checkEqual("matcherNormalizeArtistDiacritic", TrackMatcher.normalizeArtist("ROSÉ, Bruno Mars"), "rose")
            checkEqual("matcherPrimaryArtistMultiID", TrackMatcher.primaryArtist("Feby Putri, Fiersa Besari"), "Feby Putri")
            checkEqual("matcherNormalizeArtistMultiID", TrackMatcher.normalizeArtist("Feby Putri, Fiersa Besari"), "feby putri")
            check("matcherArtistsMatchDiacritic", TrackMatcher.artistsMatch("ROSÉ, Bruno Mars", "ROSE"))
            check("artistSubstringIsNotAMatch", !TrackMatcher.artistsMatch("ABBA", "ABBA Tribute"))
            check("rejectLiveAgainstStudio", !TrackMatcher.titlesMatch("Song (Live)", "Song"))
            check("differentLiveRecordings", !TrackMatcher.titlesMatch("Song (Live at A)", "Song - Live at B"))
            check("differentRemixes", !TrackMatcher.titlesMatch("Song (X Remix)", "Song (Y Remix)"))
            check("remasterVsStudio", !TrackMatcher.titlesMatch("Song - 2022 Remaster", "Song"))
            check("albumCacheIsolation", TrackSignature(title: "Song", artist: "A", album: "Live").cacheKey != TrackSignature(title: "Song", artist: "A", album: "Studio").cacheKey)
            check("separateRemixCache", TrackMatcher.signature(title: "Song - Remix", artist: "A", durationMs: 180000) != TrackMatcher.signature(title: "Song", artist: "A", durationMs: 180000))
            check("matcherArtistsMatchAmpersand", TrackMatcher.artistsMatch("Feby Putri, Fiersa Besari", "Feby Putri & Fiersa Besari"))
            check("matcherTitlesMatchHyphen", TrackMatcher.titlesMatch("Hati-Hati di Jalan", "Hati Hati di Jalan"))
            check("matcherTitlesMatchCurlyQuote", TrackMatcher.titlesMatch("Don’t Look Back", "Don't Look Back"))
        }

        // MARK: KRCParser + KugouLyricsProvider + 3-way FallbackLyricsProvider race
        do {
            let krcSample = """
            [0,2000]<0,500,0>Song <500,500,0>- <1000,1000,0>Artist
            [2000,2000]<0,1000,0>Lyrics <1000,1000,0>by：Test Author
            [5000,3200]<0,600,0>Hello <600,600,0>world <1200,500,0>from <1700,500,0>Kugou <2200,500,0>word <2700,500,0>sync
            [12000,2000]<0,1000,0>Second <1000,1000,0>line
            """
            let krcB64 = MockURLProtocol.encodeKRCBase64(krcSample)
            let parsed = KRCParser.parse(base64Content: krcB64, title: "Song", artist: "Artist")
            check("krcHasWordTiming", parsed?.hasWordTiming == true)
            check("singleKrcTokenIsNotWordSync", KRCParser.parseDecoded("[1000,900]<0,900,0>one two three four five")?.hasWordTiming == false)
            checkEqual("krcStripsIntroAndCredits", parsed?.lines.map(\.text), ["Hello world from Kugou word sync", "Second line"])
            checkEqual("krcLineEndMs", parsed?.lines.first?.endMs, 8200)
            checkEqual("krcCompactPhrases", parsed?.compactDisplayLines.map(\.text), ["Hello world from Kugou", "word sync", "Second line"])
            checkEqual("krcCompactStarts", parsed?.compactDisplayLines.map(\.startMs), [5000, 7200, 12000])
            checkEqual("krcCompactEndMs", parsed?.compactDisplayLines.first?.endMs, 7200)

            // KRC [offset:] + contractions, punctuation, syllables, multi-word tokens, and CJK spacing
            let krcEdge = """
            [offset:500]
            [5000,3000]<0,300,0>I <300,300,0>'m <600,400,0>ber<1000,400,0>sa<1400,400,0>ma <1800,300,0>, <2100,400,0>(<2100,400,0>yeah<2500,200,0>)
            [9000,2000]<0,500,0>in the <500,500,0>night
            """
            let edgeParsed = KRCParser.parseDecoded(krcEdge)
            checkEqual("krcOffsetShiftsLineStart", edgeParsed?.lines.first?.startMs, 4500)
            checkEqual("krcNoBrokenSpacesOrContractions", edgeParsed?.lines.map(\.text), ["I'm bersama, (yeah)", "in the night"])
            checkEqual("krcMultiWordTokenSplit", edgeParsed?.compactDisplayLines.last?.text, "in the night")

            let krcCJK = "[1000,2000]<0,500,0>你<500,500,0>好<1000,500,0>世<1500,500,0>界"
            let cjkParsed = KRCParser.parseDecoded(krcCJK)
            check("krcCJKHasWordTiming", cjkParsed?.hasWordTiming == true)
            checkEqual("krcCJKNoArtificialSpaces", cjkParsed?.lines.first?.text, "你好世界")

            // KugouLyricsProvider mock search (strict ±3s duration match) + download + cache hit
            MockURLProtocol.reset()
            let searchBody = Data("{\"candidates\":[{\"id\":\"88\",\"accesskey\":\"BAD\",\"song\":\"Song\",\"singer\":\"Artist\",\"duration\":0,\"score\":99},{\"id\":\"99\",\"accesskey\":\"ABC\",\"song\":\"Song\",\"singer\":\"Artist\",\"duration\":201500,\"score\":60}]}".utf8)
            let downloadBody = Data("{\"content\":\"\(krcB64)\"}".utf8)
            var downloadedQuery = ""
            MockURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("/search") {
                    return (MockURLProtocol.httpResponse(200), searchBody)
                }
                downloadedQuery = request.url?.query ?? ""
                return (MockURLProtocol.httpResponse(200), downloadBody)
            }
            let kugouCache = LyricsDiskCache(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("kugou-\(UUID().uuidString)"))
            let kugou = KugouLyricsProvider(session: MockURLProtocol.makeSession(), cache: kugouCache)
            let kSig = TrackSignature(title: "Song", artist: "Artist", album: nil, durationMs: 200_000)
            let kr1 = awaitLyrics { try await kugou.lyrics(for: kSig) }
            check("kugouRejectsZeroDurationWhenKnown", downloadedQuery.contains("id=99"))
            check("kugouFetchWordTimed", kr1.value?.hasWordTiming == true && kr1.value?.lines.count == 2)
            check("kugouFetchTwoRequests", MockURLProtocol.requestCount == 2)
            let kr2 = awaitLyrics { try await kugou.lyrics(for: kSig) }
            check("kugouCacheHitSkipsNetwork", kr2.value?.hasWordTiming == true && MockURLProtocol.requestCount == 2)
            MockURLProtocol.reset()
            let candidates = Data(String(decoding: searchBody, as: UTF8.self).replacingOccurrences(of: "\"duration\":0", with: "\"duration\":200000").utf8)
            MockURLProtocol.handler = { request in
                if request.url?.path.contains("search") == true { return (MockURLProtocol.httpResponse(200), candidates) }
                if request.url?.query?.contains("id=88") == true { return (MockURLProtocol.httpResponse(200), Data("{}".utf8)) }
                return (MockURLProtocol.httpResponse(200), downloadBody)
            }
            let alternate = KugouLyricsProvider(session: MockURLProtocol.makeSession(), cache: nil)
            check("kugouSecondCandidateRecoversBadDownload", awaitLyrics { try await alternate.lyrics(for: kSig) }.value?.hasWordTiming == true && MockURLProtocol.requestCount == 3)

            // 3-way FallbackLyricsProvider: Kugou KRC word-timed beats LRCLIB 404 & YTM 404
            MockURLProtocol.reset()
            MockURLProtocol.handler = { request in
                let host = request.url?.host ?? ""
                let path = request.url?.path ?? ""
                if host.contains("kugou") {
                    return (MockURLProtocol.httpResponse(200), path.contains("/search") ? searchBody : downloadBody)
                }
                return (MockURLProtocol.httpResponse(404), Data("null".utf8))
            }
            let raceSession = MockURLProtocol.makeSession()
            let raceLRCLIB = LRCLIBLyricsProvider(session: raceSession, cache: LyricsDiskCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent("race-lrc-\(UUID().uuidString)")))
            let raceKugou = KugouLyricsProvider(session: raceSession, cache: LyricsDiskCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent("race-kugou-\(UUID().uuidString)")))
            let raceYTM = YouTubeMusicLyricsProvider(session: raceSession, cache: LyricsDiskCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent("race-ytm-\(UUID().uuidString)")))
            let fallback = FallbackLyricsProvider(lrclib: raceLRCLIB, kugou: raceKugou, ytm: raceYTM)
            let raceResult = awaitLyrics { try await fallback.lyrics(for: kSig) }
            check("fallbackRacePicksKugouWordTimed", raceResult.value?.hasWordTiming == true && raceResult.value?.lines.first?.text == "Hello world from Kugou word sync")

            struct DelayedProvider: LyricsRepository {
                let result: LyricTrack?
                let delayMs: Int
                func lyrics(for track: TrackSignature) async throws -> LyricTrack? {
                    try await Task.sleep(for: .milliseconds(delayMs))
                    return result
                }
            }
            let first = LRCParser.parseTrack("[00:01]Initial line")
            let slow = FallbackLyricsProvider(lrclib: DelayedProvider(result: first, delayMs: 0),
                                              kugou: DelayedProvider(result: parsed, delayMs: 1900),
                                              ytm: DelayedProvider(result: nil, delayMs: 10))
            var provisional: [LyricTrack] = []
            let upgrade = awaitLyrics { try await slow.lyrics(for: kSig) { provisional.append($0) } }
            check("earlyLineBeforeSlowWordResult", provisional.count == 1 && provisional.first == first)
            check("slowWordTimingReplacesLines", upgrade.value == parsed && upgrade.value?.hasWordTiming == true)
            let exact = LRCParser.parseTrack("[00:01]<00:01>One <00:02>two")
            let race = FallbackLyricsProvider(lrclib: DelayedProvider(result: exact, delayMs: 40),
                                              kugou: DelayedProvider(result: parsed, delayMs: 0),
                                              ytm: DelayedProvider(result: nil, delayMs: 5))
            checkEqual("consistentWordSource", awaitLyrics { try await race.lyrics(for: kSig) }.value, exact)
            let outside = LRCParser.parseTrack("[04:01]<04:01>Wrong <04:02>version")
            let mismatch = FallbackLyricsProvider(lrclib: DelayedProvider(result: outside, delayMs: 20),
                                                  kugou: DelayedProvider(result: parsed, delayMs: 0),
                                                  ytm: DelayedProvider(result: first, delayMs: 5))
            checkEqual("rejectOutOfRangeWordSource", awaitLyrics { try await mismatch.lyrics(for: kSig) }.value, parsed)
            let complete = LRCParser.parseTrack("[00:01]one\n[01:40]two\n[03:04]three")
            let excerpt = FallbackLyricsProvider(lrclib: DelayedProvider(result: exact, delayMs: 0),
                                                  kugou: DelayedProvider(result: complete, delayMs: 20),
                                                  ytm: DelayedProvider(result: nil, delayMs: 0))
            checkEqual("wordFragmentCannotReplaceCompleteSong", awaitLyrics { try await excerpt.lyrics(for: kSig) }.value, complete)
        }

        // MARK: LyricLine.endMs bounding + SyncEngine instrumental gap clearing
        do {
            // LyricSegmenter respects line.endMs instead of stretching over a 12s instrumental break
            let longGapLines = [
                LyricLine(startMs: 1_000, text: "One two three four five six", endMs: 3_000),
                LyricLine(startMs: 15_000, text: "After break", endMs: 18_000),
            ]
            let segmented = LyricSegmenter.segmentTimedLines(longGapLines, maxWords: 4)
            checkEqual("segmenterRespectsEndMsCount", segmented.count, 3)
            check("segmenterBoundsSecondChunkToEndMs", segmented[1].startMs < 3_000 && (segmented[1].endMs ?? 99_999) <= 3_000)

            // SyncEngine clears currentLine during >= 4s instrumental break (pos > endMs + 800)
            let breakLines = [
                LRCLine(timeMs: 1_000, text: "Short sung phrase", endMs: 3_000),
                LRCLine(timeMs: 12_000, text: "Next verse", endMs: 15_000),
            ]
            let duringVocal = SyncEngine.position(atMs: 2_500, lines: breakLines, durationMs: 30_000, isPlaying: true)
            checkEqual("syncKeepsVocalBeforeEndMs", duringVocal.currentLine, "Short sung phrase")
            let duringBreak = SyncEngine.position(atMs: 5_000, lines: breakLines, durationMs: 30_000, isPlaying: true)
            check("syncClearsDuringInstrumentalBreak", duringBreak.currentLine == nil)
            checkEqual("syncRollsFinishedLineToPrevious", duringBreak.previousLines.last, "Short sung phrase")
            checkEqual("syncShowsNextDuringBreak", duringBreak.nextLine, "Next verse")
            // Normal < 4s gap keeps currentLine active
            let tightLines = [
                LRCLine(timeMs: 1_000, text: "Tight line", endMs: 2_500),
                LRCLine(timeMs: 4_000, text: "Immediate next", endMs: 6_000),
            ]
            let tightSync = SyncEngine.position(atMs: 3_500, lines: tightLines, durationMs: 30_000, isPlaying: true)
            checkEqual("syncKeepsCurrentOnShortGap", tightSync.currentLine, "Tight line")
        }

        // MARK: SyncEngine.nextBoundaryDelaySeconds + SharedWidgetSettings.vinylMotion
        do {
            let now = Date(timeIntervalSince1970: 1_000)
            let engine = SyncEngine(now: { now })
            engine.setLyrics([
                LRCLine(timeMs: 1_000, text: "A"),
                LRCLine(timeMs: 3_500, text: "B"),
            ])
            engine.apply(NowPlayingState(
                title: "Song", artist: "Artist", album: nil,
                durationMs: 60_000, positionMs: 2_000,
                isPlaying: true, source: .appleMusic, capturedAt: now
            ))
            let nextDelay = engine.nextBoundaryDelaySeconds()
            check("syncEngineNextBoundaryDelayExact", nextDelay.map { abs($0 - 1.5) < 0.01 } == true)
            engine.setLyricOffsetMs(1490)
            checkEqual("syncImminentBoundaryNotSkipped", engine.nextBoundaryDelaySeconds(), 0.05)
            engine.setLyricOffsetMs(-2500)
            checkEqual("syncNegativeOffsetIncludesPreRoll", engine.nextBoundaryDelaySeconds(), 1.5)
            engine.setLyricOffsetMs(0)
            engine.setLyrics([LRCLine(timeMs: 0, text: "vocal", endMs: 2500), LRCLine(timeMs: 10000, text: "next")])
            checkEqual("intentWakesForInstrumental", engine.nextBoundaryDelaySeconds(), 1.3)
            engine.setLyricOffsetMs(-2500)
            engine.setLyrics([LRCLine(timeMs: 0, text: "held", endMs: 12000)])
            check("negativeOffsetDelaysFirstWord", engine.positionSubject.value?.currentLine == nil)
            checkEqual("heldVocalSurvivesSevenSeconds", SyncEngine.position(atMs: 11000, lines: engine.lines, durationMs: 60000, isPlaying: true).currentLine, "held")
            check("vocalEndsAfterGrace", SyncEngine.position(atMs: 12800, lines: engine.lines, durationMs: 60000, isPlaying: true).currentLine == nil)

            // SharedWidgetSettings preserves legacy JSON missing vinylMotion & round-trips new modes
            let legacyJSON = Data("{\"theme\":\"pitchBlack\",\"coverStyle\":\"vinyl\",\"boldText\":false,\"debugStamp\":false,\"lyricOffsetMs\":250}".utf8)
            let decodedLegacy = try? JSONDecoder().decode(SharedWidgetSettings.self, from: legacyJSON)
            check("settingsLegacyDecodesVinylMotionDefault", decodedLegacy?.theme == "pitchBlack" && decodedLegacy?.lyricOffsetMs == 250 && decodedLegacy?.vinylMotion == "static")
            let motionSettings = SharedWidgetSettings(theme: "artwork", coverStyle: "vinyl", vinylMotion: "step1Hz")
            let encodedMotion = try? JSONEncoder().encode(motionSettings)
            let decodedMotion = encodedMotion.flatMap { try? JSONDecoder().decode(SharedWidgetSettings.self, from: $0) }
            checkEqual("settingsVinylMotionRoundTrip", decodedMotion?.vinylMotion, "step1Hz")
        }

        // MARK: summary
        print("\n\(passed) passed, \(failed) failed")
        if !failures.isEmpty {
            print("Failures: \(failures.joined(separator: ", "))")
            exit(1)
        }
    }
}

TestRunner().run()
