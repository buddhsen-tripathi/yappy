import AppKit
import ApplicationServices

/// What the user was looking at when they spoke: the app, its window and any selected text.
/// Read through the Accessibility API, which needs the Accessibility permission.
struct FocusContext: Equatable, Sendable {
    var appName: String?
    var bundleID: String?
    var windowTitle: String?
    var selectedText: String?
    /// The character just before the cursor, to decide whether a dictation needs a leading space.
    var characterBeforeCaret: Character?

    static let empty = FocusContext()

    /// Snapshot of the frontmost app's focus. Fast and bounded: each AX call times out after 150 ms.
    @MainActor
    static func capture() -> FocusContext {
        let app = NSWorkspace.shared.frontmostApplication
        var context = FocusContext(appName: app?.localizedName, bundleID: app?.bundleIdentifier)
        guard AXIsProcessTrusted(), let pid = app?.processIdentifier else { return context }
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.15)
        if let window: AXUIElement = element.attribute(kAXFocusedWindowAttribute) {
            context.windowTitle = window.attribute(kAXTitleAttribute)
        }
        if let focused: AXUIElement = element.attribute(kAXFocusedUIElementAttribute) {
            let selected: String? = focused.attribute(kAXSelectedTextAttribute)
            context.selectedText = selected.flatMap { $0.isEmpty ? nil : $0 }
            context.characterBeforeCaret = focused.characterBeforeCaret()
        }
        return context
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

    func characterBeforeCaret() -> Character? {
        guard let rangeValue: AXValue = attribute(kAXSelectedTextRangeAttribute) else { return nil }
        var range = CFRange()
        guard AXValueGetValue(rangeValue, .cfRange, &range), range.location > 0 else { return nil }
        var previous = CFRange(location: range.location - 1, length: 1)
        guard let query = AXValueCreate(.cfRange, &previous) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            self, kAXStringForRangeParameterizedAttribute as CFString, query, &value) == .success,
            let text = value as? String else { return nil }
        return text.last
    }
}
