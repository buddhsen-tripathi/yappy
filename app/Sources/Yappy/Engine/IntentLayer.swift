import Foundation

/// What kind of app the words are going into. It decides what "press enter" or "send it" means.
enum AppProfile: String, Sendable, Codable, CaseIterable {
    /// Enter sends the message.
    case chat
    /// Send is a shortcut; Enter is a new line in the body.
    case mail
    /// Enter runs the command.
    case terminal
    case other

    static func of(bundleID: String?) -> AppProfile {
        guard let bundleID else { return .other }
        if chatApps.contains(bundleID) { return .chat }
        if mailApps[bundleID] != nil { return .mail }
        if FocusContext.terminals.contains(bundleID) { return .terminal }
        return .other
    }

    static let chatApps: Set<String> = [
        "com.tinyspeck.slackmacgap", "com.apple.MobileSMS", "com.hnc.Discord", "net.whatsapp.WhatsApp",
        "desktop.WhatsApp", "ru.keepcoder.Telegram", "org.telegram.desktop", "com.microsoft.teams2",
        "com.microsoft.teams", "org.whispersystems.signal-desktop", "com.facebook.archon", "com.openai.chat",
        "com.anthropic.claudefordesktop", "com.conductor.app",
    ]

    /// Each mail app's send shortcut, as a `CommandAction` argument for `.send`.
    static let mailApps: [String: String] = [
        "com.apple.mail": SendKey.commandShiftD.rawValue,
        "com.microsoft.Outlook": SendKey.commandEnter.rawValue,
        "com.readdle.smartemail-Mac": SendKey.commandEnter.rawValue,
        "com.superhuman.electron": SendKey.commandEnter.rawValue,
    ]
}

/// The keys that send, per app.
enum SendKey: String, Sendable {
    case enter
    case commandEnter = "cmd-enter"
    case commandShiftD = "cmd-shift-d"
}

/// Where the words are going and what came just before: what turns heard words into what was meant.
struct IntentContext: Sendable, Equatable {
    var app: AppProfile = .other
    var bundleID: String?
}

/// The step after the command router: reads the utterance in context. Spoken punctuation and emoji
/// become symbols when they're meant as symbols, fillers go, and "press enter" or "send it" at the
/// end of a message sends it in a chat app. Deterministic and instant; the router stays as it is.
enum IntentLayer {
    static func resolve(_ parsed: ParsedUtterance, context: IntentContext) -> ParsedUtterance {
        var text = parsed.text
        var actions = parsed.actions
        if actions.isEmpty, let (body, action) = trailingSend(text, context: context) {
            text = body
            actions = [action]
        }
        // In a chat app, Enter at the end of a message sends it.
        if context.app == .chat, actions.last == CommandAction(.pressKey, "enter"), !text.isEmpty {
            actions[actions.count - 1] = CommandAction(.send, SendKey.enter.rawValue)
        }
        text = SpokenText.clean(text)
        return ParsedUtterance(text: text, actions: actions)
    }

    /// "…, press enter." or "…. Send it." that the router kept as text (no clear pause before it).
    /// Punctuation from the speech model marks the break the pause would have: any sentence end
    /// counts, and in a chat app a comma does too ("Okay, press enter.").
    static func trailingSend(_ text: String, context: IntentContext) -> (String, CommandAction)? {
        let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return nil }
        let words = tokens.map(CommandRouter.clean)
        for phrase in sendPhrases where words.count >= phrase.words.count {
            guard Array(words.suffix(phrase.words.count)) == phrase.words else { continue }
            guard let action = action(for: phrase.kind, context: context) else { continue }
            let start = tokens.count - phrase.words.count
            if start == 0 { return ("", action) }
            let before = tokens[start - 1]
            let breakMark = before.last.map { ".!?".contains($0) || (context.app == .chat && ",;".contains($0)) } ?? false
            guard breakMark else { continue }
            var body = tokens[..<start].joined(separator: " ")
            if body.last == "," || body.last == ";" { body.removeLast() }
            return (body, action)
        }
        return nil
    }

    private enum SendKind { case enter, send }

    private static let sendPhrases: [(words: [String], kind: SendKind)] = [
        (["press", "enter"], .enter), (["hit", "enter"], .enter), (["press", "return"], .enter), (["hit", "return"], .enter),
        (["send", "it"], .send), (["send", "that"], .send), (["send", "this"], .send),
        (["send", "message"], .send), (["send", "the", "message"], .send),
    ]

    private static func action(for kind: SendKind, context: IntentContext) -> CommandAction? {
        switch (kind, context.app) {
        case (.enter, .chat), (.send, .chat): CommandAction(.send, SendKey.enter.rawValue)
        case (.enter, _): CommandAction(.pressKey, "enter")
        case (.send, .mail): CommandAction(.send, AppProfile.mailApps[context.bundleID ?? ""] ?? SendKey.commandEnter.rawValue)
        case (.send, _): nil  // "send it" in a document is just words
        }
    }
}

