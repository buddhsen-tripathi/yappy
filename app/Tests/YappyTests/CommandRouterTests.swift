import Testing
@testable import Yappy

@Suite("CommandRouter (parity with commands.py)")
struct CommandRouterTests {
    struct Case: Decodable, CustomTestStringConvertible {
        let text: String
        let pauses: [Double]?
        let expect: ParsedJSON
        var testDescription: String { pauses == nil ? text : "\(text) \(pauses!)" }
    }

    static let cases: [Case] = (try? Fixture.load("router")) ?? []
    let router = CommandRouter()

    @Test func fixtureLoaded() { #expect(Self.cases.count > 100) }

    @Test(arguments: cases)
    func matchesReference(_ c: Case) {
        let parsed = router.parse(c.text, pauses: c.pauses)
        #expect(parsed.text == c.expect.text)
        #expect(parsed.json == c.expect.actions)
    }

    // Readable spot checks of the behaviours the app depends on.

    @Test func plainDictationPassesThrough() {
        let p = router.parse("Let's meet at noon.")
        #expect(p.text == "Let's meet at noon.")
        #expect(!p.isCommand)
    }

    @Test func trailingPressEnterAfterSentence() {
        let p = router.parse("See you tomorrow. Press enter.")
        #expect(p.text == "See you tomorrow")
        #expect(p.json == [ActionJSON(kind: "press_key", arg: "enter")])
    }

    /// Without timing, a trailing "press enter" is taken as a command; with no pause before it, it's text.
    @Test func inlineEnterWithoutPauseStaysText() {
        #expect(router.parse("To submit the form you just press enter.").isCommand)
        let p = router.parse("To submit the form you just press enter.", pauses: Array(repeating: 0, count: 8))
        #expect(p.text == "To submit the form you just press enter.")
        #expect(!p.isCommand)
    }

    @Test func wakeWordSearch() {
        let p = router.parse("Yappy, search the contract from logos.")
        #expect(p.json == [ActionJSON(kind: "search", arg: "the contract from logos")])
        #expect(p.text.isEmpty)
    }

    @Test func scratchThat() {
        #expect(router.parse("Scratch that.").json == [ActionJSON(kind: "delete_last", arg: "")])
    }
}
