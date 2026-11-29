import AVFoundation
#if canImport(CallKit)
import CallKit
#endif
import Foundation
import os

/// Keeps the Caraoke process alive while a ride is active so it can detect
/// track changes (skips/seeks, via MusicKit/MediaPlayer notifications and the
/// 1 s poll) and coordinate background refreshes.
///
/// Mirrors Dynamic Lyrics's `RefreshKeeper` hardening:
/// - Runs exclusively on a dedicated background serial queue (never blocking MainActor).
/// - Observes `CXCallObserver` so phone calls cleanly pause/resume audio recovery.
/// - Uses bounded exponential recovery backoff across CarPlay/Bluetooth route swaps.
final class RideAudioKeeper: NSObject {
    private static let log = Logger(subsystem: "com.caraoke.poc", category: "audio-keeper")
    private static let recoveryDelays: [TimeInterval] = [0.5, 1.5, 3.0]
    private let queue = DispatchQueue(label: "app.caraoke.audio-keeper", qos: .userInitiated)
    private var player: AVAudioPlayer?
    private var wantsPlayback = false
    private var isInterrupted = false
    private var isOnCall = false
    private var sessionActive = false
    private var recoveryGeneration: UInt64 = 0
    private var observers: [NSObjectProtocol] = []
#if canImport(CallKit)
    private var callObserver: CXCallObserver?
#endif

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Starts the silent keeper session. Safe to call repeatedly.
    func start() {
        queue.async {
            self.wantsPlayback = true
            self.observeSession()
            self.startCallObserver()
            self.resumeIfAllowed()
        }
    }

    /// Stops the keeper so the app can suspend normally between rides.
    func stop() {
        queue.async {
            guard self.wantsPlayback else { return }
            self.wantsPlayback = false
            self.isInterrupted = false
            self.recoveryGeneration &+= 1
            self.removeObservers()
            self.stopCallObserver()
            self.player?.stop()
            self.player = nil
            self.deactivateSession()
        }
    }

    /// Runs only on `queue`, including when recovering from system callbacks.
    private func resumeIfAllowed(attempt: Int = 0) {
        guard wantsPlayback, !isInterrupted, !isOnCall, player?.isPlaying != true else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            let p: AVAudioPlayer
            if let existing = player {
                p = existing
            } else {
                guard let url = Bundle.main.url(forResource: "ride-keeper", withExtension: "wav") else {
                    Self.log.error("Ride keeper audio asset is missing")
                    return
                }
                p = try AVAudioPlayer(contentsOf: url)
                p.numberOfLoops = -1
                p.volume = 1.0
                player = p
            }
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)
            sessionActive = true
            guard p.play() else {
                Self.log.error("Ride keeper player did not start (attempt \(attempt))")
                deactivateSession()
                scheduleRecovery(nextAttempt: attempt + 1)
                return
            }
        } catch {
            Self.log.error("Ride keeper audio unavailable (attempt \(attempt)): \(error.localizedDescription, privacy: .public)")
            scheduleRecovery(nextAttempt: attempt + 1)
        }
    }

    private func scheduleRecovery(nextAttempt: Int) {
        guard nextAttempt <= Self.recoveryDelays.count else { return }
        recoveryGeneration &+= 1
        let gen = recoveryGeneration
        let delay = Self.recoveryDelays[nextAttempt - 1]
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.recoveryGeneration == gen else { return }
            self.resumeIfAllowed(attempt: nextAttempt)
        }
    }

    private func deactivateSession() {
        guard sessionActive else { return }
        defer { sessionActive = false }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            Self.log.error("Ride keeper could not deactivate: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func startCallObserver() {
#if canImport(CallKit)
        guard callObserver == nil else { return }
        let observer = CXCallObserver()
        observer.setDelegate(self, queue: queue)
        callObserver = observer
        isOnCall = observer.calls.contains { !$0.hasEnded }
#endif
    }

    private func stopCallObserver() {
#if canImport(CallKit)
        callObserver?.setDelegate(nil, queue: nil)
        callObserver = nil
        isOnCall = false
#endif
    }

    /// The recovery path. Everything below exists so a prompt, a call, or a
    /// head-unit swap cannot end background execution.
    private func observeSession() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            self?.queue.async { [weak self] in self?.handleInterruption(type) }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] _ in
            self?.queue.async { [weak self] in self?.scheduleRecovery(nextAttempt: 1) }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self, self.wantsPlayback else { return }
                self.player = nil
                self.isInterrupted = false
                self.sessionActive = false
                self.scheduleRecovery(nextAttempt: 1)
            }
        })
    }

    private func removeObservers() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    private func handleInterruption(_ type: AVAudioSession.InterruptionType) {
        guard wantsPlayback else { return }
        switch type {
        case .began:
            isInterrupted = true
            recoveryGeneration &+= 1
        case .ended:
            isInterrupted = false
            scheduleRecovery(nextAttempt: 1)
        @unknown default: break
        }
    }
}

#if canImport(CallKit)
extension RideAudioKeeper: CXCallObserverDelegate {
    func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        let activeCall = callObserver.calls.contains { !$0.hasEnded }
        isOnCall = activeCall
        if activeCall {
            recoveryGeneration &+= 1
        } else if wantsPlayback {
            scheduleRecovery(nextAttempt: 1)
        }
    }
}
#endif
