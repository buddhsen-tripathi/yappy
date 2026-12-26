import Foundation
import Testing
@testable import Yappy

/// Opt-in, model-only replay. No app discovery, Accessibility, events or live accounts.
/// Only reviewed prefixes advance the simulation. Stop at the first unexpected action.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["YAPPY_DIVE_REPLAY_OUT"] != nil))
struct DiveReplayTests {
    private struct Case: Decodable {
        let said: String
        let plans: [[String]]
    }

    private struct Trace: Encodable {
        let id: String
        let said: String
        var log: [String] = []
        var end = "unexpected"
    }

    @Test @MainActor func predict() async throws {
        let root = Fixture.repoRoot
        let cases = try JSONDecoder().decode([String: Case].self, from: Data(contentsOf: root.appending(path: "tests/fixtures/dive_plans.json")))
        let names = try DecisionModel(folder: root.appending(path: "exports/decide"))
        let gemma = try Gemma(file: root.appending(path: "data/models/gemma-4-e2b.gguf"))
        let mind = try await DiveMind(gemma: gemma, names: names, apps: [])
        var output = Data()
        for (id, example) in cases.sorted(by: { $0.key < $1.key }) {
            var trace = Trace(id: id, said: example.said)
            var errand = DiveMind.Errand(said: example.said)
            var screen = snapshot(id, actions: [])
            var misses = Set<String>()
            for _ in 0..<(example.plans.map(\.count).max() ?? 0) + 1 + DiveController.misses {
                let reply = try await mind.next(errand, on: screen, in: DiveWorld())
                if errand.goal == nil { errand.goal = reply.goal }
                if case .missing(let missing) = reply.step, misses.insert(missing.action).inserted, misses.count < DiveController.misses {
                    errand.missing = missing.told
                    continue
                }
                guard case .act(let act, let text) = reply.step else {
                    if case .missing = reply.step { trace.end = "missing" }
                    else { trace.end = String(describing: reply.step) }
                    trace.log.append(trace.end)
                    break
                }
                trace.log.append(text)
                guard example.plans.contains(where: { $0.starts(with: trace.log) }) else { break }
                let next = snapshot(id, actions: trace.log)
                errand.record(act, text: text, before: screen, after: next)
                screen = next
            }
            output.append(try JSONEncoder().encode(trace))
            output.append(0x0A)
        }
        let path = try #require(ProcessInfo.processInfo.environment["YAPPY_DIVE_REPLAY_OUT"])
        try output.write(to: URL(filePath: path), options: .atomic)
    }

    private func snapshot(_ id: String, actions: [String]) -> ScreenSnapshot {
        switch id {
        case "repo":
            return ScreenSnapshot(app: "Safari", window: "GitHub", items: [
                ScreenItem(kind: .field, name: "Address and search bar"),
                ScreenItem(kind: .field, name: "Find a repository…", isOnPage: true),
                ScreenItem(kind: .link, name: "findmore-me/web", isOnPage: true),
            ], texts: actions.isEmpty ? [] : ["1 matching repository"])
        case "compose":
            if actions.isEmpty { return ScreenSnapshot(app: "Mail", window: "Inbox", items: [ScreenItem(kind: .button, name: "New Message")]) }
            return ScreenSnapshot(app: "Mail", window: "New Message", items: [
                ScreenItem(kind: .field, name: "To:"), ScreenItem(kind: .field, name: "Subject:"),
                ScreenItem(kind: .field, name: "Message body"), ScreenItem(kind: .button, name: "Send"),
            ])
        default:
            let channel = actions.isEmpty ? "general" : (id == "msg" ? "Ravi Kumar" : "random")
            let rows = ["general", "design", "random", "Ravi Kumar", "Ana Lopes"].map {
                ScreenItem(kind: .row, name: $0, state: $0 == channel ? "selected" : nil)
            }
            let sent = actions.last?.hasSuffix("then return") == true || actions.last == #"click "Send now""#
            return ScreenSnapshot(app: "Slack", window: channel, items: rows + [
                ScreenItem(kind: .field, name: "Message \(channel)"), ScreenItem(kind: .button, name: "Send now"),
            ], texts: sent ? ["Message sent"] : [])
        }
    }
}
