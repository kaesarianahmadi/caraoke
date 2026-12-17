import Foundation
import Combine

// Ported from DriveVerse `Core/Sync/SyncEngine.swift` (MIT © 2026 Praveet
// Gupta, see THIRD_PARTY_NOTICES.md), adapted to Caraoke's NowPlayingState.
//
// Extrapolates playback position between source reports (Spotify normally polls
// every 2 s; Apple Music's MediaPlayer poll is 1 s) and maps position to the
// current LRC line index. The clock is injected so every path is testable.

struct LyricsPosition: Equatable {
    let positionMs: Int
    let lineIndex: Int?
    let currentLine: String?
    /// Translation of the current line, when the provider supplied one.
    let currentTranslation: String?
    let previousLines: [String]
    let nextLine: String?
    let upcomingLines: [String]
    /// 0–1 through the current line's time window.
    let lineProgress: Double
    /// 0–1 through the whole track.
    let trackProgress: Double
    let isPlaying: Bool

    init(positionMs: Int,
         lineIndex: Int?,
         currentLine: String?,
         currentTranslation: String? = nil,
         previousLines: [String] = [],
         nextLine: String?,
         upcomingLines: [String] = [],
         lineProgress: Double,
         trackProgress: Double,
         isPlaying: Bool) {
        self.positionMs = positionMs
        self.lineIndex = lineIndex
        self.currentLine = currentLine
        self.currentTranslation = currentTranslation
        self.previousLines = previousLines
        self.nextLine = nextLine
        self.upcomingLines = upcomingLines.isEmpty ? (nextLine.map { [$0] } ?? []) : upcomingLines
        self.lineProgress = lineProgress
        self.trackProgress = trackProgress
        self.isPlaying = isPlaying
    }
}

final class SyncEngine {
    static let jitterThresholdMs = 150
    static let seekThresholdMs = 1000
    /// A slew never moves less than this per report. Halving alone converges
    /// geometrically and parks a residual inside the jitter band forever;
    /// with this floor any slew clears in a few reports.
    static let minSlewStepMs = 100
    static let tickInterval: TimeInterval = 0.2

    var now: () -> Date
    private(set) var anchor: NowPlayingState?
    private(set) var lines: [LRCLine] = []
    private(set) var lyricOffsetMs: Int = 0
    let positionSubject = CurrentValueSubject<LyricsPosition?, Never>(nil)
    private var timer: AnyCancellable?

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    func setLyrics(_ lines: [LRCLine]) {
        self.lines = lines
        tick()
    }

    func setLyricOffsetMs(_ ms: Int) {
        guard lyricOffsetMs != ms else { return }
        lyricOffsetMs = ms
        tick()
    }

    /// Adopts a new source report.
    /// - Track change: purges lines immediately to eliminate stale lyric flash.
    /// - Jitter (<= 150 ms): ignored to preserve smooth continuous extrapolation.
    /// - Drift (150-1000 ms): slews smoothly toward reported position without visual jumps.
    /// - Seek (> 1000 ms) or play/pause flip: hard snaps anchor.
    func apply(_ state: NowPlayingState?) {
        defer { tick() }
        guard let new = state else {
            anchor = nil
            lines = []
            return
        }
        if let current = anchor {
            if !current.isSameTrack(as: new) { lines = [] }
            if current.isSameTrack(as: new),
               current.isPlaying == new.isPlaying,
               new.isPlaying {
                let expected = Self.extrapolatedPositionMs(anchor: current, at: new.capturedAt)
                let delta = abs(expected - new.positionMs)
                if delta <= Self.jitterThresholdMs {
                    return // within jitter tolerance — keep existing smooth anchor
                }
                if delta <= Self.seekThresholdMs {
                    // Slew: converge toward the reported position, halving the
                    // residual but never below the floor, so it arrives in a
                    // few reports instead of asymptotically.
                    let residual = new.positionMs - expected
                    let step = min(abs(residual), max(Self.minSlewStepMs, abs(residual) / 2))
                    let slewedMs = expected + (residual < 0 ? -step : step)
                    anchor = NowPlayingState(
                        title: current.title, artist: current.artist, album: current.album,
                        durationMs: current.durationMs, positionMs: slewedMs,
                        isPlaying: current.isPlaying, source: current.source,
                        capturedAt: new.capturedAt,
                        artworkURL: new.artworkURL ?? current.artworkURL,
                        artworkData: new.artworkData ?? current.artworkData
                    )
                    return
                }
            }
        }
        anchor = new // new track, play/pause flip, or a real seek: snap
    }

    func startTicking() {
        timer = Timer.publish(every: Self.tickInterval, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.tick() }
    }

    func stopTicking() {
        timer = nil
    }

    func tick() {
        guard let anchor else {
            positionSubject.send(nil)
            return
        }
        let pos = Self.extrapolatedPositionMs(anchor: anchor, at: now()) + lyricOffsetMs
        positionSubject.send(Self.position(
            atMs: pos, lines: lines,
            durationMs: anchor.durationMs, isPlaying: anchor.isPlaying
        ))
    }

