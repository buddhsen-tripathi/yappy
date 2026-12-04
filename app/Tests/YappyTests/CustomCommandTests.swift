import Foundation
import Testing
@testable import Yappy

@Suite("Custom commands")
struct CustomCommandTests {
    let send = CustomCommand(phrase: "send it", action: .shortcut(KeyCombo(keyCode: 36, modifiers: 0x10_0000, display: "⌘↩")))
    let email = CustomCommand(phrase: "my email", action: .text("me@example.com"))
    let notion = CustomCommand(phrase: "open notion", action: .open("Notion"))
    var router: CommandRouter { CommandRouter(customCommands: [send, email, notion]) }

    func custom(_ command: CustomCommand) -> [CommandAction] { [CommandAction(.custom, command.id.uuidString)] }

    @Test func saidOnItsOwn() {
        let p = router.parse("Send it.")
        #expect(p.text.isEmpty)
        #expect(p.actions == custom(send))
    }

    @Test func afterTheWakeWord() {
        #expect(router.parse("Yappy, open Notion.").actions == custom(notion))
    }

    @Test func trailingAfterAPause() {
        let p = router.parse("See you at five, send it", pauses: [0, 0, 0, 0, 0.4, 0])
        #expect(p.text == "See you at five")
        #expect(p.actions == custom(send))
    }

    @Test func midSentenceWithoutPauseStaysText() {
        let p = router.parse("I will send it", pauses: [0, 0, 0, 0])
        #expect(p.text == "I will send it")
        #expect(!p.isCommand)
    }

    @Test func stacksWithBuiltIns() {
        let p = router.parse("Thanks. My email. Press enter.")
        #expect(p.text == "Thanks")
        #expect(p.actions == custom(email) + [CommandAction(.pressKey, "enter")])
    }

    @Test func accentedLongWordsStillMatch() {
        #expect(router.parse("open noshun").actions == custom(notion))  // sounds like "notion"
    }

    @Test func shortWordsMustMatchExactly() {
        #expect(!router.parse("send in").isCommand)
    }

    @Test func disabledAndIncompleteCommandsAreIgnored() {
        var off = send
        off.isEnabled = false
        let blank = CustomCommand(phrase: "do thing", action: .text(""))
        let r = CommandRouter(customCommands: [off, blank])
        #expect(!r.parse("send it").isCommand)
        #expect(!r.parse("do thing").isCommand)
    }

    @Test func builtInsWinOverCustom() {
        let clash = CustomCommand(phrase: "new line", action: .text("x"))
        #expect(CommandRouter(customCommands: [clash]).parse("new line").actions == [CommandAction(.newLine)])
    }

    @Test func longestPhraseWins() {
        let short = CustomCommand(phrase: "it", action: .text("a"))
        let r = CommandRouter(customCommands: [short, send])
        #expect(r.parse("send it").actions == custom(send))
    }
}

@Suite("Vocabulary keyterms")
struct KeytermsTests {
    let finetuned = DecodingProfile(wakeWeight: 0, commandWeight: 3)

    @Test func vocabularyAndPhrasesAreAdded() {
        let terms = Keyterms.merged(profile: finetuned, vocabulary: ["Logos", " Kubernetes "],
                                    commandPhrases: ["Send It"], vocabularyWeight: 1.5)
        #expect(terms["Logos"] == 1.5)
        #expect(terms["Kubernetes"] == 1.5)
        #expect(terms["send it"] == 3)
        #expect(terms["press enter"] == 3)
        #expect(terms["Yappy"] == nil)  // the fine-tuned profile drops the wake boost
    }

    @Test func termsKeepTheirHighestWeight() {
        let terms = Keyterms.merged(profile: finetuned, vocabulary: ["undo"], commandPhrases: [], vocabularyWeight: 1.5)
        #expect(terms["undo"] == 3)
    }

