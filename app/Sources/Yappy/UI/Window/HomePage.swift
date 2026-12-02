import AppKit
import SwiftUI

/// A greeting, this session's dictations, and the numbers that matter.
struct HomePage: View {
    @Environment(AppState.self) private var state
    @Environment(PreferencesStore.self) private var store
    @Environment(StatsStore.self) private var stats

    var body: some View {
        PageScaffold(Self.greeting()) {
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

    static func greeting(at date: Date = Date()) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        case 17..<22: "Good evening"
        default: "Burning the midnight oil"
        }
    }
}

private struct SessionRow: View {
    let item: AppState.Dictation
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            Text(item.at.formatted(date: .omitted, time: .shortened))
                .font(Theme.Typography.metric)
                .foregroundStyle(Theme.Palette.inkSecondary)
                .frame(width: 58, alignment: .leading)
                .padding(.top, 2)
            AppGlyph(bundleID: item.bundleID)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.text)
                    .font(Theme.Typography.body)
                    .foregroundStyle(item.isCommand ? Theme.Palette.inkSecondary : Theme.Palette.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let app = item.app {
                    Text(app).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.inkTertiary)
                }
            }
            Spacer(minLength: Theme.Spacing.m)
            ZStack(alignment: .trailing) {
                Text("\(item.commitMs) ms")
                    .font(Theme.Typography.metric)
                    .foregroundStyle(Theme.Palette.inkSecondary)
                    .help("Key released → text in the app")
                    .opacity(hovering && canCopy ? 0 : 1)
                if canCopy {
                    Button(action: copy) {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(Theme.Typography.caption.weight(.semibold))
                            .contentTransition(.symbolEffect(.replace))
                            .foregroundStyle(copied ? Theme.Palette.accent : Theme.Palette.ink)
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .background(Capsule().fill(Theme.Palette.row))
                            .overlay(Capsule().strokeBorder(Theme.Palette.hairline))
                    }
                    .buttonStyle(.plain)
                    .opacity(hovering ? 1 : 0)
                    .scaleEffect(hovering ? 1 : 0.92)
                    .help("Copy this dictation")
                }
            }
            .animation(Theme.Motion.fade, value: hovering)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(hovering ? Theme.Palette.wash : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0; if !$0 { copied = false } }
    }

    /// Commands that typed nothing ("↳ press enter") have nothing worth copying.
    private var canCopy: Bool { !item.isCommand || item.words > 0 }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.text, forType: .string)
        copied = true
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
        switch state.model {
        case .loading(let what): what
        case .ready: state.memoryMB > 0 ? "Ready · \(state.memoryMB) MB" : "Ready"
        case .failed: "Model unavailable"
        }
    }

    private var color: Color {
        switch state.model {
        case .loading: Theme.Palette.warning
        case .ready: Theme.Palette.success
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