/// Spoken punctuation, emoji and fillers, read in context.
enum SpokenText {
    static func clean(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var tokens = text.split(whereSeparator: \.isWhitespace).map { Token(String($0)) }
        tokens = removingFillers(tokens)
        tokens = repairing(tokens)
        tokens = applyingSymbols(tokens)
        return tokens.map(\.text).joined(separator: " ")
    }

    struct Token {
        var text: String
        var word: String { CommandRouter.clean(text) }
        init(_ text: String) { self.text = text }

        var trailingPunctuation: String { String(text.reversed().prefix { ".,;:!?".contains($0) }.reversed()) }
        mutating func dropTrailingPunctuation() { while let last = text.last, ".,;:".contains(last) { text.removeLast() } }
        var startsUpper: Bool { text.first?.isUppercase ?? false }
        mutating func capitalize() { if let first = text.first, first.isLowercase { text = first.uppercased() + text.dropFirst() } }
    }

    // MARK: Fillers

    static let fillers: Set<String> = ["um", "umm", "uh", "uhh", "uhm", "erm", "er", "hmm", "mm", "mmm"]

    static func removingFillers(_ tokens: [Token]) -> [Token] {
        var out: [Token] = []
        var capitalizeNext = false
        for token in tokens {
            guard fillers.contains(token.word) else {
                var t = token
                if capitalizeNext { t.capitalize() }
                capitalizeNext = false
                out.append(t)
                continue
            }
            // A filler that ended a sentence hands its full stop back: "I think, um." -> "I think."
            if let end = token.trailingPunctuation.last(where: { ".!?".contains($0) }), var last = out.popLast() {
                last.dropTrailingPunctuation()
                last.text += String(end)
                out.append(last)
            }
            // "Um, so we" -> "So we": the word after a filler that opened a sentence opens it now.
            if out.last.map({ $0.text.last.map { ".!?".contains($0) } ?? false }) ?? true { capitalizeNext = true }
        }
        return out
    }

    // MARK: Self-corrections

    /// What signals a correction mid-sentence: "Tuesday, sorry, Thursday".
    static let repairCues: [[String]] = [
        ["sorry", "i", "mean"], ["no", "wait"], ["wait", "no"], ["no", "sorry"], ["or", "rather"],
        ["i", "mean"], ["i", "meant"], ["sorry"],
    ]

    /// After "I mean", these start a new thought, not a replacement ("Thanks, I mean it").
    static let notReplacements: Set<String> = [
        "it", "that", "this", "you", "what", "well", "like", "i", "we", "they", "he", "she", "so", "because",
        "if", "about", "for", "to",
    ]

