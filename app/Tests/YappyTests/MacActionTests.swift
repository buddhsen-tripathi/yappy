import Foundation
import Testing
@testable import Yappy

@Suite("Mac actions")
struct MacActionTests {
    static let apps = ["Safari", "Google Chrome", "Preview", "Notes", "Visual Studio Code", "Slack", "Mail"]
        .map { AppEntry(name: $0, url: URL(filePath: "/Applications/\($0).app")) }

    func check(_ kind: MacAction.Draft.Kind, _ target: String = "", minutes: Int = 0, said request: String) -> MacAction? {
        MacAction.validated(MacAction.Draft(kind: kind, target: target, minutes: minutes), request: request, apps: Self.apps)
    }

    @Test func opensAnAppTheUserNamed() {
        #expect(check(.openApp, "Safari", said: "open safari") == .openApp(URL(filePath: "/Applications/Safari.app"), name: "Safari"))
        #expect(check(.openApp, "chrome", said: "open chrome please")?.badge.label == "Opened Google Chrome")
        #expect(check(.openApp, "VS Code", said: "open vs code") == nil)  // not a name we can ground
        #expect(check(.openApp, "visual studio code", said: "launch visual studio code")?.badge.label == "Opened Visual Studio Code")
    }

    @Test func openGoesToWhicheverExists() {
        #expect(check(.openWebsite, "Safari", said: "open safari")?.badge.label == "Opened Safari")
        #expect(check(.openApp, "github.com", said: "open github dot com") == .openWebsite(URL(string: "https://github.com")!))
    }

    @Test func neverOpensAnAppThatWasntSaid() {
        #expect(check(.openApp, "Notes", said: "open my notebook") == nil)
        #expect(check(.openApp, "Slack", said: "open the chat app") == nil)
        #expect(check(.openApp, "Photoshop", said: "open photoshop") == nil)  // not installed
    }

    @Test func opensAWebsiteThatWasSaid() {
        #expect(check(.openWebsite, "github.com", said: "open github dot com") == .openWebsite(URL(string: "https://github.com")!))
        #expect(check(.openWebsite, "news.ycombinator.com", said: "go to ycombinator news") != nil)
        #expect(check(.openWebsite, "evil.example", said: "open github") == nil)
        #expect(check(.openWebsite, "not a site", said: "open not a site") == nil)
    }

    @Test func websitesAreNormalized() {
        #expect(MacAction.website("GitHub dot com")?.absoluteString == "https://github.com")
        #expect(MacAction.website("http://example.org/x")?.absoluteString == "http://example.org/x")
        #expect(MacAction.website("localhost") == nil)
        #expect(MacAction.website("javascript:alert(1)") == nil)
        #expect(MacAction.website("file:///etc/passwd") == nil)
    }

    @Test func timersStayInRange() {
        #expect(check(.timer, minutes: 10, said: "set a timer for ten minutes") == .timer(minutes: 10))
        #expect(check(.timer, minutes: 0, said: "set a timer") == nil)
        #expect(check(.timer, minutes: 10_000, said: "timer for a week") == nil)
        #expect(MacAction.duration(90) == "1 h 30 min")
        #expect(MacAction.duration(120) == "2 h")
        #expect(MacAction.duration(5) == "5 min")
    }

    @Test func emailDraftsCarryOnlyASubject() {
        #expect(check(.email, "the launch plan.", said: "email about the launch plan") == .emailDraft(subject: "The launch plan"))
        #expect(check(.email, "  ", said: "write an email") == nil)
        let url = MacAction.mailto(subject: "Q3 & plans")
        #expect(url?.scheme == "mailto")
        #expect(url?.absoluteString.contains("Q3%20&%20plans") == true || url?.absoluteString.contains("Q3%20%26%20plans") == true)
    }

    @Test func answersRunNothing() {
        #expect(check(.answer, "Preview", said: "how do I open preview") == nil)
    }

    @Test func fixedActionsMapStraightThrough() {
        #expect(check(.playPause, said: "pause the music") == .media(.playPause))
        #expect(check(.volumeDown, said: "turn it down") == .media(.volumeDown))
        #expect(check(.windowLeft, said: "put this on the left") == .window(.leftHalf))
        #expect(check(.openLatestDownload, said: "open my last download") == .openLatestDownload)
    }

    @Test func appsMatchBySound() {
        let apps = ["Raycast", "Claude", "Wispr Flow", "Calendar", "Slack"].map { AppEntry(name: $0, url: URL(filePath: "/Applications/\($0).app")) }
        #expect(AppEntry.match("recast", in: apps)?.name == "Raycast")
        #expect(AppEntry.match("cloud", in: apps)?.name == "Claude")
        #expect(AppEntry.match("whisper flow", in: apps)?.name == "Wispr Flow")
        #expect(AppEntry.match("the door", in: apps) == nil)
        #expect(AppEntry.match("money", in: apps) == nil)
    }

    @Test func theUsersOwnWordsHaveToLeadToTheApp() {
        let apps = ["Raycast", "Calendar"].map { AppEntry(name: $0, url: URL(filePath: "/Applications/\($0).app")) }
        let open = { (target: String, said: String) in
            MacAction.validated(MacAction.Draft(kind: .openApp, target: target), request: said, apps: apps)
        }
        #expect(open("Raycast", "open recast") == .openApp(URL(filePath: "/Applications/Raycast.app"), name: "Raycast"))
        #expect(open("recast", "open recast") != nil)
        #expect(open("Raycast", "open my calendar") == nil)  // the model named an app nobody said
    }

