import AppKit
import SwiftUI

/// The control Yappy is pointing at: "Yappy, where's dark mode?"
struct ScreenPointer: Equatable, Sendable {
    /// From the top-left of the main display, as Accessibility measures.
    var frame: CGRect
}

/// A ring around the control the user asked about, on whichever screen it's on. It never takes focus
/// or clicks, so the user can click straight through it.
@MainActor
final class PointerRingController {
    private let panel: NSPanel
    private let state: AppState
    private let onDismiss: @MainActor () -> Void
    private var clicks: Any?
    /// Room around the control for the ring, its glow and the way it lands.
    nonisolated static let margin: CGFloat = 36

    init(state: AppState, onDismiss: @escaping @MainActor () -> Void) {
        self.state = state
        self.onDismiss = onDismiss
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .popUpMenu  // over the menu bar and open menus
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        observe()
    }

    private func observe() {
        withObservationTracking {
            update(state.pointer)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func update(_ pointer: ScreenPointer?) {
        guard let pointer else {
            panel.orderOut(nil)
            panel.contentView = nil
            if let clicks { NSEvent.removeMonitor(clicks) }
            clicks = nil
            return
        }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        panel.setFrame(Self.panelFrame(around: pointer.frame, screenTop: top), display: true)
        // Already showing: the control moved (its window did), so the ring follows without landing again.
        if panel.contentView == nil { panel.contentView = NSHostingView(rootView: PointerRing()) }
        panel.orderFrontRegardless()
        if clicks == nil {
            clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.onDismiss() }
            }
        }
    }

    /// Accessibility measures down from the top of the main display, AppKit up from its bottom.
    nonisolated static func panelFrame(around control: CGRect, screenTop: CGFloat) -> NSRect {
        NSRect(x: control.minX, y: screenTop - control.maxY, width: control.width, height: control.height)
            .insetBy(dx: -margin, dy: -margin)
    }
}

/// Lands on the control from a little wider, then breathes.
struct PointerRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var landed = false
    @State private var breathing = false

    var body: some View {
        GeometryReader { proxy in
            let inset = PointerRingController.margin - 5  // the ring sits just outside the control
            let height = proxy.size.height - 2 * inset
            RoundedRectangle(cornerRadius: min(12, height / 2), style: .continuous)
                .strokeBorder(Theme.Palette.mark, lineWidth: 3)
                .shadow(color: Theme.Palette.markLight.opacity(breathing ? 0.75 : 0.35), radius: breathing ? 12 : 6)
                .padding(inset)
                .scaleEffect(landed ? 1 : 1.35)
                .opacity(landed ? 1 : 0)
        }
        .onAppear {
            guard !reduceMotion else { landed = true; return }
            withAnimation(.spring(duration: 0.45, bounce: 0.3)) { landed = true }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true).delay(0.45)) { breathing = true }
        }
        .accessibilityHidden(true)
    }
}
