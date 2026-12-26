import AppKit
import SwiftUI

/// The menu bar window: status, microphone, missing permissions, recent dictations, and the way
/// into the full Yappy window. Model details live in Settings.
struct MenuBarPopover: View {
    let state: AppState
    @Bindable var store: PreferencesStore
    let navigation: Navigation
    let history: HistoryController
    var toggleDive: () -> Void = {}
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            Header(state: state)
            VStack(spacing: 0) {
                MicrophoneRow(store: store)
                Divider().overlay(Theme.Palette.hairline).padding(.leading, 44)
                HotkeyRow(store: store)
            }
            .popoverCard()
            PermissionsSection()
            HistorySection(items: Array(state.history.prefix(5)), history: history)
            Rectangle().fill(Theme.Palette.hairline).frame(height: 1)
            HStack(spacing: Theme.Spacing.s) {
                PillButton("Open Yappy", kind: .primary) { open(.home) }
                // Out of the way first: Yappy Dive works in the app behind this window.
                if store.prefs.diveEnabled {
                    PillButton(state.phase == .diving ? "End Dive" : "Yappy Dive") { dismiss(); toggleDive() }
                }
                Spacer(minLength: 0)
                FooterLink("Settings…") { openSettings() }
                    .keyboardShortcut(",")
                FooterLink("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(Theme.Spacing.l)
        .frame(width: Theme.Size.popoverWidth)
        .background(Theme.Palette.canvas)
        .preferredColorScheme(store.prefs.theme.colorScheme)
    }

    private func open(_ page: MainPage) {
        navigation.page = page
        openWindow(id: WindowID.main)
        NSApp.activate()
    }

    private func openSettings() {
        navigation.isSettingsOpen = true
        openWindow(id: WindowID.main)
        NSApp.activate()
    }
}

extension View {
    /// A raised card on the popover's canvas.
    fileprivate func popoverCard() -> some View {
        background(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).fill(Theme.Palette.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.Palette.hairline))
    }
}

private struct FooterLink: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .lineLimit(1)
            .fixedSize()
            .font(Theme.Typography.caption)
            .foregroundStyle(hovering ? Theme.Palette.ink : Theme.Palette.inkSecondary)
            .onHover { hovering = $0 }
    }
}

/// A leading symbol on a soft square, shared by the card rows.
private struct RowSymbol: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.Palette.accent)
            .frame(width: 24, height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.Palette.accentSoft))
    }
}

/// The input to dictate from, one click away. Auto-detect follows System Settings › Sound.
/// A menu with a one-line label in the room the row leaves: picking a device never resizes the
/// popover, and a long name is cut short instead of pushing the row around.
struct MicrophoneRow: View {
    @Bindable var store: PreferencesStore
    @State private var devices: [AudioInputDevice] = []
    @State private var defaultName: String?
    /// Stands in for Core Audio in UI snapshots.
    @MainActor static var preview: (devices: [AudioInputDevice], defaultName: String?)?

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            RowSymbol(name: "mic.fill")
            Text("Microphone").font(Theme.Typography.body).fixedSize()
            Spacer(minLength: Theme.Spacing.s)
            Menu {
                Picker("Microphone", selection: $store.prefs.microphoneUID) {
                    Text(autoLabel).tag(String?.none)
                    if !devices.isEmpty { Divider() }
                    ForEach(devices) { Text($0.name).tag(Optional($0.uid)) }
                    if let uid = store.prefs.microphoneUID, !devices.contains(where: { $0.uid == uid }) {
                        Text("Disconnected device").tag(Optional(uid))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Text(current)
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Palette.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .layoutPriority(-1)  // the row's width is fixed; the name takes what's left
            .help(current)
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .task { await load() }
    }

    /// What's chosen, as the row shows it.
    private var current: String {
        guard let uid = store.prefs.microphoneUID else { return autoLabel }
        return devices.first { $0.uid == uid }?.name ?? (devices.isEmpty ? "…" : "Disconnected device")
    }

    private var autoLabel: String { defaultName.map { "Auto · \($0)" } ?? "Auto-detect" }

    /// Core Audio off the main thread: a slow device (Bluetooth waking up) can't hold up the popover.
    private func load() async {
        if let preview = Self.preview { (devices, defaultName) = preview; return }
        let (found, name) = await Task.detached(priority: .userInitiated) {
            (AudioDevices.inputs(), AudioDevices.defaultInputName())
        }.value
        devices = found
        defaultName = name
    }
}

/// "Hold or tap Left ⌥" with the on/off switch.
private struct HotkeyRow: View {
    @Bindable var store: PreferencesStore

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            RowSymbol(name: "keyboard")
            Text(store.prefs.hotkeyEnabled ? store.prefs.hotkeyLabel : "Push to talk is off")
                .font(Theme.Typography.body)
                .foregroundStyle(store.prefs.hotkeyEnabled ? Theme.Palette.ink : Theme.Palette.inkSecondary)
            Spacer()
            Toggle("Push to talk", isOn: $store.prefs.hotkeyEnabled)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .tint(Theme.Palette.accent)
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
    }
}

private struct Header: View {
    let state: AppState

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            BrandMark(size: 26, style: .tile)
            Text("Yappy").font(Theme.Typography.brand)
            Spacer()
            if let update = state.update {
                UpdateLine(version: update)
            } else {
                StatusDot(phase: state.phase, model: state.model)
            }
        }
    }
}

