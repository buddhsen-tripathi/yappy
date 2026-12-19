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
    static func press(_ key: MacAction.MediaKey) {
        for down in [true, false] {
            let flags: UInt = down ? 0xA00 : 0xB00
            let event = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                           modifierFlags: NSEvent.ModifierFlags(rawValue: flags), timestamp: 0,
                                           windowNumber: 0, context: nil, subtype: 8,
                                           data1: Int((key.rawValue << 16) | Int32(flags)), data2: -1)
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    /// Moves the app's focused window into `layout` on the screen it's on.
    static func arrange(_ layout: MacAction.WindowLayout, pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let ref = value, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return false }
        let window = ref as! AXUIElement  // swiftlint:disable:this force_cast
        // Accessibility measures from the top-left of the main screen; AppKit from the bottom-left.
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let current = frame(of: window).map { CGRect(x: $0.minX, y: top - $0.maxY, width: $0.width, height: $0.height) }
        let screen = current.flatMap { rect in NSScreen.screens.first { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) } }
            ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return false }
        let target = MacAction.frame(layout, in: visible)
        var origin = CGPoint(x: target.minX, y: top - target.maxY)
        var size = target.size
        guard let position = AXValueCreate(.cgPoint, &origin), let dimensions = AXValueCreate(.cgSize, &size) else { return false }
        // Position, size, then position again: some apps clamp the size to the screen they're on.
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
        let sized = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, dimensions)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
        return sized == .success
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
