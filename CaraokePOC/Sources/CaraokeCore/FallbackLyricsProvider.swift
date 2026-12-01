import Foundation

/// Races 3 direct public lyrics providers concurrently:
/// 1. `LRCLIBLyricsProvider` (preferred when verified word-timed YAML exists)
/// 2. `KugouLyricsProvider` (fast direct KRC word-timed CDN, ~130 ms median)
/// 3. `YouTubeMusicLyricsProvider` (100% line-synced fallback with vocal end times)
///
/// Preference policy:
/// - LRCLIB word-timed returns immediately.
/// - Kugou word-timed waits at most 0.45 s for an in-flight LRCLIB word-timed
///   response (cleaner intro formatting), then wins immediately.
/// - Line-timed results (LRCLIB LRC or YTM) hold up to 1.8 s waiting for either
///   word-timed provider before returning cleanly.
final class FallbackLyricsProvider: LyricsRepository {
    private let lrclib: LRCLIBLyricsProvider
    private let kugou: KugouLyricsProvider
    private let ytm: YouTubeMusicLyricsProvider

    init(session: URLSession = .shared,
         lrclib: LRCLIBLyricsProvider? = nil,
         kugou: KugouLyricsProvider? = nil,
         ytm: YouTubeMusicLyricsProvider? = nil) {
        self.lrclib = lrclib ?? LRCLIBLyricsProvider(session: session)
        self.kugou = kugou ?? KugouLyricsProvider(session: session)
        self.ytm = ytm ?? YouTubeMusicLyricsProvider(session: session)
    }

    func lyrics(for track: TrackSignature) async throws -> LyricTrack? {
        let lrclibTask = Task { () -> Result<LyricTrack?, Error> in
            do { return .success(try await lrclib.lyrics(for: track)) } catch { return .failure(error) }
        }
        let kugouTask = Task { () -> Result<LyricTrack?, Error> in
            do { return .success(try await kugou.lyrics(for: track)) } catch { return .failure(error) }
        }
        let ytmTask = Task { () -> Result<LyricTrack?, Error> in
            do { return .success(try await ytm.lyrics(for: track)) } catch { return .failure(error) }
        }

        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: (Int, Result<LyricTrack?, Error>?).self) { group in
                group.addTask { (0, await lrclibTask.value) }
                group.addTask { (1, await kugouTask.value) }
                group.addTask { (2, await ytmTask.value) }
                group.addTask {
                    try? await Task.sleep(for: .milliseconds(900))
                    return (10, nil) // LRCLIB-over-Kugou word-sync preference window
                }
                group.addTask {
                    try? await Task.sleep(for: .milliseconds(1800))
                    return (11, nil) // word-sync-over-line preference window
                }

                var kugouWord: LyricTrack?
                var lineFallback: LyricTrack?
                var failure: Error?
                var lrclibDone = false
                var completed = 0
                var kugouGraceExpired = false
                var lineGraceExpired = false

                func cancelAll() {
                    lrclibTask.cancel()
                    kugouTask.cancel()
                    ytmTask.cancel()
                    group.cancelAll()
                }

                for try await (source, outcome) in group {
                    if source == 10 {
                        kugouGraceExpired = true
                    } else if source == 11 {
                        lineGraceExpired = true
                    } else {
                        completed += 1
                        if source == 0 { lrclibDone = true }
                        let result: LyricTrack?
                        switch outcome {
                        case .success(let track): result = track
                        case .failure(let error): failure = error; result = nil
                        case nil: result = nil
                        }
                        if source == 0, let result, result.hasWordTiming {
                            cancelAll()
                            return result
                        }
                        if source == 1, let result, result.hasWordTiming {
                            kugouWord = result
                        }
                        if lineFallback == nil, let result {
                            lineFallback = result
                        }
                    }

                    if let kugouWord, lrclibDone || kugouGraceExpired {
                        cancelAll()
                        return kugouWord
                    }
                    if let lineFallback, lineGraceExpired || completed == 3 {
                        cancelAll()
                        return kugouWord ?? lineFallback
                    }
                    if completed == 3 { break }
                }
                cancelAll()
                if let best = kugouWord ?? lineFallback { return best }
                if let failure { throw failure }
                return nil
            }
        } onCancel: {
            lrclibTask.cancel()
            kugouTask.cancel()
            ytmTask.cancel()
        }
    }
}
