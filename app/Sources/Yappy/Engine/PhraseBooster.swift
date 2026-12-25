import Foundation

/// Decoding-time phrase boosting and the English-only guard (port of `src/yappy/boosting.py`
/// and the `parakeet_mlx.boost` machines it builds on).
///
/// It works on characters, so it doesn't matter how the tokenizer splits a phrase. A phrase's
/// bonus is spread over its characters: a partial match earns part of it, and abandoning the
/// phrase midway takes that part back, so the decoder isn't pulled into half-words.
/// The decoder re-ranks the joint's top-64 tokens with `advance`.
struct PhraseBooster: Sendable {
    struct State: Hashable, Sendable {
        var wake: FirstWord?
        var phrases: PhraseTrie.State?
        /// The opening words, read until it's clear whether they're the wake word.
        var head: Head?
        /// After "Yappy": the phrases only a request uses (installed apps' names).
        var command: PhraseTrie.State?
    }

    /// The word being read at the start of an utterance, and how many fillers came before it.
    struct Head: Hashable, Sendable {
        var word = ""
        var fillers = 0
    }

    /// Wake-word machine state: active until the first word of the utterance ends.
    struct FirstWord: Hashable, Sendable {
        var active = true
        var seenWordCharacter = false
        var inner: PhraseTrie.State?
    }

    static let nonEnglishPenalty = 8.0

    let start: State
    private let wake: PhraseTrie?
    private let phrases: PhraseTrie?
    private let afterWake: PhraseTrie?
    private let englishOnly: Bool
    /// Non-ASCII characters English-only lets through: the letters of the user's other languages.
    private let allowed: Set<Unicode.Scalar>
    /// Each vocabulary piece as the characters the machines read ("▁" -> space).
    private let pieces: [[Unicode.Scalar]]

    /// `nil` when there is nothing to apply.
    /// `afterWake`: phrases boosted only once the utterance has opened with the wake word, so an app
    /// called "Notes" or "Music" is heard in "Yappy, open Notes" and left alone in ordinary dictation.
    init?(keyterms: [String: Double], vocabulary: [String], englishOnly: Bool, allowed: Set<Unicode.Scalar> = [],
          afterWake: [String: Double] = [:]) {
        // Boost lower-case and capitalized forms; ASR casing varies.
        var wakeForms: [String: Double] = [:], otherForms: [String: Double] = [:]
        for (term, weight) in keyterms {
            let isWake = Keyterms.wakeTerms.contains(term.lowercased())
            for form in Set([term, term.lowercased(), term.prefix(1).uppercased() + term.dropFirst()]) {
                if isWake { wakeForms[form] = max(wakeForms[form] ?? 0, weight) }
                else { otherForms[form] = max(otherForms[form] ?? 0, weight) }
            }
        }
        var commandForms: [String: Double] = [:]
        for (term, weight) in afterWake where weight > 0 {
            for form in Set([term, term.lowercased()]) { commandForms[form] = max(commandForms[form] ?? 0, weight) }
        }
        wake = wakeForms.isEmpty ? nil : PhraseTrie(wakeForms)
        phrases = otherForms.isEmpty ? nil : PhraseTrie(otherForms)
        self.afterWake = commandForms.isEmpty ? nil : PhraseTrie(commandForms)
        self.englishOnly = englishOnly
        self.allowed = allowed
        guard wake != nil || phrases != nil || self.afterWake != nil || englishOnly else { return nil }
        start = State(wake: wake.map { FirstWord(inner: $0.start) }, phrases: phrases?.start,
                      head: self.afterWake == nil ? nil : Head())
        pieces = vocabulary.map { Array($0.replacingOccurrences(of: "▁", with: " ").unicodeScalars) }
    }

    /// Where to start in something that's known to be a request: as if the wake word had been said.
    var request: State { State(wake: nil, phrases: phrases?.start, head: nil, command: afterWake?.start) }

