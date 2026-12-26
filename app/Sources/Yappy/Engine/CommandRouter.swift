import Foundation

enum CommandKind: String, Sendable, Codable {
    case pressKey = "press_key"  // arg: key name (enter, tab, escape, ...)
    case newLine = "new_line"
    case newParagraph = "new_paragraph"
    case deleteLast = "delete_last"  // remove the previous dictation
    case undo
    case search  // arg: query ("" / "this": use the selection or context)
    case ask  // arg: question for the local model
    case rewrite  // arg: instruction ("make it formal", ...)
    case custom  // arg: a `CustomCommand` id (app only, not in commands.py)
    case send  // arg: a `SendKey`; from the intent layer, not the router
    case dive  // arg: the first request, if it came in the same breath; starts Yappy Dive (app only)
    case fix  // arg: "old → new"; a spoken correction to the last dictation (app only)

    /// "Yappy, …" requests: answered in the notch, searched or rewritten rather than typed.
    var isAssistant: Bool { self == .search || self == .ask || self == .rewrite }
}

struct CommandAction: Equatable, Sendable {
    let kind: CommandKind
    var arg: String = ""

    init(_ kind: CommandKind, _ arg: String = "") {
        self.kind = kind
        self.arg = arg
    }
}

struct ParsedUtterance: Equatable, Sendable {
    /// Text to type (may be empty).
    let text: String
    var actions: [CommandAction] = []

    var isCommand: Bool { !actions.isEmpty }
}

/// Turns a transcript into text to type plus actions to run (port of `src/yappy/commands.py`).
///
/// * Trailing commands need no trigger word but only count at the very end of what was said,
///   after a pause: "send it to Sam, press enter", "new paragraph", "scratch that".
/// * Trigger commands start with the wake word: "Yappy search this", "Yappy make it formal".
///   The wake word is matched loosely for accented speech; weak matches ("happy") need a verb.
struct CommandRouter: Sendable {
    /// A user command, pre-split for matching.
    private struct Custom: Sendable {
        let words: [String]
        let id: UUID
    }

    private let custom: [Custom]

    private let diveEnabled: Bool

    init(customCommands: [CustomCommand] = [], diveEnabled: Bool = false) {
        self.diveEnabled = diveEnabled
        custom = customCommands
            .filter { $0.isEnabled && $0.action.isComplete && !$0.words.isEmpty }
            .map { Custom(words: $0.words, id: $0.id) }
            .sorted { $0.words.count > $1.words.count }  // longest phrase wins
    }

    /// Minimum silence before a trailing command when timings are known; shorter after ASR punctuation.
    static let pauseS = 0.25
    static let pauseAfterPunctuationS = 0.12

    /// Parse with word timings and audio: trailing commands then need a pause before them.
    func route(_ transcript: Transcript, audio: [Float]?) -> ParsedUtterance {
        if !transcript.words.isEmpty, let audio {
            let text = transcript.words.map(\.text).joined(separator: " ")
            return parse(text, pauses: PauseDetector.pausesBefore(transcript.words, audio: audio))
        }
        return parse(transcript.text)
    }

