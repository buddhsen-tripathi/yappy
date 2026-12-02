import AppKit
import SwiftUI

/// This session at a glance, and everything dictated so far (kept in memory only).
struct HomePage: View {
    @Environment(AppState.self) private var state
    @Environment(PreferencesStore.self) private var store

    var body: some View {
        PageScaffold("Home", subtitle: "\(store.prefs.hotkeyInstruction). Everything runs on this Mac; nothing leaves it.") {
            StatsRow(history: state.history)
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                SectionTitle(text: "This session")
                if state.history.isEmpty {
                    Card {
                        EmptyState(symbol: "waveform", title: "Nothing yet",
                                   message: "\(store.prefs.hotkeyInstruction) in any app. What you say shows up here, with how long it took.")
                    }
                } else {
                    Card(padding: 0) {
                        VStack(spacing: 0) {
                            ForEach(state.history) { item in
                                HistoryRow(item: item)
                                if item.id != state.history.last?.id { Divider().padding(.leading, Theme.Spacing.l) }
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct StatsRow: View {
    let history: [AppState.Dictation]

    var body: some View {
        let words = history.reduce(0) { $0 + $1.words }
        let commands = history.filter(\.isCommand).count
        let latency = history.isEmpty ? nil : history.map(\.commitMs).reduce(0, +) / history.count
        HStack(spacing: Theme.Spacing.m) {
            StatTile(value: "\(words)", label: "Words dictated", symbol: "text.word.spacing")
            StatTile(value: "\(history.count)", label: "Dictations", symbol: "waveform")
            StatTile(value: "\(commands)", label: "Commands", symbol: "command")
            StatTile(value: latency.map { "\($0) ms" } ?? "–", label: "Avg. release → text", symbol: "bolt")
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct StatTile: View {
    let value: String
    let label: String
    let symbol: String

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.Palette.brand)
                Text(value)
                    .font(Theme.Typography.stat)
                    .contentTransition(.numericText())
                    .animation(Theme.Motion.pop, value: value)
                Text(label).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.inkSecondary)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

private struct HistoryRow: View {
    let item: AppState.Dictation
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
            Image(systemName: item.isCommand ? "command" : "text.cursor")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(item.isCommand ? AnyShapeStyle(Theme.Palette.brand) : AnyShapeStyle(Theme.Palette.inkSecondary))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(item.text)
                    .font(Theme.Typography.body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text([item.at.formatted(date: .omitted, time: .shortened), item.app].compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Palette.inkSecondary)
            }
            Spacer(minLength: Theme.Spacing.m)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.text, forType: .string)
                copied = true
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.borderless)
            .opacity(hovering || copied ? 1 : 0)
            .help("Copy")
            Text("\(item.commitMs) ms")
                .font(Theme.Typography.metric)
                .foregroundStyle(Theme.Palette.inkSecondary)
                .help("Release to text in the app")
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.m)
        .contentShape(Rectangle())
        .onHover { hovering = $0; if !$0 { copied = false } }
    }
}
