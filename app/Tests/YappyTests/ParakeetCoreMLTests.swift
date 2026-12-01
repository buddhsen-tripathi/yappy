import Foundation
import Testing
@testable import Yappy

/// Loads the shipping bundle and transcribes real clips; checks text, word timings and routing against
/// the Python CoreML reference, then measures warm latency. Skipped when the bundle isn't exported.
@Suite("ParakeetCoreML end to end", .serialized, .enabled(if: Fixture.bundle != nil, "exports/tier1_v1-coreml not found"))
struct ParakeetCoreMLTests {
    struct Golden: Decodable {
        let decoding: DecodingProfile
        let clips: [Clip]
    }
    struct Clip: Decodable, CustomTestStringConvertible {
        let clip: String
        let text: String
        let words: [WordJSON]
        let route: ParsedJSON
        var testDescription: String { URL(filePath: clip).lastPathComponent }
    }

    static let golden: Golden? = try? Fixture.load("transcripts")
    /// One engine for the suite: loading compiles the encoder for the Neural Engine.
    static let engine: ParakeetCoreML? = Fixture.bundle.flatMap { try? ParakeetCoreML(bundle: $0) }

    @Test func bundleMatchesFixtureProfile() throws {
        let bundle = try #require(Fixture.bundle)
        #expect(bundle.profile == Self.golden?.decoding)
        #expect(bundle.vocabulary.count == 8192)
    }

    @Test(arguments: golden?.clips ?? [])
    func transcribesLikeReference(_ clip: Clip) async throws {
        let engine = try #require(Self.engine)
        let audio = try Fixture.audio(clip.clip)
        let transcript = try await engine.transcribe(audio)
        #expect(transcript.text == clip.text)
        #expect(transcript.words.map(\.text) == clip.words.map(\.text))
        for (got, want) in zip(transcript.words, clip.words) {
            #expect(abs(got.start - want.start) < 1e-6 && abs(got.end - want.end) < 1e-6, "\(got) vs \(want)")
        }
        let routed = CommandRouter().route(transcript, audio: audio)
        #expect(routed.text == clip.route.text)
        #expect(routed.json == clip.route.actions)
    }

    @Test func warmLatency() async throws {
        let engine = try #require(Self.engine)
        let clip = try #require(Self.golden?.clips.first)
        let audio = try Fixture.audio(clip.clip)
        _ = try await engine.transcribe(audio)  // warm
        var best = Duration.seconds(1_000)
        for _ in 0..<3 {
            let start = ContinuousClock.now
            _ = try await engine.transcribe(audio)
            best = min(best, ContinuousClock.now - start)
        }
        let ms = best / .milliseconds(1)
        let seconds = Double(audio.count) / Double(AudioSpec.sampleRate)
        print("[latency] \(String(format: "%.1f", seconds)) s clip → \(String(format: "%.0f", ms)) ms warm (RTF \(String(format: "%.3f", ms / 1000 / seconds)))")
        #expect(ms < 1_500, "warm transcription took \(ms) ms")
    }
}