    /// `pauses`: seconds of silence before each whitespace-separated word, if known.
    func parse(_ transcript: String, pauses: [Double]? = nil) -> ParsedUtterance {
        var toks = Self.tokens(transcript, pauses: pauses)
        guard !toks.isEmpty else { return ParsedUtterance(text: "") }

        // 1. Trigger command: optional fillers, the wake word, then the command.
        var i = 0
        while i < toks.count - 1, CommandLexicon.leadingFillers.contains(toks[i].w) { i += 1 }
        if Self.wakeStrength(toks[i].raw) == 0, let split = Self.splitGluedWake(toks[i]) {
            toks.replaceSubrange(i...i, with: split)
        }
        var strength = Self.wakeStrength(toks[i].raw), wakeLength = 1
        if strength < 2, i + 1 < toks.count, CommandLexicon.joinTails.contains(toks[i + 1].w) {
            var joined = Self.wakeStrength(toks[i].w + toks[i + 1].w)
            if joined == 0, CommandLexicon.weakAliases.contains("\(toks[i].w) \(toks[i + 1].w)") { joined = 1 }
            if joined > strength { (strength, wakeLength) = (joined, 2) }
        }
        if strength > 0, let trigger = trigger(Array(toks[(i + wakeLength)...]), strong: strength == 2) {
            return trigger
        }

        // 2. Plain dictation, maybe ending in trailing commands.
        let (body, actions) = peelTrailing(toks)
        if actions.isEmpty { return ParsedUtterance(text: transcript.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return ParsedUtterance(text: Self.stripEdges(Self.join(body)), actions: actions)
    }

    // MARK: Wake word

    /// 2 = strong wake-word match, 1 = weak (needs a verb), 0 = not the wake word.
    static func wakeStrength(_ word: String) -> Int {
        let w = clean(word)
        guard !w.isEmpty else { return 0 }
        if CommandLexicon.strongAliases.contains(w) || matchesWakeShape(w) { return 2 }
        if CommandLexicon.weakAliases.contains(w) { return 1 }
        // Unlisted spellings: same consonant skeleton as "yappy" and close in spelling.
        if Phonetics.metaphone(w) == wakeMetaphone, Phonetics.jaroWinkler(w, CommandLexicon.wake) >= 0.84 { return 2 }
        return 0
    }

    private static let wakeMetaphone = Phonetics.metaphone(CommandLexicon.wake)

    /// "yappy" in any spelling: y/j, one or two vowels, optional h, p/pp/b/bb, an ending vowel.
    static func matchesWakeShape(_ w: String) -> Bool {
        w.range(of: #"^[yj][aeiou]{1,2}h?(?:pp?|bb?)(?:y|i|ie|ee|ey|e)$"#, options: .regularExpression) != nil
    }

    /// "japymake" -> "japy" + "make", when the ASR runs the wake word into the verb.
    private static func splitGluedWake(_ tok: Token) -> [Token]? {
        let w = Array(tok.w)
        guard w.count > 5 else { return nil }
        for k in 3..<(w.count - 2) {
            let head = String(w[..<k]), tail = String(w[k...])
            if wakeStrength(head) == 2, matchVerb([tail]) != nil || CommandLexicon.gluedVerbHeads.contains(tail) {
                return [Token(raw: head, w: head, pause: tok.pause), Token(raw: tail, w: tail, pause: nil)]
            }
        }
        return nil
    }

    // MARK: Trigger verbs

    private func trigger(_ rest: [Token], strong: Bool) -> ParsedUtterance? {
        let words = rest.map(\.w)
        guard !words.isEmpty else {
            // The wake word alone opens the assistant with no query.
            return strong ? ParsedUtterance(text: "", actions: [CommandAction(.ask)]) : nil
        }
        if let id = customHit(words, wholeOnly: true)?.id {
            return ParsedUtterance(text: "", actions: [CommandAction(.custom, id.uuidString)])
        }
        if strong, diveEnabled, let first = Self.dive(rest) { return ParsedUtterance(text: "", actions: [CommandAction(.dive, first)]) }
        if let (kind, n) = Self.matchVerb(words) {
            switch kind {
            case .pressKey:
                guard let key = Self.pressedKey(Array(words[n...])) else { return nil }
                return ParsedUtterance(text: "", actions: [CommandAction(.pressKey, key)])
            case .undo, .deleteLast:
                return ParsedUtterance(text: "", actions: [CommandAction(kind)])
            default:
                // For rewrite the verb is part of the instruction ("make it formal").
                let arg = kind == .rewrite ? rest : Array(rest[n...])
                return ParsedUtterance(text: "", actions: [CommandAction(kind, Self.stripEdges(Self.join(arg)))])
            }
        }
        // "Yappy, what's the address of ...": a question (strong wake word only).
        return strong ? ParsedUtterance(text: "", actions: [CommandAction(.ask, Self.stripEdges(Self.join(rest)))]) : nil
    }

    /// "Yappy Dive", alone or with the first request after a pause ("Yappy Dive, open Safari"). The speech
    /// model hears "dive" as "die", "drive" and the like, so alone they all count.
    private static func dive(_ rest: [Token]) -> String? {
        guard let first = rest.first, DiveWords.names.contains(first.w) else { return nil }
        let after = Array(rest.dropFirst())
        if after.isEmpty || ["in", "mode", "please", "now"].contains(after[0].w) && after.count == 1 { return "" }
        guard first.w == "dive", first.raw.last.map({ ",.!:;".contains($0) }) == true else { return nil }
        return stripEdges(join(after))
    }

    /// A verb at the start of `words` (already cleaned): (kind, number of words).
    static func matchVerb(_ words: [String]) -> (CommandKind, Int)? {
        for (phrase, kind) in CommandLexicon.verbPhrases where Array(words.prefix(phrase.count)) == phrase {
            return (kind, phrase.count)
        }
        // Sound-alikes: one word ("sorch") or two run together ("on do" -> undo).
        for n in 1...2 {
            guard words.count >= n else { break }
            let w = words[..<n].joined()
            guard w.count >= 4 else { continue }
            if let hit = CommandLexicon.fuzzyVerbs.first(where: { soundsLike(w, $0.verb) }) { return (hit.kind, n) }
        }
        return nil
    }

    /// Metaphone without W, leading vowel collapsed: answer / ancer / unsware -> ANSR.
    static func phoneticKey(_ w: String) -> String {
        let key = Phonetics.metaphone(w).replacingOccurrences(of: "W", with: "")
        guard let first = key.first, "AEIOU".contains(first) else { return key }
        return "A" + key.dropFirst()
    }

    private static func soundsLike(_ w: String, _ verb: String) -> Bool {
        Phonetics.jaroWinkler(w, verb) >= 0.9 || phoneticKey(w) == phoneticKey(verb)
            || (w.count >= 4 && Phonetics.levenshtein(w, verb) <= 1)
    }

    // MARK: Trailing commands

    /// "enter" / "the enter key" -> "enter".
    private static func pressedKey(_ words: [String]) -> String? {
        let rest = words.filter { !CommandLexicon.keyFillers.contains($0) }
        guard rest.count == 1 else { return nil }
        return CommandLexicon.keys[rest[0]]
    }

    /// Peels trailing commands off the end. Several can stack ("... new line press enter").
    private func peelTrailing(_ tokens: [Token]) -> ([Token], [CommandAction]) {
        var toks = tokens, actions: [CommandAction] = []
        while !toks.isEmpty {
            let words = toks.map(\.w)
            guard let (start, action) = trailingHit(toks, words) else { break }
            // Said mid-sentence without a pause: it's part of the text.
            if start > 0, let pause = toks[start].pause {
                let afterPunctuation = toks[start - 1].raw.last.map { ".,;:!?".contains($0) } ?? false
                if pause < (afterPunctuation ? Self.pauseAfterPunctuationS : Self.pauseS) { break }
            }
            actions.insert(action, at: 0)
            toks.removeSubrange(start...)
        }
        return (toks, actions)
    }

    private func trailingHit(_ toks: [Token], _ words: [String]) -> (Int, CommandAction)? {
        if let hit = Self.builtInTrailingHit(toks, words) { return hit }
        return customHit(words, wholeOnly: false).map { (words.count - $0.count, CommandAction(.custom, $0.id.uuidString)) }
    }

    /// A custom phrase at the end of `words` (or filling them, with `wholeOnly`): its id and length.
    private func customHit(_ words: [String], wholeOnly: Bool) -> (id: UUID, count: Int)? {
        for command in custom where wholeOnly ? words.count == command.words.count : words.count >= command.words.count {
            let tail = words.suffix(command.words.count)
            if zip(tail, command.words).allSatisfy(Self.sameWord) { return (command.id, command.words.count) }
        }
        return nil
    }

    /// Loose enough for accents on longer words, exact on short ones ("it" must not match "in").
    private static func sameWord(_ said: String, _ wanted: String) -> Bool {
        said == wanted || (wanted.count >= 4 && said.count >= 3 && soundsLike(said, wanted))
    }

    private static func builtInTrailingHit(_ toks: [Token], _ words: [String]) -> (Int, CommandAction)? {
        // press / hit <key>, maybe "press the enter key"
        for start in max(0, words.count - 4)..<words.count where ["press", "hit"].contains(words[start]) {
            if let key = pressedKey(Array(words[(start + 1)...])) { return (start, CommandAction(.pressKey, key)) }
        }
        for (phrase, action) in CommandLexicon.trailing where words.count >= phrase.count {
            if Array(words.suffix(phrase.count)) == phrase { return (words.count - phrase.count, action) }
        }
        // "presenter." / "present it." after a clear pause (needs timings).
        for n in 1...2 where words.count >= n && CommandLexicon.enterSoundalikes.contains(words[words.count - n]) {
            let start = words.count - n
            if n == 2, !CommandLexicon.enterSoundalikeTails.contains(words[words.count - 1]) { continue }
            if let pause = toks[start].pause, start == 0 || pause >= pauseS {
                return (start, CommandAction(.pressKey, "enter"))
            }
        }
        return nil
    }

    // MARK: Tokens

    struct Token: Equatable {
        let raw: String  // as transcribed, punctuation included
        let w: String  // cleaned, lower-cased
        let pause: Double?  // silence before this word, if known
    }

    static func clean(_ word: String) -> String {
        // Scalar-wise, as Python's [^a-z'] regex: a decomposed "é" keeps its "e".
        String(String.UnicodeScalarView(word.lowercased().unicodeScalars.filter { ("a"..."z").contains($0) || $0 == "'" }))
    }

    private static func tokens(_ text: String, pauses: [Double]?) -> [Token] {
        let raw = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let aligned = pauses?.count == raw.count ? pauses : nil  // can't align: text-only rules
        // Every token stays, even with no letters ("5", "240", "&"): they're typed. Only words match commands.
        return raw.enumerated().map { Token(raw: $1, w: clean($1), pause: aligned?[$0]) }
    }

    private static func join(_ toks: [Token]) -> String { toks.map(\.raw).joined(separator: " ") }

    /// Trims punctuation left where a command was cut off. Keeps ? and !.
    static func stripEdges(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ",.;:-"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
