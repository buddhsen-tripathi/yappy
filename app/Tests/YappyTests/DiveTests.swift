import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import Yappy

@Suite("Dive listening") struct UtteranceDetectorTests {
    private static let rate = AudioSpec.sampleRate

    private func noise(_ seconds: Double, _ level: Float) -> [Float] {
        var seed: UInt64 = 7
        return (0..<Int(seconds * Double(Self.rate))).map { _ in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return level * 1.7 * (Float(seed >> 40) / Float(1 << 23) - 1)
        }
    }

    /// Fed as the microphone does it, 60 ms at a time.
    private func events(_ audio: [Float]) -> [UtteranceDetector.Event] {
        var detector = UtteranceDetector(), out: [UtteranceDetector.Event] = []
        let step = Self.rate * 60 / 1000
        for from in stride(from: 0, to: audio.count, by: step) { out += detector.add(Array(audio[from..<min(audio.count, from + step)])) }
        return out
    }

    private func utterances(_ audio: [Float]) -> [Double] {
        events(audio).compactMap { if case .ended(let a) = $0, !a.isEmpty { Double(a.count) / Double(Self.rate) } else { nil } }
    }

    @Test func eachThingSaidIsOneUtterance() {
        let quiet = noise(1.5, 0.001), said = noise(1.2, 0.08)
        let found = utterances(quiet + said + quiet + said + quiet)
        #expect(found.count == 2)
        #expect(found.allSatisfy { $0 > 1.2 && $0 < 2.4 })
    }

    @Test func aShortBreathDoesNotEndIt() {
        let quiet = noise(1.5, 0.001), said = noise(0.8, 0.08)
        #expect(utterances(quiet + said + noise(0.45, 0.001) + said + quiet).count == 1)
    }

    @Test func aFanIsNotSpeech() {
        #expect(utterances(noise(6, 0.012)).isEmpty)
        #expect(utterances(noise(3, 0.012) + noise(1, 0.12) + noise(2, 0.012)).count == 1)
    }

    @Test func aClickIsNotSpeech() {
        #expect(utterances(noise(1.5, 0.001) + noise(0.06, 0.3) + noise(1.5, 0.001)).isEmpty)
    }

    /// Something loud that starts and never stops becomes the room, and speech over it is still heard.
    @Test func steadyNoiseBecomesTheRoom() {
        let audio = noise(1, 0.001) + noise(24, 0.02) + noise(1, 0.2) + noise(2, 0.02)
        #expect(utterances(audio).count == 1)
    }
}

@Suite("Dive words") struct DiveWordsTests {
    @Test(arguments: ["Yappy dive.", "Yappy, dive!", "Yappi die", "yappy drive", "Hey Yappy, dive", "Yappy dive in", "Yappy dives"])
    func startsDive(_ said: String) {
        #expect(CommandRouter(diveEnabled: true).parse(said).actions == [CommandAction(.dive)])
    }

    @Test func diveRequiresOptIn() {
        #expect(!Preferences().diveEnabled)
        #expect(!CommandRouter().parse("Yappy dive").actions.contains { $0.kind == .dive })
    }

    @Test func theFirstRequestCanComeWithIt() {
        #expect(CommandRouter(diveEnabled: true).parse("Yappy dive, open Safari").actions == [CommandAction(.dive, "open Safari")])
    }

    @Test(arguments: ["happy five", "Yappy dive into the details", "Yappy, drive me to work", "I love to dive", "Yappy, die Antwort", "Yappy, five times nine", "The yappy dog"])
    func doesNotStartDive(_ said: String) {
        #expect(!CommandRouter(diveEnabled: true).parse(said).actions.contains { $0.kind == .dive })
    }

    @Test func correctionRequiresTheSameFieldAndVerbatimText() {
        let field = ScreenElement(ax: AXUIElementCreateApplication(1))
        let other = ScreenElement(ax: AXUIElementCreateApplication(2))
        let observed = FocusContext(field: field, textBeforeCaret: "Meet Thursday")
        #expect(observed.stillContains(" Thursday", in: field))
        #expect(!observed.stillContains(" Thursday", in: other))
        #expect(!observed.stillContains("  Thursday", in: field))
        #expect(!FocusContext(field: field).stillContains("Thursday", in: field))
        #expect(!FocusContext.empty.stillContains("", in: nil))
    }

