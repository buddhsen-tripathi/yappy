import Foundation

/// A sum written out, as the buttons of the calculator on screen. Like a keyboard layout: which button makes which sign.
enum Keypad {
    private static let digits = Set("0123456789".map(String.init))
    /// Longest first, so "log(" isn't read as an l. A calculator's own names come after the sign itself.
    private static let buttons: [(String, [String])] = [
        ("sqrt(", ["Square Root"]), ("cbrt(", ["Cube Root"]), ("sinh(", ["Hyperbolic Sine"]), ("cosh(", ["Hyperbolic Cosine"]), ("tanh(", ["Hyperbolic Tangent"]),
        ("log10(", ["Log Base 10"]), ("log(", ["Log Base 10"]), ("sin(", ["Sine"]), ("cos(", ["Cosine"]), ("tan(", ["Tangent"]), ("ln(", ["Natural Log"]),
        ("pi", ["Pi", "π"]), ("e", ["e"]), ("^", ["X to the Y"]), ("!", ["X Factorial"]), ("(", ["Open Parenthesis"]), (")", ["Close Parenthesis"]),
        (".", ["Point", "Decimal"]), ("+", ["Add", "Plus"]), ("-", ["Subtract", "−", "Minus"]), ("*", ["Multiply", "×", "Times"]), ("×", ["Multiply", "Times"]),
        ("/", ["Divide", "÷"]), ("÷", ["Divide"]), ("=", ["Equals"]), ("%", ["Percent"]),
    ]

    private static func button(_ names: [String], in items: [ScreenItem]) -> Int? {
        names.lazy.compactMap { name in items.firstIndex { $0.kind == .button && $0.isEnabled && $0.name == name } }.first
    }

    /// Whether the window has a button for every digit.
    static func isShowing(in items: [ScreenItem]) -> Bool { digits.isSubset(of: Set(items.lazy.filter { $0.kind == .button }.map(\.name))) }

    /// The buttons to press, or nil when one of them isn't there. A new sum starts from nothing; one that starts with a
    /// sign carries on from the last result.
    static func presses(for sum: String, in items: [ScreenItem]) -> [Int]? {
        var left = Substring(sum.lowercased().filter { !$0.isWhitespace && $0 != "," }), found: [Int] = []
        if let first = left.first, !"+-*/×÷^%=!".contains(first), let clear = button(["All Clear", "Clear", "AC", "C"], in: items) {
            // "Clear" takes back the last entry and then turns into "All Clear".
            found = items[clear].name == "Clear" ? [clear, clear] : [clear]
        }
        while let next = left.first {
            if next.isNumber, let key = button([String(next)], in: items) {
                found.append(key)
                left.removeFirst()
            } else if let (sign, names) = buttons.first(where: { left.hasPrefix($0.0) }), let key = button([sign] + names, in: items) {
                found.append(key)
                left.removeFirst(sign.count)
            } else { return nil }
        }
        return found.isEmpty ? nil : found
    }
}
