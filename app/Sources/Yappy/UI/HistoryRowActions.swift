import SwiftUI

/// The hover actions on a dictation row: play or stop its audio, copy it, delete it.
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

/// The trailing slot of a history row: the latency figure at rest, the actions on hover (or while
/// its clip plays), "Copied" right after a copy.
struct HistoryRowTrailing: View {
    let item: AppState.Dictation
    let history: HistoryController
    let hovering: Bool
    var size: CGFloat = 26

    var body: some View {
        let copied = history.copiedID == item.id
        let showActions = !copied && (hovering || history.playingID == item.id)
        ZStack(alignment: .trailing) {
            Text("\(item.commitMs) ms")
                .font(Theme.Typography.metric)
                .foregroundStyle(Theme.Palette.inkSecondary)
                .help("Key released → text in the app")
                .opacity(showActions || copied ? 0 : 1)
            HistoryRowActions(item: item, history: history, size: size)
                .opacity(showActions ? 1 : 0)
                .allowsHitTesting(showActions)
            if copied { CopiedTag() }
        }
        .animation(Theme.Motion.fade, value: showActions)
        .animation(Theme.Motion.pop, value: copied)
    }
}
