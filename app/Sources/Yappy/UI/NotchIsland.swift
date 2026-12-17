import AppKit
import SwiftUI

/// The camera notch of a MacBook's built-in display, in points.
struct NotchMetrics: Equatable, Sendable {
    let width: CGFloat
    let height: CGFloat

    /// The notch from the screen's safe area: the strips left and right of it are what the menu bar
    /// can use, so the notch is what's left between them. Nil on screens without one.
    @MainActor
    static func of(_ screen: NSScreen) -> NotchMetrics? {
        guard let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { return nil }
        return measure(screenWidth: screen.frame.width, leftWidth: left.width, rightWidth: right.width,
                       topInset: screen.safeAreaInsets.top)
    }

    nonisolated static func measure(screenWidth: CGFloat, leftWidth: CGFloat, rightWidth: CGFloat,
                                    topInset: CGFloat) -> NotchMetrics? {
        let width = screenWidth - leftWidth - rightWidth
        guard topInset > 0, width > 0 else { return nil }
        return NotchMetrics(width: width, height: topInset)
    }
}

/// Yappy in the notch: black wings grow out of the camera notch while it listens, and it drops down
/// for the live transcript, for what happened, and for answers. At rest it's the notch itself. On a
/// screen with no notch the floating pill does this job, except answers: the island hangs from the
/// middle of the menu bar for those.
@MainActor
final class NotchIslandController {
    private let panel: NSPanel
    private let state: AppState
    private let store: PreferencesStore
    private let layout = NotchLayout()
    /// Room for the island's biggest shape; everything transparent passes clicks through.
    nonisolated static let canvas = NSSize(width: 640, height: 220)

