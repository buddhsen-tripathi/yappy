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

    @Test func numbersWhatCanBeUsed() {
        let view = DiveView(screen, commands: [5])
        #expect(view.text == """
            App in front: Slack
            Window: general
            Window: 1 text field "Search" | 2 list item "general" (selected) | 3 button "Say 'hi' now" | 4 slider "Speed"
            In its menus: 5 "View › Reload"
            """)
        #expect(view.entries.map(\.index) == [0, 1, 2, 4, 5])
    }

    /// People count along rows, so a grid stays one area however wide its gaps are.
    @Test func keepsAGridWhole() {
        let cards = (0..<8).map { Self.item(.link, "Video \($0)", CGFloat($0 % 4) * 320, 200 + CGFloat($0 / 4) * 300, 280, 180) }
        let text = DiveView(ScreenSnapshot(app: "Safari", items: cards)).text
        #expect(text.contains("Window:\n row 1: 1 link \"Video 0\" | 2 link \"Video 1\" | 3 link \"Video 2\" | 4 link \"Video 3\"\n row 2: 5 link \"Video 4\""))
    }

    /// A wide gap in a row of tabs doesn't make two areas of it.
    @Test func keepsASingleRowWhole() {
        let tabs = [0, 80, 160, 400, 480].map { Self.item(.tab, "Tab \($0)", CGFloat($0), 0) }, bar = [0, 80, 160].map { Self.item(.button, "Button \($0)", CGFloat($0), 40) }
        let text = DiveView(ScreenSnapshot(app: "Safari", items: tabs + bar)).text
        #expect(text.contains(" row 1: 1 tab \"Tab 0\" | 2 tab \"Tab 80\" | 3 tab \"Tab 160\" | 4 tab \"Tab 400\" | 5 tab \"Tab 480\""))
    }

    @Test func tellsASidebarFromTheContent() {
        let side = (0..<6).map { Self.item(.row, "Place \($0)", 0, CGFloat($0) * 30, 120) }, cards = (0..<3).map { Self.item(.link, "Card \($0)", 300 + CGFloat($0) * 260, 0, 240, 180) }
        let text = DiveView(ScreenSnapshot(app: "Finder", items: side + cards)).text
        #expect(text.contains("Window, left side:\n row 1: 1 list item \"Place 0\"\n row 2:"))
        #expect(text.contains("7 link \"Card 0\" | 8 link \"Card 1\" | 9 link \"Card 2\""))
    }

    @Test func tellsThePageFromTheBrowser() {
        let text = DiveView(ScreenSnapshot(app: "Safari", items: [Self.item(.field, "Address", 0, 0), Self.item(.link, "Home", 0, 80, isOnPage: true)])).text
        #expect(text.contains("Browser:\n 1 text field \"Address\"\nPage:\n 2 link \"Home\""))
    }

    @Test func saysWhichDisplayTheyLookAt() {
        let world = DiveWorld(displays: 2, here: 1, windows: [.init(app: "Maps", display: 2)])
        #expect(world.text == "Display 1 (they are looking at this one): empty\nDisplay 2: Maps" && DiveWorld().text.isEmpty)
    }

    // MARK: Actions

    @Test func readsActionsBack() {
        let view = DiveView(screen, commands: [5])
        func act(_ text: String) -> DiveMind.Act? { if case .act(let act, _) = form.read(text, view, said: "tell them I’m late") { act } else { nil } }
        #expect(act("click 2") == .press(1) && act("click 5") == .press(5) && act("click 9") == nil && act("show 4") == .show(4))
        #expect(act("type \"I'm late\" into 1 then return") == .type("I’m late", into: 0, thenReturn: true))
        #expect(act("type \"2+2=\"") == .type("2+2=", into: nil, thenReturn: false))
        #expect(act("clear 1") == .clear(0) && act("set 4 to \"50%\"") == .set(4, "50%"))
        #expect(act("press \"return\"") == .key(.enter) && act("scroll up") == .scroll(down: false))
        #expect(act("open \"Notes\"") == .open(form.apps[0]) && act("open folder \"Downloads\"") == .folder(.downloads))
        #expect(act("website \"example.com\"") == .website("example.com", in: nil) && act("search web \"flights\"") == .search("flights", in: nil))
        #expect(act("window to display 2") == .window(.display(2)) && act("window beside \"Notes\"") == .window(.beside("Notes")) && act("window left") == .window(.left))
        #expect(act("mac \"sound louder\"") == .mac(.volumeUp) && act("volume 140") == .volume(100) && act("timer 5") == .timer(5))
        #expect(form.read("click 2", view, said: "") == .act(.press(1), text: "click \"general\""))
        for (text, step) in [("done", DiveMind.Step.done), ("cannot", .cannot), ("nothing", .nothing), ("wait", .wait)] { #expect(form.read(text, view, said: "") == step) }
    }

    /// Only what's there can be written.
    @Test func offersWhatIsThere() {
        let world = DiveWorld(displays: 2, here: 1, windows: [.init(app: "Slack", display: 1), .init(app: "Maps", display: 2)])
        let full = form.grammar(DiveView(screen), world, isFirst: true), bare = form.grammar(DiveView(ScreenSnapshot(app: "Slack", items: [])), DiveWorld(), isFirst: false)
        #expect(full.contains("n ::= \"1\" | \"2\" | \"3\" | \"4\"\n") && full.contains("field ::= \"1\"\n") && full.contains("set ::= \"4\"\n"))
        #expect(full.contains("app ::= \"Notes\" | \"Raycast\"\n") && full.contains("to display 2") && full.contains("beside \\\"Maps") && !full.contains("beside \\\"Slack"))
        #expect(full.contains("\"wait\"") && !bare.contains("\"wait\"") && !bare.contains("click") && !bare.contains("to display"))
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
        ("something else", "write hello", "something else"),
        ("see you at nine tomorrow", "Type see you at nine tomorrow.", "see you at nine tomorrow."),
    ])
    func keepsTheWordsSaid(_ words: String, _ said: String, _ exact: String) {
        #expect(DiveMind.exact(words, in: said) == exact)
    }

    @Test func everyDeedSaysSomethingDifferent() { #expect(Set(Deed.all.map(\.says)).count == Deed.all.count) }
}
