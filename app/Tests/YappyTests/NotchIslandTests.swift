import Foundation
import CoreGraphics
import Testing
@testable import Yappy

@Suite("Notch island")
struct NotchIslandTests {
    @Test func measuresTheNotchBetweenTheMenuBarStrips() {
        let notch = NotchMetrics.measure(screenWidth: 1512, leftWidth: 663, rightWidth: 663, topInset: 32)
        #expect(notch == NotchMetrics(width: 186, height: 32))
    }

    @Test func noNotchWithoutATopInset() {
        #expect(NotchMetrics.measure(screenWidth: 1920, leftWidth: 960, rightWidth: 960, topInset: 0) == nil)
        #expect(NotchMetrics.measure(screenWidth: 1512, leftWidth: 756, rightWidth: 756, topInset: 32) == nil)
    }

    @Test func growsWingsWhileListeningAndDropsForWords() {
        let notch = NotchMetrics(width: 186, height: 32)
        let rest = IslandMode.rest
        let hold = IslandMode.listening(handsFree: false, text: "")
        let words = IslandMode.listening(handsFree: false, text: "hello there")
        let free = IslandMode.listening(handsFree: true, text: "")
        #expect(!rest.hasDrop && !hold.hasDrop)
        #expect(hold.width(around: notch) > rest.width(around: notch))
        #expect(words.hasDrop && words.width(around: notch) >= hold.width(around: notch))
        #expect(free.hasDrop)  // room for how to finish
        #expect(IslandMode.answer(question: "q", text: "", isDone: false).hasDrop)  // "Thinking…"
    }

    @Test func longTranscriptsKeepTheNewestWords() {
        let short = "Can we move the review to Thursday?"
        #expect(IslandMode.tail(short, lines: 4) == short)
        let long = (1...200).map { "w\($0)" }.joined(separator: " ")
        let kept = IslandMode.tail(long, lines: 4)
        #expect(kept.hasPrefix("…"))
        #expect(kept.hasSuffix("w200"))
        #expect(kept.count <= 4 * IslandMetrics.transcriptCharactersPerLine)
        #expect(!kept.dropFirst().hasPrefix(" "))  // starts on a whole word
    }

    @Test func sourcesShowTheirSite() {
        let site = { SourceChips.site(URL(string: $0)!) }
        #expect(site("https://en.wikipedia.org/wiki/X") == "wikipedia.org")
        #expect(site("https://www.bbc.co.uk/news") == "bbc.co.uk")
        #expect(site("https://swift.org/x") == "swift.org")
    }
}
