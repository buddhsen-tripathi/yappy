import AppKit
import SwiftUI

/// Yappy Dive: said once, it keeps listening, and does each thing the user asks for on their Mac, with a
/// cursor of its own they can watch. "Stop" stops it, and so do Esc and a click anywhere while it works.
///
/// Every request goes round the same loop: look at the screen, ask `DiveMind` for the next action, do it, and look
/// again, until the screen shows that it's done. It asks first when something can't be undone.
@MainActor
final class DiveController {
    /// Why something wasn't done, in words for the notch.
    private struct Trouble: Error { let message: String }

    let canvas = DiveCanvas()
    private let state: AppState
    private let store: PreferencesStore
    private let injector: TextInjector
    private let capture = AudioCapture()
    private var engine: ParakeetCoreML?
    private var model: DecisionModel?
    /// Gemma, from when Dive starts until a while after it ends: it takes a few gigabytes of memory.
    private var mind: Task<DiveMind, Error>?
    private var forgetting: Task<Void, Never>?
    private var apps: [AppEntry] = []

    /// Runs a spoken command that isn't about a control: a key press, undo, the user's own commands.
    var runCommand: (CommandAction) -> Void = { _ in }
    var startTimer: (Int) -> Void = { _ in }

    private var listening: Task<Void, Never>?
    private var levels: Task<Void, Never>?
    private var work: Task<Void, Never>?
    private var following: Task<Void, Never>?
    private var queue: [String] = []
    /// The start of a sentence they stopped in the middle of.
    private var unfinished = ""
    /// What was asked and done since Dive started, for requests that lean on it. Forgotten when it ends.
    private var earlier: [DiveMind.Earlier] = []
    /// The browser last seen in front.
    private var browser: NSRunningApplication?
    private var answer: CheckedContinuation<Bool, Never>?
    private var answerDeadline: Task<Void, Never>?
    private var clicks: Any?
    /// The app's controls, read while the user talks. Good until something is done with them.
    private var reading: (pid: pid_t, at: ContinuousClock.Instant, task: Task<ScreenReader.Reading?, Never>)?
    private var marked: [(id: UUID, element: ScreenElement, frame: CGRect)] = []
    private var lastHeard = ContinuousClock.now
    private var session = UUID()
    private var prompt: UUID?

    /// With nothing said for this long, Dive ends: a microphone shouldn't stay on by accident.
    static let idleLimit: Duration = .seconds(180)
    static let answerLimit: Duration = .seconds(12)
    /// The most it does for one request: past this it has lost its way.
    static let acts = 8
    /// It gives up at this many things that aren't there.
    static let misses = 3
    /// How long Gemma stays in memory after Dive ends, in case it's started again.
    static let memoryLimit: Duration = .seconds(120)

    init(state: AppState, store: PreferencesStore, injector: TextInjector) {
        self.state = state
        self.store = store
        self.injector = injector
        levels = Task { [weak self, capture] in
            for await level in capture.levels { self?.state.pushLevel(level) }
        }
    }

    // MARK: The session

