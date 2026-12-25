import Foundation
import Testing
@testable import Yappy

@Suite("Finding a control")
struct ScreenFinderTests {
    static let finder: [ScreenItem] = [
        ScreenItem(kind: .menu, name: "View", frame: CGRect(x: 200, y: 0, width: 44, height: 24)),
        ScreenItem(kind: .menuItem, name: "Show Path Bar", path: ["View"], shortcut: "⌥⌘P"),
        ScreenItem(kind: .menuItem, name: "Size", path: ["View", "Sort By"]),
        ScreenItem(kind: .menuItem, name: "Compress", path: ["File"], isEnabled: false),
        ScreenItem(kind: .menuItem, name: "Compress", path: ["File"]),
        ScreenItem(kind: .menuItem, name: "Connect to Server…", path: ["Go"], shortcut: "⌘K"),
        ScreenItem(kind: .button, name: "Wallpaper", path: ["Sidebar"], frame: CGRect(x: 10, y: 300, width: 90, height: 24)),
    ]

    func best(_ request: String, _ guesses: [String] = []) -> String? {
        ScreenFinder.shortlist(Self.finder, request: request, guesses: guesses).first.map { Self.finder[$0].trail }
    }

    @Test func theWordsSaidFindAControl() {
        #expect(best("where's the path bar") == "View › Show Path Bar")
        #expect(best("where do I connect to a server") == "Go › Connect to Server…")
        #expect(best("where can I sort by size") == "View › Sort By › Size")
    }

    @Test func guessesFindAControlCalledSomethingElse() {
        #expect(best("how do I zip these files", ["Compress", "Archive"]) == "File › Compress")
        #expect(best("where do I change my background picture", ["Wallpaper", "Desktop"]) == "Sidebar › Wallpaper")
    }

    @Test func aPlaceIsListedOnceAndTheUsableOneWins() {
        let listed = ScreenFinder.shortlist(Self.finder, request: "compress", guesses: ["Compress"])
        #expect(listed.filter { Self.finder[$0].name == "Compress" } == [4])
        #expect(ScreenFinder.shortlist(Self.finder, request: "size", guesses: ["Size"], limit: 1).count == 1)
        #expect(ScreenFinder.shortlist([], request: "size", guesses: []).isEmpty)
    }

    @Test func directionsReadLikeAMenuPath() {
        #expect(Self.finder[1].directions == "View › Show Path Bar  ⌥⌘P")
        #expect(Self.finder[6].directions == "Wallpaper, in Sidebar")
        #expect(Self.finder[3].directions.contains("greyed out"))
    }

    @Test func theRingSitsOnTheControlOnAnyDisplay() {
        let m = PointerRingController.margin
        // Main display 900 points tall: 100 down from its top is 800 up from its bottom.
        let main = PointerRingController.panelFrame(around: CGRect(x: 50, y: 100, width: 80, height: 20), screenTop: 900)
        #expect(main == NSRect(x: 50 - m, y: 780 - m, width: 80 + 2 * m, height: 20 + 2 * m))
        // A display to the left of the main one and lower.
        let left = PointerRingController.panelFrame(around: CGRect(x: -1854, y: 1000, width: 60, height: 24), screenTop: 900)
        #expect(left.midX == -1824 && left.midY == -112)
    }

    @MainActor @Test func theRingGoesWithTheAnswer() {
        let state = AppState()
        state.transition(to: .listening)
        state.transition(to: .transcribing)
        state.transition(to: .answering)
        state.pointer = ScreenPointer(frame: .zero)
        state.transition(to: .idle)
        #expect(state.pointer == nil)
    }
}

/// "Yappy, where's …" end to end on Apple's on-device model, over snapshots of real apps
/// (`Yappy --dump-screen <bundle id> <file>`) and questions about them (`where.jsonl`: app, ask, want).
/// Snapshots can hold names from your windows, so they stay out of the repo:
/// `YAPPY_SCREENS=../data/screens YAPPY_SHARD=0/4 swift test --filter "Show me"`.
@Suite("Show me", .enabled(if: ProcessInfo.processInfo.environment["YAPPY_SCREENS"] != nil && LocalModel.isAvailable))
struct ShowMeTests {
    struct Question: Decodable { let app: String; let ask: String; let want: [String] }

