import Foundation

/// One timed lyric line. `startMs` is the time the line becomes active;
/// optional `endMs` marks when the vocal phrase ends (used to bound phrase
/// segmentation and clear long instrumental breaks).
struct LyricLine: Codable, Equatable, Sendable {
    let startMs: Int
    let text: String
    /// Optional translated text for this line.
    var translation: String?
    /// Optional vocal end timestamp in milliseconds when supplied by the provider.
    var endMs: Int?

    init(startMs: Int, text: String, translation: String? = nil, endMs: Int? = nil) {
        self.startMs = startMs
        self.text = text
        self.translation = translation
        self.endMs = endMs
    }
}
