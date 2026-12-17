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
                    case .system: SystemSettings()
                    case .localContext: LocalContextSettings()
                    case .privacy: PrivacySettings()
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
    @Environment(\.openWindow) private var openWindow
    @State private var devices: [AudioInputDevice] = []
    @State private var editingShortcut = false

    var body: some View {
        @Bindable var store = store
        SettingsGroup {
            SettingsRow("Shortcut", subtitle: store.prefs.hotkeyEnabled ? store.prefs.hotkeyDetail : "Push to talk is off.") {
                PillButton("Change") { editingShortcut = true }
                    .popover(isPresented: $editingShortcut, arrowEdge: .bottom) { ShortcutEditor() }
            }
            SettingsRow("Microphone", subtitle: microphoneName) {
                Picker("Microphone", selection: $store.prefs.microphoneUID) {
                    Text("Auto-detect").tag(String?.none)
                    if !devices.isEmpty { Divider() }
                    ForEach(devices) { Text($0.name).tag(Optional($0.uid)) }
                    if let uid = store.prefs.microphoneUID, !devices.contains(where: { $0.uid == uid }) {
                        Text("Disconnected device").tag(Optional(uid))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 220)
            }
            SettingsRow("Theme") {
                Picker("Theme", selection: $store.prefs.theme) {
                    ForEach(Preferences.AppTheme.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsRow("Welcome guide", subtitle: "Walk through permissions and a first dictation again.") {
                PillButton("Show") { openWindow(id: WindowID.welcome) }
            }
        }
        .onAppear { devices = AudioDevices.inputs() }
    }

    private var microphoneName: String {
        if let uid = store.prefs.microphoneUID {
            return devices.first { $0.uid == uid }?.name ?? "Disconnected device"
        }
        return AudioDevices.defaultInputName().map { "Follows the system: \($0)" } ?? "No microphone found"
    }
}

/// The key, the mode, and the off switch, in a popover under "Change".
private struct ShortcutEditor: View {
    @Environment(PreferencesStore.self) private var store

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            MetricEyebrow("Key")
            Picker("Key", selection: $store.prefs.hotkey) {
                ForEach(HotkeyMonitor.Trigger.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Toggle(isOn: $store.prefs.tapForHandsFree) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tap for hands-free")
                    Text("Tap to start, tap again to finish. Esc cancels.")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.Palette.inkSecondary)
                }
            }
            .toggleStyle(.switch)
            Toggle("Push to talk", isOn: $store.prefs.hotkeyEnabled)
                .toggleStyle(.switch)
            Text(note)
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.Palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Theme.Spacing.l)
        .frame(width: 300)
    }

    private var note: String {
        var text = "Pressing the key with another key (like ⌥E) is left alone."
        if store.prefs.hotkey == .fn { text += " Set System Settings › Keyboard › “Press 🌐 key to” to Do Nothing." }
        return text
    }
}

// MARK: System

