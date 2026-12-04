import AppKit
import Testing
@testable import Yappy

@Suite("Floating pill placement")
struct FloatingPillTests {
    let size = FloatingPillController.size
    // A laptop screen, and an external monitor to its left and higher up (negative x is normal).
    let laptop = NSRect(x: 0, y: 0, width: 1512, height: 944)
    let external = NSRect(x: -2560, y: 200, width: 2560, height: 1415)

    @Test func defaultIsBottomCentreOfWhicheverScreen() {
        for visible in [laptop, external] {
            let o = FloatingPillController.origin(in: visible, position: nil)
            #expect(o.x + size.width / 2 == visible.midX)
            #expect(o.y == visible.minY + FloatingPillController.bottomInset)
        }
    }

    @Test func savedPositionIsTheSameSpotOnAnotherScreen() {
        let dropped = NSPoint(x: 200, y: 700)
        let saved = FloatingPillController.position(of: dropped, in: laptop)
        #expect(FloatingPillController.origin(in: laptop, position: saved) == dropped)
        let there = FloatingPillController.origin(in: external, position: saved)
        // Same fractions of the other screen: centre at the same share across, bottom at the same share up.
        #expect(abs((there.x + size.width / 2 - external.minX) / external.width - saved.x) < 1e-9)
        #expect(abs((there.y - external.minY) / external.height - saved.y) < 1e-9)
    }

    @Test func pillNeverLeavesTheVisibleArea() {
        for position in [PillPosition(x: -0.5, y: -1), PillPosition(x: 1.4, y: 0.99), PillPosition(x: 0.5, y: 2)] {
            for visible in [laptop, external] {
                let o = FloatingPillController.origin(in: visible, position: position)
                #expect(o.x >= visible.minX && o.x + size.width <= visible.maxX)
                #expect(o.y >= visible.minY && o.y + size.height <= visible.maxY)
            }
        }
    }

    @Test func positionSurvivesSavingPreferences() throws {
        var prefs = Preferences()
        prefs.pillPosition = PillPosition(x: 0.25, y: 0.6)
        let back = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(prefs))
        #expect(back.pillPosition == PillPosition(x: 0.25, y: 0.6))
        #expect(try JSONDecoder().decode(Preferences.self, from: Data("{}".utf8)).pillPosition == nil)
    }
}

@Suite("Release tail")
struct ReleaseTailTests {
    let sr = 16_000

    func tone(_ seconds: Double, amp: Float) -> [Float] {
        (0..<Int(seconds * Double(sr))).map { amp * sin(Float($0) * 0.07) }
    }

    @Test func skipsTheWaitWhenTheSpeakerHadStopped() {
        let speech = tone(1.5, amp: 0.3) + tone(0.3, amp: 0.004)  // a word, then room noise
        #expect(AudioCapture.endsInSilence(speech, sampleRate: sr))
    }

    @Test func waitsWhileTheLastWordIsStillGoing() {
        let speech = tone(1.5, amp: 0.3) + tone(0.1, amp: 0.004) + tone(0.15, amp: 0.25)  // released mid-word
        #expect(!AudioCapture.endsInSilence(speech, sampleRate: sr))
    }

    @Test func quietMicrophoneIsJudgedAgainstItsOwnLevel() {
        let speech = tone(1.5, amp: 0.02) + tone(0.3, amp: 0.0005)  // a quiet mic, but clearly stopped
        #expect(AudioCapture.endsInSilence(speech, sampleRate: sr))
        #expect(!AudioCapture.endsInSilence(tone(1.5, amp: 0.02), sampleRate: sr))
    }

    @Test func tooShortToJudgeWaits() {
        #expect(!AudioCapture.endsInSilence(tone(0.1, amp: 0.3), sampleRate: sr))
    }
}

@Suite("Phrase cuts while recording")
struct PhraseCutTests {
    let sr = 16_000

