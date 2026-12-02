import SwiftUI

/// The five Vocal Bars Y bars drawn one by one, so each can take its own height and brightness.
/// The ember gradient spans the whole mark, as in the logo.
struct VocalBars: View {
    /// Per-bar height multipliers (see `YWaveShape.bar`); missing entries count as 1.
    var scales: [CGFloat] = []
    /// Per-bar opacity; missing entries count as 1.
    var brightness: [Double] = []

    var body: some View {
        Canvas { context, size in
            let unit = min(size.width, size.height) / 100
            let origin = CGPoint(x: size.width / 2 - 50 * unit, y: size.height / 2 - 50 * unit)
            let gradient = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [Theme.Palette.markLight, Theme.Palette.markDeep]),
                startPoint: origin, endPoint: CGPoint(x: origin.x + 100 * unit, y: origin.y + 100 * unit))
            for i in YWaveShape.bars.indices {
                let bar = YWaveShape.bar(i, scale: i < scales.count ? scales[i] : 1)
                let rect = CGRect(x: origin.x + bar.minX * unit, y: origin.y + bar.minY * unit,
                                  width: bar.width * unit, height: bar.height * unit)
                var layer = context
                layer.opacity = i < brightness.count ? brightness[i] : 1
                layer.fill(Path(roundedRect: rect, cornerRadius: rect.width / 2), with: gradient)
            }
        }
    }
}

/// The mark as a live level meter: the pulse bars and arms bounce with the voice, the stem stays
/// planted, so it always reads as a Y. Redrawn every display frame; levels arrive in bursts from
/// the audio thread, so each bar eases toward its target instead of jumping.
struct VocalBarsMeter: View {
    /// Linear RMS levels, newest last.
    let levels: [Float]

    @State private var display: [CGFloat] = VocalBarsMeter.quiet
    @State private var lastFrame: Date?

    var body: some View {
        TimelineView(.animation) { timeline in
            VocalBars(scales: display)
                .onChange(of: timeline.date) { _, now in step(to: now) }
        }
        .accessibilityLabel("Microphone level")
    }

    /// One frame closer to the newest levels: quick up, slower down.
    private func step(to now: Date) {
        let dt = min(0.05, now.timeIntervalSince(lastFrame ?? now))
        lastFrame = now
        let target = Self.targets(levels)
        for i in display.indices {
            let rate: CGFloat = target[i] > display[i] ? 26 : 8
            display[i] += (target[i] - display[i]) * min(1, rate * CGFloat(dt))
        }
    }

    /// Resting heights in silence: arms and stem stay long enough to hold the Y.
    nonisolated static let quiet: [CGFloat] = [0.5, 0.66, 0.95, 0.66, 0.5]
    /// How much each bar grows from quiet to full voice.
    nonisolated static let reach: [CGFloat] = [1.7, 0.72, 0.25, 0.72, 1.7]
    /// Which recent sample drives each bar (0 = newest), staggered so the bars ripple outward.
    nonisolated static let lag = [4, 2, 0, 1, 3]

    /// Bar scales for the newest levels (-55 dBFS silent, -12 dBFS full voice).
    nonisolated static func targets(_ levels: [Float]) -> [CGFloat] {
        (0..<5).map { i in
            let index = levels.count - 1 - lag[i]
            let level = index >= 0 ? levels[index] : 0
            return quiet[i] + reach[i] * loudness(level)
        }
    }

    nonisolated static func loudness(_ level: Float) -> CGFloat {
        let db = 20 * log10(max(Double(level), 1e-6))
        return CGFloat(min(1, max(0, (db + 55) / 43)))
    }
}

/// Transcribing: a tight coral ripple sweeping left to right across the bars.
struct VocalBarsShimmer: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let (scales, brightness) = Self.frame(at: timeline.date)
            VocalBars(scales: scales, brightness: brightness)
        }
        .accessibilityLabel("Transcribing")
    }

    nonisolated static let period = 1.1

    /// Bar heights and brightness at `date`: a soft crest travels across the five bars.
    nonisolated static func frame(at date: Date) -> ([CGFloat], [Double]) {
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        let crest = -0.3 + 1.6 * phase
        let rest: [CGFloat] = [0.75, 0.85, 0.95, 0.85, 0.75]
        var scales: [CGFloat] = [], brightness: [Double] = []
        for i in 0..<5 {
            let x = Double(i) / 4
            let glow = exp(-((x - crest) * (x - crest)) / 0.025)
            brightness.append(0.35 + 0.65 * glow)
            scales.append(rest[i] * (0.92 + 0.16 * CGFloat(glow)))
        }
        return (scales, brightness)
    }
}
