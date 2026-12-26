import AppKit
import ApplicationServices

/// Lists the controls of the app in front through Accessibility: the buttons, fields, switches and
/// rows showing in its window, and the commands in its menus. It reads what controls are called and
/// where they are, never what's typed in a field, and reads nothing from terminals.
///
/// Every element is a round trip to the other app, so the walk goes level by level (what's near the
/// top matters most) and stops at a time limit.
enum ScreenReader {
    /// A snapshot with the live element behind each item, for checking it again before pointing at it.
    struct Reading: @unchecked Sendable {  // AXUIElement is an immutable, thread-safe CF reference
        var snapshot: ScreenSnapshot
        var elements: [AXUIElement]
        var window: ScreenHand.Window?
        var focus: ScreenHand.Focus?
    }

    static let windowTime: Duration = .milliseconds(1200)
    static let menuTime: Duration = .milliseconds(800)
    static let maxItems = 1500
    /// How long a browser gets to describe a page that isn't listed yet.
    static let pageTime: Duration = .milliseconds(1500)

    /// Reads the app with `pid`. Call off the main thread: it takes tens to hundreds of milliseconds.
    static func read(pid: pid_t, app: String, bundleID: String?) -> Reading? {
        guard AXIsProcessTrusted(), !FocusContext.terminals.contains(bundleID ?? "") else { return nil }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.3)
        wake(root)
        let isBrowser = NSRunningApplication(processIdentifier: pid).map(opensLinks) ?? false, giveUp = ContinuousClock.now + pageTime
        var walk = Walk(isBrowser: isBrowser), title: String?, target: ScreenHand.Window?
        while true {
            let window = root.element(kAXFocusedWindowAttribute) ?? root.element(kAXMainWindowAttribute)
                ?? root.elements(kAXWindowsAttribute).first
            target = window.map(ScreenHand.Window.init)
            if let window {
                title = window.string(kAXTitleAttribute)
                walk.window(window, until: .now + windowTime)
            }
            // A page that is still loading, or that nobody asked about before, isn't there at first.
            guard isBrowser, window != nil, !walk.hasPage, ContinuousClock.now < giveUp, !Task.isCancelled else { break }
            usleep(150_000)
            walk = Walk(isBrowser: true)
        }
        // Every app has a menu bar: without one here, it was too busy to say.
        if let bar = root.element(kAXMenuBarAttribute) ?? root.element(kAXMenuBarAttribute) {
            walk.menuBar(bar, until: .now + menuTime)
        } else {
            walk.isPartial = true
        }
        return Reading(snapshot: ScreenSnapshot(app: app, bundleID: bundleID, window: title, items: walk.items, texts: walk.texts,
                                                isPartial: walk.isPartial),
                       elements: walk.elements, window: target, focus: ScreenHand.focus(pid: pid))
    }

    /// The name of an app's front window.
    static func title(pid: pid_t) -> String? {
        AXUIElementCreateApplication(pid).element(kAXFocusedWindowAttribute)?.string(kAXTitleAttribute)
    }

    /// Whether an app is a browser: it says it opens web links.
    static func opensLinks(_ app: NSRunningApplication) -> Bool { app.bundleURL.map(opensLinks) ?? false }

    static func opensLinks(_ app: URL) -> Bool {
        let bundle = Bundle(url: app)
        let types = bundle?.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        return types.contains { ($0["CFBundleURLSchemes"] as? [String] ?? []).contains { $0.lowercased() == "https" } }
    }

    /// Electron and Chromium apps describe their pages only once something asks for it.
    private static func wake(_ root: AXUIElement) {
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    /// Where an element is now, from the top-left of the main display; nil once it's gone.
    static func frame(of element: AXUIElement) -> CGRect? { Attributes(element)?.frame }
}

// MARK: The walk

private struct Walk {
    var items: [ScreenItem] = []
    var elements: [AXUIElement] = []
    var texts: [String] = []
    var isPartial = false
    private var late = Set<AXUIElement>()
    private let isBrowser: Bool

    init(isBrowser: Bool) { self.isBrowser = isBrowser }

