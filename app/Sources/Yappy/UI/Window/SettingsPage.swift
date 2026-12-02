import AppKit
import SwiftUI

struct SettingsPage: View {
    @Environment(AppState.self) private var state
    @Environment(PreferencesStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var devices: [AudioInputDevice] = []
    @State private var granted: [Permission: Bool] = [:]
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var problem: String?

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 0) {
            PageHeader(title: "Settings", subtitle: "Changes apply right away.") { EmptyView() }
                .padding(.horizontal, 30)  // lines up with the grouped form's own inset
                .padding(.top, 28)
                .frame(maxWidth: Theme.Size.pageMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            Form {
                Section {
                    Picker("Key", selection: $store.prefs.hotkey) {
                        ForEach(HotkeyMonitor.Trigger.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Mode", selection: $store.prefs.hotkeyMode) {
                        ForEach(Preferences.HotkeyMode.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Enabled", isOn: $store.prefs.hotkeyEnabled)
                } header: {
                    Text("Push to talk")
                } footer: {
                    Text(hotkeyFooter).foregroundStyle(Theme.Palette.inkSecondary)
                }

                Section("Microphone") {
                    Picker("Input", selection: $store.prefs.microphoneUID) {
                        Text("System default (\(AudioDevices.defaultInputName() ?? "none"))").tag(String?.none)
                        if !devices.isEmpty { Divider() }
                        ForEach(devices) { Text($0.name).tag(Optional($0.uid)) }
                        if let uid = store.prefs.microphoneUID, !devices.contains(where: { $0.uid == uid }) {
                            Text("Disconnected device").tag(Optional(uid))
                        }
                    }
                    Toggle("Play sounds when listening starts and stops", isOn: $store.prefs.playSounds)
                }

                Section {
                    Toggle("English only", isOn: $store.prefs.englishOnly)
                    LabeledContent("Model") {
                        VStack(alignment: .trailing, spacing: Theme.Spacing.xxs) {
                            Text(state.modelPath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Not loaded")
                                .font(Theme.Typography.metric)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                            ModelStatusLine(model: state.model).fixedSize()
                        }
                    }
                    HStack {
                        Spacer()
                        if store.prefs.modelPath != nil {
                            Button("Use Default") { store.prefs.modelPath = nil }
                        }
                        Button("Show in Finder") { reveal(state.modelPath) }
                            .disabled(state.modelPath == nil)
                        Button("Choose Model…", action: chooseModel)
                    }
                } header: {
                    Text("Recognition")
                } footer: {
                    Text("English only keeps the multilingual model from switching scripts mid-sentence on accented speech.")
                        .foregroundStyle(Theme.Palette.inkSecondary)
                }

                Section("Permissions") {
                    ForEach(Permission.allCases) { PermissionRow(permission: $0, isGranted: granted[$0] ?? false) }
                }

                Section("General") {
                    Toggle("Open Yappy at login", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
                    LabeledContent("Welcome guide") {
                        Button("Show Again") { openWindow(id: WindowID.welcome) }
                    }
                    LabeledContent("Preferences file") {
                        Button("Show in Finder") { reveal(store.url.path(percentEncoded: false)) }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .frame(maxWidth: Theme.Size.pageMaxWidth + 20)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Settings")
        .pollingPermissions($granted)
        .onAppear { devices = AudioDevices.inputs() }
        .alert("Couldn't change that", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    private var hotkeyFooter: String {
        var text = store.prefs.hotkeyMode == .hold
            ? "Hold the key while you speak; let go to type. Pressing it with another key (like ⌥E) is left alone."
            : "Tap once to start and again to finish; Esc cancels. Holding still works as push to talk."
        if store.prefs.hotkey == .fn { text += " Set System Settings › Keyboard › “Press 🌐 key to” to Do Nothing." }
        return text
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LoginItem.setEnabled(enabled)
        } catch {
            problem = error.localizedDescription
        }
        launchAtLogin = LoginItem.isEnabled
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

    private func reveal(_ path: String?) {
        guard let path else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }
}
