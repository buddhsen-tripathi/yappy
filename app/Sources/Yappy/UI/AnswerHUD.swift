import AppKit
import SwiftUI

/// The card a "Yappy, …" command opens near the top of the screen. Milestone 1 shows what was understood
/// and the context it would act on; Milestone 2 fills in the answer from a local LLM.
@MainActor
final class AnswerHUDController {
    private let panel: NSPanel
    private let state: AppState
    private static let size = NSSize(width: Theme.Size.cardWidth + 40, height: 360)
    private static let topInset: CGFloat = 96

    init(state: AppState, onClose: @escaping @MainActor () -> Void) {
        self.state = state
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        let host = NSHostingView(rootView: AnswerHUDView(state: state, onClose: onClose))
        host.sizingOptions = []
        panel.contentView = host
        observe()
    }

    private func observe() {
        withObservationTracking {
            update(for: state.phase)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func update(for phase: AppState.Phase) {
        if case .answering = phase {
            place()
            panel.ignoresMouseEvents = false
            panel.orderFrontRegardless()
        } else {
            panel.ignoresMouseEvents = true  // the card animates out; clicks pass through meanwhile
        }
    }

    private func place() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        panel.setFrameOrigin(NSPoint(x: visible.midX - Self.size.width / 2,
                                     y: visible.maxY - Self.topInset - Self.size.height))
    }
}

struct AnswerHUDView: View {
    let state: AppState
    let onClose: @MainActor () -> Void

    var body: some View {
        VStack {
            if case .answering(let card) = state.phase {
                AnswerCardView(card: card, onClose: onClose)
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.96)),
                                            removal: .opacity.combined(with: .scale(scale: 0.98))))
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, Theme.Spacing.s)
        .animation(Theme.Motion.enter, value: state.phase)
    }
}

private struct AnswerCardView: View {
    let card: AnswerCard
    let onClose: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            header
            Text(card.query.isEmpty ? "…" : card.query)
                .font(Theme.Typography.query)
                .foregroundStyle(Theme.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            contextRows
            footer
        }
        .padding(Theme.Spacing.xl)
        .frame(width: Theme.Size.cardWidth, alignment: .leading)
        .yappyGlass(in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
    }

    private var header: some View {
        HStack(spacing: Theme.Spacing.s) {
            IntentChip(intent: card.intent)
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.Palette.inkSecondary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Theme.Palette.wash))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Close")
        }
    }

    @ViewBuilder private var contextRows: some View {
        let context = card.context
        let rows: [(String, String, String)] = [
            ("app.badge", "App", context.appName),
            ("macwindow", "Window", context.windowTitle),
            ("text.quote", "Selection", context.selectedText),
        ].compactMap { symbol, title, value in value.map { (symbol, title, $0) } }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text("Context").font(Theme.Typography.label).foregroundStyle(Theme.Palette.inkSecondary)
                ForEach(rows, id: \.1) { symbol, title, value in
                    ContextRow(symbol: symbol, title: title, value: value)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: "cpu")
            Text("On-device answers arrive in Milestone 2")
        }
        .font(Theme.Typography.caption)
        .foregroundStyle(Theme.Palette.inkSecondary)
    }
}

private struct IntentChip: View {
    let intent: CommandKind

    var body: some View {
        let badge = ActionBadge(CommandAction(intent))
        HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: badge.symbol)
            Text(badge.label)
        }
        .font(Theme.Typography.title)
        .foregroundStyle(.white)
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.xs + 1)
        .background(Capsule().fill(Theme.Palette.brand))
    }
}

private struct ContextRow: View {
    let symbol: String
    let title: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
            Image(systemName: symbol)
                .frame(width: 16)
                .foregroundStyle(Theme.Palette.inkSecondary)
            Text(title)
                .foregroundStyle(Theme.Palette.inkSecondary)
                .frame(width: 64, alignment: .leading)
            Text(value)
                .foregroundStyle(Theme.Palette.ink)
                .lineLimit(title == "Selection" ? 3 : 1)
                .truncationMode(.tail)
        }
        .font(Theme.Typography.body)
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous).fill(Theme.Palette.wash))
    }
}