    var hasPage: Bool { items.contains { $0.isOnPage == true } }

    private struct Node {
        let element: AXUIElement
        let path: [String]
        /// The text beside or before it, for a control with no name of its own.
        var label: String?
        /// The part of the window that shows it: a scroll area clips what's inside.
        let clip: CGRect
        let depth: Int
        var isOnPage = false
    }

    mutating func window(_ window: AXUIElement, until deadline: ContinuousClock.Instant) {
        guard let frame = Attributes(window)?.frame else { return }
        var queue = [Node(element: window, path: [], clip: frame, depth: 0)]
        var next = 0
        while next < queue.count {
            guard ContinuousClock.now < deadline, items.count < ScreenReader.maxItems, !Task.isCancelled else { isPartial = true; return }
            let node = queue[next]
            next += 1
            guard let a = attributes(node.element, again: { queue.append(node) }) else { continue }
            visit(node, a, into: &queue)
        }
    }

    /// What an element says about itself. A busy app can miss the time limit for one answer: that element
    /// is asked once more after the others, and the reading counts as partial if it still doesn't answer.
    private mutating func attributes(_ element: AXUIElement, again: () -> Void) -> Attributes? {
        switch Attributes.read(element) {
        case .found(let a): return a
        case .gone: return nil
        case .late:
            if late.insert(element).inserted { again() } else { isPartial = true }
            return nil
        }
    }

    private mutating func visit(_ node: Node, _ a: Attributes, into queue: inout [Node]) {
        var clip = node.clip
        if let frame = a.frame, node.depth > 0 {
            // Scrolled away or in a hidden pane. Web pages nest zero-size wrappers around real content.
            if frame.width > 1, frame.height > 1, !frame.intersects(clip) { return }
            if a.role == kAXScrollAreaRole, frame.width > 1, frame.height > 1 { clip = clip.intersection(frame) }
        }
        if a.role == kAXStaticTextRole, texts.count < 12, let text = a.text, !texts.contains(text) { texts.append(text) }
        var path = node.path
        if let kind = a.kind, let frame = a.frame, frame.width > 1, frame.height > 1 {
            var name = a.name
            if name.isEmpty, kind == .row { name = Self.text(in: node.element, limit: 3) }
            if name.isEmpty { name = node.label ?? a.titleElement?.name ?? "" }
            if name.isEmpty { name = a.help }
            // Maps calls its search field "Apple Maps": what it's for is in its kind.
            if a.subrole == kAXSearchFieldSubrole, !name.localizedCaseInsensitiveContains("search") { name = name.isEmpty ? "Search" : "Search \(name)" }
            if !name.isEmpty {
                items.append(ScreenItem(kind: kind, name: String(name.prefix(80)), path: path, state: a.state(kind),
                                        isEnabled: a.isEnabled, frame: frame.intersection(clip), isOnPage: node.isOnPage ? true : nil))
                elements.append(node.element)
            }
            // A row can hold its own switches and buttons; nothing else named has parts worth listing.
            guard kind == .row || kind == .tab || kind == .field && a.role == kAXGroupRole else { return }
        } else if a.isGroup, !a.name.isEmpty, a.name != path.last, a.name.count <= 40 {
            path.append(a.name)
        }
        guard node.depth < 40, a.role != kAXStaticTextRole, a.role != kAXTextAreaRole,
              a.subrole != kAXSecureTextFieldSubrole else { return }

        // The text just before a control labels it when it has no name ("Dark mode" beside a switch).
        var label = a.kind == .row ? nil : node.label
        for child in a.children {
            queue.append(Node(element: child, path: path, label: label, clip: clip, depth: node.depth + 1,
                              isOnPage: node.isOnPage || isBrowser && a.role == "AXWebArea"))
            if a.children.count <= 12, let text = Self.staticText(child) { label = text }
        }
    }

