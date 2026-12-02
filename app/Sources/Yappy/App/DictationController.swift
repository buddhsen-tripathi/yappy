import AppKit

/// Runs push-to-talk end to end: hotkey → microphone → speech engine → command router → the focused app,
/// moving `AppState` through its phases on the way.
@MainActor
final class DictationController {
    /// Keep recording this long after release: people let go as the last word ends.
    static let releaseTail: Duration = .milliseconds(120)
    static let badgeDuration: Duration = .milliseconds(1100)
    static let errorDuration: Duration = .seconds(3)

    let state: AppState
    private let capture = AudioCapture()
    private let hotkeys = HotkeyMonitor()
    private let injector = TextInjector()
    private let router = CommandRouter()
    private var engine: (any SpeechEngine)?
    private var focus = FocusContext.empty
    private var dismissTask: Task<Void, Never>?
    private var levelTask: Task<Void, Never>?
    private var askedForAccessibility = false

    init(state: AppState) {
        self.state = state
        hotkeys.onPress = { [weak self] in self?.begin() }
        hotkeys.onRelease = { [weak self] in self?.commit() }
        hotkeys.onCancel = { [weak self] in self?.cancel() }
    }

    func start() {
        applyHotkeySettings()
        levelTask = Task { [weak self, capture] in
            for await level in capture.levels { self?.state.pushLevel(level) }
        }
        Task { await loadModel() }
    }

    /// Re-registers the hotkey after a change in the menu.
    func applyHotkeySettings() {
        if state.hotkeyEnabled { hotkeys.start(state.hotkey) } else { hotkeys.stop() }
    }

    // MARK: Model

    func loadModel() async {
        state.model = .loading("Loading model")
        let started = ContinuousClock.now
        do {
            let bundle = try ModelBundle.locate()
            state.model = .loading("Loading \(bundle.name)")
            // Load and warm up off the main actor: the first run compiles the encoder for the Neural Engine.
            let engine = try await Task.detached(priority: .userInitiated) {
                let engine = try ParakeetCoreML(bundle: bundle)
                try await engine.warmUp()
                return engine
            }.value
            self.engine = engine
            let seconds = (ContinuousClock.now - started) / .seconds(1)
            state.model = .ready(name: bundle.name, loadSeconds: seconds)
        } catch {
            state.model = .failed(error.localizedDescription)
        }
        state.memoryMB = MemoryProbe.footprintMB()
    }

    // MARK: Push-to-talk

    private func begin() {
        guard state.isModelReady else {
            if case .loading = state.model { show(error: "Model still loading") } else { show(error: "Model not ready") }
            return
        }
        guard Permission.microphone.isGranted else {
            show(error: "Microphone access needed")
            Task { await Permission.microphone.request() }
            return
        }
        dismissTask?.cancel()
        focus = FocusContext.capture()  // before anything of ours can move focus
        do {
            try capture.start()
            state.transition(to: .listening)
        } catch {
            show(error: error.localizedDescription)
        }
    }

    private func cancel() {
        capture.stop()
        if state.phase.isBusy { state.transition(to: .idle) }
    }

    private func commit() {
        guard state.phase == .listening, let engine else { return cancel() }
        Task {
            try? await Task.sleep(for: Self.releaseTail)
            let audio = capture.stop()
            state.transition(to: .transcribing)
            let stopped = ContinuousClock.now
            do {
                let transcript = try await engine.transcribe(audio)
                let parsed = router.route(transcript, audio: audio)
                perform(parsed, committedIn: stopped)
            } catch {
                show(error: error.localizedDescription)
            }
            state.memoryMB = MemoryProbe.footprintMB()
        }
    }

    // MARK: Acting on what was said

    private func perform(_ parsed: ParsedUtterance, committedIn started: ContinuousClock.Instant) {
        if let assistant = parsed.actions.first(where: { $0.kind.isAssistant }) {
            record(parsed, started)
            state.transition(to: .answering(AnswerCard(intent: assistant.kind, query: assistant.arg, context: focus)))
            return
        }
        guard !parsed.text.isEmpty || parsed.isCommand else {
            state.transition(to: .idle)  // nothing heard
            return
        }
        guard injector.canPost else {
            // Don't lose what was said: leave it on the clipboard and ask for the permission (once).
            if !parsed.text.isEmpty {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(parsed.text, forType: .string)
            }
            record(parsed, started)
            show(error: parsed.text.isEmpty ? "Allow Accessibility to run commands" : "Copied · allow Accessibility to type")
            if !askedForAccessibility {
                askedForAccessibility = true
                Task { await Permission.accessibility.request() }
            }
            return
        }
        if !parsed.text.isEmpty { injector.insert(spaced(parsed.text)) }
        for action in parsed.actions { run(action) }
        record(parsed, started)
        if let last = parsed.actions.last {
            state.transition(to: .acting(ActionBadge(last)))
            dismiss(after: Self.badgeDuration)
        } else {
            state.transition(to: .idle)
        }
    }

    private func run(_ action: CommandAction) {
        switch action.kind {
        case .pressKey: TextInjector.Key(rawValue: action.arg).map { injector.press($0) }
        case .newLine: injector.insert("\n")
        case .newParagraph: injector.insert("\n\n")
        case .deleteLast: injector.deleteLastInsertion()
        case .undo: injector.undo()
        case .search, .ask, .rewrite: break  // the assistant card
        }
    }

    /// A leading space when the text continues a word already before the cursor.
    private func spaced(_ text: String) -> String {
        guard let before = focus.characterBeforeCaret, !before.isWhitespace,
              let first = text.first, first.isLetter || first.isNumber else { return text }
        return " " + text
    }

    private func record(_ parsed: ParsedUtterance, _ started: ContinuousClock.Instant) {
        let ms = Int(((ContinuousClock.now - started) / .milliseconds(1)).rounded())
        let summary = parsed.actions.map { a in a.kind.isAssistant ? "\(ActionBadge(a).label): \(a.arg)" : "↳ \(ActionBadge(a).label)" }
        let text = ([parsed.text].filter { !$0.isEmpty } + summary).joined(separator: " · ")
        state.record(.init(text: text, isCommand: parsed.isCommand, commitMs: ms))
    }

    // MARK: Transient states

    func dismissAnswer() {
        if case .answering = state.phase { state.transition(to: .idle) }
    }

    private func show(error message: String) {
        capture.stop()
        state.transition(to: .error(message))
        dismiss(after: Self.errorDuration)
    }

    private func dismiss(after delay: Duration) {
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            switch self.state.phase {
            case .acting, .error: self.state.transition(to: .idle)
            default: break
            }
        }
    }
}
