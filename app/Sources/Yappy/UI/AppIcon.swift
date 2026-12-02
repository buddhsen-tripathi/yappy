import AppKit
import SwiftUI

/// The Dock icon, drawn from the brand mark (the bundle ships no asset catalog).
enum AppIcon {
    @MainActor
    static func render() -> NSImage? {
        let renderer = ImageRenderer(content: IconArt())
        renderer.scale = 1
        return renderer.nsImage
    }

    private struct IconArt: View {
        var body: some View {
            RoundedRectangle(cornerRadius: 186, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 1, green: 0.42, blue: 0.24), Color(red: 0.84, green: 0.22, blue: 0.53)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(Image(systemName: "waveform").font(.system(size: 430, weight: .bold)).foregroundStyle(.white))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.25), radius: 20, y: 10)
                .frame(width: 1024, height: 1024)
        }
    }
}
