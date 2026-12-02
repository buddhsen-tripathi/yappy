import AppKit
import SwiftUI

/// The app icon and menu bar icon, both drawn from `YWaveShape` (the bundle ships no image assets).
enum AppIcon {
    /// macOS iconset entries: file name and pixel size.
    static let iconsetEntries: [(name: String, pixels: Int)] = [16, 32, 128, 256, 512].flatMap { pt in
        [("icon_\(pt)x\(pt).png", pt), ("icon_\(pt)x\(pt)@2x.png", pt * 2)]
    }

    /// The Dock icon at runtime, for builds without a bundled `.icns` (`swift run`).
    @MainActor
    static func render() -> NSImage? {
        png(pixels: 512).flatMap(NSImage.init(data:))
    }

    /// The icon at `pixels` square, as PNG.
    @MainActor
    static func png(pixels: Int) -> Data? {
        let renderer = ImageRenderer(content: IconArt())
        renderer.scale = CGFloat(pixels) / IconArt.canvas
        guard let image = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    /// Writes a complete `.iconset` folder for `iconutil -c icns` (used by `app/run.sh`).
    @MainActor
    static func exportIconset(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for entry in iconsetEntries {
            guard let data = png(pixels: entry.pixels) else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: folder.appending(path: entry.name))
        }
    }

    /// The 18 pt menu bar icon as a template, so macOS tints it. Drawn as vectors at whatever scale
    /// the menu bar asks for, so it stays crisp on every display.
    @MainActor
    static let menuBarTemplate: NSImage = {
        let side: CGFloat = 18
        let mark = YWaveShape().path(in: CGRect(x: 0, y: 0, width: side, height: side))
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(mark.cgPath)
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Yappy"
        return image
    }()

    /// The 1024 px icon: a warm obsidian squircle on Apple's icon grid, a bevel of light along its
    /// top edge, and the Vocal Bars Y in ember-coral with a soft glow.
    private struct IconArt: View {
        static let canvas: CGFloat = 1024
        private static let tile: CGFloat = 824  // the macOS icon grid leaves 100 px around the shape
        private static let corner: CGFloat = 185

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
            shape
                .fill(LinearGradient(colors: [Color(nsColor: NSColor(hex: 0x211F1D, alpha: 1)),
                                              Color(nsColor: NSColor(hex: 0x121110, alpha: 1))],
                                     startPoint: .top, endPoint: .bottom))
                // 1.5 pt at the 512 pt icon size.
                .overlay(shape.strokeBorder(LinearGradient(stops: [.init(color: .white.opacity(0.12), location: 0),
                                                                   .init(color: .white.opacity(0), location: 0.2)],
                                                           startPoint: .top, endPoint: .bottom), lineWidth: 3))
                .overlay(
                    YWaveShape()
                        .fill(Theme.Palette.mark)
                        .shadow(color: Theme.Palette.markDeep.opacity(0.4), radius: 26)
                        .padding(Self.tile * 0.15)
                )
                .frame(width: Self.tile, height: Self.tile)
                .shadow(color: .black.opacity(0.32), radius: 18, y: 10)
                .frame(width: Self.canvas, height: Self.canvas)
        }
    }
}
