#if YAPPY_TOOLS
import AppKit

/// Commands for testing Yappy Dive and "Yappy, where's …" from Terminal, in copies built with `YAPPY_TOOLS=1` only:
///
///     Yappy --dump-screen <bundle id> <file>              what Yappy can find in a running app, as JSON
///     Yappy --dive-mind                                   what Dive would do next, for screens given on stdin
///     Yappy --dive <bundle id> <file> <request>...        works through requests as if they had been said
///     Yappy --dive-behind <bundle id> <file> <request>... the same, without coming to the front or typing
@MainActor
enum DeveloperTools {
    private static let arguments = CommandLine.arguments

    /// What follows a flag, when there's at least `count` of it.
    private static func values(after flag: String, atLeast count: Int) -> [String]? {
        guard let at = arguments.firstIndex(of: flag), at + count < arguments.count else { return nil }
        return Array(arguments[(at + 1)...])
    }

    private static func fail(_ why: String) -> Never {
        FileHandle.standardError.write(Data((why + "\n").utf8))
        exit(1)
    }

    /// Commands that need no app around them.
    static func runAtLaunch() {
        if let values = values(after: "--dump-screen", atLeast: 2) { dump(bundleID: values[0], to: URL(filePath: values[1])) }
    }

    /// True when a command takes the place of the app's own start. `--dive` still needs the notch and the cursor.
    static func replacesApp(_ controller: DictationController, _ state: AppState) -> Bool {
        if arguments.contains("--dive-mind") { answerScreens(); return true }
        return rehearse(flag: "--dive-behind", controller, state)
    }

    static func rehearsesInFront(_ controller: DictationController, _ state: AppState) -> Bool { rehearse(flag: "--dive", controller, state) }

    // MARK: Commands

    private static func dump(bundleID: String, to file: URL) -> Never {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
              let reading = ScreenReader.read(pid: app.processIdentifier, app: app.localizedName ?? bundleID, bundleID: bundleID)
        else { fail("couldn't read \(bundleID)") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do { try encoder.encode(reading.snapshot).write(to: file) } catch { fail("\(error)") }
        exit(0)
    }

    /// One question a line on stdin, one answer a line on stdout, so that what's measured is what the app does.
    private static func answerScreens() {
        struct Question: Decodable {
            let screen: ScreenSnapshot, said: String
            let world: DiveWorld?, goal: String?, done: [String]?, earlier: [DiveMind.Earlier]?
            /// What the screen was before the last action, and what it was told is missing.
            let before: ScreenSnapshot?, missing: String?
        }
        struct Reply: Encodable {
            var act: String
            var goal: String?
            var seen: String?
            var index: Int?
            var told: String?
            var ms: Int?
        }
        Task.detached {
            guard let names = await DecisionModel.installed(), let file = Gemma.file,
                  let mind = try? await DiveMind(gemma: Gemma(file: file), names: names, apps: AppEntry.installed())
            else { await fail("a model is missing") }
            while let line = readLine() {
                var reply: Reply
                do {
                    let q = try JSONDecoder().decode(Question.self, from: Data(line.utf8)), started = ContinuousClock.now
                    var errand = DiveMind.Errand(said: q.said, goal: q.goal, done: q.done ?? [], earlier: q.earlier ?? [])
                    if let before = q.before, let last = q.done?.last { errand.changed = DiveMind.change(after: last, from: before, to: q.screen) }
                    errand.missing = q.missing
                    let answer = try await mind.next(errand, on: q.screen, in: q.world ?? DiveWorld())
                    reply = Reply(act: "\(answer.step)", goal: answer.goal, seen: answer.seen,
                                  ms: DictationController.milliseconds(from: started, to: .now))
                    switch answer.step {
                    case .missing(let missing): (reply.act, reply.told) = ("missing \(missing.action)", missing.told)
                    case .act(let act, let text):
                        reply.act = text
                        switch act {
                        case .press(let i), .show(let i), .clear(let i), .set(let i, _), .type(_, .some(let i), _): reply.index = i
                        default: break
                        }
                    default: break
                    }
                } catch { reply = Reply(act: "error \(error)") }
                if let data = try? JSONEncoder().encode(reply) { print(String(decoding: data, as: UTF8.self)) }
                fflush(stdout)
            }
            _exit(0)  // llama.cpp aborts a normal exit with a model loaded
        }
    }

    /// Writes down what came of each request. "wait" is a second's pause.
    private static func rehearse(flag: String, _ controller: DictationController, _ state: AppState) -> Bool {
        guard let values = values(after: flag, atLeast: 3) else { return false }
        let bundleID = values[0], file = URL(filePath: values[1]), requests = values.dropFirst(2)
        Task {
            var lines: [String] = []
            func write() { try? (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8) }
            guard let model = await DecisionModel.installed(), let gemma = Gemma.file else { fail("a model is missing") }
            let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
            if flag == "--dive-behind" {
                guard let app else { fail("\(bundleID) isn't running") }
                DiveController.behind = app
            } else {
                app?.activate()
                try? await Task.sleep(for: .seconds(1))
            }
            do { try controller.dive.start(engine: nil, model: model, gemma: gemma) } catch { fail("\(error)") }
            for request in requests {
                if request == "wait" { try? await Task.sleep(for: .seconds(1)); continue }
                let started = ContinuousClock.now
                controller.dive.hear(request)
                try? await Task.sleep(for: .milliseconds(50))
                while state.phase == .diving, state.dive.step == .working { try? await Task.sleep(for: .milliseconds(20)) }
                lines.append("\(request) → \(state.phase == .diving ? "" : "[ended] ")\(state.dive.step == .asking ? "ASKS: \(state.dive.question)" : state.dive.note)"
                    + " (\(DictationController.milliseconds(from: started, to: .now)) ms)")
                lines += DiveController.trace
                DiveController.trace = []
                try? await Task.sleep(for: .milliseconds(700))
                if let app = DiveController.behind, let shown = ScreenReader.read(pid: app.processIdentifier, app: "", bundleID: app.bundleIdentifier)?.snapshot {
                    lines.append("   shows: \(([shown.window ?? ""] + (shown.texts ?? [])).joined(separator: " | "))")
                }
                write()
                try? await Task.sleep(for: .milliseconds(500))
            }
            lines.append("finished")
            write()
            NSApp.terminate(nil)
        }
        return true
    }
}
#endif