    @Test func findsWhatWasAskedFor() async throws {
        let env = ProcessInfo.processInfo.environment
        let folder = URL(filePath: env["YAPPY_SCREENS"]!)
        let shard = (env["YAPPY_SHARD"] ?? "0/1").split(separator: "/").compactMap { Int($0) }
        let questions = try String(contentsOf: folder.appending(path: "where.jsonl"), encoding: .utf8).split(separator: "\n")
            .map { try JSONDecoder().decode(Question.self, from: Data($0.utf8)) }
            .enumerated().filter { $0.offset % shard[1] == shard[0] }.map(\.element)
        var right = 0, routed = 0
        var times: [Double] = [], sorting: [Double] = []
        for q in questions {
            let snapshot = try JSONDecoder().decode(ScreenSnapshot.self, from: Data(contentsOf: folder.appending(path: "\(q.app).json")))
            let start = ContinuousClock.now
            let draft = await LocalModel.plan(q.ask)
            let inquiry = draft?.kind == .answer ? await LocalModel.inquire(q.ask, app: snapshot.app) : .other
            var got: String?
            let sorted = ContinuousClock.now
            if case .control(let names) = inquiry {
                routed += 1
                let listed = ScreenFinder.shortlist(snapshot.items, request: q.ask, guesses: names)
                got = await LocalModel.pick(q.ask, app: snapshot.app, from: listed.map { snapshot.items[$0].trail })
            }
            times.append((ContinuousClock.now - start) / .milliseconds(1))
            sorting.append((sorted - start) / .milliseconds(1))
            let ok = got.map(q.want.contains) ?? q.want.isEmpty
            if ok { right += 1 } else {
                print("  ✗ \(snapshot.app) | \(q.ask) → \(got ?? "none") | \(q.want.first ?? "none") | \(draft?.kind.rawValue ?? "nil") \(inquiry)")
            }
        }
        times.sort()
        sorting.sort()
        print("RESULT sorting \(Int(sorting[sorting.count / 2])) ms; \(right)/\(questions.count) right, \(routed) routed, median \(Int(times[times.count / 2])) ms, p95 \(Int(times[Int(Double(times.count) * 0.95)])) ms")
    }
}

/// The same questions, the way the app answers them with the small model: it decides, and Apple's model
/// settles what it isn't sure of. Reading the controls is timed apart, since it happens while the user talks.
/// `YAPPY_SCREENS=../data/screens YAPPY_DECIDE=$PWD/../exports/decide swift test --filter "Two models"`.
@Suite("Two models", .enabled(if: ProcessInfo.processInfo.environment["YAPPY_SCREENS"] != nil
                              && ProcessInfo.processInfo.environment["YAPPY_DECIDE"] != nil && LocalModel.isAvailable))
struct TwoModelTests {
    @Test func findsWhatWasAskedFor() async throws {
        let env = ProcessInfo.processInfo.environment
        let folder = URL(filePath: env["YAPPY_SCREENS"]!), shard = (env["YAPPY_SHARD"] ?? "0/1").split(separator: "/").compactMap { Int($0) }
        let model = try DecisionModel(folder: URL(filePath: env["YAPPY_DECIDE"]!))
        let questions = try String(contentsOf: folder.appending(path: "where.jsonl"), encoding: .utf8).split(separator: "\n")
            .map { try JSONDecoder().decode(ShowMeTests.Question.self, from: Data($0.utf8)) }
            .enumerated().filter { $0.offset % shard[1] == shard[0] }.map(\.element)
        var read = Set<String>()
        for q in questions {
            let snapshot = try JSONDecoder().decode(ScreenSnapshot.self, from: Data(contentsOf: folder.appending(path: "\(q.app).json")))
            var learning = 0
            if read.insert(q.app).inserted {
                let start = ContinuousClock.now
                try await model.learn(snapshot.items)
                learning = DictationController.milliseconds(from: start, to: .now)
            }
            let start = ContinuousClock.now
            let decision = try await model.decide(q.ask)
            var got: String?, how = "small"
            if decision.isAboutTheApp {
                got = await ScreenFinder.find(q.ask, decision: decision, in: snapshot, model: model).map { snapshot.items[$0].trail }
            } else if !decision.isQuestion {
                how = "apple"
                if await LocalModel.plan(q.ask)?.kind == .answer, case .control(let names) = await LocalModel.inquire(q.ask, app: snapshot.app) {
                    let listed = ScreenFinder.shortlist(snapshot.items, request: q.ask, guesses: names)
                    got = await LocalModel.pick(q.ask, app: snapshot.app, from: listed.map { snapshot.items[$0].trail })
                }
            }
            let row: [String: Any] = ["app": q.app, "ask": q.ask, "want": q.want, "got": got ?? "", "route": decision.route, "how": how,
                                      "ms": DictationController.milliseconds(from: start, to: .now), "learn": learning,
                                      "controls": snapshot.items.count]
            print("ROW " + String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self))
        }
    }
}
