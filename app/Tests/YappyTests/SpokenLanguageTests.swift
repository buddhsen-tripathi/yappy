import Foundation
import Testing
@testable import Yappy

@Suite("Spoken languages")
struct SpokenLanguageTests {
    /// A toy vocabulary: an English piece and a Spanish one.
    let vocabulary = ["▁a", "ñ"]

    @Test func englishAlonePenalizesOtherLetters() throws {
        let booster = try #require(PhraseBooster(keyterms: [:], vocabulary: vocabulary, englishOnly: true))
        #expect(booster.advance(booster.start, token: 0).1 == 0)
        #expect(booster.advance(booster.start, token: 1).1 == -PhraseBooster.nonEnglishPenalty)
    }

    @Test func anAddedLanguageAllowsItsLetters() throws {
        let allowed = SpokenLanguage.allowed(["es"])
        #expect(allowed.contains("ñ") && allowed.contains("Ñ") && !allowed.contains("ß"))
        let booster = try #require(PhraseBooster(keyterms: [:], vocabulary: vocabulary, englishOnly: true, allowed: allowed))
        #expect(booster.advance(booster.start, token: 1).1 == 0)
    }

    @Test func preferencesKeepKnownLanguagesAndMigrateEnglishOnly() throws {
        let decode = { (json: String) in try JSONDecoder().decode(Preferences.self, from: Data(json.utf8)) }
        #expect(try decode("{}").languages.isEmpty)
        #expect(try decode(#"{"languages": ["es", "xx"]}"#).languages == ["es"])
        // "English only" switched off before languages existed: every offered language is added.
        #expect(try decode(#"{"englishOnly": false}"#).languages.count == SpokenLanguage.all.count)
        #expect(try decode(#"{"englishOnly": true}"#).languages.isEmpty)
        let config = try decode(#"{"languages": ["de"]}"#).boostConfig(for: nil)
        #expect(config.englishOnly && config.allowed.contains("ß"))
    }
}