    /// The commands under the menu bar, which apps list without opening the menus.
    mutating func menuBar(_ bar: AXUIElement, until deadline: ContinuousClock.Instant) {
        // The Apple menu is the same everywhere, and its Recent Items are files, not controls.
        var top = Attributes.read(bar)
        while case .late = top, ContinuousClock.now < deadline { top = Attributes.read(bar) }
        guard case .found(let menus) = top else { isPartial = true; return }
        var queue: [(AXUIElement, [String])] = menus.children.dropFirst().map { ($0, []) }
        var next = 0
        while next < queue.count {
            guard ContinuousClock.now < deadline, items.count < ScreenReader.maxItems, !Task.isCancelled else { isPartial = true; return }
            let (element, path) = queue[next]
            next += 1
            guard let a = attributes(element, again: { queue.append((element, path)) }) else { continue }
            if a.role == kAXMenuRole {
                queue += a.children.map { ($0, path) }
                continue
            }
            guard !a.name.isEmpty else { continue }  // a separator
            let isTop = a.role == kAXMenuBarItemRole, name = String(a.name.prefix(80))
            items.append(ScreenItem(kind: isTop || !a.children.isEmpty ? .menu : .menuItem, name: name,
                                    path: path, state: a.isMarked ? "on" : nil,
                                    shortcut: isTop ? nil : a.shortcut, isEnabled: a.isEnabled,
                                    frame: isTop ? a.frame : nil))
            elements.append(element)
            guard path.count < 3, a.name != "Services", !a.name.hasPrefix("Open Recent") else { continue }
            queue += a.children.map { ($0, path + [name]) }
        }
    }

    private static func staticText(_ element: AXUIElement) -> String? {
        guard element.string(kAXRoleAttribute) == kAXStaticTextRole else { return nil }
        let text = element.string(kAXValueAttribute) ?? element.string(kAXTitleAttribute) ?? ""
        return text.isEmpty || text.count > 60 ? nil : text
    }

    /// The first few texts inside a row: what it's called when it has no name.
    private static func text(in element: AXUIElement, limit: Int) -> String {
        var found: [String] = []
        var queue = [element]
        var next = 0
        while next < queue.count, next < 24, found.count < limit {
            let current = queue[next]
            next += 1
            if let text = staticText(current) { found.append(text) } else { queue += Attributes(current)?.children ?? [] }
        }
        return found.joined(separator: ", ")
    }
}

// MARK: Attributes

/// Everything the walk needs from one element, in one round trip.
private struct Attributes {
    let role: String
    let subrole: String
    let name: String
    let help: String
    let isEnabled: Bool, isSelected: Bool
    let frame: CGRect?
    let children: [AXUIElement]
    let titleUIElement: AXUIElement?
    private let value: CFTypeRef?
    private let mark: String?
    private let key: String?
    private let modifiers: Int?

