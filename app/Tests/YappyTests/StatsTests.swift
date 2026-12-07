import AppKit
import Foundation
import Testing
@testable import Yappy

@Suite("Insights")
struct StatsTests {
    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    let now = ISO8601DateFormatter().date(from: "2026-11-20T15:00:00Z")!

    func record(daysAgo: Int, words: Int = 10, seconds: Double = 5, ms: Int = 100, app: String? = "Notes",
                command: Bool = false) -> DictationRecord {
        DictationRecord(at: calendar.date(byAdding: .day, value: -daysAgo, to: now)!, words: words, audioSeconds: seconds,
                        commitMs: ms, app: app, bundleID: app.map { "com.example.\($0)" }, isCommand: command)
    }

    @Test func emptyHasNoRates() {
        let summary = StatsSummary([], calendar: calendar, now: now)
        #expect(summary.totalWords == 0)
        #expect(summary.wordsPerMinute == nil)
        #expect(summary.medianCommitMs == nil)
        #expect(summary.currentStreak == 0)
        #expect(summary.nextMilestone.target == 1_000)
    }

    @Test func wordsPerMinuteNeedsEnoughAudio() {
        #expect(StatsSummary([record(daysAgo: 0, words: 20, seconds: 9)], calendar: calendar, now: now).wordsPerMinute == nil)
        let summary = StatsSummary([record(daysAgo: 0, words: 20, seconds: 6), record(daysAgo: 0, words: 30, seconds: 9)],
                                   calendar: calendar, now: now)
        #expect(summary.wordsPerMinute == 200)  // 50 words in 15 s
        #expect(summary.timesFasterThanTyping == 5)
    }

    @Test func countsCommandsAndLatency() {
        let summary = StatsSummary([record(daysAgo: 0, ms: 100), record(daysAgo: 0, words: 0, ms: 50, command: true)],
                                   calendar: calendar, now: now)
        #expect(summary.dictations == 2)
        #expect(summary.commandsRun == 1)
        #expect(summary.medianCommitMs == 75)
    }

    @Test func latencyIsTheMedian() {
        let summary = StatsSummary([100, 120, 110, 5_000].map { record(daysAgo: 0, ms: $0) }, calendar: calendar, now: now)
        #expect(summary.medianCommitMs == 115)  // the mean would be 1,333
    }

    @Test func countsAgreeWithTheirNouns() {
        #expect(1.counted("word") == "1 word")
        #expect(0.counted("word") == "0 words")
        #expect(1_204.counted("word") == "1,204 words")
        #expect(2.counted("day") == "2 days")
        #expect(1.counted("dictation") == "1 dictation")
        let onePage = StatsSummary([record(daysAgo: 0, words: 300)], calendar: calendar, now: now)
        #expect(onePage.milestoneCaption == "You've filled about 1 page.")
    }

    @Test func appsSortedByWords() {
        let summary = StatsSummary([record(daysAgo: 0, words: 5, app: "Mail"), record(daysAgo: 1, words: 40, app: "Slack"),
                                    record(daysAgo: 2, words: 10, app: "Mail"), record(daysAgo: 0, words: 3, app: nil)],
                                   calendar: calendar, now: now)
        #expect(summary.apps.map(\.name) == ["Slack", "Mail", "Unknown"])
        #expect(summary.apps.map(\.words) == [40, 15, 3])
        #expect(summary.apps.first?.bundleID == "com.example.Slack")
    }

    @Test func streakMayEndYesterday() {
        let summary = StatsSummary([1, 2, 3, 5, 6, 7, 8, 9].map { record(daysAgo: $0) }, calendar: calendar, now: now)
        #expect(summary.currentStreak == 3)
        #expect(summary.longestStreak == 5)
        #expect(summary.activeDays.count == 8)
    }

    @Test func streakBrokenByAGap() {
        let summary = StatsSummary([record(daysAgo: 2), record(daysAgo: 3)], calendar: calendar, now: now)
        #expect(summary.currentStreak == 0)
        #expect(summary.longestStreak == 2)
    }

    @Test func wordsGroupedByDay() {
        let summary = StatsSummary([record(daysAgo: 0, words: 4), record(daysAgo: 0, words: 6), record(daysAgo: 1, words: 1)],
                                   calendar: calendar, now: now)
        #expect(summary.wordsByDay[calendar.startOfDay(for: now)] == 10)
        #expect(summary.currentStreak == 2)
    }

    @Test func milestones() {
        func summary(_ words: Int) -> StatsSummary {
            StatsSummary([record(daysAgo: 0, words: words)], calendar: calendar, now: now)
        }
        #expect(summary(500).nextMilestone.target == 1_000)
        #expect(summary(500).nextMilestone.progress == 0.5)
        #expect(summary(7_500).nextMilestone.target == 10_000)
        #expect(summary(7_500).nextMilestone.progress == 0.5)
        #expect(summary(1_500_000).nextMilestone.target == 2_000_000)
        #expect(summary(1_500_000).nextMilestone.progress == 0.5)
        #expect(summary(2_000).milestoneCaption == "You've filled about 8 pages.")
    }

    @Test @MainActor func storeRoundTripsAndClears() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "yappy-stats-\(UUID().uuidString)/stats.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = StatsStore(url: url)
        #expect(store.records.isEmpty)
        store.add(record(daysAgo: 0, words: 12))
        store.add(record(daysAgo: 1, words: 8, command: true))
        store.save()
        #expect(store.summary.totalWords == 20)

