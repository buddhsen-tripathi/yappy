import Testing
@testable import Yappy

@Suite("Follow-up corrections")
struct FollowUpTests {
    @Test(arguments: [
        ("change laptop to charger", FollowUp.replace(old: "laptop", new: "charger")),
        ("Replace Maria with Mariam.", .replace(old: "Maria", new: "Mariam")),
        ("Sorry, Mariam not Maria.", .replace(old: "Maria", new: "Mariam")),
        ("Thursday, not Tuesday.", .replace(old: "Tuesday", new: "Thursday")),
        ("Make it four instead of three.", .replace(old: "three", new: "four")),
        ("Actually, make that Thursday.", .ask("Actually make that Thursday")),
        ("Make it four.", .ask("Make it four")),
        ("Actually it's room C.", .ask("Actually it's room C")),
        ("Make it shorter.", .rewrite("Make it shorter")),
        ("Make that a bit more formal.", .rewrite("Make that a bit more formal")),
        ("Make it sound friendlier.", .rewrite("Make it sound friendlier")),
    ])
    func recognisesCorrections(_ said: String, _ expected: FollowUp) {
        #expect(FollowUp.parse(said) == expected)
    }

    @Test(arguments: [
        "Actually, I can't make it this week.",
        "Sorry for the delay on this one.",
        "No blockers so far, everything looks good.",
        "Actually, let's just do it over email.",
        "I do not agree with this at all, to be honest.",
        "See you tomorrow.",
        "Sorry, I'm late.",
        "No problem.",
        "Make it happen by Friday, please, if you can.",
        "Actually I can come.",
        "Actually, we should wait.",
        "Make it so.",
    ])
    func newTextIsNotACorrection(_ said: String) {
        #expect(FollowUp.parse(said) == nil)
    }

    @Test func appliesSmallChangesOnly() {
        let previous = "Let's meet on Tuesday at noon."
        #expect(FollowUp.apply(old: "Tuesday", new: "Thursday", to: previous) == "Let's meet on Thursday at noon.")
        #expect(FollowUp.apply(old: "tuesday", new: "Thursday", to: previous) == "Let's meet on Thursday at noon.")
        #expect(FollowUp.apply(old: "Friday", new: "Thursday", to: previous) == nil)  // not in the text
        #expect(FollowUp.apply(old: "Tuesday", new: "Tuesday", to: previous) == nil)  // no change
        #expect(FollowUp.apply(old: "Let's meet on Tuesday at", new: "x", to: previous) == nil)  // most of it
        #expect(FollowUp.apply(old: "art", new: "end", to: "Let's start now") == nil)  // part of a word
    }

    @Test func modelSuggestionsMustUseWordsThatWereSaid() {
        let previous = "We need three chairs for the demo."
        #expect(FollowUp.accept(old: "three chairs", new: "four chairs", correction: "make it four", previous: previous)
            == "We need four chairs for the demo.")
        #expect(FollowUp.accept(old: "three", new: "five", correction: "make it four", previous: previous) == nil)
        // A whole new sentence for one word isn't a fix.
        #expect(FollowUp.accept(old: "three", new: "four chairs and a table too", correction: "make it four chairs and a table too",
                                previous: previous) == nil)
    }
}

@Suite("Changing typed text") @MainActor
struct TailEditTests {
    @Test func backspacesOnlyOverWhatChanges() {
        let edit = TextInjector.tailEdit(from: " Let's meet on Tuesday at noon.", to: " Let's meet on Thursday at noon.")
        #expect(edit.delete == "uesday at noon.".count)
        #expect(edit.insert == "hursday at noon.")
        #expect(TextInjector.tailEdit(from: "same", to: "same") == (0, ""))
        #expect(TextInjector.tailEdit(from: "abc", to: "") == (3, ""))
    }

    @Test func answersStayLongEnoughToRead() {
        #expect(DictationController.readingTime("Yes.") == .seconds(5 + 4.0 / 18))
        #expect(DictationController.readingTime(String(repeating: "a", count: 5000)) == .seconds(30))
    }

    @Test func searchesTheWebForWhatWasSaid() {
        #expect(DictationController.searchURL("the invoice from Logos & co")?.absoluteString
            == "https://www.google.com/search?q=the%20invoice%20from%20Logos%20%26%20co")
    }

    @Test func undoConfirmsWithANewBadge() {
        #expect(AppState.allows(from: .acting(ActionBadge(symbol: "a", label: "Fixed", canUndo: true)),
                                to: .acting(ActionBadge(symbol: "b", label: "Put back"))))
    }
}