    /// Starts listening. Without an engine it only does what `hear` is told, for trying it without talking.
    func start(engine: ParakeetCoreML?, model: DecisionModel, gemma: URL, first: String = "") throws {
        guard state.phase != .diving else { return }
        (self.engine, self.model, apps) = (engine, model, AppEntry.installed())
        if engine != nil {
            capture.preferredDeviceUID = store.prefs.microphoneUID
            try capture.start()
        }
        state.dive = Dive()
        think(with: gemma, names: model, apps: apps)
        guard state.transition(to: .diving) else { return _ = capture.stop() }
        lastHeard = .now
        canvas.isActive = true
        if !Self.isBehind {
            clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                // Yappy's own clicks carry its signature; anyone else's is the user stepping in.
                guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != ScreenHand.signature else { return }
                MainActor.assumeIsolated { self?.end() }
            }
        }
        if let engine { listening = Task { [weak self] in await self?.listen(engine) } }
        LocalModel.prewarm()
        Log.dive.info("dive started")
        if !first.isEmpty { hear(first) }
    }

    /// Loads Gemma, unless it's still there from last time. What's said meanwhile waits its turn.
    private func think(with file: URL, names: DecisionModel, apps: [AppEntry]) {
        forgetting?.cancel()
        guard mind == nil else { return }
        state.dive.note = "Getting ready"
        let loading = Task.detached(priority: .userInitiated) {
            let started = ContinuousClock.now
            let mind = try await DiveMind(gemma: Gemma(file: file), names: names, apps: apps)
            Log.dive.info("gemma ready in \(DictationController.milliseconds(from: started, to: .now)) ms")
            return mind
        }
        mind = loading
        Task { [weak self] in
            let isReady = await (try? loading.value) != nil
            guard let self, self.mind == loading else { return }
            if !isReady { self.mind = nil }
            if self.state.phase == .diving, self.state.dive.note == "Getting ready" {
                self.state.dive.note = isReady ? "" : "Yappy Dive couldn't load its model"
            }
        }
    }

    func end() {
        guard state.phase == .diving || canvas.isActive else { return }
        session = UUID()
        listening?.cancel()
        work?.cancel()
        following?.cancel()
        settle(false)
        capture.stop()
        if let clicks { NSEvent.removeMonitor(clicks) }
        (listening, work, following, clicks, reading, engine) = (nil, nil, nil, nil, nil, nil)
        (queue, unfinished, marked, earlier, browser) = ([], "", [], [], nil)
        (canvas.cursor, canvas.marks, canvas.isWorking, canvas.isActive) = (nil, [], false, false)
        if state.phase == .diving { state.transition(to: .idle) }
        forgetting = Task { [weak self] in
            try? await Task.sleep(for: Self.memoryLimit)
            if !Task.isCancelled { self?.mind = nil }
        }
        Log.dive.info("dive ended")
    }

    func escape() { end() }

    /// How many requests back it remembers.
    static let memory = 4

    private var isBusy: Bool { work != nil }

    private func stopWork(_ note: String) {
        queue = []
        work?.cancel()
        settle(false)
        state.dive.note = note
    }

    // MARK: Listening

    private func listen(_ engine: ParakeetCoreML) async {
        var detector = UtteranceDetector(), lastPreview = ContinuousClock.now
        var spokenDuring: UUID?
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            guard capture.isRunning else { return end() }  // the microphone went away
            for event in detector.add(capture.take()) {
                switch event {
                case .started:
                    spokenDuring = prompt
                    lastPreview = .now
                    if !isBusy { readAhead() }  // by the time they finish, the controls are known
                case .ended(let audio):
                    guard !audio.isEmpty, let said = await transcribe(audio, engine), !Task.isCancelled else {
                        if !isBusy { state.dive.step = .listening }
                        continue
                    }
                    hear(said, spokenDuring: spokenDuring)
                }
            }
            if detector.isSpeaking {
                if state.dive.step == .listening { (state.dive.step, state.dive.heard) = (.hearing, "") }
                // The words as they come, a few times a second.
                if ContinuousClock.now - lastPreview > .milliseconds(500), state.dive.step == .hearing,
                   let words = await transcribe(detector.soFar, engine) {
                    lastPreview = .now
                    if state.dive.step == .hearing { state.dive.heard = words }
                }
            } else if !isBusy, ContinuousClock.now - lastHeard > Self.idleLimit {
                return end()
            }
        }
    }

    private func transcribe(_ audio: [Float], _ engine: ParakeetCoreML) async -> String? {
        guard let done = try? await engine.feed(audio, to: engine.begin(isRequest: true)) else { return nil }
        let text = engine.finish(done).text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// One thing the user said.
    func hear(_ said: String) { hear(said, spokenDuring: prompt) }

    private func hear(_ said: String, spokenDuring: UUID?) {
        guard state.phase == .diving else { return }
        lastHeard = .now
        let request = DiveWords.withoutWake(said)
        switch DiveWords.response(request, prompt: prompt, spokenDuring: spokenDuring) {
        case .end: return end()
        case .approve: return settle(true)
        case .decline: return settle(false)
        case .ignore: return
        case .request: break
        }
        switch DiveWords.control(request) {
        case .stop, .end: end()
        case .forget: isBusy ? stopWork("OK") : rest("OK")
        case .clear where !canvas.marks.isEmpty: clearMarks(); rest("Cleared")
        case .yes, .no: rest(state.dive.note)  // nothing was asked
        case nil, .clear:  // with nothing drawn, "clear that" is about the app
            guard !DiveWords.isEntry(said) else { return rest("I'm listening") }
            queue.append(request)
            if work == nil { work = Task { [weak self] in await self?.workThroughQueue() } }
        }
    }

    private func rest(_ note: String) {
        guard !isBusy else { return }
        (state.dive.step, state.dive.heard, state.dive.note) = (.listening, "", note)
    }

    private func workThroughQueue() async {
        let current = session
        while !queue.isEmpty, !Task.isCancelled {
            let request = queue.removeFirst()
            state.dive = Dive(step: .working, heard: request, note: "")
            canvas.isWorking = true
            let started = ContinuousClock.now
            var note = ""
            do {
                note = try await carryOut(request)
                Log.dive.info("done in \(DictationController.milliseconds(from: started, to: .now)) ms")
            } catch let trouble as Trouble {
                guard current == session else { return }
                note = trouble.message
                state.dive.isProblem = true
                Log.dive.info("not done")
            } catch {
                note = state.dive.note  // stopped: it already says why
            }
            guard current == session, state.phase == .diving else { return }
            (state.dive.step, state.dive.note) = (.listening, note)
        }
        guard current == session, state.phase == .diving else { return }
        state.dive.step = .listening
        canvas.isWorking = false
        work = nil
        // Said in the moment this was stopping.
        if !queue.isEmpty { work = Task { [weak self] in await self?.workThroughQueue() } }
    }

    // MARK: One request

    /// Does what was asked and says what it did.
    private func carryOut(_ request: String) async throws -> String {
        clearMarks()
        // Keys, and the user's own commands, are exact words they chose.
        if !Self.isBehind, unfinished.isEmpty, let command = spokenCommand(request) {
            defer { reading = nil }
            let screen = try await look()
            if command.kind == .pressKey, let key = TextInjector.Key(rawValue: command.arg) {
                return try await strike(key, in: screen)
            }
            guard command.kind != .deleteLast else { throw Trouble(message: "Use Undo in the original field") }
            let target = try await focus(in: screen, expected: screen.focus?.element)
            let label = command.kind == .custom ? request : ActionBadge(command).label
            guard await ask("Run “\(label)” in \(screen.destination)?") else { throw Trouble(message: "Cancelled") }
            try await verify(target, in: screen)
            runCommand(command)
            return label
        }
        guard let mind = try? await mind?.value else { throw Trouble(message: "Yappy Dive couldn't load its model") }
        try Task.checkCancellation()
        let whole = unfinished.isEmpty ? request : "\(unfinished) \(request)"
        unfinished = ""
        var seen = try await look(), task = DiveMind.Errand(said: whole, earlier: earlier), note = "", last: [String]?
        var missing: DiveMind.Missing?, tried = Set<String>()
        let app = seen.snapshot.app
        defer { if !Task.isCancelled { reading = nil } }
        while true {
            let started = ContinuousClock.now
            let answer: DiveMind.Answer
            do { answer = try await mind.next(task, on: seen.snapshot, in: world()) }
            catch Gemma.Failure.tooLong { throw Trouble(message: "There's too much on this screen for me") }
            try Task.checkCancellation()
            Log.dive.info("look \(task.done.count + 1): answered after \(DictationController.milliseconds(from: started, to: .now)) ms")
            #if YAPPY_TOOLS
            Self.trace.append("   \(task.done.count + 1) \(answer.goal) | \(answer.seen) | \(answer.step)")
            #endif
            if task.goal == nil {
                task.goal = answer.goal
                state.dive.note = answer.goal.capitalizingFirst
            }
            switch answer.step {
            case .done:
                guard !task.done.isEmpty else { throw Trouble(message: "I couldn't verify that") }
                earlier = (earlier + [.init(app: app, said: whole, done: task.done)]).suffix(Self.memory)
                return note
            case .nothing:
                if let missing { throw Trouble(message: missing.message) }
                guard task.done.isEmpty else { throw Trouble(message: "I couldn't verify that") }
                return ""
            case .wait:
                unfinished = whole
                return "Go on"
            case .cannot:
                throw Trouble(message: seen.trouble ?? missing?.message ?? (note.isEmpty ? "I can't do that in \(seen.snapshot.app)" : "I couldn't finish that"))
            case .missing(let it):
                // Told so, it looks again: often something else has to be opened first.
                guard tried.insert(it.action).inserted, tried.count < Self.misses else { throw Trouble(message: it.message) }
                (missing, task.missing) = (it, it.told)
            case .act(let act, let text):
                // The same again on a screen that didn't move does nothing, nothing is written or opened twice, and
                // a switch pressed twice is back where it was.
                let isAgain = task.done.contains(text) && (last == seen.shows || act.isUndoneByRepeating(on: seen.snapshot) || ["type", "open", "website", "search"].contains { text.hasPrefix($0) })
                guard !isAgain, task.done.count < Self.acts else { throw Trouble(message: "I tried, but I'm not sure that worked") }
                last = seen.shows
                try stillThere(seen)
                note = try await perform(act, in: seen)
                try Task.checkCancellation()
                // Pointing at something changes nothing to look at.
                if case .show = act { return note }
                let before = seen.snapshot
                seen = try await settle(after: seen)
                if act.requiresVisibleChange(on: before), last == seen.shows {
                    throw Trouble(message: "Check the result. I couldn't verify that step")
                }
                task.record(act, text: text, before: before, after: seen.snapshot)
                missing = nil
            }
        }
    }

    private func perform(_ act: DiveMind.Act, in screen: Screen) async throws -> String {
        #if YAPPY_TOOLS
        if Self.isBehind, let note = try await rehearse(act, in: screen) { return note }
        #endif
        switch act {
        case .press(let index): return try await press(index, in: screen)
        case .show(let index): return try await show(index, in: screen)
        case .clear(let field): return try await clear(field, in: screen)
        case .set(let index, let value): return try await set(index, to: value, in: screen)
        case .type(let words, let field, let thenReturn):
            if field == nil, Keypad.isShowing(in: screen.snapshot.items) { return try await enter(words, in: screen) }
            return try await type(words, into: field, thenReturn: thenReturn, in: screen)
        case .key(let key): return try await strike(key.injectorKey, in: screen)
        case .scroll(let down): return try await scroll(down: down)
        case .open(let app): return try await open(app)
        case .quit(let app): return try await quit(app)
        case .folder(let folder): return open(folder)
        case .website(let address, let browser): return try await website(address, browser)
        case .search(let words, let browser): return try await search(words, browser)
        case .window(let place): return try await arrange(place, in: screen)
        case .volume(let level):
            guard await offMain({ ScreenHand.setVolume(Double(level) / 100) }) else { throw Trouble(message: "This speaker sets its own volume") }
            return "Volume \(level)%"
        case .timer(let minutes):
            guard MacAction.timerRange.contains(minutes) else { throw Trouble(message: "Say how many minutes") }
            startTimer(minutes)
            return MacAction.timer(minutes: minutes).badge.label
        case .mac(let deed): return try await perform(deed)
        }
    }

    /// "Press enter", "undo", "scratch that" and the user's own commands, as after "Yappy".
    private func spokenCommand(_ request: String) -> CommandAction? {
        let parsed = CommandRouter(customCommands: store.prefs.commands).parse("Yappy " + request)
        guard parsed.text.isEmpty, parsed.actions.count == 1, let action = parsed.actions.first else { return nil }
        switch action.kind {
        case .pressKey, .custom, .newLine, .newParagraph, .deleteLast: return action
        case .undo: return MacAction.words(request).count <= 3 ? action : nil
        default: return nil
        }
    }

    // MARK: Apps

    private func open(_ app: AppEntry) async throws -> String {
        do { try MacActionRunner.run(.openApp(app.url, name: app.name), frontmost: Self.frontmost?.processIdentifier) }
        catch { throw Trouble(message: error.localizedDescription) }
        await wait(for: app.url)
        reading = nil
        return MacAction.openApp(app.url, name: app.name).badge.label
    }

    private func quit(_ app: AppEntry) async throws -> String {
        guard await ask("Quit \(app.name)?") else { throw Trouble(message: "OK, I left it open") }
        try Task.checkCancellation()
        NSWorkspace.shared.runningApplications.first { $0.bundleURL == app.url }?.terminate()  // it still asks about unsaved work itself
        reading = nil
        return "Quit \(app.name)"
    }

    /// Gives an app that was just opened up to three seconds to come to the front, for the step after.
    private func wait(for app: URL) async {
        for _ in 0..<30 where Self.frontmost?.bundleURL?.lastPathComponent != app.lastPathComponent {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    // MARK: Controls

    private func press(_ index: Int, in screen: Screen) async throws -> String {
        let item = screen.snapshot.items[index], element = ScreenElement(ax: screen.elements[index]), pid = screen.pid
        let point = try await go(to: index, in: screen), clickable = item.isMenu || Self.isBehind ? nil : point
        if DiveWords.isRisky(item) {
            guard await ask("In \(screen.destination) · \(Self.question(item))") else { throw Trouble(message: "OK, I left it") }
        }
        try await verifyWindow(screen)
        // Pressing a field, a slider or a pop-up menu is only getting to it: what goes in it is another action.
        if item.kind == .field {
            guard await offMain({ ScreenHand.focus(element, at: clickable, pid: pid) }) else { throw Trouble(message: "I couldn't click into “\(item.name)”") }
            return "Ready to type in \(item.name)"
        }
        guard await offMain({ ScreenHand.press(element, kind: item.kind, at: clickable, pid: pid) })
        else { throw Trouble(message: "“\(item.name)” didn't take the click") }
        return item.isMenu ? item.trail : "Clicked \(item.name)"
    }

    /// Moves a slider, or picks from a pop-up menu.
    private func set(_ index: Int, to value: String, in screen: Screen) async throws -> String {
        let item = screen.snapshot.items[index], element = ScreenElement(ax: screen.elements[index])
        try await go(to: index, in: screen)
        try await verifyWindow(screen)
        if item.kind == .slider {
            guard let number = Double(value.filter { $0.isNumber || $0 == "." }),
                  await offMain({ ScreenHand.slide(element, to: number, isPercent: value.contains("%")) })
            else { throw Trouble(message: "“\(item.name)” didn't move") }
            return "Set \(item.name) to \(value)"
        }
        guard let choices = await offMain({ ScreenHand.openChoices(of: element) }) else { throw Trouble(message: "“\(item.name)” didn't open") }
        let wanted = MacAction.normalized(value), names = choices.names.map(MacAction.normalized)
        let picked = names.firstIndex(of: wanted)
        try stillThere(screen)
        await offMain { ScreenHand.pick(picked, from: choices) }
        guard let picked else { throw Trouble(message: "“\(item.name)” doesn't have \(value)") }
        return "Chose \(choices.names[picked])"
    }

    /// A sum, on the buttons of the calculator in front.
    private func enter(_ sum: String, in screen: Screen) async throws -> String {
        guard let keys = Keypad.presses(for: sum, in: screen.snapshot.items) else { throw Trouble(message: "This calculator can't do \(sum)") }
        if let last = keys.last { try await go(to: last, in: screen) }
        let pid = screen.pid
        for key in keys {
            try stillThere(screen)
            let element = ScreenElement(ax: screen.elements[key])
            guard await offMain({ ScreenHand.press(element, kind: .button, at: nil, pid: pid) }) else { throw Trouble(message: "The calculator didn't take that") }
        }
        return "Entered \(sum)"
    }

    private func arrange(_ place: DiveMind.Place, in screen: Screen) async throws -> String {
        try await verifyWindow(screen)
        let pid = screen.pid, app = screen.snapshot.app
        func done(_ worked: Bool, _ note: String) throws -> String {
            guard worked else { throw Trouble(message: "\(app) has no window to move") }
            return note
        }
        switch place {
        case .left: return try done(MacActionRunner.arrange(.leftHalf, pid: pid), "Left half")
        case .right: return try done(MacActionRunner.arrange(.rightHalf, pid: pid), "Right half")
        case .full: return try done(MacActionRunner.arrange(.full, pid: pid), "Full size")
        case .middle: return try done(MacActionRunner.arrange(.center, pid: pid), "In the middle")
        case .minimized: return try done(await offMain { ScreenHand.minimize(pid: pid) }, "Minimized")
        case .closed: return try done(await offMain { ScreenHand.closeWindow(pid: pid) }, "Closed the window")
        case .display(let number): return try done(MacActionRunner.move(pid: pid, toDisplay: number - 1), "Moved \(app) to display \(number)")
        case .beside(let other):
            guard let neighbour = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == other })
            else { throw Trouble(message: "\(other) isn't open") }
            return try done(MacActionRunner.move(pid: pid, beside: neighbour.processIdentifier), "Put \(app) beside \(other)")
        }
    }

    private static func question(_ item: ScreenItem) -> String {
        item.isMenu ? "\(item.trail)?" : "Click “\(item.name)”?"
    }

    /// Circles the control, with a note beside it.
    private func show(_ index: Int, in screen: Screen) async throws -> String {
        let items = screen.snapshot.items, item = items[index]
        guard let anchor = ScreenFinder.anchor(index, in: items),
              let frame = ScreenReader.frame(of: screen.elements[anchor]) else { return item.directions }
        try await go(to: index, in: screen)
        try stillThere(screen)
        let shown = items[anchor].frame.map { frame.insetBy(dx: -1, dy: -1).contains($0) ? $0 : frame } ?? frame
        let mark = DiveCanvas.Mark(frame: shown, note: item.directions)
        canvas.marks = [mark]
        marked = [(mark.id, ScreenElement(ax: screen.elements[anchor]), frame)]
        withAnimation(.easeOut(duration: 0.3)) { canvas.cursor = CGPoint(x: shown.maxX + 26, y: shown.minY - 6) }  // out of the way
        follow(pid: screen.pid)
        return item.directions
    }

    private func clearMarks() {
        following?.cancel()
        (canvas.marks, marked) = ([], [])
    }

    /// Keeps marks on their controls as windows move, and takes them away with the control or the app.
    private func follow(pid: pid_t) {
        following?.cancel()
        following = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, !Task.isCancelled, !self.marked.isEmpty else { return }
                guard Self.frontmost?.processIdentifier == pid else { return self.clearMarks() }
                for (i, mark) in self.marked.enumerated() {
                    guard let now = ScreenReader.frame(of: mark.element.ax) else { return self.clearMarks() }
                    guard now != mark.frame, let k = self.canvas.marks.firstIndex(where: { $0.id == mark.id }) else { continue }
                    self.canvas.marks[k].frame = now.size == mark.frame.size
                        ? self.canvas.marks[k].frame.offsetBy(dx: now.minX - mark.frame.minX, dy: now.minY - mark.frame.minY) : now
                    self.marked[i].frame = now
                }
            }
        }
    }

    /// Sends Yappy's cursor to a control (or the menu that holds it), out of the notch the first time.
    @discardableResult
    private func go(to index: Int, in screen: Screen) async throws -> CGPoint? {
        let items = screen.snapshot.items
        guard let anchor = ScreenFinder.anchor(index, in: items), let now = ScreenReader.frame(of: screen.elements[anchor]) else { return nil }
        // Only the part that shows: a long row can run past the edge of its list.
        let part = items[anchor].frame.map { $0.intersection(now) } ?? now, frame = part.isNull || part.isEmpty ? now : part
        let point = CGPoint(x: frame.midX, y: frame.midY)
        state.dive.note = items[index].isMenu ? items[index].trail : items[index].name
        try await glide(to: point)
        return point
    }

    private func glide(to point: CGPoint) async throws {
        if canvas.cursor == nil { canvas.cursor = Self.home }
        try await canvas.glide(to: point)
    }

    /// Under the notch, or the middle of the menu bar.
    private static var home: CGPoint {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        guard let screen = NotchIslandController.mouseScreen else { return .zero }
        return CGPoint(x: screen.frame.midX, y: top - screen.frame.maxY + 44)
    }

    // MARK: Typing

    private func verifyWindow(_ screen: Screen) async throws {
        try stillThere(screen)
        if Self.isBehind { return }
        let pid = screen.pid
        guard let window = screen.window, await offMain({ ScreenHand.window(pid: pid) }) == window else {
            throw Trouble(message: "I couldn't verify the window")
        }
        try stillThere(screen)
    }

    private func focus(in screen: Screen, expected: ScreenElement?) async throws -> ScreenHand.Focus {
        let pid = screen.pid
        try await verifyWindow(screen)
        guard let expected, let target = await offMain({ ScreenHand.focus(pid: pid) }), target.element == expected else {
            throw Trouble(message: "I couldn't verify the focused control")
        }
        try stillThere(screen)
        return target
    }

    private func verify(_ target: ScreenHand.Focus, in screen: Screen) async throws {
        guard try await focus(in: screen, expected: target.element) == target else {
            throw Trouble(message: "The focused control changed")
        }
    }

    private func field(_ index: Int?, in screen: Screen) async throws -> ScreenHand.Focus {
        let expected: ScreenElement?
        if let index {
            let item = screen.snapshot.items[index], element = ScreenElement(ax: screen.elements[index]), pid = screen.pid
            guard !DiveWords.isPrivate(item.name) else { throw Trouble(message: "I don't edit private fields") }
            let point = try await go(to: index, in: screen)
            try await verifyWindow(screen)
            guard await offMain({ ScreenHand.focus(element, at: point, pid: pid) }) else {
                throw Trouble(message: "I couldn't focus “\(item.name)”")
            }
            expected = element
        } else {
            expected = screen.focus?.element
        }
        let target = try await focus(in: screen, expected: expected)
        guard target.isText else { throw Trouble(message: "Choose a text field first") }
        return target
    }

    private func type(_ words: String, into index: Int?, thenReturn: Bool, in screen: Screen) async throws -> String {
        let target = try await field(index, in: screen)
        let replace = index != nil ? await offMain { ScreenHand.isOneLine(target.element) } : false
        let name = index.map { screen.snapshot.items[$0].name } ?? target.name
        let question = replace ? "Replace \(name) with “\(words)”?" : "Type “\(words)” in \(name)?"
        guard await ask("\(screen.destination) · \(question)") else { throw Trouble(message: "Cancelled") }
        try await verify(target, in: screen)
        reading = nil
        if replace {
            guard await offMain({ ScreenHand.replace(target.element, with: words) }) else {
                throw Trouble(message: "I couldn't replace the field")
            }
        } else {
            injector.insert(words)
        }
        // Event posting has no acknowledgement. Never continue a plan after an unverified write.
        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(75))
            try await verify(target, in: screen)
            if await offMain({ ScreenHand.contains(words, in: target.element, whole: replace || thenReturn) }) {
                if thenReturn { return try await strike(.enter, in: screen, after: (target, words)) }
                return "Typed “\(Self.short(words))”"
            }
        }
        throw Trouble(message: "Check the field. I couldn't verify the text")
    }

    private func clear(_ index: Int, in screen: Screen) async throws -> String {
        let target = try await field(index, in: screen)
        let name = screen.snapshot.items[index].name
        guard await ask("Clear all of “\(name)” in \(screen.destination)?") else { throw Trouble(message: "Cancelled") }
        try await verify(target, in: screen)
        reading = nil
        guard await offMain({ ScreenHand.replace(target.element, with: "") && ScreenHand.contains("", in: target.element, whole: true) })
        else { throw Trouble(message: "I couldn't verify the field was cleared") }
        return "Cleared \(name)"
    }

    /// Both direct speech and the planner come through here. Return can submit even in a tall field.
    private func strike(_ key: TextInjector.Key, in screen: Screen, after write: (ScreenHand.Focus, String)? = nil) async throws -> String {
        let target = try await focus(in: screen, expected: write?.0.element ?? screen.focus?.element)
        if let write, write.0 != target { throw Trouble(message: "The field changed") }
        let label = key == .enter ? "Return" : key.rawValue.capitalizingFirst
        let effect = key == .enter ? " (may send)" : ""
        let contents = write.map { " “\($0.1)”" } ?? ""
        guard await ask("Press \(label)\(effect) in \(target.name) · \(screen.destination)?\(contents)") else {
            throw Trouble(message: "Cancelled")
        }
        if let write, await !offMain({ ScreenHand.contains(write.1, in: target.element, whole: true) }) {
            throw Trouble(message: "The text changed. I didn't press Return")
        }
        try await verify(target, in: screen)
        injector.press(key)
        reading = nil
        return "Pressed \(label)"
    }

    private static func short(_ text: String) -> String { text.count > 40 ? text.prefix(38) + "…" : text }

    // MARK: The Mac

    private func perform(_ deed: Deed) async throws -> String {
        let pid = Self.frontmost?.processIdentifier
        func run(_ action: MacAction) throws -> String {
            do { try MacActionRunner.run(action, frontmost: pid) } catch { throw Trouble(message: error.localizedDescription) }
            return action.badge.label
        }
        switch deed {
        case .volumeUp: return try run(.media(.volumeUp))
        case .volumeDown: return try run(.media(.volumeDown))
        case .mute: return try run(.media(.mute))
        case .playPause: return try run(.media(.playPause))
        case .next: return try run(.media(.next))
        case .previous: return try run(.media(.previous))
        case .latestDownload: return try run(.openLatestDownload)
        case .brighter, .dimmer:
            for _ in 0..<3 { MacActionRunner.press(systemKey: deed == .brighter ? 2 : 3) }
            return deed == .brighter ? "Brighter" : "Dimmer"
        case .screenshot:
            injector.press(KeyCombo(keyCode: 20, modifiers: CGEventFlags([.maskCommand, .maskShift]).rawValue, display: "⇧⌘3"))
            return "Took a screenshot"
        case .lock:
            guard await ask("Lock the screen?") else { throw Trouble(message: "OK, I left it") }
            injector.press(KeyCombo(keyCode: 12, modifiers: CGEventFlags([.maskCommand, .maskControl]).rawValue, display: "⌃⌘Q"))
            return "Locked"
        }
    }

    private func scroll(down: Bool) async throws -> String {
        guard let pid = Self.frontmost?.processIdentifier, let window = await offMain({ ScreenHand.windowFrame(pid: pid) })
        else { throw Trouble(message: "There's nothing to scroll") }
        let middle = CGPoint(x: window.midX, y: window.midY)
        try await glide(to: middle)
        await offMain { ScreenHand.scroll(down: down, at: middle) }
        return down ? "Scrolled down" : "Scrolled up"
    }

    private func website(_ address: String, _ named: AppEntry?) async throws -> String {
        guard address.contains("."), let url = URL(string: "https://" + address.replacingOccurrences(of: "https://", with: "")), url.host() != nil
        else { throw Trouble(message: "I don't know that website's address") }
        guard await ask("Open \(url.absoluteString)?") else { throw Trouble(message: "Cancelled") }
        await browse(to: url, in: named)
        return "Opened \(address)"
    }

    private func search(_ words: String, _ named: AppEntry?) async throws -> String {
        guard let url = DictationController.searchURL(words) else { throw Trouble(message: "I couldn't search for that") }
        guard await ask("Search the web for “\(words)”?") else { throw Trouble(message: "Cancelled") }
        await browse(to: url, in: named)
        return "Searching the web"
    }

    /// The browser in front, or the one that last was: only without either is it the default one's turn.
    private var browserInUse: NSRunningApplication? {
        if let app = Self.frontmost, ScreenReader.opensLinks(app) { return app }
        return browser.flatMap { $0.isTerminated ? nil : $0 }
    }

    private func browse(to url: URL, in named: AppEntry?) async {
        reading = nil
        if let app = named?.url ?? browserInUse?.bundleURL {
            if (try? await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())) != nil { return await wait(for: app) }
        }
        NSWorkspace.shared.open(url)
    }

    private func open(_ folder: Deed.Folder) -> String {
        let files = FileManager.default
        func own(_ directory: FileManager.SearchPathDirectory) -> URL { files.urls(for: directory, in: .userDomainMask)[0] }
        let url = switch folder {
        case .downloads: own(.downloadsDirectory)
        case .desktop: own(.desktopDirectory)
        case .documents: own(.documentDirectory)
        case .pictures: own(.picturesDirectory)
        case .movies: own(.moviesDirectory)
        case .music: own(.musicDirectory)
        case .applications: URL(filePath: "/Applications")
        case .home: files.homeDirectoryForCurrentUser
        }
        NSWorkspace.shared.open(url)
        return "Opened \(folder.rawValue.capitalized)"
    }

    // MARK: Asking

    /// Asks in the notch and waits for a spoken yes or no. No answer is a no.
    private func ask(_ question: String) async -> Bool {
        guard !Task.isCancelled, state.phase == .diving else { return false }
        // Long approvals would hide part of the destination or payload in the notch.
        guard question.count <= 180, !question.contains(where: \.isNewline) else { return false }
        prompt = UUID()
        (state.dive.step, state.dive.question) = (.asking, question)
        let isYes = await withCheckedContinuation { continuation in
            answer = continuation
            answerDeadline = Task { [weak self] in
                try? await Task.sleep(for: Self.answerLimit)
                if !Task.isCancelled { self?.settle(false) }
            }
        }
        if !Task.isCancelled, state.phase == .diving { (state.dive.step, state.dive.question) = (.working, "") }
        return isYes && !Task.isCancelled
    }

    private func settle(_ isYes: Bool) {
        prompt = nil
        answerDeadline?.cancel()
        let waiting = answer
        answer = nil
        waiting?.resume(returning: isYes)
    }

    // MARK: The app in front

    private struct Screen {
        let pid: pid_t
        let snapshot: ScreenSnapshot
        let elements: [AXUIElement]
        var window: ScreenHand.Window?
        var focus: ScreenHand.Focus?
        var destination: String { [snapshot.app, snapshot.window].compactMap { $0 }.joined(separator: " · ") }
        /// Why nothing could be seen, when nothing could.
        var trouble: String?

        /// What can be used on it, for telling whether it has settled.
        var names: [String] { [snapshot.app, snapshot.window ?? ""] + snapshot.items.filter { !$0.isMenu }.map { $0.trail + ($0.state ?? "") } }
        /// Everything on it, for telling whether an action did something. A clock in it never settles.
        var shows: [String] { names + (snapshot.texts ?? []) }
    }

    #if YAPPY_TOOLS
    /// The app a rehearsal works in, behind the others.
    static var behind: NSRunningApplication?
    /// The apps a rehearsal opened itself.
    private static var opened: Set<pid_t> = []
    /// Every line Gemma wrote, for the rehearsal's notes. Never logged.
    static var trace: [String] = []
    private static var frontmost: NSRunningApplication? { behind ?? NSWorkspace.shared.frontmostApplication }
    private static var isBehind: Bool { behind != nil }
    #else
    private static var frontmost: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }
    private static let isBehind = false
    #endif

    /// The app in front, from the reading that began as the user started talking. Plenty can be done without
    /// seeing into it: opening another app, turning the sound down.
    private func look() async throws -> Screen {
        let app = Self.frontmost, name = app?.localizedName ?? "Finder"
        func blind(_ why: String) -> Screen {
            Screen(pid: app?.processIdentifier ?? 0, snapshot: ScreenSnapshot(app: name, items: []), elements: [], trouble: why)
        }
        guard store.prefs.shareFocusContext else { return blind("Turn on sharing the window in Settings") }
        guard let app else { return blind("No app is in front") }
        if ScreenReader.opensLinks(app) { browser = app }
        guard !FocusContext.terminals.contains(app.bundleIdentifier ?? "") else { return blind("I don't work in terminals") }
        readAhead()
        guard let found = await reading?.task.value else { return blind("I can't see into \(name)") }
        try Task.checkCancellation()
        return Screen(pid: app.processIdentifier, snapshot: found.snapshot, elements: found.elements, window: found.window, focus: found.focus)
    }

    /// Reads the app again once it has caught up with what was done: a page loads, a window opens. That's when
    /// two readings in a row are the same, and no more than three seconds.
    private func settle(after before: Screen) async throws -> Screen {
        let started = ContinuousClock.now
        func again() async throws -> Screen {
            try await Task.sleep(for: .milliseconds(200))
            reading = nil
            return try await look()
        }
        var now = try await again()
        while ContinuousClock.now - started < .seconds(3) {
            let hasChanged = now.shows != before.shows
            if !hasChanged, ContinuousClock.now - started > .milliseconds(1200) { break }
            let next = try await again()
            if hasChanged, next.names == now.names { return next }
            now = next
        }
        return now
    }

    private func readAhead() {
        guard store.prefs.shareFocusContext, let app = Self.frontmost else { return }
        let pid = app.processIdentifier
        if let reading, reading.pid == pid, ContinuousClock.now - reading.at < .seconds(8) { return }
        reading?.task.cancel()
        let name = app.localizedName ?? "", bundleID = app.bundleIdentifier, model = model
        reading = (pid, .now, Task.detached(priority: .userInitiated) {
            let found = ScreenReader.read(pid: pid, app: name, bundleID: bundleID)
            if let found { try? await model?.learn(found.snapshot.items) }
            return found
        })
        // Gemma reads it too, so that only the request is left to read when it comes.
        if !isBusy, let mind, let task = reading?.task {
            let world = world()
            Task { if let found = await task.value { try? await mind.value.read(found.snapshot, in: world) } }
        }
    }

    /// Which app has windows on which display. It knows no titles, and asks for no permission.
    private func world() -> DiveWorld {
        let screens = NSScreen.screens, top = screens.first?.frame.maxY ?? 0, mouse = NotchIslandController.mouseScreen
        let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var world = DiveWorld(displays: screens.count, here: (screens.firstIndex { $0 == mouse } ?? 0) + 1), known = Set<String>()
        for window in listed where window[kCGWindowLayer as String] as? Int == 0 {
            guard let app = window[kCGWindowOwnerName as String] as? String, let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.width > 80, frame.height > 80 else { continue }
            let middle = CGPoint(x: frame.midX, y: top - frame.midY)
            guard let display = screens.firstIndex(where: { $0.frame.contains(middle) }), known.insert(app).inserted else { continue }
            world.windows.append(.init(app: app, display: display + 1))
        }
        return world
    }

    private func stillThere(_ screen: Screen) throws {
        try Task.checkCancellation()
        guard Self.frontmost?.processIdentifier == screen.pid else { throw Trouble(message: "The app in front changed") }
    }

    private func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await Task.detached(priority: .userInitiated, operation: work).value
    }
}

