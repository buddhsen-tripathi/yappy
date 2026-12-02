import AppKit
import SwiftUI

/// Your own voice commands, plus the ones Yappy understands out of the box.
struct CommandsPage: View {
    @Environment(PreferencesStore.self) private var store
    @State private var editing: EditorItem?

    var body: some View {
        @Bindable var store = store
        PageScaffold("Commands", subtitle: "Say a phrase, Yappy acts: press a shortcut, type a snippet, or open something.") {
            Button { editing = EditorItem(command: CustomCommand(phrase: "", action: .shortcut(KeyCombo(keyCode: 0, modifiers: 0, display: ""))), isNew: true) } label: {
                Label("New command", systemImage: "plus")
            }
            .buttonStyle(PillButtonStyle(kind: .primary, large: true))
        } content: {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                MetricEyebrow("Your commands")
                if store.prefs.commands.isEmpty {
                    BentoCard {
                        VStack(spacing: Theme.Spacing.l) {
                            EmptyState(symbol: "sparkles", title: "Make Yappy yours",
                                       message: "A few ideas to start from:")
                            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                                Example(phrase: "send it", action: "presses ⌘↩")
                                Example(phrase: "my email", action: "types your email address")
                                Example(phrase: "open notion", action: "opens Notion")
                            }
                            .padding(.bottom, Theme.Spacing.l)
                        }
                    }
                } else {
                    BentoCard(padding: 0) {
                        VStack(spacing: 0) {
                            ForEach($store.prefs.commands) { $command in
                                CommandRow(command: $command,
                                           onEdit: { editing = EditorItem(command: command, isNew: false) },
                                           onDelete: { store.prefs.commands.removeAll { $0.id == command.id } })
                                if command.id != store.prefs.commands.last?.id { Divider().padding(.leading, Theme.Spacing.l) }
                            }
                        }
                    }
                }
                Text("Say a command on its own, at the end of a sentence after a short pause, or after “Yappy”.")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Palette.inkSecondary)
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                MetricEyebrow("Built in")
                BentoCard(padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(Self.builtIns, id: \.phrase) { item in
                            BuiltInRow(phrase: item.phrase, detail: item.detail, symbol: item.symbol)
                            if item.phrase != Self.builtIns.last?.phrase { Divider().padding(.leading, Theme.Spacing.l) }
                        }
                    }
                }
            }
        }
        .sheet(item: $editing) { item in
            CommandEditor(command: item.command, isNew: item.isNew) { saved in
                if let index = store.prefs.commands.firstIndex(where: { $0.id == saved.id }) {
                    store.prefs.commands[index] = saved
                } else {
                    store.prefs.commands.append(saved)
                }
            }
        }
    }

    struct EditorItem: Identifiable {
        var id: UUID { command.id }
        let command: CustomCommand
        let isNew: Bool
    }

    private static let builtIns: [(phrase: String, detail: String, symbol: String)] = [
        ("press enter · tab · escape", "Presses the key. Also “hit enter”.", "return"),
        ("new line", "Starts a new line.", "text.append"),
        ("new paragraph", "Leaves a blank line.", "paragraphsign"),
        ("scratch that", "Deletes your last dictation.", "delete.backward"),
        ("undo", "Presses ⌘Z.", "arrow.uturn.backward"),
        ("Yappy, search …", "Opens the assistant card with your query.", "magnifyingglass"),
        ("Yappy, make it …", "Rewrite instructions for the assistant.", "wand.and.stars"),
        ("Yappy, <any question>", "Ask the assistant.", "sparkles"),
    ]
}

private struct Example: View {
    let phrase: String
    let action: String

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Text("“\(phrase)”").font(Theme.Typography.title)
            Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.Palette.inkSecondary)
            Text(action).font(Theme.Typography.body).foregroundStyle(Theme.Palette.inkSecondary)
        }
    }
}