    init(state: AppState, store: PreferencesStore, onClick: @escaping @MainActor () -> Void = {}) {
        self.state = state
        self.store = store
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.canvas),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar  // above the menu bar, which it sits in
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        let host = NotchHostingView(rootView: NotchIslandView(state: state, store: store, layout: layout))
        host.sizingOptions = []
        host.onClick = onClick
        panel.contentView = host
        observe()
    }

    /// The built-in screen with a notch, when the user wants the notch and is working on that screen.
    static func activeScreen(prefs: Preferences) -> NSScreen? {
        guard prefs.useNotch, let current = mouseScreen, NotchMetrics.of(current) != nil else { return nil }
        return current
    }

    /// The screen the mouse is on: where the user's attention is.
    static var mouseScreen: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    /// No notch: a zero-width one the height of the menu bar, so the island hangs from its middle.
    static func menuBarStub(_ screen: NSScreen) -> NotchMetrics {
        NotchMetrics(width: 0, height: max(24, screen.frame.maxY - screen.visibleFrame.maxY))
    }

    private func observe() {
        withObservationTracking {
            update(for: state.phase)
            _ = store.prefs.useNotch
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private var lastPhase: AppState.Phase?

    private func update(for phase: AppState.Phase) {
        defer { lastPhase = phase }
        let answering = phase == .answering
        let starting = (phase == .listening && lastPhase != .listening) || (answering && lastPhase != .answering)
        guard starting || !panel.isVisible else { return }
        let screen: NSScreen
        if let active = Self.activeScreen(prefs: store.prefs), let notch = NotchMetrics.of(active) {
            screen = active
            layout.notch = notch
        } else if answering, let current = Self.mouseScreen {
            screen = current
            layout.notch = NotchMetrics.of(current) ?? Self.menuBarStub(current)
        } else {
            layout.notch = nil
            panel.orderOut(nil)
            return
        }
        let frame = screen.frame
        panel.setFrameOrigin(NSPoint(x: frame.midX - Self.canvas.width / 2, y: frame.maxY - Self.canvas.height))
        panel.orderFrontRegardless()
    }
}

/// The notch the island grows from; nil hides it.
@MainActor @Observable
final class NotchLayout {
    var notch: NotchMetrics?
}

/// A click on the island does what a click on the pill does.
final class NotchHostingView: NSHostingView<NotchIslandView> {
    var onClick: (@MainActor () -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) { onClick?() }
}

/// What the island shows; each has its own shape.
enum IslandMode: Equatable {
    case rest
    case listening(handsFree: Bool, text: String)
    case transcribing(text: String)
    case badge(symbol: String, label: String, isError: Bool, canUndo: Bool)
    case answer(question: String, text: String, isDone: Bool)

    init(phase: AppState.Phase, handsFree: Bool, liveText: String, answer: Answer = Answer()) {
        switch phase {
        case .listening: self = .listening(handsFree: handsFree, text: liveText)
        case .transcribing: self = .transcribing(text: liveText)
        case .acting(let badge):
            self = .badge(symbol: badge.symbol, label: badge.label, isError: false, canUndo: badge.canUndo)
        case .error(let message):
            self = .badge(symbol: "exclamationmark.triangle.fill", label: message, isError: true, canUndo: false)
        case .answering: self = .answer(question: answer.question, text: answer.text, isDone: answer.isDone)
        case .idle: self = .rest
        }
    }

    /// Words heard so far, shown under the notch.
    var text: String {
        switch self {
        case .listening(_, let text), .transcribing(let text): text
        default: ""
        }
    }

    /// The island's size around a notch: the notch alone at rest, wings while listening, a drop-down
    /// for words and badges.
    func size(around notch: NotchMetrics) -> CGSize {
        let ears = 2 * IslandMetrics.earRadius
        let wings = CGSize(width: notch.width + 2 * IslandMetrics.wing + ears, height: notch.height)
        let drop = CGSize(width: max(wings.width, IslandMetrics.dropWidth), height: notch.height + IslandMetrics.dropHeight)
        let line = CGSize(width: max(wings.width, IslandMetrics.badgeWidth), height: notch.height + IslandMetrics.badgeHeight)
        switch self {
        case .rest: return CGSize(width: notch.width + ears, height: notch.height)
        case .listening(let handsFree, let text): return !text.isEmpty ? drop : handsFree ? line : wings
        case .transcribing(let text): return text.isEmpty ? wings : drop
        case .badge: return line
        case .answer(_, let text, _):
            let lines = min(IslandMetrics.answerLines, max(1, Int((Double(text.count) / IslandMetrics.charactersPerLine).rounded(.up))))
            return CGSize(width: max(wings.width, IslandMetrics.dropWidth),
                          height: notch.height + IslandMetrics.questionHeight + CGFloat(lines) * IslandMetrics.answerLineHeight + 18)
        }
    }
}

enum IslandMetrics {
    static let wing: CGFloat = 46
    static let dropWidth: CGFloat = 440
    static let dropHeight: CGFloat = 52
    static let badgeWidth: CGFloat = 340
    static let badgeHeight: CGFloat = 34
    static let earRadius: CGFloat = 8
    static let bottomRadius: CGFloat = 18
    /// An answer shows up to this many lines; the island grows with it.
    static let answerLines = 6
    static let answerLineHeight: CGFloat = 17
    static let questionHeight: CGFloat = 22
    /// Roughly what fits on a line of the answer, for sizing before it's laid out.
    static let charactersPerLine = 56.0
}

struct NotchIslandView: View {
    let state: AppState
    let store: PreferencesStore
    let layout: NotchLayout

    var body: some View {
        let mode = IslandMode(phase: state.phase, handsFree: state.isHandsFree, liveText: state.liveText,
                              answer: state.answer)
        VStack(spacing: 0) {
            if let notch = layout.notch {
                island(mode, notch: notch)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }

    private func island(_ mode: IslandMode, notch: NotchMetrics) -> some View {
        let size = mode.size(around: notch)
        return VStack(spacing: 0) {
            // The notch's own band: the wings sit either side of the camera.
            HStack(spacing: 0) {
                leftWing(mode).frame(width: IslandMetrics.wing)
                Spacer(minLength: notch.width)
                rightWing(mode).frame(width: IslandMetrics.wing)
            }
            .padding(.horizontal, IslandMetrics.earRadius)
            .frame(height: notch.height)
            drop(mode)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.horizontal, IslandMetrics.earRadius + IslandMetrics.bottomRadius)
                .padding(.top, 2)
                .padding(.bottom, 8)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .clipped()
        .background(NotchShape(earRadius: IslandMetrics.earRadius, bottomRadius: mode == .rest ? 6 : IslandMetrics.bottomRadius)
            .fill(.black))
        .contentShape(NotchShape(earRadius: 0, bottomRadius: IslandMetrics.bottomRadius))
        .opacity(mode == .rest ? 0 : 1)
        .animation(Theme.Motion.morph, value: mode)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel(mode))
    }

    @ViewBuilder
    private func leftWing(_ mode: IslandMode) -> some View {
        switch mode {
        case .listening:
            VocalBarsMeter(levels: state.levels).frame(width: 20, height: 20)
        case .transcribing, .answer(_, _, false):
            VocalBarsShimmer().frame(width: 20, height: 20)
        case .badge, .rest, .answer:
            Color.clear
        }
    }

    @ViewBuilder
    private func rightWing(_ mode: IslandMode) -> some View {
        switch mode {
        case .listening(let handsFree, _):
            if handsFree {
                RoundedRectangle(cornerRadius: 2, style: .continuous).fill(Theme.Palette.mark).frame(width: 9, height: 9)
            } else {
                Circle().fill(Theme.Palette.live).frame(width: 7, height: 7)
            }
        default:
            Color.clear
        }
    }

    @ViewBuilder
    private func drop(_ mode: IslandMode) -> some View {
        switch mode {
        case .listening(let handsFree, let text):
            if text.isEmpty {
                if handsFree { hint }
            } else {
                transcript(text)
            }
        case .transcribing(let text):
            if !text.isEmpty { transcript(text) }
        case .badge(let symbol, let label, let isError, let canUndo):
            HStack(spacing: Theme.Spacing.s) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(isError ? Theme.Palette.warning : Theme.Palette.markLight)
                    .symbolEffect(.bounce, value: label)
                Text(label)
                    .font(Theme.Typography.badge)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if canUndo {
                    Text("Click to undo")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .frame(maxWidth: .infinity)
        case .answer(let question, let text, _):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").foregroundStyle(Theme.Palette.markLight)
                    Text(question).lineLimit(1).truncationMode(.tail)
                }
                .font(Theme.Typography.caption)
                .foregroundStyle(.white.opacity(0.6))
                Text(text.isEmpty ? "Thinking…" : text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(text.isEmpty ? 0.5 : 0.92))
                    .lineLimit(IslandMetrics.answerLines)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .animation(Theme.Motion.fade, value: text)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .rest:
            EmptyView()
        }
    }

    /// The last words heard, newest at the end; older words slide off the start.
    private func transcript(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(0.9))
            .lineLimit(2)
            .truncationMode(.head)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentTransition(.opacity)
            .animation(Theme.Motion.fade, value: text)
    }

    private var hint: some View {
        Text("Tap \(store.prefs.hotkey.glyph) to finish · Esc to cancel")
            .font(Theme.Typography.caption)
            .foregroundStyle(.white.opacity(0.6))
            .frame(maxWidth: .infinity)
    }

    private func accessibilityLabel(_ mode: IslandMode) -> String {
        switch mode {
        case .rest: ""
        case .listening(let handsFree, let text): (handsFree ? "Listening hands-free. " : "Listening. ") + text
        case .transcribing: "Transcribing"
        case .badge(_, let label, _, let canUndo): canUndo ? "\(label). Click to undo." : label
        case .answer(let question, let text, _): "\(question). \(text)"
        }
    }
}

/// The notch's outline grown larger: flat along the top of the screen, small inward curves where it
/// meets the menu bar (like the hardware notch), and rounded bottom corners.
struct NotchShape: Shape {
    var earRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(earRadius, bottomRadius) }
        set { (earRadius, bottomRadius) = (newValue.first, newValue.second) }
    }

    func path(in rect: CGRect) -> Path {
        let ear = min(earRadius, rect.width / 4)
        let bottom = min(bottomRadius, (rect.height) / 2, (rect.width - 2 * ear) / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        // Right ear: curves in from the top edge to the island's side.
        p.addQuadCurve(to: CGPoint(x: rect.maxX - ear, y: rect.minY + ear),
                       control: CGPoint(x: rect.maxX - ear, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - ear, y: rect.maxY - bottom))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - ear - bottom, y: rect.maxY),
                       control: CGPoint(x: rect.maxX - ear, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + ear + bottom, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.minX + ear, y: rect.maxY - bottom),
                       control: CGPoint(x: rect.minX + ear, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + ear, y: rect.minY + ear))
        p.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY),
                       control: CGPoint(x: rect.minX + ear, y: rect.minY))
        p.closeSubpath()
        return p
    }
}
