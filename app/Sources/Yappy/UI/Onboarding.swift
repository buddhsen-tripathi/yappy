import SwiftUI

/// First-launch setup: microphone, Accessibility, the hotkey, then a first dictation into a box
/// right here, so the whole loop is proven before Yappy disappears into the menu bar.
///
/// Each step has a small stage drawn from the brand (the Vocal Bars mark, keycaps, the pill) above a
/// serif title and one sentence. No images: everything is drawn, so it stays light and sharp.
struct OnboardingView: View {
    enum Step: Int, CaseIterable {
        case welcome, model, microphone, accessibility, hotkey, tryIt
    }

    @Environment(AppState.self) private var state
    @Environment(PreferencesStore.self) private var store
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var step: Step
    @State private var granted: [Permission: Bool] = [:]
    @State private var trial = ""
    @FocusState private var trialFocused: Bool

    init(step: Step = .welcome) {
        _step = State(initialValue: step)
    }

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
            StepLayout(title: "Talk. It types.",
                       message: "Hold a key in any app, say what you mean, let go. Private, on this Mac, and tuned for accented English.") {
                DemoStage()
            } controls: { EmptyView() }
        case .model:
            StepLayout(title: state.isModelReady ? "The model is here" : "Get the speech model",
                       message: "It runs on this Mac's Neural Engine, so nothing you say is sent anywhere. Downloads keep going while you finish setting up.") {
                MarkStage(done: state.isModelReady)
            } controls: {
                ModelSetup()
            }
        case .microphone:
            StepLayout(title: "Let Yappy hear you",
                       message: "It listens while you hold your key or use hands-free dictation or Dive. Audio stays on this Mac.") {
                MarkStage(done: granted[.microphone] ?? false)
            } controls: {
                PermissionStatus(permission: .microphone, granted: granted[.microphone] ?? false, action: "Allow Microphone")
            }
        case .accessibility:
            StepLayout(title: "Let Yappy type for you",
                       message: "Accessibility lets Yappy hear your key in any app and type where your cursor is. Switch Yappy on in the list that opens.") {
                CaretStage(done: granted[.accessibility] ?? false)
            } controls: {
                PermissionStatus(permission: .accessibility, granted: granted[.accessibility] ?? false, action: "Open System Settings")
            }
        case .hotkey:
            StepLayout(title: "Pick your key",
                       message: "One you don't use on its own. Shortcuts with it, like ⌥E, keep working.") {
                KeyPicker()
            } controls: {
                @Bindable var store = store
                Toggle("Tap once for hands-free", isOn: $store.prefs.tapForHandsFree)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(Theme.Typography.body)
            }
        case .tryIt:
            StepLayout(title: trial.isEmpty ? "Try it now" : "That's it",
                       message: trial.isEmpty
                           ? "\(store.prefs.hotkeyInstruction), say something, and let go."
                           : "It works the same in every app. Yappy lives in your menu bar.") {
                TrialBox(text: $trial, focused: $trialFocused)
            } controls: { EmptyView() }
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
                Button("Skip for now") { go(1) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.Palette.inkSecondary)
                    .padding(.trailing, canContinue ? Theme.Spacing.s : 0)
            }
            // Permission steps: the step's own button is the action; Continue appears once it's done.
            if canContinue {
                Button(primaryTitle, action: primary)
                    .buttonStyle(PillButtonStyle(kind: .primary, large: true))
                    .keyboardShortcut(.defaultAction)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(Theme.Motion.pop, value: canContinue)
        .padding(.horizontal, Theme.Spacing.xl)
        .frame(height: 66)  // the same on every step, whichever buttons it shows
        .background(Theme.Palette.rail)
        .overlay(alignment: .top) { Rectangle().fill(Theme.Palette.hairline).frame(height: 1) }
    }

    private var primaryTitle: String {
        switch step {
        case .welcome: "Get Started"
        case .tryIt: "Done"
        default: "Continue"
        }
    }

    private var canContinue: Bool {
        switch step {
        case .microphone: granted[.microphone] ?? false
        case .accessibility: granted[.accessibility] ?? false
        case .model: state.model != .missing || state.download != nil
        default: true
        }
    }

    private var needsSkip: Bool { !canContinue }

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

// MARK: - Layout

/// The step's stage, then a serif title, one sentence, and the step's controls.
private struct StepLayout<Stage: View, Controls: View>: View {
    let title: String
    let message: String
    @ViewBuilder var stage: Stage
    @ViewBuilder var controls: Controls

    var body: some View {
        VStack(spacing: 0) {
            stage
                .frame(height: 210)
                .padding(.top, Theme.Spacing.xxl)
            Text(title)
                .font(Theme.Typography.hero)
                .padding(.top, Theme.Spacing.xl)
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(Theme.Palette.ink.opacity(0.66))
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .frame(maxWidth: 430)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Theme.Spacing.s)
            controls.padding(.top, Theme.Spacing.l)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Spacing.xl)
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

// MARK: - Stages

/// A soft card the stages sit on.
private struct StageCard<Content: View>: View {
    var width: CGFloat = 400
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(width: width, height: 196)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.modal, style: .continuous)
                .fill(Theme.Palette.card)
                .shadow(color: .black.opacity(0.06), radius: 18, y: 8))  // the card's shadow, not its contents'
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.modal, style: .continuous).strokeBorder(Theme.Palette.hairline))
    }
}