private struct CommandRow: View {
    @Binding var command: CustomCommand
    let onEdit: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Toggle("Enabled", isOn: $command.isEnabled)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
            Text("“\(command.phrase)”")
                .font(Theme.Typography.title)
                .foregroundStyle(command.isEnabled ? Theme.Palette.ink : Theme.Palette.inkSecondary)
            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Theme.Palette.inkSecondary)
            Label(command.action.summary, systemImage: command.action.kind.symbol)
                .font(Theme.Typography.body)
                .foregroundStyle(Theme.Palette.inkSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: Theme.Spacing.m)
            HStack(spacing: Theme.Spacing.xs) {
                Button(action: onEdit) { Image(systemName: "pencil") }.help("Edit")
                Button(action: onDelete) { Image(systemName: "trash") }.help("Delete")
            }
            .buttonStyle(.borderless)
            .opacity(hovering ? 1 : 0)
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.m)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: onEdit)
        .contextMenu {
            Button("Edit…", action: onEdit)
            Button("Delete", role: .destructive, action: onDelete)
        }
    }
}

private struct BuiltInRow: View {
    let phrase: String
    let detail: String
    let symbol: String

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: symbol)
                .frame(width: 18)
                .foregroundStyle(Theme.Palette.accent)
            Text(phrase).font(Theme.Typography.title)
            Spacer(minLength: Theme.Spacing.m)
            Text(detail).font(Theme.Typography.body).foregroundStyle(Theme.Palette.inkSecondary)
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s + 2)
    }
}

/// Create or edit one command.
struct CommandEditor: View {
    let isNew: Bool
    let onSave: (CustomCommand) -> Void
    @Environment(PreferencesStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var command: CustomCommand
    @State private var kind: CustomAction.Kind
    @State private var combo: KeyCombo?
    @State private var text: String
    @State private var target: String

    init(command: CustomCommand, isNew: Bool, onSave: @escaping (CustomCommand) -> Void) {
        self.isNew = isNew
        self.onSave = onSave
        _command = State(initialValue: command)
        _kind = State(initialValue: command.action.kind)
        var combo: KeyCombo?, text = "", target = ""
        switch command.action {
        case .shortcut(let c): combo = c.display.isEmpty ? nil : c
        case .text(let t): text = t
        case .open(let o): target = o
        }
        _combo = State(initialValue: combo)
        _text = State(initialValue: text)
        _target = State(initialValue: target)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            Text(isNew ? "New command" : "Edit command").font(Theme.Typography.modalTitle)

            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                MetricEyebrow("When I say")
                TextField("e.g. send it", text: $command.phrase)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 15, weight: .medium, design: .rounded))
                if let warning { Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.warning) }
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                MetricEyebrow("Yappy will")
                Picker("Action", selection: $kind) {
                    ForEach(CustomAction.Kind.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                switch kind {
                case .shortcut:
                    ShortcutRecorder(combo: $combo)
                case .text:
                    TextEditor(text: $text)
                        .font(Theme.Typography.body)
                        .scrollContentBackground(.hidden)
                        .padding(Theme.Spacing.s)
                        .frame(height: 96)
                        .background(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous).fill(Theme.Palette.wash))
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text("Text to type, e.g. your email or a signature").font(Theme.Typography.body)
                                    .foregroundStyle(Theme.Palette.inkSecondary).padding(Theme.Spacing.s + 5).allowsHitTesting(false)
                            }
                        }
                case .open:
                    HStack {
                        TextField("A website, or an app name like Notion", text: $target)
                            .textFieldStyle(.roundedBorder)
                        Button("Choose App…", action: chooseApp)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(PillButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add command" : "Save") {
                    var saved = command
                    saved.phrase = command.phrase.trimmingCharacters(in: .whitespacesAndNewlines)
                    saved.action = action
                    onSave(saved)
                    dismiss()
                }
                .buttonStyle(PillButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
            }
        }
        .padding(28)
        .frame(width: 500)
        .background(Theme.Palette.canvas)
        .tint(Theme.Palette.accent)
    }

    private var action: CustomAction {
        switch kind {
        case .shortcut: .shortcut(combo ?? KeyCombo(keyCode: 0, modifiers: 0, display: ""))
        case .text: .text(text)
        case .open: .open(target.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private var isValid: Bool { !command.words.isEmpty && action.isComplete }

    private var warning: String? {
        let words = command.words
        guard !words.isEmpty else { return nil }
        if store.prefs.commands.contains(where: { $0.id != command.id && $0.words == words }) {
            return "You already have a command with this phrase."
        }
        if CommandRouter().parse(command.phrase).isCommand {
            return "Yappy already uses this phrase; the built-in wins."
        }
        return nil
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { target = url.path(percentEncoded: false) }
    }
}
