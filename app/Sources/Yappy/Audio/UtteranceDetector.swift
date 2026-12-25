import Foundation

/// Cuts a microphone that stays on into the things the user says: one starts when the sound rises over
/// the room's own noise, and ends at a pause. Samples go in as they're captured; nothing is kept once
/// an utterance is handed over.
struct UtteranceDetector {
    enum Event: Equatable {
        case started
        case ended([Float])
    }

    /// A pause this long ends an utterance. Shorter cuts people off as they think of the next word.
    static let pause = 0.7
    /// Kept from before the first loud frame: words often start softly.
    static let preRoll = 0.3
    /// Less sound than this is a click or a cough.
    static let shortest = 0.16
    /// Nobody gives a longer instruction in one breath; steady noise does.
    static let longest = 20.0

    private static let frame = AudioSpec.sampleRate / 50  // 20 ms
    private static let frameSeconds = 0.02

    private var pending: [Float] = []  // less than a frame, waiting for the rest
    private var buffer: [Float] = []
    /// The room without speech: follows the level down quickly and up slowly.
    private var floor: Float = 0
    /// Frames heard before the room's level is known: the quietest of the first few.
    private var settling = 10
    private var loudFrames = 0, quietFrames = 0
    private var peak: Float = 0
    private(set) var isSpeaking = false

    /// Everything said so far in this utterance, for showing the words as they come.
    var soFar: [Float] { isSpeaking ? buffer : [] }

    mutating func add(_ samples: [Float]) -> [Event] {
        pending += samples
        var events: [Event] = [], next = 0
        while pending.count - next >= Self.frame {
            if let event = take(pending[next..<(next + Self.frame)]) { events.append(event) }
            next += Self.frame
        }
        pending.removeFirst(next)
        return events
    }

    private mutating func take(_ samples: ArraySlice<Float>) -> Event? {
        let level = (samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
        buffer += samples
        if settling > 0 {
            guard level > 0.00001 else { return nil }  // a microphone still warming up sends zeros
            floor = settling == 10 ? level : min(floor, level)
            settling -= 1
            return nil  // kept in the buffer, so a word said right away isn't lost
        }
        if !isSpeaking {
            floor = level < floor ? 0.7 * floor + 0.3 * level : min(floor * 1.02, 0.9 * floor + 0.1 * level)
            floor = max(floor, 0.0003)
            loudFrames = level > max(0.006, floor * 3) ? loudFrames + 1 : max(0, loudFrames - 1)
            let keep = Int(Self.preRoll * Double(AudioSpec.sampleRate)) + loudFrames * Self.frame
            if buffer.count > keep { buffer.removeFirst(buffer.count - keep) }
            guard loudFrames >= 3 else { return nil }
            (isSpeaking, quietFrames, peak) = (true, 0, level)
            return .started
        }
        peak = max(peak, level)
        // Quiet next to both the room and this voice.
        if level < max(0.004, floor * 2, peak * 0.1) { quietFrames += 1 } else { quietFrames = 0; loudFrames += 1 }
        let tooLong = Double(buffer.count) > Self.longest * Double(AudioSpec.sampleRate)
        guard Double(quietFrames) * Self.frameSeconds >= Self.pause || tooLong else { return nil }
        // Sound that never paused is the room, not a person: that's the new floor.
        if tooLong { floor = max(floor, peak * 0.4) }
        let said = buffer, isSpeech = Double(loudFrames) * Self.frameSeconds >= Self.shortest && !tooLong
        (buffer, isSpeaking, loudFrames, quietFrames) = ([], false, 0, 0)
        return .ended(isSpeech ? said : [])
    }
}
