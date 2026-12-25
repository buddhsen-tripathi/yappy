import AppKit
import SwiftUI

/// What Yappy Dive draws over the screen: its own cursor, and the marks it leaves on controls.
/// Every position is measured from the top-left of the main display, as Accessibility does.
@MainActor @Observable
final class DiveCanvas {
    /// A control circled by hand, with a note beside it.
    struct Mark: Identifiable, Equatable {
        let id = UUID()
        var frame: CGRect
        var note: String
    }

    var isActive = false
    /// Where Yappy's cursor is; nil while it's in the notch.
    var cursor: CGPoint?
    var isWorking = false
    var marks: [Mark] = []

    /// Moves the cursor there and waits until it arrives: slow enough to follow, quick enough not to wait for.
    func glide(to point: CGPoint) async throws {
        let from = cursor ?? point
        let seconds = Self.duration(from: from, to: point)
        withAnimation(.timingCurve(0.45, 0, 0.1, 1, duration: seconds)) { cursor = point }
        try await Task.sleep(for: .seconds(seconds))
    }

    nonisolated static func duration(from: CGPoint, to: CGPoint) -> Double {
        min(0.75, max(0.22, 0.22 + hypot(to.x - from.x, to.y - from.y) / 2600))
    }
}

/// A clear panel over each screen. It never takes focus or clicks.
@MainActor
final class DiveOverlayController {
    private let canvas: DiveCanvas
    private var panels: [NSPanel] = []

    init(canvas: DiveCanvas) {
        self.canvas = canvas
        observe()
    }

    private func observe() {
        withObservationTracking { update(canvas.isActive) } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func update(_ isActive: Bool) {
        guard isActive == panels.isEmpty else { return }
        guard isActive else {
            panels.forEach { $0.orderOut(nil) }
            panels = []
            return
        }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        panels = NSScreen.screens.map { screen in
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .popUpMenu  // over open menus
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = true
            let origin = CGPoint(x: screen.frame.minX, y: top - screen.frame.maxY)
            let host = NSHostingView(rootView: DiveOverlayView(canvas: canvas, origin: origin))
            host.sizingOptions = []
            panel.contentView = host
            panel.setFrame(screen.frame, display: false)
            panel.orderFrontRegardless()
            return panel
        }
    }
}

struct DiveOverlayView: View {
    let canvas: DiveCanvas
    /// This screen's top-left corner.
    let origin: CGPoint

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                ForEach(canvas.marks) { mark in
                    DiveMarkView(frame: mark.frame.offsetBy(dx: -origin.x, dy: -origin.y), note: mark.note, bounds: proxy.size)
                        .transition(.opacity)
                }
                if let cursor = canvas.cursor {
                    DiveCursor(isWorking: canvas.isWorking)
                        .position(x: cursor.x - origin.x, y: cursor.y - origin.y)
                        .transition(.scale(scale: 0.2).combined(with: .opacity))
                }
            }
            .animation(Theme.Motion.fade, value: canvas.marks.map(\.id))
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Yappy's cursor: an arrow like the user's own, in Yappy's color. Its tip is on the point it acts on, and the rest
/// hangs below and to the right, so what it presses stays readable.
struct DiveCursor: View {
    let isWorking: Bool
    private static let size = CGSize(width: 20, height: 24)

    var body: some View {
        CursorArrow()
            .fill(Theme.Palette.mark)
            .overlay(CursorArrow().stroke(.white, style: StrokeStyle(lineWidth: 2, lineJoin: .round)))
            .frame(width: Self.size.width, height: Self.size.height)
            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            .opacity(isWorking ? 1 : 0.8)
            // Views are placed by their middle: this moves the tip there.
            .offset(x: Self.size.width / 2, y: Self.size.height / 2)
            .animation(Theme.Motion.fade, value: isWorking)
    }
}

/// The tip is the top-left corner.
private struct CursorArrow: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addLines([(0, 0), (1, 0.62), (0.5, 0.68), (0.2, 1)].map { CGPoint(x: rect.minX + rect.width * $0.0, y: rect.minY + rect.height * $0.1) })
        path.closeSubpath()
        return path
    }
}

/// A control circled as if by hand, and a note with an arrow to it.
struct DiveMarkView: View {
    let frame: CGRect
    let note: String
    let bounds: CGSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn: CGFloat = 0
    @State private var noted = false

