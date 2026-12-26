import AppKit
import SwiftUI

/// Settings as a floating modal over the window: its own section list on the left, grouped rows on
/// the right. Every change applies immediately; Esc or a click outside closes it.
struct SettingsModal: View {
    let onClose: () -> Void
    @Environment(Navigation.self) private var navigation

    var body: some View {
        @Bindable var navigation = navigation
        HStack(spacing: 0) {
            SectionList(selection: $navigation.settingsSection)
            Rectangle().fill(Theme.Palette.hairline).frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    Text(navigation.settingsSection.title).font(Theme.Typography.modalTitle)
                    switch navigation.settingsSection {
                    case .general: GeneralSettings()
                    case .privacy: PrivacySettings()
                    case .advanced: AdvancedSettings()
                    }
                }
                .padding(.horizontal, 40)
                .padding(.vertical, 36)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollContentBackground(.hidden)
            .id(navigation.settingsSection)  // each section starts at the top
        }
        .frame(maxWidth: 820, maxHeight: 600)
        .background(Theme.Palette.canvas)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.modal, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.modal, style: .continuous).strokeBorder(Theme.Palette.hairline))
        .overlay(alignment: .topTrailing) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.Palette.inkSecondary)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Theme.Palette.row))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Close")
            .padding(14)
        }
        .shadow(color: .black.opacity(0.35), radius: 40, y: 18)
    }
}

private struct SectionList: View {
    @Binding var selection: SettingsSection

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            MetricEyebrow("Settings")
                .padding(.horizontal, 10)
                .padding(.bottom, Theme.Spacing.s)
            ForEach(SettingsSection.allCases) { section in
                Button { selection = section } label: {
                    Label {
                        Text(section.title)
                    } icon: {
                        Image(systemName: section.symbol).frame(width: 20)  // labels line up whatever the glyph's width
                    }
                        .font(Theme.Typography.body)
                        .foregroundStyle(selection == section ? Theme.Palette.ink : Theme.Palette.inkSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous)
                            .fill(selection == section ? Theme.Palette.row : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            HStack {
                Text("Yappy \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")")
                Spacer()
                Image(systemName: "lock.shield").help("Everything runs on this Mac")
            }
            .font(Theme.Typography.caption)
            .foregroundStyle(Theme.Palette.inkTertiary)
            .padding(.horizontal, 10)
            VStack(alignment: .leading, spacing: 2) {
                Text("© 2026 Buddhsen Tripathi")
                Link("Free software, GPL-3.0", destination: URL(string: "https://github.com/buddhsen-tripathi/yappy/blob/main/NOTICE")!)
                    .help("You can share and change it under the same licence. It comes with no warranty.")
            }
            .font(Theme.Typography.caption)
            .foregroundStyle(Theme.Palette.inkTertiary)
            .tint(Theme.Palette.inkTertiary)
            .padding(.horizontal, 10)
            .padding(.top, 4)
        }
        .padding(.horizontal, 10)
        .padding(.top, 24)
        .padding(.bottom, 16)
        .frame(width: 210)
        .background(Theme.Palette.rail)
    }
}

// MARK: General

private struct GeneralSettings: View {
    @Environment(PreferencesStore.self) private var store
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @State private var devices: [AudioInputDevice] = []
    @State private var editingShortcut = false
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var granted: [Permission: Bool] = [:]
    @State private var problem: String?

