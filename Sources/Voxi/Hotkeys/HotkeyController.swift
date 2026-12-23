import ApplicationServices
import Foundation
import Observation

/// Public face of the hotkey layer. Owns the ModifierChordTap, persists the
/// chord bindings in UserDefaults, polls the access level (there is no
/// grant notification) to build/tear the tap, and forwards HotkeyEvents to
/// AppState via an AsyncStream.
@MainActor
@Observable
final class HotkeyController {
    enum PermissionStatus: Equatable, Sendable {
        case unknown            // not started
        case waitingForTrust    // no access — tap not built
        case limited            // some apps only; the tap may not work elsewhere
        case active             // full access and tap running
        case tapFailed          // full access but tap creation failed (unexpected)

        var accessLevel: AccessLevel {
            switch self {
            case .unknown, .waitingForTrust: .noAccess
            case .limited: .someApps
            case .active, .tapFailed: .full
            }
        }

        /// What to report once the tap has been started (or torn down).
        /// Limited access stays `.limited` even if the tap could not be built,
        /// because granting full access is still the fix.
        static func resolve(access: AccessLevel, tapRunning: Bool) -> PermissionStatus {
            switch access {
            case .noAccess: .waitingForTrust
            case .someApps: .limited
            case .full: tapRunning ? .active : .tapFailed
            }
        }
    }

    /// What the poll does with the tap.
    enum TapAction: Equatable, Sendable {
        case tearDown
        case start      // idempotent: a running tap is left alone
        case rebuild

        /// `builtUnder` is the access level the running tap was created at,
        /// nil when there is no tap. A tap created under limited access may
        /// not gain the wider access, and one created under full access may
        /// misbehave once narrowed, so any change rebuilds it. This is a
        /// precaution; neither case has been observed.
        static func resolve(access: AccessLevel, builtUnder: AccessLevel?) -> TapAction {
            if access == .noAccess { return .tearDown }
            if let builtUnder, builtUnder != access { return .rebuild }
            return .start
        }
    }

    private(set) var permissionStatus: PermissionStatus = .unknown

    var pushToTalkBinding: ChordBinding {
        didSet { store(pushToTalkBinding, key: Keys.pushToTalk); pushBindings() }
    }
    var toggleBinding: ChordBinding {
        didSet { store(toggleBinding, key: Keys.toggle); pushBindings() }
    }

    /// Hotkey events in arrival order. Single consumer (AppState).
    let events: AsyncStream<HotkeyEvent>

    /// Mirror of the app-level session state (recording/processing) so the tap
    /// swallows Esc for the whole session, not just while a chord is down.
    var sessionActive: Bool {
        get { tap.externalSessionActive }
        set { tap.externalSessionActive = newValue }
    }

    private let defaults: UserDefaults
    /// Internal so tests can drive events without a real tap.
    let tap: ModifierChordTap
    private let eventContinuation: AsyncStream<HotkeyEvent>.Continuation
    private var pollTimer: Timer?
    /// Access level at the time the running tap was created; nil without one.
    @ObservationIgnored private var tapBuiltUnder: AccessLevel?

    private enum Keys {
        static let pushToTalk = "hotkey.binding.pushToTalk"
        static let toggle = "hotkey.binding.toggle"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let ptt = Self.loadBinding(key: Keys.pushToTalk, defaults: defaults) ?? .defaultPushToTalk
        let toggle = Self.loadBinding(key: Keys.toggle, defaults: defaults) ?? .defaultToggle
        pushToTalkBinding = ptt
        toggleBinding = toggle
        tap = ModifierChordTap(machine: ChordStateMachine(
            bindings: .init(pushToTalk: ptt, toggle: toggle)
        ))
        (events, eventContinuation) = AsyncStream.makeStream(of: HotkeyEvent.self)
        // Runs on the tap thread; yield is thread-safe and keeps order.
        tap.onEvent = { @Sendable [eventContinuation] event in
            eventContinuation.yield(event)
        }
    }

    /// Begins the 1s access poll; the tap is built the moment there is any
    /// access and torn down when there is none.
    func start() {
        guard pollTimer == nil else { return }
        refreshTrust()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            // Scheduled on the main run loop, so main-actor isolation holds.
            MainActor.assumeIsolated { self?.refreshTrust() }
        }
        timer.tolerance = 0.2 // lets the system group wake-ups
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
        tap.stop()
        tapBuiltUnder = nil
        eventContinuation.finish()
        setPermissionStatus(.unknown)
    }

    /// Ends any keyboard-side session state (active hold or toggle latch).
    /// Call when a session is finished/cancelled from the UI rather than the
    /// keyboard, so a stale toggle latch doesn't keep swallowing Esc.
    func resetChordState() {
        tap.resetChordState()
    }

    /// Shows the system permission prompt. macOS may suppress it silently, so
    /// callers also offer `accessibilitySettingsURL`.
    func requestAccessibility() {
        // kAXTrustedCheckOptionPrompt is imported as a mutable global (not
        // concurrency-safe under Swift 6); its value is this literal.
        var options: [String: Any] = ["AXTrustedCheckOptionPrompt": true]
        if #available(macOS 27.3, *) {
            // Ask for all apps; without this a limited grant counts as trusted
            // and no prompt appears.
            options[kAXTrustedCheckOptionTargetBundleIdentifier as String] =
                kAXTrustedCheckTargetAllApplications
        }
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    private func refreshTrust() {
        let access = AccessLevel.current()
        var running = false
        switch TapAction.resolve(access: access, builtUnder: tapBuiltUnder) {
        case .tearDown:
            tap.stop()
            tapBuiltUnder = nil
        case .rebuild:
            tap.stop()
            running = tap.start()
            tapBuiltUnder = running ? access : nil
        case .start:
            running = tap.start()
            if running, tapBuiltUnder == nil { tapBuiltUnder = access }
        }
        setPermissionStatus(.resolve(access: access, tapRunning: running))
    }

    /// Writes only on change, so the 1s poll doesn't invalidate SwiftUI.
    private func setPermissionStatus(_ status: PermissionStatus) {
        if permissionStatus != status {
            permissionStatus = status
        }
    }

    private func pushBindings() {
        tap.updateBindings(.init(
            pushToTalk: pushToTalkBinding,
            toggle: toggleBinding
        ))
    }

    // MARK: Binding persistence

    private func store(_ binding: ChordBinding, key: String) {
        if let data = try? JSONEncoder().encode(binding) {
            defaults.set(data, forKey: key)
        }
    }

    private static func loadBinding(key: String, defaults: UserDefaults) -> ChordBinding? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(ChordBinding.self, from: data)
    }

    // MARK: System globe-key action

    /// com.apple.HIToolbox AppleFnUsageType: 0 = Do Nothing, 1 = Change Input
    /// Source, 2 = Show Emoji & Symbols, 3 = Start Dictation. nil = unset
    /// (system default behaves like 1). This action fires on Fn press
    /// independently of our tap and cannot be suppressed by swallowing, so
    /// onboarding should warn unless it is 0.
    nonisolated static func appleFnUsageType() -> Int? {
        CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString) as? Int
    }

    /// True when pressing Fn will also trigger a system action (input-source
    /// switcher, emoji picker, …) alongside push-to-talk.
    nonisolated static var fnKeyTriggersSystemAction: Bool {
        (appleFnUsageType() ?? 1) != 0
    }

    /// Deep link to the permission's page under Privacy & Security (the same
    /// link still works after the 27.3 rename).
    static let accessibilitySettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    /// Deep link to System Settings → Keyboard (globe-key action lives here).
    static let keyboardSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!
}
