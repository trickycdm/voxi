import CoreGraphics
import Foundation
import os

/// Owns the active CGEventTap (needs Accessibility) and pumps every keyboard
/// event through the ChordStateMachine. Returning nil from the callback swallows
/// the event system-wide, which is how Fn+Space and Esc are kept out of the
/// frontmost app during a session.
///
/// Threading: the tap is active, so every keystroke on the Mac waits for its
/// callback. It therefore runs on a dedicated thread and run loop, never the
/// main one, so a busy Voxi UI cannot delay typing. `start()`/`stop()` belong
/// to the main actor; everything else is callable from any thread.
///
/// Protected invariant: all mutable state (chord machine, event sink, tap port,
/// run loop source, status) lives in `state` and is only touched under its lock.
/// The lock is never held across a CF call or the event sink. A port is
/// re-enabled and torn down only on the tap thread, so neither can overlap the
/// other or a running callback.
///
/// The callback path is allocation-free when no event is produced.
final class ModifierChordTap: Sendable {
    enum Status: Equatable, Sendable {
        case stopped
        case running
        /// CGEvent.tapCreate returned nil — Accessibility permission is missing.
        case creationFailed
    }

    private struct State {
        var machine: ChordStateMachine
        var onEvent: (@Sendable (HotkeyEvent) -> Void)?
        var port: CFMachPort?
        var source: CFRunLoopSource?
        var status: Status = .stopped
    }

    /// `uncheckedState` because the CF references are not Sendable.
    private let state: OSAllocatedUnfairLock<State>

    /// Started on first use (static initialisation is thread-safe) and kept for
    /// the app's lifetime.
    private static let tapRunLoop = OSAllocatedUnfairLock(uncheckedState: startTapThread())

    init(machine: ChordStateMachine = ChordStateMachine()) {
        state = OSAllocatedUnfairLock(uncheckedState: State(machine: machine))
    }

    var status: Status { state.withLock { $0.status } }

    /// Called on the tap thread, outside the lock.
    var onEvent: (@Sendable (HotkeyEvent) -> Void)? {
        get { state.withLock { $0.onEvent } }
        set { state.withLock { $0.onEvent = newValue } }
    }

    /// Replaces the chord bindings and clears transient chord state.
    func updateBindings(_ bindings: ChordStateMachine.Bindings) {
        state.withLock {
            $0.machine.bindings = bindings
            $0.machine.reset()
        }
    }

    var externalSessionActive: Bool {
        get { state.withLock { $0.machine.externalSessionActive } }
        set { state.withLock { $0.machine.externalSessionActive = newValue } }
    }

    /// Clears transient chord state (holds, toggle latch). Needed when a
    /// session is ended from outside the keyboard (pill buttons) so a stale
    /// latch doesn't keep swallowing Esc.
    func resetChordState() {
        state.withLock { $0.machine.reset() }
    }

    /// Creates and enables the tap. Returns false (status .creationFailed) when
    /// the process is not Accessibility-trusted. Safe to call repeatedly.
    @MainActor
    @discardableResult
    func start() -> Bool {
        if state.withLock({ $0.port != nil }) { return true }

        let runLoop = Self.tapRunLoop.withLockUnchecked { $0 }
        let mask: CGEventMask =
            (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
            | (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)

        // Retained for as long as the tap exists (released in stop()), so the
        // tap thread can never call into a freed object.
        let refcon = Unmanaged.passRetained(self)
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: modifierChordTapCallback,
            userInfo: refcon.toOpaque()
        ) else {
            refcon.release()
            state.withLock { $0.status = .creationFailed }
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        // Published before the source is scheduled: the first callback may
        // already need the port to re-enable it.
        state.withLockUnchecked {
            $0.port = port
            $0.source = source
            $0.status = .running
        }
        CFRunLoopAddSource(runLoop, source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        CFRunLoopWakeUp(runLoop)
        return true
    }

    /// Tears the tap down on the tap thread and waits for it: any callback in
    /// flight finishes first, and no event is delivered after this returns. The
    /// wait cannot deadlock because the tap thread never waits on the main one.
    @MainActor
    func stop() {
        // Only start() and stop() install or remove a port, and both are on the
        // main actor, so this cannot change underneath us.
        guard state.withLock({ $0.port != nil }) else {
            state.withLock {
                $0.machine.reset()
                $0.status = .stopped
            }
            return
        }

        let runLoop = Self.tapRunLoop.withLockUnchecked { $0 }
        let done = DispatchSemaphore(value: 0)
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { @Sendable in
            self.tearDown()
            done.signal()
        }
        CFRunLoopWakeUp(runLoop)
        done.wait()
    }

    /// True for key events Voxi posted itself (the ⌘V of a paste). They carry
    /// ⌘ and no Fn, so the chord machine would read one as Fn being released
    /// and cut off a dictation started before the previous text landed.
    static func isPostedByVoxi(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid())
    }

    /// Runs one keyboard event through the chord machine and delivers whatever
    /// it produced. Returns true when the event must be swallowed.
    func process(kind: ChordEventKind, keyCode: UInt16, flags: UInt64, isRepeat: Bool) -> Bool {
        let (event, swallow, sink) = state.withLock { state in
            let result = state.machine.handle(kind: kind, keyCode: keyCode, flags: flags, isRepeat: isRepeat)
            return (result.event, result.swallow, result.event == nil ? nil : state.onEvent)
        }
        if let event {
            sink?(event)
        }
        return swallow
    }

    /// Tap thread only.
    fileprivate func reenable() {
        if let port = state.withLockUnchecked({ $0.port }) {
            CGEvent.tapEnable(tap: port, enable: true)
        }
    }

    /// Tap thread only.
    private func tearDown() {
        let (port, source) = state.withLockUnchecked { state in
            let installed = (state.port, state.source)
            state.port = nil
            state.source = nil
            state.machine.reset()
            state.status = .stopped
            return installed
        }
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
        }
        Unmanaged.passUnretained(self).release() // balances start()'s passRetained
    }

    /// Returns only once the new thread has published its run loop, so callers
    /// can never see a run loop that doesn't exist yet.
    private static func startTapThread() -> CFRunLoop {
        let published = OSAllocatedUnfairLock<CFRunLoop?>(uncheckedState: nil)
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            let runLoop: CFRunLoop = CFRunLoopGetCurrent()
            // A run loop with no sources exits; this inert one keeps it alive
            // while no tap is installed.
            var context = CFRunLoopSourceContext()
            let keepAlive = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context)
            CFRunLoopAddSource(runLoop, keepAlive, .commonModes)
            published.withLockUnchecked { $0 = CFRunLoopGetCurrent() }
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "com.colin.voxi.event-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return published.withLockUnchecked { $0! }
    }
}

/// A file-level function so it carries no actor isolation: it runs on the tap
/// thread, in the delivery path of every keystroke.
private func modifierChordTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<ModifierChordTap>.fromOpaque(refcon).takeUnretainedValue()

    // The system disables a tap whose callback stalls; re-enable or every
    // hotkey dies silently.
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        tap.reenable()
        return Unmanaged.passUnretained(event)
    }
    guard let kind = ChordEventKind(type), !ModifierChordTap.isPostedByVoxi(event) else {
        return Unmanaged.passUnretained(event)
    }
    // Extract scalars here; the CGEvent itself goes no further.
    let swallow = tap.process(
        kind: kind,
        keyCode: UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)),
        flags: event.flags.rawValue,
        isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    )
    return swallow ? nil : Unmanaged.passUnretained(event)
}
