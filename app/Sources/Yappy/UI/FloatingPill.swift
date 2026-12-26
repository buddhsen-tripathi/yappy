import AppKit
import SwiftUI

/// Where the user put the pill, as fractions of a screen's visible area: the pill's centre across
/// (0 = left, 1 = right) and its bottom edge up (0 = bottom, 1 = top). Fractions rather than points,
/// so the pill lands in the same spot on whichever screen the user is on.
struct PillPosition: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
}

/// A borderless, non-activating panel on the screen the user is working on. It never takes focus, so
/// the app being dictated into keeps the keyboard. Its transparent area passes clicks through; the
/// pill itself can be clicked (same as tapping the key), dragged anywhere, and right-clicked back
/// to the bottom centre.
@MainActor
final class FloatingPillController {
    private let panel: NSPanel
    private let state: AppState
    private let store: PreferencesStore
    private var screenObserver: NSObjectProtocol?
    nonisolated static let size = NSSize(width: 360, height: 72)
    nonisolated static let bottomInset: CGFloat = 28

    init(state: AppState, store: PreferencesStore, onClick: @escaping @MainActor () -> Void = {}) {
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
        // ignoresMouseEvents is left unset on purpose: a clear window then ignores clicks only where it
        // is transparent, so the pill takes clicks and everything around it passes through.
        panel.hidesOnDeactivate = false
        let host = PillHostingView(rootView: PillView(state: state, store: store))
        host.sizingOptions = []
        host.onClick = onClick
        host.onReset = { [weak self] in self?.moved(to: nil) }
        host.onMoved = { [weak self] origin in self?.dropped(at: origin) }
        panel.contentView = host
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { if self?.panel.isVisible == true { self?.place() } }
        }
        observe()
    }

    /// Shows the panel whenever the pill has something to say; SwiftUI animates the content itself.
    private func observe() {
        withObservationTracking {
            update(for: state.phase, always: store.prefs.showPillAlways)
            _ = store.prefs.useNotch
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private var lastPhase: AppState.Phase?

    private func update(for phase: AppState.Phase, always: Bool) {
        defer { lastPhase = phase }
        // On a screen with a notch, the notch island shows all of this.
        if NotchIslandController.activeScreen(prefs: store.prefs) != nil {
            panel.orderOut(nil)
            return
        }
        switch phase {
        case _ where always, .listening, .transcribing, .acting, .error:
            // Each new dictation goes to the screen the user is on, even when the pill never hid.
            if !panel.isVisible || (phase == .listening && lastPhase != .listening) {
                place()
                panel.orderFrontRegardless()
            }
        case .idle, .answering, .diving:
            break  // PillView animates out; the empty transparent panel stays harmlessly on top
        }
    }

    /// The screen the mouse is on: where the user's attention is.
    private var currentScreen: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    private func place() {
        guard let visible = currentScreen?.visibleFrame else { return }
        panel.setFrameOrigin(Self.origin(in: visible, position: store.prefs.pillPosition))
    }

    /// Where the panel goes on a screen: bottom centre by default, or the saved spot, always fully
    /// inside the visible area (menu bar and Dock excluded).
    nonisolated static func origin(in visible: NSRect, position: PillPosition?, size: NSSize = size,
                                   inset: CGFloat = bottomInset) -> NSPoint {
        let x, y: CGFloat
        if let position {
            x = visible.minX + visible.width * position.x - size.width / 2
            y = visible.minY + visible.height * position.y
        } else {
            (x, y) = (visible.midX - size.width / 2, visible.minY + inset)
        }
        return NSPoint(x: min(max(x, visible.minX), visible.maxX - size.width),
                       y: min(max(y, visible.minY), visible.maxY - size.height))
    }

    /// The saved spot for a panel dropped at `origin` on a screen.
    nonisolated static func position(of origin: NSPoint, in visible: NSRect, size: NSSize = size) -> PillPosition {
        PillPosition(x: Double((origin.x + size.width / 2 - visible.minX) / visible.width),
                     y: Double((origin.y - visible.minY) / visible.height))
    }

    private func dropped(at origin: NSPoint) {
        let centre = NSPoint(x: origin.x + Self.size.width / 2, y: origin.y + Self.size.height / 2)
        let screen = NSScreen.screens.first { NSMouseInRect(centre, $0.frame, false) } ?? currentScreen
        guard let visible = screen?.visibleFrame else { return }
        let snapped = Self.origin(in: visible, position: Self.position(of: origin, in: visible))
        panel.setFrameOrigin(snapped)
        moved(to: Self.position(of: snapped, in: visible))
    }

    private func moved(to position: PillPosition?) {
        store.prefs.pillPosition = position
        if position == nil { place() }
    }
}

/// Click, drag and right-click on the pill. A press that moves more than a few points is a drag;
/// otherwise it's a click when the mouse comes back up. A right-click puts the pill back in its default
/// place (not a double-click: its first click would already start or stop a dictation).
final class PillHostingView: NSHostingView<PillView> {
    var onClick: (@MainActor () -> Void)?
    var onReset: (@MainActor () -> Void)?
    var onMoved: (@MainActor (NSPoint) -> Void)?
    private var press: (mouse: NSPoint, origin: NSPoint, dragging: Bool)?
    private static let dragThreshold: CGFloat = 3

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }  // one click, even in the background

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        press = (NSEvent.mouseLocation, window.frame.origin, false)
    }

    override func rightMouseUp(with event: NSEvent) {
        press = nil
        onReset?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, var p = press else { return }
        let now = NSEvent.mouseLocation
        let (dx, dy) = (now.x - p.mouse.x, now.y - p.mouse.y)
        if !p.dragging, hypot(dx, dy) < Self.dragThreshold { return }
        p.dragging = true
        press = p
        window.setFrameOrigin(NSPoint(x: p.origin.x + dx, y: p.origin.y + dy))
        NSCursor.closedHand.set()
    }

    override func mouseUp(with event: NSEvent) {
        defer { press = nil }
        guard let p = press, let window else { return }
        if p.dragging {
            NSCursor.arrow.set()
            onMoved?(window.frame.origin)
        } else {
            onClick?()
        }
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
        case .acting(let badge):
            self = .badge(symbol: badge.symbol, label: badge.canUndo ? "\(badge.label) · Click to undo" : badge.label,
                          isError: false)
        case .error(let message): self = .badge(symbol: "exclamationmark.triangle.fill", label: message, isError: true)
        case .idle, .answering, .diving: self = showAlways ? .resting : .hidden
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
