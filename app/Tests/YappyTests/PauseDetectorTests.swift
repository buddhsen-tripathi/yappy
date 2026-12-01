import Foundation
import Testing
@testable import Yappy

@Suite("PauseDetector (parity with pauses.py)")
struct PauseDetectorTests {
    struct Segment: Decodable { let sec: Double; let freq: Double; let amp: Double }
    struct Case: Decodable, CustomTestStringConvertible {
        let segments: [Segment]
        let words: [WordJSON]
        let pauses: [Double]
        var testDescription: String { words.map(\.text).joined(separator: " ") }
    }

    static let cases: [Case] = (try? Fixture.load("pauses")) ?? []

    /// Same synthesis as the generator: each segment's sine starts at phase 0, float64 then float32.
    static func synth(_ segments: [Segment]) -> [Float] {
        segments.flatMap { seg in
            (0..<Int(Double(AudioSpec.sampleRate) * seg.sec)).map { i in
                Float(seg.amp * sin(2 * .pi * seg.freq * Double(i) / Double(AudioSpec.sampleRate)))
            }
        }
    }

    @Test func fixtureLoaded() { #expect(Self.cases.count == 4) }

    @Test(arguments: cases)
    func matchesReference(_ c: Case) {
        let got = PauseDetector.pausesBefore(c.words.map(\.word), audio: Self.synth(c.segments))
        #expect(got.count == c.pauses.count)
        for (g, want) in zip(got, c.pauses) { #expect(abs(g - want) < 1e-6, "got \(got), want \(c.pauses)") }
    }

    @Test func noWordsMatchesReference() {
        #expect(PauseDetector.pausesBefore([], audio: [Float](repeating: 0, count: 16_000)) == [0])  // as pauses.py
    }

    @Test func percentileIsNumpyLinear() {
        let v = [1.0, 2, 3, 4, 5]
        #expect(PauseDetector.percentile(v, 90) == 4.6)
        #expect(PauseDetector.percentile(v, 10) == 1.4)
    }
}
