import Foundation
import Testing
@testable import Yappy

@Suite("Pill")
struct PillTests {
    @Test func silenceStillReadsAsAY() {
        let quiet = VocalBarsMeter.targets([])
        #expect(quiet == VocalBarsMeter.quiet)
        // Arms long enough to reach past the stem's top; stem planted.
        #expect(YWaveShape.bar(1, scale: quiet[1]).maxY > YWaveShape.bar(2, scale: quiet[2]).minY)
        #expect(quiet[0] == quiet[4] && quiet[1] == quiet[3])
    }

    @Test func voiceGrowsOuterBarsMostAndStemLeast() {
        let loud = VocalBarsMeter.targets(Array(repeating: 0.3, count: 8))  // about -10 dBFS: full voice
        let quiet = VocalBarsMeter.quiet
        let growth = (0..<5).map { loud[$0] - quiet[$0] }
        #expect(growth[0] > growth[1] && growth[1] > growth[2] && growth[2] > 0)
        for i in 0..<5 { #expect(YWaveShape.bar(i, scale: loud[i]).maxY <= 100) }
    }

    @Test func barsRippleFromTheNewestSample() {
        var levels = Array(repeating: Float(0), count: 8)
        levels[levels.count - 1] = 0.3  // only the newest sample is loud
        let scales = VocalBarsMeter.targets(levels)
        #expect(scales[2] > VocalBarsMeter.quiet[2])  // the stem hears it first
        #expect(scales[0] == VocalBarsMeter.quiet[0] && scales[4] == VocalBarsMeter.quiet[4])
    }

    @Test func shimmerSweepsLeftToRight() {
        let base = Date(timeIntervalSinceReferenceDate: 0)
        func brightest(_ t: Double) -> Int {
            let (_, b) = VocalBarsShimmer.frame(at: base.addingTimeInterval(t * VocalBarsShimmer.period))
            return b.indices.max { b[$0] < b[$1] }!
        }
        #expect(brightest(0.25) < brightest(0.5))
        #expect(brightest(0.5) < brightest(0.75))
        let (scales, brightness) = VocalBarsShimmer.frame(at: base)
        #expect(scales.count == 5 && brightness.allSatisfy { (0.35...1).contains($0) })
    }

    @Test func modesFollowThePhase() {
        #expect(PillMode(phase: .idle, handsFree: false, showAlways: false) == .hidden)
        #expect(PillMode(phase: .idle, handsFree: false, showAlways: true) == .resting)
        #expect(PillMode(phase: .listening, handsFree: true, showAlways: false) == .listening(handsFree: true))
        #expect(PillMode(phase: .transcribing, handsFree: false, showAlways: false) == .transcribing)
        if case .badge(_, "Oops", true) = PillMode(phase: .error("Oops"), handsFree: false, showAlways: false) {} else {
            Issue.record("errors show as a warning badge")
        }
        #expect(HotkeyMonitor.Trigger.leftOption.glyph == "⌥" && HotkeyMonitor.Trigger.fn.glyph == "fn")
    }
}
