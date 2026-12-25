import Foundation

/// The decision model's tokenizer: lowercase words without accents, split into the longest pieces its
/// vocabulary has.
struct WordPiece: Sendable {
    private let known: [String: Int32]
    private let unknown: Int32, start: Int32, end: Int32

    init?(vocabulary url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var ids: [String: Int32] = [:]
        for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() where !line.isEmpty {
            ids[String(line)] = Int32(i)
        }
        guard let unknown = ids["[UNK]"], let start = ids["[CLS]"], let end = ids["[SEP]"] else { return nil }
        (known, self.unknown, self.start, self.end) = (ids, unknown, start, end)
    }

    /// The pieces of `text`, at most `limit` with the start and end marks.
    func ids(_ text: String, limit: Int) -> [Int32] {
        ([start] + Self.words(text).flatMap(split)).prefix(max(1, limit - 1)) + [end]
    }

    private static func words(_ text: String) -> [[Unicode.Scalar]] {
        var words: [[Unicode.Scalar]] = [], current: [Unicode.Scalar] = []
        func finish() { if !current.isEmpty { words.append(current); current = [] } }
        for scalar in text.lowercased().decomposedStringWithCanonicalMapping.unicodeScalars {
            let p = scalar.properties
            if scalar == "\u{FFFD}" || scalar.value < 32 && !["\t", "\n", "\r"].contains(scalar) || scalar.value == 0x85 { continue }
            if p.isWhitespace { finish(); continue }
            switch p.generalCategory {
            case .nonspacingMark, .control, .format, .privateUse, .surrogate, .unassigned: continue
            default: break
            }
            if isPunctuation(scalar) || isIdeograph(scalar) {
                finish()
                words.append([scalar])
            } else {
                current.append(scalar)
            }
        }
        finish()
        return words
    }

    private func split(_ word: [Unicode.Scalar]) -> [Int32] {
        guard word.count <= 100 else { return [unknown] }
        var out: [Int32] = [], from = 0
        while from < word.count {
            var to = word.count, found: Int32?
            while to > from {
                var piece = String.UnicodeScalarView()
                piece.append(contentsOf: word[from..<to])
                if let id = known[(from > 0 ? "##" : "") + String(piece)] { found = id; break }
                to -= 1
            }
            guard let found else { return [unknown] }
            out.append(found)
            from = to
        }
        return out
    }

    private static func isPunctuation(_ s: Unicode.Scalar) -> Bool {
        if s.isASCII { return s.value > 32 && s.value < 127 && !s.properties.isAlphabetic && !("0"..."9").contains(s) }
        switch s.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
             .finalPunctuation, .otherPunctuation: return true
        default: return false
        }
    }

    private static func isIdeograph(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x20000...0x2A6DF, 0x2A700...0x2CEAF, 0xF900...0xFAFF: true
        default: false
        }
    }
}