/// Welcome: the whole product in six seconds. A note window; the key goes down, the pill listens
/// with the mark bouncing, a beat of transcribing, then the sentence lands at the cursor.
private struct DemoStage: View {
    static let sentence = "Running ten minutes late, see you at the Lagos office."
    static let period = 6.4

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period)
            let listening = t > 0.7 && t < 2.9
            let transcribing = t >= 2.9 && t < 3.3
            let typed = t >= 3.3 ? min(1, (t - 3.3) / 0.45) : 0
            StageCard {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        ForEach(0..<3, id: \.self) { _ in Circle().fill(Theme.Palette.hairline).frame(width: 9, height: 9) }
                        Spacer()
                        Text("Notes").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.inkTertiary)
                        Spacer()
                        Color.clear.frame(width: 39, height: 1)
                    }
                    .padding(.bottom, Theme.Spacing.l)
                    (Text(String(Self.sentence.prefix(Int(Double(Self.sentence.count) * typed))))
                        + Text(caretVisible(t, typed: typed) ? "|" : " ").foregroundColor(Theme.Palette.accent))
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.Palette.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Spacer(minLength: 0)
                    HStack(alignment: .center) {
                        Keycap(label: "⌥")
                            .scaleEffect(listening ? 0.92 : 1)
                            .offset(y: listening ? 2 : 0)
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Theme.Palette.accent.opacity(listening ? 0.8 : 0), lineWidth: 1.5))
                        Text(listening ? "Holding" : transcribing ? "Let go" : " ")
                            .font(Theme.Typography.caption)
                            .foregroundStyle(Theme.Palette.inkTertiary)
                        Spacer()
                        MiniPill(listening: listening, transcribing: transcribing, done: typed >= 1 && t < 5.4, t: t)
                        Spacer()
                        Color.clear.frame(width: 90, height: 1)
                    }
                }
                .padding(Theme.Spacing.l)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hold your key, speak, and your words appear where you're typing.")
    }

    private func caretVisible(_ t: Double, typed: Double) -> Bool {
        typed > 0 && typed < 1 ? true : Int(t * 2) % 2 == 0
    }
}

/// The pill as it looks on screen, in miniature, driven by the demo's clock.
private struct MiniPill: View {
    let listening: Bool
    let transcribing: Bool
    let done: Bool
    let t: Double

    var body: some View {
        let expanded = listening || transcribing || done
        HStack(spacing: 6) {
            if listening {
                VocalBars(scales: Self.speech(t)).frame(width: 22, height: 22)
            } else if transcribing {
                VocalBarsShimmer().frame(width: 22, height: 22)
            } else if done {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.Palette.markLight)
                Text("41 ms").font(Theme.Typography.metric).foregroundStyle(.white.opacity(0.85))
            }
        }
        .padding(.horizontal, expanded ? 12 : 0)
        .frame(width: expanded ? nil : 34, height: expanded ? 32 : 5)
        .background(Capsule().fill(Theme.Palette.obsidian))
        .animation(Theme.Motion.morph, value: expanded)
        .animation(Theme.Motion.morph, value: done)
    }

    /// Made-up speech: syllables at ~4 Hz under a slower phrase envelope.
    static func speech(_ t: Double) -> [CGFloat] {
        (0..<5).map { i in
            let lag = [0.12, 0.06, 0, 0.04, 0.1][i]
            let s = abs(sin((t - lag) * 2 * .pi * 4.1)) * (0.6 + 0.4 * sin((t - lag) * 2 * .pi * 0.9))
            return VocalBarsMeter.quiet[i] + VocalBarsMeter.reach[i] * CGFloat(max(0, s))
        }
    }
}

/// Microphone: the mark on its tile in a soft coral halo; a check once the microphone is on.
private struct MarkStage: View {
    let done: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(Theme.Palette.accentSoft)
                .frame(width: 190, height: 190)
                .scaleEffect(done ? 1 : 0.82)
                .opacity(done ? 1 : 0.55)
            BrandMark(size: 104, style: .tile)
            if done {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .heavy))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Theme.Palette.success))
                    .overlay(Circle().strokeBorder(Theme.Palette.canvas, lineWidth: 3))
                    .offset(x: 46, y: 46)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(Theme.Motion.pop, value: done)
    }
}

/// Accessibility: what the user is about to do. The System Settings list, with Yappy's switch
/// turning on once the permission is granted.
private struct CaretStage: View {
    let done: Bool

