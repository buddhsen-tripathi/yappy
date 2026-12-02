import AppKit
import SwiftUI

/// The menu bar window: status, model, permissions, recent dictations and the hotkey.
struct MenuBarPopover: View {
    @Bindable var state: AppState
    let onHotkeyChange: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            Header(state: state)
            ModelCard(model: state.model, memoryMB: state.memoryMB)
            PermissionsSection()
            HistorySection(history: state.history)
            HotkeySection(state: state, onChange: onHotkeyChange)
            Divider().opacity(0.5)
            HStack {
                Text("Milestone 1 · on-device").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.inkSecondary)
                Spacer()
                Button("Quit Yappy") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
                    .buttonStyle(.plain)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Palette.inkSecondary)
            }
        }
        .padding(Theme.Spacing.l)
        .frame(width: Theme.Size.popoverWidth)
    }
}

/// Small-caps section title.
private struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text).font(Theme.Typography.label).foregroundStyle(Theme.Palette.inkSecondary)
    }
}

private struct Header: View {
    let state: AppState

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            BrandMark(size: 26)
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
        case (.transcribing, _): ("Transcribing", Theme.Palette.magenta)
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
                .foregroundStyle(Theme.Palette.brand)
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

private struct PermissionsSection: View {
    @State private var granted: [Permission: Bool] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            SectionTitle(text: "Permissions")
            ForEach(Permission.allCases) { permission in
                PermissionRow(permission: permission, isGranted: granted[permission] ?? false)
            }
        }
        // Permissions have no change notifications; re-read them while the menu is open.
        .task {
            while !Task.isCancelled {
                granted = Dictionary(uniqueKeysWithValues: Permission.allCases.map { ($0, $0.isGranted) })
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

private struct PermissionRow: View {
    let permission: Permission
    let isGranted: Bool

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: permission.symbol)
                .frame(width: 18)
                .foregroundStyle(isGranted ? Theme.Palette.success : Theme.Palette.warning)
            VStack(alignment: .leading, spacing: 1) {
                Text(permission.title).font(Theme.Typography.body)
                Text(permission.purpose).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.inkSecondary)
            }
            Spacer()
            if isGranted {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.Palette.success)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Button("Grant") { Task { await permission.request() } }
                    .buttonStyle(BrandButtonStyle())
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(Theme.Motion.pop, value: isGranted)
    }
}

private struct HistorySection: View {
    let history: [AppState.Dictation]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            SectionTitle(text: "Recent")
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
                .foregroundStyle(item.isCommand ? AnyShapeStyle(Theme.Palette.brand) : AnyShapeStyle(Theme.Palette.inkSecondary))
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

private struct HotkeySection: View {
    @Bindable var state: AppState
    let onChange: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            SectionTitle(text: "Push to talk")
            HStack {
                Picker("Hotkey", selection: $state.hotkey) {
                    ForEach(HotkeyMonitor.Trigger.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 190)
                .disabled(!state.hotkeyEnabled)
                Spacer()
                Toggle("Enabled", isOn: $state.hotkeyEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .tint(Theme.Palette.ember)
            }
            if state.hotkey == .y {
                Text("Hold Y to talk. A quick tap still types y.")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Palette.inkSecondary)
            } else if state.hotkey == .fn {
                Text("Set System Settings › Keyboard › “Press 🌐 key to” to Do Nothing.")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: state.hotkey) { onChange() }
        .onChange(of: state.hotkeyEnabled) { onChange() }
    }
}

/// A small filled capsule in the brand gradient.
struct BrandButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Typography.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.xs)
            .background(Capsule().fill(Theme.Palette.brand))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(Theme.Motion.pop, value: configuration.isPressed)
    }
}