    var body: some View {
        let layout = DiveMarkLayout(around: frame, note: DiveMarkLayout.size(of: note), in: bounds)
        ZStack(alignment: .topLeading) {
            HandDrawnLoop(rect: layout.loop).trim(from: 0, to: drawn)
                .stroke(.black.opacity(0.25), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                .blur(radius: 3)
            HandDrawnLoop(rect: layout.loop).trim(from: 0, to: drawn)
                .stroke(Theme.Palette.mark, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
            if noted, !note.isEmpty {
                // The dark edge keeps it visible on a white window.
                Arrow(from: layout.arrowStart, to: layout.arrowEnd)
                    .stroke(.black.opacity(0.55), style: StrokeStyle(lineWidth: 5.5, lineCap: .round, lineJoin: .round))
                Arrow(from: layout.arrowStart, to: layout.arrowEnd)
                    .stroke(.white, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                    .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                Text(note)
                    .font(DiveMarkLayout.font)
                    .foregroundStyle(.black.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, DiveMarkLayout.padding.width)
                    .frame(width: layout.bubble.width, height: layout.bubble.height, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white))
                    .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
                    .position(x: layout.bubble.midX, y: layout.bubble.midY)
            }
        }
        .onAppear {
            guard !reduceMotion else { (drawn, noted) = (1, true); return }
            withAnimation(.easeInOut(duration: 0.45)) { drawn = 1 }
            withAnimation(Theme.Motion.pop.delay(0.35)) { noted = true }
        }
    }
}

/// Where a mark's parts go: the loop just outside the control, the note under it (over it near the
/// bottom of the screen), a little to the side so the arrow slants in.
struct DiveMarkLayout: Equatable {
    static let font = Font.system(size: 14, weight: .medium)
    static let padding = CGSize(width: 14, height: 10)
    static let gap: CGFloat = 40, edge: CGFloat = 12, widest: CGFloat = 300

    let loop: CGRect
    let bubble: CGRect
    let arrowStart: CGPoint
    let arrowEnd: CGPoint

    init(around control: CGRect, note: CGSize, in bounds: CGSize) {
        loop = control.insetBy(dx: -min(14, 6 + control.width * 0.08), dy: -min(12, 5 + control.height * 0.18))
        let isBelow = loop.maxY + Self.gap + note.height + Self.edge <= bounds.height
        let leansRight = control.midX < bounds.width / 2
        let x = leansRight ? control.midX + 18 : control.midX - 18 - note.width
        bubble = CGRect(x: min(max(Self.edge, x), max(Self.edge, bounds.width - note.width - Self.edge)),
                        y: isBelow ? loop.maxY + Self.gap : max(Self.edge, loop.minY - Self.gap - note.height),
                        width: note.width, height: note.height)
        let near = min(max(control.midX, bubble.minX + 24), bubble.maxX - 24)
        arrowStart = CGPoint(x: near, y: isBelow ? bubble.minY - 5 : bubble.maxY + 5)
        arrowEnd = CGPoint(x: control.midX, y: isBelow ? loop.maxY + 7 : loop.minY - 7)
    }

    @MainActor static func size(of note: String) -> CGSize {
        let text = NSAttributedString(string: note, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium)])
        let box = text.boundingRect(with: CGSize(width: widest - 2 * padding.width, height: 400),
                                    options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGSize(width: ceil(box.width) + 2 * padding.width + 2, height: ceil(box.height) + 2 * padding.height)
    }
}

/// A loop with a slight wobble that overshoots where it began, as a pen does.
struct HandDrawnLoop: Shape {
    let rect: CGRect

    func path(in _: CGRect) -> Path {
        var path = Path()
        let steps = 90
        for i in 0...steps {
            let turn = Double(i) / Double(steps) * 1.07, angle = turn * 2 * .pi - 2.2
            // Between an ellipse and the control's own box, so corners stay inside on wide buttons.
            func soft(_ v: Double) -> Double { (v < 0 ? -1 : 1) * pow(abs(v), 0.55) }
            let wobble = 1 + 0.018 * sin(angle * 3 + 0.6) + 0.05 * (turn - 0.5) * (rect.height > 60 ? 0.6 : 1)
            let point = CGPoint(x: rect.midX + rect.width / 2 * soft(cos(angle)) * wobble,
                                y: rect.midY + rect.height / 2 * soft(sin(angle)) * wobble)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

private struct Arrow: Shape {
    let from: CGPoint, to: CGPoint

    func path(in _: CGRect) -> Path {
        var path = Path()
        path.move(to: from)
        path.addLine(to: to)
        let angle = atan2(to.y - from.y, to.x - from.x)
        for side in [-0.6, 0.6] {
            path.move(to: to)
            path.addLine(to: CGPoint(x: to.x - 11 * cos(angle + side), y: to.y - 11 * sin(angle + side)))
        }
        return path
    }
}
