import Foundation
import NaturalLanguage

/// Narrows an app's controls down to the few that could be what the user asked for. People rarely say
/// a control's name ("get back the tab I closed"), so the on-device model first guesses what it might
/// be called ("Reopen Closed Tab"), and controls are ranked against those guesses and the words said.
///
/// Measured on 110 questions over 10 apps: the right control is among the first 20 for 98% of them
/// with the guesses, and 82% without.
enum ScreenFinder {
    /// How many controls the model chooses from. More is slower, and it starts losing its place.
    static let choices = 20

    /// The control a request means, once the small model has understood it, or nil when nothing here does it.
    /// The small model ranks the controls; Apple's model chooses among the best only when it isn't sure.
    static func find(_ request: String, decision: DecisionModel.Decision, in screen: ScreenSnapshot,
                     model: DecisionModel) async -> Int? {
        let items = screen.items
        guard let match = try? await model.match(decision, to: items, limit: 14), let best = match.likely.first,
              match.none < DecisionModel.sureEnough else { return nil }
        if best.share >= DecisionModel.sureEnough, decision.fits(items[best.index].kind) { return best.index }
        var seen = Set<String>()
        let words = shortlist(items, request: request, guesses: [], limit: 14)
        let listed = (match.likely.map(\.index) + words).filter { seen.insert(items[$0].trail).inserted }.prefix(choices)
        let picked = await LocalModel.pick(request, app: screen.app, from: listed.map { items[$0].trail })
        return listed.first { items[$0].trail == picked }
    }

    /// What to point at for a control: itself, or for a command in a closed menu, the menu it's in.
    static func anchor(_ index: Int, in items: [ScreenItem]) -> Int? {
        let item = items[index]
        guard item.isMenu, !item.path.isEmpty else { return index }
        return items.firstIndex { $0.kind == .menu && $0.path.isEmpty && $0.name == item.path[0] }
    }

    /// The likeliest controls, best first: indices into `items`, each a different place in the app.
    static func shortlist(_ items: [ScreenItem], request: String, guesses: [String], limit: Int = choices) -> [Int] {
        let words = Words()
        let named = items.map { (name: words.content($0.name), path: $0.path.flatMap(words.content)) }
        var scores = named.map { words.match(request: words.content(request), name: $0.name, path: $0.path) }
        var best = [Double](repeating: 0, count: items.count)
        for (place, guess) in guesses.enumerated() {
            let said = words.content(guess), trust = 1 - 0.05 * Double(place)  // the likeliest guess comes first
            for i in items.indices { best[i] = max(best[i], trust * words.match(request: said, name: named[i].name, path: named[i].path)) }
        }
        for i in items.indices { scores[i] += best[i] }
        var seen = Set<String>()
        return items.indices
            .sorted { (scores[$0], items[$0].isEnabled ? 1 : 0, -$0) > (scores[$1], items[$1].isEnabled ? 1 : 0, -$1) }
            .filter { scores[$0] > 0 && seen.insert(items[$0].trail).inserted }
            .prefix(limit).map { $0 }
    }

    /// Word comparison: the same word, nearly the same, or close in meaning ("bigger" and "zoom").
    private final class Words {
        private let embedding = NLEmbedding.wordEmbedding(for: .english)
        private var vectors: [String: [Double]?] = [:]

        /// Words that say how something was asked, not what for.
        private static let filler = Set("""
            a an the this that these those i me my it its is are do does did how what where when which who s re ve d can \
            could would should to of in on at for from by with and or show find see get there here you your some any just \
            want need place option button menu setting have make
            """.split(separator: " ").map(String.init))

        func content(_ text: String) -> [String] {
            let all = MacAction.words(text), kept = all.filter { !Self.filler.contains($0) }
            return kept.isEmpty ? all : kept
        }

        /// How much of what was said the control's name covers (its menu or group counts for less), and
        /// how much of the name was said.
        func match(request: [String], name: [String], path: [String]) -> Double {
            guard !request.isEmpty, !name.isEmpty else { return 0 }
            func best(_ word: String, in others: [String]) -> Double { others.map { similarity(word, $0) }.max() ?? 0 }
            let said = request.reduce(0) { $0 + max(best($1, in: name), 0.6 * best($1, in: path)) } / Double(request.count)
            let covered = name.reduce(0) { $0 + best($1, in: request) } / Double(name.count)
            return said + 0.6 * covered
        }

        private func similarity(_ a: String, _ b: String) -> Double {
            if a == b { return 1 }
            let shared = a.commonPrefix(with: b).count
            if shared >= 4, shared >= min(a.count, b.count) - 1 { return 0.9 }  // "tab" is not "table"
            guard let x = vector(a), let y = vector(b) else { return 0 }
            var dot = 0.0, xx = 0.0, yy = 0.0
            for i in x.indices { dot += x[i] * y[i]; xx += x[i] * x[i]; yy += y[i] * y[i] }
            return max(0, dot / (xx * yy).squareRoot() - 0.25)
        }

        private func vector(_ word: String) -> [Double]? {
            if let known = vectors[word] { return known }
            let found = embedding?.vector(for: word)
            vectors[word] = found
            return found
        }
    }
}

extension ScreenItem {
    /// Where to find it, in one line for the notch: "File › Export as PDF…  ⇧⌘E".
    var directions: String {
        var line = isMenu ? trail : path.last.map { "\(name), in \($0)" } ?? name
        if let shortcut { line += "  \(shortcut)" }
        if !isEnabled { line += "\nIt's greyed out right now." }
        return line
    }
}
