import AppKit
import AVFoundation
import Observation

/// What the history rows can do, shared by the menu bar and Home: copy a dictation for good,
/// replay its audio, fix what was misheard (which teaches Yappy), delete it.
@MainActor @Observable
final class HistoryController {
    /// The row whose clip is playing.
    private(set) var playingID: AppState.Dictation.ID?
    /// The row just copied, for a moment of "Copied" feedback.
    private(set) var copiedID: AppState.Dictation.ID?
    /// The row being fixed inline.
    private(set) var editingID: AppState.Dictation.ID?
    /// What the last fix taught, for a moment of feedback on that row.
    private(set) var learned: (id: AppState.Dictation.ID, term: String)?

    @ObservationIgnored let state: AppState
    @ObservationIgnored let clips: ClipStore
    @ObservationIgnored let learner: EditLearner
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var playTask: Task<Void, Never>?
    @ObservationIgnored private var copiedTask: Task<Void, Never>?
    @ObservationIgnored private var learnedTask: Task<Void, Never>?

    static let copiedFeedback: Duration = .milliseconds(1400)

    init(state: AppState, clips: ClipStore, learner: EditLearner) {
        self.state = state
        self.clips = clips
        self.learner = learner
    }

    /// Leaves the text on the clipboard (no restore, unlike dictation's paste).
    func copy(_ item: AppState.Dictation) {
        guard item.canCopy else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.copyText, forType: .string)
        copiedID = item.id
        copiedTask?.cancel()
        copiedTask = Task { [weak self] in
            try? await Task.sleep(for: Self.copiedFeedback)
            guard !Task.isCancelled, self?.copiedID == item.id else { return }
            self?.copiedID = nil
        }
    }

    func beginFix(_ item: AppState.Dictation) {
        guard item.canCopy else { return }
        editingID = item.id
    }

    func cancelFix() {
        editingID = nil
    }

    /// Saves the fixed text on the row and hands it to the learner.
    func commitFix(_ item: AppState.Dictation, to corrected: String) {
        editingID = nil
        let corrected = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !corrected.isEmpty, corrected != item.copyText else { return }
        let correction = learner.learnFromFix(original: item.copyText, corrected: corrected, dictation: item.id)
        state.correctDictation(item.id, to: corrected)
        guard let correction else { return }
        learned = (item.id, correction.meant)
        learnedTask?.cancel()
        learnedTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.learned = nil
        }
    }

    func togglePlay(_ item: AppState.Dictation) {
        if playingID == item.id { return stop() }
        stop()
        guard item.hasClip, let player = try? AVAudioPlayer(contentsOf: clips.url(for: item.id)), player.play() else { return }
        self.player = player
        playingID = item.id
        playTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(player.duration) + .milliseconds(150))
            guard !Task.isCancelled, self?.playingID == item.id else { return }
            self?.stop()
        }
    }

    func stop() {
        playTask?.cancel()
        player?.stop()
        player = nil
        playingID = nil
    }

    /// Removes the row and its audio.
    func delete(_ item: AppState.Dictation) {
        if playingID == item.id { stop() }
        state.removeDictation(item.id)
        clips.delete(item.id)
    }

    func clearClips() {
        stop()
        clips.clear()
        state.forgetClips()
    }
}
