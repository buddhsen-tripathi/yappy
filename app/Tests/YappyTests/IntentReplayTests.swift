import Foundation
import Testing
@testable import Yappy

/// Runs the app's understanding (router, intent layer, follow-ups) over the shared examples
/// (`intent_eval.jsonl`, built by `python -m yappy.intent.seed`), so the rules and a learned model
/// are scored the same way. Cases marked `legacy` must match; `intended` ones are what the next
/// model has to get right, and are only reported.
///
/// To score: `YAPPY_REPLAY_OUT=/tmp/replay.jsonl swift test --filter IntentReplay`, then
/// `uv run python -m yappy.intent.eval /tmp/replay.jsonl`.
/// With `YAPPY_LOCAL_MODEL=1`, guessed fixes go through Apple's on-device model as in the app.
@Suite("Intent replay")
struct IntentReplayTests {
    struct Example: Decodable, Sendable {
        struct Gold: Decodable, Sendable {
            let text: String
            let actions: [GoldAction]
        }
        struct GoldAction: Decodable, Sendable {
            let kind: String
            let arg: String?
        }
        let id: String
        let words: [String]
        let app: String?
        let bundle: String?
        let previous: String?
        let pause_ms: [Double]?
        let expect: String
        let gold: Gold
        var said: String { words.joined(separator: " ") }
    }

    struct Prediction: Encodable {
        struct Act: Encodable {
            let kind: String
            let arg: String
            var old: String?
            var new: String?
        }
        let id: String
        let text: String
        let actions: [Act]
        let latency_ms: Double
    }

    static let examples: [Example] = {
        // YAPPY_REPLAY_IN: another set in the same format, e.g. your own clips (`python -m yappy.intent.clips`).
        let other = ProcessInfo.processInfo.environment["YAPPY_REPLAY_IN"].map { URL(filePath: $0) }
        guard let url = other ?? Bundle.module.url(forResource: "intent_eval", withExtension: "jsonl", subdirectory: "Fixtures"),
              let data = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return data.split(separator: "\n").compactMap { try? JSONDecoder().decode(Example.self, from: Data($0.utf8)) }
    }()

    static let useModel = ProcessInfo.processInfo.environment["YAPPY_LOCAL_MODEL"] == "1" && LocalModel.isAvailable

    /// What the app would do with one example.
    static func predict(_ ex: Example) async -> Prediction {
        let start = ContinuousClock.now
        let router = CommandRouter()
        var parsed = router.parse(ex.said, pauses: ex.pause_ms.map { $0.map { $0 / 1000 } })
        if let app = ex.app {
            parsed = IntentLayer.resolve(parsed, context: IntentContext(app: AppProfile(rawValue: app) ?? .other, bundleID: ex.bundle))
        }
        var text = parsed.text
        var actions = parsed.actions.map { Prediction.Act(kind: $0.kind.rawValue, arg: $0.arg) }
        if let previous = ex.previous, actions.isEmpty, !text.isEmpty, let followUp = FollowUp.parse(text) {
            switch followUp {
            case .replace(let old, let new):
                if FollowUp.apply(old: old, new: new, to: previous) != nil {
                    (text, actions) = ("", [.init(kind: "fix", arg: text, old: old, new: new)])
                }
            case .ask(let said):
                var act = Prediction.Act(kind: "fix", arg: said)
                if useModel, let guess = await LocalModel.fix(previous: previous, correction: said),
                   FollowUp.accept(old: guess.old, new: guess.new, correction: said, previous: previous) != nil {
                    (act.old, act.new) = (guess.old, guess.new)
                }
                (text, actions) = ("", [act])
            case .rewrite(let instruction):
                (text, actions) = ("", [.init(kind: "rewrite", arg: instruction)])
            }
        }
        return Prediction(id: ex.id, text: text, actions: actions, latency_ms: (ContinuousClock.now - start) / .milliseconds(1))
    }

    @Test func examplesLoaded() {
        #expect(Self.examples.count > (ProcessInfo.processInfo.environment["YAPPY_REPLAY_IN"] == nil ? 200 : 0))
    }

    @Test(arguments: examples.filter { $0.expect == "legacy" }.map(\.id))
    func legacyBehaviourHolds(_ id: String) async throws {
        let ex = try #require(Self.examples.first { $0.id == id })
        let p = await Self.predict(ex)
        #expect(p.text == ex.gold.text, "\(ex.said)")
        #expect(p.actions.map { "\($0.kind)(\($0.arg))" } == ex.gold.actions.map { "\($0.kind)(\($0.arg ?? ""))" }, "\(ex.said)")
    }

    /// Writes every prediction for the Python scorer.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["YAPPY_REPLAY_OUT"] != nil))
    func writePredictions() async throws {
        let out = try #require(ProcessInfo.processInfo.environment["YAPPY_REPLAY_OUT"])
        var lines: [String] = []
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        for ex in Self.examples {
            lines.append(String(decoding: try encoder.encode(await Self.predict(ex)), as: UTF8.self))
        }
        try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
    }
}
