import SwiftUI
import UIKit

/// Widget background: song-adaptive blurred cover when `.artwork`, or refined
/// matte dark/slate/ivory finish. Uses `ArtworkImageCache` so 80-entry timelines
/// reuse one decoded bitmap instead of re-decoding JPEG per entry.
struct WidgetArtworkBackground: View {
    let theme: WidgetTheme
    let artworkData: Data?

    private var artwork: UIImage? {
        ArtworkImageCache.shared.image(for: artworkData)
    }

    var body: some View {
        if theme == .artwork, let artwork {
            GeometryReader { geo in
                ZStack {
                    Color.black
                    Image(uiImage: artwork)
                        .resizable()
                        .scaledToFill()
                        .scaleEffect(1.4)
                        .blur(radius: 36, opaque: true)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                    LinearGradient(
                        colors: [Color.black.opacity(0.46),
                                 Color.black.opacity(0.60),
                                 Color.black.opacity(0.75)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
        } else if theme == .ivoryWhite {
            LinearGradient(
                colors: [Color(hex: 0xFAF9F6), Color(hex: 0xF0EFEA)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else if theme == .simpleSlate {
            LinearGradient(
                colors: [Color(hex: 0x1F1F24), Color(hex: 0x141417)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else {
            theme.backgroundColor
        }
    }
}
