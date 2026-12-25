import Foundation

/// How Yappy Dive works out what to do. One question, asked again after every action until it's answered with "done":
/// here is the screen, here is what they said and what has been done about it, so what is the next action? Gemma first
/// says in plain words what they want and what the screen shows of it, and then writes the action. Saying it first is
/// what lets it notice that something went wrong.
///
/// The actions are the few things anyone does at a Mac. There is none for a particular app or way of asking.
struct DiveMind: Sendable {
    /// One thing to do. Controls are indices into the screen's items.
    enum Act: Equatable, Sendable {
        case press(Int), show(Int), clear(Int), set(Int, String)
        case type(String, into: Int?, thenReturn: Bool), key(Key), scroll(down: Bool)
        case open(AppEntry), quit(AppEntry), folder(Deed.Folder)
        case website(String, in: AppEntry?), search(String, in: AppEntry?)
        case window(Place), mac(Deed), volume(Int), timer(Int)
    }

    enum Key: String, CaseIterable, Sendable { case enter = "return", escape, space, tab, delete }

    enum Place: Equatable, Sendable { case display(Int), beside(String), left, right, full, middle, minimized, closed }

    enum Step: Equatable, Sendable {
        /// `text` is the action with names instead of numbers, for remembering what was done.
        case act(Act, text: String)
        case done, cannot
        /// They weren't talking to the Mac.
        case nothing
        /// They stopped halfway through a sentence.
        case wait
    }

    struct Answer: Equatable, Sendable { let goal: String, seen: String, step: Step }

    /// A request that's over.
    struct Earlier: Equatable, Sendable, Codable { let app: String, said: String, done: [String] }

    /// One request, and how far it has come.
    struct Errand: Equatable, Sendable {
        let said: String
        var goal: String?, done: [String] = [], earlier: [Earlier] = []
    }

    let gemma: Gemma
    /// Only for finding, among hundreds of controls and menu commands, the ones near a request.
    let names: DecisionModel
    let form: Form

    /// Reads the instructions ahead, so the first request doesn't wait for them.
    init(gemma: Gemma, names: DecisionModel, apps: [AppEntry]) async throws {
        (self.gemma, self.names, form) = (gemma, names, Form(apps: apps))
        try await gemma.read(opening + [.init(role: .user, text: "")])
    }

    /// What every question starts with, so it's read only once.
    private var opening: [Gemma.Message] { [.init(role: .system, text: instructions)] + DiveExamples.turns }

    private var instructions: String {
        """
        You work a Mac for someone who is talking to it. You are shown their screen, area by area and row by row, with a number \
        on everything that can be used. Do what they want one action at a time: after each action you are shown the screen again, \
        until it's done.

        Answer in three lines.
        Goal: what they want, in plain words.
        Screen: what the screen shows of that now, and which numbered thing matters.
        Action: the next action.

        The actions, as they are written:
        click 12
        type "hello there" into 3
        type "hello there" into 3 then return - to submit it
        type "sqrt(2)+3^4=" - a whole sum, on a calculator
        clear 3 - empties a text field
        set 5 to "80%" - a slider or a pop-up menu
        press "escape" - or "return", "space", "tab", "delete"
        scroll down - or up
        open "Podcasts" - or quit "Podcasts"
        open folder "Downloads"
        website "bbc.com" - or website "bbc.com" in "Safari", when they name a browser
        search web "weather in Oslo" - when the screen has no search of its own
        window left - or right, full, middle, minimized, closed
        window to display 2
        window beside "Photos"
        mac "sound louder" - or "\(Deed.all.map(\.says).filter { $0 != Deed.volumeUp.says }.joined(separator: "\", \""))"
        volume 70
        timer 30
        show 4 - only when they ask where something is
        done - what they want has been done
        cannot - no action here can do it
        nothing - they are not asking the Mac for anything
        wait - they stopped in the middle of a sentence

        Browsers: \(form.browsers.map(\.name).joined(separator: ", "))
        """
    }

    // MARK: The question

