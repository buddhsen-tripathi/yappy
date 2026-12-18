import Foundation

/// A language the user can add next to English, and the letters it writes.
///
/// The model is multilingual and picks the language itself. Yappy keeps it on the languages the user
/// speaks by penalizing any non-ASCII character outside their letters, so a heavy accent doesn't
/// switch English into another script. Offered: the languages yappy-0.1-beta gets under 15% of
/// words wrong on FLEURS (`results/languages/report.md`). Letters mirror `src/yappy/languages.py`.
struct SpokenLanguage: Identifiable, Hashable, Sendable {
    let code: String
    let name: String
    /// Non-ASCII lower-case letters and marks; upper-case forms are derived.
    let letters: String

    var id: String { code }

    private static let cyrillic = "абвгдежзийклмнопрстуфхцчшщъыьэюя"

    static let all: [SpokenLanguage] = [
        .init(code: "bg", name: "Bulgarian", letters: cyrillic + "ѝ"),
        .init(code: "hr", name: "Croatian", letters: "čćđšž"),
        .init(code: "nl", name: "Dutch", letters: "éëïóöüáèê"),
        .init(code: "fi", name: "Finnish", letters: "äöåšž"),
        .init(code: "fr", name: "French", letters: "àâæçéèêëîïôœùûüÿ«»"),
        .init(code: "de", name: "German", letters: "äöüß„“"),
        .init(code: "it", name: "Italian", letters: "àèéìíîòóùú"),
        .init(code: "pl", name: "Polish", letters: "ąćęłńóśźż"),
        .init(code: "pt", name: "Portuguese", letters: "áâãàçéêíóôõú"),
        .init(code: "ru", name: "Russian", letters: cyrillic + "ё"),
        .init(code: "sk", name: "Slovak", letters: "áäčďéíĺľňóôŕšťúýž"),
        .init(code: "es", name: "Spanish", letters: "áéíñóúü¿¡"),
        .init(code: "uk", name: "Ukrainian", letters: "абвгґдеєжзиіїйклмнопрстуфхцчшщьюя"),
    ]

    static let byCode = Dictionary(uniqueKeysWithValues: all.map { ($0.code, $0) })

    /// Its letters in both cases.
    var allowed: Set<Unicode.Scalar> {
        Set((letters + letters.uppercased()).unicodeScalars)
    }

    /// The non-ASCII characters allowed when the user speaks English plus `codes`.
    static func allowed(_ codes: [String]) -> Set<Unicode.Scalar> {
        codes.compactMap { byCode[$0] }.reduce(into: []) { $0.formUnion($1.allowed) }
    }
}
