import Foundation
import Testing
@testable import Yappy

/// "Yappy, open <app>" in synthetic accents (`python3 tools/appnames_synth.py` writes them to `data/`), through
/// the real speech model, the router and app matching. Print-only: run with
/// `YAPPY_APPNAMES=1 swift test --filter AppNameTests`.
private let appNamesFolder = Fixture.repoRoot.appending(path: "data/appnames_synth")

@Suite("App names", .serialized, .enabled(if: ProcessInfo.processInfo.environment["YAPPY_APPNAMES"] != nil
                                           && Fixture.bundle != nil
                                           && FileManager.default.fileExists(atPath: appNamesFolder.appending(path: "index.json").path)))
struct AppNameTests {
    static let folder = appNamesFolder
    static let index = folder.appending(path: "index.json")

    struct Row: Decodable { let clip: String; let voice: String; let spoken: String; let app: String }

    @Test func openByName() async throws {
        let bundle = try #require(Fixture.bundle)
        let engine = try ParakeetCoreML(bundle: bundle)  // an actor
        let rows = try JSONDecoder().decode([Row].self, from: Data(contentsOf: Self.index))
        let apps = AppEntry.installed()
        let router = CommandRouter()
        var prefs = Preferences()
        prefs.vocabulary = []
        let variants: [(String, Keyterms.Config)] = [
            ("today", prefs.boostConfig(for: bundle.profile)),
            ("apps after Yappy", prefs.boostConfig(for: bundle.profile, apps: apps.map(\.name))),
        ]
        for (label, config) in variants {
            await engine.configure(keyterms: config.keyterms, englishOnly: config.englishOnly, allowed: config.allowed,
                             afterWake: config.afterWake)
            var woke = 0, right = 0, misses: [String] = []
            var byVoice: [String: (Int, Int)] = [:]
            for row in rows {
                let transcript = try await engine.transcribe(Fixture.audio(Self.folder.appending(path: row.clip).path))
                let parsed = router.parse(transcript.text)
                var ok = false
                if let ask = parsed.actions.first, ask.kind == .ask {
                    woke += 1
                    var words = MacAction.words(ask.arg)
                    if words.first == "open" { words.removeFirst() }
                    ok = AppEntry.match(words.joined(separator: " "), in: apps)?.name == row.app
                }
                if ok { right += 1 } else { misses.append("\(row.voice): \(row.spoken) → \"\(transcript.text)\"") }
                let v = byVoice[row.voice, default: (0, 0)]
                byVoice[row.voice] = (v.0 + (ok ? 1 : 0), v.1 + 1)
            }
            print("[\(label)] woke \(woke)/\(rows.count), right app \(right)/\(rows.count)")
            print("  " + byVoice.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.0)/\($0.value.1)" }.joined(separator: ", "))
            misses.forEach { print("  miss \($0)") }
        }
    }
}
