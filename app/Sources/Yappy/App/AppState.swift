import Foundation
import Observation

/// The one source of truth the UI renders: where the dictation pipeline is, plus status shown in the menu.
@MainActor @Observable
final class AppState {
    enum Phase: Equatable {
        case idle
        case listening
        case transcribing
        case acting(ActionBadge)
        /// A spoken question's answer in the notch; the words are in `answer`.
        case answering
        /// Yappy Dive: listening and working until it's told to stop; what it's doing is in `dive`.
        case diving
        case error(String)

        var isBusy: Bool { self == .listening || self == .transcribing }
    }

    enum ModelStatus: Equatable {
        case loading(String)  // what it's doing
        case ready(name: String, loadSeconds: Double)
        /// No model on this Mac yet: it downloads once, when the user asks (`requestModelDownload`).
        case missing
        case failed(String)
    }

    /// The model download in progress, or how it stopped.
    enum Download: Equatable {
        case running(done: Int64, total: Int64)
        case failed(String)
    }

    struct Dictation: Identifiable, Equatable {
        var id = UUID()  // also names its audio clip
        var text: String  // what was typed, or the command that ran
        /// The dictated words alone, without command summaries: what Copy takes.
        var typed = ""
        let isCommand: Bool
        let commitMs: Int  // key up -> text in the app
        var app: String?  // where it went
        var bundleID: String?
        var words = 0  // dictated words (commands don't count)
        /// Its audio is in the clip store.
        var hasClip = false
        let at = Date()

        /// What Copy puts on the clipboard; empty for commands that typed nothing.
        var copyText: String { typed.isEmpty && !isCommand ? text : typed }
        var canCopy: Bool { !copyText.isEmpty }
    }

    private(set) var phase: Phase = .idle
    var model: ModelStatus = .loading("Starting")
    var memoryMB = 0
    /// Folder of the loaded model bundle.
    var modelPath: String?
    var download: Download?
    var diveDownload: Download?
    @ObservationIgnored var requestDiveDownload: @MainActor () -> Void = {}
    @ObservationIgnored var pauseDiveDownload: @MainActor () -> Void = {}
    /// A newer version on heyyappy.com, if there is one (`UpdateCheck`).
    var update: String?
    var updateCheckedAt: Date?
    /// Starts (or retries) the model download; set by the dictation controller.
    @ObservationIgnored var requestModelDownload: @MainActor () -> Void = {}
    private(set) var history: [Dictation] = []
    /// Recent microphone levels (linear RMS), newest last, for the waveform.
    private(set) var levels: [Float] = Array(repeating: 0, count: AppState.levelCount)

    /// Words decoded so far in this dictation, phrase by phrase, before any formatting.
    var liveText = ""
    /// The answer being shown (or streamed) while `phase` is `.answering`.
    var answer = Answer()
    /// The control on screen that the answer is about, while it's showing.
    var pointer: ScreenPointer?
    /// What Yappy Dive is doing, while `phase` is `.diving`.
    var dive = Dive()
    /// Listening hands-free (toggle mode): the pill shows how to finish.
    var isHandsFree = false
    /// A shortcut recorder is listening for keys: push-to-talk stands down.
    var isRecordingShortcut = false

    static let levelCount = 48
    static let historyLimit = 100

    var isModelReady: Bool {
        if case .ready = model { return true }
        return false
    }

    /// Moves to `next` if the machine allows it; returns whether it did.
    @discardableResult
    func transition(to next: Phase) -> Bool {
        guard Self.allows(from: phase, to: next) else { return false }
        phase = next
        if next == .listening {
            levels = Array(repeating: 0, count: Self.levelCount)
            liveText = ""
        }
        if next != .listening { isHandsFree = false }
        if next != .answering { pointer = nil }
        return true
    }

