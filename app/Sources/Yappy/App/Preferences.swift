import Foundation
import Observation

/// Everything the user configures. Decoding fills missing keys with defaults, so files written by
/// older versions keep loading as fields are added.
struct Preferences: Codable, Equatable, Sendable {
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
        /// Added by Yappy from a correction, not typed in by hand.
        var isLearned = false

        init(id: UUID = UUID(), text: String, isEnabled: Bool = true, isLearned: Bool = false) {
            (self.id, self.text, self.isEnabled, self.isLearned) = (id, text, isEnabled, isLearned)
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            text = try c.decode(String.self, forKey: .text)
            isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
            isLearned = try c.decodeIfPresent(Bool.self, forKey: .isLearned) ?? false
        }
    }

    var hasOnboarded = false
    var hotkey = HotkeyMonitor.Trigger.leftOption
    var hotkeyEnabled = true
    /// Hold always talks; with this on, a quick tap also starts hands-free listening until the next
    /// tap (Esc cancels). Off, quick taps are ignored as accidents.
    var tapForHandsFree = true
    /// Core Audio UID of the chosen input; nil follows the system default.
    var microphoneUID: String?
    var playSounds = true
    /// Silence other audio while listening, then restore it.
    var muteWhileDictating = false
    var theme = AppTheme.system
    /// Keep a dormant pill on screen while idle.
    var showPillAlways = true
    /// On a MacBook's built-in screen, show Yappy in the camera notch instead of the floating pill.
    var useNotch = true
    /// Where the user dragged the pill, relative to the screen; nil is bottom centre.
    var pillPosition: PillPosition?
    /// Stay in the Dock and ⌘-Tab even with no window open.
    var showInDock = false
    /// The window's navigation rail shows icons only (true) or icons with labels.
    var sidebarCollapsed = true
    /// Let "Yappy, …" requests see the window title and selected text.
    var shareFocusContext = true
    /// Record counts (never text) for Insights.
    var keepStats = true
    /// Keep the audio of recent dictations on this Mac, to replay them and learn from corrections.
    var keepClips = true
    /// Keep every recording rather than the last `ClipStore.limit`: your own dictations, for training Yappy.
    var keepAllClips = false
    /// "Yappy, search …" answers in the notch from search.heyyappy.com. Off (the default), it opens the browser.
    var searchInNotch = false
    /// Once a day, ask heyyappy.com whether there's a newer version. Never installs anything.
    var checkForUpdates = true
    /// Learn a term when a dictation is corrected right after it lands.
    var learnFromEdits = true
    /// Languages the user speaks besides English (`SpokenLanguage` codes). English is always on.
    var languages: [String] = []
    /// A model bundle folder chosen in Settings; nil uses the built-in search order.
    var modelPath: String?
    var vocabulary: [VocabularyTerm] = []
    var boostStrength = BoostStrength.normal
    var diveEnabled = false
    var commands: [CustomCommand] = []

    init() {}

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Preferences()
        hasOnboarded = try c.decodeIfPresent(Bool.self, forKey: .hasOnboarded) ?? d.hasOnboarded
        hotkey = (try? c.decodeIfPresent(HotkeyMonitor.Trigger.self, forKey: .hotkey)) ?? d.hotkey
        hotkeyEnabled = try c.decodeIfPresent(Bool.self, forKey: .hotkeyEnabled) ?? d.hotkeyEnabled
        tapForHandsFree = try c.decodeIfPresent(Bool.self, forKey: .tapForHandsFree) ?? d.tapForHandsFree
        microphoneUID = try c.decodeIfPresent(String.self, forKey: .microphoneUID)
        playSounds = try c.decodeIfPresent(Bool.self, forKey: .playSounds) ?? d.playSounds
        muteWhileDictating = try c.decodeIfPresent(Bool.self, forKey: .muteWhileDictating) ?? d.muteWhileDictating
        theme = (try? c.decodeIfPresent(AppTheme.self, forKey: .theme)) ?? d.theme
        showPillAlways = try c.decodeIfPresent(Bool.self, forKey: .showPillAlways) ?? d.showPillAlways
        useNotch = try c.decodeIfPresent(Bool.self, forKey: .useNotch) ?? d.useNotch
        pillPosition = try? c.decodeIfPresent(PillPosition.self, forKey: .pillPosition)
        showInDock = try c.decodeIfPresent(Bool.self, forKey: .showInDock) ?? d.showInDock
        sidebarCollapsed = try c.decodeIfPresent(Bool.self, forKey: .sidebarCollapsed) ?? d.sidebarCollapsed
        shareFocusContext = try c.decodeIfPresent(Bool.self, forKey: .shareFocusContext) ?? d.shareFocusContext
        keepStats = try c.decodeIfPresent(Bool.self, forKey: .keepStats) ?? d.keepStats
        keepClips = try c.decodeIfPresent(Bool.self, forKey: .keepClips) ?? d.keepClips
        keepAllClips = try c.decodeIfPresent(Bool.self, forKey: .keepAllClips) ?? d.keepAllClips
        checkForUpdates = try c.decodeIfPresent(Bool.self, forKey: .checkForUpdates) ?? d.checkForUpdates
        searchInNotch = try c.decodeIfPresent(Bool.self, forKey: .searchInNotch) ?? d.searchInNotch
        learnFromEdits = try c.decodeIfPresent(Bool.self, forKey: .learnFromEdits) ?? d.learnFromEdits
        if let codes = try c.decodeIfPresent([String].self, forKey: .languages) {
            languages = codes.filter { SpokenLanguage.byCode[$0] != nil }
        } else if let legacy = try decoder.container(keyedBy: LegacyKeys.self).decodeIfPresent(Bool.self, forKey: .englishOnly),
                  !legacy {
            languages = SpokenLanguage.all.map(\.code)  // "English only" was off: every offered language stays allowed
        }
        modelPath = try c.decodeIfPresent(String.self, forKey: .modelPath)
        vocabulary = try c.decodeIfPresent([VocabularyTerm].self, forKey: .vocabulary) ?? d.vocabulary
        boostStrength = (try? c.decodeIfPresent(BoostStrength.self, forKey: .boostStrength)) ?? d.boostStrength
        diveEnabled = try c.decodeIfPresent(Bool.self, forKey: .diveEnabled) ?? d.diveEnabled
        commands = try c.decodeIfPresent([CustomCommand].self, forKey: .commands) ?? d.commands
    }

    /// "Hold Left ⌥ to talk": holding works in either mode.
    var hotkeyInstruction: String { "Hold \(hotkey.label) to talk" }

    /// "Hold or tap" / "Hold to talk", next to the key.

    /// "Hold or tap Left ⌥" / "Hold Left ⌥ to talk", for the menu bar switch.
    var hotkeyLabel: String { tapForHandsFree ? "Hold or tap \(hotkey.label)" : hotkeyInstruction }

    /// The whole gesture in one sentence, for Settings.
    private enum LegacyKeys: String, CodingKey { case englishOnly }

    /// The booster for a bundle: boosted phrases, and the letters of the languages the user speaks.
    /// `apps`: installed apps' names, boosted only after "Yappy".
    func boostConfig(for profile: DecodingProfile?, apps: [String] = []) -> Keyterms.Config {
        Keyterms.Config(keyterms: keyterms(for: profile), englishOnly: true, allowed: SpokenLanguage.allowed(languages),
                        afterWake: Keyterms.appNames(apps))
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
        } catch {
            Log.app.error("preferences not saved: \(error.localizedDescription, privacy: .public)")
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
