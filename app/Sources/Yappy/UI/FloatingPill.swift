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

/// The pill's content for each phase, morphing between them with a spring.
struct PillView: View {
    let state: AppState
    let store: PreferencesStore

    var body: some View {
        ZStack {
            if state.phase == .idle, store.prefs.showPillAlways {
                DormantPill()
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            } else if let content {
                PillShell { content }
                    .transition(.asymmetric(insertion: .scale(scale: 0.6).combined(with: .opacity),
                                            removal: .scale(scale: 0.85).combined(with: .opacity)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Theme.Motion.morph, value: state.phase)
        .animation(Theme.Motion.morph, value: store.prefs.showPillAlways)
    }

    private var content: AnyView? {
        switch state.phase {
        case .listening:
            AnyView(ListeningContent(levels: state.levels))
        case .transcribing:
            AnyView(TranscribingContent())
        case .acting(let badge):
            AnyView(BadgeContent(symbol: badge.symbol, label: badge.label, tint: Theme.Palette.success))
        case .error(let message):
            AnyView(BadgeContent(symbol: "exclamationmark.triangle.fill", label: message, tint: Theme.Palette.warning))
        case .idle, .answering:
            nil
        }
    }
}

/// The resting pill: a small dark capsule with a quiet waveform, waiting for the key.
private struct DormantPill: View {
    var body: some View {
        HStack(spacing: 3) {
            ForEach([3.0, 5, 7, 5, 3], id: \.self) { h in
                Capsule().fill(.white.opacity(0.45)).frame(width: 2, height: h)
            }
        }
        .frame(width: 44, height: 14)
        .background(Capsule().fill(Theme.Palette.obsidian.opacity(0.85)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.14)))
        .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
    }
}

/// The capsule every pill state sits in.
private struct PillShell<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(.horizontal, Theme.Spacing.l)
            .frame(height: Theme.Size.pillHeight)
            .yappyGlass(in: Capsule())
            .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
    }
}

private struct ListeningContent: View {
    let levels: [Float]
    @State private var pulse = false

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Circle()
                .fill(Theme.Palette.live)
                .frame(width: 8, height: 8)
                .scaleEffect(pulse ? 1 : 0.7)
                .opacity(pulse ? 1 : 0.6)
                .animation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: pulse)
                .onAppear { pulse = true }
            WaveformView(levels: levels)
                .frame(height: 22)
        }
    }
}

private struct TranscribingContent: View {
    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: "waveform")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.Palette.accent)
                .symbolEffect(.variableColor.iterative, options: .repeating)
            ShimmerText(text: "Transcribing")
        }
    }
}

/// Text with a soft highlight sweeping across it.
private struct ShimmerText: View {
    let text: String

    var body: some View {
        TimelineView(.animation) { timeline in
            let phase = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
            Text(text)
                .font(Theme.Typography.badge)
                .foregroundStyle(Theme.Palette.inkSecondary)
                .overlay {
                    LinearGradient(stops: [.init(color: .clear, location: phase - 0.25),
                                           .init(color: Theme.Palette.ink, location: phase),
                                           .init(color: .clear, location: phase + 0.25)],
                                   startPoint: .leading, endPoint: .trailing)
                        .mask(Text(text).font(Theme.Typography.badge))
                }
        }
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
                .foregroundStyle(Theme.Palette.ink)
                .lineLimit(1)
        }
    }
}
