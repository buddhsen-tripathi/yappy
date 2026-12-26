import AppKit
import SwiftUI

/// Yappy lives in the menu bar: hold the hotkey anywhere, speak, let go. The full window (and the
/// Dock icon) appear only while you're configuring it.
@main
struct YappyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        // `Yappy --export-iconset <dir>`: run.sh builds the bundle's .icns from the same drawing.
        let args = CommandLine.arguments
        if let flag = args.firstIndex(of: "--export-iconset"), flag + 1 < args.count {
            do {
                try MainActor.assumeIsolated { try AppIcon.exportIconset(to: URL(filePath: args[flag + 1])) }
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("icon export failed: \(error)\n".utf8))
                exit(1)
            }
        }
        #if YAPPY_TOOLS
        MainActor.assumeIsolated { DeveloperTools.runAtLaunch() }
        #endif
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopover(state: delegate.state, store: delegate.store, navigation: delegate.navigation,
                           history: delegate.history) {
                delegate.state.phase == .diving ? delegate.controller.dive.end() : delegate.controller.startDive()
            }
        } label: {
            MenuBarIcon(phase: delegate.state.phase, navigation: delegate.navigation)
        }
        .menuBarExtraStyle(.window)

        Window("Yappy", id: WindowID.main) {
            MainWindow().environment(delegate)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 720)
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
    let stats = StatsStore()
    let clips = ClipStore()
    lazy var learner = EditLearner(store: store, clips: clips)
    lazy var controller = DictationController(state: state, store: store, stats: stats, clips: clips, learner: learner)
    lazy var history = HistoryController(state: state, clips: clips, learner: learner)
    private var pill: FloatingPillController?
    private var notch: NotchIslandController?
    private var ring: PointerRingController?
    private var overlay: DiveOverlayController?
    private var updates: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)  // also set by LSUIElement; this covers `swift run`
        // A bundle built by run.sh carries AppIcon.icns; `swift run` has no bundle, so draw it.
        if Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") == nil {
            NSApp.applicationIconImage = AppIcon.render()
        }
        NSApp.appearance = store.prefs.theme.appearance
        #if YAPPY_TOOLS
        if DeveloperTools.replacesApp(controller, state) { return }
        #endif
        pill = FloatingPillController(state: state, store: store) { [weak self] in self?.controller.pillClicked() }
        notch = NotchIslandController(state: state, store: store) { [weak self] in self?.controller.pillClicked() }
        ring = PointerRingController(state: state) { [weak self] in self?.controller.dismissAnswer() }
        overlay = DiveOverlayController(canvas: controller.dive.canvas)
        #if YAPPY_TOOLS
        if DeveloperTools.rehearsesInFront(controller, state) { return }
        #endif
        controller.start()
        updates = Task { [state, store] in
            while !Task.isCancelled {
                if store.prefs.checkForUpdates { await UpdateCheck.run(state) }
                try? await Task.sleep(for: UpdateCheck.interval)
            }
        }
        // The welcome guide asks for permissions itself on first launch.
        if store.prefs.hasOnboarded, !Permission.microphone.isGranted { Task { await Permission.microphone.request() } }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.shutdown()
        store.save()
        stats.save()
        Gemma.finishBeforeExit()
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
        environment(delegate.state).environment(delegate.store).environment(delegate.navigation).environment(delegate.stats)
            .environment(delegate.history)
    }
}

/// The menu bar mark: the Y-Wave at rest, a live symbol while busy. Always alive, so it also
/// carries out window requests from the delegate.
private struct MenuBarIcon: View {
    let phase: AppState.Phase
    let navigation: Navigation
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if let symbol { Image(systemName: symbol) } else { Image(nsImage: AppIcon.menuBarTemplate) }
        }
        .onChange(of: navigation.openRequests) {
            openWindow(id: WindowID.main)
            NSApp.activate()
        }
    }

    private var symbol: String? {
        switch phase {
        case .listening: "waveform.circle.fill"
        case .transcribing: "ellipsis.circle"
        case .diving: "waveform.circle.fill"
        case .error: "exclamationmark.circle"
        default: nil
        }
    }
}
