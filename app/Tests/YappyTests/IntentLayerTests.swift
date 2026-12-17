import Testing
@testable import Yappy

/// What was said, where, and what should happen: the intent layer's test set.
/// Add a case whenever Yappy misreads what someone meant.
@Suite("Intent layer")
struct IntentLayerTests {
    struct Case: Decodable, CustomTestStringConvertible {
        let said: String
        let pauses: [Double]?
        let app: String
        let bundle: String?
        let text: String
        let actions: [ActionJSON]
        let why: String
        var testDescription: String { "[\(app)] \(said)" + (why.isEmpty ? "" : " — \(why)") }
    }

    static let cases: [Case] = (try? Fixture.load("intent")) ?? []
    let router = CommandRouter()

    @Test func fixtureLoaded() { #expect(Self.cases.count >= 40) }

    @Test(arguments: cases)
    func meansWhatWasMeant(_ c: Case) throws {
        let app = try #require(AppProfile(rawValue: c.app))
        let routed = router.parse(c.said, pauses: c.pauses)
        let resolved = IntentLayer.resolve(routed, context: IntentContext(app: app, bundleID: c.bundle))
        #expect(resolved.text == c.text)
        #expect(resolved.json == c.actions)
    }

    @Test func profilesFromBundleIDs() {
        #expect(AppProfile.of(bundleID: "com.tinyspeck.slackmacgap") == .chat)
        #expect(AppProfile.of(bundleID: "com.apple.mail") == .mail)
        #expect(AppProfile.of(bundleID: "com.apple.Terminal") == .terminal)
        #expect(AppProfile.of(bundleID: "com.apple.Notes") == .other)
        #expect(AppProfile.of(bundleID: nil) == .other)
    }
}
