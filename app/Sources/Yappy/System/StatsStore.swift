import Foundation
import Observation

/// One dictation, as counts only: what was said is never stored.
struct DictationRecord: Codable, Equatable, Sendable {
    var at: Date
    var words: Int
    var audioSeconds: Double
    var commitMs: Int
    var app: String?
    var bundleID: String?
    var isCommand: Bool
}

/// Everything Insights shows, computed from the records.
struct StatsSummary: Equatable, Sendable {
    struct AppUsage: Equatable, Sendable, Identifiable {
        var id: String { name }
        let name: String
        let bundleID: String?
        let words: Int
    }

    var totalWords = 0
    var dictations = 0
    var commandsRun = 0
    /// Dictated words per minute of speech; nil until there's enough audio to say.
    var wordsPerMinute: Int?
    /// Typical release → text time (p50), so one slow outlier doesn't move it.
    var medianCommitMs: Int?
    /// Apps by words dictated into them, most first.
    var apps: [AppUsage] = []
    /// Words per day, keyed by start of day.
    var wordsByDay: [Date: Int] = [:]
    var activeDays: Set<Date> = []
    /// Days of the current streak (ending today, or yesterday if nothing yet today).
    var streakDays: Set<Date> = []
    var longestStreak = 0
    var currentStreak: Int { streakDays.count }

    static let minimumSecondsForWPM = 10.0
    /// Average typing speed, for the "faster than typing" comparison.
    static let typingWPM = 40.0

    init() {}

    init(_ records: [DictationRecord], calendar: Calendar = .current, now: Date = Date()) {
        dictations = records.count
        commandsRun = records.filter(\.isCommand).count
        totalWords = records.reduce(0) { $0 + $1.words }

        let spoken = records.filter { $0.words > 0 && $0.audioSeconds > 0 }
        let seconds = spoken.reduce(0) { $0 + $1.audioSeconds }
        if seconds >= Self.minimumSecondsForWPM {
            wordsPerMinute = Int((Double(spoken.reduce(0) { $0 + $1.words }) / (seconds / 60)).rounded())
        }
        if !records.isEmpty {
            medianCommitMs = Int(PauseDetector.percentile(records.map { Double($0.commitMs) }.sorted(), 50).rounded())
        }

        var byApp: [String: (bundleID: String?, words: Int)] = [:]
        for record in records where record.words > 0 {
            let name = record.app ?? "Unknown"
            byApp[name, default: (record.bundleID, 0)].words += record.words
        }
        apps = byApp.map { AppUsage(name: $0.key, bundleID: $0.value.bundleID, words: $0.value.words) }
            .sorted { $0.words != $1.words ? $0.words > $1.words : $0.name < $1.name }

        for record in records {
            let day = calendar.startOfDay(for: record.at)
            wordsByDay[day, default: 0] += record.words
            activeDays.insert(day)
        }

        // Longest run of consecutive active days.
        var run = 0, previous: Date?
        for day in activeDays.sorted() {
            if let previous, calendar.date(byAdding: .day, value: 1, to: previous) == day { run += 1 } else { run = 1 }
            longestStreak = max(longestStreak, run)
            previous = day
        }

        // The current streak may end yesterday: today isn't over yet.
        var cursor = calendar.startOfDay(for: now)
        if !activeDays.contains(cursor), let yesterday = calendar.date(byAdding: .day, value: -1, to: cursor) {
            cursor = yesterday
        }
        while activeDays.contains(cursor) {
            streakDays.insert(cursor)
            guard let previousDay = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previousDay
        }
    }

    /// How many times faster than typing, e.g. 3.4.
    var timesFasterThanTyping: Double? {
        wordsPerMinute.map { Double($0) / Self.typingWPM }
    }

    // MARK: Milestones

    static let milestones = [1_000, 5_000, 10_000, 25_000, 50_000, 100_000, 250_000, 500_000, 1_000_000]

    /// The next round number to reach, and progress toward it from the previous one.
    var nextMilestone: (target: Int, progress: Double) {
        let target = Self.milestones.first { $0 > totalWords } ?? (totalWords / 1_000_000 + 1) * 1_000_000
        let floor = target > Self.milestones.last! ? target - 1_000_000 : Self.milestones.last { $0 <= totalWords } ?? 0
        return (target, Double(totalWords - floor) / Double(target - floor))
    }

    /// Words dictated, in human terms (a page is ~250 words, a novel ~90,000).
    var milestoneCaption: String {
        switch totalWords {
        case 0: "Your first words are one key away."
        case ..<250: "Your first page is on its way."
        case ..<7_500: "You've filled about \((totalWords / 250).counted("page"))."
        case ..<45_000: "That's a short story's worth of words."
        case ..<90_000: "That's most of a novel."
        default:
            "That's \((Double(totalWords) / 90_000).formatted(.number.precision(.fractionLength(1)))) novels' worth of words."
        }
    }
}

extension Int {
    /// "1 word", "1,204 words".
    func counted(_ singular: String, _ plural: String? = nil) -> String {
        "\(formatted()) \(self == 1 ? singular : plural ?? singular + "s")"
    }
}

/// Dictation counts for Insights, saved as JSON in Application Support. No text is ever stored.
@MainActor @Observable
final class StatsStore {
    private(set) var records: [DictationRecord]
    private(set) var summary: StatsSummary

    @ObservationIgnored let url: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    static let limit = 100_000

    static var defaultURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appending(path: "Yappy/stats.json")
    }

    init(url: URL = StatsStore.defaultURL) {
        self.url = url
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let loaded = (try? Data(contentsOf: url)).flatMap { try? decoder.decode([DictationRecord].self, from: $0) } ?? []
        records = loaded
        summary = StatsSummary(loaded)
    }

    func add(_ record: DictationRecord) {
        records.append(record)
        if records.count > Self.limit { records.removeFirst(records.count - Self.limit) }
        summary = StatsSummary(records)
        scheduleSave()
    }

    func clear() {
        records = []
        summary = StatsSummary()
        save()
    }

    /// Recomputes day-relative numbers (the streak) when the date changes under an open window.
    func refresh() {
        summary = StatsSummary(records)
    }

    func save() {
        saveTask?.cancel()
        saveTask = nil
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(records).write(to: url, options: .atomic)
        } catch {
            // Stats are a nicety: a failed write must never get in the way of dictation.
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }
}
