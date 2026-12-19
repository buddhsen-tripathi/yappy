import AppKit
import Synchronization

/// Runs push-to-talk end to end: hotkey → microphone → speech engine → command router → the focused app,
/// moving `AppState` through its phases on the way. Preference edits apply live.
@MainActor
final class DictationController {
    /// Keep recording this long after release: people let go as the last word ends.
    static let releaseTail: Duration = .milliseconds(120)
    static let badgeDuration: Duration = .milliseconds(1100)
    static let timerBadgeDuration: Duration = .seconds(8)
    static let errorDuration: Duration = .seconds(3)
    static let copiedBadge = ActionBadge(symbol: "doc.on.clipboard", label: "Copied")

    let state: AppState
    let store: PreferencesStore
    let stats: StatsStore
    let clips: ClipStore
    let learner: EditLearner
    private let capture = AudioCapture()
    private let outputMute = OutputMute()
    private var muteTask: Task<Void, Never>?
    private let hotkeys = HotkeyMonitor()
    private let injector = TextInjector()
    private var router = CommandRouter()
    private var engine: ParakeetCoreML?
    private var bundle: ModelBundle?
    private var focus = FocusContext.empty
    /// Reads the character before the cursor while the user talks; awaited before the paste.
    private var focusTask: Task<FocusContext, Never>?
    private var dismissTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    /// Decodes finished phrases while the user is still talking; its value is what's done so far.
    private var streamTask: Task<ParakeetCoreML.Progress?, Never>?
    static let streamInterval: Duration = .milliseconds(300)
    /// After this long without a transcription the model has gone cold (the first dictation after a
    /// break took ~700 ms, the next ~100 ms): warm it up as the key goes down.
    static let coldAfter: Duration = .seconds(20)
    private var lastTranscription: ContinuousClock.Instant?
    private var levelTask: Task<Void, Never>?
    private var askedForAccessibility = false
    /// Toggle mode: this press ends hands-free listening when the key comes back up.
    private var stopOnRelease = false
    /// Between the key coming up and capture stopping (the tail wait).
    private var isCommitting = false
    /// The last plain dictation, while a spoken correction can still change it.
    private struct Typed {
        let inserted: String  // exactly what was pasted, leading space included
        let pid: pid_t?
        let at: ContinuousClock.Instant
        let dictation: UUID
    }
    private var lastTyped: Typed?
    /// The current dictation as the speech model heard it, and the one before, for the clip's note.
    private var heard = ""
    private var heardAfter: String?
    /// Whether the user touched the keyboard or mouse since `lastTyped` went in, as of the key press.
    private var quietSinceTyped = false
    /// A change Yappy made to the field, while its badge shows: a click puts the old text back.
    private struct Undo {
        let current: String
        let original: String
        let pid: pid_t?
        /// The on-device model guessed it ("make that Thursday"), rather than the user spelling it out.
        let guessed: Bool
        let bundleID: String?
        /// The history row to put back; nil when the app's own ⌘Z undoes it (a rewritten selection).
        let dictation: UUID?
        var at = ContinuousClock.now
    }
    private var pendingUndo: Undo?
    /// Guessed corrections the user took back, per app. After two, Yappy stops guessing there.
    private var undoneGuesses: [String: Int] = [:]
    private var answerTask: Task<Void, Never>?
    static let undoBadgeDuration: Duration = .seconds(4)
    private var applied: Preferences?
    private var boostConfig: Keyterms.Config?
    private var loadGeneration = 0

    init(state: AppState, store: PreferencesStore, stats: StatsStore, clips: ClipStore, learner: EditLearner) {
        self.state = state
        self.store = store
        self.stats = stats
        self.clips = clips
        self.learner = learner
        hotkeys.onPress = { [weak self] in self?.hotkeyPressed() }
        hotkeys.onRelease = { [weak self] wasTap in self?.hotkeyReleased(wasTap: wasTap) }
        hotkeys.onCancel = { [weak self] in self?.hotkeyCancelled() }
        hotkeys.onEscape = { [weak self] in self?.escapePressed() }
        // The microphone changed mid-dictation and couldn't be restarted: type what was heard so far
        // rather than drop it. (A change it recovers from just carries on.)
        capture.onInterrupted = { [weak self] _ in
            guard let self, self.state.phase == .listening else { return }
            self.stopOnRelease = false
            self.commit()
        }
    }

    func start() {
        levelTask = Task { [weak self, capture] in
            for await level in capture.levels { self?.state.pushLevel(level) }
        }
        apply(store.prefs)
        observePreferences()
        state.requestModelDownload = { [weak self] in self?.downloadModel() }
        Task { await loadModel() }
    }

    // MARK: Preferences

