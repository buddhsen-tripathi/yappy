import Observation

/// Pages of the main window's rail.
enum MainPage: String, CaseIterable, Identifiable {
    case home, insights, vocabulary, commands

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .home: "square.grid.2x2"
        case .insights: "chart.bar"
        case .vocabulary: "character.book.closed"
        case .commands: "command"
        }
    }
}

/// Sections of the settings modal.
enum SettingsSection: String, CaseIterable, Identifiable {
    case general, system, localContext, privacy

    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .system: "System"
        case .localContext: "Local Context"
        case .privacy: "Privacy"
        }
    }
    var symbol: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .system: "laptopcomputer"
        case .localContext: "cpu"
        case .privacy: "lock.shield"
        }
    }
}

/// What the main window shows, so the menu bar can deep-link into it.
@MainActor @Observable
final class Navigation {
    var page = MainPage.home
    var isSettingsOpen = false
    var settingsSection = SettingsSection.general
    /// Bumped to ask for the main window from outside SwiftUI (re-opening the app from Finder).
    private(set) var openRequests = 0

    func requestMainWindow(_ page: MainPage? = nil) {
        if let page { self.page = page }
        openRequests += 1
    }

    func openSettings(_ section: SettingsSection? = nil) {
        if let section { settingsSection = section }
        isSettingsOpen = true
        openRequests += 1
    }
}