    /// Seconds until the next timed lyric/phrase boundary in memory, or `nil`
    /// when idle, paused, or past the final line.
    func nextBoundaryDelaySeconds(minDelay: TimeInterval = 0.05,
                                  maxDelay: TimeInterval = 5.0) -> TimeInterval? {
        guard let anchor, anchor.isPlaying, !lines.isEmpty else { return nil }
        let pos = Self.extrapolatedPositionMs(anchor: anchor, at: now()) + lyricOffsetMs
        let current = Self.lineIndex(forPositionMs: pos, in: lines)
        let next = (current ?? -1) + 1
        var boundary = next < lines.count ? lines[next].timeMs : nil
        if let current {
            let line = lines[current]
            if let nextStart = boundary {
                if let clear = Self.breakStart(end: line.endMs, next: nextStart), clear > pos { boundary = clear }
            } else {
                let clear = Self.outroStart(start: line.timeMs, end: line.endMs)
                boundary = [clear, clear + 3000].first { $0 > pos }
            }
        }
        guard let boundary else { return nil }
        let delta = Double(boundary - pos) / 1000.0
        return max(minDelay, min(delta, maxDelay))
    }

    // MARK: - Pure helpers

    static func extrapolatedPositionMs(anchor: NowPlayingState, at date: Date) -> Int {
        guard anchor.isPlaying else { return anchor.positionMs }
        let elapsedMs = Int((date.timeIntervalSince(anchor.capturedAt) * 1000).rounded())
        let pos = max(0, anchor.positionMs + elapsedMs)
        if let duration = anchor.durationMs {
            return min(pos, duration)
        }
        return pos
    }

    /// Index of the last line with timestamp ≤ position (binary search);
    /// nil before the first line or when there are no lines.
    static func lineIndex(forPositionMs pos: Int, in lines: [LRCLine]) -> Int? {
        guard let first = lines.first, pos >= first.timeMs else { return nil }
        var lo = 0
        var hi = lines.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lines[mid].timeMs <= pos {
                lo = mid
            } else {
                hi = mid - 1
            }
        }
        return lo
    }

    static func position(atMs pos: Int, lines: [LRCLine], durationMs: Int?, isPlaying: Bool) -> LyricsPosition {
        let index = lineIndex(forPositionMs: pos, in: lines)
        var currentLine = index.map { lines[$0].text }
        var previous: [String]
        if let index, index > 0 {
            // Six past lines: the lyrics page spends its free space on karaoke
            // context instead of leaving the top of the window empty.
            let prevStart = max(0, index - 6)
            previous = lines[prevStart..<index].map(\.text).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        } else {
            previous = []
        }
        var nextLine: String?
        if let index {
            nextLine = index + 1 < lines.count ? lines[index + 1].text : nil
        } else {
            nextLine = lines.first?.text
        }

        var upcoming: [String]
        if let index {
            let nextStart = index + 1
            if nextStart < lines.count {
                let end = min(nextStart + 10, lines.count)
                upcoming = lines[nextStart..<end].map(\.text).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            } else {
                upcoming = []
            }
        } else {
            upcoming = lines.prefix(10).map(\.text).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        }

        // Long instrumental break handling: when a provider supplied an explicit
        // vocal `endMs` and there is a genuine >= 4 s gap before the next line,
        // clear the active lyric after 800 ms grace so lyrics never hang frozen
        // across guitar solos or interludes.
        if let index, let endMs = lines[index].endMs, index + 1 < lines.count {
            let nextStart = lines[index + 1].timeMs
            if let clear = breakStart(end: endMs, next: nextStart), pos >= clear {
                let finishedText = lines[index].text.trimmingCharacters(in: .whitespaces)
                if !finishedText.isEmpty {
                    previous = Array((previous + [finishedText]).suffix(6))
                }
                currentLine = nil
            }
        }

        // Outro handling: after the last line ends, roll it up into previous
        // and then scroll it off completely ("disappear high above the roof").
        if let index, index == lines.count - 1, !lines.isEmpty {
            let hideAt = Self.outroStart(start: lines[index].timeMs, end: lines[index].endMs)
            if pos >= hideAt + 3_000 {
                currentLine = nil
                previous = []
                nextLine = nil
                upcoming = []
            } else if pos >= hideAt {
                currentLine = nil
                previous = [lines[index].text]
                nextLine = nil
                upcoming = []
            }
        }

        var lineProgress = 0.0
        if let index {
            let start = lines[index].timeMs
            let end = index + 1 < lines.count ? lines[index + 1].timeMs : (durationMs ?? start + 5000)
            if end > start {
                lineProgress = min(1, max(0, Double(pos - start) / Double(end - start)))
            }
        }
        let trackProgress = durationMs.flatMap { dur in
            dur > 0 ? min(1, max(0, Double(pos) / Double(dur))) : nil
        } ?? 0

        return LyricsPosition(
            positionMs: pos, lineIndex: index,
            currentLine: currentLine,
            currentTranslation: currentLine == nil ? nil : index.flatMap { lines[$0].translation },
            previousLines: previous,
            nextLine: nextLine,
            upcomingLines: upcoming,
            lineProgress: lineProgress, trackProgress: trackProgress,
            isPlaying: isPlaying
        )
    }

    static func outroStart(start: Int, end: Int?) -> Int {
        guard let end, end > start else { return start + 7_000 }
        return end + 800
    }

    static func breakStart(end: Int?, next: Int) -> Int? {
        guard let end, next - end >= 4_000 else { return nil }
        return end + 800
    }
}
