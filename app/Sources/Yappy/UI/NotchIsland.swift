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
    /// Room for the island's biggest shape (a notch, an answer's question and `answerLines` lines);
    /// everything transparent passes clicks through.
    nonisolated static let canvas = NSSize(width: 640, height: 340)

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
        // An answer and Yappy Dive show at the top of any screen, notch or not.
        let needsIsland = phase == .answering || phase == .diving
        let starting = (phase == .listening || needsIsland) && lastPhase != phase
        guard starting || !panel.isVisible else { return }
        let screen: NSScreen
        if let active = Self.activeScreen(prefs: store.prefs), let notch = NotchMetrics.of(active) {
            screen = active
            layout.notch = notch
        } else if needsIsland, let current = Self.mouseScreen {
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
    /// SwiftUI sees the click first, so a source link opens; then the click does what it always does.
    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        onClick?()
    }
}

/// What the island shows; each has its own shape.
enum IslandMode: Equatable {
    case rest
    case listening(handsFree: Bool, text: String)
    case transcribing(text: String)
    case badge(symbol: String, label: String, isError: Bool, canUndo: Bool)
    case answer(question: String, text: String, isDone: Bool, sources: [URL] = [])
    case dive(Dive)

    init(phase: AppState.Phase, handsFree: Bool, liveText: String, answer: Answer = Answer(), dive: Dive = Dive()) {
        switch phase {
        case .listening: self = .listening(handsFree: handsFree, text: liveText)
        case .transcribing: self = .transcribing(text: liveText)
        case .acting(let badge):
            self = .badge(symbol: badge.symbol, label: badge.label, isError: false, canUndo: badge.canUndo)
        case .error(let message):
            self = .badge(symbol: "exclamationmark.triangle.fill", label: message, isError: true, canUndo: false)
        case .answering:
            self = .answer(question: answer.question, text: answer.text, isDone: answer.isDone, sources: answer.sources)
        case .diving: self = .dive(dive)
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

    /// Whether anything hangs below the notch's band.
    var hasDrop: Bool {
        switch self {
        case .rest: false
        case .listening(let handsFree, let text): handsFree || !text.isEmpty
        case .transcribing(let text): !text.isEmpty
        case .badge, .answer, .dive: true
        }
    }

    /// The island's width around a notch: the notch alone at rest, wings while listening, wider when
    /// something hangs below. Its height follows what it shows (`NotchIslandView`), capped by line limits.
    func width(around notch: NotchMetrics) -> CGFloat {
        let ears = 2 * IslandMetrics.earRadius
        let wings = notch.width + 2 * IslandMetrics.wing + ears
        switch self {
        case .rest: return notch.width + ears
        case .badge, .dive: return max(wings, IslandMetrics.badgeWidth)
        case .listening(true, ""): return max(wings, IslandMetrics.badgeWidth)
        default: return hasDrop ? max(wings, IslandMetrics.dropWidth) : wings
        }
    }

    /// The newest words, enough to fill `lines` lines: older ones give way at the start.
    static func tail(_ text: String, lines: Int, perLine: Int = IslandMetrics.transcriptCharactersPerLine) -> String {
        let room = lines * perLine
        guard text.count > room else { return text }
        let end = text.suffix(room - 1)
        let start = end.firstIndex(of: " ").map { end.index(after: $0) } ?? end.startIndex
        return "…" + end[start...]
    }
}

enum IslandMetrics {
    static let wing: CGFloat = 46
    static let dropWidth: CGFloat = 440
    static let badgeWidth: CGFloat = 340
    static let earRadius: CGFloat = 8
    static let bottomRadius: CGFloat = 18
    /// The island grows down with what it shows: the live transcript to this many lines (then the
    /// oldest words give way), an answer to this many.
    static let transcriptLines = 4
    static let answerLines = 12
    /// Fewer than fit on a line of the transcript at its width, so trimmed text never wraps past the limit.
    static let transcriptCharactersPerLine = 52
}

struct NotchIslandView: View {
    let state: AppState
    let store: PreferencesStore
    let layout: NotchLayout

    var body: some View {
        let mode = IslandMode(phase: state.phase, handsFree: state.isHandsFree, liveText: state.liveText,
                              answer: state.answer, dive: state.dive)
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
        VStack(spacing: 0) {
            // The notch's own band: the wings sit either side of the camera.
            HStack(spacing: 0) {
                leftWing(mode).frame(width: IslandMetrics.wing)
                Spacer(minLength: notch.width)
                rightWing(mode).frame(width: IslandMetrics.wing)
            }
            .padding(.horizontal, IslandMetrics.earRadius)
            .frame(height: notch.height)
            if mode.hasDrop {
                // Laid out at its own height, so the island grows down with what it shows.
                drop(mode)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .padding(.horizontal, IslandMetrics.earRadius + IslandMetrics.bottomRadius)
                    .padding(.top, 4)
                    .padding(.bottom, 10)
                    .transition(.opacity)
            }
        }
        .frame(width: mode.width(around: notch), alignment: .top)
        .fixedSize(horizontal: false, vertical: true)  // as tall as what it shows; line limits cap it
        // Clipped to the outline, not the frame: text fading out as the island shrinks never shows
        // in the ears beside it.
        .clipShape(NotchShape(earRadius: IslandMetrics.earRadius, bottomRadius: mode == .rest ? 6 : IslandMetrics.bottomRadius))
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
        case .dive(let dive):
            if dive.step == .working {
                VocalBarsShimmer().frame(width: 20, height: 20)
            } else {
                VocalBarsMeter(levels: state.levels).frame(width: 20, height: 20)
            }
        case .transcribing, .answer(_, _, false, _):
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
        case .dive:
            // Stop: a click on it (or anywhere on the island) ends Dive.
            RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(.black).frame(width: 8, height: 8)
                .frame(width: 18, height: 18)
                .background(Circle().fill(.white))
                .help("End Yappy Dive")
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
        case .answer(let question, let text, let isDone, let sources):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: sources.isEmpty ? "sparkles" : "magnifyingglass").foregroundStyle(Theme.Palette.markLight)
                    Text(question).lineLimit(1).truncationMode(.tail)
                }
                .font(Theme.Typography.caption)
                .foregroundStyle(.white.opacity(0.6))
                Text(text.isEmpty ? "Thinking…" : text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(text.isEmpty ? 0.5 : 0.92))
                    .lineSpacing(2)
                    .lineLimit(IslandMetrics.answerLines)
                    .truncationMode(.tail)
                    .animation(Theme.Motion.fade, value: text)
                if isDone, !sources.isEmpty {
                    SourceChips(sources: sources).transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .dive(let dive):
            DiveStatus(dive: dive)
        case .rest:
            EmptyView()
        }
    }