    private func observePreferences() {
        withObservationTracking {
            _ = store.prefs
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.apply(self.store.prefs)
                self.observePreferences()
            }
        }
    }

    private func apply(_ prefs: Preferences) {
        let old = applied
        applied = prefs
        if old?.hotkey != prefs.hotkey || old?.hotkeyEnabled != prefs.hotkeyEnabled {
            if prefs.hotkeyEnabled { hotkeys.start(prefs.hotkey) } else { hotkeys.stop() }
        }
        capture.preferredDeviceUID = prefs.microphoneUID
        if old?.theme != prefs.theme { NSApp.appearance = prefs.theme.appearance }
        if old?.showInDock != prefs.showInDock { DockPolicy.alwaysVisible = prefs.showInDock }
        if old?.commands != prefs.commands { router = CommandRouter(customCommands: prefs.commands) }
        if let old, old.modelPath != prefs.modelPath {
            Task { await loadModel() }
        } else {
            Task { await configureEngine() }
        }
    }

    /// Installed apps' names, read off the main thread and at most every few minutes: settings change
    /// often (a microphone pick), apps rarely.
    private func installedAppNames() async -> [String] {
        if let cached = installedApps, ContinuousClock.now - cached.at < .seconds(300) { return cached.names }
        let names = await Task.detached(priority: .utility) { AppEntry.installed().map(\.name) }.value
        installedApps = (names, .now)
        return names
    }
    private var installedApps: (names: [String], at: ContinuousClock.Instant)?

    /// Re-weights the booster when vocabulary, commands or languages change. Cheap: no model reload.
    private func configureEngine() async {
        guard let engine, let bundle else { return }
        let config = store.prefs.boostConfig(for: bundle.profile, apps: await installedAppNames())
        guard config != boostConfig else { return }
        boostConfig = config
        await engine.configure(keyterms: config.keyterms, englishOnly: config.englishOnly, allowed: config.allowed,
                               afterWake: config.afterWake)
    }

    // MARK: Model

    private var downloadTask: Task<Void, Never>?

    /// Downloads the pinned release from models.heyyappy.com (the only connection Yappy makes), then loads it.
    func downloadModel() {
        guard downloadTask == nil else { return }
        let release = ModelRelease.current
        state.download = .running(done: 0, total: release.bytes)
        let shown = Mutex(ContinuousClock.now)
        downloadTask = Task { [weak self] in
            do {
                _ = try await ModelDownload.run(release) { done in
                    // At most ~10 updates a second reach the UI.
                    let now = ContinuousClock.now
                    let due = shown.withLock { last -> Bool in
                        guard now - last > .milliseconds(100) || done == release.bytes else { return false }
                        last = now
                        return true
                    }
                    if due { Task { @MainActor in self?.state.download = .running(done: done, total: release.bytes) } }
                }
                Log.dictation.info("model downloaded")
                self?.state.download = nil
                self?.downloadTask = nil
                await self?.loadModel()
            } catch {
                Log.dictation.error("model download failed: \(error.localizedDescription, privacy: .public)")
                self?.state.download = .failed(error.localizedDescription)
                self?.downloadTask = nil
            }
        }
    }

    func loadModel() async {
        loadGeneration += 1
        let generation = loadGeneration
        engine = nil
        bundle = nil
        boostConfig = nil
        state.model = .loading("Preparing the speech model")
        let started = ContinuousClock.now
        do {
            let bundle = try ModelBundle.locate(preferred: store.prefs.modelPath)
            let config = store.prefs.boostConfig(for: bundle.profile)
            // Load and warm up off the main actor: the first run compiles the encoder for the Neural Engine.
            let engine = try await Task.detached(priority: .userInitiated) {
                let engine = try ParakeetCoreML(bundle: bundle, englishOnly: config.englishOnly, allowed: config.allowed)
                await engine.configure(keyterms: config.keyterms, englishOnly: config.englishOnly, allowed: config.allowed)
                try await engine.warmUp()
                return engine
            }.value
            guard generation == loadGeneration else { return }  // a newer load superseded this one
            self.engine = engine
            self.bundle = bundle
            boostConfig = config
            state.modelPath = bundle.url.path(percentEncoded: false)
            let seconds = (ContinuousClock.now - started) / .seconds(1)
            state.model = .ready(name: bundle.name, loadSeconds: seconds)
            Log.dictation.info("model \(bundle.name, privacy: .public) ready in \(seconds, format: .fixed(precision: 1)) s")
            await configureEngine()  // in case preferences changed while loading
        } catch ModelBundleError.notFound {
            guard generation == loadGeneration else { return }
            state.model = .missing
            Log.dictation.info("no model on this Mac yet")
        } catch {
            guard generation == loadGeneration else { return }
            state.model = .failed(error.localizedDescription)
            Log.dictation.error("model failed to load: \(error.localizedDescription, privacy: .public)")
        }
        state.memoryMB = MemoryProbe.footprintMB()
    }

    // MARK: Hotkey

    /// Smart hold + tap: a hold talks until release; a quick tap locks listening until the next tap.
    private var isToggleMode: Bool { store.prefs.tapForHandsFree }

    private func hotkeyPressed() {
        guard !state.isRecordingShortcut else { return }
        if isToggleMode, state.phase == .listening {
            stopOnRelease = true
        } else {
            begin()
        }
    }

    private func hotkeyReleased(wasTap: Bool) {
        if stopOnRelease {
            stopOnRelease = false
            return commit()
        }
        guard state.phase == .listening else { return }
        switch Self.releaseOutcome(wasTap: wasTap, tapForHandsFree: isToggleMode) {
        case .commit: commit()
        case .handsFree:
            state.isHandsFree = true  // keep listening until the next tap
            Log.dictation.info("hands-free on")
        case .ignore: cancel()  // an accidental tap
        }
    }

    enum ReleaseOutcome: Equatable { case commit, handsFree, ignore }

    /// What letting go of the key means: a hold always types; a tap locks hands-free, or is an accident.
    nonisolated static func releaseOutcome(wasTap: Bool, tapForHandsFree: Bool) -> ReleaseOutcome {
        guard wasTap else { return .commit }
        return tapForHandsFree ? .handsFree : .ignore
    }

    private func hotkeyCancelled() {
        if stopOnRelease {
            stopOnRelease = false  // an Option-shortcut while dictating hands-free: keep going
        } else {
            cancel()
        }
    }

    private func escapePressed() {
        if state.isHandsFree { cancel() }
        if state.phase == .answering { dismissAnswer() }
    }

    /// A click on the pill does what a tap of the key does: start hands-free listening, or finish
    /// it; a badge with Undo takes the change back; any other badge, an error or an answer is
    /// dismissed. The pill never takes focus, so the text still lands in the app the user was in.
    func pillClicked() {
        switch state.phase {
        case .idle:
            begin()
            if state.phase == .listening { state.isHandsFree = true }
        case .listening: commit()
        case .acting(let badge) where badge.canUndo && pendingUndo != nil:
            undoLastChange()
        case .acting, .error:
            dismissTask?.cancel()
            state.transition(to: .idle)
        case .answering: dismissAnswer()
        case .transcribing: break
        }
    }

    // MARK: Push-to-talk

    private func begin() {
        guard !state.phase.isBusy else { return }
        guard state.isModelReady else {
            switch state.model {
            case .loading: show(error: "Model still loading")
            case .missing: show(error: state.download == nil ? "Download the speech model first" : "Model still downloading")
            default: show(error: "Model not ready")
            }
            return
        }
        guard Permission.microphone.isGranted else {
            show(error: "Microphone access needed")
            Task { await Permission.microphone.request() }
            return
        }
        dismissTask?.cancel()
        answerTask?.cancel()
        let pressed = ContinuousClock.now
        // Which app is in front, before anything of ours can move focus. The field itself is read in
        // the background, so the microphone and the pill never wait on a slow app.
        focus = FocusContext.frontmost()
        let snapshot = focus
        // Right after a dictation into this app, this one may correct it: read enough of the field to
        // check that dictation is still before the cursor, and wake the on-device model.
        let followable = lastTyped.flatMap { typed in
            ContinuousClock.now - typed.at < FollowUp.window && typed.pid == snapshot.pid ? typed : nil
        }
        if let followable {
            quietSinceTyped = Self.secondsSinceInput() >= (ContinuousClock.now - followable.at) / .seconds(1) - 0.5
            if LocalModel.isAvailable { LocalModel.prewarm() }
        } else {
            lastTyped = nil
        }
        let readLength = followable.map { $0.inserted.utf16.count + 1 } ?? 1
        focusTask = Task.detached(priority: .userInitiated) {
            let read = ContinuousClock.now
            let context = snapshot.addingCaret(length: readLength)
            Log.dictation.info("field read in \((ContinuousClock.now - read) / .milliseconds(1), format: .fixed(precision: 0)) ms")
            return context
        }
        learner.cancelWatch()  // the field may be about to change for other reasons
        do {
            try capture.start()
            state.transition(to: .listening)
            Log.dictation.info("listening \((ContinuousClock.now - pressed) / .milliseconds(1), format: .fixed(precision: 0)) ms after the key")
            if let engine {
                if lastTranscription.map({ ContinuousClock.now - $0 > Self.coldAfter }) ?? true {
                    Task { try? await engine.warmUp() }  // runs while the user talks, before any streaming
                }
                startStreaming(engine)
            }
            if store.prefs.playSounds { Chime.playStart() }
            if store.prefs.muteWhileDictating {
                muteTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))  // let the start chime play
                    guard !Task.isCancelled else { return }
                    self?.outputMute.engage()
                }
            }
        } catch {
            show(error: error.localizedDescription)
        }
    }

    private func cancel() {
        stopOnRelease = false
        streamTask?.cancel()
        streamTask = nil
        restoreOutput()
        capture.stop()
        if state.phase.isBusy { state.transition(to: .idle) }
    }

    private func commit() {
        // The phase stays .listening through the tail wait, so a second tap in that gap lands here too.
        guard !isCommitting else { return }
        guard state.phase == .listening, let engine else { return cancel() }
        isCommitting = true
        restoreOutput()
        if store.prefs.playSounds { Chime.playStop() }
        // Wait for the tail of the last word only if it's still being said.
        let tail = capture.endedInSilence() ? Duration.zero : Self.releaseTail
        let streamed = streamTask
        streamTask = nil
        let released = ContinuousClock.now  // what the user feels: key up to text in the app
        Task {
            if tail > .zero { try? await Task.sleep(for: tail) }
            let audio = capture.stop()
            state.transition(to: .transcribing)
            isCommitting = false
            let stopped = ContinuousClock.now
            streamed?.cancel()
            do {
                // Phrases decoded while the user talked are done; only the rest is left.
                var progress = await streamed?.value ?? nil
                if progress == nil || audio.count >= AudioCapture.capacity || progress!.samples > audio.count {
                    progress = await engine.begin()  // wrapped ring or nothing streamed: decode it all
                }
                let streamedUpTo = progress!.samples
                let done = try await engine.feed(audio, to: progress!)
                let transcript = engine.finish(done)
                let decoded = ContinuousClock.now
                self.lastTranscription = decoded
                Log.dictation.info("""
                    \(Double(audio.count) / 16_000, format: .fixed(precision: 1)) s heard, \
                    \(Double(streamedUpTo) / 16_000, format: .fixed(precision: 1)) s decoded while talking, \
                    tail wait \(tail / .milliseconds(1), format: .fixed(precision: 0)) ms, \
                    decode after release \((decoded - stopped) / .milliseconds(1), format: .fixed(precision: 0)) ms
                    """)
                if let focusTask { self.focus = await focusTask.value }
                (heard, heardAfter) = (transcript.text, lastTyped?.inserted.trimmingCharacters(in: .whitespacesAndNewlines))
                let routed = router.route(transcript, audio: audio)
                let parsed = IntentLayer.resolve(routed, context: IntentContext(app: AppProfile.of(bundleID: focus.bundleID),
                                                                              bundleID: focus.bundleID))
                if let change = await followUpChange(for: parsed) {
                    applyChange(change, parsed: parsed, committedIn: released, audio: audio)
                } else {
                    perform(parsed, committedIn: released, audio: audio)
                }
            } catch {
                show(error: error.localizedDescription)
            }
            state.memoryMB = MemoryProbe.footprintMB()
        }
    }

    /// While listening: every `streamInterval`, if a pause has closed a phrase since the last cut,
    /// decode up to the middle of that pause in the background. On release only the rest is left,
    /// so the wait after the key comes up doesn't grow with the length of the dictation.
    private func startStreaming(_ engine: ParakeetCoreML) {
        streamTask?.cancel()
        streamTask = Task { [weak self] in
            var progress = await engine.begin()
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.streamInterval)
                guard !Task.isCancelled, let audio = self?.capture.snapshot() else { break }
                let from = progress.samples
                let cut = await Task.detached(priority: .userInitiated) {
                    AudioCapture.phraseCut(audio, from: from, sampleRate: AudioSpec.sampleRate)
                }.value
                guard let cut, !Task.isCancelled else { continue }
                do {
                    progress = try await engine.feed(audio, upTo: cut, to: progress)
                    if self?.state.phase == .listening { self?.state.liveText = engine.finish(progress).text }
                } catch {
                    return nil  // decode everything at the end instead
                }
            }
            return progress
        }
    }

    // MARK: Acting on what was said

    private func perform(_ parsed: ParsedUtterance, committedIn started: ContinuousClock.Instant, audio: [Float]) {
        // Latency ends when the text lands, or just before an app launch: opening an app takes as
        // long as the app does, and isn't dictation speed.
        var landed: ContinuousClock.Instant?
        @discardableResult func record() -> UUID {
            self.record(parsed, ms: Self.milliseconds(from: started, to: landed ?? .now), audio: audio)
        }
        let typed = lastTyped
        lastTyped = nil  // anything but plain dictation ends the chance to correct the one before
        // "Undo" right after a correction Yappy made puts the old text back, rather than ⌘Z in the app.
        if parsed.text.isEmpty, parsed.actions.map(\.kind) == [.undo], let undo = pendingUndo,
           undo.pid == focus.pid, ContinuousClock.now - undo.at < FollowUp.window {
            record()
            return undoLastChange()
        }
        pendingUndo = nil  // anything else said moves on from the change
        if let assistant = parsed.actions.first(where: { $0.kind.isAssistant }) {
            record()
            switch assistant.kind {
            case .ask: ask(assistant.arg, lastTyped: typed)
            case .search: search(assistant.arg)
            default: rewrite(instruction: assistant.arg, lastTyped: typed)
            }
            return
        }
        guard !parsed.text.isEmpty || parsed.isCommand else {
            state.transition(to: .idle)  // nothing heard
            return
        }
        let needsKeyboard = !parsed.text.isEmpty || parsed.actions.contains { !isOpenCommand($0) }
        guard !needsKeyboard || injector.canPost else {
            record()
            return missingAccessibility(parsed)
        }
        // Nothing focused to paste into: keep the words on the clipboard rather than send a ⌘V nowhere.
        if !parsed.text.isEmpty, FocusContext.pasteTarget() == .none {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(parsed.text, forType: .string)
            record()
            state.transition(to: .acting(Self.copiedBadge))
            dismiss(after: Self.badgeDuration)
            return
        }
        // Plain dictation into a readable field: look again shortly in case the user fixes a word.
        let watched = parsed.actions.isEmpty && store.prefs.learnFromEdits ? EditLearner.captureTarget() : nil
        let inserted = parsed.text.isEmpty ? "" : spaced(parsed.text)
        run(parsed, beforeOpen: { landed = landed ?? .now })
        let id = record()
        if let watched { learner.watch(watched, inserted: parsed.text, dictation: id) }
        if parsed.actions.isEmpty {
            lastTyped = Typed(inserted: inserted, pid: focus.pid, at: .now, dictation: id)
        }
        if let last = parsed.actions.last {
            state.transition(to: .acting(badge(for: last)))
            dismiss(after: Self.badgeDuration)
        } else {
            state.transition(to: .idle)
        }
    }

    /// Types the text and runs the actions in order. Consecutive text (dictation, new line, snippets)
    /// goes out as one paste: two pastes in a row can race on the clipboard.
    private func run(_ parsed: ParsedUtterance, beforeOpen: () -> Void) {
        var pending = parsed.text.isEmpty ? "" : spaced(parsed.text)
        func flush() {
            injector.insert(pending)
            pending = ""
        }
        for action in parsed.actions {
            switch action.kind {
            case .newLine: pending += "\n"
            case .newParagraph: pending += "\n\n"
            case .pressKey:
                flush()
                TextInjector.Key(rawValue: action.arg).map { injector.press($0) }
            case .deleteLast:
                flush()
                injector.deleteLastInsertion()
            case .undo:
                flush()
                injector.undo()
            case .custom:
                guard let command = customCommand(action) else { continue }
                switch command.action {
                case .text(let text): pending += text
                case .shortcut(let combo):
                    flush()
                    injector.press(combo)
                case .open(let target):
                    flush()
                    beforeOpen()
                    Self.open(target)
                }
            case .send:
                flush()
                switch SendKey(rawValue: action.arg) ?? .enter {
                case .enter: injector.press(.enter)
                case .commandEnter: injector.press(.enter, flags: .maskCommand)
                case .commandShiftD: injector.press(KeyCombo(keyCode: 2, modifiers: CGEventFlags([.maskCommand, .maskShift]).rawValue, display: "⇧⌘D"))
                }
            case .search, .ask, .rewrite, .fix: break  // handled before typing
            }
        }
        flush()
    }

    private func customCommand(_ action: CommandAction) -> CustomCommand? {
        guard action.kind == .custom else { return nil }
        return store.prefs.commands.first { $0.id.uuidString == action.arg }
    }

    private func isOpenCommand(_ action: CommandAction) -> Bool {
        if case .open = customCommand(action)?.action { return true }
        return false
    }

    private func badge(for action: CommandAction) -> ActionBadge {
        guard let command = customCommand(action) else { return ActionBadge(action) }
        return ActionBadge(symbol: command.action.kind.symbol, label: command.phrase.capitalizingFirst)
    }

    /// A URL, a path, or an app name ("Notion" → /Applications/Notion.app).
    private static func open(_ target: String) {
        let target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = (target as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.open(URL(filePath: path))
        } else if let url = URL(string: target), url.scheme != nil {
            NSWorkspace.shared.open(url)
        } else if let app = ["/Applications", "/System/Applications"].map({ "\($0)/\(target).app" })
            .first(where: FileManager.default.fileExists(atPath:)) {
            NSWorkspace.shared.open(URL(filePath: app))
        } else if target.contains("."), let url = URL(string: "https://\(target)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Don't lose what was said: leave it on the clipboard and ask for the permission (once).
    private func missingAccessibility(_ parsed: ParsedUtterance) {
        if !parsed.text.isEmpty {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(parsed.text, forType: .string)
        }
        show(error: parsed.text.isEmpty ? "Allow Accessibility to run commands" : "Copied · allow Accessibility to type")
        if !askedForAccessibility {
            askedForAccessibility = true
            Task { await Permission.accessibility.request() }
        }
    }

    /// A leading space when the text continues a word already before the cursor.
    private func spaced(_ text: String) -> String {
        guard let before = focus.characterBeforeCaret, !before.isWhitespace,
              let first = text.first, first.isLetter || first.isNumber else { return text }
        return " " + text
    }

    static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Int {
        Int(((end - start) / .milliseconds(1)).rounded())
    }

    @discardableResult
    private func record(_ parsed: ParsedUtterance, ms: Int, audio: [Float]) -> UUID {
        let audioSeconds = Double(audio.count) / Double(AudioSpec.sampleRate)
        let summary = parsed.actions.map { a in
            if a.kind.isAssistant || a.kind == .fix { return "\(ActionBadge(a).label): \(a.arg)" }
            return "↳ \(customCommand(a)?.phrase ?? ActionBadge(a).label)"
        }
        let text = ([parsed.text].filter { !$0.isEmpty } + summary).joined(separator: " · ")
        let words = parsed.text.split(whereSeparator: \.isWhitespace).count
        let id = UUID()
        let keepClip = store.prefs.keepClips && !audio.isEmpty
        if keepClip {
            let limit = store.prefs.keepAllClips ? Int.max : ClipStore.limit
            let note = ClipStore.Note(app: focus.appName, bundleID: focus.bundleID,
                                      profile: AppProfile.of(bundleID: focus.bundleID), heard: heard, typed: parsed.text,
                                      actions: parsed.actions.map { $0.arg.isEmpty ? $0.kind.rawValue : "\($0.kind.rawValue)(\($0.arg))" },
                                      previous: heardAfter)
            Task.detached(priority: .utility) { [clips] in
                try? clips.save(audio, sampleRate: AudioSpec.sampleRate, id: id, note: note, limit: limit)
            }
        }
        state.record(.init(id: id, text: text, typed: parsed.text, isCommand: parsed.isCommand, commitMs: ms,
                           app: focus.appName, bundleID: focus.bundleID, words: words, hasClip: keepClip))
        if store.prefs.keepStats {
            stats.add(DictationRecord(at: Date(), words: words, audioSeconds: audioSeconds, commitMs: ms,
                                      app: focus.appName, bundleID: focus.bundleID, isCommand: parsed.isCommand))
        }
        return id
    }

    // MARK: Follow-ups: changing the last dictation by voice

    private struct Change {
        let typed: Typed
        let replacement: String  // what `typed.inserted` becomes, leading space included
        let summary: CommandAction  // for history: "Fixed: Tuesday → Thursday"
        let badge: ActionBadge
        let guessed: Bool
    }

    /// A dictation that changes the one before instead of adding to it, and what the field becomes.
    private func followUpChange(for parsed: ParsedUtterance) async -> Change? {
        guard parsed.actions.isEmpty, !parsed.text.isEmpty, let typed = lastTyped, typed.pid == focus.pid,
              let kind = FollowUp.parse(parsed.text), stillBeforeCaret(typed) else { return nil }
        let previous = typed.inserted
        let fixed = ActionBadge(symbol: "pencil.line", label: "Fixed", canUndo: true)
        switch kind {
        case .replace(let old, let new):
            guard let result = FollowUp.apply(old: old, new: new, to: previous) else { return nil }
            return Change(typed: typed, replacement: result, summary: CommandAction(.fix, "\(old) → \(new)"),
                          badge: fixed, guessed: false)
        case .ask(let said):
            guard LocalModel.isAvailable, undoneGuesses[focus.bundleID ?? "", default: 0] < 2,
                  let guess = await LocalModel.fix(previous: previous.trimmingCharacters(in: .whitespacesAndNewlines),
                                                   correction: said),
                  let result = FollowUp.accept(old: guess.old, new: guess.new, correction: said, previous: previous)
            else { return nil }
            return Change(typed: typed, replacement: result, summary: CommandAction(.fix, "\(guess.old) → \(guess.new)"),
                          badge: fixed, guessed: true)
        case .rewrite(let instruction):
            guard LocalModel.isAvailable,
                  let result = await LocalModel.rewrite(previous.trimmingCharacters(in: .whitespacesAndNewlines),
                                                        instruction: instruction) else { return nil }
            return Change(typed: typed, replacement: Self.leadingSpace(of: previous) + result,
                          summary: CommandAction(.rewrite, instruction),
                          badge: ActionBadge(symbol: "wand.and.stars", label: "Rewritten", canUndo: true), guessed: true)
        }
    }

    /// The last dictation is still the text just before the cursor: the field says so, or, where it
    /// can't be read, nothing was typed or clicked since.
    private func stillBeforeCaret(_ typed: Typed) -> Bool {
        if let before = focus.textBeforeCaret {
            return Self.squashed(before).hasSuffix(Self.squashed(typed.inserted).trimmingCharacters(in: .whitespaces))
        }
        return quietSinceTyped
    }

    /// Apps normalise pasted spacing (non-breaking spaces, runs of spaces): compare without it.
    private nonisolated static func squashed(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ")
            .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    private nonisolated static func leadingSpace(of text: String) -> String {
        String(text.prefix { $0.isWhitespace })
    }

    /// Seconds since the last key press or click anywhere (ours included).
    private nonisolated static func secondsSinceInput() -> Double {
        [CGEventType.keyDown, .leftMouseDown, .rightMouseDown]
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
            .min() ?? .infinity
    }

    private func applyChange(_ change: Change, parsed: ParsedUtterance, committedIn started: ContinuousClock.Instant,
                             audio: [Float]) {
        guard injector.canPost else {
            record(parsed, ms: Self.milliseconds(from: started, to: .now), audio: audio)
            return missingAccessibility(parsed)
        }
        retype(change.typed, as: change.replacement, badge: change.badge, guessed: change.guessed)
        record(ParsedUtterance(text: "", actions: [change.summary]), ms: Self.milliseconds(from: started, to: .now),
               audio: audio)
        Log.dictation.info("follow-up \(change.guessed ? "guessed" : "spelled out", privacy: .public)")
    }

    /// Swaps the last dictation in the field for `replacement`, with a badge whose click puts it back.
    private func retype(_ typed: Typed, as replacement: String, badge: ActionBadge, guessed: Bool) {
        injector.replace(typed.inserted, with: replacement)
        state.correctDictation(typed.dictation, to: replacement.trimmingCharacters(in: .whitespacesAndNewlines))
        lastTyped = Typed(inserted: replacement, pid: typed.pid, at: .now, dictation: typed.dictation)
        pendingUndo = Undo(current: replacement, original: typed.inserted, pid: typed.pid, guessed: guessed,
                           bundleID: focus.bundleID, dictation: typed.dictation)
        state.transition(to: .acting(badge))
        dismiss(after: Self.undoBadgeDuration)
    }

    /// Takes back the change Yappy just made, and learns from it: two guesses taken back in an app and
    /// Yappy stops guessing there.
    private func undoLastChange() {
        guard let undo = pendingUndo else { return }
        pendingUndo = nil
        dismissTask?.cancel()
        guard undo.pid == nil || NSWorkspace.shared.frontmostApplication?.processIdentifier == undo.pid else {
            return show(error: "Go back to that app to undo")
        }
        if let dictation = undo.dictation {
            injector.replace(undo.current, with: undo.original)
            state.correctDictation(dictation, to: undo.original.trimmingCharacters(in: .whitespacesAndNewlines))
            lastTyped = Typed(inserted: undo.original, pid: undo.pid, at: .now, dictation: dictation)
        } else {
            injector.undo()
        }
        if undo.guessed, let app = undo.bundleID {
            undoneGuesses[app, default: 0] += 1
            Log.dictation.info("a guessed change was undone (\(self.undoneGuesses[app] ?? 0) in this app)")
        }
        state.transition(to: .acting(ActionBadge(symbol: "arrow.uturn.backward", label: "Put back")))
        dismiss(after: Self.badgeDuration)
    }

    // MARK: Assistant: "Yappy, …"

    /// "Yappy, …": does it when it's one of the Mac actions, changes the dictation just before when
    /// it asks for that ("Yappy, change Wednesday to Friday"), and otherwise answers it in the notch
    /// (or runs `otherwise`).
    private func ask(_ question: String, lastTyped typed: Typed? = nil, otherwise: ((DictationController) -> Void)? = nil) {
        guard LocalModel.isAvailable else { return show(error: LocalModel.unavailableReason) }
        let request = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard request.count > 4 else { return otherwise?(self) ?? answer(request) }
        let pid = focus.pid
        let recent = typed.flatMap { $0.pid == pid && stillBeforeCaret($0) ? $0 : nil }
        // The phase stays .transcribing (the shimmer) while the model decides.
        Task { [weak self] in
            // Right after a dictation, ask whether this changes it, alongside the plan.
            let previous = recent?.inserted.trimmingCharacters(in: .whitespacesAndNewlines)
            async let change = previous == nil ? nil : LocalModel.change(previous: previous!, request: request)
            async let lookup = LocalModel.needsLookup(request)
            let draft = await LocalModel.plan(request)
            if let recent, let guess = await change, let self, self.fixLast(recent, guess: guess, said: request) {
                return
            }
            guard let self, self.state.phase == .transcribing else { return }
            // Live facts (rates, prices, weather) aren't in the model: look them up instead of guessing.
            if draft?.kind == .answer, await lookup { return self.search(request) }
            let action = draft.flatMap { MacAction.validated($0, request: request, apps: AppEntry.installed()) }
            guard let action else { return otherwise?(self) ?? self.answer(request) }
            Log.dictation.info("mac action: \(action.badge.symbol, privacy: .public)")
            self.perform(action, frontmost: pid)
        }
    }

    /// Makes the change to the last dictation that the request asked for, if it holds up against the
    /// text (the same check as a correction without the wake word).
    private func fixLast(_ typed: Typed, guess: (old: String, new: String), said: String) -> Bool {
        guard undoneGuesses[focus.bundleID ?? "", default: 0] < 2, state.phase == .transcribing,
              let result = FollowUp.accept(old: guess.old, new: guess.new, correction: said, previous: typed.inserted)
        else { return false }
        retype(typed, as: result, badge: ActionBadge(symbol: "pencil.line", label: "Fixed", canUndo: true), guessed: true)
        return true
    }

    private func perform(_ action: MacAction, frontmost pid: pid_t?) {
        if case .timer(let minutes) = action {
            startTimer(minutes: minutes)
        } else {
            do { try MacActionRunner.run(action, frontmost: pid) } catch {
                return show(error: error.localizedDescription)
            }
        }
        state.transition(to: .acting(action.badge))
        dismiss(after: Self.badgeDuration)
    }

    /// One timer at a time: a new one replaces it. It rings even with sounds off, since it was asked for.
    private func startTimer(minutes: Int) {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled, let self else { return }
            NSSound(named: "Glass")?.play()
            switch self.state.phase {
            case .idle, .acting, .error:
                self.state.transition(to: .acting(ActionBadge(symbol: "timer", label: "Timer done · \(MacAction.duration(minutes))")))
                self.dismiss(after: Self.timerBadgeDuration)
            default: break
            }
        }
    }

    /// Answers a spoken question in the notch with the on-device model, streaming as it writes.
    private func answer(_ question: String) {
        let context = store.prefs.shareFocusContext ? focus.addingWindowAndSelection() : nil
        var question = question
        if question.isEmpty || ["this", "this.", "that"].contains(question.lowercased()) {
            guard context?.selectedText != nil else { return show(error: "Select something, then ask") }
            question = "Explain the selected text."
        }
        state.answer = Answer(question: question.capitalizingFirst)
        state.transition(to: .answering)
        let described = Self.describe(context)
        answerTask = Task { [weak self] in
            do {
                for try await text in LocalModel.answer(question, context: described) {
                    guard let self, !Task.isCancelled, self.state.phase == .answering else { return }
                    self.state.answer.text = text
                }
                guard let self, !Task.isCancelled, self.state.phase == .answering else { return }
                self.finishAnswer(self.state.answer.text)
            } catch {
                guard let self, !Task.isCancelled, self.state.phase == .answering else { return }
                Log.dictation.error("answer failed: \(error.localizedDescription, privacy: .public)")
                self.show(error: (error as? LocalModelError)?.errorDescription ?? "Couldn't answer that")
            }
        }
    }

    /// Long enough to read the answer: about 200 words a minute, at least 5 s.
    nonisolated static func readingTime(_ text: String) -> Duration {
        .seconds(min(30, 5 + Double(text.count) / 18))
    }

    /// What the model may know about the screen: only what the user chose to share.
    private nonisolated static func describe(_ context: FocusContext?) -> String? {
        guard let context else { return nil }
        let parts = [context.appName.map { "App: \($0)" }, context.windowTitle.map { "Window: \($0)" },
                     context.selectedText.map { "Selected text: \($0.prefix(4000))" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    /// Opens a web search in the browser; "search this" searches the selection.
    private func search(_ query: String) {
        var query = query.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if query.isEmpty || ["this", "that"].contains(query.lowercased()) {
            guard store.prefs.shareFocusContext else { return show(error: "Turn on sharing the selection in Settings") }
            guard let selected = focus.addingWindowAndSelection().selectedText?
                .trimmingCharacters(in: .whitespacesAndNewlines), !selected.isEmpty
            else { return show(error: "Select something, then search") }
            query = String(selected.prefix(300))
        }
        guard store.prefs.searchInNotch else { return searchInBrowser(query) }
        // The phase stays .transcribing (the shimmer) while the results come.
        answerTask = Task { [weak self] in
            let results: [WebSearch.Result]
            do { results = try await WebSearch.search(query) } catch {
                guard let self, !(error is CancellationError), self.state.phase == .transcribing else { return }
                Log.dictation.error("search failed, opening the browser: \(String(describing: error), privacy: .public)")
                return self.searchInBrowser(query)
            }
            guard let self, !Task.isCancelled, self.state.phase == .transcribing else { return }
            guard !results.isEmpty else { return self.show(error: "Nothing found") }
            self.state.answer = Answer(question: query.capitalizingFirst, sources: results.map(\.url))
            self.state.transition(to: .answering)
            guard LocalModel.isAvailable else { return self.finishAnswer(Self.digest(results)) }
            do {
                for try await text in LocalModel.summarize(query, results: results) {
                    guard !Task.isCancelled, self.state.phase == .answering else { return }
                    self.state.answer.text = text
                }
                guard !Task.isCancelled, self.state.phase == .answering else { return }
                self.finishAnswer(self.state.answer.text)
            } catch {
                guard !Task.isCancelled, self.state.phase == .answering else { return }
                self.finishAnswer(Self.digest(results))  // the model refused or failed: the top result says it
            }
        }
    }

    /// Without the on-device model: the top result's own words.
    nonisolated static func digest(_ results: [WebSearch.Result]) -> String {
        guard let top = results.first else { return "" }
        return top.snippet.isEmpty ? top.title : "\(top.title): \(top.snippet)"
    }

    private func finishAnswer(_ text: String) {
        state.answer.text = text
        state.answer.isDone = true
        // Sources take a moment longer: they're there to be clicked.
        dismiss(after: Self.readingTime(text) + (state.answer.sources.isEmpty ? .zero : .seconds(4)))
    }

    private func searchInBrowser(_ query: String) {
        guard let url = Self.searchURL(query) else { return }
        NSWorkspace.shared.open(url)
        state.transition(to: .acting(ActionBadge(symbol: "magnifyingglass", label: "Searching the web")))
        dismiss(after: Self.badgeDuration)
    }

    nonisolated static func searchURL(_ query: String) -> URL? {
        var components = URLComponents(string: "https://www.google.com/search")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        return components?.url
    }

    /// "Yappy, make it more formal": rewrites the selection, or else the dictation just typed.
    private func rewrite(instruction: String, lastTyped typed: Typed?) {
        guard LocalModel.isAvailable else { return show(error: LocalModel.unavailableReason) }
        let selection = store.prefs.shareFocusContext ? focus.addingWindowAndSelection().selectedText : nil
        let target = selection == nil ? typed.flatMap { stillBeforeCaret($0) ? $0 : nil } : nil
        // Nothing to rewrite: "make this window full screen" is a request, so it goes to the planner.
        guard let source = selection ?? target?.inserted.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return ask(instruction, otherwise: { $0.show(error: "Select the text to rewrite") })
        }
        let pid = focus.pid
        // The phase stays .transcribing (the shimmer) while the model writes.
        Task { [weak self] in
            let result = await LocalModel.rewrite(source, instruction: instruction)
            guard let self, self.state.phase == .transcribing else { return }
            guard let result else { return self.show(error: "Couldn't rewrite that") }
            let badge = ActionBadge(symbol: "wand.and.stars", label: "Rewritten", canUndo: true)
            if let target {
                self.retype(target, as: Self.leadingSpace(of: target.inserted) + result, badge: badge, guessed: true)
            } else if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                self.injector.insert(result)  // replaces the selection
                self.pendingUndo = Undo(current: result, original: source, pid: pid, guessed: true,
                                        bundleID: self.focus.bundleID, dictation: nil)
                self.state.transition(to: .acting(badge))
                self.dismiss(after: Self.undoBadgeDuration)
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(result, forType: .string)
                self.state.transition(to: .acting(Self.copiedBadge))
                self.dismiss(after: Self.badgeDuration)
            }
        }
    }

    // MARK: Transient states

    func dismissAnswer() {
        answerTask?.cancel()
        answerTask = nil
        if state.phase == .answering { state.transition(to: .idle) }
    }

    private func show(error message: String) {
        Log.dictation.error("error shown: \(message, privacy: .public)")
        restoreOutput()
        capture.stop()
        state.transition(to: .error(message))
        dismiss(after: Self.errorDuration)
    }

    private func restoreOutput() {
        muteTask?.cancel()
        muteTask = nil
        outputMute.release()
    }

    /// Never leave the user's Mac muted.
    func shutdown() {
        restoreOutput()
    }

    private func dismiss(after delay: Duration) {
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            switch self.state.phase {
            case .acting, .error: self.state.transition(to: .idle)
            case .answering: self.dismissAnswer()
            default: break
            }
        }
    }
}

extension String {
    var capitalizingFirst: String { prefix(1).uppercased() + dropFirst() }
}
