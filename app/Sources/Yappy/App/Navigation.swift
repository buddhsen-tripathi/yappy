import Observation

/// Pages of the main window.
enum MainPage: String, CaseIterable, Identifiable {
    case home, vocabulary, commands, settings

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .home: "house"
        case .vocabulary: "character.book.closed"
        case .commands: "command"
        case .settings: "gearshape"
        }
    }
}

/// Which page the main window shows, so the menu can deep-link into it.
@MainActor @Observable
final class Navigation {
    var page = MainPage.home
    /// Bumped to ask for the main window from outside SwiftUI (re-opening the app from Finder).
    private(set) var openRequests = 0

    func requestMainWindow(_ page: MainPage? = nil) {
        if let page { self.page = page }
        openRequests += 1
    }
}
