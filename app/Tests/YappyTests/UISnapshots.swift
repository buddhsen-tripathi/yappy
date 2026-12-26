import AppKit
import SwiftUI
import Testing
@testable import Yappy

/// Renders every screen to PNG, light and dark, with realistic sample data, for design review.
/// Off by default:  YAPPY_SNAPSHOTS=/tmp/yappy-shots swift test --package-path app --filter UISnapshots
@MainActor
@Suite("UI snapshots", .serialized, .enabled(if: ProcessInfo.processInfo.environment["YAPPY_SNAPSHOTS"] != nil))
struct UISnapshots {
    let out = URL(filePath: ProcessInfo.processInfo.environment["YAPPY_SNAPSHOTS"] ?? "")
    let tmp = FileManager.default.temporaryDirectory.appending(path: "yappy-snap-\(UUID().uuidString)")

    @MainActor struct World {
        let state: AppState
        let store: PreferencesStore
        let stats: StatsStore
        let navigation: Navigation
        let history: HistoryController
    }

    func world() -> World {
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let store = PreferencesStore(url: tmp.appending(path: "prefs.json"))
        store.prefs.hasOnboarded = true
        store.prefs.vocabulary = [.init(text: "Olumide"), .init(text: "Kubernetes"), .init(text: "Ngozi"),
                                  .init(text: "Grok Bot", isLearned: true), .init(text: "Warsaw office", isLearned: true)]
        store.prefs.commands = [
            CustomCommand(phrase: "my email", action: .text("hello@example.com")),
            CustomCommand(phrase: "ship it", action: .shortcut(KeyCombo(keyCode: 36, modifiers: 1 << 20, display: "⌘↩"))),
            CustomCommand(phrase: "open calendar", action: .open("/System/Applications/Calendar.app")),
        ]
        let stats = StatsStore(url: tmp.appending(path: "stats.json"))
        let apps = [("Slack", "com.tinyspeck.slackmacgap"), ("Notes", "com.apple.Notes"), ("Mail", "com.apple.mail"),
                    ("Cursor", "com.todesktop.230313mzl4w4u92")]
        for day in 0..<21 {
            for i in 0..<(3 + (day * 7) % 9) {
                let (app, bundle) = apps[(day + i) % apps.count]
                stats.add(DictationRecord(at: Date().addingTimeInterval(-Double(day) * 86_400 - Double(i) * 900),
                                          words: 8 + (day * 13 + i * 7) % 40, audioSeconds: 4 + Double(i % 6),
                                          commitMs: 38 + (i * 11) % 30, app: app, bundleID: bundle, isCommand: i % 5 == 4))
            }
        }
        let state = AppState()
        state.model = .ready(name: "yappy-0.1-beta-coreml", loadSeconds: 1.4)
        state.modelPath = "/Users/you/Library/Application Support/Yappy/Models/yappy-0.1-beta-coreml"
        state.memoryMB = 412
        let samples: [(String, Bool, String)] = [
            ("Thanks so much, see you tomorrow at the Lagos office.", false, "Slack"),
            ("Press enter", true, "Slack"),
            ("Can we move the Kubernetes review to Thursday? Olumide is out on Monday.", false, "Mail"),
            ("Yappy, search the contract from Warsaw", true, "Notes"),
            ("I agree with the proposal, let's ship it this week.", false, "Cursor"),
        ]
        for (text, isCommand, app) in samples.reversed() {
            var d = AppState.Dictation(text: text, isCommand: isCommand, commitMs: 41, app: app)
            d.typed = isCommand ? "" : text
            d.words = isCommand ? 0 : text.split(separator: " ").count
            state.record(d)
        }
        let clips = ClipStore(directory: tmp.appending(path: "clips"))
        let learner = EditLearner(store: store, clips: clips, logURL: tmp.appending(path: "corrections.jsonl"))
        let history = HistoryController(state: state, clips: clips, learner: learner)
        return World(state: state, store: store, stats: stats, navigation: Navigation(), history: history)
    }

