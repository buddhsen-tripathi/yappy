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
        case answering(AnswerCard)
        case error(String)

        var isBusy: Bool { self == .listening || self == .transcribing }
    }

    enum ModelStatus: Equatable {
        case loading(String)  // what it's doing
        case ready(name: String, loadSeconds: Double)
        case failed(String)
    }

    struct Dictation: Identifiable, Equatable {
        let id = UUID()
        let text: String  // what was typed, or the command that ran
        let isCommand: Bool
        let commitMs: Int  // audio stop -> text in the app
        var app: String?  // where it went
        var bundleID: String?
        var words = 0  // dictated words (commands don't count)
        let at = Date()
    }

    private(set) var phase: Phase = .idle
    var model: ModelStatus = .loading("Starting")
    var memoryMB = 0
    /// Folder of the loaded model bundle.
    var modelPath: String?
    private(set) var history: [Dictation] = []
    /// Recent microphone levels (linear RMS), newest last, for the waveform.
    private(set) var levels: [Float] = Array(repeating: 0, count: AppState.levelCount)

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
        if next == .listening { levels = Array(repeating: 0, count: Self.levelCount) }
        if next != .listening { isHandsFree = false }
        return true
    }

    /// idle → listening → transcribing → (idle | acting | answering); any → error → idle.
    /// A new press may interrupt a badge, a card or an error.
    static func allows(from: Phase, to: Phase) -> Bool {
        switch (from, to) {
        case (_, .error), (_, .idle): true
        case (.idle, .listening), (.acting, .listening), (.answering, .listening), (.error, .listening): true
        case (.listening, .transcribing): true
        case (.transcribing, .acting), (.transcribing, .answering): true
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
    }
}

/// The short-lived confirmation the pill shows when a command fires ("↵ Enter").
struct ActionBadge: Equatable, Sendable {
    let symbol: String  // SF Symbol
    let label: String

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
        case .search: (symbol, label) = ("magnifyingglass", "Search")
        case .ask: (symbol, label) = ("sparkles", "Ask")
        case .rewrite: (symbol, label) = ("wand.and.stars", "Rewrite")
        }
    }

    init(symbol: String, label: String) {
        self.symbol = symbol
        self.label = label
    }
}

/// What the assistant card shows for a "Yappy ..." command.
struct AnswerCard: Equatable, Sendable {
    let intent: CommandKind
    let query: String
    let context: FocusContext
}
