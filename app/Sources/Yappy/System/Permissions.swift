import AppKit
import AVFoundation
import ApplicationServices

/// The two permissions Yappy needs, their state, and the System Settings panes that grant them.
enum Permission: String, CaseIterable, Identifiable, Sendable {
    case microphone, accessibility

    var id: String { rawValue }

    var title: String { self == .microphone ? "Microphone" : "Accessibility" }

    var purpose: String {
        self == .microphone ? "Hear you while the hotkey is held" : "Hotkey, typing and reading focus"
    }

    var symbol: String { self == .microphone ? "mic.fill" : "accessibility" }

    @MainActor
    var isGranted: Bool {
        switch self {
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .accessibility: AXIsProcessTrusted()
        }
    }

    /// Asks once through the system prompt where that's possible, else opens System Settings.
    @MainActor
    func request() async {
        switch self {
        case .microphone where AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined:
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .accessibility where !AXIsProcessTrusted():
            let prompt = "AXTrustedCheckOptionPrompt" as CFString  // kAXTrustedCheckOptionPrompt
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
            openSettings()
        default:
            openSettings()
        }
    }

    @MainActor
    func openSettings() {
        let pane = self == .microphone ? "Privacy_Microphone" : "Privacy_Accessibility"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}
