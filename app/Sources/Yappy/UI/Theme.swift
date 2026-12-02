import AppKit
import SwiftUI

/// Yappy's design tokens: colour, glass, spacing, type and motion. Views use these, never raw values.
enum Theme {
    // MARK: Colour

    enum Palette {
        /// The brand: a warm ember into a deep magenta.
        static let ember = adaptive(light: 0xF2542D, dark: 0xFF6A3D)
        static let magenta = adaptive(light: 0xC2307A, dark: 0xE0458F)
        static let live = adaptive(light: 0xE5383B, dark: 0xFF4D4F)  // recording dot
        static let success = adaptive(light: 0x1F9D63, dark: 0x3DD68C)
        static let warning = adaptive(light: 0xC77700, dark: 0xFFB020)
        static let ink = Color.primary
        static let inkSecondary = Color.secondary
        static let hairline = adaptive(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.08, darkAlpha: 0.12)
        static let wash = adaptive(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.04, darkAlpha: 0.06)

        static let brand = LinearGradient(colors: [ember, magenta], startPoint: .leading, endPoint: .trailing)
    }

    // MARK: Layout

    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
    }

    enum Radius {
        static let chip: CGFloat = 8
        static let row: CGFloat = 12
        static let card: CGFloat = 22
    }

    enum Size {
        static let pillHeight: CGFloat = 40
        static let popoverWidth: CGFloat = 340
        static let cardWidth: CGFloat = 440
        static let sidebarWidth: CGFloat = 210
        static let pageMaxWidth: CGFloat = 720
    }

    // MARK: Type

    enum Typography {
        static let brand = Font.system(size: 15, weight: .bold, design: .rounded)
        static let title = Font.system(size: 13, weight: .semibold, design: .rounded)
        static let body = Font.system(size: 13, weight: .regular)
        static let query = Font.system(size: 19, weight: .semibold, design: .rounded)
        static let caption = Font.system(size: 11, weight: .medium)
        static let label = Font.system(size: 10, weight: .semibold).smallCaps()
        static let metric = Font.system(size: 11, weight: .medium, design: .monospaced)
        static let badge = Font.system(size: 13, weight: .semibold, design: .rounded)
        static let pageTitle = Font.system(size: 26, weight: .bold, design: .rounded)
        static let heading = Font.system(size: 15, weight: .semibold, design: .rounded)
        static let stat = Font.system(size: 28, weight: .semibold, design: .rounded).monospacedDigit()
        static let hero = Font.system(size: 30, weight: .bold, design: .rounded)
    }

    // MARK: Motion

    enum Motion {
        /// The pill changing shape between states.
        static let morph = Animation.spring(response: 0.42, dampingFraction: 0.78)
        /// Small things appearing: badges, chips.
        static let pop = Animation.spring(response: 0.3, dampingFraction: 0.68)
        /// Cards and panels entering.
        static let enter = Animation.spring(response: 0.5, dampingFraction: 0.86)
        static let fade = Animation.easeOut(duration: 0.18)
    }

    private static func adaptive(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }
}

private extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

// MARK: Glass

extension View {
    /// Frosted glass in `shape`: Liquid Glass on macOS 26+, a behind-window blur with a hairline before.
    func yappyGlass<S: InsettableShape>(in shape: S) -> some View {
        modifier(GlassSurface(shape: shape))
    }
}

private struct GlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(VisualEffect(material: .hudWindow).clipShape(shape))
                .overlay(shape.strokeBorder(Theme.Palette.hairline, lineWidth: 1))
        }
    }
}

/// `NSVisualEffectView` for SwiftUI.
struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blending
    }
}

/// The Yappy mark: a small brand-gradient speech bubble with a waveform.
struct BrandMark: View {
    var size: CGFloat = 22

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
            .fill(Theme.Palette.brand)
            .frame(width: size, height: size)
            .overlay(Image(systemName: "waveform").font(.system(size: size * 0.5, weight: .bold)).foregroundStyle(.white))
    }
}