private struct SystemSettings: View {
    @Environment(PreferencesStore.self) private var store
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var granted: [Permission: Bool] = [:]
    @State private var problem: String?

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 26) {
            SettingsGroup(title: "App") {
                SettingsRow("Launch at login") {
                    Toggle("Launch at login", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin)).labelsHidden()
                }
                SettingsRow("Show Yappy in the notch", subtitle: "On a MacBook screen, Yappy grows out of the camera notch.") {
                    Toggle("Show Yappy in the notch", isOn: $store.prefs.useNotch).labelsHidden()
                }
                SettingsRow("Show pill at all times", subtitle: "On screens without a notch, a small bar rests at the bottom between dictations.") {
                    Toggle("Show pill at all times", isOn: $store.prefs.showPillAlways).labelsHidden()
                }
                SettingsRow("Show in Dock", subtitle: "Otherwise Yappy lives in the menu bar and joins the Dock only while this window is open.") {
                    Toggle("Show in Dock", isOn: $store.prefs.showInDock).labelsHidden()
                }
            }
            SettingsGroup(title: "Sound") {
                SettingsRow("Dictation sounds", subtitle: "A soft tick when listening starts and stops.") {
                    Toggle("Dictation sounds", isOn: $store.prefs.playSounds).labelsHidden()
                }
                SettingsRow("Mute system audio while dictating", subtitle: "Silences music and videos while you speak, then turns them back on.") {
                    Toggle("Mute system audio while dictating", isOn: $store.prefs.muteWhileDictating).labelsHidden()
                }
            }
            SettingsGroup(title: "Permissions") {
                ForEach(Permission.allCases) { PermissionRow(permission: $0, isGranted: granted[$0] ?? false) }
            }
        }
        .toggleStyle(.switch)
        .pollingPermissions($granted)
        .alert("Couldn't change that", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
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

// MARK: Local context

private struct LocalContextSettings: View {
    @Environment(AppState.self) private var state
    @Environment(PreferencesStore.self) private var store
    @State private var problem: String?

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 26) {
            SettingsGroup(title: "Speech model") {
                SettingsRow("Model bundle", subtitle: state.modelPath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Not loaded") {
                    ModelStatusLine(model: state.model).fixedSize()
                }
                if state.model == .missing || state.download != nil {
                    HStack { Spacer(); ModelSetup(); Spacer() }.padding(.vertical, Theme.Spacing.s)
                }
                SettingsRow("Memory", subtitle: "Yappy's own memory. Weights on the Neural Engine are not counted.") {
                    Text(state.memoryMB > 0 ? "\(state.memoryMB) MB" : "–").font(Theme.Typography.metric)
                }
                SettingsRow("Model folder") {
                    HStack(spacing: Theme.Spacing.s) {
                        if store.prefs.modelPath != nil { PillButton("Use Default") { store.prefs.modelPath = nil } }
                        PillButton("Show in Finder") { reveal(state.modelPath) }.disabled(state.modelPath == nil)
                        PillButton("Choose…", action: chooseModel)
                    }
                }
            }
            SettingsGroup(title: "Languages") {
                SettingsRow("English", subtitle: "Always on. Yappy is tuned for English.") {
                    Image(systemName: "checkmark").foregroundStyle(Theme.Palette.inkSecondary)
                }
                ForEach(store.prefs.languages, id: \.self) { code in
                    if let language = SpokenLanguage.byCode[code] {
                        SettingsRow(language.name, subtitle: "Recognized as you speak it, without fine-tuning. Commands stay in English.") {
                            PillButton("Remove") { store.prefs.languages.removeAll { $0 == code } }
                        }
                    }
                }
                SettingsRow("Add a language", subtitle: "For the other languages you dictate in. Yappy picks the language as you speak.") {
                    Menu("Add…") {
                        ForEach(SpokenLanguage.all.filter { !store.prefs.languages.contains($0.code) }) { language in
                            Button(language.name) { store.prefs.languages.append(language.code) }
                        }
                    }
                    .fixedSize()
                    .disabled(store.prefs.languages.count == SpokenLanguage.all.count)
                }
            }
            SettingsGroup(title: "Context") {
                SettingsRow("Share window and selection with the assistant",
                            subtitle: "When you ask “Yappy, …”, the on-device model sees the window title and selected text. Read on this Mac only, when you ask.") {
                    Toggle("Share window and selection", isOn: $store.prefs.shareFocusContext).labelsHidden()
                }
            }
        }
        .toggleStyle(.switch)
        .alert("Couldn't use that folder", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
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

// MARK: Privacy

private struct PrivacySettings: View {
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
            HStack(alignment: .top, spacing: Theme.Spacing.l) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 22))
                    .foregroundStyle(Theme.Palette.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Everything stays on this Mac").font(Theme.Typography.heading)
                    Text("Audio is transcribed by the on-device model. Recent clips and your fixes, if you keep them, stay in a folder on this Mac. Yappy never sends audio, text or numbers anywhere. Its only connection is downloading the speech model from heyyappy.com, once, when you ask.")
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.bento, style: .continuous).fill(Theme.Palette.accentSoft))

            SettingsGroup(title: "Insights") {
                SettingsRow("Keep insights", subtitle: "Counts only: words, timing and which app. Never what you said.") {
                    Toggle("Keep insights", isOn: $store.prefs.keepStats).labelsHidden()
                }
                SettingsRow("Insights data", subtitle: "\(stats.records.count.formatted()) dictations in stats.json") {
                    HStack(spacing: Theme.Spacing.s) {
                        PillButton("Show in Finder") { reveal(stats.url.path(percentEncoded: false)) }
                        PillButton("Clear…", kind: .destructive) { confirmingClear = true }
                            .disabled(stats.records.isEmpty)
                    }
                }
            }
            SettingsGroup(title: "Recent audio") {
                SettingsRow("Keep recent audio clips", subtitle: "The last \(ClipStore.limit) dictations, to replay them and learn from your fixes.") {
                    Toggle("Keep recent audio clips", isOn: $store.prefs.keepClips).labelsHidden()
                }
                SettingsRow("Clips", subtitle: clipSummary) {
                    HStack(spacing: Theme.Spacing.s) {
                        PillButton("Show in Finder") { reveal(history.clips.directory.path(percentEncoded: false)) }
                        PillButton("Clear clips…", kind: .destructive) { confirmingClearClips = true }
                            .disabled(clipUsage.count == 0)
                    }
                }
            }
            SettingsGroup(title: "Learning") {
                SettingsRow("Learn from quick fixes", subtitle: "5 seconds after a dictation lands, Yappy reads that field once. A word or two you fixed joins your vocabulary. Fix on a history row always teaches.") {
                    Toggle("Learn from quick fixes", isOn: $store.prefs.learnFromEdits).labelsHidden()
                }
            }
            SettingsGroup(title: "Files") {
                SettingsRow("Preferences", subtitle: "Vocabulary, commands and settings, as JSON.") {
                    PillButton("Show in Finder") { reveal(store.url.path(percentEncoded: false)) }
                }
                SettingsRow("Corrections", subtitle: correctionCount == 0 ? "No fixes saved." : "\(correctionCount.counted("fix", "fixes")): each dictation before and after you fixed it, in corrections.jsonl.") {
                    HStack(spacing: Theme.Spacing.s) {
                        PillButton("Show in Finder") { reveal(history.learner.logURL.path(percentEncoded: false)) }
                        PillButton("Clear…", kind: .destructive) { confirmingClearCorrections = true }
                            .disabled(correctionCount == 0)
                    }
                }
            }
        }
        .toggleStyle(.switch)
        .confirmationDialog("Clear all insights?", isPresented: $confirmingClear) {
            Button("Clear Insights", role: .destructive) { stats.clear() }
        } message: {
            Text("Your word counts, streak and app usage start over. This can't be undone.")
        }
        .confirmationDialog("Delete all audio clips?", isPresented: $confirmingClearClips) {
            Button("Delete Clips", role: .destructive) {
                history.clearClips()
                refreshClips()
            }
        } message: {
            Text("Recent dictations stay in your history but can no longer be played.")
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
    }

    private var clipSummary: String {
        guard clipUsage.count > 0 else { return "No clips saved." }
        return "\(clipUsage.count.counted("clip")) · \(clipUsage.bytes.formatted(.byteCount(style: .file)))"
    }

    private func refreshClips() {
        clipUsage = history.clips.usage()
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
