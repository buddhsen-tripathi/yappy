import Foundation

/// Audio the engines take: 16 kHz mono Float32, samples in [-1, 1].
enum AudioSpec {
    static let sampleRate = 16_000
}

/// One recognized word and where it was said (seconds from the start of the utterance).
struct Word: Equatable, Sendable {
    let text: String
    let start: Double
    let end: Double
}

struct Transcript: Equatable, Sendable {
    let text: String
    let words: [Word]

    static let empty = Transcript(text: "", words: [])
}
