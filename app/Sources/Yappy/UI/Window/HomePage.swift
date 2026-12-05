import AppKit
import SwiftUI

/// A greeting, this session's dictations, and the numbers that matter.
struct HomePage: View {
    @Environment(AppState.self) private var state
    @Environment(PreferencesStore.self) private var store
    @Environment(StatsStore.self) private var stats

    var body: some View {
        PageScaffold(Self.greeting(), subtitle: Self.summary(stats.summary, hotkey: store.prefs.hotkey.label)) {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                MetricEyebrow("This session")
                HStack(alignment: .top, spacing: 20) {
                    Group {
                        if state.history.isEmpty {
                            BentoCard {
                                EmptyState(symbol: "waveform", title: "Nothing yet",
                                           message: "\(store.prefs.hotkeyInstruction). Dictations appear here.")
                            }
                        } else {
                            BentoCard(padding: 0) {
                                VStack(spacing: 0) {
                                    ForEach(state.history) { item in
                                        SessionRow(item: item)
                                        if item.id != state.history.last?.id {
                                            Rectangle().fill(Theme.Palette.hairline).frame(height: 1)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .fixedSize(horizontal: false, vertical: true)

                    // Cards hug their content and sit at the top: the list beside them can be any length.
                    VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                        StatsCard(summary: stats.summary)
                        ShortcutCard()
                        StatusLine()
                    }
                    .frame(width: 280)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear { stats.refresh() }
    }

    /// One line under the greeting: today's words and what they saved, or how to start.
    static func summary(_ s: StatsSummary, hotkey: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        let today = s.wordsByDay[calendar.startOfDay(for: now)] ?? 0
        guard today > 0 else { return "Hold \(hotkey), say something, let go." }
        let words = "\(today.formatted()) word\(today == 1 ? "" : "s") today"
        guard let wpm = s.wordsPerMinute, Double(wpm) >= StatsSummary.typingWPM * 1.5 else { return words + "." }
        let times = (Double(wpm) / StatsSummary.typingWPM * 10).rounded() / 10
        return words + ", about \(times.formatted())× faster than typing."
    }

    static func greeting(at date: Date = Date()) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        case 17..<22: "Good evening"
        default: "Burning the midnight oil"
        }
    }
}

/// Click to copy; hover for play, copy and delete.
private struct SessionRow: View {
    let item: AppState.Dictation
    @Environment(HistoryController.self) private var history
    @State private var hovering = false

    private var editing: Bool { history.editingID == item.id }

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            AppGlyph(bundleID: item.bundleID)
            VStack(alignment: .leading, spacing: 3) {
                if editing {
                    HistoryFixField(item: item, history: history)
                } else if item.isCommand {
                    CommandChip(text: item.text)
                } else {
                    Text(item.text)
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let app = item.app {
                    Text(app).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.inkTertiary)
                }
            }
            Spacer(minLength: Theme.Spacing.m)
            if !editing {
                HistoryRowTrailing(item: item, history: history, hovering: hovering)
                    .frame(minHeight: 20)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(hovering && !editing ? Theme.Palette.wash : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { if !editing { history.copy(item) } }
        .help(item.canCopy ? "Click to copy" : "")
        .accessibilityAddTraits(item.canCopy ? .isButton : [])
    }
}

/// A command that ran, shown as what it is rather than as dictated text.
private struct CommandChip: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: text.lowercased().hasPrefix("yappy") ? "sparkle" : "command")
                .font(.system(size: 10, weight: .semibold))
            Text(text).font(Theme.Typography.caption.weight(.medium)).lineLimit(2)
        }
        .foregroundStyle(Theme.Palette.accent)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(Theme.Palette.accentSoft))
    }
}

/// The target app's icon, or a quiet placeholder when it's unknown.
private struct AppGlyph: View {
    let bundleID: String?

    var body: some View {
        Group {
            if let icon = AppIcons.icon(bundleID: bundleID) {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Theme.Palette.row)
                    .overlay(Image(systemName: "app.dashed").font(.system(size: 10)).foregroundStyle(Theme.Palette.inkTertiary))
            }
        }
        .frame(width: 20, height: 20)
    }
}

private struct StatsCard: View {
    let summary: StatsSummary
    @Environment(Navigation.self) private var navigation

    var body: some View {
        BentoCard(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    Figure(value: summary.totalWords.formatted(.number.notation(.compactName)), unit: "total words")
                    Figure(value: summary.wordsPerMinute.map(String.init) ?? "–", unit: "wpm")
                    Figure(value: "\(summary.currentStreak)", unit: "day streak")
                }
                .padding(18)
                Rectangle().fill(Theme.Palette.hairline).frame(height: 1)
                Button { navigation.page = .insights } label: {
                    HStack {
                        Text("See insights")
                        Spacer()
                        Image(systemName: "arrow.right")
                    }
                    .font(Theme.Typography.caption.weight(.semibold))
                    .foregroundStyle(Theme.Palette.accent)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private struct Figure: View {
        let value: String
        let unit: String

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value).font(Theme.Typography.statSmall).contentTransition(.numericText())
                Text(unit).font(Theme.Typography.body).foregroundStyle(Theme.Palette.inkSecondary)
            }
        }
    }
}

/// The push-to-talk key, how to use it, and a way to change it, on one line.
private struct ShortcutCard: View {
    @Environment(PreferencesStore.self) private var store
    @Environment(Navigation.self) private var navigation

    var body: some View {
        BentoCard(padding: 14) {
            HStack(spacing: Theme.Spacing.s) {
                Keycap(label: store.prefs.hotkey.label)
                Text(store.prefs.hotkeyEnabled ? store.prefs.hotkeyGesture : "Off")
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Palette.inkSecondary)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 0)
                PillButton("Change") { navigation.openSettings(.general) }
            }
        }
    }
}

/// One quiet line under the cards: the model's state and Yappy's memory.
private struct StatusLine: View {
    @Environment(AppState.self) private var state
    @Environment(Navigation.self) private var navigation

    var body: some View {
        Button { navigation.openSettings(.localContext) } label: {
            HStack(spacing: Theme.Spacing.s) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(text).lineLimit(1).truncationMode(.tail)
            }
            .font(Theme.Typography.caption)
            .foregroundStyle(Theme.Palette.inkTertiary)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Model settings")
    }

    private var text: String {
        if case .running(let done, let total)? = state.download {
            return "Downloading the speech model · \(Int(Double(done) / Double(max(total, 1)) * 100))%"
        }
        switch state.model {
        case .loading(let what): return what
        case .ready: return state.memoryMB > 0 ? "Ready · \(state.memoryMB) MB" : "Ready"
        case .missing: return "Speech model not downloaded"
        case .failed: return "Model unavailable"
        }
    }

    private var color: Color {
        switch state.model {
        case .loading: Theme.Palette.warning
        case .ready: Theme.Palette.success
        case .missing: Theme.Palette.warning
        case .failed: Theme.Palette.live
        }
    }
}

struct Keycap: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 10)
            .frame(minWidth: 40, minHeight: 30)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.Palette.row))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.Palette.hairline))
            .overlay(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(.black.opacity(0.18))
                    .frame(height: 3)
                    .padding(.horizontal, 2)
                    .offset(y: 1)
                    .mask(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
    }
}
