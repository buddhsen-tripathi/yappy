import CoreGraphics
import Foundation

/// One control in the app in front: a button in its window or a command in its menus.
struct ScreenItem: Equatable, Sendable, Codable {
    enum Kind: String, Sendable, Codable, CaseIterable {
        case button, checkbox, toggle, radio, popup, menuButton, field, slider, link, tab, row, disclosure, menu, menuItem

        /// What it's called in the list the model reads.
        var word: String {
            switch self {
            case .popup: "pop-up menu"
            case .menuButton: "menu button"
            case .field: "text field"
            case .row: "list item"
            case .menuItem: "menu command"
            default: rawValue
            }
        }
    }

    var kind: Kind
    /// What it's called on screen, or what VoiceOver would say.
    var name: String
    /// Where it sits, outermost first: the menus above a command, or the named groups around a control.
    var path: [String] = []
    /// "on" or "off", "selected", or the choice a pop-up menu shows. Never what's typed in a field.
    var state: String?
    /// A command's keyboard shortcut, "⇧⌘E".
    var shortcut: String?
    var isEnabled = true
    /// On screen, measured from the top-left of the main display. Nil for a command in a closed menu.
    var frame: CGRect?

    /// In a browser's page, not in the browser around it.
    var isOnPage: Bool?

    var isMenu: Bool { kind == .menu || kind == .menuItem }

    /// "View › Show Tab Bar"
    var trail: String { (path + [name]).joined(separator: " › ") }
}

/// The controls Yappy could find in the app in front, at one moment.
struct ScreenSnapshot: Equatable, Sendable, Codable {
    var app: String
    var bundleID: String?
    var window: String?
    var items: [ScreenItem]
    /// The first few short texts showing: a heading, a calculator's result. Never what's typed in a field.
    var texts: [String]?
    /// The walk ran out of time or room, so something may be missing.
    var isPartial = false
}
