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
        let rest = IslandMode.rest.size(around: notch)
        let hold = IslandMode.listening(handsFree: false, text: "").size(around: notch)
        let words = IslandMode.listening(handsFree: false, text: "hello there").size(around: notch)
        let free = IslandMode.listening(handsFree: true, text: "").size(around: notch)
        #expect(rest.height == notch.height)
        #expect(hold.height == notch.height && hold.width > rest.width)
        #expect(words.height > notch.height && words.width >= hold.width)
        #expect(free.height > notch.height)  // room for how to finish
    }

    @Test func answersGrowWithTheirTextUpToALimit() {
        let notch = NotchMetrics(width: 186, height: 32)
        let short = IslandMode.answer(question: "q", text: "Yes.", isDone: true).size(around: notch)
        let long = IslandMode.answer(question: "q", text: String(repeating: "word ", count: 60), isDone: true).size(around: notch)
        let huge = IslandMode.answer(question: "q", text: String(repeating: "word ", count: 600), isDone: true).size(around: notch)
        #expect(long.height > short.height)
        #expect(huge.height >= long.height)
        #expect(huge.height <= NotchIslandController.canvas.height)
    }
}
