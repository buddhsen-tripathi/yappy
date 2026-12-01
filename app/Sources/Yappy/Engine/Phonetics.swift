import Foundation

/// Fuzzy word matching for the command router: metaphone (as `jellyfish.metaphone`),
/// Jaro-Winkler (as `rapidfuzz.distance.JaroWinkler`) and Levenshtein distance.
/// Checked against the Python reference in Tests/YappyTests/Fixtures/phonetics.json.
enum Phonetics {
    // MARK: Metaphone

    static func metaphone(_ word: String) -> String {
        var s = Array(word.lowercased().decomposedStringWithCompatibilityMapping)
        if s.count >= 2, ["kn", "gn", "pn", "wr", "ae"].contains(String(s[0...1])) {
            s.removeFirst()
        }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
        func at(_ k: Int) -> Character? { k < s.count ? s[k] : nil }
        func isIn(_ c: Character?, _ set: String) -> Bool { c.map(set.contains) ?? false }

        var out: [Character] = []
        var i = 0
        while i < s.count {
            let c = s[i], next = at(i + 1), nextnext = at(i + 2)
            // Skip doubled letters, except "cc".
            if c == next && c != "c" {
                i += 1
                continue
            }
            switch c {
            case "a", "e", "i", "o", "u":
                if i == 0 || s[i - 1] == " " { out.append(c) }
            case "b":
                if !(i > 0 && s[i - 1] == "m" && next == nil) { out.append("b") }
            case "c":
                if (next == "i" && nextnext == "a") || next == "h" {
                    out.append("x"); i += 1
                } else if isIn(next, "iey") {
                    out.append("s"); i += 1
                } else {
                    out.append("k")
                }
            case "d":
                if next == "g" && isIn(nextnext, "iey") {
                    out.append("j"); i += 2
                } else {
                    out.append("t")
                }
            case "f", "j", "l", "m", "n", "r":
                out.append(c)
            case "g":
                if isIn(next, "iey") {
                    out.append("j")
                } else if next == "h" && !(nextnext.map(vowels.contains) ?? false) {
                    i += 1
                } else if next == "n" && nextnext == nil {
                    i += 1
                } else {
                    out.append("k")
                }
            case "h":
                if i == 0 || (next.map(vowels.contains) ?? false) || !vowels.contains(s[i - 1]) {
                    out.append("h")
                }
            case "k":
                if i == 0 || s[i - 1] != "c" { out.append("k") }
            case "p":
                if next == "h" {
                    out.append("f"); i += 1
                } else {
                    out.append("p")
                }
            case "q":
                out.append("k")
            case "s":
                if next == "h" {
                    out.append("x"); i += 1
                } else if next == "i" && isIn(nextnext, "oa") {
                    out.append("x"); i += 2
                } else {
                    out.append("s")
                }
            case "t":
                if next == "i" && isIn(nextnext, "oa") {
                    out.append("x")
                } else if next == "h" {
                    out.append("0"); i += 1
                } else if next != "c" || nextnext != "h" {
                    out.append("t")
                }
            case "v":
                out.append("f")
            case "w":
                if i == 0 && next == "h" {
                    i += 1; out.append("w")
                } else if next.map(vowels.contains) ?? false {
                    out.append("w")
                }
            case "x":
                if i == 0 {
                    out.append(next == "h" || (next == "i" && isIn(nextnext, "oa")) ? "x" : "s")
                } else {
                    out.append(contentsOf: ["k", "s"])
                }
            case "y":
                if next.map(vowels.contains) ?? false { out.append("y") }
            case "z":
                out.append("s")
            case " ":
                if let last = out.last, last != " " { out.append(" ") }
            default:
                break
            }
            i += 1
        }
        return String(out).uppercased()
    }

    // MARK: Jaro-Winkler

    /// Jaro-Winkler similarity in [0, 1] (prefix weight 0.1, applied above 0.7 Jaro).
    static func jaroWinkler(_ a: String, _ b: String, prefixWeight: Double = 0.1) -> Double {
        let s1 = Array(a), s2 = Array(b)
        let sim = jaro(s1, s2)
        guard sim > 0.7 else { return sim }
        var prefix = 0
        while prefix < min(4, s1.count, s2.count), s1[prefix] == s2[prefix] { prefix += 1 }
        return sim + Double(prefix) * prefixWeight * (1 - sim)
    }

    private static func jaro(_ s1: [Character], _ s2: [Character]) -> Double {
        if s1.isEmpty && s2.isEmpty { return 1 }
        if s1.isEmpty || s2.isEmpty { return 0 }
        let window = max(0, max(s1.count, s2.count) / 2 - 1)
        var matched1 = [Bool](repeating: false, count: s1.count)
        var matched2 = [Bool](repeating: false, count: s2.count)
        var matches = 0
        for i in s1.indices {
            let lo = max(0, i - window), hi = min(s2.count - 1, i + window)
            guard lo <= hi else { continue }
            for j in lo...hi where !matched2[j] && s1[i] == s2[j] {
                matched1[i] = true
                matched2[j] = true
                matches += 1
                break
            }
        }
        guard matches > 0 else { return 0 }
        var transpositions = 0, k = 0
        for i in s1.indices where matched1[i] {
            while !matched2[k] { k += 1 }
            if s1[i] != s2[k] { transpositions += 1 }
            k += 1
        }
        let m = Double(matches)
        return (m / Double(s1.count) + m / Double(s2.count) + (m - Double(transpositions / 2)) / m) / 3
    }

    // MARK: Levenshtein

    static func levenshtein(_ a: String, _ b: String) -> Int {
        let s = Array(a), t = Array(b)
        if s.isEmpty { return t.count }
        if t.isEmpty { return s.count }
        var row = Array(0...t.count)
        for i in 1...s.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...t.count {
                let above = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, diagonal + (s[i - 1] == t[j - 1] ? 0 : 1))
                diagonal = above
            }
        }
        return row[t.count]
    }
}
