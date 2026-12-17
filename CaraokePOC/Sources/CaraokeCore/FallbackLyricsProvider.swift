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
        try await withThrowingTaskGroup(of: Result<LyricTrack?, Error>?.self) { group in
            for provider in providers {
                group.addTask {
                    do { return .success(try await provider.lyrics(for: track)) }
                    catch { return .failure(error) }
                }
            }
            // Bound the entire race, including sequential search/download requests.
            group.addTask {
                try await Task.sleep(for: .seconds(onLines == nil ? 5 : 10))
                return nil
            }
            defer { group.cancelAll() }
            var remaining = providers.count
            var fallback: LyricTrack?
            var failure: Error?
            for try await outcome in group {
                try Task.checkCancellation()
                guard let outcome else {
                    if let fallback { return fallback }
                    throw URLError(.timedOut)
                }
                remaining -= 1
                switch outcome {
                case .success(let result?):
                    if result.hasWordTiming { return result }
                    if fallback == nil {
                        fallback = result
                        await onLines?(result)
                    }
                case .success(nil): break
                case .failure(let error): failure = error
                }
                if remaining == 0 { break }
            }
            if let fallback { return fallback }
            if let failure { throw failure }
            return nil
        }
    }
}
