import Foundation
import Testing
@testable import Yappy

/// Opt-in: needs the exported model (`train/export_decide.py`, compiled with `xcrun coremlcompiler`):
/// `YAPPY_DECIDE=$PWD/../exports/decide swift test --filter "Decision model"`.
@Suite("Decision model", .enabled(if: ProcessInfo.processInfo.environment["YAPPY_DECIDE"] != nil))
struct DecisionModelTests {
    let folder = URL(filePath: ProcessInfo.processInfo.environment["YAPPY_DECIDE"] ?? "/")

    private struct Config: Decodable {
        struct Case: Decodable { let text: String; let ids: [Int32] }
        let length: Int
        let tokenizerCases: [Case]
    }

    @Test func splitsWordsAsTheModelLearnedThem() throws {
        let config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: folder.appending(path: "decide.json")))
        let tokenizer = try #require(WordPiece(vocabulary: folder.appending(path: "vocab.txt")))
        for c in config.tokenizerCases {
            #expect(tokenizer.ids(c.text, limit: config.length) == c.ids, "\(c.text)")
        }
    }

    /// Checked against the Python tokenizer, one request at a time.
    @Test func oddCharactersSplitTheSameWay() throws {
        let tokenizer = try #require(WordPiece(vocabulary: folder.appending(path: "vocab.txt")))
        func ids(_ text: String) -> [Int32] { tokenizer.ids(text, limit: 48) }
        for odd in ["\u{FFFD}", "\u{0B}", "\u{85}", "\u{0}"] { #expect(ids("sa\(odd)ve") == ids("save"), "\(odd.unicodeScalars.first!.value)") }
        #expect(ids("a\u{2A701}b") == ids("a \u{2A701} b"))
        #expect(tokenizer.ids("save", limit: 0).count == 2)
    }

    @Test func understandsRequests() async throws {
        let model = try DecisionModel(folder: folder)
        let opacity = try await model.decide("Set the opacity to forty percent.")
        #expect(opacity.route == "do" && opacity.operation == "set")
        #expect(try await model.decide("Take a screenshot").route == "screenshot")
        #expect(try await model.decide("Where do I change the font?").route == "show")
    }

    @Test func findsAControlByWhatItDoes() async throws {
        let model = try DecisionModel(folder: folder)
        let items = [("File", "Save"), ("File", "Export…"), ("Edit", "Undo"), ("View", "Zoom In"), ("View", "Show Sidebar")]
            .map { ScreenItem(kind: .menuItem, name: $0.1, path: [$0.0]) }
        let bigger = try await model.match(model.decide("Where do I make everything bigger?"), to: items, limit: 3)
        #expect(items[bigger.likely[0].index].name == "Zoom In")
    }

    @Test func theSameCommandTwiceIsOneChoice() async throws {
        let model = try DecisionModel(folder: folder)
        let once = [("File", "Save"), ("Edit", "Undo"), ("View", "Zoom In")]
            .map { ScreenItem(kind: .menuItem, name: $0.1, path: [$0.0]) }
        var off = once[2]
        off.isEnabled = false
        let zoom = try await model.decide("Where do I zoom in?")
        let alone = try await model.match(zoom, to: once, limit: 3)
        let doubled = try await model.match(zoom, to: [off] + once, limit: 4)
        #expect(doubled.likely.count == 3 && doubled.likely[0].index == 3)  // the one that works
        #expect(abs(doubled.likely[0].share - alone.likely[0].share) < 0.001)
    }

    @Test func aMenuCommandCannotTakeAValue() async throws {
        let model = try DecisionModel(folder: folder)
        let opacity = try await model.decide("Set the opacity to forty percent.")
        #expect(!opacity.fits(.menuItem) && opacity.fits(.slider) && opacity.fits(.field))
        #expect(try await model.decide("Where do I change the font?").fits(.menuItem))
    }
}