    static let numberWords: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty",
        "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred", "thousand", "half", "noon", "midnight",
    ]
    static let weekdays: Set<String> = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
                                        "today", "tomorrow", "yesterday", "tonight"]
    static let months: Set<String> = ["january", "february", "march", "april", "may", "june", "july", "august",
                                      "september", "october", "november", "december"]

    private enum Kind { case number, day, month, name }

    /// What kind of thing a word is, when it's one people correct: a number, a day, a month, a name.
    private static func kind(_ token: Token, atSentenceStart: Bool) -> Kind? {
        let raw = token.text.trimmingCharacters(in: .punctuationCharacters)
        let word = token.word
        if raw.first?.isNumber == true || numberWords.contains(word) { return .number }
        if weekdays.contains(word) { return .day }
        if months.contains(word) { return .month }
        if !atSentenceStart, raw.first?.isUppercase == true, raw != "I" { return .name }
        return nil
    }

    /// Drops the words a speaker took back: "meet on Tuesday, sorry, Thursday" -> "meet on Thursday".
    /// Only when the cue sits after a break (the speech model's comma) and what follows clearly
    /// replaces what came before: the same kind of word, or a repeat of a word just before.
    static func repairing(_ input: [Token]) -> [Token] {
        var tokens = input
        var c = 1
        while c < tokens.count {
            let words = tokens.map(\.word)
            guard let cue = repairCues.first(where: { c + $0.count < tokens.count && Array(words[c..<(c + $0.count)]) == $0 }),
                  let breakMark = tokens[c - 1].text.last, ",.;".contains(breakMark) else { c += 1; continue }
            let s = c + cue.count
            let first = tokens[s]
            let commaAfterCue = tokens[s - 1].text.hasSuffix(",")
            var start: Int?
            // A repeated word anchors it: "go to the store, sorry, the bank".
            if let anchor = (max(0, c - 4)..<c).last(where: { words[$0] == first.word }) {
                start = anchor
            } else if let k = kind(first, atSentenceStart: false),
                      k == kind(tokens[c - 1], atSentenceStart: c - 1 == 0 || tokens[c - 2].text.last.map { ".!?".contains($0) } == true) {
                start = c - 1
            } else if breakMark != ".",  // after a full stop, "I mean …" starts a new sentence
                      (commaAfterCue || cue.count > 1), !notReplacements.contains(first.word), cue != ["sorry"] || commaAfterCue {
                start = c - 1
            }
            guard let r = start else { c += 1; continue }
            var replacement = Array(tokens[s...])
            if r == 0 { replacement[0].capitalize() }
            tokens = Array(tokens[..<r]) + replacement
            c = max(1, r)
        }
        return tokens
    }

    // MARK: Symbols

    enum Symbol: Equatable {
        /// Joins the previous word: "?", ",".
        case mark(String, endsSentence: Bool)
        /// Stands as its own word: an emoji.
        case glyph(String)
    }

    /// Spoken punctuation. "period" only counts at the very end; the rest anywhere they're not a noun.
    static let marks: [(words: [String], symbol: Symbol)] = [
        (["question", "mark"], .mark("?", endsSentence: true)),
        (["exclamation", "mark"], .mark("!", endsSentence: true)),
        (["exclamation", "point"], .mark("!", endsSentence: true)),
        (["full", "stop"], .mark(".", endsSentence: true)),
        (["semicolon"], .mark(";", endsSentence: false)),
        (["comma"], .mark(",", endsSentence: false)),
        (["colon"], .mark(":", endsSentence: false)),
        (["dot", "dot", "dot"], .mark("…", endsSentence: false)),
        (["ellipsis"], .mark("…", endsSentence: false)),
    ]

    /// "thumbs up emoji" -> 👍. Longest names first.
    static let emoji: [(words: [String], glyph: String)] = [
        ("crying laughing", "😂"), ("laughing crying", "😂"), ("tears of joy", "😂"), ("heart eyes", "😍"),
        ("thumbs up", "👍"), ("thumbs down", "👎"), ("folded hands", "🙏"), ("raised hands", "🙌"),
        ("party popper", "🎉"), ("check mark", "✅"), ("sweat smile", "😅"), ("upside down", "🙃"),
        ("red heart", "❤️"), ("face palm", "🤦"), ("ok hand", "👌"), ("okay hand", "👌"),
        ("laughing", "😂"), ("laugh", "😂"), ("lol", "😂"), ("joy", "😂"), ("heart", "❤️"), ("love", "❤️"),
        ("fire", "🔥"), ("smile", "😊"), ("smiley", "🙂"), ("smiling", "😊"), ("happy", "😊"), ("wink", "😉"),
        ("sad", "😢"), ("crying", "😢"), ("cry", "😢"), ("party", "🎉"), ("tada", "🎉"), ("celebrate", "🎉"),
        ("clap", "👏"), ("clapping", "👏"), ("pray", "🙏"), ("praying", "🙏"), ("eyes", "👀"),
        ("hundred", "💯"), ("100", "💯"), ("check", "✅"), ("tick", "✅"), ("rocket", "🚀"), ("thinking", "🤔"),
        ("shrug", "🤷"), ("wave", "👋"), ("waving", "👋"), ("sparkles", "✨"), ("star", "⭐"), ("coffee", "☕"),
        ("skull", "💀"), ("facepalm", "🤦"), ("cool", "😎"), ("sunglasses", "😎"), ("grimace", "😬"),
        ("muscle", "💪"), ("flex", "💪"), ("hug", "🤗"), ("hugging", "🤗"), ("crown", "👑"), ("ok", "👌"),
        ("okay", "👌"), ("poop", "💩"), ("angry", "😠"), ("mind blown", "🤯"), ("blush", "😊"), ("kiss", "😘"),
    ].map { (Self.split($0.0), $0.1) }.sorted { $0.0.count > $1.0.count }

    /// A spoken symbol right after one of these is being talked about, not typed: "a question mark".
    static let literalBefore: Set<String> = [
        "a", "an", "the", "this", "that", "these", "those", "your", "my", "our", "his", "her", "their", "its",
        "called", "word", "words", "say", "says", "said", "type", "typed", "named", "use", "using", "add", "of",
    ]

    /// Emoji are asked for more freely ("add a heart emoji", "I love this rocket emoji"); only these mean
    /// the emoji is being talked about ("what does the heart emoji mean").
    static let emojiLiteralBefore: Set<String> = ["the", "called", "named", "word"]

    private static func split(_ s: String) -> [String] { s.split(separator: " ").map(String.init) }

    static func applyingSymbols(_ input: [Token]) -> [Token] {
        var tokens = input
        var i = 0
        while i < tokens.count {
            let words = tokens.map(\.word)
            if let (length, symbol) = match(words, at: i) {
                let previous = i > 0 ? words[i - 1] : nil
                let guardWords = if case .glyph = symbol { emojiLiteralBefore } else { literalBefore }
                if let previous, guardWords.contains(previous) { i += length; continue }
                let isLast = i + length == tokens.count
                let tailPunct = tokens[i + length - 1].trailingPunctuation
                switch symbol {
                case .mark(let mark, let endsSentence):
                    // "period" is a noun unless it ends the utterance.
                    if i == 0 && !isLast { i += length; continue }
                    tokens.removeSubrange(i..<(i + length))
                    if i > 0 {
                        tokens[i - 1].dropTrailingPunctuation()
                        tokens[i - 1].text += mark
                    } else {
                        tokens.insert(Token(mark), at: 0)
                        i += 1
                    }
                    // What follows a sentence end starts a sentence; what follows a comma doesn't.
                    if i < tokens.count {
                        if endsSentence { tokens[i].capitalize() }
                    } else if !endsSentence, mark != "…", ".!?".contains(where: tailPunct.contains) {
                        tokens[i - 1].text += String(tailPunct.last!)  // keep the sentence's own end
                    }
                case .glyph(let glyph):
                    var g = Token(glyph)
                    // Keep "!" or "?" the speaker ended on; a full stop after an emoji is noise.
                    if let last = tailPunct.last, "!?".contains(last) { g.text += String(last) }
                    tokens.replaceSubrange(i..<(i + length), with: [g])
                    if i > 0, isLast { tokens[i - 1].dropTrailingPunctuation() }
                    i += 1
                }
                continue
            }
            i += 1
        }
        return tokens
    }

    /// The spoken symbol starting at `i`, and how many words it takes.
    private static func match(_ words: [String], at i: Int) -> (Int, Symbol)? {
        // "<name> emoji": the name ends right before "emoji".
        for (name, glyph) in emoji {
            let end = i + name.count
            guard end < words.count, words[end] == "emoji" || words[end] == "emojis" else { continue }
            if Array(words[i..<end]) == name { return (name.count + 1, .glyph(glyph)) }
        }
        for (phrase, symbol) in marks where i + phrase.count <= words.count {
            if Array(words[i..<(i + phrase.count)]) == phrase { return (phrase.count, symbol) }
        }
        if words[i] == "period", i == words.count - 1, i > 0 { return (1, .mark(".", endsSentence: true)) }
        return nil
    }
}

