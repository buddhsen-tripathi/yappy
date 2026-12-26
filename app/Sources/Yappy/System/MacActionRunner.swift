import AppKit
import ApplicationServices

/// Runs a checked `MacAction`. Opening goes through Launch Services, media keys are the keyboard's own
/// play and volume keys, and windows move through Accessibility, which Yappy already has for typing.
@MainActor
enum MacActionRunner {
    enum Failure: LocalizedError {
        case noDownloads, noWindow, noMailApp
        var errorDescription: String? {
            switch self {
            case .noDownloads: "Your Downloads folder is empty"
            case .noWindow: "No window to arrange"
            case .noMailApp: "No mail app to draft in"
            }
        }
    }

    /// Runs everything but timers, which the dictation controller keeps. `pid` is the app that was in front.
    static func run(_ action: MacAction, frontmost pid: pid_t?) throws {
        switch action {
        case .openApp(let url, _):
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        case .openWebsite(let url):
            NSWorkspace.shared.open(url)
        case .openLatestDownload:
            guard let file = latestDownload() else { throw Failure.noDownloads }
            NSWorkspace.shared.open(file)
        case .media(let key):
            press(key)
        case .window(let layout):
            guard let pid, arrange(layout, pid: pid) else { throw Failure.noWindow }
        case .emailDraft(let subject):
            guard let url = MacAction.mailto(subject: subject), NSWorkspace.shared.urlForApplication(toOpen: url) != nil
            else { throw Failure.noMailApp }
            NSWorkspace.shared.open(url)
        case .timer:
            break
        }
    }

    /// The newest file or folder in ~/Downloads, by when it arrived there.
    static func latestDownload() -> URL? {
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .creationDateKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles])) ?? []
        func added(_ url: URL) -> Date {
            let values = try? url.resourceValues(forKeys: Set(keys))
            return values?.addedToDirectoryDate ?? values?.creationDate ?? .distantPast
        }
        return items.max { added($0) < added($1) }
    }

    /// A press and release of a media key, as the keyboard sends it.
    static func press(_ key: MacAction.MediaKey) { press(systemKey: key.rawValue) }

    /// One of the keyboard's special keys, by its NX_KEYTYPE number (2 and 3 are brightness up and down).
    static func press(systemKey: Int32) {
        for down in [true, false] {
            let flags: UInt = down ? 0xA00 : 0xB00
            let event = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                           modifierFlags: NSEvent.ModifierFlags(rawValue: flags), timestamp: 0,
                                           windowNumber: 0, context: nil, subtype: 8,
                                           data1: Int((systemKey << 16) | Int32(flags)), data2: -1)
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    /// Moves the app's focused window into `layout` on the screen it's on.
    static func arrange(_ layout: MacAction.WindowLayout, pid: pid_t) -> Bool {
        guard let window = window(of: pid), let screen = screen(of: window) ?? NSScreen.main else { return false }
        return place(window, in: MacAction.frame(layout, in: screen.visibleFrame))
    }

    /// Moves it to the middle of another display, as large as it was if it fits.
    static func move(pid: pid_t, toDisplay number: Int) -> Bool {
        guard NSScreen.screens.indices.contains(number), let window = window(of: pid), let size = frame(of: window)?.size else { return false }
        let visible = NSScreen.screens[number].visibleFrame, width = min(size.width, visible.width), height = min(size.height, visible.height)
        guard place(window, in: CGRect(x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height)) else { return false }
        return NSRunningApplication(processIdentifier: pid)?.activate() ?? false
    }

    /// Puts it right beside another app's window: on the side with more room, level with its top.
    static func move(pid: pid_t, beside other: pid_t) -> Bool {
        guard let window = window(of: pid), let size = frame(of: window)?.size, let next = self.window(of: other), let theirs = frame(of: next).map(flipped),
              let visible = screen(of: next)?.visibleFrame else { return false }
        return place(window, in: beside(theirs, size: size, in: visible))
    }

    nonisolated static func beside(_ theirs: CGRect, size: CGSize, in visible: CGRect) -> CGRect {
        let right = visible.maxX - theirs.maxX, left = theirs.minX - visible.minX, isRight = right >= size.width || right >= left
        let width = min(size.width, max(right, left, 320)), height = min(size.height, visible.height)
        let x = isRight ? min(theirs.maxX, visible.maxX - width) : max(visible.minX, theirs.minX - width)
        return CGRect(x: x, y: max(visible.minY, min(theirs.maxY, visible.maxY) - height), width: width, height: height)
    }

    private static func window(of pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, name as CFString, &value) == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                return (value as! AXUIElement)  // swiftlint:disable:this force_cast
            }
        }
        return nil
    }

    /// Accessibility measures from the top-left of the main screen; AppKit from the bottom-left.
    private static func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - rect.maxY, width: rect.width, height: rect.height)
    }

    private static func screen(of window: AXUIElement) -> NSScreen? {
        guard let rect = frame(of: window).map(flipped) else { return nil }
        return NSScreen.screens.first { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }
    }

    private static func place(_ window: AXUIElement, in target: CGRect) -> Bool {
        var origin = flipped(target).origin, size = target.size
        guard let position = AXValueCreate(.cgPoint, &origin), let dimensions = AXValueCreate(.cgSize, &size) else { return false }
        // Position, size, then position again: some apps clamp the size to the screen they're on. Some, like
        // Calculator, have a size of their own: moving is what counts.
        let moved = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, dimensions)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
        return moved == .success
    }

    private static func frame(of window: AXUIElement) -> CGRect? {
        var positionRef: CFTypeRef?, sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let positionRef, let sizeRef else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        // swiftlint:disable force_cast
        AXValueGetValue(positionRef as! AXValue, .cgPoint, &origin)
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        // swiftlint:enable force_cast
        return CGRect(origin: origin, size: size)
    }
}
