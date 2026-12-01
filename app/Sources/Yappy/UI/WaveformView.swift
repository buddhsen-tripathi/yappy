import SwiftUI

/// Live microphone bars, redrawn every display frame (60 fps+). Levels arrive in bursts from the
/// audio thread, so each bar eases toward its target instead of jumping.
struct WaveformView: View {
    /// Linear RMS levels, newest last.
    let levels: [Float]
    var barCount = 22
    var barWidth: CGFloat = 3
    var spacing: CGFloat = 2.5

    @State private var display: [CGFloat] = []
    @State private var lastFrame: Date?

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let heights = display.count == barCount ? display : Array(repeating: 0, count: barCount)
                let total = CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * spacing
                var x = (size.width - total) / 2
                for level in heights {
                    let h = max(barWidth, level * size.height)
                    let rect = CGRect(x: x, y: (size.height - h) / 2, width: barWidth, height: h)
                    context.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2),
                                 with: .linearGradient(Gradient(colors: [Theme.Palette.ember, Theme.Palette.magenta]),
                                                       startPoint: CGPoint(x: 0, y: size.height), endPoint: .zero))
                    x += barWidth + spacing
                }
            }
            .onChange(of: timeline.date) { _, now in step(to: now) }
        }
        .frame(width: CGFloat(barCount) * (barWidth + spacing))
        .accessibilityLabel("Microphone level")
    }

    /// Moves the drawn bars a frame closer to the newest levels: quick up, slower down.
    private func step(to now: Date) {
        let dt = min(0.05, now.timeIntervalSince(lastFrame ?? now))
        lastFrame = now
        let target = Self.targets(levels, count: barCount)
        if display.count != barCount { display = Array(repeating: 0, count: barCount) }
        for i in 0..<barCount {
            let rate: CGFloat = target[i] > display[i] ? 28 : 9
            display[i] += (target[i] - display[i]) * min(1, rate * CGFloat(dt))
        }
    }

    /// The newest levels mapped to [0, 1] bar heights (-55 dBFS silent, -12 dBFS full),
    /// shaped so the middle bars stand tallest.
    static func targets(_ levels: [Float], count: Int) -> [CGFloat] {
        let recent = Array(levels.suffix(count))
        return (0..<count).map { i in
            let level = i < recent.count ? recent[recent.count - 1 - (i % recent.count)] : 0
            let db = 20 * log10(max(Double(level), 1e-6))
            let norm = min(1, max(0, (db + 55) / 43))
            let center = 1 - abs(Double(i) - Double(count - 1) / 2) / (Double(count) / 2)
            return CGFloat(norm * (0.45 + 0.55 * center))
        }
    }
}