    /// idle → listening → transcribing → (idle | acting | answering); any → error → idle; a timer shows a badge.
    /// A new press may interrupt a badge, a card or an error.
    static func allows(from: Phase, to: Phase) -> Bool {
        switch (from, to) {
        case (_, .error), (_, .idle): true
        case (.idle, .listening), (.acting, .listening), (.answering, .listening), (.error, .listening): true
        case (.listening, .transcribing): true
        case (.idle, .diving), (.transcribing, .diving), (.acting, .diving), (.answering, .diving), (.error, .diving): true
        case (.transcribing, .acting), (.transcribing, .answering): true
        case (.acting, .acting): true  // a click on Undo confirms with a new badge
        case (.idle, .acting), (.error, .acting): true  // a timer going off
        default: false
        }
    }

    func pushLevel(_ level: Float) {
        levels.removeFirst()
        levels.append(level)
    }

    func record(_ dictation: Dictation) {
        history.insert(dictation, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        // The clip store keeps only the newest clips.
        for index in history.indices.dropFirst(ClipStore.limit) where history[index].hasClip {
            history[index].hasClip = false
        }
    }

    func removeDictation(_ id: Dictation.ID) {
        history.removeAll { $0.id == id }
    }

    /// The user fixed what was typed: the row shows (and copies) the fixed text.
    func correctDictation(_ id: Dictation.ID, to corrected: String) {
        guard let index = history.firstIndex(where: { $0.id == id }) else { return }
        let old = history[index].copyText
        if !old.isEmpty, let range = history[index].text.range(of: old) {
            history[index].text.replaceSubrange(range, with: corrected)
        } else {
            history[index].text = corrected
        }
        history[index].typed = corrected
    }

    /// The clips were cleared: nothing left to play.
    func forgetClips() {
        for index in history.indices where history[index].hasClip { history[index].hasClip = false }
    }
}

/// The short-lived confirmation the pill shows when a command fires ("↵ Enter").
struct ActionBadge: Equatable, Sendable {
    let symbol: String  // SF Symbol
    let label: String
    /// A click takes it back (a correction Yappy made to the last dictation).
    var canUndo = false

    init(_ action: CommandAction) {
        switch action.kind {
        case .pressKey:
            let key = TextInjector.Key(rawValue: action.arg)
            symbol = switch key {
            case .enter: "return"
            case .tab: "arrow.right.to.line"
            case .escape: "escape"
            case .backspace: "delete.left"
            case .space: "space"
            case .up: "arrow.up"
            case .down: "arrow.down"
            case nil: "keyboard"
            }
            label = action.arg.capitalized
        case .newLine: (symbol, label) = ("text.append", "New line")
        case .newParagraph: (symbol, label) = ("paragraphsign", "New paragraph")
        case .deleteLast: (symbol, label) = ("delete.backward", "Scratched")
        case .undo: (symbol, label) = ("arrow.uturn.backward", "Undo")
        case .custom: (symbol, label) = ("sparkle", "Command")
        case .send: (symbol, label) = ("paperplane.fill", "Sent")
        case .fix: (symbol, label) = ("pencil.line", "Fixed")
        case .search: (symbol, label) = ("magnifyingglass", "Search")
        case .ask: (symbol, label) = ("sparkles", "Ask")
        case .rewrite: (symbol, label) = ("wand.and.stars", "Rewrite")
        case .dive: (symbol, label) = ("water.waves", "Yappy Dive")
        }
    }

    init(symbol: String, label: String, canUndo: Bool = false) {
        self.symbol = symbol
        self.label = label
        self.canUndo = canUndo
    }
}

/// Yappy Dive at one moment.
struct Dive: Equatable, Sendable {
    enum Step: Sendable { case listening, hearing, working, asking }
    var step = Step.listening
    /// The words being said, or the request being worked on.
    var heard = ""
    /// What it's about to click, what it did, or why it didn't.
    var note = ""
    /// What it's asking before it goes on.
    var question = ""
    var isProblem = false
}

/// A question asked out loud ("Yappy, what's 15% of 240?") and the on-device model's answer.
struct Answer: Equatable, Sendable {
    var question = ""
    var text = ""
    var isDone = false
    /// Where a search answer came from, in the order the results were given.
    var sources: [URL] = []
}
