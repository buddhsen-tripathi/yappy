import SwiftUI

/// First-launch setup: microphone, Accessibility, the hotkey, then a first dictation into a box
/// right here, so the whole loop is proven before Yappy disappears into the menu bar.
struct OnboardingView: View {
    enum Step: Int, CaseIterable {
        case welcome, microphone, accessibility, hotkey, tryIt
    }

    @Environment(AppState.self) private var state
    @Environment(PreferencesStore.self) private var store
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var step = Step.welcome
    @State private var granted: [Permission: Bool] = [:]
    @State private var trial = ""
    @FocusState private var trialFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                content
                    .id(step)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                            removal: .move(edge: .leading).combined(with: .opacity)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            footer
        }
        .frame(width: 580, height: 560)
        .background(Theme.Palette.canvas.ignoresSafeArea())
        .tint(Theme.Palette.accent)
        .pollingPermissions($granted)
        .dockPresence()
        .onDisappear { store.prefs.hasOnboarded = true }  // closing it early counts: don't nag
    }

    // MARK: Steps

    @ViewBuilder private var content: some View {
        switch step {
        case .welcome:
            StepLayout(icon: AnyView(BrandMark(size: 84, style: .tile)), title: "Welcome to Yappy",
                       message: "Talk in any app and Yappy types it. It runs entirely on this Mac and is tuned for accented English. Setup takes about a minute.") {
                EmptyView()
            }
        case .microphone:
            StepLayout(symbol: "mic.fill", title: "Let Yappy hear you",
                       message: "Yappy only listens while you hold your key, and the audio never leaves this Mac.") {
                PermissionStatus(permission: .microphone, granted: granted[.microphone] ?? false, action: "Allow Microphone")
            }
        case .accessibility:
            StepLayout(symbol: "accessibility", title: "Let Yappy type for you",
                       message: "Accessibility lets Yappy notice your key from any app and type where your cursor is. In the list that opens, switch on Yappy.") {
                PermissionStatus(permission: .accessibility, granted: granted[.accessibility] ?? false, action: "Open System Settings")
            }
        case .hotkey:
            StepLayout(symbol: "keyboard", title: "Pick your key",
                       message: "Choose a key you don't use for anything else. Shortcuts that use it, like ⌥E, keep working.") {
                @Bindable var store = store
                VStack(spacing: Theme.Spacing.m) {
                    Picker("Key", selection: $store.prefs.hotkey) {
                        ForEach(HotkeyMonitor.Trigger.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Toggle("Tap for hands-free", isOn: $store.prefs.tapForHandsFree)
                        .toggleStyle(.switch)
                    Text(store.prefs.hotkeyDetail)
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.Palette.inkSecondary)
                }
                .frame(width: 320)
            }
        case .tryIt:
            StepLayout(symbol: "waveform", title: trial.isEmpty ? "Try it" : "That's it!",
                       message: trial.isEmpty
                           ? "\(store.prefs.hotkeyInstruction), say “Hello Yappy, this is my first dictation”, and let go."
                           : "Yappy works in any app the same way. Find it in the menu bar any time.") {
                VStack(spacing: Theme.Spacing.s) {
                    TextEditor(text: $trial)
                        .font(.system(size: 15, design: .rounded))
                        .scrollContentBackground(.hidden)
                        .focused($trialFocused)
                        .padding(Theme.Spacing.m)
                        .frame(width: 400, height: 96)
                        .background(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).fill(Theme.Palette.card))
                        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                            .strokeBorder(trialFocused ? Theme.Palette.accent.opacity(0.6) : Theme.Palette.hairline, lineWidth: 1.5))
                    if !state.isModelReady { ModelStatusLine(model: state.model).fixedSize() }
                }
                .onAppear { trialFocused = true }
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Button("Back") { go(-1) }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.Palette.inkSecondary)
                .opacity(step == .welcome ? 0 : 1)
                .disabled(step == .welcome)
            Spacer()
            HStack(spacing: 6) {
                ForEach(Step.allCases, id: \.self) { s in
                    Capsule()
                        .fill(s == step ? AnyShapeStyle(Theme.Palette.accent) : AnyShapeStyle(Theme.Palette.hairline))
                        .frame(width: s == step ? 18 : 6, height: 6)
                }
            }
            .animation(Theme.Motion.pop, value: step)
            Spacer()
            if needsSkip {
                Button("Skip") { go(1) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.Palette.inkSecondary)
                    .padding(.trailing, Theme.Spacing.s)
            }
            Button(primaryTitle, action: primary)
                .buttonStyle(PillButtonStyle(kind: .primary, large: true))
                .keyboardShortcut(.defaultAction)
                .disabled(!canContinue)
                .opacity(canContinue ? 1 : 0.5)
        }
        .padding(.horizontal, Theme.Spacing.xl)
        .padding(.vertical, Theme.Spacing.l)
        .background(Theme.Palette.rail)
        .overlay(alignment: .top) { Rectangle().fill(Theme.Palette.hairline).frame(height: 1) }
    }

    private var primaryTitle: String {
        switch step {
        case .welcome: "Get Started"
        case .tryIt: "Start Using Yappy"
        default: "Continue"
        }
    }

    private var canContinue: Bool {
        switch step {
        case .microphone: granted[.microphone] ?? false
        case .accessibility: granted[.accessibility] ?? false
        default: true
        }
    }

    private var needsSkip: Bool { !canContinue || (step == .tryIt && trial.isEmpty) }

    private func primary() {
        if step == .tryIt {
            store.prefs.hasOnboarded = true
            dismissWindow(id: WindowID.welcome)
        } else {
            go(1)
        }
    }

    private func go(_ delta: Int) {
        guard let next = Step(rawValue: step.rawValue + delta) else {
            return primary()
        }
        withAnimation(Theme.Motion.enter) { step = next }
    }
}

/// Icon, title, message, then the step's controls, centred.
private struct StepLayout<Controls: View>: View {
    let icon: AnyView
    let title: String
    let message: String
    @ViewBuilder var controls: Controls

    init(icon: AnyView, title: String, message: String, @ViewBuilder controls: () -> Controls) {
        self.icon = icon
        self.title = title
        self.message = message
        self.controls = controls()
    }

    init(symbol: String, title: String, message: String, @ViewBuilder controls: () -> Controls) {
        self.init(icon: AnyView(
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(Theme.Palette.accent)
                .frame(width: 84, height: 84)
                .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Theme.Palette.card))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.Palette.hairline))
        ), title: title, message: message, controls: controls)
    }

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            icon.padding(.bottom, Theme.Spacing.s)
            Text(title).font(Theme.Typography.hero)
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(Theme.Palette.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)
            controls.padding(.top, Theme.Spacing.s)
        }
        .padding(Theme.Spacing.xl)
    }
}

private struct PermissionStatus: View {
    let permission: Permission
    let granted: Bool
    let action: String

    var body: some View {
        Group {
            if granted {
                Label("\(permission.title) is on", systemImage: "checkmark.circle.fill")
                    .font(Theme.Typography.title)
                    .foregroundStyle(Theme.Palette.success)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Button(action) { Task { await permission.request() } }
                    .buttonStyle(PillButtonStyle(kind: .primary, large: true))
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(Theme.Motion.pop, value: granted)
    }
}
