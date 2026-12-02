import AppKit
import SwiftUI

/// Yappy lives in the menu bar: hold the hotkey anywhere, speak, let go. The full window (and the
/// Dock icon) appear only while you're configuring it.
@main
struct YappyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopover(state: delegate.state, store: delegate.store, navigation: delegate.navigation)
        } label: {
            MenuBarIcon(phase: delegate.state.phase, navigation: delegate.navigation)
        }
        .menuBarExtraStyle(.window)

        Window("Yappy", id: WindowID.main) {
            MainWindow().environment(delegate)
        }
        .defaultSize(width: 900, height: 640)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Window("Welcome to Yappy", id: WindowID.welcome) {
            OnboardingView().environment(delegate)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(delegate.store.prefs.hasOnboarded ? .suppressed : .presented)
        .restorationBehavior(.disabled)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()
    let store = PreferencesStore()
    let navigation = Navigation()
    lazy var controller = DictationController(state: state, store: store)
    private var pill: FloatingPillController?
    private var answer: AnswerHUDController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)  // also set by LSUIElement; this covers `swift run`
        NSApp.applicationIconImage = AppIcon.render()
        pill = FloatingPillController(state: state)
        answer = AnswerHUDController(state: state) { [weak self] in self?.controller.dismissAnswer() }
        controller.start()
        // The welcome guide asks for permissions itself on first launch.
        if store.prefs.hasOnboarded, !Permission.microphone.isGranted { Task { await Permission.microphone.request() } }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.save()
    }

    /// Opening Yappy again (Finder, Spotlight, `open`) shows its window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { navigation.requestMainWindow() }
        return true
    }

    /// Closing the last window keeps Yappy running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

private extension View {
    /// The shared models every window reads.
    func environment(_ delegate: AppDelegate) -> some View {
        environment(delegate.state).environment(delegate.store).environment(delegate.navigation)
    }
}

/// The menu bar symbol. Always alive, so it also carries out window requests from the delegate.
private struct MenuBarIcon: View {
    let phase: AppState.Phase
    let navigation: Navigation
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: symbol)
            .onChange(of: navigation.openRequests) {
                openWindow(id: WindowID.main)
                NSApp.activate()
            }
    }

    private var symbol: String {
        switch phase {
        case .listening: "waveform.circle.fill"
        case .transcribing: "ellipsis.circle"
        case .error: "exclamationmark.circle"
        default: "waveform"
        }
    }
}