    /// Speech-like: a carrier in ~4 Hz syllables that dip between them, as a real voice does. A pause
    /// (amp below 0.01) is flat.
    func tone(_ seconds: Double, amp: Float) -> [Float] {
        (0..<Int(seconds * Double(sr))).map { i in
            let syllable = amp < 0.01 ? 1 : max(0, sin(Float(i) / Float(sr) * 2 * .pi * 4))
            return amp * syllable * sin(Float(i) * 0.07)
        }
    }

    @Test func cutsInTheMiddleOfAFinishedPause() throws {
        let audio = tone(7, amp: 0.3) + tone(0.6, amp: 0.003) + tone(2, amp: 0.3)
        let cut = try #require(AudioCapture.phraseCut(audio, from: 0, sampleRate: sr))
        let seconds = Double(cut) / Double(sr)
        #expect(seconds > 7.1 && seconds < 7.5)  // inside the pause, never in a word
    }

    @Test func noCutBeforeAPhraseIsLongEnoughOrWhileStillPausing() {
        // A pause after only 3 s of speech: too early to be worth a cut.
        #expect(AudioCapture.phraseCut(tone(3, amp: 0.3) + tone(0.6, amp: 0.003) + tone(1, amp: 0.3),
                                       from: 0, sampleRate: sr) == nil)
        // A pause that is still going at the end: the speaker may carry on.
        #expect(AudioCapture.phraseCut(tone(7, amp: 0.3) + tone(0.25, amp: 0.003), from: 0, sampleRate: sr) == nil)
        // A breath (0.2 s) isn't a pause.
        #expect(AudioCapture.phraseCut(tone(7, amp: 0.3) + tone(0.2, amp: 0.003) + tone(1, amp: 0.3),
                                       from: 0, sampleRate: sr) == nil)
        #expect(AudioCapture.phraseCut(tone(9, amp: 0.3), from: 0, sampleRate: sr) == nil)  // no pause at all
    }

    @Test func picksTheLatestPauseAfterTheLastCut() throws {
        let audio = tone(7, amp: 0.3) + tone(0.6, amp: 0.002) + tone(3, amp: 0.3) + tone(0.6, amp: 0.002) + tone(1, amp: 0.3)
        let first = try #require(AudioCapture.phraseCut(audio, from: 0, sampleRate: sr))
        #expect(Double(first) / Double(sr) > 10.5)  // the later of the two pauses
        #expect(AudioCapture.phraseCut(audio, from: first, sampleRate: sr) == nil)  // nothing new after it
    }
}


@Suite("Pauses in a noisy room")
struct NoisyRoomTests {
    let sr = 16_000

    /// Speech at 0.05 RMS-ish over a constant 0.015 fan: quiet is never below 12% of speech, but pauses
    /// still sit at the noise floor.
    func speechOverFan(_ parts: [(Double, Bool)]) -> [Float] {
        var out: [Float] = []
        var rng = SystemRandomNumberGenerator()
        for (seconds, talking) in parts {
            for i in 0..<Int(seconds * Double(sr)) {
                let fan = Float.random(in: -0.026...0.026, using: &rng)
                let syllable = max(0, sin(Float(i) / Float(sr) * 2 * .pi * 4))
                out.append(fan + (talking ? 0.07 * syllable * sin(Float(i) * 0.05) : 0))
            }
        }
        return out
    }

    @Test func cutsAtPausesOverAFan() throws {
        let audio = speechOverFan([(7, true), (0.6, false), (2, true)])
        let cut = try #require(AudioCapture.phraseCut(audio, from: 0, sampleRate: sr))
        #expect(abs(Double(cut) / Double(sr) - 7.3) < 0.2)
    }

    @Test func endOfSpeechOverAFanSkipsTheTailWait() {
        #expect(AudioCapture.endsInSilence(speechOverFan([(2, true), (0.4, false)]), sampleRate: sr))
        #expect(!AudioCapture.endsInSilence(speechOverFan([(2, true), (0.1, false), (0.15, true)]), sampleRate: sr))
    }
}
