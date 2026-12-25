import AppKit
import ApplicationServices
import AudioToolbox

/// A control in another app. Accessibility elements are immutable references, safe to use on any thread.
struct ScreenElement: @unchecked Sendable {
    let ax: AXUIElement
}

/// Works the controls of other apps for Yappy Dive: presses, switches, slides and picks. It asks the
/// control itself through Accessibility, so the user's own pointer stays where it is, and only clicks
/// with the mouse where a control can't be asked. Call off the main thread: apps can be slow to answer.
enum ScreenHand {
    /// Marks clicks and scrolls as Yappy's own, so they aren't taken for the user stepping in.
    static let signature: Int64 = 0x5941_5050

    /// Presses a button, a link or a menu command; selects a row.
    static func press(_ element: ScreenElement, kind: ScreenItem.Kind, at point: CGPoint?, pid: pid_t) -> Bool {
        let ax = element.ax
        AXUIElementSetMessagingTimeout(ax, 1)
        if kind == .row, AXUIElementSetAttributeValue(ax, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success { return true }
        if actions(ax).contains(kAXPressAction) {
            let result = AXUIElementPerformAction(ax, kAXPressAction as CFString)
            // A press that opens a menu or a dialog answers late or not at all, but it did happen.
            if result == .success || result == .cannotComplete { return true }
        }
        guard kind != .menuItem, let point else { return false }
        return click(at: point, pid: pid)
    }

    /// A real click, for controls that don't take a press. Only where the app's own control is on top;
    /// the pointer goes back to where the user had it.
    static func click(at point: CGPoint, pid: pid_t) -> Bool {
        var hit: AXUIElement?, owner: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              let hit, AXUIElementGetPid(hit, &owner) == .success, owner == pid else { return false }
        let before = CGEvent(source: nil)?.location
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return false }
            event.setIntegerValueField(.eventSourceUserData, value: signature)
            event.post(tap: .cghidEventTap)
            usleep(30_000)
        }
        if let before { CGWarpMouseCursorPosition(before) }
        return true
    }

    static func scroll(down: Bool, at point: CGPoint) {
        for _ in 0..<12 {  // small steps read as a smooth scroll
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: down ? -45 : 45,
                                      wheel2: 0, wheel3: 0) else { return }
            event.location = point
            event.setIntegerValueField(.eventSourceUserData, value: signature)
            event.post(tap: .cghidEventTap)
            usleep(12_000)
        }
    }

    // MARK: Values

    /// Moves a slider to a number, or to a share of its range.
    static func slide(_ element: ScreenElement, to number: Double, isPercent: Bool) -> Bool {
        let ax = element.ax
        guard let low = value(ax, kAXMinValueAttribute) as? Double, let high = value(ax, kAXMaxValueAttribute) as? Double, high > low
        else { return set(ax, number) }
        // "Forty" on a slider from 0 to 1 is forty percent.
        let share = isPercent || (number > high && number <= 100)
        return set(ax, min(high, max(low, share ? low + (high - low) * number / 100 : number)))
    }

    /// A pop-up menu, open, and what can be picked in it.
    struct Choices: Sendable {
        fileprivate let menu: ScreenElement
        fileprivate let elements: [ScreenElement]
        let names: [String]
    }

    static func openChoices(of element: ScreenElement) -> Choices? {
        let ax = element.ax
        AXUIElementSetMessagingTimeout(ax, 0.5)
        _ = AXUIElementPerformAction(ax, kAXPressAction as CFString)
        var menu: AXUIElement?
        for _ in 0..<10 where menu == nil {
            usleep(60_000)
            menu = children(ax).first { (value($0, kAXRoleAttribute) as? String) == kAXMenuRole }
        }
        guard let menu else { return nil }
        let found = children(menu).compactMap { item in (value(item, kAXTitleAttribute) as? String).map { (item, $0) } }.filter { !$0.1.isEmpty }
        return Choices(menu: ScreenElement(ax: menu), elements: found.map { ScreenElement(ax: $0.0) }, names: found.map(\.1))
    }

    /// Picks one, or closes the menu.
    static func pick(_ index: Int?, from choices: Choices) {
        if let index { AXUIElementPerformAction(choices.elements[index].ax, kAXPressAction as CFString) }
        else { AXUIElementPerformAction(choices.menu.ax, kAXCancelAction as CFString) }
    }

    // MARK: Typing

    enum TextFocus: Equatable, Sendable { case ready, secret, none }

    /// Whether typing now lands in a text field of the app, and not in a password field.
    static func textFocus(pid: pid_t) -> TextFocus {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let focused = child(app, kAXFocusedUIElementAttribute) else { return .none }
        if (value(focused, kAXSubroleAttribute) as? String) == kAXSecureTextFieldSubrole { return .secret }
        let name = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute]
            .compactMap { value(focused, $0) as? String }.joined(separator: " ")
        if DiveWords.isPrivate(name) { return .secret }
        let role = value(focused, kAXRoleAttribute) as? String ?? ""
        if [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) { return .ready }
        return value(focused, kAXSelectedTextRangeAttribute) != nil ? .ready : .none
    }

    /// Puts the cursor in a field, by asking or else by clicking it.
    static func focus(_ element: ScreenElement, at point: CGPoint?, pid: pid_t) -> Bool {
        let ax = element.ax
        AXUIElementSetMessagingTimeout(ax, 0.5)
        AXUIElementSetAttributeValue(ax, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        usleep(80_000)
        if (value(ax, kAXFocusedAttribute) as? Bool) == true { return true }
        guard let point else { return false }
        return click(at: point, pid: pid)
    }

    /// One line: what's in it is replaced. A page of writing is added to.
    static func isOneLine(_ element: ScreenElement) -> Bool { (value(element.ax, kAXRoleAttribute) as? String) != kAXTextAreaRole }

    /// Whether Return would send what's written: a box of several lines that isn't as tall as a page, as in a chat.
    static func sendsWithReturn(pid: pid_t) -> Bool {
        guard let focused = child(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute),
              (value(focused, kAXRoleAttribute) as? String) == kAXTextAreaRole else { return false }
        return (ScreenReader.frame(of: focused)?.height ?? 0) < 160
    }

    #if YAPPY_TOOLS
    nonisolated(unsafe) private static var filled: AXUIElement?

    /// Rehearsing behind other windows: puts text in a field without the keyboard, then submits it.
    static func fill(_ element: ScreenElement, with text: String) -> Bool {
        filled = element.ax
        AXUIElementSetAttributeValue(element.ax, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        return AXUIElementSetAttributeValue(element.ax, kAXValueAttribute as CFString, text as CFString) == .success
    }

    static func confirmFilled() -> Bool {
        var pid: pid_t = 0
        guard let filled, AXUIElementGetPid(filled, &pid) == .success else { return false }
        for isDown in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: isDown)?.postToPid(pid) }
        return true
    }
    #endif

    // MARK: Windows and sound

    static func minimize(pid: pid_t) -> Bool {
        guard let window = child(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute) else { return false }
        return AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
    }

    /// Presses the front window's own close button, so the app still asks about unsaved work.
    static func closeWindow(pid: pid_t) -> Bool {
        guard let window = child(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute),
              let button = child(window, kAXCloseButtonAttribute) else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    /// The front window of an app, from the top-left of the main display.
    static func windowFrame(pid: pid_t) -> CGRect? {
        child(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute).flatMap(ScreenReader.frame(of:))
    }

    static func setVolume(_ share: Double) -> Bool {
        var device = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else { return false }
        var volume = Float32(min(1, max(0, share)))
        address.mSelector = kAudioHardwareServiceDeviceProperty_VirtualMainVolume
        address.mScope = kAudioDevicePropertyScopeOutput
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &volume) == noErr
    }

    // MARK: Accessibility

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func child(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let found = value(element, name), CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
        return (found as! AXUIElement)  // swiftlint:disable:this force_cast
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] { value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }

    private static func set(_ element: AXUIElement, _ number: Double) -> Bool {
        AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, number as CFNumber) == .success
    }

    private static func actions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        return AXUIElementCopyActionNames(element, &names) == .success ? names as? [String] ?? [] : []
    }
}