    /// "Yappy 0.1.3 is available", or this version and whether it's current.
    private var updateStatus: String {
        let current = UpdateCheck.current.map { "Yappy \($0)" } ?? "Development build"
        if let update = state.update { return "Yappy \(update) is available" }
        return store.prefs.checkForUpdates && state.updateCheckedAt != nil ? "\(current) · up to date" : current
    }

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 26) {
            SettingsGroup {
                SettingsRow("Shortcut", subtitle: shortcut) {
                    PillButton("Change") { editingShortcut = true }
                        .popover(isPresented: $editingShortcut, arrowEdge: .bottom) { ShortcutEditor() }
                }
                SettingsRow("Microphone") {
                    Picker("Microphone", selection: $store.prefs.microphoneUID) {
                        Text(AudioDevices.defaultInputName().map { "System default · \($0)" } ?? "System default")
                            .tag(String?.none)
                        if !devices.isEmpty { Divider() }
                        ForEach(devices) { Text($0.name).tag(Optional($0.uid)) }
                        if let uid = store.prefs.microphoneUID, !devices.contains(where: { $0.uid == uid }) {
                            Text("Disconnected device").tag(Optional(uid))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }
                SettingsRow("Languages", subtitle: languages) {
                    Menu("Edit") {
                        ForEach(SpokenLanguage.all) { language in
                            Toggle(language.name, isOn: Binding(
                                get: { store.prefs.languages.contains(language.code) },
                                set: { on in
                                    store.prefs.languages.removeAll { $0 == language.code }
                                    if on { store.prefs.languages.append(language.code) }
                                }))
                        }
                    }
                    .fixedSize()
                }
                SettingsRow("Search results", subtitle: store.prefs.searchInNotch
                             ? "Sends what you search to heyyappy.com" : "Opens your browser") {
                    Picker("Search results", selection: $store.prefs.searchInNotch) {
                        Text("Browser").tag(false)
                        Text("Notch").tag(true)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsRow("Launch at login") {
                    Toggle("Launch at login", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin)).labelsHidden()
                }
                SettingsRow("Check for updates", subtitle: updateStatus) {
                    HStack(spacing: Theme.Spacing.s) {
                        if state.update != nil {
                            PillButton("Download", kind: .primary) { NSWorkspace.shared.open(UpdateCheck.download) }
                        }
                        Toggle("Check for updates", isOn: $store.prefs.checkForUpdates).labelsHidden()
                    }
                }
            }
            SettingsGroup(title: "Look and sound") {
                SettingsRow("Show in the notch") {
                    Toggle("Show in the notch", isOn: $store.prefs.useNotch).labelsHidden()
                }
                SettingsRow("Keep the pill on screen") {
                    Toggle("Keep the pill on screen", isOn: $store.prefs.showPillAlways).labelsHidden()
                }
                SettingsRow("Show in Dock") {
                    Toggle("Show in Dock", isOn: $store.prefs.showInDock).labelsHidden()
                }
                SettingsRow("Theme") {
                    Picker("Theme", selection: $store.prefs.theme) {
                        ForEach(Preferences.AppTheme.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsRow("Sounds") {
                    Toggle("Sounds", isOn: $store.prefs.playSounds).labelsHidden()
                }
                SettingsRow("Mute other audio while listening") {
                    Toggle("Mute other audio while listening", isOn: $store.prefs.muteWhileDictating).labelsHidden()
                }
            }
            SettingsGroup(title: "Permissions") {
                ForEach(Permission.allCases) { PermissionRow(permission: $0, isGranted: granted[$0] ?? false) }
            }
            PillButton("Show the welcome guide") { openWindow(id: WindowID.welcome) }
        }
        .onChange(of: store.prefs.checkForUpdates) { _, on in
            if on { Task { await UpdateCheck.run(state) } } else { state.update = nil }
        }
        .toggleStyle(.switch)
        .pollingPermissions($granted)
        .onAppear { devices = AudioDevices.inputs() }
        .alert("Couldn't change that", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    private var shortcut: String {
        guard store.prefs.hotkeyEnabled else { return "Off" }
        return store.prefs.tapForHandsFree ? "Hold or tap \(store.prefs.hotkey.label)" : "Hold \(store.prefs.hotkey.label)"
    }

    private var languages: String {
        (["English"] + store.prefs.languages.compactMap { SpokenLanguage.byCode[$0]?.name }).formatted(.list(type: .and))
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LoginItem.setEnabled(enabled)
        } catch {
            problem = error.localizedDescription
        }
        launchAtLogin = LoginItem.isEnabled
    }
}

/// The key, the mode, and the off switch, in a popover under "Change".
private struct ShortcutEditor: View {
    @Environment(PreferencesStore.self) private var store

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Picker("Key", selection: $store.prefs.hotkey) {
                ForEach(HotkeyMonitor.Trigger.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Toggle("Tap for hands-free", isOn: $store.prefs.tapForHandsFree)
            Toggle("On", isOn: $store.prefs.hotkeyEnabled)
            if store.prefs.hotkey == .fn {
                Text("Set System Settings › Keyboard › “Press 🌐 key to” to Do Nothing.")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
        .padding(Theme.Spacing.l)
        .frame(width: 300)
    }
}

// MARK: Privacy

private struct PrivacySettings: View {
    @Environment(AppState.self) private var state
    @Environment(PreferencesStore.self) private var store
    @Environment(StatsStore.self) private var stats
    @Environment(HistoryController.self) private var history
    @State private var confirmingClear = false
    @State private var confirmingClearClips = false
    @State private var confirmingClearCorrections = false
    @State private var correctionCount = 0
    @State private var clipUsage = (count: 0, bytes: 0)

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 26) {
            HStack(spacing: Theme.Spacing.s) {
                Image(systemName: "lock.shield").foregroundStyle(Theme.Palette.accent)
                Text("Your voice stays on this Mac.").font(Theme.Typography.title)
                Spacer()
                Link("How it works", destination: URL(string: "https://heyyappy.com/privacy")!)
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Palette.accent)
            }
            SettingsGroup {
                SettingsRow("Keep insights", subtitle: "Counts only, never your words") {
                    Toggle("Keep insights", isOn: $store.prefs.keepStats).labelsHidden()
                }
                SettingsRow("Keep recordings") {
                    Picker("Keep recordings", selection: keptClips) {
                        Text("Off").tag(0)
                        Text("Last \(ClipStore.limit)").tag(ClipStore.limit)
                        Text("All").tag(Int.max)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsRow("Learn from your fixes") {
                    Toggle("Learn from your fixes", isOn: $store.prefs.learnFromEdits).labelsHidden()
                }
                SettingsRow("Let “Yappy, …” see the window and selection") {
                    Toggle("Share window and selection", isOn: $store.prefs.shareFocusContext).labelsHidden()
                }
            }
            SettingsGroup(title: "Yappy Dive (experimental)") {
                switch state.diveDownload {
                case .running(let done, let total):
                    SettingsRow("Downloading Gemma · \(100 * done / total)%", subtitle: "You can close Settings while it downloads.") {
                        PillButton("Pause") { state.pauseDiveDownload() }
                    }
                case .failed(let reason):
                    SettingsRow("Couldn't download Gemma", subtitle: reason) {
                        PillButton("Try again") { state.requestDiveDownload() }
                    }
                case nil:
                    if Gemma.file == nil {
                        SettingsRow("Get the Dive model", subtitle: "Gemma 4 E2B from Hugging Face. Runs on your Mac. You can enable Dive after download.") {
                            PillButton("Download 3.35 GB") { state.requestDiveDownload() }
                        }
                    } else {
                        SettingsRow("Enable Yappy Dive", subtitle: store.prefs.shareFocusContext
                                    ? "Say “Yappy Dive” to keep listening and control apps. It can click without asking. Esc ends Dive."
                                    : "Turn on window and selection sharing above to use Dive.") {
                            Toggle("Enable Yappy Dive", isOn: $store.prefs.diveEnabled).labelsHidden()
                                .disabled(!store.prefs.shareFocusContext && !store.prefs.diveEnabled)
                        }
                    }
                }
            }
            SettingsGroup(title: "Saved on this Mac") {
                SettingsRow("Insights", subtitle: stats.records.isEmpty ? "None" : stats.records.count.counted("dictation")) {
                    PillButton("Clear…", kind: .destructive) { confirmingClear = true }.disabled(stats.records.isEmpty)
                }
                SettingsRow("Recordings", subtitle: clipSummary) {
                    PillButton("Clear…", kind: .destructive) { confirmingClearClips = true }.disabled(clipUsage.count == 0)
                }
                SettingsRow("Fixes", subtitle: correctionCount == 0 ? "None" : correctionCount.counted("fix", "fixes")) {
                    PillButton("Clear…", kind: .destructive) { confirmingClearCorrections = true }.disabled(correctionCount == 0)
                }
                SettingsRow("Folder") {
                    PillButton("Show in Finder") { reveal(store.url.deletingLastPathComponent().path(percentEncoded: false)) }
                }
            }
        }
        .toggleStyle(.switch)
        .confirmationDialog("Clear all insights?", isPresented: $confirmingClear) {
            Button("Clear Insights", role: .destructive) { stats.clear() }
        } message: {
            Text("Your word counts, streak and app usage start over.")
        }
        .confirmationDialog("Delete all recordings?", isPresented: $confirmingClearClips) {
            Button("Delete Recordings", role: .destructive) {
                history.clearClips()
                refreshClips()
            }
        } message: {
            Text("Your history stays, without audio.")
        }
        .confirmationDialog("Delete all saved fixes?", isPresented: $confirmingClearCorrections) {
            Button("Delete Fixes", role: .destructive) {
                history.learner.clearLog()
                correctionCount = 0
            }
        } message: {
            Text("Words already learned stay in your vocabulary.")
        }
        .onAppear {
            refreshClips()
            correctionCount = history.learner.loggedCount
        }
        .onChange(of: store.prefs.keepClips) { refreshClips() }
        .onChange(of: store.prefs.keepAllClips) { refreshClips() }
    }

    /// Off, the last `ClipStore.limit`, or all of them.
    private var keptClips: Binding<Int> {
        Binding {
            store.prefs.keepClips ? (store.prefs.keepAllClips ? .max : ClipStore.limit) : 0
        } set: { kept in
            store.prefs.keepClips = kept > 0
            store.prefs.keepAllClips = kept == .max
        }
    }

    private var clipSummary: String {
        guard clipUsage.count > 0 else { return "None" }
        return "\(clipUsage.count.counted("recording")) · \(clipUsage.bytes.formatted(.byteCount(style: .file)))"
    }

    private func refreshClips() {
        clipUsage = history.clips.usage()
    }
}

// MARK: Advanced

private struct AdvancedSettings: View {
    @Environment(AppState.self) private var state
    @Environment(PreferencesStore.self) private var store
    @State private var problem: String?

    var body: some View {
        @Bindable var store = store
        SettingsGroup(title: "Speech model") {
            SettingsRow(modelName, subtitle: modelStatus) {
                HStack(spacing: Theme.Spacing.s) {
                    if store.prefs.modelPath != nil { PillButton("Use Default") { store.prefs.modelPath = nil } }
                    PillButton("Show in Finder") { reveal(state.modelPath) }.disabled(state.modelPath == nil)
                    PillButton("Choose…", action: chooseModel)
                }
            }
            if state.model == .missing || state.download != nil {
                HStack { Spacer(); ModelSetup(); Spacer() }.padding(.vertical, Theme.Spacing.s)
            }
        }
        .alert("Couldn't use that folder", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    private var modelName: String {
        if case .ready(let name, _) = state.model { return name.replacingOccurrences(of: "-coreml", with: "") }
        return "Speech model"
    }

    private var modelStatus: String {
        switch state.model {
        case .loading(let what): what
        case .ready: state.memoryMB > 0 ? "Ready · \(state.memoryMB) MB" : "Ready"
        case .missing: "Not downloaded"
        case .failed(let why): why
        }
    }

    private func chooseModel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use Model"
        panel.message = "Choose an exported Yappy CoreML model folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            _ = try ModelBundle(url: url)
            store.prefs.modelPath = url.path(percentEncoded: false)
        } catch {
            problem = error.localizedDescription
        }
    }
}

@MainActor
private func reveal(_ path: String?) {
    guard let path else { return }
    let url = URL(filePath: path)
    if FileManager.default.fileExists(atPath: path) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    } else {
        NSWorkspace.shared.open(url.deletingLastPathComponent())
    }
}
