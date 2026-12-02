import Foundation
import Observation

/// Everything the user configures. Decoding fills missing keys with defaults, so files written by
/// older versions keep loading as fields are added.
struct Preferences: Codable, Equatable, Sendable {
    enum HotkeyMode: String, Codable, CaseIterable, Identifiable, Sendable {
        /// Hold to talk, release to type.
        case hold
        /// Tap to start, tap again to type; holding still works as hold-to-talk.
        case toggle

        var id: String { rawValue }
        var label: String { self == .hold ? "Hold to talk" : "Tap to toggle" }
    }

    /// How hard vocabulary terms are pushed during decoding.
    enum BoostStrength: String, Codable, CaseIterable, Identifiable, Sendable {
        case gentle, normal, strong

        var id: String { rawValue }
        var label: String { rawValue.capitalized }
        var weight: Double {
            switch self {
            case .gentle: 1.5
            case .normal: 3
            case .strong: 5
            }
        }
    }

    enum AppTheme: String, Codable, CaseIterable, Identifiable, Sendable {
        case system, light, dark

        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    struct VocabularyTerm: Codable, Identifiable, Hashable, Sendable {
        var id = UUID()
        var text: String
        var isEnabled = true
    }

    var hasOnboarded = false
    var hotkey = HotkeyMonitor.Trigger.leftOption
    var hotkeyEnabled = true
    var hotkeyMode = HotkeyMode.hold
    /// Core Audio UID of the chosen input; nil follows the system default.
    var microphoneUID: String?
    var playSounds = true
    /// Silence other audio while listening, then restore it.
    var muteWhileDictating = false
    var theme = AppTheme.system
    /// Keep a dormant pill on screen while idle.
    var showPillAlways = false
    /// Stay in the Dock and ⌘-Tab even with no window open.
    var showInDock = false
    /// Give the assistant card the window title and selected text.
    var shareFocusContext = true
    /// Record counts (never text) for Insights.
    var keepStats = true
    var englishOnly = true
    /// A model bundle folder chosen in Settings; nil uses the built-in search order.
    var modelPath: String?
    var vocabulary: [VocabularyTerm] = []
    var boostStrength = BoostStrength.normal
    var commands: [CustomCommand] = []

    init() {}

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Preferences()
        hasOnboarded = try c.decodeIfPresent(Bool.self, forKey: .hasOnboarded) ?? d.hasOnboarded
        hotkey = (try? c.decodeIfPresent(HotkeyMonitor.Trigger.self, forKey: .hotkey)) ?? d.hotkey
        hotkeyEnabled = try c.decodeIfPresent(Bool.self, forKey: .hotkeyEnabled) ?? d.hotkeyEnabled
        hotkeyMode = (try? c.decodeIfPresent(HotkeyMode.self, forKey: .hotkeyMode)) ?? d.hotkeyMode
        microphoneUID = try c.decodeIfPresent(String.self, forKey: .microphoneUID)
        playSounds = try c.decodeIfPresent(Bool.self, forKey: .playSounds) ?? d.playSounds
        muteWhileDictating = try c.decodeIfPresent(Bool.self, forKey: .muteWhileDictating) ?? d.muteWhileDictating
        theme = (try? c.decodeIfPresent(AppTheme.self, forKey: .theme)) ?? d.theme
        showPillAlways = try c.decodeIfPresent(Bool.self, forKey: .showPillAlways) ?? d.showPillAlways
        showInDock = try c.decodeIfPresent(Bool.self, forKey: .showInDock) ?? d.showInDock
        shareFocusContext = try c.decodeIfPresent(Bool.self, forKey: .shareFocusContext) ?? d.shareFocusContext
        keepStats = try c.decodeIfPresent(Bool.self, forKey: .keepStats) ?? d.keepStats
        englishOnly = try c.decodeIfPresent(Bool.self, forKey: .englishOnly) ?? d.englishOnly
        modelPath = try c.decodeIfPresent(String.self, forKey: .modelPath)
        vocabulary = try c.decodeIfPresent([VocabularyTerm].self, forKey: .vocabulary) ?? d.vocabulary
        boostStrength = (try? c.decodeIfPresent(BoostStrength.self, forKey: .boostStrength)) ?? d.boostStrength
        commands = try c.decodeIfPresent([CustomCommand].self, forKey: .commands) ?? d.commands
    }

    /// "Hold Left ⌥ to talk" / "Tap Left ⌥ to talk".
    var hotkeyInstruction: String {
        "\(hotkeyMode == .hold ? "Hold" : "Tap") \(hotkey.label) to talk"
    }

    /// What the speech engine boosts: enabled vocabulary plus enabled command phrases.
    func keyterms(for profile: DecodingProfile?) -> [String: Double] {
        Keyterms.merged(profile: profile,
                        vocabulary: vocabulary.filter(\.isEnabled).map(\.text),
                        commandPhrases: commands.filter { $0.isEnabled && $0.action.isComplete }.map(\.phrase),
                        vocabularyWeight: boostStrength.weight)
    }
}

/// Loads and saves `Preferences` as JSON in Application Support; edits save shortly after they happen.
@MainActor @Observable
final class PreferencesStore {
    var prefs: Preferences {
        didSet { if prefs != oldValue { scheduleSave() } }
    }

    @ObservationIgnored let url: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private(set) var lastError: String?

    static var defaultURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appending(path: "Yappy/preferences.json")
    }

    init(url: URL = PreferencesStore.defaultURL) {
        self.url = url
        prefs = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Preferences.self, from: $0) } ?? Preferences()
    }

    /// Writes now (called on quit so a pending edit isn't lost).
    func save() {
        saveTask?.cancel()
        saveTask = nil
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(prefs).write(to: url, options: .atomic)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }
}
