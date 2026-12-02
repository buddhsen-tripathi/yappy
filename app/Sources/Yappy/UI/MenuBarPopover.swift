import AppKit
import SwiftUI

/// The menu bar window: status, model, missing permissions, recent dictations, and the way into
/// the full Yappy window.
struct MenuBarPopover: View {
    let state: AppState
    @Bindable var store: PreferencesStore
    let navigation: Navigation
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            Header(state: state)
            ModelCard(model: state.model, memoryMB: state.memoryMB)
            PermissionsSection()
            HistorySection(history: Array(state.history.prefix(5)))
            HotkeyHint(store: store)
            Divider().opacity(0.5)
            HStack(spacing: Theme.Spacing.m) {
                PillButton("Open Yappy", kind: .primary) { open(.home) }
                Button("Settings…") { openSettings() }
                    .keyboardShortcut(",")
                    .buttonStyle(.plain)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Palette.inkSecondary)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
                    .buttonStyle(.plain)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Palette.inkSecondary)
            }
        }
        .padding(Theme.Spacing.l)
        .frame(width: Theme.Size.popoverWidth)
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

/// "Hold Left ⌥ to talk" with the on/off switch.
private struct HotkeyHint: View {
    @Bindable var store: PreferencesStore

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: "keyboard")
                .foregroundStyle(Theme.Palette.inkSecondary)
            Text(store.prefs.hotkeyEnabled ? store.prefs.hotkeyInstruction : "Push to talk is off")
                .font(Theme.Typography.body)
            Spacer()
            Toggle("Push to talk", isOn: $store.prefs.hotkeyEnabled)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .tint(Theme.Palette.accent)
        }
    }
}

private struct Header: View {
    let state: AppState

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            BrandMark(size: 26, style: .tile)
            Text("Yappy").font(Theme.Typography.brand)
            Spacer()
            StatusDot(phase: state.phase, model: state.model)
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
        case (.error, _): ("Error", Theme.Palette.warning)
        case (_, .loading): ("Loading", Theme.Palette.warning)
        case (_, .failed): ("No model", Theme.Palette.warning)
        default: ("Ready", Theme.Palette.success)
        }
    }
}

private struct ModelCard: View {
    let model: AppState.ModelStatus
    let memoryMB: Int

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: "cpu")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.Palette.accent)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous).fill(Theme.Palette.wash))
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(title).font(Theme.Typography.title).lineLimit(1)
                Text(detail).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.inkSecondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            if memoryMB > 0 {
                Text("\(memoryMB) MB")
                    .font(Theme.Typography.metric)
                    .foregroundStyle(Theme.Palette.inkSecondary)
                    .padding(.horizontal, Theme.Spacing.s)
                    .padding(.vertical, Theme.Spacing.xxs + 1)
                    .background(Capsule().strokeBorder(Theme.Palette.hairline))
                    .help("Process memory (Neural Engine weights are not counted)")
            }
        }
        .padding(Theme.Spacing.m)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).fill(Theme.Palette.wash))
    }

    private var title: String {
        switch model {
        case .loading: "Parakeet · CoreML"
        case .ready(let name, _): name
        case .failed: "Model unavailable"
        }
    }

    private var detail: String {
        switch model {
        case .loading(let what): "\(what)… (first launch compiles for the Neural Engine)"
        case .ready(_, let seconds): "Neural Engine · ready in \(seconds.formatted(.number.precision(.fractionLength(1)))) s"
        case .failed(let why): why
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
                ForEach(missing) { PermissionRow(permission: $0, isGranted: false) }
            }
        }
        .pollingPermissions($granted)
    }
}


private struct HistorySection: View {
    let history: [AppState.Dictation]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            MetricEyebrow("Recent")
            if history.isEmpty {
                Text("Hold the hotkey, speak, let go.")
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Palette.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.Spacing.m)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).fill(Theme.Palette.wash))
            } else {
                VStack(spacing: 0) {
                    ForEach(history) { item in
                        HistoryRow(item: item)
                        if item.id != history.last?.id { Divider().opacity(0.4).padding(.leading, Theme.Spacing.m) }
                    }
                }
                .background(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).fill(Theme.Palette.wash))
            }
        }
        .animation(Theme.Motion.enter, value: history)
    }
}

private struct HistoryRow: View {
    let item: AppState.Dictation

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
            Image(systemName: item.isCommand ? "command" : "text.cursor")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(item.isCommand ? AnyShapeStyle(Theme.Palette.accent) : AnyShapeStyle(Theme.Palette.inkSecondary))
                .frame(width: 14)
            Text(item.text)
                .font(Theme.Typography.body)
                .lineLimit(2)
                .truncationMode(.tail)
                .textSelection(.enabled)
            Spacer(minLength: Theme.Spacing.s)
            Text("\(item.commitMs) ms")
                .font(Theme.Typography.metric)
                .foregroundStyle(Theme.Palette.inkSecondary)
                .help("Release to text in the app")
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
    }
}


