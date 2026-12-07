import SwiftUI

/// Names and jargon the speech engine should expect. Each term is boosted during decoding, which
/// is what keeps an accented "Kubernetes" from coming out as "cuban at ease".
struct VocabularyPage: View {
    @Environment(PreferencesStore.self) private var store
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        @Bindable var store = store
        PageScaffold("Vocabulary", subtitle: "Names and terms Yappy should always get right. It learns more from your fixes.") {
            BentoCard(padding: Theme.Spacing.m) {
                HStack(spacing: Theme.Spacing.s) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.Palette.accent)
                    TextField("Add words or names, separated by commas", text: $draft)
                        .textFieldStyle(.plain)
                        .font(Theme.Typography.body)
                        .focused($fieldFocused)
                        .onSubmit(add)
                    Button("Add", action: add)
                        .buttonStyle(PillButtonStyle(kind: .primary))
                        .disabled(Self.parse(draft).isEmpty)
                }
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                HStack {
                    MetricEyebrow(eyebrow)
                    Spacer()
                    if !store.prefs.vocabulary.isEmpty {
                        Text("Click a word to pause it").font(Theme.Typography.caption).foregroundStyle(Theme.Palette.inkSecondary)
                    }
                }
                if store.prefs.vocabulary.isEmpty {
                    BentoCard {
                        EmptyState(symbol: "character.book.closed", title: "Teach Yappy your words",
                                   message: "Add the names of people, places, products and tools you say often. Try your own name first.")
                    }
                } else {
                    FlowLayout {
                        ForEach($store.prefs.vocabulary) { $term in
                            TermChip(term: $term) { remove(term.id) }
                        }
                    }
                    .animation(Theme.Motion.pop, value: store.prefs.vocabulary)
                }
            }

            BentoCard {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    HStack {
                        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                            Text("Boost strength").font(Theme.Typography.heading)
                            Text(strengthHelp)
                                .font(Theme.Typography.caption)
                                .foregroundStyle(Theme.Palette.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: Theme.Spacing.l)
                        Picker("Boost strength", selection: $store.prefs.boostStrength) {
                            ForEach(Preferences.BoostStrength.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            }
        }
    }

    private var eyebrow: String {
        let learned = store.prefs.vocabulary.filter(\.isLearned).count
        return store.prefs.vocabulary.count.counted("word") + (learned > 0 ? " · \(learned) learned from fixes" : "")
    }

    private var strengthHelp: String {
        switch store.prefs.boostStrength {
        case .gentle: "A light nudge: only wins when the audio is already close."
        case .normal: "Recommended. Fixes most misheard names without forcing them."
        case .strong: "Pushes hard. Use for words that keep coming out wrong; may insert them where you didn't say them."
        }
    }

    /// "Logos, Kubernetes\nPriya" → ["Logos", "Kubernetes", "Priya"]
    static func parse(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func add() {
        var existing = Set(store.prefs.vocabulary.map { $0.text.lowercased() })
        for word in Self.parse(draft) where existing.insert(word.lowercased()).inserted {
            store.prefs.vocabulary.append(.init(text: word))
        }
        draft = ""
        fieldFocused = true
    }

    private func remove(_ id: UUID) {
        store.prefs.vocabulary.removeAll { $0.id == id }
    }
}

private struct TermChip: View {
    @Binding var term: Preferences.VocabularyTerm
    let onRemove: () -> Void
    @State private var hovering = false

    private var help: String {
        let state = term.isEnabled ? "Boosted. Click to pause." : "Paused. Click to resume."
        return term.isLearned ? "Learned from a fix you made. \(state)" : state
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.xs) {
            Text(term.text)
                .font(Theme.Typography.body.weight(.medium))
                .strikethrough(!term.isEnabled)
            if term.isLearned {
                Image(systemName: "sparkles")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.Palette.accent)
                    .accessibilityLabel("Learned from your fixes")
            }
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .frame(width: 14, height: 14)
                    .background(Circle().fill(Theme.Palette.wash))
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0.35)
            .help("Remove")
        }
        .foregroundStyle(term.isEnabled ? Theme.Palette.ink : Theme.Palette.inkSecondary)
        .padding(.leading, Theme.Spacing.m)
        .padding(.trailing, Theme.Spacing.s)
        .padding(.vertical, Theme.Spacing.xs + 2)
        .background(Capsule().fill(term.isEnabled ? AnyShapeStyle(Theme.Palette.accentSoft) : AnyShapeStyle(Theme.Palette.wash)))
        .overlay(Capsule().strokeBorder(term.isEnabled ? Theme.Palette.accent.opacity(0.4) : Theme.Palette.hairline))
        .contentShape(Capsule())
        .fixedSize()  // a chip is as wide as its word: the flow layout wraps, it never squeezes
        .onTapGesture { term.isEnabled.toggle() }
        .onHover { hovering = $0 }
        .contextMenu {
            Button(term.isEnabled ? "Pause" : "Resume") { term.isEnabled.toggle() }
            if term.isLearned { Button("Keep as my word") { term.isLearned = false } }
            Button("Remove", role: .destructive, action: onRemove)
        }
        .help(help)
    }
}
