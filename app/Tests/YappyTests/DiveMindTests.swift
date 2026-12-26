import CoreGraphics
import Foundation
import Testing
@testable import Yappy

struct DiveMindTests {
    private static func item(_ kind: ScreenItem.Kind, _ name: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat = 60, _ height: CGFloat = 20, isOnPage: Bool? = nil) -> ScreenItem {
        ScreenItem(kind: kind, name: name, frame: CGRect(x: x, y: y, width: width, height: height), isOnPage: isOnPage)
    }

    private let screen = ScreenSnapshot(app: "Slack", window: "general", items: [
        ScreenItem(kind: .field, name: "Search"),
        ScreenItem(kind: .row, name: "general", state: "selected"),
        ScreenItem(kind: .button, name: "Say \"hi\"\nnow"),
        ScreenItem(kind: .button, name: "Send", isEnabled: false),
        ScreenItem(kind: .slider, name: "Speed"),
        ScreenItem(kind: .menuItem, name: "Reload", path: ["View"]),
    ])
    private let form = DiveMind.Form(apps: ["Raycast", "Notes", "Notes"].map { AppEntry(name: $0, url: URL(filePath: "/Applications/\($0).app")) })

    // MARK: The view

    @Test func namesWhatCanBeUsed() {
        let view = DiveView(screen, commands: [5])
        #expect(view.text == """
            App in front: Slack
            Window: general
            Window: text field "Search" | list item "general" (selected) | button "Say 'hi' now" | slider "Speed"
            In its menus: "View › Reload"
            """)
        #expect(view.entries.map(\.index) == [0, 1, 2, 4, 5])
    }

    /// Every name means one thing, also when a name already looks like a counted one.
    @Test func countsThingsWithTheSameName() {
        let items = ["Delete", "Delete #1", "Delete"].map { ScreenItem(kind: .button, name: $0) }
        #expect(DiveView(ScreenSnapshot(app: "Mail", items: items)).entries.map(\.name) == ["Delete #2", "Delete #1", "Delete #3"])
    }

    /// People count along rows, so a grid stays one area however wide its gaps are.
    @Test func keepsAGridWhole() {
        let cards = (0..<8).map { Self.item(.link, "Video \($0)", CGFloat($0 % 4) * 320, 200 + CGFloat($0 / 4) * 300, 280, 180) }
        let text = DiveView(ScreenSnapshot(app: "Safari", items: cards)).text
        #expect(text.contains("Window:\n row 1: link \"Video 0\" | link \"Video 1\" | link \"Video 2\" | link \"Video 3\"\n row 2: link \"Video 4\""))
    }

    /// A wide gap in a row of tabs doesn't make two areas of it.
    @Test func keepsASingleRowWhole() {
        let tabs = [0, 80, 160, 400, 480].map { Self.item(.tab, "Tab \($0)", CGFloat($0), 0) }, bar = [0, 80, 160].map { Self.item(.button, "Button \($0)", CGFloat($0), 40) }
        let text = DiveView(ScreenSnapshot(app: "Safari", items: tabs + bar)).text
        #expect(text.contains(" row 1: tab \"Tab 0\" | tab \"Tab 80\" | tab \"Tab 160\" | tab \"Tab 400\" | tab \"Tab 480\""))
    }

    @Test func tellsASidebarFromTheContent() {
        let side = (0..<6).map { Self.item(.row, "Place \($0)", 0, CGFloat($0) * 30, 120) }, cards = (0..<3).map { Self.item(.link, "Card \($0)", 300 + CGFloat($0) * 260, 0, 240, 180) }
        let text = DiveView(ScreenSnapshot(app: "Finder", items: side + cards)).text
        #expect(text.contains("Window, left side:\n row 1: list item \"Place 0\"\n row 2:"))
        #expect(text.contains("link \"Card 0\" | link \"Card 1\" | link \"Card 2\""))
    }

    @Test func tellsThePageFromTheBrowser() {
        let text = DiveView(ScreenSnapshot(app: "Safari", items: [Self.item(.field, "Address", 0, 0), Self.item(.link, "Home", 0, 80, isOnPage: true)])).text
        #expect(text.contains("Browser:\n text field \"Address\"\nPage:\n link \"Home\""))
    }

    @Test func saysWhichDisplayTheyLookAt() {
        let world = DiveWorld(displays: 2, here: 1, windows: [.init(app: "Maps", display: 2)])
        #expect(world.text == "Display 1 (they are looking at this one): empty\nDisplay 2: Maps" && DiveWorld().text.isEmpty)
    }

    // MARK: Actions

    @Test func refusesBorrowedOrPartialText() {
        let view = DiveView(screen)
        let said = "new email to dana@acme.com with the subject lunch"
        #expect(form.read(#"type "I'm outside" into "Search" then return"#, view, said: said) == .cannot)
        #expect(form.read(#"search web "I'm outside""#, view, said: said) == .cannot)
        #expect(DiveMind.exact("dana", in: said) == nil)
        #expect(DiveMind.exact("dana@acme.com", in: said) == "dana@acme.com")
        #expect(DiveMind.exact("email with lunch", in: said) == nil)
        #expect(DiveMind.exact("", in: said) == nil)
    }

    @Test func calculatorCanTranslateSpeechOnlyOnAKeypad() {
        let buttons = Array(0...9).map(String.init) + ["Add", "Equals"]
        let view = DiveView(ScreenSnapshot(app: "Calculator", items: buttons.map { ScreenItem(kind: .button, name: $0) }))
        let sum = #"type "2+2=""#
        #expect(form.read(sum, view, said: "two plus two") == .act(.type("2+2=", into: nil, thenReturn: false), text: sum))
        #expect(form.read(sum + " then return", view, said: "two plus two") == .cannot)
        #expect(form.read(#"type "unrelated""#, view, said: "two plus two") == .cannot)
    }

    @Test func anUnselectedDestinationCannotReceiveTextThroughTheCurrentOne() {
        let view = DiveView(ScreenSnapshot(app: "Chat", items: [
            ScreenItem(kind: .row, name: "Support", state: "selected"),
            ScreenItem(kind: .row, name: "Garden Club"),
            ScreenItem(kind: .field, name: "Message Support"),
        ]))
        let attempt = #"type "hello" into "Message Support" then return"#
        guard case .missing(let missing) = form.read(attempt, view, said: "post hello to Garden Club") else {
            Issue.record("A conflicting destination was allowed")
            return
        }
        #expect(missing.unselected == "Garden Club")
        #expect(view.conflictingSelection(for: "Message Support", payload: "hello Garden Club", said: "post hello Garden Club") == nil)
    }

    @Test func multiFieldFormsSeparateTypingAndSubmission() {
        let view = DiveView(ScreenSnapshot(app: "Calendar", items: [
            ScreenItem(kind: .field, name: "Title"), ScreenItem(kind: .field, name: "Venue"),
        ]))
        let text = #"type "Tour" into "Title""#
        #expect(form.read(text + " then return", view, said: "new event Tour") == .act(.type("Tour", into: 0, thenReturn: false), text: text))
        let write = DiveMind.Act.type("Tour", into: 0, thenReturn: false)
        #expect(write.observation(after: text, from: view.screen, to: view.screen) == #"the text in "Title" was verified"#)
        var errand = DiveMind.Errand(said: "new event Tour")
        errand.record(write, text: text, before: view.screen, after: view.screen)
        #expect(errand.fillingForm)
        for action in [#"click "Publish""#, #"press "return""#, #"type "Tour""#, #"clear "Title""#] {
            #expect(form.read(action, view, said: errand.said, fillingForm: errand.fillingForm) == .cannot)
        }
        let browser = DiveView(ScreenSnapshot(app: "Browser", items: [
            ScreenItem(kind: .field, name: "URL"), ScreenItem(kind: .field, name: "Search", isOnPage: true),
        ]))
        #expect(browser.allowsInlineReturn(in: browser.entry(called: "Search")))
        #expect(!browser.allowsInlineReturn(in: nil))
    }

    @Test func unverifiedSubmissionsCannotContinue() {
        #expect(DiveMind.Act.type("hello", into: 0, thenReturn: true).requiresVisibleChange(on: screen))
        #expect(DiveMind.Act.key(.enter).requiresVisibleChange(on: screen))
        #expect(DiveMind.Act.press(3).requiresVisibleChange(on: screen))
        #expect(!DiveMind.Act.type("hello", into: 0, thenReturn: false).requiresVisibleChange(on: screen))
    }

    @Test func keysReachTheInjector() {
        #expect(DiveMind.Key.allCases.map(\.injectorKey) == [.enter, .escape, .space, .tab, .backspace])
        #expect(DiveMind.Key.enter.injectorKey == TextInjector.Key(rawValue: "enter"))
    }

    @Test func ambiguousMenuSuffixIsNotAClick() {
        let items = ["File", "Edit"].map { ScreenItem(kind: .menuItem, name: "Delete", path: [$0]) }
        let view = DiveView(ScreenSnapshot(app: "Mail", items: items), commands: [0, 1])
        #expect(view.entry(called: "delete") == nil)
        #expect(view.entry(called: "File › Delete")?.index == 0)
    }

    @Test func readsActionsBack() {
        let view = DiveView(screen, commands: [5])
        func act(_ text: String) -> DiveMind.Act? { if case .act(let act, _) = form.read(text, view, said: "tell them I’m late flights") { act } else { nil } }
        #expect(act("click \"general\"") == .press(1) && act("click \"View › Reload\"") == .press(5) && act("show slider \"Speed\"") == .show(4))
        #expect(act("type \"I'm late\" into text field \"Search\" then return") == .type("I’m late", into: 0, thenReturn: true))
        #expect(act("type \"2+2=\"") == nil)
        #expect(act("clear \"Search\"") == .clear(0) && act("set \"Speed\" to \"50%\"") == .set(4, "50%"))
        #expect(act("press \"return\"") == .key(.enter) && act("press \"general\"") == .press(1) && act("click \"reload\"") == .press(5) && act("scroll up") == .scroll(down: false))
        #expect(act("open \"Notes\"") == .open(form.apps[0]) && act("open folder \"Downloads\"") == .folder(.downloads))
        #expect(act("website \"example.com\"") == .website("example.com", in: nil) && act("search web \"flights\"") == .search("flights", in: nil))
        #expect(act("window to display 2") == .window(.display(2)) && act("window beside \"Notes\"") == .window(.beside("Notes")) && act("window left") == .window(.left))
        #expect(act("mac \"sound louder\"") == .mac(.volumeUp) && act("volume 140") == .volume(100) && act("timer 5") == .timer(5))
        #expect(form.read("click list item \"General\"", view, said: "") == .act(.press(1), text: "click \"general\""))
        for (text, step) in [("done", DiveMind.Step.done), ("cannot", .cannot), ("nothing", .nothing), ("wait", .wait)] { #expect(form.read(text, view, said: "") == step) }
    }

    /// Something that isn't there is said to be missing, and nothing near it is used instead.
    @Test func saysWhatIsMissing() {
        let view = DiveView(screen, commands: [5])
        func missing(_ text: String) -> DiveMind.Missing? { if case .missing(let missing) = form.read(text, view, said: "") { missing } else { nil } }
        #expect(missing("quit \"Spotify\"")?.message == "There's no Spotify on this Mac")
        #expect(missing("click \"hi\"")?.told == "You tried click \"hi\", but there is no \"hi\" on this screen. There is \"Say 'hi' now\".")
        #expect(missing("click \"Send\"") != nil, "it's there, but can't be used")
        #expect(["type \"hello\" into \"Message\" then return", "set \"Sound\" to \"40%\"", "clear \"Message\"", "show \"Share\""].allSatisfy { missing($0)?.isApp == false })
    }

    /// Reaching a field or a slider clicks it, and nobody is asked first. So "type into Send" must never reach the button.
    @Test func onlyClicksWhatItMayClick() {
        let mail = DiveView(ScreenSnapshot(app: "Mail", items: ["Send", "Delete"].map { ScreenItem(kind: .button, name: $0) }))
        for action in ["type \"hi\" into \"Send\"", "clear \"Send\"", "set \"Send\" to \"on\""] {
            guard case .missing(let missing) = form.read(action, mail, said: "") else { Issue.record("\(action) was allowed"); continue }
            #expect(!missing.kind.isEmpty && missing.near.isEmpty)
        }
        #expect(form.read("press \"Delete\"", mail, said: "") == .act(.press(1), text: "click \"Delete\""))
        #expect(form.read("press \"delete\"", mail, said: "") == .act(.press(1), text: "click \"Delete\""))
        #expect(form.read("press \"Return\"", mail, said: "") == .act(.key(.enter), text: "press \"Return\""))
    }

    /// Any action can be written, whatever is on the screen. Only displays and windows are listed.
    @Test func offersEveryAction() {
        let two = DiveWorld(displays: 2, here: 1, windows: [.init(app: "Slack", display: 1), .init(app: "Maps", display: 2)])
        let first = form.grammar(two, front: "Slack", isFirst: true), later = form.grammar(DiveWorld(), front: "Slack", isFirst: false)
        #expect(["\"click \" thing", "\"set \" thing", "\"open \" name", "\"nothing\""].allSatisfy { first.contains($0) && later.contains($0) })
        #expect(first.contains("to display 2") && first.contains("beside \\\"Maps") && !first.contains("beside \\\"Slack") && !later.contains("to display"))
        #expect(first.contains("\"wait\"") && !later.contains("\"wait\""))
    }

    // MARK: What an action did

    @Test func saysWhatChanged() {
        func settings(_ window: String, _ items: [ScreenItem], says: [String] = []) -> ScreenSnapshot { ScreenSnapshot(app: "Settings", window: window, items: items, texts: says) }
        func toggle(_ state: String) -> ScreenItem { ScreenItem(kind: .toggle, name: "Bluetooth", state: state) }
        let on = settings("Bluetooth", [toggle("on")]), off = settings("Bluetooth", [toggle("off")])
        #expect(DiveMind.change(after: "click \"Bluetooth\"", from: on, to: off) == "\"Bluetooth\" is off, not on")
        #expect(DiveMind.change(after: "click \"Bluetooth\"", from: on, to: on) == "nothing on the screen looks different")
        #expect(DiveMind.change(after: "volume 40", from: on, to: on) == nil, "it doesn't show there")
        #expect(DiveMind.change(after: "type \"hi\" into \"Search\"", from: on, to: on) == nil, "what's typed is never read")
        #expect(DiveMind.change(after: "open \"Slack\"", from: on, to: screen) == "Slack is in front")
        let names = (1...5).map { ScreenItem(kind: .link, name: "Item \($0)") }
        #expect(DiveMind.change(after: "click \"Sound\"", from: on, to: settings("Sound", names, says: ["Output"]))
            == "the window is \"Sound\", it says \"Output\", there is now \"Item 1\", \"Item 2\", \"Item 3\" and 2 more, \"Bluetooth\" went away")
        #expect(DiveMind.Act.press(0).isUndoneByRepeating(on: on) && !DiveMind.Act.press(0).isUndoneByRepeating(on: settings("", names)))
        #expect(DiveMind.done(["click \"A\"", "click \"B\""], changed: "it says \"5\"") == "You have already done: click \"A\"; click \"B\". After the last one, it says \"5\". Is anything left?")
    }

    // MARK: The keypad

    @Test func pressesASumOnTheKeypad() {
        let names = (0...9).map(String.init) + ["Clear", "Add", "Equals", "e", "X to the Y", "Log Base 10", "Open Parenthesis", "Close Parenthesis"]
        let items = names.map { ScreenItem(kind: .button, name: $0) }
        func pressed(_ sum: String) -> [String]? { Keypad.presses(for: sum, in: items)?.map { names[$0] } }
        #expect(Keypad.isShowing(in: items) && !Keypad.isShowing(in: Array(items.dropFirst())))
        #expect(pressed("e^24=") == ["Clear", "Clear", "e", "X to the Y", "2", "4", "Equals"])
        #expect(pressed("log(45)=") == ["Clear", "Clear", "Log Base 10", "4", "5", "Close Parenthesis", "Equals"])
        #expect(pressed("+12=") == ["Add", "1", "2", "Equals"] && pressed("tan(3)") == nil)
    }

    // MARK: Windows

    @Test func putsAWindowBesideAnother() {
        let visible = CGRect(x: 0, y: 0, width: 1400, height: 800), size = CGSize(width: 500, height: 600)
        let right = MacActionRunner.beside(CGRect(x: 100, y: 100, width: 300, height: 400), size: size, in: visible)
        let left = MacActionRunner.beside(CGRect(x: 1000, y: 100, width: 300, height: 400), size: size, in: visible)
        #expect(right.minX == 400 && left.maxX == 1000 && visible.contains(right) && visible.contains(left))
    }

    // MARK: Words

    @Test(arguments: [
        ("I'll be late", "write that I’ll be late.", "I’ll be late"),
        ("see you at nine", "Type see you at nine tomorrow.", "see you at nine"),
        ("Hello, Sam. Thanks", "put down hello Sam, thanks", "hello Sam, thanks"),
        ("see you at nine tomorrow", "Type see you at nine tomorrow.", "see you at nine tomorrow."),
    ])
    func keepsTheWordsSaid(_ words: String, _ said: String, _ exact: String) {
        #expect(DiveMind.exact(words, in: said) == exact)
    }

    @Test func everyDeedSaysSomethingDifferent() { #expect(Set(Deed.all.map(\.says)).count == Deed.all.count) }
}
