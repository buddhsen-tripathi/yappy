import Foundation
import Testing
@testable import Yappy

@Suite("Learning from fixes")
struct EditLearnerTests {
    typealias L = EditLearner

    func fix(_ original: String, _ edited: String) -> Correction? {
        L.correction(original: L.words(original), edited: L.words(edited))
    }

    @Test func shortMisheardSpansAreLearned() {
        #expect(fix("ship the grog port build tonight", "ship the Grok Bot build tonight")
                == Correction(heard: "grog port", meant: "Grok Bot"))
        #expect(fix("deploy it to cuban at ease today", "deploy it to Kubernetes today")
                == Correction(heard: "cuban at ease", meant: "Kubernetes"))
        // Punctuation around the span stays out of the term.
        #expect(fix("talk to a mod.", "talk to Ahmad.") == Correction(heard: "a mod", meant: "Ahmad"))
        // Casing alone is worth learning.
        #expect(fix("open notion please", "open Notion please") == Correction(heard: "notion", meant: "Notion"))
    }

    @Test func rewritesAndAdditionsAreNot() {
        #expect(fix("hello there", "hello there") == nil)
        #expect(fix("send it now", "send it now, thanks a lot") == nil)  // added words
        #expect(fix("send it now", "send it") == nil)  // deleted words
        #expect(fix("great work on the launch", "great work on the launch!") == nil)  // punctuation only
        #expect(fix("let's meet on monday", "let's meet on friday") == nil)  // a different thought
        #expect(fix("one two three four five", "six seven eight nine ten") == nil)  // too long
    }

    @Test func fieldDiffFindsThePastedSpan() {
        // Pasted at the end.
        #expect(L.correction(before: "Notes: ", after: "Notes: ship the Grok Bot build", inserted: "ship the grog port build")
                == Correction(heard: "grog port", meant: "Grok Bot"))
        // Pasted in the middle of existing text.
        #expect(L.correction(before: "Hi team, see you", after: "Hi team, ask Ahmad see you", inserted: "ask a mod")
                == Correction(heard: "a mod", meant: "Ahmad"))
        // Untouched paste.
        #expect(L.correction(before: "x ", after: "x hello world", inserted: "hello world") == nil)
        // Kept typing afterwards: not a fix.
        #expect(L.correction(before: "", after: "hello world and more words here", inserted: "hello world") == nil)
    }

    @Test func applyingSwapsTheSpan() {
        #expect(L.applying(Correction(heard: "grog port", meant: "Grok Bot"), to: "ship grog port now") == "ship Grok Bot now")
    }

    @Test @MainActor func aFixJoinsTheVocabularyAndTheLog() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yappy-learn-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PreferencesStore(url: folder.appending(path: "prefs.json"))
        let clips = ClipStore(directory: folder.appending(path: "clips"))
        let id = UUID()
        try clips.save([0.1, 0.2], sampleRate: 16_000, id: id)
        let learner = EditLearner(store: store, clips: clips, logURL: folder.appending(path: "corrections.jsonl"))

        let learned = learner.learnFromFix(original: "ship the grog port build", corrected: "ship the Grok Bot build", dictation: id)
        #expect(learned == Correction(heard: "grog port", meant: "Grok Bot"))
        #expect(store.prefs.vocabulary.contains { $0.text == "Grok Bot" && $0.isLearned && $0.isEnabled })
        #expect(store.prefs.keyterms(for: nil).keys.contains { $0.localizedCaseInsensitiveContains("grok bot") })

        // Learning the same term again doesn't duplicate it; a rewrite is logged but teaches nothing.
        learner.learnFromFix(original: "grog port is up", corrected: "Grok Bot is up", dictation: UUID())
        learner.learnFromFix(original: "see you monday", corrected: "see you on friday instead", dictation: UUID())
        #expect(store.prefs.vocabulary.filter { $0.text == "Grok Bot" }.count == 1)

        let lines = try String(contentsOf: learner.logURL, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 3)
        let first = try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any]
        #expect(first?["original"] as? String == "ship the grog port build")
        #expect(first?["corrected"] as? String == "ship the Grok Bot build")
        #expect(first?["meant"] as? String == "Grok Bot")
        #expect((first?["audioClip"] as? String)?.hasSuffix("\(id.uuidString).wav") == true)
        let third = try JSONSerialization.jsonObject(with: Data(lines[2].utf8)) as? [String: Any]
        #expect(third?["meant"] == nil)
        #expect(third?["audioClip"] == nil)
    }

    @Test func oldVocabularyDecodesAsHandAdded() throws {
        let json = #"{"vocabulary": [{"id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "text": "Logos", "isEnabled": false}]}"#
        let prefs = try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))
        #expect(prefs.vocabulary.first?.text == "Logos")
        #expect(prefs.vocabulary.first?.isEnabled == false)
        #expect(prefs.vocabulary.first?.isLearned == false)
        #expect(prefs.learnFromEdits)
    }
}
