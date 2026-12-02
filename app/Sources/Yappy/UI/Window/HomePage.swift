import AppKit
import SwiftUI

/// A greeting, this session's dictations, and the numbers at a glance.
struct HomePage: View {
    @Environment(AppState.self) private var state
    @Environment(PreferencesStore.self) private var store
    @Environment(StatsStore.self) private var stats

    var body: some View {
        PageScaffold(Self.greeting(), subtitle: "\(store.prefs.hotkeyInstruction) in any app. Everything runs on this Mac.") {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    MetricEyebrow("This session")
                    if state.history.isEmpty {
                        BentoCard {
                            EmptyState(symbol: "waveform", title: "Nothing yet",
                                       message: "\(store.prefs.hotkeyInstruction), speak, and let go. Your dictations show up here with how long they took.")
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

                VStack(spacing: Theme.Spacing.l) {
                    AtAGlanceCard(summary: stats.summary)
                    ShortcutCard()
                }
                .frame(width: 260)
                .padding(.top, 22)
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
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.l) {
            Text(item.at.formatted(date: .omitted, time: .shortened))
                .font(Theme.Typography.metric)
                .foregroundStyle(Theme.Palette.inkSecondary)
                .frame(width: 58, alignment: .leading)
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
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.text, forType: .string)
                copied = true
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.borderless)
            .opacity(hovering || copied ? 1 : 0)
            .help("Copy")
            Text("\(item.commitMs) ms")
                .font(Theme.Typography.metric)
                .foregroundStyle(Theme.Palette.inkSecondary)
                .help("Key released → text in the app")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(hovering ? Theme.Palette.wash : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0; if !$0 { copied = false } }
    }
}

private struct AtAGlanceCard: View {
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

/// The push-to-talk key as a keycap, with a way to change it.
private struct ShortcutCard: View {
    @Environment(PreferencesStore.self) private var store
    @Environment(Navigation.self) private var navigation

    var body: some View {
        BentoCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                MetricEyebrow("Push to talk")
                HStack(spacing: Theme.Spacing.m) {
                    Keycap(label: store.prefs.hotkey.label)
                    Text(store.prefs.hotkeyMode == .hold ? "Hold, speak,\nlet go." : "Tap to start,\ntap to finish.")
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Palette.inkSecondary)
                }
                PillButton("Change") { navigation.openSettings(.general) }
            }
        }
    }
}

struct Keycap: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 15, weight: .medium))
            .padding(.horizontal, 14)
            .frame(minWidth: 52, minHeight: 44)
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
