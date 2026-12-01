import Testing
@testable import Yappy

@Suite("Phonetics (parity with jellyfish / rapidfuzz)")
struct PhoneticsTests {
    struct Golden: Decodable {
        let metaphone: [String: String]
        let phon_key: [String: String]
        let jaro_winkler: [[Value]]
        let levenshtein: [[Value]]
        let wake_strength: [String: Int]
    }

    /// A `[string, string, number]` triple element.
    enum Value: Decodable {
        case text(String), number(Double)
        init(from decoder: any Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) { self = .text(s) } else { self = .number(try c.decode(Double.self)) }
        }
        var text: String { if case .text(let s) = self { s } else { "" } }
        var number: Double { if case .number(let d) = self { d } else { .nan } }
    }

    let golden: Golden = try! Fixture.load("phonetics")

    @Test func metaphoneMatchesReference() {
        let wrong = golden.metaphone.filter { Phonetics.metaphone($0.key) != $0.value }
            .map { "\($0.key): got \(Phonetics.metaphone($0.key)), want \($0.value)" }.sorted()
        #expect(wrong.isEmpty, "\(wrong.count)/\(golden.metaphone.count) differ:\n\(wrong.prefix(25).joined(separator: "\n"))")
    }

    @Test func phoneticKeyMatchesReference() {
        let wrong = golden.phon_key.filter { CommandRouter.phoneticKey($0.key) != $0.value }.map(\.key).sorted()
        #expect(wrong.isEmpty, "differ: \(wrong.prefix(25))")
    }

    @Test func jaroWinklerMatchesReference() {
        for row in golden.jaro_winkler {
            let got = Phonetics.jaroWinkler(row[0].text, row[1].text)
            #expect(abs(got - row[2].number) < 1e-9, "\(row[0].text) ~ \(row[1].text): \(got) vs \(row[2].number)")
        }
    }

    @Test func levenshteinMatchesReference() {
        for row in golden.levenshtein {
            #expect(Phonetics.levenshtein(row[0].text, row[1].text) == Int(row[2].number), "\(row[0].text) ~ \(row[1].text)")
        }
    }

    @Test func wakeStrengthMatchesReference() {
        let wrong = golden.wake_strength.filter { CommandRouter.wakeStrength($0.key) != $0.value }
            .map { "\($0.key): got \(CommandRouter.wakeStrength($0.key)), want \($0.value)" }.sorted()
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
    }

    @Test(arguments: [("martha", "marhta", 0.9611), ("dwayne", "duane", 0.84), ("yappy", "yappy", 1.0)])
    func jaroWinklerKnownValues(a: String, b: String, expected: Double) {
        #expect(abs(Phonetics.jaroWinkler(a, b) - expected) < 1e-3)
    }

    @Test func levenshteinKnownValues() {
        #expect(Phonetics.levenshtein("kitten", "sitting") == 3)
        #expect(Phonetics.levenshtein("", "abc") == 3)
        #expect(Phonetics.levenshtein("same", "same") == 0)
    }
}