    func shoot<V: View>(_ name: String, size: NSSize, _ view: (World) -> V, setup: (World) -> Void = { _ in }) throws {
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for (mode, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let w = world()
            setup(w)
            let root = view(w)
                .environment(w.state).environment(w.store).environment(w.stats).environment(w.navigation)
                .environment(w.history)
                .frame(width: size.width, height: size.height)
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false  // Swift owns it; AppKit's own release on close crashed the run
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(name.hasPrefix("dive-overlay") ? 1.4 : 0.6))  // let SwiftUI settle and animations finish
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: out.appending(path: "\(name)-\(mode).png"))
            window.close()
        }
    }

    @Test func onboarding() throws {
        for step in OnboardingView.Step.allCases {
            try shoot("onboarding-\(step.rawValue)-\(step)", size: NSSize(width: 580, height: 560)) { _ in OnboardingView(step: step) }
        }
    }

    @Test func mainWindowPages() throws {
        for page in MainPage.allCases {
            try shoot("main-\(page.rawValue)", size: NSSize(width: 1080, height: 720), { _ in MainWindow() },
                      setup: { $0.navigation.page = page })
        }
        for section in SettingsSection.allCases {
            try shoot("settings-\(section.rawValue)", size: NSSize(width: 1080, height: 720), { _ in MainWindow() },
                      setup: { $0.navigation.openSettings(section) })
        }
    }

    @Test func menuBarPopover() throws {
        try shoot("popover", size: NSSize(width: Theme.Size.popoverWidth, height: 560)) { w in
            MenuBarPopover(state: w.state, store: w.store, navigation: w.navigation, history: w.history)
        }
    }

    @Test func popoverMicrophones() throws {
        let long = AudioInputDevice(id: 2, uid: "long", name: "Elgato Wave:3 USB Studio Condenser Microphone (Left Channel)")
        MicrophoneRow.preview = ([AudioInputDevice(id: 1, uid: "air", name: "MacBook Air Microphone"), long],
                                 "MacBook Air Microphone")
        defer { MicrophoneRow.preview = nil }
        for (name, uid) in [("popover-mic-auto", String?.none), ("popover-mic-long", "long")] {
            try shoot(name, size: NSSize(width: Theme.Size.popoverWidth, height: 560), { w in
                MenuBarPopover(state: w.state, store: w.store, navigation: w.navigation, history: w.history)
            }, setup: { $0.store.prefs.microphoneUID = uid })
        }
    }

    @Test func updateAvailable() throws {
        try shoot("popover-update", size: NSSize(width: Theme.Size.popoverWidth, height: 560), { w in
            MenuBarPopover(state: w.state, store: w.store, navigation: w.navigation, history: w.history)
        }, setup: { $0.state.update = "0.1.3" })
        try shoot("main-home-update", size: NSSize(width: 1080, height: 720), { _ in MainWindow() },
                  setup: { $0.state.update = "0.1.3" })
    }

    @Test func pill() throws {
        let phases: [(String, AppState.Phase)] = [("listening", .listening), ("transcribing", .transcribing),
                                                  ("badge", .acting(ActionBadge(symbol: "return", label: "Enter"))),
                                                  ("error", .error("Microphone access needed"))]
        for (name, phase) in phases {
            try shoot("pill-\(name)", size: NSSize(width: 360, height: 72), { w in PillView(state: w.state, store: w.store) },
                      setup: { w in
                          // The phases in the order the app goes through them (an action follows transcribing).
                          for step: AppState.Phase in [.listening, .transcribing] where step != phase {
                              _ = w.state.transition(to: step)
                          }
                          _ = w.state.transition(to: phase)
                      })
        }
    }

    @Test func notchIsland() throws {
        let notch = NotchMetrics(width: 186, height: 32)
        let said = "Can we move the Kubernetes review to Thursday? Olumide is out on Monday"
        let cases: [(String, [AppState.Phase], Bool, String)] = [
            ("hold", [.listening], false, ""),
            ("hold-words", [.listening], false, said),
            ("hold-long", [.listening], false, Array(repeating: said + ".", count: 5).joined(separator: " ")),
            ("handsfree", [.listening], true, ""),
            ("transcribing", [.listening, .transcribing], false, said),
            ("badge", [.listening, .transcribing, .acting(ActionBadge(symbol: "return", label: "Enter"))], false, ""),
            ("error", [.error("Microphone access needed")], false, ""),
            ("undo", [.listening, .transcribing, .acting(ActionBadge(symbol: "pencil.line", label: "Fixed", canUndo: true))],
             false, ""),
            ("thinking", [.listening, .transcribing, .answering], false, ""),
            ("answer", [.listening, .transcribing, .answering], false,
             "Fifteen percent of 240 is 36. Add it to the bill and you pay 276 in total, or split two ways, 138 each."),
            ("answer-long", [.listening, .transcribing, .answering], false, String(repeating:
             "Put-call parity ties a European call and put with the same strike and expiry: C − P = S − K·e^(−rT). ", count: 5)),
            ("search", [.listening, .transcribing, .answering], false,
             "The James Webb Space Telescope launched on December 25, 2021, from French Guiana on an Ariane 5."),
        ]
        for (name, phases, handsFree, text) in cases {
            try shoot("notch-\(name)", size: NSSize(width: 640, height: 340), { w in
                let layout = NotchLayout()
                layout.notch = notch
                return ZStack(alignment: .top) {
                    // A menu bar with the camera notch in it, to judge the island against the real thing.
                    VStack(spacing: 0) {
                        Color(white: 0.82).frame(height: notch.height)
                        Color(white: 0.55)
                    }
                    Color.black.frame(width: notch.width, height: notch.height)
                        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8))
                    NotchIslandView(state: w.state, store: w.store, layout: layout)
                }
            }, setup: { w in
                for phase in phases { _ = w.state.transition(to: phase) }
                w.state.isHandsFree = handsFree
                if phases.last == .answering {
                    w.state.answer = name == "search"
                        ? Answer(question: "When did James Webb launch", text: text, isDone: true,
                                 sources: ["https://en.wikipedia.org/wiki/JWST", "https://www.nasa.gov/webb", "https://www.esa.int/Webb"]
                                    .compactMap(URL.init(string:)))
                        : Answer(question: "What's 15% of 240?", text: text, isDone: !text.isEmpty)
                } else {
                    w.state.liveText = text
                }
            })
        }
    }

    /// Yappy Dive in the notch, at each moment.
    @Test func diveIsland() throws {
        let cases: [(String, Dive)] = [
            ("listening", Dive()),
            ("hearing", Dive(step: .hearing, heard: "Switch to list view and sort by")),
            ("working", Dive(step: .working, heard: "switch to list view", note: "View › as List")),
            ("asking", Dive(step: .asking, heard: "empty the trash", question: "Finder › Empty Trash…?")),
            ("done", Dive(note: "View › as List")),
            ("problem", Dive(note: "I can't find that in Finder", isProblem: true)),
        ]
        let notch = NotchMetrics(width: 186, height: 32)
        for (name, dive) in cases {
            try shoot("dive-\(name)", size: NSSize(width: 460, height: 130), { w in
                let layout = NotchLayout()
                layout.notch = notch
                return ZStack(alignment: .top) {
                    VStack(spacing: 0) {
                        Color(white: 0.82).frame(height: notch.height)
                        Color(white: 0.55)
                    }
                    NotchIslandView(state: w.state, store: w.store, layout: layout)
                }
            }, setup: { w in
                _ = w.state.transition(to: .diving)
                w.state.dive = dive
            })
        }
    }

    /// What Dive draws: a circled control with its note, one in the menu bar, and the cursor.
    @Test func diveOverlay() throws {
        try shoot("dive-overlay", size: NSSize(width: 760, height: 420)) { _ in
            let canvas = DiveCanvas()
            canvas.marks = [.init(frame: CGRect(x: 150, y: 4, width: 44, height: 24), note: "View › Show Path Bar  ⌥⌘P"),
                            .init(frame: CGRect(x: 520, y: 330, width: 162, height: 28), note: "Appearance, in Sidebar")]
            canvas.cursor = CGPoint(x: 400, y: 200)
            canvas.isWorking = true
            return ZStack(alignment: .topLeading) {
                Color(nsColor: .windowBackgroundColor)
                Text("View").position(x: 172, y: 16)
                Text("Appearance").position(x: 601, y: 344)
                DiveOverlayView(canvas: canvas, origin: .zero)
            }
        }
    }

    /// The ring on a menu title and on a control in a window, over light and dark.
    @Test func pointerRing() throws {
        let menu = CGSize(width: 44, height: 24), row = CGSize(width: 162, height: 28)
        try shoot("pointer-ring", size: NSSize(width: 460, height: 160)) { _ in
            HStack(spacing: 40) {
                ForEach(Array([("View", menu), ("Appearance", row)].enumerated()), id: \.offset) { _, control in
                    ZStack {
                        Text(control.0).font(.system(size: 13, weight: .medium))
                        PointerRing().frame(width: control.1.width + 2 * PointerRingController.margin,
                                            height: control.1.height + 2 * PointerRingController.margin)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }
}
