import Foundation
import Testing
@testable import Yappy

@Suite("PhraseBooster (parity with parakeet_mlx boosting)", .enabled(if: Fixture.bundle != nil, "model bundle not exported"))
struct PhraseBoosterTests {
    struct Golden: Decodable {
        let candidates: [Int]
        let profiles: [String: Profile]
    }
    struct Profile: Decodable {
        let keyterms: [String: Double]
        let english_only: Bool
        let sequences: [Sequence]
    }
    struct Sequence: Decodable {
        let phrase: String
        let tokens: [Int]
        let deltas: [[Double]]
    }

    static let golden: Golden? = try? Fixture.load("boost")
    let vocabulary = Fixture.bundle?.vocabulary ?? []

    @Test(arguments: ["finetuned", "base", "english_only", "phrases_only"])
    func deltasMatchReference(profileName: String) throws {
        let golden = try #require(Self.golden)
        let profile = try #require(golden.profiles[profileName])
        let booster = PhraseBooster(keyterms: profile.keyterms, vocabulary: vocabulary, englishOnly: profile.english_only)
        for seq in profile.sequences {
            var state = booster?.start
            var mismatches: [String] = []
            for (step, token) in seq.tokens.enumerated() {
                for (j, candidate) in golden.candidates.enumerated() {
                    let got = state.flatMap { booster?.advance($0, token: candidate).1 } ?? 0
                    let want = seq.deltas[step][j]
                    if abs(got - want) > 2e-6 { mismatches.append("step \(step) cand \(candidate) '\(vocabulary[candidate])': \(got) vs \(want)") }
                }
                state = state.flatMap { booster?.advance($0, token: token).0 }
            }
            #expect(mismatches.isEmpty, "\(profileName) '\(seq.phrase)': \(mismatches.count) differ\n\(mismatches.prefix(10).joined(separator: "\n"))")
        }
    }

    @Test func finetunedProfileDropsWakeBoost() {
        let terms = Keyterms.applying(DecodingProfile(wakeWeight: 0, commandWeight: 3))
        #expect(terms["Yappy"] == nil && terms["yappy"] == nil)
        #expect(terms["press enter"] == 3)
    }

    @Test func appNamesAreBoostedOnlyAfterTheWakeWord() throws {
        let vocabulary = ["▁Yappy", ",", "▁open", "▁Obsidian", "▁I", "▁love", "▁hey"]
        let booster = try #require(PhraseBooster(keyterms: [:], vocabulary: vocabulary, englishOnly: false,
                                                 afterWake: ["Obsidian": 4]))
        func lastStep(_ tokens: [String]) -> Double {
            var state = booster.start, weight = 0.0
            for token in tokens { (state, weight) = booster.advance(state, token: vocabulary.firstIndex(of: token)!) }
            return weight
        }
        #expect(lastStep(["▁Yappy", ",", "▁open", "▁Obsidian"]) > 0)
        #expect(lastStep(["▁hey", "▁Yappy", ",", "▁open", "▁Obsidian"]) > 0)
        #expect(lastStep(["▁I", "▁love", "▁Obsidian"]) == 0)  // dictation is left alone
    }

    @Test func appNamesAreSaidTheWayPeopleSayThem() {
        let names = Keyterms.appNames(["zoom.us", "Slack", "1"])
        #expect(names["zoom"] == Keyterms.appNameWeight)
        #expect(names["Slack"] == Keyterms.appNameWeight)
        #expect(names["1"] == nil)
    }
}