    /// The screen as it's shown for this request.
    func view(_ screen: ScreenSnapshot, for said: String) async throws -> DiveView {
        let shown = screen.items.indices.filter { !screen.items[$0].isMenu && screen.items[$0].isEnabled }
        var kept: Set<Int>?
        if shown.count > DiveView.limit {
            let near = try await names.closest(to: [said], among: shown.map { DecisionModel.text(screen.items[$0]) }, limit: DiveView.limit)
            kept = Set(near.map { shown[$0] })
        }
        let menus = screen.items.indices.filter { i in
            let item = screen.items[i]
            return item.kind == .menuItem && item.isEnabled && Self.sameEverywhere.isDisjoint(with: item.path)
                && !Self.hidesOrQuits.contains(item.shortcut ?? "") && (item.shortcut != nil && item.path.count == 1 || Self.placesBeen.isDisjoint(with: item.path))
        }
        let near = try await names.closest(to: [said], among: menus.map { DecisionModel.text(screen.items[$0]) }, limit: 8)
        return DiveView(screen, kept: kept, commands: near.map { menus[$0] })
    }

    /// Menus every Mac app has, whose commands are actions of their own here.
    private static let sameEverywhere: Set<String> = ["Move & Resize", "Full Screen Tile", "Services", "AutoFill"]
    /// Menus that list pages: they would bury what's on this one.
    private static let placesBeen: Set<String> = ["History", "Bookmarks"]
    private static let hidesOrQuits: Set<String> = ["⌘Q", "⌥⌘Q", "⌘H", "⌥⌘H"]

    static func question(_ view: DiveView, _ world: DiveWorld, _ errand: Errand) -> String {
        var parts = [world.text, view.text].filter { !$0.isEmpty }
        if !errand.earlier.isEmpty {
            parts.append("Earlier, and finished:\n" + errand.earlier.map { "\"\(DiveView.oneLine($0.said))\" in \($0.app): \($0.done.joined(separator: "; "))" }.joined(separator: "\n"))
        }
        parts.append("They said: \"\(DiveView.oneLine(errand.said))\"")
        if !errand.done.isEmpty { parts.append(done(errand.done)) }
        return parts.joined(separator: "\n\n")
    }

    /// Asking whether anything is left keeps it from doing the same thing twice.
    static func done(_ actions: [String]) -> String { "You have already done: \(actions.joined(separator: "; ")). Is anything left?" }

    /// Reads a screen before the request is known, so the answer comes sooner.
    func read(_ screen: ScreenSnapshot, in world: DiveWorld) async throws {
        let view = DiveView(screen)
        guard view.entries.count <= DiveView.limit else { return }
        try await gemma.read(opening + [.init(role: .user, text: [world.text, view.text].filter { !$0.isEmpty }.joined(separator: "\n\n"))])
    }

    /// The next thing to do about a request, on this screen.
    func next(_ errand: Errand, on screen: ScreenSnapshot, in world: DiveWorld) async throws -> Answer {
        let view = try await view(screen, for: errand.said)
        let wrote = Written()
        try await gemma.write(opening + [.init(role: .user, text: Self.question(view, world, errand))],
                              grammar: form.grammar(view, world, isFirst: errand.done.isEmpty), limit: 200) { wrote.lines.append($0) }
        func line(_ name: String) -> String { wrote.lines.first { $0.hasPrefix(name) }.map { String($0.dropFirst(name.count)) } ?? "" }
        guard let step = form.read(line("Action: "), view, said: errand.said) else { throw Gemma.Failure.stopped }
        return Answer(goal: errand.goal ?? line("Goal: "), seen: line("Screen: "), step: step)
    }

    /// Set and read one after the other, inside a single call to Gemma.
    private final class Written: @unchecked Sendable { var lines: [String] = [] }

    /// How actions are written, and what they mean when read back.
    struct Form: Sendable {
        let apps: [AppEntry], browsers: [AppEntry]

        init(apps: [AppEntry]) {
            var seen = Set<String>()
            self.apps = apps.filter { seen.insert($0.name).inserted }.sorted { $0.name < $1.name }
            browsers = self.apps.filter { ScreenReader.opensLinks($0.url) }
        }