/// A short dictation right after another that changes it instead of adding to it:
/// "change laptop to charger", "Thursday not Tuesday", "actually, make that Thursday".
enum FollowUp: Equatable {
    /// Spelled out: no model needed.
    case replace(old: String, new: String)
    /// "make that Thursday": the local model finds which words change.
    case ask(String)
    /// "make it shorter", "make that more formal": the local model rewrites the whole dictation.
    case rewrite(String)

    /// How long after a dictation a correction can still refer to it.
    static let window: Duration = .seconds(30)

    /// Openers that mark a correction, and how many words may follow them. Longer, and it's new text
    /// ("Actually, I can't make it this week" continues the message; "actually Thursday" fixes it).
    static let cues: [(words: [String], maxRest: Int)] = [
        (["make", "that"], 4), (["make", "it"], 4), (["it", "should", "be"], 4), (["should", "be"], 4),
        (["i", "meant"], 4), (["i", "mean"], 4), (["correction"], 5), (["actually"], 4), (["oops"], 4),
    ]

    static func parse(_ text: String) -> FollowUp? {
        let raw = text.split(whereSeparator: \.isWhitespace).map { String($0).trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
        let words = raw.map { $0.lowercased() }
        guard !words.isEmpty, words.count <= 10 else { return nil }
        func phrase(_ r: Range<Int>) -> String { raw[r].joined(separator: " ") }

        // "change X to Y", "replace X with Y"
        if ["change", "replace"].contains(words[0]), let k = words.firstIndex(where: { $0 == "to" || $0 == "with" }),
           k > 1, k < words.count - 1, k - 1 <= 5, words.count - k - 1 <= 5 {
            return .replace(old: phrase(1..<k), new: phrase((k + 1)..<words.count))
        }
        let rest = dropCue(words)
        // "Y instead of X"
        if let k = words.indices.first(where: { $0 + 1 < words.count && words[$0] == "instead" && words[$0 + 1] == "of" }),
           k > rest, k + 2 < words.count, k - rest <= 4 {
            return .replace(old: phrase((k + 2)..<words.count), new: phrase(rest..<k))
        }
        // "Y not X" (after an opener or on its own, short)
        if let k = words.firstIndex(of: "not"), k > rest, k < words.count - 1, k - rest <= 3, words.count - k - 1 <= 3,
           rest > 0 || words.count <= 5 {
            return .replace(old: phrase((k + 1)..<words.count), new: phrase(rest..<k))
        }
        // "make it shorter", "make that a bit more formal"
        if let opener = [["make", "it"], ["make", "that"], ["make", "this"]].first(where: { words.starts(with: $0) }),
           words.count > opener.count, words.count - opener.count <= 5 {
            let rest = Array(words[opener.count...]).drop { $0 == "a" || $0 == "bit" || $0 == "little" || $0 == "lot" }
            if let first = rest.first, first == "more" || first == "less" || styles.contains(first) {
                return .rewrite(raw.joined(separator: " "))
            }
        }
        // "make that Thursday", "actually, room C"; not "actually, I can come" (a new sentence)
        if let cue = cues.first(where: { words.starts(with: $0.words) }) {
            let left = words.count - cue.words.count
            if left > 0, left <= cue.maxRest, !clauseStarts.contains(words[cue.words.count]) {
                return .ask(raw.joined(separator: " "))
            }
        }
        return nil
    }

    /// Words that start a new sentence of the speaker's own after an opener, rather than a fix.
    static let clauseStarts: Set<String> = [
        "i", "i'm", "i'll", "i've", "we", "we're", "we'll", "you", "you're", "they", "they're", "he", "she",
        "let's", "lets", "that's", "this", "there", "there's", "never", "no", "not", "please", "can", "could",
        "will", "would", "just", "maybe", "so", "and", "but", "thanks", "thank",
    ]

    /// Words that ask for a different version of the whole text rather than a different word.
    static let styles: Set<String> = [
        "shorter", "longer", "clearer", "simpler", "friendlier", "nicer", "warmer", "stronger", "softer", "tighter",
        "briefer", "better", "funnier", "politer", "formal", "casual", "polite", "professional", "friendly", "concise",
        "punchy", "snappy", "brief", "sound",
    ]

    /// Where the words after an opener start ("sorry, Mariam not Maria" -> "Mariam").
    private static func dropCue(_ words: [String]) -> Int {
        let openers = cues.map(\.words) + [["sorry"], ["no"], ["oh"]]
        return openers.first(where: { words.starts(with: $0) && words.count > $0.count })?.count ?? 0
    }

    /// `previous` with `old` changed to `new`, if that's a real, small change: `old` is in the text
    /// (the last place it appears), differs from `new`, and isn't most of the text.
    static func apply(old: String, new: String, to previous: String) -> String? {
        let old = old.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !old.isEmpty, !new.isEmpty, old.lowercased() != new.lowercased() else { return nil }
        let oldWords = old.split(separator: " ").count, allWords = previous.split(separator: " ").count
        guard allWords <= 3 || Double(oldWords) <= 0.6 * Double(allWords) else { return nil }
        guard let range = previous.range(of: old, options: [.backwards])
                ?? previous.range(of: old, options: [.backwards, .caseInsensitive]) else { return nil }
        // Whole words only: "art" must not change "start".
        let before = range.lowerBound == previous.startIndex ? nil : previous[previous.index(before: range.lowerBound)]
        let after = range.upperBound == previous.endIndex ? nil : previous[range.upperBound]
        guard !(before?.isLetter ?? false), !(after?.isLetter ?? false) else { return nil }
        return previous.replacingCharacters(in: range, with: new)
    }

    /// A model's suggestion, kept only if the new words were actually said in the correction.
    static func accept(old: String, new: String, correction: String, previous: String) -> String? {
        // Like for like: a word or a short phrase for one about as long.
        let oldCount = old.split(separator: " ").count, newCount = new.split(separator: " ").count
        guard oldCount <= 4, newCount <= oldCount + 2 else { return nil }
        let said = Set(correction.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        let oldWords = Set(old.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        let added = new.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            .filter { !oldWords.contains($0) }
        guard !added.isEmpty, added.allSatisfy(said.contains) else { return nil }
        return apply(old: old, new: new, to: previous)
    }
}
