import AppKit
import SwiftUI

/// Usage, speed and habits, counted on this Mac from `stats.json`.
struct InsightsPage: View {
    @Environment(StatsStore.self) private var stats

    var body: some View {
        let summary = stats.summary
        PageScaffold("Insights", subtitle: "Counted on this Mac. Yappy keeps numbers, never what you said.") {
            Label("On-device", systemImage: "lock.fill")
                .font(Theme.Typography.caption.weight(.semibold))
                .foregroundStyle(Theme.Palette.inkSecondary)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().fill(Theme.Palette.card))
                .overlay(Capsule().strokeBorder(Theme.Palette.hairline))
        } content: {
            VStack(spacing: Theme.Spacing.l) {
                HStack(spacing: Theme.Spacing.l) {
                    SpeedCard(summary: summary)
                    LatencyCard(summary: summary)
                    TotalWordsCard(summary: summary)
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Theme.Spacing.l) {
                    AppUsageCard(apps: summary.apps)
                    StreakCard(summary: summary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { stats.refresh() }
    }
}

/// The big number and its eyebrow, shared by the top row.
private struct Headline: View {
    let value: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(Theme.Typography.stat).contentTransition(.numericText())
            MetricEyebrow(label)
        }
    }
}

private struct SpeedCard: View {
    let summary: StatsSummary

    var body: some View {
        BentoCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                Headline(value: summary.wordsPerMinute.map(String.init) ?? "–", label: "Words per minute")
                ArcGauge(fraction: Double(summary.wordsPerMinute ?? 0) / 200) {
                    VStack(spacing: 0) {
                        if let times = summary.timesFasterThanTyping {
                            Text("\(times.formatted(.number.precision(.fractionLength(1))))×").font(Theme.Typography.statSmall)
                            Text("faster than typing").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.inkSecondary)
                        } else {
                            Text("Keep talking").font(Theme.Typography.title)
                            Text("needs 10 s of speech").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.inkSecondary)
                        }
                    }
                }
                .frame(maxWidth: 190)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct LatencyCard: View {
    let summary: StatsSummary

    var body: some View {
        BentoCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                Headline(value: summary.averageCommitMs.map { "\($0) ms" } ?? "–", label: "Release → text")
                Rectangle().fill(Theme.Palette.hairline).frame(height: 1)
                Fact(symbol: "command", text: "\(summary.commandsRun.formatted()) commands run")
                Fact(symbol: "waveform", text: "\(summary.dictations.formatted()) dictations")
                Fact(symbol: "lock.fill", text: "100% On-Device", accent: true)
            }
        }
    }

    private struct Fact: View {
        let symbol: String
        let text: String
        var accent = false

        var body: some View {
            HStack(spacing: Theme.Spacing.s) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(accent ? Theme.Palette.accent : Theme.Palette.inkSecondary)
                    .frame(width: 16)
                Text(text)
                    .font(Theme.Typography.body.weight(accent ? .semibold : .regular))
                    .monospacedDigit()
            }
        }
    }
}

private struct TotalWordsCard: View {
    let summary: StatsSummary

    var body: some View {
        let next = summary.nextMilestone
        BentoCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                Headline(value: summary.totalWords.formatted(), label: "Total words dictated")
                Rectangle().fill(Theme.Palette.hairline).frame(height: 1)
                Text(summary.milestoneCaption)
                    .font(Theme.Typography.body)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 6) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.Palette.row)
                            Capsule().fill(Theme.Palette.accent).frame(width: max(6, geo.size.width * next.progress))
                        }
                    }
                    .frame(height: 6)
                    Text("\((next.target - summary.totalWords).formatted()) words to \(next.target.formatted())")
                        .font(Theme.Typography.metric)
                        .foregroundStyle(Theme.Palette.inkSecondary)
                }
            }
        }
    }
}

private struct AppUsageCard: View {
    let apps: [StatsSummary.AppUsage]
    static let shown = 6

    var body: some View {
        let rows = Self.rows(apps)
        let total = max(1, apps.reduce(0) { $0 + $1.words })
        let peak = max(1, rows.map(\.words).max() ?? 1)
        BentoCard {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Desktop usage").font(Theme.Typography.cardTitle)
                    Spacer()
                    MetricEyebrow("Apps used | \(apps.count)")
                }
                if rows.isEmpty {
                    Text("Dictate into a few apps to see where your words go.")
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Palette.inkSecondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    VStack(spacing: 14) {
                        ForEach(rows) { app in
                            HorizontalBarRow(icon: AppIcons.icon(bundleID: app.bundleID), label: app.name,
                                             fraction: Double(app.words) / Double(peak),
                                             share: "\(Int((Double(app.words) / Double(total) * 100).rounded()))%",
                                             detail: "\(app.words.formatted()) words")
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// The top apps, the rest folded into "Other".
    static func rows(_ apps: [StatsSummary.AppUsage]) -> [StatsSummary.AppUsage] {
        guard apps.count > shown else { return apps }
        let rest = apps.dropFirst(shown - 1).reduce(0) { $0 + $1.words }
        return Array(apps.prefix(shown - 1)) + [StatsSummary.AppUsage(name: "Other", bundleID: nil, words: rest)]
    }
}

private struct StreakCard: View {
    let summary: StatsSummary
    static let cell: CGFloat = 13
    static let spacing: CGFloat = 4

    var body: some View {
        BentoCard {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(summary.currentStreak) day streak").font(Theme.Typography.cardTitle)
                    Spacer()
                    MetricEyebrow("Longest | \(summary.longestStreak) \(summary.longestStreak == 1 ? "day" : "days")")
                }
                GeometryReader { geo in
                    StreakHeatmap(activity: activity, streak: summary.streakDays,
                                  weeks: max(8, Int((geo.size.width - 30) / (Self.cell + Self.spacing))),
                                  cell: Self.cell, spacing: Self.spacing)
                }
                .frame(height: 14 + 7 * Self.cell + 7 * Self.spacing)
                HStack(spacing: 6) {
                    Text("Less")
                    ForEach(1..<5) { level in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Theme.Palette.accent.opacity(StreakHeatmap.opacities[level]))
                            .frame(width: 11, height: 11)
                    }
                    Text("More")
                    Spacer()
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(Theme.Palette.coral, lineWidth: 1)
                        .frame(width: 11, height: 11)
                    Text("Current streak")
                }
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.Palette.inkSecondary)
            }
        }
    }

    /// Words per day, with command-only days still showing as active.
    private var activity: [Date: Int] {
        var days = summary.wordsByDay
        for day in summary.activeDays where (days[day] ?? 0) == 0 { days[day] = 1 }
        return days
    }
}

/// App icons by bundle id, looked up once.
@MainActor
enum AppIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let icon = cache[bundleID] { return icon }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
        cache[bundleID] = icon
        return icon
    }
}
