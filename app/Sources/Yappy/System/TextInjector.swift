import AppKit
import Carbon.HIToolbox

/// Types into the focused app: dictation through a clipboard-preserving ⌘V, and commands as
/// synthesized key presses. Posting events needs the Accessibility permission.
@MainActor
final class TextInjector {
    enum Key: String, Sendable {
        case enter, tab, escape, space, backspace, up, down

        var code: CGKeyCode {
            switch self {
            case .enter: CGKeyCode(kVK_Return)
            case .tab: CGKeyCode(kVK_Tab)
            case .escape: CGKeyCode(kVK_Escape)
            case .space: CGKeyCode(kVK_Space)
            case .backspace: CGKeyCode(kVK_Delete)
            case .up: CGKeyCode(kVK_UpArrow)
            case .down: CGKeyCode(kVK_DownArrow)
            }
        }
    }

    /// Apps don't acknowledge a paste: wait this long before putting the old clipboard back.
    static let clipboardRestoreDelay: Duration = .milliseconds(750)

    /// Characters typed by the last dictation (for "scratch that").
    private(set) var lastInsertedLength = 0
    private var pendingRestore: (items: [[NSPasteboard.PasteboardType: Data]], task: Task<Void, Never>)?

    var canPost: Bool { AXIsProcessTrusted() }

    /// Pastes `text` at the cursor, then restores whatever was on the clipboard.
    func insert(_ text: String) {
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        // A paste still waiting to restore: the clipboard we must give back is the one it saved.
        let saved = pendingRestore?.items ?? Self.snapshot(pasteboard)
        pendingRestore?.task.cancel()
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let ours = pasteboard.changeCount
        post(CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
        lastInsertedLength = text.count
        pendingRestore = (saved, Task { [weak self] in
            try? await Task.sleep(for: Self.clipboardRestoreDelay)
            guard !Task.isCancelled else { return }
            self?.pendingRestore = nil
            guard pasteboard.changeCount == ours else { return }  // someone copied since: keep theirs
            pasteboard.clearContents()
            pasteboard.writeObjects(saved.map(Self.item))
        })
    }

    func press(_ key: Key, flags: CGEventFlags = []) {
        post(key.code, flags: flags)
    }

    /// A recorded shortcut from a custom command.
    func press(_ combo: KeyCombo) {
        post(CGKeyCode(combo.keyCode), flags: CGEventFlags(rawValue: combo.modifiers))
    }

    /// ⌘Z in the focused app.
    func undo() {
        post(CGKeyCode(kVK_ANSI_Z), flags: .maskCommand)
    }

    /// Deletes the last dictation with one backspace per character.
    func deleteLastInsertion() {
        for _ in 0..<lastInsertedLength { post(Key.backspace.code, flags: []) }
        lastInsertedLength = 0
    }

    /// Turns `old`, just typed and still before the cursor, into `new`: backspaces over the part that
    /// changes and pastes the rest, so a one-word fix doesn't retype the sentence.
    func replace(_ old: String, with new: String) {
        let edit = Self.tailEdit(from: old, to: new)
        for _ in 0..<edit.delete { post(Key.backspace.code, flags: []) }
        insert(edit.insert)
        lastInsertedLength = new.count
    }

    /// How many characters to delete from the end of `old`, and what to type after, to get `new`.
    nonisolated static func tailEdit(from old: String, to new: String) -> (delete: Int, insert: String) {
        let shared = zip(old, new).prefix { $0 == $1 }.count
        return (old.count - shared, String(new.dropFirst(shared)))
    }

    /// Key down + up with explicit flags, so a modifier still held can't turn Return into ⌥-Return.
    private func post(_ code: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
    }

    private static func snapshot(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } })
        }
    }

    private static func item(_ contents: [NSPasteboard.PasteboardType: Data]) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        for (type, data) in contents { item.setData(data, forType: type) }
        return item
    }
}
