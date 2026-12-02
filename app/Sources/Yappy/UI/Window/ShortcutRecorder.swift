import AppKit
import SwiftUI

/// Click, then press a key combination to record it. Escape on its own cancels.
struct ShortcutRecorder: View {
    @Binding var combo: KeyCombo?
    @Environment(AppState.self) private var state
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button(action: { recording ? stop() : start() }) {
            HStack(spacing: Theme.Spacing.s) {
                Image(systemName: recording ? "record.circle" : "keyboard")
                    .foregroundStyle(recording ? AnyShapeStyle(Theme.Palette.live) : AnyShapeStyle(Theme.Palette.inkSecondary))
                    .symbolEffect(.pulse, isActive: recording)
                Text(recording ? "Press the shortcut…" : combo?.display ?? "Record shortcut")
                    .font(combo == nil || recording ? Theme.Typography.body : .system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(combo == nil && !recording ? Theme.Palette.inkSecondary : Theme.Palette.ink)
                Spacer()
                if combo != nil, !recording {
                    Text("Change").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.inkSecondary)
                }
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.s + 1)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous).fill(Theme.Palette.row))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous)
                .strokeBorder(recording ? Theme.Palette.accent : Theme.Palette.hairline, lineWidth: recording ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(Theme.Motion.fade, value: recording)
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        state.isRecordingShortcut = true  // keep push-to-talk from firing on the modifiers
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
                if event.keyCode != KeyCombo.escape || !modifiers.isEmpty {
                    combo = KeyCombo(event: event)
                }
                stop()
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        state.isRecordingShortcut = false
    }
}

extension KeyCombo {
    static let escape: UInt16 = 53

    init(event: NSEvent) {
        let flags = event.modifierFlags
        var cg: CGEventFlags = []
        var symbols = ""
        if flags.contains(.control) { cg.insert(.maskControl); symbols += "⌃" }
        if flags.contains(.option) { cg.insert(.maskAlternate); symbols += "⌥" }
        if flags.contains(.shift) { cg.insert(.maskShift); symbols += "⇧" }
        if flags.contains(.command) { cg.insert(.maskCommand); symbols += "⌘" }
        let key = Self.names[event.keyCode] ?? (event.charactersIgnoringModifiers ?? "?").uppercased()
        self.init(keyCode: event.keyCode, modifiers: cg.rawValue, display: symbols + key)
    }

    /// Keys whose character doesn't name them well.
    private static let names: [UInt16: String] = [
        36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 117: "⌦", 76: "⌤",
        123: "←", 124: "→", 125: "↓", 126: "↑", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]
}