    @Test func confirmationBelongsToOnePrompt() {
        let prompt = UUID()
        #expect(DiveWords.response("yes", prompt: prompt, spokenDuring: nil) == .ignore)
        #expect(DiveWords.response("yes", prompt: prompt, spokenDuring: UUID()) == .ignore)
        #expect(DiveWords.response("click send", prompt: nil, spokenDuring: prompt) == .ignore)
        #expect(DiveWords.response("Yes, please!", prompt: prompt, spokenDuring: prompt) == .approve)
        for answer in ["okay", "yes no", "right", "click send", "no"] {
            #expect(DiveWords.response(answer, prompt: prompt, spokenDuring: prompt) == .decline)
        }
        for stop in ["stop", "stop listening", "end dive"] {
            #expect(DiveWords.response(stop, prompt: prompt, spokenDuring: nil) == .end)
        }
    }

    @Test func controlsCountOnlyAlone() {
        #expect(DiveWords.control("Stop.") == .stop)
        #expect(DiveWords.control("I’m done") == .end)
        #expect(DiveWords.control("Yes, please.") == .yes)
        #expect(DiveWords.control("No!") == .no)
        #expect(DiveWords.control("Never mind.") == .forget)
        #expect(DiveWords.control("Clear the drawings") == .clear)
        #expect(DiveWords.control("Stop the video") == nil)
        #expect(DiveWords.control("Clear the list") == nil)
        #expect(DiveWords.control("") == nil)
    }

    @Test func whatIsRisky() {
        func item(_ name: String) -> ScreenItem { ScreenItem(kind: .button, name: name) }
        for name in ["Move to Trash", "Empty Trash…", "Send", "Log Out", "Delete “Budget”", "Pay now", "Don’t Save", "Shut Down…", "Quit Finder"] {
            #expect(DiveWords.isRisky(item(name)), "\(name)")
        }
        for name in ["New Folder", "as List", "Show Path Bar", "Back", "Sender", "Bold"] { #expect(!DiveWords.isRisky(item(name)), "\(name)") }
        #expect(DiveWords.isPrivate("Password") && DiveWords.isPrivate("Card number") && !DiveWords.isPrivate("Search"))
    }
}

@Suite("Dive drawing") struct DiveDrawingTests {
    @Test func notesStayOnScreenAndOffTheControl() {
        let screen = CGSize(width: 1440, height: 900), note = CGSize(width: 220, height: 40)
        for x in stride(from: 0.0, through: 1400, by: 100) {
            for y in stride(from: 0.0, through: 870, by: 30) {
                let control = CGRect(x: x, y: y, width: 40, height: 24), layout = DiveMarkLayout(around: control, note: note, in: screen)
                #expect(CGRect(origin: .zero, size: screen).contains(layout.bubble), "\(control)")
                #expect(!layout.bubble.intersects(layout.loop), "\(control)")
            }
        }
    }

    @Test func theCursorIsNeverSlow() {
        #expect(DiveCanvas.duration(from: .zero, to: CGPoint(x: 5000, y: 3000)) <= 0.75)
        #expect(DiveCanvas.duration(from: .zero, to: .zero) >= 0.2)
    }

    @MainActor @Test func onlyDiveCanFollowARequest() {
        let state = AppState()
        #expect(state.transition(to: .diving))
        #expect(!state.transition(to: .listening))  // a dictation can't start inside it
        #expect(state.transition(to: .idle))
    }
}

/// Prints what Yappy Dive hears in recorded sessions, cut up as it would cut them:
/// `YAPPY_DIVE_CLIPS=<folder of 16 kHz WAVs> swift test --filter DiveSpeechTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["YAPPY_DIVE_CLIPS"] != nil && Fixture.bundle != nil))
struct DiveSpeechTests {
    @Test func sessions() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["YAPPY_DIVE_CLIPS"]!)
        let engine = try ParakeetCoreML(bundle: #require(Fixture.bundle))
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wav" }.sorted { $0.path < $1.path }
        for file in files {
            print("[dive] \(file.lastPathComponent)")
            let audio = try Fixture.audio(file.path)
            var detector = UtteranceDetector()
            for start in stride(from: 0, to: audio.count, by: 960) {
                for case .ended(let said) in detector.add(Array(audio[start..<min(start + 960, audio.count)])) where !said.isEmpty {
                    let text = try await engine.transcribe(said).text
                    let first = CommandRouter(diveEnabled: true).parse(text).actions.first?.kind
                    print("[dive]   \(text) → \(first == .dive ? "STARTS" : DiveWords.control(DiveWords.withoutWake(text)).map { "\($0)" } ?? "")")
                }
            }
        }
    }
}
