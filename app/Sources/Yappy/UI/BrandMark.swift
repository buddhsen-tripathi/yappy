import SwiftUI

/// The Y-Wave monogram: two angled arms flowing into a grounded stem, one continuous rounded
/// stroke. It reads as a geometric "Y" and as a voice: two signals meeting in one.
///
/// Drawn in a 100-unit box; `weight` is the stroke width in those units.
struct YWaveShape: Shape {
    var weight: CGFloat = 12

    static let armTops = [CGPoint(x: 26, y: 17), CGPoint(x: 74, y: 17)]
    static let center = CGPoint(x: 50, y: 52)
    static let foot = CGPoint(x: 50, y: 83)

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 100
        let origin = CGPoint(x: rect.midX - 50 * scale, y: rect.midY - 50 * scale)
        func p(_ q: CGPoint) -> CGPoint { CGPoint(x: origin.x + q.x * scale, y: origin.y + q.y * scale) }

        let style = StrokeStyle(lineWidth: weight * scale, lineCap: .round, lineJoin: .round)
        var arms = Path()
        arms.move(to: p(Self.armTops[0]))
        arms.addLine(to: p(Self.center))
        arms.addLine(to: p(Self.armTops[1]))
        var stem = Path()
        stem.move(to: p(Self.center))
        stem.addLine(to: p(Self.foot))
        // One outline, so the joint fills cleanly and template rendering has no seams.
        return arms.strokedPath(style).union(stem.strokedPath(style))
    }
}

/// The mark in the UI: bare (the navigation rail) or on its obsidian tile (menus, welcome).
struct BrandMark: View {
    enum Style { case plain, tile }

    var size: CGFloat = 24
    var style = Style.plain

    var body: some View {
        switch style {
        case .plain:
            YWaveShape(weight: 13)
                .fill(Theme.Palette.mark)
                .frame(width: size, height: size)
        case .tile:
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(Theme.Palette.obsidian)
                .overlay(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .clear], startPoint: .top, endPoint: .center)))
                .overlay(YWaveShape().fill(Theme.Palette.mark).padding(size * 0.16))
                .frame(width: size, height: size)
        }
    }
}
