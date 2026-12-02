import SwiftUI

/// The Y-Wave monogram: two angled arms and a grounded stem, three rounded strokes converging on
/// a small node. It reads as a geometric "Y" and as a voice: a source with its signal around it.
///
/// Drawn in a 100-unit box. The gaps around the node stay the same width at any stroke weight, so
/// heavier small-size variants (the menu bar) stay crisp instead of closing up.
struct YWaveShape: Shape {
    /// Stroke width, in units of the 100-unit box.
    var weight: CGFloat = 11.5
    /// Clear space between each stroke and the node.
    var gap: CGFloat = 3.5
    /// Node radius.
    var node: CGFloat = 5.5

    static let armTops = [CGPoint(x: 26, y: 17), CGPoint(x: 74, y: 17)]
    static let center = CGPoint(x: 50, y: 50)
    static let foot = CGPoint(x: 50, y: 83)

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 100
        let origin = CGPoint(x: rect.midX - 50 * scale, y: rect.midY - 50 * scale)
        func p(_ q: CGPoint) -> CGPoint { CGPoint(x: origin.x + q.x * scale, y: origin.y + q.y * scale) }

        // Each stroke ends where its round cap just clears the node by `gap`.
        let reach = node + gap + weight / 2
        var strokes = Path()
        for top in Self.armTops {
            let dx = top.x - Self.center.x, dy = top.y - Self.center.y
            let length = (dx * dx + dy * dy).squareRoot()
            strokes.move(to: p(top))
            strokes.addLine(to: p(CGPoint(x: Self.center.x + dx / length * reach, y: Self.center.y + dy / length * reach)))
        }
        strokes.move(to: p(CGPoint(x: Self.center.x, y: Self.center.y + reach)))
        strokes.addLine(to: p(Self.foot))

        var mark = strokes.strokedPath(StrokeStyle(lineWidth: weight * scale, lineCap: .round))
        let c = p(Self.center)
        mark.addEllipse(in: CGRect(x: c.x - node * scale, y: c.y - node * scale, width: 2 * node * scale, height: 2 * node * scale))
        return mark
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
            YWaveShape(weight: 12, gap: 4, node: 6)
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
