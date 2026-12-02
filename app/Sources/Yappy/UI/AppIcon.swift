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

    /// The 16 pt menu bar icon: a heavier mark as a template, so macOS tints it for the menu bar.
    @MainActor
    static let menuBarTemplate: NSImage = {
        let mark = YWaveShape(weight: 14, gap: 5, node: 6.5).path(in: CGRect(x: 0, y: 0, width: 16, height: 16))
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { _ in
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

    /// The 1024 px icon: a matte obsidian squircle on Apple's icon grid, a hairline of light along
    /// its top edge, and the mark in ember-coral with a soft glow.
    private struct IconArt: View {
        static let canvas: CGFloat = 1024
        private static let tile: CGFloat = 824  // the macOS icon grid leaves 100 px around the shape
        private static let corner: CGFloat = 185

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
            shape
                .fill(LinearGradient(colors: [Color(nsColor: NSColor(hex: 0x1A1A1A, alpha: 1)), Theme.Palette.obsidian],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(shape.strokeBorder(LinearGradient(stops: [.init(color: .white.opacity(0.22), location: 0),
                                                                   .init(color: .white.opacity(0), location: 0.18)],
                                                           startPoint: .top, endPoint: .bottom), lineWidth: 2))
                .overlay(
                    YWaveShape()
                        .fill(Theme.Palette.mark)
                        .shadow(color: Color(nsColor: NSColor(hex: 0xFF6B4A, alpha: 0.45)), radius: 28)
                        .padding(Self.tile * 0.17)
                )
                .frame(width: Self.tile, height: Self.tile)
                .shadow(color: .black.opacity(0.32), radius: 18, y: 10)
                .frame(width: Self.canvas, height: Self.canvas)
        }
    }
}
