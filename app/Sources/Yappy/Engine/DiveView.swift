import CoreGraphics
import Foundation

/// The displays and the windows on them, which no single app can tell.
struct DiveWorld: Equatable, Sendable, Codable {
    struct Window: Equatable, Sendable, Codable { let app: String, display: Int }

    var displays = 1
    /// The display they are looking at, counted from 1.
    var here = 1
    /// Front to back, one for each app.
    var windows: [Window] = []

    var text: String {
        let shown = windows.prefix(8)
        guard displays > 1 else { return shown.isEmpty ? "" : "Windows: " + shown.map(\.app).joined(separator: ", ") }
        return (1...displays).map { display in
            let apps = shown.filter { $0.display == display }.map(\.app)
            return "Display \(display)\(display == here ? " (they are looking at this one)" : ""): \(apps.isEmpty ? "empty" : apps.joined(separator: ", "))"
        }.joined(separator: "\n")
    }
}

/// A screen the way someone would describe it over the phone: which areas it has, and what's in each, row by row.
/// Everything that can be used has a name of its own. There are no numbers to pick from: Gemma took "row 9", or the
/// 12 of "12 times 12", for one of them. It comes only from where things are, so it works the same in every app.
struct DiveView: Sendable {
    struct Entry: Equatable, Sendable { let name: String, index: Int }

    private(set) var entries: [Entry] = []
    /// How many things have the same name, and how many of those have been named so far.
    private var often: [String: Int] = [:], named: [String: Int] = [:]
    private(set) var text = ""
    let screen: ScreenSnapshot

    /// The most controls listed; past it, only the ones nearest to the request.
    static let limit = 150

    /// `kept` are the items to list when there are too many, `commands` the menu commands that may fit.
    init(_ screen: ScreenSnapshot, kept: Set<Int>? = nil, commands: [Int] = []) {
        self.screen = screen
        let usable = screen.items.indices.filter {
            let item = screen.items[$0]
            return !item.isMenu && item.isEnabled && !item.name.isEmpty && kept?.contains($0) != false
        }
        often = Dictionary(grouping: (usable + commands).map { Self.name(screen.items[$0]) }, by: \.self).mapValues(\.count)
        var lines = ["App in front: \(screen.app)"]
        if let window = screen.window, !window.isEmpty { lines.append("Window: \(Self.quotable(window))") }
        let hasPage = usable.contains { screen.items[$0].isOnPage == true }
        if hasPage { add("Browser", usable.filter { screen.items[$0].isOnPage != true }, to: &lines) }
        add(hasPage ? "Page" : "Window", hasPage ? usable.filter { screen.items[$0].isOnPage == true } : usable, to: &lines)
        let names = Set(entries.map(\.name)), texts = (screen.texts ?? []).map(Self.quotable).filter { !names.contains($0) && !$0.isEmpty }
        if !texts.isEmpty { lines.append("It says: " + texts.prefix(8).map { "\"\($0)\"" }.joined(separator: ", ")) }
        if !commands.isEmpty {
            lines.append("In its menus: " + commands.map { "\"\(label($0))\"" }.joined(separator: " | "))
        }
        text = lines.joined(separator: "\n")
    }

    private static func word(_ kind: ScreenItem.Kind) -> String { kind == .toggle ? "switch" : kind.word }
    /// Every word that can stand before a name.
    static let kinds = ScreenItem.Kind.allCases.map(word)

    private static func name(_ item: ScreenItem) -> String { quotable(item.isMenu ? item.trail : item.name) }

    /// What it's called here. Things with the same name are counted: "Delete #1", "Delete #2".
    private mutating func label(_ index: Int) -> String {
        let name = Self.name(screen.items[index])
        var label = name
        if often[name, default: 0] > 1 {
            repeat {
                named[name, default: 0] += 1
                label = "\(name) #\(named[name, default: 0])"
            } while often[label] != nil
        }
        entries.append(Entry(name: label, index: index))
        return label
    }

    // MARK: Finding things

