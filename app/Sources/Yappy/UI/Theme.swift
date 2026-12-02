import AppKit
import SwiftUI

/// Yappy's design tokens. Warm obsidian surfaces, one ember-coral accent, serif headlines over
/// SF Pro body text. Views use these, never raw values.
enum Theme {
    // MARK: Colour

    enum Palette {
        // Surfaces, darkest to lightest (dark mode) / quietest to brightest (light mode).
        // Dark mode is warm obsidian, light mode warm paper: neither is a neutral grey.
        static let rail = adaptive(light: 0xF2EFEA, dark: 0x131211)
        static let canvas = adaptive(light: 0xFBF9F6, dark: 0x181615)
        static let card = adaptive(light: 0xFFFFFF, dark: 0x201E1C)
        static let row = adaptive(light: 0xF4F1EC, dark: 0x272422)
        /// The obsidian of the app icon; the same in both modes.
        static let obsidian = Color(nsColor: NSColor(hex: 0x1A1816, alpha: 1))

        static let hairline = adaptive(light: 0x2A1E12, dark: 0xFFF3E6, lightAlpha: 0.09, darkAlpha: 0.08)
        /// Hover and pressed fills.
        static let wash = adaptive(light: 0x2A1E12, dark: 0xFFF3E6, lightAlpha: 0.04, darkAlpha: 0.05)
        /// Dims the window behind a modal.
        static let scrim = Color.black.opacity(0.45)

        /// The one accent. Slightly deeper in light mode so white text on it stays legible.
        static let accent = adaptive(light: 0xEE5A3B, dark: 0xFF6B4A)
        static let coral = adaptive(light: 0xF77A57, dark: 0xFF8A65)
        static let accentSoft = adaptive(light: 0xEE5A3B, dark: 0xFF6B4A, lightAlpha: 0.12, darkAlpha: 0.16)

        static let live = adaptive(light: 0xE5383B, dark: 0xFF5252)  // recording dot
        static let success = adaptive(light: 0x1F9D63, dark: 0x3DD68C)
        static let warning = adaptive(light: 0xC77700, dark: 0xFFB020)
        static let ink = Color.primary
        static let inkSecondary = Color.secondary
        static let inkTertiary = adaptive(light: 0x2A1E12, dark: 0xFFF3E6, lightAlpha: 0.34, darkAlpha: 0.32)

        /// The mark's two ember-coral stops (fixed: the mark looks the same on any surface).
        static let markLight = Color(nsColor: NSColor(hex: 0xFF8359, alpha: 1))
        static let markDeep = Color(nsColor: NSColor(hex: 0xEB5334, alpha: 1))
        /// The Vocal Bars Y gradient, top-left to bottom-right as in `yappy-mark.svg`.
        static let mark = LinearGradient(colors: [markLight, markDeep], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    // MARK: Layout

    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 36
    }

    enum Radius {
        static let chip: CGFloat = 8
        static let row: CGFloat = 10
        static let bento: CGFloat = 14
        static let modal: CGFloat = 16
        static let card: CGFloat = 22  // floating HUD card
    }

    enum Size {
        static let pillHeight: CGFloat = 40
        static let popoverWidth: CGFloat = 340
        static let cardWidth: CGFloat = 440
        static let rail: CGFloat = 54
        static let railExpanded: CGFloat = 196
        /// Where the title strip's own controls start, clear of the traffic lights.
        static let trafficLightsInset: CGFloat = 78
        static let titleStrip: CGFloat = 34
        static let pageMaxWidth: CGFloat = 900
    }

    // MARK: Type

    enum Typography {
        // Editorial serif for headlines.
        static let pageTitle = Font.system(size: 30, weight: .regular, design: .serif)
        static let modalTitle = Font.system(size: 26, weight: .regular, design: .serif)
        static let cardTitle = Font.system(size: 22, weight: .regular, design: .serif)
        static let hero = Font.system(size: 30, weight: .regular, design: .serif)
        static let query = Font.system(size: 20, weight: .regular, design: .serif)

        // SF Pro for everything you read or operate.
        static let brand = Font.system(size: 15, weight: .semibold)
        static let title = Font.system(size: 13, weight: .semibold)
        static let body = Font.system(size: 13, weight: .regular)
        static let caption = Font.system(size: 11, weight: .medium)
        static let badge = Font.system(size: 13, weight: .semibold)
        static let heading = Font.system(size: 15, weight: .semibold)

        // Numbers line up.
        static let stat = Font.system(size: 30, weight: .semibold).monospacedDigit()
        static let statSmall = Font.system(size: 22, weight: .semibold).monospacedDigit()
        static let metric = Font.system(size: 11, weight: .medium).monospacedDigit()

        /// Tracked uppercase micro-labels (see `MetricEyebrow`).
        static let micro = Font.system(size: 10, weight: .semibold)
        static let microTracking: CGFloat = 0.8
    }

    // MARK: Motion

    enum Motion {
        /// The pill changing shape between states.
        static let morph = Animation.spring(response: 0.42, dampingFraction: 0.78)
        /// Small things appearing: badges, chips.
        static let pop = Animation.spring(response: 0.3, dampingFraction: 0.68)
        /// Cards, panels and modals entering.
        static let enter = Animation.spring(response: 0.45, dampingFraction: 0.86)
        static let fade = Animation.easeOut(duration: 0.18)
    }

    fileprivate static func adaptive(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension Preferences.AppTheme {
    /// `nil` follows the system.
    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    /// For windows that don't pick up `NSApp.appearance` (the menu bar window); `nil` follows the system.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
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
