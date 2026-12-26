import AppKit
import ApplicationServices

/// What the user was looking at when they spoke: the app, its window and any selected text.
/// Read through the Accessibility API, which needs the Accessibility permission.
///
/// Read in steps, so nothing is read that isn't needed: at key press only the app and the character
/// before the cursor (for spacing), or, within seconds of a dictation into the same app, as many
/// characters as that dictation typed (to check a spoken correction still applies to it); the window
/// title and selection only once a dictation turns out to be "Yappy, …" and the user shares them.
/// Password fields and terminals are never read.
struct FocusContext: Equatable, Sendable {
    var appName: String?
    var bundleID: String?
    var windowTitle: String?
    var selectedText: String?
    /// The text just before the cursor, usually one character: whether a dictation needs a leading space.
    var field: ScreenElement?
    var textBeforeCaret: String?

    /// Require exact text and a collapsed caret before deleting a known number of characters.
    func stillContains(_ inserted: String, in original: ScreenElement?) -> Bool {
        guard let original, field == original, !inserted.isEmpty, let textBeforeCaret else { return false }
        return textBeforeCaret.hasSuffix(inserted)
    }

    var characterBeforeCaret: Character? { textBeforeCaret?.last }
    /// The app the snapshot is of, so a later read can check it's still in front.
    var pid: pid_t?

    static let empty = FocusContext()

    /// Their "field" is the whole scrollback: nothing in it is read.
    static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
        "org.alacritty", "io.alacritty", "com.mitchellh.ghostty", "co.zeit.hyper", "org.tabby",
    ]

    /// At key press: which app is in front. No Accessibility calls, so it never holds up the key.
    @MainActor
    static func frontmost() -> FocusContext {
        let app = NSWorkspace.shared.frontmostApplication
        return FocusContext(appName: app?.localizedName, bundleID: app?.bundleIdentifier, pid: app?.processIdentifier)
    }

    /// Adds up to `length` characters before the cursor. Runs off the main thread while the user talks:
    /// each AX call can wait up to 150 ms, and Chromium-based apps are slow to answer the first one.
    func addingCaret(length: Int = 1) -> FocusContext {
        guard let pid, let focused = Self.readableFocusedElement(pid: pid, bundleID: bundleID) else { return self }
        var context = self
        context.field = ScreenElement(ax: focused)
        context.textBeforeCaret = focused.textBeforeCaret(length: max(1, length))
        return context
    }

    /// For a "Yappy, …" request the user shares context with: adds the window title and selected
    /// text, if the same app is still in front.
    @MainActor
    func addingWindowAndSelection() -> FocusContext {
        let app = NSWorkspace.shared.frontmostApplication
        guard let pid, app?.processIdentifier == pid,
              let focused = Self.readableFocusedElement(pid: pid, bundleID: bundleID) else { return self }
        var context = self
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.15)
        if let window: AXUIElement = root.attribute(kAXFocusedWindowAttribute) {
            context.windowTitle = window.attribute(kAXTitleAttribute)
        }
        let selected: String? = focused.attribute(kAXSelectedTextAttribute)
        context.field = ScreenElement(ax: focused)
        context.selectedText = selected.flatMap { $0.isEmpty ? nil : $0 }
        return context
    }

    /// The focused element of the app, unless Yappy may not read it: no permission, a terminal, or a
    /// password field.
    private static func readableFocusedElement(pid: pid_t, bundleID: String?) -> AXUIElement? {
        guard AXIsProcessTrusted(), !terminals.contains(bundleID ?? "") else { return nil }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.15)
        guard let focused: AXUIElement = root.attribute(kAXFocusedUIElementAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(focused, 0.15)
        let subrole: String? = focused.attribute(kAXSubroleAttribute)
        return subrole == kAXSecureTextFieldSubrole ? nil : focused
    }

    /// Whether a paste right now would land anywhere.
    enum PasteTarget: Equatable, Sendable {
        case available
        /// Accessibility clearly reports nothing focused: no window, no element.
        case none
        /// Couldn't tell (no permission, an app that doesn't answer): paste as usual.
        case unknown
    }

    @MainActor
    static func pasteTarget() -> PasteTarget {
        guard AXIsProcessTrusted() else { return .unknown }
        guard let app = NSWorkspace.shared.frontmostApplication else { return .none }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.15)
        return pasteTarget(focusedElement: element.copyError(kAXFocusedUIElementAttribute),
                           focusedWindow: element.copyError(kAXFocusedWindowAttribute))
    }

    /// Only a definite "no value" for both counts as nowhere to paste: an error just means the
    /// app didn't say, and plenty of apps take ⌘V without describing their focus.
    nonisolated static func pasteTarget(focusedElement: AXError, focusedWindow: AXError) -> PasteTarget {
        if focusedElement == .success || focusedWindow == .success { return .available }
        if focusedElement == .noValue && focusedWindow == .noValue { return .none }
        return .unknown
    }
}

private extension AXUIElement {
    func copyError(_ name: String) -> AXError {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, name as CFString, &value)
    }

    func attribute<T>(_ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else { return nil }
        return value as? T
    }
}

extension AXUIElement {
    func textBeforeCaret(length: Int) -> String? {
        guard let rangeValue: AXValue = attribute(kAXSelectedTextRangeAttribute) else { return nil }
        var range = CFRange()
        guard AXValueGetValue(rangeValue, .cfRange, &range), range.location > 0, range.length == 0 else { return nil }
        let count = min(length, range.location)
        var previous = CFRange(location: range.location - count, length: count)
        guard let query = AXValueCreate(.cfRange, &previous) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            self, kAXStringForRangeParameterizedAttribute as CFString, query, &value) == .success,
            let text = value as? String else { return nil }
        return text
    }
}
