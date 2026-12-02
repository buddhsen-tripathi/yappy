import SwiftUI

/// The Vocal Bars Y: five rounded uprights that read across as a waveform and together carve a
/// "Y". The two arms rise high, the stem drops low between them, two short pulse bars sit outside.
///
/// The bars are exactly those of `yappy-mark.svg`, in its 100-unit box. `scales` stretches each
/// bar (1 at rest) so the mark can move with the voice: pulse bars and arms grow about their
/// centres, the stem from its foot, so the Y silhouette holds at any level.
struct YWaveShape: Shape {
    /// Per-bar height multipliers, left to right; missing entries count as 1.
    var scales: [CGFloat] = []

    enum Anchor: Sendable { case center, bottom }

    /// Left pulse, left arm, stem, right arm, right pulse.
    nonisolated static let bars: [CGRect] = [
        CGRect(x: 11, y: 26, width: 10, height: 20),
        CGRect(x: 27.25, y: 18, width: 11.5, height: 38),
        CGRect(x: 43.75, y: 44, width: 12.5, height: 41),
        CGRect(x: 61.25, y: 18, width: 11.5, height: 38),
        CGRect(x: 79, y: 26, width: 10, height: 20),
    ]
    nonisolated static let anchors: [Anchor] = [.center, .center, .bottom, .center, .center]
    /// Bounds of the resting mark in the 100-unit box.
    nonisolated static let restingBounds = bars.reduce(CGRect.null) { $0.union($1) }

    /// Bar `index` at `scale`, kept inside the 100-unit box and never shorter than it is wide.
    nonisolated static func bar(_ index: Int, scale: CGFloat) -> CGRect {
        let rest = bars[index]
        let limit: CGFloat
        switch anchors[index] {
        case .center: limit = 2 * min(rest.midY, 100 - rest.midY)
        case .bottom: limit = rest.maxY
        }
        let height = min(limit, max(rest.width, rest.height * scale))
        switch anchors[index] {
        case .center: return CGRect(x: rest.minX, y: rest.midY - height / 2, width: rest.width, height: height)
        case .bottom: return CGRect(x: rest.minX, y: rest.maxY - height, width: rest.width, height: height)
        }
    }

    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 100
        let origin = CGPoint(x: rect.midX - 50 * unit, y: rect.midY - 50 * unit)
        var path = Path()
        for index in Self.bars.indices {
            let bar = Self.bar(index, scale: index < scales.count ? scales[index] : 1)
            let placed = CGRect(x: origin.x + bar.minX * unit, y: origin.y + bar.minY * unit,
                                width: bar.width * unit, height: bar.height * unit)
            path.addRoundedRect(in: placed, cornerSize: CGSize(width: placed.width / 2, height: placed.width / 2))
        }
        return path
    }
}

/// The mark in the UI: bare (the navigation rail) or on its obsidian tile (menus, welcome).
struct BrandMark: View {
    enum Style { case plain, tile }

    var size: CGFloat = 24
    var style = Style.plain
    /// While true the outer bars breathe and the mark glows softly.
    var isLive = false

    var body: some View {
        switch style {
        case .plain:
            TimelineView(.animation(paused: !isLive)) { timeline in
                YWaveShape(scales: isLive ? Self.breath(at: timeline.date) : [])
                    .fill(Theme.Palette.mark)
                    .frame(width: size, height: size)
                    .shadow(color: Theme.Palette.accent.opacity(isLive ? 0.55 : 0), radius: size * 0.3)
            }
            .animation(Theme.Motion.fade, value: isLive)
        case .tile:
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(Theme.Palette.obsidian)
                .overlay(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.12), .clear], startPoint: .top, endPoint: .center)))
                .overlay(YWaveShape().fill(Theme.Palette.mark).padding(size * 0.14))
                .frame(width: size, height: size)
        }
    }

    /// A slow breath for the rail mark: the pulse bars swell most, the arms follow a beat behind,
    /// the stem stays put.
    nonisolated static func breath(at date: Date) -> [CGFloat] {
        let t = date.timeIntervalSinceReferenceDate * 2 * .pi * 1.2
        let outer = 1 + 0.38 * CGFloat(sin(t))
        let arms = 1 + 0.1 * CGFloat(sin(t - 0.9))
        return [outer, arms, 1, arms, outer]
    }
}