    /// The words heard so far, newest at the end. The island grows a line at a time; past
    /// `transcriptLines`, the oldest words give way.
    private func transcript(_ text: String) -> some View {
        Text(IslandMode.tail(text, lines: IslandMetrics.transcriptLines))
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(0.9))
            .lineSpacing(2)
            .lineLimit(IslandMetrics.transcriptLines)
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
        case .dive(let dive): "Yappy Dive. \(dive.question.isEmpty ? dive.heard : dive.question) \(dive.note)"
        case .badge(_, let label, _, let canUndo): canUndo ? "\(label). Click to undo." : label
        case .answer(let question, let text, _, let sources):
            "\(question). \(text)" + (sources.isEmpty ? "" : " Sources: " + sources.compactMap(SourceChips.site).joined(separator: ", "))
        }
    }
}

/// What Yappy Dive heard, and under it what it's doing about it.
struct DiveStatus: View {
    let dive: Dive

    var body: some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.95))
                .lineLimit(2)
                .truncationMode(.head)
                .contentTransition(.opacity)
            if !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(dive.isProblem && dive.step == .listening ? Theme.Palette.markLight : .white.opacity(0.62))
                    .lineLimit(8)
                    .contentTransition(.opacity)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .animation(Theme.Motion.fade, value: dive)
    }

    private var title: String {
        switch dive.step {
        case .listening: "Listening"
        case .hearing: dive.heard.isEmpty ? "Listening" : dive.heard
        case .working: dive.heard.capitalizingFirst
        case .asking: dive.question
        }
    }

    private var detail: String {
        switch dive.step {
        case .listening: dive.note.isEmpty ? "Say what to do. “Stop” ends it." : dive.note
        case .hearing: ""
        case .working: dive.note.isEmpty ? "Working" : dive.note
        case .asking: "Say yes or no"
        }
    }
}

/// Where a search answer came from: the sites, numbered, each a link.
struct SourceChips: View {
    let sources: [URL]
    static let shown = 3

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(sources.prefix(Self.shown).enumerated()), id: \.offset) { index, url in
                if let site = Self.site(url) {
                    Link(destination: url) {
                        HStack(spacing: 4) {
                            Text("\(index + 1)").foregroundStyle(Theme.Palette.markLight)
                            Text(site).foregroundStyle(.white.opacity(0.8)).lineLimit(1).truncationMode(.middle)
                        }
                        .font(Theme.Typography.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(.white.opacity(0.1)))
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .help(url.absoluteString)
                }
            }
        }
    }

    /// "en.wikipedia.org" → "wikipedia.org"; "www." and the like dropped.
    static func site(_ url: URL) -> String? {
        guard let host = url.host()?.lowercased() else { return nil }
        let parts = host.split(separator: ".")
        guard parts.count > 2 else { return host }
        let shortTLDs: Set<Substring> = ["co", "com", "org", "net", "gov", "ac", "edu"]
        let keep = shortTLDs.contains(parts[parts.count - 2]) && parts.count > 2 ? 3 : 2
        return parts.suffix(keep).joined(separator: ".")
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