    /// The state after emitting `token`, and the score change to add to its logit.
    func advance(_ state: State, token: Int) -> (State, Double) {
        var next = state, weight = 0.0
        for ch in pieces[token] {
            weight += step(&next, ch)
        }
        return (next, potential(next) - potential(state) + weight)
    }

    private func step(_ state: inout State, _ ch: Unicode.Scalar) -> Double {
        var weight = 0.0
        if let wake, let s = state.wake, s.active, let inner = s.inner {
            let (ns, w) = wake.step(inner, ch)
            weight += w
            let isWord = PhraseTrie.isWordCategory(ch)
            state.wake = s.seenWordCharacter && !isWord
                ? FirstWord(active: false, seenWordCharacter: true, inner: nil)  // first word finished
                : FirstWord(active: true, seenWordCharacter: s.seenWordCharacter || isWord, inner: ns)
        }
        if let phrases, let s = state.phrases {
            let (ns, w) = phrases.step(s, ch)
            state.phrases = ns
            weight += w
        }
        if let head = state.head { state.head = nil; read(head, ch, into: &state) }
        if let afterWake, let s = state.command {
            let (ns, w) = afterWake.step(s, ch)
            state.command = ns
            weight += w
        }
        if englishOnly, !ch.isASCII, !allowed.contains(ch) { weight -= Self.nonEnglishPenalty }
        return weight
    }

    /// Reads the opening words a character at a time: the wake word turns on the request phrases;
    /// any other first word (after at most one filler, "hey Yappy") means this is dictation.
    private func read(_ head: Head, _ ch: Unicode.Scalar, into state: inout State) {
        var head = head
        if PhraseTrie.isWordCategory(ch) || ch == "'" {
            guard head.word.unicodeScalars.count < 12 else { return }  // too long to be either
            head.word.unicodeScalars.append(contentsOf: String(ch).lowercased().unicodeScalars)
            state.head = head
        } else if head.word.isEmpty {
            state.head = head  // spaces before the first word
        } else if CommandRouter.wakeStrength(head.word) == 2 {
            state.command = afterWake?.start
        } else if head.fillers == 0, CommandLexicon.leadingFillers.contains(head.word) {
            state.head = Head(word: "", fillers: 1)
        }
    }

    private func potential(_ state: State) -> Double {
        var total = 0.0
        if let wake, let s = state.wake, s.active, let inner = s.inner { total += wake.potential(inner) }
        if let phrases, let s = state.phrases { total += phrases.potential(s) }
        if let afterWake, let s = state.command { total += afterWake.potential(s) }
        return total
    }
}

/// Character trie that rewards whole-word matches of weighted phrases (`parakeet_mlx.boost.words`).
struct PhraseTrie: Sendable {
    struct State: Hashable, Sendable {
        var nodes: Set<Int> = []
        var afterWord = false
    }

    private struct Edge: Hashable, Sendable {
        let node: Int
        let ch: Unicode.Scalar
    }

    let start = State()
    private var children: [Edge: Int] = [:]
    private var nodeWeights: [Int: Double] = [:]
    private var potentials: [Int: Double] = [:]

    init(_ weights: [String: Double]) {
        for (phrase, weight) in weights {
            let chars = Array(phrase.unicodeScalars)
            var node = 0
            for (depth, ch) in chars.enumerated() {
                let edge = Edge(node: node, ch: ch)
                if let child = children[edge] {
                    node = child
                } else {
                    node = children.count + 1
                    children[edge] = node
                }
                if weight > 0 {
                    potentials[node] = max(potentials[node] ?? 0, weight * Double(depth + 1) / Double(chars.count))
                }
            }
            nodeWeights[node] = weight
        }
    }

    /// A completed phrase pays its weight at the next word boundary.
    func step(_ state: State, _ ch: Unicode.Scalar) -> (State, Double) {
        let isWord = Self.isWordCategory(ch) && !Self.isWide(ch)
        let atBoundary = !(state.afterWord && isWord)
        let weight = atBoundary ? state.nodes.reduce(0) { $0 + (nodeWeights[$1] ?? 0) } : 0
        let heads = atBoundary ? state.nodes.union([0]) : state.nodes
        let next = Set(heads.compactMap { children[Edge(node: $0, ch: ch)] })
        return (State(nodes: next, afterWord: isWord), weight)
    }

