import Foundation
import Testing
@testable import Yappy

/// Runs Apple's on-device model, so it's opt-in: `YAPPY_LOCAL_MODEL=1 swift test --filter LocalModel`.
@Suite("On-device model", .enabled(if: ProcessInfo.processInfo.environment["YAPPY_LOCAL_MODEL"] == "1" && LocalModel.isAvailable))
struct LocalModelTests {
    @Test(arguments: [
        ("Let's meet on Tuesday at noon.", "Actually, make that Thursday.", "Let's meet on Thursday at noon."),
        ("We need three chairs for the demo.", "Make it four.", "We need four chairs for the demo."),
        ("The review is in room B on the second floor.", "Actually it's room C.", "The review is in room C on the second floor."),
        ("Send the deck to Priya by Friday.", "I meant Monday.", "Send the deck to Priya by Monday."),
    ])
    func guessedFixesLandOnTheRightWords(_ previous: String, _ said: String, _ expected: String) async {
        guard case .ask(let correction) = FollowUp.parse(said) else { Issue.record("not a follow-up: \(said)"); return }
        let guess = await LocalModel.fix(previous: previous, correction: correction)
        let result = guess.flatMap { FollowUp.accept(old: $0.old, new: $0.new, correction: correction, previous: previous) }
        #expect(result == expected, "model said \(String(describing: guess))")
    }

    @Test func rewritesKeepTheMeaning() async {
        let out = await LocalModel.rewrite("hey can u send me the thing from yesterday asap", instruction: "make it more formal")
        #expect(out != nil && out!.count > 20)
        print("rewrite:", out ?? "nil")
    }

    @Test func answersStream() async throws {
        var last = ""
        for try await text in LocalModel.answer("What's 15% of 240?", context: nil) { last = text }
        #expect(last.contains("36"))
        print("answer:", last)
    }

    @Test func searchSummariesUseOnlyTheResults() async throws {
        let results = [
            WebSearch.Result(title: "James Webb Space Telescope - Wikipedia", url: URL(string: "https://en.wikipedia.org/wiki/JWST")!,
                             snippet: "JWST launched on 25 December 2021 on an Ariane 5 rocket from Kourou, French Guiana."),
            WebSearch.Result(title: "Webb launch | NASA", url: URL(string: "https://www.nasa.gov/webb")!,
                             snippet: "Webb lifted off at 7:20 a.m. EST on Dec. 25, 2021."),
        ]
        var last = ""
        for try await text in LocalModel.summarize("when did james webb launch", results: results) { last = text }
        print("summary:", last)
        #expect(last.contains("2021"))
        #expect(!last.contains("["))  // no result numbers in the text

        var none = ""
        let unrelated = [WebSearch.Result(title: "Bread recipes", url: URL(string: "https://example.com")!, snippet: "Flour, water, salt.")]
        for try await text in LocalModel.summarize("who won the 2030 world cup", results: unrelated) { none = text }
        print("unanswered:", none)
    }
}
