import Foundation
import Testing
@testable import Yappy

@Suite("Calculator")
struct CalculatorTests {
    @Test(arguments: [
        ("15*240", 3600.0), ("15 × 240", 3600), ("15%*240", 36), ("2^10", 1024), ("-3+5", 2), ("(1+2)*3", 9),
        ("1,000/8", 125), ("2^3^2", 512), ("10-2-3", 5), ("7/2", 3.5),
    ])
    func evaluates(_ expression: String, _ expected: Double) {
        #expect(Calculator.evaluate(expression) == expected)
    }

    @Test(arguments: ["", "1/0", "2+", "(3", "abc", "1+2)", "rm -rf /"])
    func refuses(_ expression: String) {
        #expect(Calculator.evaluate(expression) == nil)
    }

    @Test func formats() {
        #expect(Calculator.format(3600) == "3600")
        #expect(Calculator.format(3.5) == "3.5")
        #expect(Calculator.format(1.0 / 3) == "0.333333")
    }
}
