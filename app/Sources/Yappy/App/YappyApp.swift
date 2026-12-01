import AppKit
import SwiftUI

/// Yappy lives in the menu bar (no Dock icon): hold the hotkey anywhere, speak, let go.
@main
struct YappyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopover(state: delegate.state, onHotkeyChange: delegate.controller.applyHotkeySettings)
        } label: {
            MenuBarIcon(phase: delegate.state.phase)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()
    lazy var controller = DictationController(state: state)
    private var pill: FloatingPillController?
    private var answer: AnswerHUDController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)  // also set by LSUIElement; this covers `swift run`
        pill = FloatingPillController(state: state)
        answer = AnswerHUDController(state: state) { [weak self] in self?.controller.dismissAnswer() }
        controller.start()
        if !Permission.microphone.isGranted { Task { await Permission.microphone.request() } }
    }
}

private struct MenuBarIcon: View {
    let phase: AppState.Phase

    var body: some View {
        switch phase {
        case .listening: Image(systemName: "waveform.circle.fill")
        case .transcribing: Image(systemName: "ellipsis.circle")
        case .error: Image(systemName: "exclamationmark.circle")
        default: Image(systemName: "waveform")
        }
    }
}
