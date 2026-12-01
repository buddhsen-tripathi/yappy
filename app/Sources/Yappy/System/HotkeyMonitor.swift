import AppKit

/// Push-to-talk on a lone modifier key: press starts capture, release commits.
///
/// Holding the key together with any other key or modifier (Option-e for "é", Fn-arrows ...)
/// cancels instead, so the key keeps its normal job. Very short taps are ignored.
/// Global key monitoring needs the Accessibility permission.
@MainActor
final class HotkeyMonitor {
    enum Trigger: String, CaseIterable, Identifiable, Sendable {
        case rightOption, fn

        var id: String { rawValue }
        var label: String { self == .rightOption ? "Right ⌥" : "fn" }
        var keyCode: UInt16 { self == .rightOption ? 61 : 63 }  // kVK_RightOption, kVK_Function

        /// Device-dependent flag bit for this physical key (IOLLEvent.h).
        fileprivate var deviceMask: UInt { self == .rightOption ? 0x40 : 0x80_0000 }  // NX_DEVICERALTKEYMASK, NX_SECONDARYFNMASK
        fileprivate var ownFlag: NSEvent.ModifierFlags { self == .rightOption ? .option : .function }
    }

    /// Shorter holds are treated as accidental taps.
    static let minimumHold: Duration = .milliseconds(180)

    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    var onCancel: (() -> Void)?

    private(set) var trigger: Trigger = .rightOption
    private var monitors: [Any] = []
    private var pressedAt: ContinuousClock.Instant?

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
            if pressedAt != nil { cancel() }  // a chord, not push-to-talk
            return
        }
        let held = event.modifierFlags.intersection([.command, .control, .option, .shift, .function])
        let keyDown = event.modifierFlags.rawValue & trigger.deviceMask != 0
        if event.keyCode == trigger.keyCode {
            if keyDown, pressedAt == nil, held == trigger.ownFlag {
                pressedAt = .now
                onPress?()
            } else if !keyDown, let start = pressedAt {
                pressedAt = nil
                if ContinuousClock.now - start < Self.minimumHold { onCancel?() } else { onRelease?() }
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
