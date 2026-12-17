import Foundation

/// Show usable lines immediately while the two word-timing sources finish.
/// An extension or queue prefetch only needs the final result.
final class FallbackLyricsProvider: LyricsRepository {
    private let providers: [any LyricsRepository]

    init(session: URLSession = .shared,
         lrclib: (any LyricsRepository)? = nil,
         kugou: (any LyricsRepository)? = nil,
         ytm: (any LyricsRepository)? = nil) {
        providers = [lrclib ?? LRCLIBLyricsProvider(session: session, timeout: 6),
                     kugou ?? KugouLyricsProvider(session: session),
                     ytm ?? YouTubeMusicLyricsProvider(session: session)]
    }

    func lyrics(for track: TrackSignature) async throws -> LyricTrack? {
        try await lyrics(for: track, onLines: nil)
    }

    func lyrics(for track: TrackSignature,
                onLines: ((LyricTrack) async -> Void)?) async throws -> LyricTrack? {
        try await withThrowingTaskGroup(of: (Int, Result<LyricTrack?, Error>?).self) { group in
            for (index, provider) in providers.enumerated() {
                group.addTask {
                    do { return (index, .success(try await provider.lyrics(for: track))) }
                    catch { return (index, .failure(error)) }
                }
            }
            // Bound the entire race, including sequential search/download requests.
            group.addTask {
                try await Task.sleep(for: .seconds(onLines == nil ? 5 : 10))
                return (-1, nil)
            }
            defer { group.cancelAll() }
            var remaining = providers.count
            var fallback: LyricTrack?
            var preferred: LyricTrack?
            var lrclibFinished = false
            var failure: Error?
            for try await (index, outcome) in group {
                try Task.checkCancellation()
                guard let outcome else {
                    if let preferred { return preferred }
                    if let fallback { return fallback }
                    throw URLError(.timedOut)
                }
                if index == 0 { lrclibFinished = true }
                remaining -= 1
                switch outcome {
                case .success(let result?):
                    guard !result.lines.isEmpty else { break }
                    if let duration = track.durationMs, duration > 0,
                       max(result.durationMs, result.compactDisplayLines.last?.startMs ?? 0) >= duration { break }
                    if result.hasWordTiming {
                        if index == 0 || lrclibFinished { return result }
                        // A short tie-break keeps the same recording on one clock
                        // across replays. Never switch between two word clocks mid-song.
                        preferred = result
                        group.addTask {
                            try await Task.sleep(for: .milliseconds(400))
                            return (-1, nil)
                        }
                    } else if fallback == nil && preferred == nil {
                        fallback = result
                        await onLines?(result)
                    }
                case .success(nil): break
                case .failure(let error): failure = error
                }
                if lrclibFinished, let preferred { return preferred }
                if remaining == 0 { break }
            }
            if let fallback { return fallback }
            if let failure { throw failure }
            return nil
        }
    }
}