    func potential(_ state: State) -> Double {
        state.nodes.map { potentials[$0] ?? 0 }.max() ?? 0
    }

    /// Unicode letter, mark or number (Python: `unicodedata.category(ch)[0] in "LMN"`).
    static func isWordCategory(_ ch: Unicode.Scalar) -> Bool {
        switch ch.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark,
             .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    /// East Asian wide, fullwidth or halfwidth forms (the main blocks; Swift has no EAW property).
    static func isWide(_ ch: Unicode.Scalar) -> Bool {
        switch ch.value {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF,
             0x20000...0x3FFFD:
            return true
        default:
            return false
        }
    }
}

/// The phrases Yappy boosts and their default weights (`APP_KEYTERMS` in boosting.py).
enum Keyterms {
    static let wakeWeight = 15.0
    static let commandWeight = 3.0
    static let wakeTerms: Set<String> = ["yappy"]

    /// What a booster is built from.
    struct Config: Equatable, Sendable {
        var keyterms: [String: Double]
        var englishOnly: Bool
        var allowed: Set<Unicode.Scalar> = []
        /// Boosted only after the wake word: the names of installed apps.
        var afterWake: [String: Double] = [:]
    }

    static let appNameWeight = 4.0

    /// Installed apps' names as people say them: "zoom.us" is "zoom".
    static func appNames(_ names: [String]) -> [String: Double] {
        var out: [String: Double] = [:]
        for name in names {
            let spoken = name.split(separator: ".").first.map(String.init) ?? name
            guard spoken.count >= 2, spoken.contains(where: \.isLetter) else { continue }
            out[spoken] = appNameWeight
        }
        return out
    }

    static let app: [String: Double] = [
        "Yappy": wakeWeight,
        "search": commandWeight, "answer": commandWeight, "press enter": commandWeight,
        "scratch that": commandWeight, "new line": commandWeight, "new paragraph": commandWeight,
        "undo": commandWeight, "translate": commandWeight, "rewrite": commandWeight,
    ]

    /// Re-weights `app` for a bundle's decoding profile: wake terms get its wake weight, terms at
    /// the default command weight get its command weight, and weight 0 drops a term.
    static func applying(_ profile: DecodingProfile?) -> [String: Double] {
        guard let profile else { return app }
        var out: [String: Double] = [:]
        for (term, base) in app {
            var weight = base
            if wakeTerms.contains(term.lowercased()) {
                if let w = profile.wakeWeight { weight = w }
            } else if let w = profile.commandWeight, base == commandWeight {
                weight = w
            }
            if weight > 0 { out[term] = weight }
        }
        return out
    }

    /// `applying(profile)` plus the user's vocabulary at `vocabularyWeight` and their custom command
    /// phrases at the profile's command weight. A term keeps the highest weight it is given.
    static func merged(profile: DecodingProfile?, vocabulary: [String], commandPhrases: [String],
                       vocabularyWeight: Double) -> [String: Double] {
        var out = applying(profile)
        func add(_ term: String, _ weight: Double) {
            let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, weight > 0 else { return }
            out[term] = max(out[term] ?? 0, weight)
        }
        let commandWeight = profile?.commandWeight ?? Self.commandWeight
        commandPhrases.forEach { add($0.lowercased(), commandWeight) }
        vocabulary.forEach { add($0, vocabularyWeight) }
        return out
    }
}

/// A bundle's `decoding.json`. Fine-tuned exports ship `{"wake_weight": 0, "command_weight": 3}`:
/// they recognise "Yappy" unaided and the wake boost only adds phantom "yappy"s.
struct DecodingProfile: Decodable, Equatable, Sendable {
    var wakeWeight: Double?
    var commandWeight: Double?

    enum CodingKeys: String, CodingKey {
        case wakeWeight = "wake_weight"
        case commandWeight = "command_weight"
    }
}