    @Test func preferencesFeedOnlyEnabledEntries() {
        var prefs = Preferences()
        prefs.vocabulary = [.init(text: "Logos"), .init(text: "Paused", isEnabled: false)]
        prefs.commands = [CustomCommand(phrase: "ship it", action: .text("🚢")),
                          CustomCommand(phrase: "half done", action: .text(""))]
        prefs.boostStrength = .strong
        let terms = prefs.keyterms(for: finetuned)
        #expect(terms["Logos"] == 5)
        #expect(terms["Paused"] == nil)
        #expect(terms["ship it"] == 3)
        #expect(terms["half done"] == nil)
    }

    @Test(.enabled(if: Fixture.bundle != nil, "needs the exported model's vocabulary"))
    func vocabularyTermBoostsItsTokens() throws {
        let bundle = try #require(Fixture.bundle)
        let booster = try #require(PhraseBooster(keyterms: ["Logos": 3], vocabulary: bundle.vocabulary, englishOnly: false))
        // The longest vocabulary piece that starts " Logos": the decoder's first step toward it.
        let pieces = bundle.vocabulary
        let first = try #require(pieces.indices.filter { !pieces[$0].isEmpty && "▁Logos".hasPrefix(pieces[$0]) }
            .max { pieces[$0].count < pieces[$1].count })
        #expect(booster.advance(booster.start, token: first).1 > 0)
    }
}

@Suite("Preferences")
@MainActor
struct PreferencesTests {
    func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "yappy-tests-\(UUID().uuidString)/preferences.json")
    }

    @Test func roundTripsThroughDisk() throws {
        let url = tempURL()
        let store = PreferencesStore(url: url)
        store.prefs.hotkey = .rightOption
        store.prefs.tapForHandsFree = false
        store.prefs.vocabulary = [.init(text: "Logos")]
        store.prefs.commands = [CustomCommand(phrase: "send it", action: .shortcut(KeyCombo(keyCode: 36, modifiers: 1 << 20, display: "⌘↩")))]
        store.save()
        let reloaded = PreferencesStore(url: url)
        #expect(reloaded.prefs == store.prefs)
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    @Test func missingAndUnknownFieldsFallBackToDefaults() throws {
        let json = #"{"hotkey": "capsLock", "playSounds": false, "somethingNew": 1}"#
        let prefs = try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))
        #expect(prefs.hotkey == .leftOption)
        #expect(prefs.playSounds == false)
        #expect(prefs.hotkeyEnabled)
        #expect(prefs.vocabulary.isEmpty)
    }

    @Test func corruptFileGivesDefaults() throws {
        let url = tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        #expect(PreferencesStore(url: url).prefs == Preferences())
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    @Test func instructionFollowsKeyAndMode() {
        var prefs = Preferences()
        #expect(prefs.tapForHandsFree)
        #expect(prefs.hotkeyInstruction == "Hold Left ⌥ to talk")
        #expect(prefs.hotkeyGesture == "Hold or tap")
        #expect(prefs.hotkeyDetail == "Hold Left ⌥ and speak, or tap it for hands-free.")
        prefs.tapForHandsFree = false
        prefs.hotkey = .fn
        #expect(prefs.hotkeyInstruction == "Hold fn to talk")
        #expect(prefs.hotkeyGesture == "Hold to talk")
    }

    @Test func oldHoldModeMovesToHoldAndTap() throws {
        let old = try JSONDecoder().decode(Preferences.self, from: Data(#"{"hotkeyMode": "hold"}"#.utf8))
        #expect(old.tapForHandsFree)
        let off = try JSONDecoder().decode(Preferences.self, from: Data(#"{"tapForHandsFree": false}"#.utf8))
        #expect(!off.tapForHandsFree)
    }

    @Test func releaseMeansTypeLockOrIgnore() {
        #expect(DictationController.releaseOutcome(wasTap: false, tapForHandsFree: true) == .commit)
        #expect(DictationController.releaseOutcome(wasTap: false, tapForHandsFree: false) == .commit)
        #expect(DictationController.releaseOutcome(wasTap: true, tapForHandsFree: true) == .handsFree)
        #expect(DictationController.releaseOutcome(wasTap: true, tapForHandsFree: false) == .ignore)
        #expect(HotkeyMonitor.minimumHold == .milliseconds(180))
    }
}