        let reloaded = StatsStore(url: url)
        #expect(reloaded.records == store.records)
        #expect(reloaded.summary.commandsRun == 1)

        reloaded.clear()
        #expect(reloaded.summary.totalWords == 0)
        #expect(StatsStore(url: url).records.isEmpty)
    }

    @Test func preferencesDefaultNewFields() throws {
        let prefs = try JSONDecoder().decode(Preferences.self, from: Data(#"{"hasOnboarded": true, "theme": "neon"}"#.utf8))
        #expect(prefs.hasOnboarded)
        #expect(prefs.theme == .system)
        #expect(!prefs.muteWhileDictating && !prefs.showPillAlways && !prefs.showInDock)
        #expect(prefs.shareFocusContext && prefs.keepStats)
        #expect(prefs.sidebarCollapsed)
        let expanded = try JSONDecoder().decode(Preferences.self, from: Data(#"{"sidebarCollapsed": false}"#.utf8))
        #expect(!expanded.sidebarCollapsed)
    }
}

@Suite("Brand")
@MainActor
struct BrandTests {
    @Test func exportsAFullIconset() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yappy-icon-\(UUID().uuidString)/AppIcon.iconset")
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        try AppIcon.exportIconset(to: folder)
        #expect(AppIcon.iconsetEntries.count == 10)
        for entry in AppIcon.iconsetEntries {
            let data = try Data(contentsOf: folder.appending(path: entry.name))
            let rep = try #require(NSBitmapImageRep(data: data))
            #expect(rep.pixelsWide == entry.pixels && rep.pixelsHigh == entry.pixels, "\(entry.name)")
        }
    }

    @Test func iconCornersAreClearAndCentreIsDrawn() throws {
        let rep = try #require(AppIcon.png(pixels: 256).flatMap(NSBitmapImageRep.init(data:)))
        #expect((rep.colorAt(x: 2, y: 2)?.alphaComponent ?? 1) < 0.05)
        #expect((rep.colorAt(x: 128, y: 128)?.alphaComponent ?? 0) > 0.95)
    }

    @Test func menuBarIconIsATemplate() {
        let image = AppIcon.menuBarTemplate
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 18, height: 18))
    }

    @Test func barsMatchTheCanonicalSVG() {
        #expect(YWaveShape.bars == [
            CGRect(x: 11, y: 26, width: 10, height: 20),
            CGRect(x: 27.25, y: 18, width: 11.5, height: 38),
            CGRect(x: 43.75, y: 44, width: 12.5, height: 41),
            CGRect(x: 61.25, y: 18, width: 11.5, height: 38),
            CGRect(x: 79, y: 26, width: 10, height: 20),
        ])
        let drawn = YWaveShape().path(in: CGRect(x: 0, y: 0, width: 100, height: 100)).boundingRect
        #expect(drawn == CGRect(x: 11, y: 18, width: 78, height: 67))
        #expect(drawn == YWaveShape.restingBounds)
    }

    @Test func scaledBarsKeepTheYAndStayInTheBox() {
        let box = CGRect(x: 0, y: 0, width: 100, height: 100)
        for scale in [0.0, 0.4, 1, 1.6, 5] as [CGFloat] {
            for i in YWaveShape.bars.indices {
                let bar = YWaveShape.bar(i, scale: scale)
                #expect(box.contains(bar), "bar \(i) at \(scale)")
                #expect(bar.height >= bar.width, "a bar never shrinks past a dot")
                #expect(bar.minX == YWaveShape.bars[i].minX && bar.width == YWaveShape.bars[i].width)
            }
            // The stem stays planted; the arms always reach down past its top, so it reads as a Y.
            let stem = YWaveShape.bar(2, scale: scale)
            #expect(stem.maxY == 85)
            #expect(YWaveShape.bar(1, scale: max(scale, 0.6)).maxY > YWaveShape.bar(2, scale: 1).minY)
        }
    }

    @Test func railBreathMovesOuterBarsMost() {
        let breath = BrandMark.breath(at: .now)
        #expect(breath.count == 5 && breath[2] == 1)
        #expect(breath[0] == breath[4] && breath[1] == breath[3])
        #expect((0.62...1.38).contains(breath[0]) && (0.9...1.1).contains(breath[1]))
    }
}

@MainActor
@Suite("Home wording")
struct HomeWordingTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func rowTimesAreRelativeThenClock() {
        #expect(HistoryRowTrailing.when(now.addingTimeInterval(-20), now: now) == "Just now")
        #expect(HistoryRowTrailing.when(now.addingTimeInterval(-4 * 60), now: now) == "4 min ago")
        let earlier = now.addingTimeInterval(-3 * 3600)
        if Calendar.current.isDate(earlier, inSameDayAs: now) {
            #expect(HistoryRowTrailing.when(earlier, now: now) == earlier.formatted(date: .omitted, time: .shortened))
        }
    }

    @Test func summaryNamesTodaysWordsOrHowToStart() {
        var s = StatsSummary()
        #expect(HomePage.summary(s, hotkey: "Left ⌥", now: now) == "Hold Left ⌥, say something, let go.")
        s.wordsByDay[Calendar.current.startOfDay(for: now)] = 1_204
        #expect(HomePage.summary(s, hotkey: "Left ⌥", now: now) == "1,204 words today.")
        s.wordsPerMinute = 120
        #expect(HomePage.summary(s, hotkey: "Left ⌥", now: now) == "1,204 words today, about 3× faster than typing.")
    }
}