    @Test func appMatchPrefersTheShortestName() {
        let apps = ["Notes", "Notes Helper", "Sticky Notes"].map { AppEntry(name: $0, url: URL(filePath: "/Applications/\($0).app")) }
        #expect(AppEntry.match("notes", in: apps)?.name == "Notes")
        #expect(AppEntry.match("sticky", in: apps)?.name == "Sticky Notes")
        #expect(AppEntry.match("x", in: apps) == nil)
    }

    @Test func windowFramesFillTheVisibleArea() {
        let visible = CGRect(x: 0, y: 40, width: 1000, height: 800)
        #expect(MacAction.frame(.leftHalf, in: visible) == CGRect(x: 0, y: 40, width: 500, height: 800))
        #expect(MacAction.frame(.rightHalf, in: visible) == CGRect(x: 500, y: 40, width: 500, height: 800))
        #expect(MacAction.frame(.full, in: visible) == visible)
        let center = MacAction.frame(.center, in: visible)
        #expect(center.midX == visible.midX && center.midY == visible.midY)
    }

    @Test func installedAppsAreFound() {
        let apps = AppEntry.installed()
        #expect(apps.contains { $0.name == "Safari" || $0.name == "Notes" })
    }
}

/// Runs Apple's on-device model, so it's opt-in: `YAPPY_LOCAL_MODEL=1 swift test --filter Planner`.
@Suite("Planner", .enabled(if: ProcessInfo.processInfo.environment["YAPPY_LOCAL_MODEL"] == "1" && LocalModel.isAvailable),
       .serialized)
struct PlannerTests {
    static let cases: [(String, MacAction.Draft.Kind)] = [
        ("open Safari", .openApp),
        ("open github dot com", .openWebsite),
        ("pause the music", .playPause),
        ("skip this song", .nextTrack),
        ("turn the volume up", .volumeUp),
        ("put this window on the left", .windowLeft),
        ("make this window full screen", .windowFull),
        ("set a timer for ten minutes", .timer),
        ("open my latest download", .openLatestDownload),
        ("write an email about the launch plan", .email),
        ("how do I open Preview?", .answer),
        ("what's the capital of Peru", .answer),
        ("why does Safari keep crashing", .answer),
        ("what is a timer in JavaScript", .answer),
        ("can you open Slack", .openApp),
        ("could you turn the volume down", .volumeDown),
        ("is there a way to make this window bigger", .answer),
        ("open Notes and tell me what's in it", .answer),  // two things at once: answering is the safe miss
        ("next song please", .nextTrack),
        ("remind me in five minutes", .timer),
    ]

    /// Questions about things that change are looked up; the rest are answered.
    static let lookups: [(String, Bool)] = [
        ("what's the current ten dollars to INR conversion", true),
        ("what's the weather in Lagos today", true),
        ("how is the Apple stock doing", true),
        ("who won the match last night", true),
        ("what's fifteen multiplied by two forty", false),
        ("who wrote Things Fall Apart", false),
        ("how do I open Preview?", false),
        ("why does Safari keep crashing", true),  // troubleshooting: the web knows more
        ("what's the capital of Peru", false),
        ("explain what a CoreML model is", false),
    ]

    @Test(arguments: lookups)
    func looksUp(_ question: String, _ expected: Bool) async {
        let needs = await LocalModel.needsLookup(question)
        print("lookup \(question) -> \(needs)")
        #expect(needs == expected)
    }

    @Test(arguments: cases)
    func plans(_ request: String, _ expected: MacAction.Draft.Kind) async {
        let start = ContinuousClock.now
        let draft = await LocalModel.plan(request)
        print("plan \(request) -> \(String(describing: draft)) in \(ContinuousClock.now - start)")
        #expect(draft?.kind == expected)
        if request == "set a timer for ten minutes" { #expect(draft?.minutes == 10) }
    }

    /// Arithmetic goes through the calculator: exact, whether the numbers are said or written.
    static let sums: [(String, String)] = [
        ("What's fifteen multiplied by two forty?", "3600"),
        ("What's fifteen multiplied by two hundred and forty?", "3600"),
        ("What's 15% of 240?", "36"),
        ("What's 1234 times 5678?", "7006652"),
        ("What's 2 to the power of 16?", "65536"),
    ]

    @Test(arguments: sums)
    func answersSums(_ question: String, _ expected: String) async throws {
        var text = ""
        for try await snapshot in LocalModel.answer(question, context: nil) { text = snapshot }
        print("answer \(question) -> \(text)")
        #expect(text.replacingOccurrences(of: ",", with: "").contains(expected))
    }

    /// Right after a dictation, a request to change it is found, and holds up against the text;
    /// other requests aren't changes.
    static let afterDictation: [(String, String?)] = [
        ("can you change Wednesday to Friday", "Hey, can we set up a meeting on Friday?"),
        ("can it change Wednesday to Friday", "Hey, can we set up a meeting on Friday?"),
        ("change Wednesday to Friday", "Hey, can we set up a meeting on Friday?"),
        ("make that Thursday", "Hey, can we set up a meeting on Thursday?"),
        ("it should say Monday, not Wednesday", "Hey, can we set up a meeting on Monday?"),
        ("what's 15% of 240", nil),
        ("pause the music", nil),
        ("open Safari", nil),
        ("what day is it today", nil),
        ("set a timer for 10 minutes", nil),
    ]

    @Test(arguments: afterDictation)
    func changesAfterDictation(_ request: String, _ expected: String?) async {
        let previous = "Hey, can we set up a meeting on Wednesday?"
        let guess = await LocalModel.change(previous: previous, request: request)
        let result = guess.flatMap { FollowUp.accept(old: $0.old, new: $0.new, correction: request, previous: previous) }
        print("change \(request) -> \(String(describing: guess)) -> \(String(describing: result))")
        #expect(result == expected)
    }
}
