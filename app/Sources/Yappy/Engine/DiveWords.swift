import Foundation

/// The few words Yappy Dive takes literally. Stopping, saying yes and what counts as risky can't depend
/// on a model's guess; everything else said in Dive goes to `DiveMind`.
enum DiveWords {
    enum Control: Equatable { case stop, end, yes, no, forget, clear }

    private static let controls: [(Control, Set<String>)] = [
        (.stop, ["stop", "stop it", "stop that", "stop stop", "yappy stop"]),
        (.end, ["stop listening", "stop dive", "stop yappy dive", "end dive", "exit dive", "quit dive", "close dive", "exit",
                "i'm done", "im done", "we're done", "all done", "that's all", "thats all", "that's it", "that's enough", "goodbye",
                "bye", "bye yappy", "thanks that's all", "end yappy dive", "exit yappy dive"]),
        (.yes, ["yes", "yeah", "yep", "yup", "yes please", "sure", "ok", "okay", "do it", "yes do it", "go ahead", "yes go ahead",
                "confirm", "correct", "that's right", "right"]),
        (.no, ["no", "nope", "no thanks", "no don't", "don't", "don't do it", "do not", "no stop", "not that", "wrong"]),
        (.forget, ["never mind", "nevermind", "forget it", "forget that", "cancel", "cancel that", "cancel it", "wait", "wait stop", "hold on"]),
        (.clear, ["clear", "clear the screen", "clear the drawing", "clear the drawings", "clear drawings", "clear that",
                  "erase the drawing", "erase the drawings", "erase that", "remove the drawing", "remove the drawings",
                  "remove the circle", "remove the arrow", "remove the note", "hide the drawing", "hide the drawings"]),
    ]

    enum Response: Equatable { case end, approve, decline, ignore, request }

    /// A late transcript may cancel a session, but only fresh speech can approve the current prompt.
    static func response(_ request: String, prompt: UUID?, spokenDuring: UUID?) -> Response {
        let control = control(request)
        if control == .stop || control == .end { return .end }
        guard prompt == spokenDuring else { return .ignore }
        guard prompt != nil else { return .request }
        let words = MacAction.words(request)
        return words == ["yes"] || words == ["yes", "please"] ? .approve : .decline
    }

    /// Only when it's all that was said: "stop" is a control, "stop the video" is a request.
    static func control(_ text: String) -> Control? {
        let said = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .split { !$0.isLetter && $0 != "'" }.joined(separator: " ")
        return controls.first { $0.1.contains(said) }?.0
    }

    /// What "Yappy Dive" is heard as. Only right after the wake word, and only as all that's said or before a pause.
    static let names: Set<String> = ["dive", "die", "dies", "dives", "dived", "dife", "dyve", "daive", "dave", "diver", "drive", "tive", "thive", "five"]

    /// "Yappy Dive" said again in Dive.
    static func isEntry(_ text: String) -> Bool {
        let words = text.split(separator: " ").map { CommandRouter.clean(String($0)) }
        return words.count == 2 && CommandRouter.wakeStrength(words[0]) > 0 && names.contains(words[1])
    }

    /// The request without "Yappy" in front: in Dive nobody has to say it, but people will.
    static func withoutWake(_ text: String) -> String {
        let words = text.split(separator: " ")
        guard let first = words.first, words.count > 1, CommandRouter.wakeStrength(String(first)) == 2 else { return text }
        return CommandRouter.stripEdges(words.dropFirst().joined(separator: " "))
    }

    // MARK: Safety

    private static let riskyWords: Set<String> = [
        "delete", "remove", "erase", "trash", "bin", "send", "post", "publish", "tweet", "reply", "submit", "pay", "buy", "purchase",
        "order", "checkout", "donate", "subscribe", "unsubscribe", "transfer", "quit", "restart", "reboot", "reset", "uninstall",
        "install", "discard", "overwrite", "replace", "block", "leave", "empty", "format", "revoke", "deactivate", "disconnect",
        "merge", "deploy", "approve", "call", "facetime", "confirm", "agree", "accept", "authorize", "authorise", "allow",
    ]
    private static let riskyPhrases = ["log out", "logout", "shut down", "shutdown", "don't save", "check out", "place order", "force quit"]

    /// Something that can't be taken back, or that other people see: always asked about first.
    static func isRisky(_ item: ScreenItem) -> Bool {
        let name = item.name.lowercased().replacingOccurrences(of: "’", with: "'")
        return name == "sign" || !riskyWords.isDisjoint(with: MacAction.words(name)) || riskyPhrases.contains { name.contains($0) }
    }

    /// A field for a password, a code or a card: never typed into.
    static func isPrivate(_ name: String) -> Bool {
        let words = Set(MacAction.words(name))
        return !words.isDisjoint(with: ["password", "passcode", "passphrase", "pin", "cvv", "cvc", "ssn", "otp", "iban"])
            || name.lowercased().contains("card number") || name.lowercased().contains("security code")
            || name.lowercased().contains("verification code")
    }
}
