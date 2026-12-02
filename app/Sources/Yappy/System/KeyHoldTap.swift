import AppKit
import CoreGraphics

/// Push-to-talk on an ordinary key (like Y) that still types normally.
///
/// A tap types the key as usual (on release); holding it past `holdThreshold` starts dictation instead.
/// Typing fast ("yes": E pressed before Y is released) flushes the Y straight away so text never
/// reorders. Uses a CGEventTap so the held key can be swallowed, which needs Accessibility.
@MainActor
final class KeyHoldTap {
    static let holdThreshold: Duration = .milliseconds(220)
    /// Marks events we post ourselves so the tap lets them through.
    private static let marker: Int64 = 0x5941_5050  // "YAPP"

    private enum Phase { case idle, pending, holding, passThrough }

    let keyCode: CGKeyCode
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    var onCancel: (() -> Void)?

    private var phase = Phase.idle
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var holdTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?

    init(keyCode: CGKeyCode) {
        self.keyCode = keyCode
    }

    /// Installs the tap, retrying until Accessibility is granted.
    func start() {
        guard tap == nil, retryTask == nil else { return }
        if install() { return }
        retryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                if self.install() { self.retryTask = nil; return }
            }
        }
    }

    func stop() {
        retryTask?.cancel()
        retryTask = nil
        holdTask?.cancel()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        phase = .idle
    }

    private func install() -> Bool {
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: CGEventMask(mask), callback: keyHoldTapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)  // callbacks arrive on the main thread
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        return true
    }

    /// Returns whether to let `event` through.
    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        }
        guard event.getIntegerValueField(.eventSourceUserData) != Self.marker else { return true }
        let isOurKey = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode)) == keyCode
        let modifiers = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn])

        switch (type, isOurKey) {
        case (.keyDown, true):
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if phase == .idle {
                guard modifiers.isEmpty, !isRepeat else { return true }  // ⌘Y and friends keep working
                phase = .pending
                holdTask = Task { [weak self] in
                    try? await Task.sleep(for: Self.holdThreshold)
                    guard let self, !Task.isCancelled, self.phase == .pending else { return }
                    self.phase = .holding
                    self.onPress?()
                }
                return false
            }
            return false  // repeats while held or pending

        case (.keyUp, true):
            defer { phase = .idle }
            switch phase {
            case .idle: return true
            case .pending:  // a tap: type it now
                holdTask?.cancel()
                typeKey(shift: event.flags.contains(.maskShift))
                return false
            case .holding:
                onRelease?()
                return false
            case .passThrough:
                return false  // its key-up was already sent by flush
            }

        case (.keyDown, false):
            switch phase {
            case .pending:  // typing through: emit the Y first, then this key
                holdTask?.cancel()
                phase = .passThrough
                typeKey(shift: event.flags.contains(.maskShift))
                if let replay = event.copy() {
                    replay.setIntegerValueField(.eventSourceUserData, value: Self.marker)
                    replay.post(tap: .cgSessionEventTap)
                }
                return false
            case .holding:  // a chord: give the key back to the user
                phase = .passThrough
                onCancel?()
                return true
            default:
                return true
            }

        default:
            return true
        }
    }

    private func typeKey(shift: Bool) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else { continue }
            e.flags = shift ? .maskShift : []
            e.setIntegerValueField(.eventSourceUserData, value: Self.marker)
            e.post(tap: .cgSessionEventTap)
        }
    }
}

private func keyHoldTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<KeyHoldTap>.fromOpaque(userInfo).takeUnretainedValue()
    nonisolated(unsafe) let event = event  // the tap runs on the main run loop; the event never leaves it
    let pass = MainActor.assumeIsolated { tap.handle(type, event) }
    return pass ? Unmanaged.passUnretained(event) : nil
}