private struct StatusDot: View {
    let phase: AppState.Phase
    let model: AppState.ModelStatus

    var body: some View {
        let (label, color) = status
        HStack(spacing: Theme.Spacing.xs) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.inkSecondary)
        }
        .padding(.horizontal, Theme.Spacing.s)
        .padding(.vertical, Theme.Spacing.xs)
        .background(Capsule().fill(Theme.Palette.wash))
        .animation(Theme.Motion.fade, value: label)
    }

    private var status: (String, Color) {
        switch (phase, model) {
        case (.listening, _): ("Listening", Theme.Palette.live)
        case (.transcribing, _): ("Transcribing", Theme.Palette.coral)
        case (.diving, _): ("Yappy Dive", Theme.Palette.live)
        case (.error, _): ("Error", Theme.Palette.warning)
        case (_, .loading): ("Loading", Theme.Palette.warning)
        case (_, .missing): ("No model", Theme.Palette.warning)
        case (_, .failed): ("No model", Theme.Palette.warning)
        default: ("Ready", Theme.Palette.success)
        }
    }
}

/// Shown only while something is missing; the Settings page always lists both.
private struct PermissionsSection: View {
    @State private var granted: [Permission: Bool] = [:]

    var body: some View {
        let missing = Permission.allCases.filter { granted[$0] == false }
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            if !missing.isEmpty {
                MetricEyebrow("Permissions")
                VStack(spacing: 0) {
                    ForEach(missing) { PermissionRow(permission: $0, isGranted: false) }
                }
                .popoverCard()
            }
        }
        .pollingPermissions($granted)
    }
}


private struct HistorySection: View {
    let items: [AppState.Dictation]
    let history: HistoryController

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            MetricEyebrow("Recent")
            if items.isEmpty {
                Text("Hold the hotkey, speak, let go.")
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Palette.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.Spacing.m)
                    .popoverCard()
            } else {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        HistoryRow(item: item, history: history)
                        if item.id != items.last?.id {
                            Rectangle().fill(Theme.Palette.hairline).frame(height: 1).padding(.leading, 34)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                .popoverCard()
            }
        }
        .animation(Theme.Motion.enter, value: items)
    }
}

/// Click anywhere to copy; hover for play, copy and delete.
private struct HistoryRow: View {
    let item: AppState.Dictation
    let history: HistoryController
    @State private var hovering = false

    private var editing: Bool { history.editingID == item.id }

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: item.isCommand ? "command" : "text.cursor")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(item.isCommand ? AnyShapeStyle(Theme.Palette.accent) : AnyShapeStyle(Theme.Palette.inkSecondary))
                .frame(width: 14)
            if editing {
                HistoryFixField(item: item, history: history)
            } else {
                Text(item.text)
                    .font(Theme.Typography.body)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HistoryRowTrailing(item: item, history: history, hovering: hovering, size: 22)
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .frame(minHeight: 38)
        .background(hovering && item.canCopy && !editing ? Theme.Palette.wash : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { if !editing { history.copy(item) } }
        .help(item.canCopy ? "Click to copy" : "")
        .accessibilityAddTraits(item.canCopy ? .isButton : [])
    }
}