    private static let names = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute,
        kAXEnabledAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXValueAttribute, kAXTitleUIElementAttribute,
        kAXMenuItemMarkCharAttribute, kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute,
        kAXVisibleRowsAttribute, kAXChildrenAttribute, kAXPlaceholderValueAttribute, kAXSelectedAttribute,
    ] as [String]

    enum Answer { case found(Attributes), gone, late }

    static func read(_ element: AXUIElement) -> Answer {
        var raw: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, AXCopyMultipleAttributeOptions(), &raw)
        if result == .cannotComplete { return .late }
        guard result == .success, let raw, let found = Attributes(raw) else { return .gone }
        return .found(found)
    }

    init?(_ element: AXUIElement) {
        guard case .found(let found) = Self.read(element) else { return nil }
        self = found
    }

    private init?(_ raw: CFArray) {
        let values = raw as [AnyObject]
        guard values.count == Self.names.count, let role = values[0] as? String else { return nil }
        self.role = role
        subrole = values[1] as? String ?? ""
        let title = (values[2] as? String ?? "").tidy, described = (values[3] as? String ?? "").tidy
        let placeholder = (values[15] as? String ?? "").tidy
        help = (values[4] as? String ?? "").tidy
        name = !title.isEmpty ? title : !described.isEmpty ? described : placeholder
        isEnabled = values[5] as? Bool ?? true
        isSelected = values[16] as? Bool ?? false
        if let origin = axValue(values[6], .cgPoint, CGPoint.zero), let size = axValue(values[7], .cgSize, CGSize.zero) {
            frame = CGRect(origin: origin, size: size)
        } else {
            frame = nil
        }
        value = values[8]
        titleUIElement = axElement(values[9])
        mark = values[10] as? String
        key = values[11] as? String
        modifiers = values[12] as? Int
        // A long table lists every row it has: only the ones showing.
        let rows = values[13] as? [AXUIElement] ?? []
        children = rows.isEmpty ? values[14] as? [AXUIElement] ?? [] : rows
    }

    var titleElement: Attributes? { titleUIElement.flatMap(Attributes.init) }

    var kind: ScreenItem.Kind? {
        switch role {
        case kAXButtonRole:
            switch subrole {
            case kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole, kAXFullScreenButtonSubrole: nil
            case kAXSwitchSubrole, kAXToggleSubrole: .toggle
            case "AXTabButton": .tab
            default: .button
            }
        case kAXCheckBoxRole: subrole == kAXSwitchSubrole || subrole == kAXToggleSubrole ? .toggle : .checkbox
        case kAXRadioButtonRole: subrole == "AXTabButton" ? .tab : .radio
        case kAXPopUpButtonRole: .popup
        case kAXMenuButtonRole: .menuButton
        case kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole: subrole == kAXSecureTextFieldSubrole ? nil : .field
        case kAXSliderRole, kAXIncrementorRole: .slider
        case "AXLink": .link
        case kAXRowRole: .row
        case kAXDisclosureTriangleRole: .disclosure
        default: nil
        }
    }

    var isGroup: Bool {
        [kAXGroupRole, kAXToolbarRole, kAXTabGroupRole, kAXRadioGroupRole, kAXSheetRole, "AXPopover", kAXOutlineRole,
         kAXListRole, "AXHeading"].contains(role)
    }

    /// On or off, selected, or a pop-up menu's current choice. A field's text is never kept.
    func state(_ kind: ScreenItem.Kind) -> String? {
        switch kind {
        case .checkbox, .toggle, .radio, .tab: (value as? Int).map { $0 == 0 ? "off" : "on" }
        case .popup: (value as? String).map { String($0.tidy.prefix(40)) }.flatMap { $0.isEmpty ? nil : $0 }
        case .row, .button, .link: isSelected ? "selected" : nil
        default: nil
        }
    }

    /// What a piece of plain text says, when it's short.
    var text: String? {
        guard let text = (value as? String)?.tidy ?? (name.isEmpty ? nil : name), !text.isEmpty, text.count <= 60 else { return nil }
        return text
    }

    var isMarked: Bool { !(mark ?? "").isEmpty }

    /// The shortcut as menus write it. The modifiers are Carbon's: ⌘ is there unless bit 3 says not.
    var shortcut: String? {
        guard let key, !key.isEmpty, let scalar = key.unicodeScalars.first, scalar.value > 32 else { return nil }
        let bits = modifiers ?? 0
        return (bits & 4 != 0 ? "⌃" : "") + (bits & 2 != 0 ? "⌥" : "") + (bits & 1 != 0 ? "⇧" : "")
            + (bits & 8 == 0 ? "⌘" : "") + key.uppercased()
    }
}

private extension String {
    /// One line, without the invisible marks some apps put in names.
    var tidy: String {
        components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{200E}\u{200F}\u{FEFF}\u{2068}\u{2069}"))
    }
}

private func axValue<T: BitwiseCopyable>(_ value: AnyObject, _ type: AXValueType, _ zero: T) -> T? {
    guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var out = zero
    return AXValueGetValue(value as! AXValue, type, &out) ? out : nil  // swiftlint:disable:this force_cast
}

private func axElement(_ value: AnyObject) -> AXUIElement? {
    CFGetTypeID(value) == AXUIElementGetTypeID() ? (value as! AXUIElement) : nil  // swiftlint:disable:this force_cast
}

private extension AXUIElement {
    func string(_ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else { return nil }
        return (value as? String)?.tidy
    }

    func elements(_ name: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    func element(_ name: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else { return nil }
        return value.flatMap(axElement)
    }
}
