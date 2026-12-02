import Foundation

/// A voice command the user defines: say `phrase`, Yappy runs `action`.
///
/// Matched like the built-in trailing commands: on its own ("ship it"), at the end of a dictation
/// after a pause ("see you then, ship it"), or after the wake word ("Yappy ship it").
struct CustomCommand: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var phrase: String
    var action: CustomAction
    var isEnabled = true

    /// The phrase as the router compares it: cleaned, lower-case words.
    var words: [String] {
        phrase.split(whereSeparator: \.isWhitespace).map { CommandRouter.clean(String($0)) }.filter { !$0.isEmpty }
    }
}

enum CustomAction: Codable, Hashable, Sendable {
    /// Press a key combination (⌘⇧K, ⌥Space ...).
    case shortcut(KeyCombo)
    /// Type a snippet of text.
    case text(String)
    /// Open a URL, or an app or file by path.
    case open(String)

    enum Kind: String, CaseIterable, Identifiable {
        case shortcut, text, open
        var id: String { rawValue }
        var label: String {
            switch self {
            case .shortcut: "Press shortcut"
            case .text: "Type text"
            case .open: "Open"
            }
        }
        var symbol: String {
            switch self {
            case .shortcut: "keyboard"
            case .text: "text.cursor"
            case .open: "arrow.up.forward.app"
            }
        }
    }

    var kind: Kind {
        switch self {
        case .shortcut: .shortcut
        case .text: .text
        case .open: .open
        }
    }

    /// One line for lists: "⌘⇧K", "“buddhsen@…”", "notion.so".
    var summary: String {
        switch self {
        case .shortcut(let combo): combo.display
        case .text(let text): "“\(text.replacingOccurrences(of: "\n", with: "↵"))”"
        case .open(let target): URL(string: target)?.host() ?? (target as NSString).lastPathComponent
        }
    }

    var isComplete: Bool {
        switch self {
        case .shortcut(let combo): !combo.display.isEmpty
        case .text(let text): !text.isEmpty
        case .open(let target): !target.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }
}

/// A key plus modifiers, as recorded from the keyboard.
struct KeyCombo: Codable, Hashable, Sendable {
    var keyCode: UInt16
    /// `CGEventFlags` raw value (command, shift, option, control only).
    var modifiers: UInt64
    /// "⌘⇧K"
    var display: String
}