    var body: some View {
        StageCard(width: 360) {
            VStack(spacing: 0) {
                HStack(spacing: Theme.Spacing.s) {
                    Image(systemName: "chevron.left").foregroundStyle(Theme.Palette.inkTertiary)
                    Text("Accessibility").font(Theme.Typography.title)
                    Spacer()
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.bottom, Theme.Spacing.m)
                row(name: "Notes", tile: AnyView(RoundedRectangle(cornerRadius: 6).fill(Color.yellow.opacity(0.75))), on: true, dim: true)
                Divider().opacity(0.5)
                row(name: "Yappy", tile: AnyView(BrandMark(size: 26, style: .tile)), on: done, dim: false)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Theme.Palette.accentSoft.opacity(done ? 0 : 1)).padding(.horizontal, -8))
                Divider().opacity(0.5)
                row(name: "Terminal", tile: AnyView(RoundedRectangle(cornerRadius: 6).fill(Color.gray.opacity(0.5))), on: false, dim: true)
            }
            .padding(Theme.Spacing.l)
        }
        .animation(Theme.Motion.pop, value: done)
    }

    private func row(name: String, tile: AnyView, on: Bool, dim: Bool) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            tile.frame(width: 26, height: 26)
            Text(name).font(Theme.Typography.body)
            Spacer()
            Capsule()
                .fill(on ? (dim ? Theme.Palette.inkTertiary : Theme.Palette.accent) : Theme.Palette.row)
                .overlay(Capsule().strokeBorder(Theme.Palette.hairline))
                .frame(width: 36, height: 20)
                .overlay(alignment: on ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 16, height: 16).padding(2).shadow(radius: 0.5)
                }
        }
        .opacity(dim ? 0.45 : 1)
        .frame(height: 40)
    }
}

/// Hotkey: the three keys as keycaps; the chosen one sits lit in coral.
private struct KeyPicker: View {
    @Environment(PreferencesStore.self) private var store

    var body: some View {
        HStack(spacing: Theme.Spacing.l) {
            ForEach(HotkeyMonitor.Trigger.allCases) { trigger in
                let selected = store.prefs.hotkey == trigger
                Button {
                    store.prefs.hotkey = trigger
                } label: {
                    VStack(spacing: Theme.Spacing.m) {
                        Text(trigger.glyph)
                            .font(.system(size: trigger == .fn ? 22 : 30, weight: .medium))
                            .foregroundStyle(selected ? Theme.Palette.accent : Theme.Palette.ink)
                            .frame(width: 92, height: 92)
                            .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(selected ? Theme.Palette.accentSoft : Theme.Palette.card))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(selected ? Theme.Palette.accent : Theme.Palette.hairline, lineWidth: selected ? 2 : 1))
                            .overlay(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(.black.opacity(0.10)).frame(height: 5).padding(.horizontal, 3).offset(y: 2)
                                    .mask(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            }
                            .shadow(color: Theme.Palette.accent.opacity(selected ? 0.25 : 0), radius: 14, y: 6)
                            .scaleEffect(selected ? 1.04 : 1)
                        Text(trigger.label)
                            .font(Theme.Typography.caption)
                            .foregroundStyle(selected ? Theme.Palette.ink : Theme.Palette.inkSecondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(trigger.label)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .animation(Theme.Motion.pop, value: store.prefs.hotkey)
        .frame(maxHeight: .infinity)
    }
}

/// Try it: the box the first dictation lands in, with Yappy's live state inside it.
private struct TrialBox: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Your words land here")
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.Palette.inkTertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $text)
                    .font(.system(size: 16))
                    .scrollContentBackground(.hidden)
                    .focused(focused)
            }
            .padding(Theme.Spacing.m)
            .frame(maxHeight: .infinity)
            HStack(spacing: Theme.Spacing.s) {
                status
                Spacer()
            }
            .font(Theme.Typography.caption)
            .padding(.horizontal, Theme.Spacing.l)
            .frame(height: 38)
            .background(Theme.Palette.row.opacity(0.6))
        }
        .frame(width: 420, height: 196)
        .background(Theme.Palette.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.modal, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.modal, style: .continuous)
            .strokeBorder(focused.wrappedValue ? Theme.Palette.accent.opacity(0.6) : Theme.Palette.hairline, lineWidth: 1.5))
        .shadow(color: .black.opacity(0.06), radius: 18, y: 8)
        .onAppear { focused.wrappedValue = true }
    }

    @ViewBuilder private var status: some View {
        if !state.isModelReady {
            ModelStatusLine(model: state.model).fixedSize()
        } else {
            switch state.phase {
            case .listening:
                VocalBarsMeter(levels: state.levels).frame(width: 18, height: 18)
                Text("Listening…").foregroundStyle(Theme.Palette.ink)
            case .transcribing:
                VocalBarsShimmer().frame(width: 18, height: 18)
                Text("Transcribing…").foregroundStyle(Theme.Palette.ink)
            default:
                if !text.isEmpty, let last = state.history.first {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.Palette.success)
                    Text("Landed in \(last.commitMs) ms").foregroundStyle(Theme.Palette.ink)
                } else {
                    Image(systemName: "keyboard").foregroundStyle(Theme.Palette.inkTertiary)
                    Text("Ready").foregroundStyle(Theme.Palette.inkSecondary)
                }
            }
        }
    }
}
