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
            var candidates: [Int: LyricTrack] = [:]
            var settling = false
            var failure: Error?
            for try await (index, outcome) in group {
                try Task.checkCancellation()
                guard let outcome else {
                    if candidates.isEmpty { throw URLError(.timedOut) }
                    break
                }
                remaining -= 1
                switch outcome {
                case .success(let result?):
                    guard result.isUsable(durationMs: track.durationMs) else { break }
                    if candidates.isEmpty && !result.hasWordTiming { await onLines?(result) }
                    candidates[index] = result
                    // Give competing recordings a chance. An early fragment
                    // must not shorten the deadline for a complete result.
                    if result.hasWordTiming, !settling, result.durationMs >= (track.durationMs ?? 0) / 2 {
                        settling = true
                        group.addTask {
                            try await Task.sleep(for: .milliseconds(400))
                            return (-1, nil)
                        }
                    }
                case .success(nil): break
                case .failure(let error): failure = error
                }
                if remaining == 0 { break }
            }
            // Stable provider order breaks ties independently of network latency.
            var best: LyricTrack?
            for index in providers.indices {
                guard let candidate = candidates[index] else { continue }
                if best.map({ candidate.isBetter(than: $0) }) ?? true { best = candidate }
            }
            if let best { return best }
            if let failure { throw failure }
            return nil
        }
    }
}