    /// What someone means by a name: exactly that, in other capitals, or the last part of a menu command's.
    func entry(called name: String, among kinds: [ScreenItem.Kind] = ScreenItem.Kind.allCases) -> Entry? {
        let small = name.lowercased(), some = entries.filter { kinds.contains(screen.items[$0.index].kind) }
        let matched = some.filter { $0.name.lowercased() == small }
        if !matched.isEmpty { return matched.count == 1 ? matched[0] : nil }
        let ends = some.filter { $0.name.lowercased().hasSuffix("› " + small) }
        return ends.count == 1 ? ends[0] : nil
    }

    /// In a form with multiple inputs, editing one field and submitting the form are separate
    /// decisions. A browser's address bar is outside the page's form.
    func allowsInlineReturn(in field: Entry?) -> Bool {
        Self.fields(in: screen, alongside: field?.index).count == 1
    }

    static func fields(in screen: ScreenSnapshot, alongside index: Int?) -> [Int] {
        let onPage = index.map { screen.items[$0].isOnPage == true }
        return screen.items.indices.filter {
            let item = screen.items[$0]
            return item.kind == .field && item.isEnabled && (onPage == nil || onPage == (item.isOnPage == true))
        }
    }

    /// A write in a list/detail view may go to the currently selected conversation or document.
    /// If the request names another row outside the text to insert, ask the planner to look again.
    /// The match can veto a write, never authorize one or pick a replacement.
    func conflictingSelection(for field: String?, payload: String, said: String) -> String? {
        let rows = screen.items.filter { $0.kind == .row && $0.isEnabled && !$0.name.isEmpty }
        guard rows.contains(where: { $0.state == "selected" }) else { return nil }
        func tokens(_ text: String) -> String { " " + MacAction.words(text).joined(separator: " ") + " " }
        let request = tokens(said), body = tokens(payload), destination = tokens(field ?? screen.window ?? "")
        for row in rows where row.state != "selected" {
            let words = MacAction.words(row.name)
            guard let first = words.first else { continue }
            let full = tokens(row.name)
            let match = request.contains(full) ? full : " \(first) "
            guard request.contains(match), !body.contains(match), !destination.contains(match) else { continue }
            if match != full, rows.filter({ MacAction.words($0.name).first == first }).count != 1 { continue }
            return Self.quotable(row.name)
        }
        return nil
    }

    /// Names that have this one in them.
    func names(near name: String, among kinds: [ScreenItem.Kind]) -> [String] {
        let small = name.lowercased()
        return Array(entries.lazy.filter { kinds.contains(screen.items[$0.index].kind) }.map(\.name).filter { $0.lowercased().contains(small) }.prefix(3))
    }

    // MARK: Areas

    private typealias Placed = (index: Int, frame: CGRect)

    private mutating func add(_ whole: String, _ items: [Int], to lines: inout [String]) {
        let placed: [Placed] = items.compactMap { i in screen.items[i].frame.map { (i, $0) } }
        guard let first = placed.first else {
            // Nothing says where it is: still something to use.
            if !items.isEmpty { lines.append("\(whole): " + items.map { describe($0) }.joined(separator: " | ")) }
            return
        }
        let all = placed.reduce(first.frame) { $0.union($1.frame) }, areas = Self.areas(placed)
        for area in areas {
            let frame = area.reduce(area[0].frame) { $0.union($1.frame) }, rows = Self.rows(area)
            lines.append(areas.count == 1 ? "\(whole):" : "\(whole), \(Self.place(of: frame, in: all)):")
            // The same button on every card would be counted as one of the things in the row.
            let often = Dictionary(grouping: area, by: { screen.items[$0.index].name }).filter { $0.value.count > 2 }.keys
            for (k, row) in rows.enumerated() {
                let main = row.filter { !often.contains(screen.items[$0.index].name) }, extra = row.filter { often.contains(screen.items[$0.index].name) }
                let text = main.map { describe($0.index) }.joined(separator: " | ")
                let more = extra.map { describe($0.index) }.joined(separator: " | ")
                lines.append((rows.count > 1 ? " row \(k + 1): " : " ") + [text, more].filter { !$0.isEmpty }.joined(separator: " || "))
            }
        }
    }

    private mutating func describe(_ index: Int) -> String {
        let item = screen.items[index]
        return "\(Self.word(item.kind)) \"\(label(index))\"" + (item.state.map { " (\(Self.quotable($0)))" } ?? "")
    }

