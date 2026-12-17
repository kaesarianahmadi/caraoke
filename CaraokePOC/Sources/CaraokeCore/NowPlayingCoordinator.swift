import Foundation
import Combine

// Ported from DriveVerse `Core/NowPlaying/NowPlayingCoordinator.swift`
// (MIT © 2026 Praveet Gupta, see THIRD_PARTY_NOTICES.md), renamed to
// Caraoke's source pin vocabulary.

enum SourcePin: String, CaseIterable, Identifiable {
    case auto
    case appleMusic
    case spotify

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "Automatic"
        case .appleMusic: return "Apple Music"
        case .spotify: return "Spotify"
        }
    }
}

/// Pure arbitration: Apple Music playing wins (local, exact position) →
/// Spotify playing → otherwise use a reported paused item, if there is one.
enum NowPlayingArbiter {
    static func arbitrate(
        apple: NowPlayingState?,
        spotify: NowPlayingState?,
        pin: SourcePin,
        previousSource: MusicSource? = nil
    ) -> NowPlayingState? {
        switch pin {
        case .appleMusic:
            return apple
        case .spotify:
            return spotify
        case .auto:
            if let apple, apple.isPlaying { return apple }
            if let spotify, spotify.isPlaying { return spotify }
            if previousSource == .spotify, let spotify { return spotify }
            return apple ?? spotify
        }
    }
}

/// Combines both sources' publishers through the arbiter and republishes the
/// winner. The pin can be changed at runtime from Settings.
final class NowPlayingCoordinator {
    private let subject = CurrentValueSubject<NowPlayingState?, Never>(nil)
    var statePublisher: AnyPublisher<NowPlayingState?, Never> {
        subject.removeDuplicates().eraseToAnyPublisher()
    }

    private let pinSubject: CurrentValueSubject<SourcePin, Never>
    var pin: SourcePin {
        get { pinSubject.value }
        set { pinSubject.send(newValue) }
    }

    private var cancellable: AnyCancellable?

    init(
        applePublisher: AnyPublisher<NowPlayingState?, Never>,
        spotifyPublisher: AnyPublisher<NowPlayingState?, Never>,
        pin: SourcePin = .auto
    ) {
        pinSubject = CurrentValueSubject(pin)
        cancellable = Publishers.CombineLatest3(applePublisher, spotifyPublisher, pinSubject)
            .scan(nil as NowPlayingState?) { previous, inputs in
                NowPlayingArbiter.arbitrate(
                    apple: inputs.0, spotify: inputs.1, pin: inputs.2, previousSource: previous?.source
                )
            }
            .sink { [subject] state in subject.send(state) }
    }
}
