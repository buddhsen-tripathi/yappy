import Foundation

/// The words the command router listens for (port of the tables in `src/yappy/commands.py`).
enum CommandLexicon {
    static let wake = "yappy"

    /// Spellings of the wake word strong enough to send what follows to Yappy.
    static let strongAliases: Set<String> = [
        "yappy", "yappi", "yapi", "yappie", "yappee", "yapee", "yapy", "yeppy",
        "yeppi", "yepi", "yuppy", "yupi", "yaapi", "yaappy",
        "yaphe", "yaphee", "yaphy", "yappee", "yappe",
    ]

    /// Sound-alikes accented speech produces. They only count when a known command word follows.
    static let weakAliases: Set<String> = [
        "happy", "jappy", "jappi", "japi", "yabby", "yabi", "yuppie", "chappy",
        "yummy", "yap", "yup", "yati", "yeti", "yatti", "yipe",
        "yeah pi", "you happy", "ya pi", "yeah happy",
    ]

    /// Second halves of a wake word the ASR split in two ("yap he", "ya pi").
    static let joinTails: Set<String> = ["he", "hee", "pi", "pee", "py", "pie", "be", "bee", "bi", "happy", "ppy", "e"]

    /// Fillers before the wake word ("uh, okay Yappy, search ...").
    static let leadingFillers: Set<String> = ["uh", "um", "er", "ah", "okay", "ok", "hey", "so", "and", "oh"]

    /// "Yappy <verb> ...": multi-word phrases first, checked in order.
    static let verbPhrases: [(words: [String], kind: CommandKind)] = [
        (["look", "up"], .search), (["look", "for"], .search), (["find", "me"], .search),
        (["tell", "me"], .ask),
        (["scratch", "that"], .deleteLast), (["delete", "that"], .deleteLast),
        (["make", "it"], .rewrite), (["make", "this"], .rewrite),
        (["fix", "this"], .rewrite), (["fix", "it"], .rewrite), (["fix", "the"], .rewrite), (["fix", "my"], .rewrite),
        (["translate"], .rewrite), (["rewrite"], .rewrite), (["summarize"], .rewrite), (["summarise"], .rewrite),
        (["search"], .search), (["find"], .search),
        (["answer"], .ask), (["ask"], .ask), (["explain"], .ask),
        (["undo"], .undo), (["press"], .pressKey),
    ]

    /// Verbs worth matching loosely ("serch", "ansver"), in priority order.
    static let fuzzyVerbs: [(verb: String, kind: CommandKind)] = [
        ("search", .search), ("answer", .ask), ("explain", .ask), ("undo", .undo),
        ("translate", .rewrite), ("rewrite", .rewrite), ("summarize", .rewrite),
    ]

    /// Tails that can follow a wake word glued to it ("japymake").
    static let gluedVerbHeads: Set<String> = ["make", "fix", "tell", "look"]

    static let keys: [String: String] = [
        "enter": "enter", "return": "enter", "inter": "enter", "enta": "enter", "entre": "enter",
        "tab": "tab", "escape": "escape", "esc": "escape", "space": "space",
        "backspace": "backspace", "delete": "backspace", "up": "up", "down": "down",
    ]
    static let keyFillers: Set<String> = ["the", "a", "key", "button"]

    /// What ASR makes of a quick "press enter". Trusted only after a clear pause ("present" is a word).
    static let enterSoundalikes: Set<String> = [
        "presenter", "present", "prisenter", "presenta", "presentar", "prisent", "presente",
    ]
    static let enterSoundalikeTails: Set<String> = ["it", "there", "that", "her"]

    /// Phrases that act only at the end of an utterance (or as all of it).
    static let trailing: [(words: [String], action: CommandAction)] = [
        (["new", "paragraph"], CommandAction(.newParagraph)),
        (["next", "paragraph"], CommandAction(.newParagraph)),
        (["new", "line"], CommandAction(.newLine)),
        (["next", "line"], CommandAction(.newLine)),
        (["scratch", "that"], CommandAction(.deleteLast)),
        (["delete", "that"], CommandAction(.deleteLast)),
    ]
}
