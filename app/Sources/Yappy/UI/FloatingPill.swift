import AppKit
import SwiftUI

/// A borderless, non-activating panel at the bottom centre of the active screen that never takes focus
/// or clicks, so the app being dictated into keeps the keyboard.
@MainActor
final class FloatingPillController {
    private let panel: NSPanel
    private let state: AppState
    private let store: PreferencesStore
    private static let size = NSSize(width: 360, height: 72)
    private static let bottomInset: CGFloat = 28

    init(state: AppState, store: PreferencesStore) {
        self.state = state
        self.store = store
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false  // the pill draws its own
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        let host = NSHostingView(rootView: PillView(state: state, store: store))
        host.sizingOptions = []
        panel.contentView = host
        observe()
    }

    /// Shows the panel whenever the pill has something to say; SwiftUI animates the content itself.
    private func observe() {
        withObservationTracking {
            update(for: state.phase, always: store.prefs.showPillAlways)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func update(for phase: AppState.Phase, always: Bool) {
        switch phase {
        case _ where always, .listening, .transcribing, .acting, .error:
            if !panel.isVisible {
                place()
                panel.orderFrontRegardless()
            }
        case .idle, .answering:
            break  // PillView animates out; the empty transparent panel stays harmlessly on top
        }
    }

    /// Bottom centre of the screen the mouse is on: where the user's attention is.
    private func place() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        panel.setFrameOrigin(NSPoint(x: visible.midX - Self.size.width / 2, y: visible.minY + Self.bottomInset))
    }
}

/// What the pill is showing. Each mode has its own content; one capsule morphs between them.
enum PillMode: Equatable {
    /// Nothing to show, and the resting bar is off.
    case hidden
    /// "Show pill at all times": an ultra-slim bar waiting for the key.
    case resting
    case listening(handsFree: Bool)
    case transcribing
    case badge(symbol: String, label: String, isError: Bool)

    init(phase: AppState.Phase, handsFree: Bool, showAlways: Bool) {
        switch phase {
        case .listening: self = .listening(handsFree: handsFree)
        case .transcribing: self = .transcribing
        case .acting(let badge): self = .badge(symbol: badge.symbol, label: badge.label, isError: false)
        case .error(let message): self = .badge(symbol: "exclamationmark.triangle.fill", label: message, isError: true)
        case .idle, .answering: self = showAlways ? .resting : .hidden
        }
    }

    var isCollapsed: Bool { self == .hidden || self == .resting }
}

/// The pill: warm obsidian glass, the living Vocal Bars Y, coral accents. One capsule
/// spring-morphs between states, so a press visibly grows the resting bar into the live meter.
struct PillView: View {
    let state: AppState
    let store: PreferencesStore

    var body: some View {
        let mode = PillMode(phase: state.phase, handsFree: state.isHandsFree, showAlways: store.prefs.showPillAlways)
        content(for: mode)
            .id(contentKey(mode))
            .transition(.opacity.combined(with: .scale(scale: 0.85)))
            .padding(.horizontal, mode.isCollapsed ? 0 : 18)
            .frame(minWidth: mode.isCollapsed ? 40 : 44)
            .frame(height: mode.isCollapsed ? 6 : Theme.Size.pillHeight)
            .pillSurface()
            .opacity(mode == .hidden ? 0 : 1)
            .scaleEffect(mode == .hidden ? 0.6 : 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(Theme.Motion.morph, value: mode)
    }

    /// Content only cross-fades when the kind of state changes, not on every level update.
    private func contentKey(_ mode: PillMode) -> String {
        switch mode {
        case .hidden, .resting: "rest"
        case .listening(let handsFree): handsFree ? "free" : "listen"
        case .transcribing: "transcribe"
        case .badge(_, let label, _): "badge:\(label)"
        }
    }

    @ViewBuilder
    private func content(for mode: PillMode) -> some View {
        switch mode {
        case .hidden, .resting:
            Color.clear.frame(width: 0, height: 0)
        case .listening(let handsFree):
            HStack(spacing: 10) {
                VocalBarsMeter(levels: state.levels).frame(width: 28, height: 28)
                if handsFree { HandsFreeHint(glyph: store.prefs.hotkey.glyph) }
            }
        case .transcribing:
            VocalBarsShimmer().frame(width: 28, height: 28)
        case .badge(let symbol, let label, let isError):
            BadgeContent(symbol: symbol, label: label, tint: isError ? Theme.Palette.warning : Theme.Palette.markLight)
        }
    }
}

/// Hands-free: a coral stop mark and how to finish.
private struct HandsFreeHint: View {
    let glyph: String

    var body: some View {
        HStack(spacing: 10) {
            Rectangle().fill(.white.opacity(0.12)).frame(width: 1, height: 16)
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Theme.Palette.mark)
                .frame(width: 9, height: 9)
            Text("Tap \(glyph) · Esc")
                .font(Theme.Typography.badge)
                .foregroundStyle(.white.opacity(0.82))
                .fixedSize()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Hands-free. Tap \(glyph) to finish, Escape to cancel.")
    }
}

private struct BadgeContent: View {
    let symbol: String
    let label: String
    let tint: Color

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(tint)
                .symbolEffect(.bounce, value: label)
            Text(label)
                .font(Theme.Typography.badge)
                .foregroundStyle(.white)
                .lineLimit(1)
        }
    }
}

private extension View {
    /// Warm obsidian frosted glass with a warm hairline and a soft drop shadow, the same in any
    /// system appearance.
    func pillSurface() -> some View {
        background {
            ZStack {
                VisualEffect(material: .hudWindow)
                Theme.Palette.obsidian.opacity(0.86)
            }
            .clipShape(Capsule())
        }
        .overlay(Capsule().strokeBorder(Color(nsColor: NSColor(hex: 0xFFF3E6, alpha: 0.10)), lineWidth: 1))
        .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
        .environment(\.colorScheme, .dark)
    }
}
