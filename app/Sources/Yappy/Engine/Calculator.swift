import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Exact arithmetic for answers: the on-device model writes the expression, this works it out. Numbers,
/// + − × ÷, ^ for powers, % of a number, and brackets. Anything else is refused, never guessed.
enum Calculator {
    static func evaluate(_ expression: String) -> Double? {
        var p = Parser(Array(expression.lowercased()
            .replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: "")
            .filter { !$0.isWhitespace }))
        guard let value = p.sum(), p.i == p.s.count, value.isFinite else { return nil }
        return value
    }

    /// "3600", "0.333333", "1.5e+12": no trailing zeros, at most 6 decimals.
    static func format(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        if abs(value) >= 1e15 || abs(value) < 1e-6 { return String(format: "%.6g", value) }
        var s = String(format: "%.6f", value)
        while s.hasSuffix("0") { s.removeLast() }
        return s.hasSuffix(".") ? String(s.dropLast()) : s
    }

    private struct Parser {
        let s: [Character]
        var i = 0
        init(_ s: [Character]) { self.s = s }

        mutating func sum() -> Double? {
            guard var v = product() else { return nil }
            while i < s.count, s[i] == "+" || s[i] == "-" {
                let op = s[i]; i += 1
                guard let r = product() else { return nil }
                v = op == "+" ? v + r : v - r
            }
            return v
        }

        mutating func product() -> Double? {
            guard var v = power() else { return nil }
            while i < s.count, s[i] == "*" || s[i] == "/" {
                let op = s[i]; i += 1
                guard let r = power() else { return nil }
                if op == "/" && r == 0 { return nil }
                v = op == "*" ? v * r : v / r
            }
            return v
        }

        mutating func power() -> Double? {
            guard let base = unary() else { return nil }
            if i < s.count, s[i] == "^" {
                i += 1
                guard let exp = power() else { return nil }  // right-associative
                return pow(base, exp)
            }
            return base
        }

        mutating func unary() -> Double? {
            if i < s.count, s[i] == "-" { i += 1; return unary().map { -$0 } }
            if i < s.count, s[i] == "+" { i += 1; return unary() }
            return percent()
        }

        mutating func percent() -> Double? {
            guard var v = atom() else { return nil }
            while i < s.count, s[i] == "%" { i += 1; v /= 100 }
            return v
        }

        mutating func atom() -> Double? {
            guard i < s.count else { return nil }
            if s[i] == "(" {
                i += 1
                guard let v = sum(), i < s.count, s[i] == ")" else { return nil }
                i += 1
                return v
            }
            let start = i
            while i < s.count, s[i].isNumber || s[i] == "." { i += 1 }
            return i > start ? Double(String(s[start..<i])) : nil
        }
    }
}

#if canImport(FoundationModels)
/// The calculator, offered to the answering model as a tool.
@available(macOS 26.0, *)
struct CalculatorTool: Tool {
    let name = "calculate"
    let description = "Works out arithmetic exactly. Use it for any calculation instead of doing it yourself."

    @Generable
    struct Arguments {
        @Guide(description: "The calculation in digits and + - * / ^ % ( ), e.g. 15*240 or 15%*240")
        var expression: String
    }

    func call(arguments: Arguments) async throws -> String {
        Calculator.evaluate(arguments.expression).map { "\(arguments.expression) = \(Calculator.format($0))" }
            ?? "Can't calculate \(arguments.expression)."
    }
}
#endif
