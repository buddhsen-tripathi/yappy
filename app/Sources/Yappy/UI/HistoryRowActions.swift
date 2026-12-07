import SwiftUI

/// The hover actions on a dictation row: play or stop its audio, copy it, fix it, delete it.
struct HistoryRowActions: View {
    let item: AppState.Dictation
    let history: HistoryController
    var size: CGFloat = 26

    var body: some View {
        let playing = history.playingID == item.id
        HStack(spacing: Theme.Spacing.xs) {
            if item.hasClip {
                RowIconButton(symbol: playing ? "stop.fill" : "play.fill", help: playing ? "Stop" : "Play recording",
                              tint: Theme.Palette.accent, size: size, isActive: playing) { history.togglePlay(item) }
            }
            if item.canCopy {
                RowIconButton(symbol: "doc.on.doc", help: "Copy", tint: Theme.Palette.accent, size: size) { history.copy(item) }
                RowIconButton(symbol: "pencil", help: "Fix a misheard word (Yappy learns it)",
                              tint: Theme.Palette.accent, size: size) { history.beginFix(item) }
            }
            RowIconButton(symbol: "trash", help: "Delete", tint: Theme.Palette.warning, size: size) {
                withAnimation(Theme.Motion.enter) { history.delete(item) }
            }
        }
    }
}

/// A brief "Copied" confirmation where the row's actions were.
struct CopiedTag: View {
    var body: some View {
        Label("Copied", systemImage: "checkmark")
            .font(Theme.Typography.caption.weight(.semibold))
            .foregroundStyle(Theme.Palette.accent)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Capsule().fill(Theme.Palette.accentSoft))
            .transition(.scale(scale: 0.9).combined(with: .opacity))
    }
}

/// "Learned", after a fix taught Yappy a word.
struct LearnedTag: View {
    let term: String

    var body: some View {
        Label("Learned", systemImage: "sparkles")
            .font(Theme.Typography.caption.weight(.semibold))
            .foregroundStyle(Theme.Palette.accent)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Capsule().fill(Theme.Palette.accentSoft))
            .help("“\(term)” is in your vocabulary now")
            .transition(.scale(scale: 0.9).combined(with: .opacity))
    }
}

/// Inline correction of a dictation: Return saves (and teaches Yappy), Esc cancels.
struct HistoryFixField: View {
    let item: AppState.Dictation
    let history: HistoryController
    @State private var draft: String
    @FocusState private var focused: Bool

    init(item: AppState.Dictation, history: HistoryController) {
        self.item = item
        self.history = history
        _draft = State(initialValue: item.copyText)
    }

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.xs) {
            TextField("What you said", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.Typography.body)
                .lineLimit(1...5)
                .focused($focused)
                .onSubmit(save)
                .onExitCommand { history.cancelFix() }
            RowIconButton(symbol: "checkmark", help: "Save fix (Return)", tint: Theme.Palette.accent, size: 22, isActive: true, action: save)
        }
        .padding(.leading, Theme.Spacing.s)
        .padding(.trailing, 3)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous).fill(Theme.Palette.canvas))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous)
            .strokeBorder(Theme.Palette.accent.opacity(0.6)))
        .onAppear { focused = true }
    }

    private func save() {
        history.commitFix(item, to: draft)
    }
}

/// The trailing slot of a history row: the latency figure at rest, the actions on hover (or while
/// its clip plays), "Copied" right after a copy.
struct HistoryRowTrailing: View {
    let item: AppState.Dictation
    let history: HistoryController
    let hovering: Bool
    var size: CGFloat = 26

    var body: some View {
        let learned = history.learned?.id == item.id ? history.learned?.term : nil
        let copied = learned == nil && history.copiedID == item.id
        let showActions = !copied && learned == nil && (hovering || history.playingID == item.id)
        ZStack(alignment: .trailing) {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(Self.when(item.at, now: context.date))
                    .font(Theme.Typography.metric)
                    .foregroundStyle(Theme.Palette.inkTertiary)
                    .help(item.at.formatted(date: .abbreviated, time: .shortened))
            }
            .opacity(showActions || copied || learned != nil ? 0 : 1)
            HistoryRowActions(item: item, history: history, size: size)
                .opacity(showActions ? 1 : 0)
                .allowsHitTesting(showActions)
            if copied { CopiedTag() }
            if let learned { LearnedTag(term: learned) }
        }
        .animation(Theme.Motion.fade, value: showActions)
        .animation(Theme.Motion.pop, value: copied)
        .animation(Theme.Motion.pop, value: learned)
    }

    /// "Just now", "4 min ago", then the clock time; another day adds the date.
    nonisolated static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "Just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}
