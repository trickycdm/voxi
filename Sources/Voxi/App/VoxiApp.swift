import SwiftUI

@main
struct VoxiApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // Template-rendered roundel (waveform in a circle) — the enamel-badge
        // brand mark; the system tints it for menu-bar appearance.
        MenuBarExtra("Voxi", image: "MenuBarRoundel") {
            // showOnboarding is injected as a closure: NSApp.delegate is
            // SwiftUI's own wrapper under @NSApplicationDelegateAdaptor, so
            // casting it to AppDelegate fails silently.
            MenuBarContent(showOnboarding: { appDelegate.showOnboarding() })
                .environment(appDelegate.appState)
        }
        // The Hub is a controller-owned NSWindow (HubWindowController), not a
        // SwiftUI Window scene: AppState must be able to open it, and
        // openWindow only exists inside a scene's environment.
    }
}

/// AppKit entry point: owns long-lived controllers that shouldn't be tied to
/// any SwiftUI scene lifecycle (event tap, pill panel, database).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState = AppState()
    let updater = UpdaterController()
    private var onboardingWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CLIMode.runIfRequested() { return }
        NSApp.setActivationPolicy(.accessory)
        // The unit-test host is this app: a normal start would open the user's
        // real database and install a second event tap beside the running Voxi.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        appState.start(updater: updater)
        updater.start()
        if OnboardingModel.shouldShow() {
            showOnboarding()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState.shutdown()
    }

    /// Onboarding lives in a plain NSWindow because it must open at first
    /// launch, before any SwiftUI scene has an openWindow environment.
    func showOnboarding() {
        if let onboardingWindow {
            onboardingWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let model = OnboardingModel()
        // The mic test gets its own AudioCapture: AudioCapture is one-consumer
        // (single onLevel slot, exclusive engine), and sharing AppState's
        // instance let the mic test steal — then nil — the pill's level sink.
        let view = OnboardingView(
            model: model, hotkeys: appState.hotkeys, capture: AudioCapture(),
            registry: appState.registry)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Welcome to Voxi"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .voxiPaper
        window.center()
        model.onNeedsFront = { [weak self] in
            self?.showOnboarding() // the window exists by now, so this only fronts it
        }
        model.onFinished = { [weak self] in
            self?.onboardingWindow?.close()
            self?.onboardingWindow = nil
        }
        onboardingWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct MenuBarContent: View {
    let showOnboarding: () -> Void

    @Environment(AppState.self) private var appState

    var body: some View {
        if appState.hotkeys.permissionStatus != .unknown,
           let title = AccessibilityCopy.current.menuTitle(
               for: appState.hotkeys.permissionStatus.accessLevel) {
            Button(title) {
                // macOS silently drops the prompt when it already has a denied
                // or stale entry for Voxi, so always open the pane as well.
                appState.hotkeys.requestAccessibility()
                NSWorkspace.shared.open(HotkeyController.accessibilitySettingsURL)
            }
            Divider()
        }

        // Read-only chord hints; bare Text renders as a disabled row (same
        // pattern as the error row below). Live-updates via @Observable when
        // a chord is rebound in the Hub.
        Text("Push to talk: \(ChordSymbols.render(appState.hotkeys.pushToTalkBinding)) (hold)")
        Text("Hands-free: \(ChordSymbols.render(appState.hotkeys.toggleBinding))")

        Divider()

        Button("Paste Last Dictation") {
            appState.pasteLastDictation()
        }
        .disabled(!appState.hasHistory)

        Button("Fix a Word…") {
            appState.fixLastDictation()
        }
        .disabled(!appState.hasHistory)

        Button("Open Hub") {
            appState.openHub()
        }
        .keyboardShortcut("h")

        Divider()

        Button("Run Onboarding Again") {
            showOnboarding()
        }

        if let error = appState.lastError {
            Divider()
            Text(error)
        }

        Divider()

        Button("Quit Voxi") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }
}