    /// Splits at the widest empty bands, as the eye does, but never through a grid: its rows are what people count.
    private static func areas(_ items: [Placed], depth: Int = 0) -> [[Placed]] {
        guard items.count > 3, depth < 5 else { return [items] }
        let across = gaps(items) { ($0.minX, $0.maxX) }.filter { $0.size >= 24 }, down = gaps(items) { ($0.minY, $0.maxY) }.filter { $0.size >= 14 }
        let cuts = (across.map { (gap: $0, isAcross: true) } + down.map { (gap: $0, isAcross: false) }).sorted { $0.gap.size > $1.gap.size }
        for cut in cuts {
            let parts = [items.filter { (cut.isAcross ? $0.frame.midX : $0.frame.midY) < cut.gap.middle },
                         items.filter { (cut.isAcross ? $0.frame.midX : $0.frame.midY) >= cut.gap.middle }]
            guard parts.allSatisfy({ !$0.isEmpty }), !isOneGrid(parts[0], parts[1], isAcross: cut.isAcross) else { continue }
            return parts.flatMap { areas($0, depth: depth + 1) }
        }
        return [items]
    }

    private static func gaps(_ items: [Placed], _ span: (CGRect) -> (CGFloat, CGFloat)) -> [(size: CGFloat, middle: CGFloat)] {
        let spans = items.map { span($0.frame) }.sorted { $0.0 < $1.0 }
        var end = spans[0].1, found: [(CGFloat, CGFloat)] = []
        for (from, to) in spans.dropFirst() {
            if from > end { found.append((from - end, (from + end) / 2)) }
            end = max(end, to)
        }
        return found
    }

    /// Whether two parts line up with each other: columns that share their rows, or rows that share their columns.
    private static func isOneGrid(_ a: [Placed], _ b: [Placed], isAcross: Bool) -> Bool {
        func edges(_ items: [Placed]) -> Set<Int> { Set(items.map { Int((isAcross ? $0.frame.midY : $0.frame.minX) / 6) }) }
        let (less, more) = a.count < b.count ? (edges(a), edges(b)) : (edges(b), edges(a))
        let shared = less.filter { more.contains($0) || more.contains($0 - 1) || more.contains($0 + 1) }.count
        guard shared > 0, Double(shared) >= 0.7 * Double(less.count) else { return false }
        // A single row can line up with a sidebar by chance; it's one row only when its things are about as tall.
        guard isAcross, shared == 1 else { return true }
        return a.contains { one in
            b.contains { abs($0.frame.midY - one.frame.midY) < 8 && max($0.frame.height, one.frame.height) < 2 * min($0.frame.height, one.frame.height) }
        }
    }

    private static func rows(_ items: [Placed]) -> [[Placed]] {
        var rows: [[Placed]] = []
        for item in items.sorted(by: { ($0.frame.midY, $0.frame.minX) < ($1.frame.midY, $1.frame.minX) }) {
            if let last = rows.last?.first, abs(item.frame.midY - last.frame.midY) < max(8, min(item.frame.height, last.frame.height) / 2) {
                rows[rows.count - 1].append(item)
            } else { rows.append([item]) }
        }
        return rows.map { $0.sorted { $0.frame.minX < $1.frame.minX } }
    }

    private static func place(of part: CGRect, in whole: CGRect) -> String {
        func third(_ from: CGFloat, _ size: CGFloat, _ start: CGFloat, _ length: CGFloat) -> Int {
            guard length > 0, size < 0.6 * length else { return 1 }
            return min(2, max(0, Int(3 * (from + size / 2 - start) / length)))
        }
        let x = third(part.minX, part.width, whole.minX, whole.width), y = third(part.minY, part.height, whole.minY, whole.height)
        let side = ["left", "", "right"][x], height = ["top", "", "bottom"][y]
        return side.isEmpty && height.isEmpty ? "middle" : height.isEmpty ? "\(side) side" : side.isEmpty ? height : "\(height) \(side)"
    }

    static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// Short, on one line and without the marks the actions are written with.
    static func quotable(_ name: String) -> String {
        let plain = oneLine(name.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\\", with: "/"))
        return plain.count > 60 ? plain.prefix(58).trimmingCharacters(in: .whitespaces) + "…" : plain
    }
}
