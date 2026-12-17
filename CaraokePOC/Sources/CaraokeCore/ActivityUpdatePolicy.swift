import Foundation

/// Ported from DriveVerse `LiveActivityUpdatePolicy` (MIT © 2026 Praveet Gupta,
/// see THIRD_PARTY_NOTICES.md), renamed for Caraoke.
///
/// Gate for Activity.update calls: update only when the track, current line
/// index, or play/pause state changes — never on every timer tick. Without
/// this, a 1 s playback poll would re-serialize an unchanged ContentState
/// every second for the whole ride.
/// Pure value type so the policy is unit-testable without ActivityKit.
struct ActivityUpdatePolicy {
    private struct Snapshot: Equatable {
        var trackKey: String
        var lineIndex: Int?
        var isPlaying: Bool
        var status: String
        var currentLine: String
    }

    private var last: Snapshot?
    private var lastRepair = Date.distantPast

    /// A submitted update can be rejected while locked. Compare against
    /// ActivityKit's reported content on an intent wake, bounding retries.
    mutating func reconcile(trackKey: String, currentLine: String, status: String,
                            isPlaying: Bool, stale: Bool, now: Date) -> Bool {
        guard let last, now.timeIntervalSince(lastRepair) >= 3,
              stale || trackKey != last.trackKey || currentLine != last.currentLine ||
              status != last.status || isPlaying != last.isPlaying else { return false }
        lastRepair = now
        reset()
        return true
    }

    mutating func shouldUpdate(trackKey: String, lineIndex: Int?, isPlaying: Bool,
                              status: String = "", currentLine: String = "") -> Bool {
        let snapshot = Snapshot(trackKey: trackKey, lineIndex: lineIndex, isPlaying: isPlaying,
                                status: status, currentLine: currentLine)
        guard snapshot != last else { return false }
        last = snapshot
        return true
    }

    /// Call after starting a fresh activity whose initial content already
    /// reflects the given state, or after ending one.
    mutating func seed(trackKey: String, lineIndex: Int?, isPlaying: Bool,
                       status: String = "", currentLine: String = "") {
        last = Snapshot(trackKey: trackKey, lineIndex: lineIndex, isPlaying: isPlaying,
                        status: status, currentLine: currentLine)
    }

    mutating func reset() {
        last = nil
    }
}