#if YAPPY_TOOLS
extension DiveController {
    /// Rehearsing in an app behind the others, out of the way of whoever is at the Mac: controls are pressed and
    /// fields filled in, but nothing is typed, clicked with the pointer or done to the Mac. Nil for what's done as usual.
    private func rehearse(_ act: DiveMind.Act, in screen: Screen) async throws -> String? {
        switch act {
        case .press, .show, .set: return nil
        case .type(_, into: nil, _) where Keypad.isShowing(in: screen.snapshot.items): return nil
        case .type(let words, .some(let field), let thenReturn):
            try await fill(field, with: words, in: screen)
            guard thenReturn else { return "Typed “\(words)”" }
            return try await rehearse(.key(.enter), in: screen)
        case .clear(let field):
            try await fill(field, with: "", in: screen)
            return "Cleared \(screen.snapshot.items[field].name)"
        case .key(.enter):
            guard await offMain({ ScreenHand.confirmFilled() }) else { throw Trouble(message: "Would press Return") }
            return "Pressed Return"
        case .type, .key: throw Trouble(message: "Would do: \(act)")
        case .open(let app):
            // An app someone already has open is theirs: a rehearsal never goes into it.
            let path = app.url.resolvingSymlinksInPath().path
            let isTheirs = NSWorkspace.shared.runningApplications.contains {
                $0.bundleURL?.resolvingSymlinksInPath().path == path && !Self.opened.contains($0.processIdentifier)
            }
            guard !isTheirs else { return "Would open \(app.name)" }
            let options = NSWorkspace.OpenConfiguration()
            (options.activates, options.addsToRecentItems) = (false, false)
            guard let running = try? await NSWorkspace.shared.openApplication(at: app.url, configuration: options)
            else { throw Trouble(message: "\(app.name) didn't open") }
            Self.behind = running
            Self.opened.insert(running.processIdentifier)
            reading = nil
            return "Opened \(app.name)"
        default: return "Would do: \(act)"
        }
    }

    private func fill(_ field: Int, with words: String, in screen: Screen) async throws {
        let item = screen.snapshot.items[field], element = ScreenElement(ax: screen.elements[field])
        guard !DiveWords.isPrivate(item.name) else { throw Trouble(message: "I don't type passwords or card details") }
        try await go(to: field, in: screen)
        try stillThere(screen)
        guard await offMain({ ScreenHand.isOneLine(element) && ScreenHand.fill(element, with: words) })
        else { throw Trouble(message: "Would write in \(item.name)") }
        reading = nil
    }
}
#endif
