import AppKit

/// Push-to-talk on a lone modifier key: press starts capture, release commits.
///
/// Holding the key together with any other key or modifier (Option-e for "é", Fn-arrows ...)
/// cancels instead, so the key keeps its normal job. Releases under `minimumHold` are reported
/// as taps, which the controller turns into hands-free listening or ignores.
/// Global key monitoring needs the Accessibility permission.
@MainActor
final class HotkeyMonitor {
    enum Trigger: String, CaseIterable, Identifiable, Codable, Sendable {
        case leftOption, rightOption, fn

        var id: String { rawValue }
        var label: String {
            switch self {
            case .leftOption: "Left ⌥"
            case .rightOption: "Right ⌥"
            case .fn: "fn"
            }
        }
        /// The key's symbol alone, for tight spaces like the pill.
        var glyph: String { self == .fn ? "fn" : "⌥" }
        var keyCode: UInt16 {
            switch self {
            case .leftOption: 58  // kVK_Option
            case .rightOption: 61  // kVK_RightOption
            case .fn: 63  // kVK_Function
            }
        }

        /// Device-dependent flag bit for this physical key (IOLLEvent.h).
        fileprivate var deviceMask: UInt {
            switch self {
            case .leftOption: 0x20  // NX_DEVICELALTKEYMASK
            case .rightOption: 0x40  // NX_DEVICERALTKEYMASK
            case .fn: 0x80_0000  // NX_SECONDARYFNMASK
            }
        }
        fileprivate var ownFlag: NSEvent.ModifierFlags { self == .fn ? .function : .option }
    }

    /// Releases sooner than this count as a tap rather than a hold. A hold this short has no words in it.
    static let minimumHold: Duration = .milliseconds(300)
    static let escapeKeyCode: UInt16 = 53  // kVK_Escape

    var onPress: (() -> Void)?
    /// The key came up; `wasTap` when it was held shorter than `minimumHold`.
    var onRelease: ((_ wasTap: Bool) -> Void)?
    /// Another key or modifier joined in: it was a shortcut, not push-to-talk.
    var onCancel: (() -> Void)?
    /// Escape pressed on its own (stops hands-free listening).
    var onEscape: (() -> Void)?

    private(set) var trigger: Trigger = .leftOption
    private var monitors: [Any] = []
    /// When the key went down, by the event's own clock: the main thread can be busy starting the
    /// microphone when the release arrives, so the time it's handled says nothing about the tap.
    private var pressedAt: TimeInterval?

    var isActive: Bool { !monitors.isEmpty }

    func start(_ trigger: Trigger) {
        stop()
        self.trigger = trigger
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }) { monitors.append(local) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        pressedAt = nil
    }

    private func handle(_ event: NSEvent) {
        if event.type == .keyDown {
            if pressedAt != nil {
                cancel()  // a chord, not push-to-talk
            } else if event.keyCode == Self.escapeKeyCode, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
                if event.cgEvent?.getIntegerValueField(.eventSourceUserData) != ScreenHand.signature { onEscape?() }
            }
            return
        }
        let held = event.modifierFlags.intersection([.command, .control, .option, .shift, .function])
        let keyDown = event.modifierFlags.rawValue & trigger.deviceMask != 0
        if event.keyCode == trigger.keyCode {
            if keyDown, pressedAt == nil, held == trigger.ownFlag {
                pressedAt = event.timestamp
                onPress?()
            } else if !keyDown, let start = pressedAt {
                pressedAt = nil
                let duration = Duration.seconds(event.timestamp - start)
                Log.dictation.info("key held \(duration / .milliseconds(1), format: .fixed(precision: 0)) ms")
                onRelease?(duration < Self.minimumHold)
            }
        } else if pressedAt != nil, !held.subtracting(trigger.ownFlag).isEmpty {
            cancel()  // another modifier joined in
        }
    }

    private func cancel() {
        pressedAt = nil
        onCancel?()
    }
}
