import AppKit

/// Push-to-talk: press starts capture, release commits.
///
/// On a lone modifier key, holding it together with any other key or modifier (Option-e for "é",
/// Fn-arrows ...) cancels instead, so the key keeps its normal job, and very short taps are ignored.
/// A letter key (Y) goes through `KeyHoldTap`: a tap types the letter, a hold talks.
/// Global key monitoring needs the Accessibility permission.
@MainActor
final class HotkeyMonitor {
    enum Trigger: String, CaseIterable, Identifiable, Sendable {
        case y, rightOption, fn

        var id: String { rawValue }
        var label: String {
            switch self {
            case .y: "Y"
            case .rightOption: "Right ⌥"
            case .fn: "fn"
            }
        }
        var keyCode: UInt16 {
            switch self {
            case .y: 16  // kVK_ANSI_Y
            case .rightOption: 61  // kVK_RightOption
            case .fn: 63  // kVK_Function
            }
        }
        var isModifier: Bool { self != .y }

        /// Device-dependent flag bit for this physical key (IOLLEvent.h).
        fileprivate var deviceMask: UInt { self == .rightOption ? 0x40 : 0x80_0000 }  // NX_DEVICERALTKEYMASK, NX_SECONDARYFNMASK
        fileprivate var ownFlag: NSEvent.ModifierFlags { self == .rightOption ? .option : .function }
    }

    /// Shorter holds are treated as accidental taps.
    static let minimumHold: Duration = .milliseconds(180)

    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    var onCancel: (() -> Void)?

    private(set) var trigger: Trigger = .y
    private var monitors: [Any] = []
    private var keyTap: KeyHoldTap?
    private var pressedAt: ContinuousClock.Instant?

    func start(_ trigger: Trigger) {
        stop()
        self.trigger = trigger
        guard trigger.isModifier else {
            let tap = KeyHoldTap(keyCode: trigger.keyCode)
            tap.onPress = { [weak self] in self?.onPress?() }
            tap.onRelease = { [weak self] in self?.onRelease?() }
            tap.onCancel = { [weak self] in self?.onCancel?() }
            tap.start()
            keyTap = tap
            return
        }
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
        keyTap?.stop()
        keyTap = nil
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
