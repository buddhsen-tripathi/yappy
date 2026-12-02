import SwiftUI

/// The Y-Wave monogram: a bold Y (two arms flowing into a grounded stem) flanked by two short
/// rounded bars. Read across, the five uprights are a waveform; read whole, they're a "Y".
///
/// Drawn in a 100-unit box; `weight` is the Y's stroke width in those units. `level` scales the
/// side bars (1 at rest), so the mark can speak while Yappy listens.
struct YWaveShape: Shape {
    var weight: CGFloat = 14
    var level: CGFloat = 1

    var animatableData: CGFloat {
        get { level }
        set { level = newValue }
    }

    static let armTops = [CGPoint(x: 28, y: 19), CGPoint(x: 72, y: 19)]
    static let center = CGPoint(x: 50, y: 49)
    static let foot = CGPoint(x: 50, y: 82)
    /// Side bar centres; each bar is `barHalfHeight` tall either side of the centre line at rest.
    static let barX: [CGFloat] = [15, 85]
    static let barHalfHeight: CGFloat = 12

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 100
        let origin = CGPoint(x: rect.midX - 50 * scale, y: rect.midY - 50 * scale)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: origin.x + x * scale, y: origin.y + y * scale) }

        let style = StrokeStyle(lineWidth: weight * scale, lineCap: .round, lineJoin: .round)
        var arms = Path()
        arms.move(to: p(Self.armTops[0].x, Self.armTops[0].y))
        arms.addLine(to: p(Self.center.x, Self.center.y))
        arms.addLine(to: p(Self.armTops[1].x, Self.armTops[1].y))
        var stem = Path()
        stem.move(to: p(Self.center.x, Self.center.y))
        stem.addLine(to: p(Self.foot.x, Self.foot.y))

        // Bars are a touch slimmer than the Y so the letter stays the hero.
        let barStyle = StrokeStyle(lineWidth: weight * 0.82 * scale, lineCap: .round)
        let half = max(0.5, Self.barHalfHeight * level)
        var bars = Path()
        for x in Self.barX {
            bars.move(to: p(x, Self.center.y - half))
            bars.addLine(to: p(x, Self.center.y + half))
        }
        // One outline, so joints fill cleanly and template rendering has no seams.
        return arms.strokedPath(style).union(stem.strokedPath(style)).union(bars.strokedPath(barStyle))
    }
}

/// The mark in the UI: bare (the navigation rail) or on its obsidian tile (menus, welcome).
struct BrandMark: View {
    enum Style { case plain, tile }

    var size: CGFloat = 24
    var style = Style.plain
    /// While true the side bars rise and fall like a level meter and the mark glows.
    var isLive = false

    var body: some View {
        switch style {
        case .plain:
            TimelineView(.animation(paused: !isLive)) { timeline in
                YWaveShape(weight: 15, level: isLive ? Self.level(at: timeline.date) : 1)
                    .fill(Theme.Palette.mark)
                    .frame(width: size, height: size)
                    .shadow(color: Theme.Palette.accent.opacity(isLive ? 0.6 : 0), radius: size * 0.3)
            }
            .animation(Theme.Motion.fade, value: isLive)
        case .tile:
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(Theme.Palette.obsidian)
                .overlay(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .clear], startPoint: .top, endPoint: .center)))
                .overlay(YWaveShape().fill(Theme.Palette.mark).padding(size * 0.16))
                .frame(width: size, height: size)
        }
    }

    /// Side-bar height while live: a soft 1.6 Hz swell between 55% and 145% of rest.
    static func level(at date: Date) -> CGFloat {
        1 + 0.45 * CGFloat(sin(date.timeIntervalSinceReferenceDate * 2 * .pi * 1.6))
    }
}