        /// What can be written: only numbers, apps and displays that are there.
        func grammar(_ view: DiveView, _ world: DiveWorld, isFirst: Bool) -> String {
            func any(_ words: [String]) -> String { words.map { Self.literal($0) }.joined(separator: " | ") }
            func numbers(_ isWanted: (ScreenItem) -> Bool) -> [String] { view.entries.indices.filter { isWanted(view.screen.items[view.entries[$0].index]) }.map { "\($0 + 1)" } }
            let all = numbers { _ in true }, fields = numbers { $0.kind == .field }, sets = numbers { [.slider, .popup].contains($0.kind) }
            var acts = [#""type \"" words "\"" return?"#, #""press \"" key "\"""#, #""scroll down""#, #""scroll up""#, #""open \"" app "\"""#, #""quit \"" app "\"""#,
                        #""open folder \"" folder "\"""#, #""website \"" [a-z0-9./-]{3,60} "\"" browser?"#, #""search web \"" words "\"" browser?"#,
                        #""window " place"#, #""mac \"" deed "\"""#, #""volume " [0-9]{1,3}"#, #""timer " [0-9]{1,3}"#, #""done""#, #""cannot""#]
            if isFirst { acts += [#""nothing""#, #""wait""#] }
            var rules = ["return ::= \" then return\"", "words ::= [^\"\\n]{1,300}", "key ::= " + any(Key.allCases.map(\.rawValue)), "app ::= " + any(apps.map { DiveView.quotable($0.name) }),
                         "folder ::= " + any(Deed.Folder.allCases.map { $0.rawValue.capitalized }), "deed ::= " + any(Deed.all.map(\.says)),
                         #"browser ::= " in \"" ("# + any(browsers.map { DiveView.quotable($0.name) } + ["the usual one"]) + #") "\"""#]
            var places = ["left", "right", "full", "middle", "minimized", "closed"]
            if world.displays > 1 { places += (1...world.displays).map { "to display \($0)" } }
            rules.append("place ::= " + any(places + world.windows.map(\.app).filter { $0 != view.screen.app }.map { "beside \"\(DiveView.quotable($0))\"" }))
            if !all.isEmpty { acts += [#""click " n"#, #""show " n"#]; rules.append("n ::= " + any(all)) }
            if !fields.isEmpty { acts += [#""type \"" words "\" into " field return?"#, #""clear " field"#]; rules.append("field ::= " + any(fields)) }
            if !sets.isEmpty { acts.append(#""set " set " to \"" words "\"""#); rules.append("set ::= " + any(sets)) }
            return (["root ::= \"Goal: \" [^\\n]{2,140} \"\\nScreen: \" [^\\n]{2,200} \"\\nAction: \" act", "act ::= " + acts.joined(separator: " | ")] + rules).joined(separator: "\n") + "\n"
        }

        private static func literal(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }

        /// Turns an action back into something to do. `said` gives typed words the spelling they were said with.
        func read(_ action: String, _ view: DiveView, said: String) -> Step? {
            switch action {
            case "done": return .done
            case "cannot": return .cannot
            case "nothing": return .nothing
            case "wait": return .wait
            default: break
            }
            // Quoted parts are at odd places: verb, quoted, rest, quoted, rest.
            let parts = action.split(separator: "\"", omittingEmptySubsequences: false).map(String.init)
            let words = parts[0].split(separator: " ").map(String.init), first = parts.count > 1 ? parts[1] : "", rest = parts.count > 2 ? parts[2] : ""
            func entry(_ words: [String]) -> DiveView.Entry? {
                words.lazy.compactMap { Int($0) }.first.flatMap { view.entries.indices.contains($0 - 1) ? view.entries[$0 - 1] : nil }
            }
            func app(_ name: String) -> AppEntry? { apps.first { DiveView.quotable($0.name) == name } }
            let own = entry(words), number = words.last.flatMap(Int.init), browser = parts.count > 3 ? app(parts[3]) : nil
            func on(_ act: (Int) -> Act, _ verb: String, _ more: String = "") -> Step? { own.map { .act(act($0.index), text: "\(verb) \"\($0.name)\"\(more)") } }
            func plain(_ act: Act?) -> Step? { act.map { .act($0, text: action) } }
            switch words.first {
            case "click": return on(Act.press, "click")
            case "show": return on(Act.show, "show")
            case "clear": return on(Act.clear, "clear")
            case "set": return on({ .set($0, first) }, "set", " to \"\(first)\"")
            case "type":
                let field = entry(rest.split(separator: " ").map(String.init)), typed = DiveMind.exact(first, in: said), sends = rest.hasSuffix("then return")
                return .act(.type(typed, into: field?.index, thenReturn: sends),
                            text: "type \"\(typed)\"" + (field.map { " into \"\($0.name)\"" } ?? "") + (sends ? " then return" : ""))
            case "press": return plain(Key(rawValue: first).map(Act.key))
            case "scroll": return plain(.scroll(down: action.hasSuffix("down")))
            case "open" where words.last == "folder": return plain(Deed.Folder(rawValue: first.lowercased()).map(Act.folder))
            case "open": return plain(app(first).map(Act.open))
            case "quit": return plain(app(first).map(Act.quit))
            case "website": return plain(.website(first, in: browser))
            case "search": return plain(.search(first, in: browser))
            case "volume": return plain(number.map { .volume(min(100, $0)) })
            case "timer": return plain(number.map(Act.timer))
            case "mac": return plain(Deed.all.first { $0.says == first }.map(Act.mac))
            case "window":
                let place: Place? = switch words.dropFirst().first {
                case "to": number.map(Place.display)
                case "beside": .beside(first)
                case "left": .left
                case "right": .right
                case "full": .full
                case "middle": .middle
                case "minimized": .minimized
                case "closed": .closed
                default: nil
                }
                return plain(place.map(Act.window))
            default: return nil
            }
        }
    }

    /// The words as they were said: Gemma may tidy them, or stop before the end of something long.
    static func exact(_ words: String, in said: String) -> String {
        let spoken = said.split(separator: " "), wanted = MacAction.words(words)
        guard !wanted.isEmpty else { return words }
        // Where each spoken word's letters are, so punctuation doesn't get in the way.
        let parts = spoken.enumerated().flatMap { i, word in MacAction.words(String(word)).map { (i, $0) } }
        func text(_ from: Int, _ to: Int) -> String {
            let found = spoken[from...to].joined(separator: " ")
            // The speech model ends everything with a full stop; a few words aren't a sentence.
            return to == spoken.count - 1 && to - from < 3 && found.hasSuffix(".") ? String(found.dropLast()) : found
        }
        for start in parts.indices where parts[start...].map(\.1).starts(with: wanted) { return text(parts[start].0, parts[start + wanted.count - 1].0) }
        // Cut short: everything from where it began.
        let opening = wanted.prefix(8)
        if words.count >= 290, let start = parts.indices.first(where: { parts[$0...].map(\.1).starts(with: opening) }) { return text(parts[start].0, spoken.count - 1) }
        return words
    }
}

/// Something Yappy does itself, whatever app is in front, and how it's put to Gemma.
enum Deed: Equatable, Hashable, Sendable, CaseIterable {
    case volumeUp, volumeDown, mute, playPause, next, previous, screenshot, brighter, dimmer, lock, latestDownload

    enum Folder: String, CaseIterable, Sendable { case downloads, desktop, documents, pictures, movies, music, applications, home }

    static var all: [Deed] { allCases }

    var says: String {
        switch self {
        case .volumeUp: "sound louder"
        case .volumeDown: "sound quieter"
        case .mute: "sound off"
        case .playPause: "play or pause"
        case .next: "next song"
        case .previous: "previous song"
        case .screenshot: "take a screenshot"
        case .brighter: "display brighter"
        case .dimmer: "display dimmer"
        case .lock: "lock the screen"
        case .latestDownload: "open the latest download"
        }
    }
}
