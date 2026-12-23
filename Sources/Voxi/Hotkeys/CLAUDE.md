# Hotkeys — Module Steering

**One `CGEventTap` → a stream of chord events.** Inherits the root invariants; event-tap platform rules live in `steering/MACOS_PLATFORM.md`.

## Purpose & boundary

Detects the global modifier chords (hold-fn PTT, fn+Space toggle, Esc cancel), persists bindings, and polls the permission's access level. All *decision* logic is in the pure `ChordStateMachine`; `ModifierChordTap` owns the single tap and the thread it runs on; `HotkeyController` is the public face. Consumers get an `AsyncStream<HotkeyEvent>` and never see CGEvents.

## Public surface

- `HotkeyController` — `@MainActor @Observable`; `events` stream, `bindings` (persisted `ChordBinding`s), `permissionStatus`, `resetChordState()`.
- `HotkeyEvent`, `ChordBinding` — `HotkeyContract.swift`.
- `AccessLevel` — none / some apps / full; pure `resolve` plus the live reader `current()`.
- `AccessibilityCopy` — pure, OS-versioned wording for every place the permission appears.
- `ChordStateMachine` — pure, exhaustively unit-tested; **behavior changes go here first**, with tests.

## Status & rules

- **Never add a second event tap** — extend `ChordStateMachine` instead. The callback sits on every keystroke system-wide and must stay allocation-free.
- **Never remove the `.tapDisabledByTimeout`/`.tapDisabledByUserInput` re-enable** — without it all hotkeys die silently and permanently.
- Swallowing events (returning nil) affects every app: only Esc and fn+Space during an active session are swallowed; new swallows need explicit justification.
- Permission is polled (`AccessLevel.current()`, 1 s timer) because macOS provides no grant notification. No access tears the tap down; any access starts it.
- Limited access (macOS 27.3 "Choose Apps") reports `.limited`, never `.active`. A change between limited and full rebuilds the tap, as a precaution. The decisions are pure: `PermissionStatus.resolve` and `TapAction.resolve`.

## Threading

- The tap runs on its own thread and run loop (`com.colin.voxi.event-tap`), never the main one: it is an active tap, so a stalled main thread would otherwise delay typing in every app. The thread is created on first `start()` and lives as long as the app.
- The callback must never wait on the main thread or use `MainActor.assumeIsolated`. State shared with the main actor sits behind one unfair lock in `ModifierChordTap`; events are delivered after the lock is released.
- `stop()` hops to the tap thread and waits, so teardown never overlaps a callback.
- `onEvent` is `@Sendable` and called on the tap thread.
- Keep the 1 s permission poll: a revoked grant with a live tap can stall keyboard input until the tap is removed.

## Gotchas

- Physical fn = `flagsChanged && keyCode == 63` **only** — `.maskSecondaryFn` also fires on arrow/F-keys.
- The Globe system action (`AppleFnUsageType`) fires independently and cannot be swallowed; onboarding tells the user to set "Press 🌐 key to: Do Nothing".
- **Voxi's own ⌘V comes back through this tap.** The callback passes events with our process ID straight on; otherwise a paste landing while the next dictation is held looks like Fn being released and ends it. The opt-in AppleScript paste is posted by System Events, so it is not covered.
- Only Sendable scalars (`keyCode`, `flags`, `isRepeat`) leave the C callback — the `CGEvent` itself never crosses isolation.
- Accessibility only — the tap deliberately avoids Input Monitoring; `CGEvent.tapCreate` returns nil when untrusted (that's the permission signal, not an error).
- The KeyboardShortcuts package was evaluated and dropped (can't record modifier-only chords) — don't re-add it; the custom `ChordCapture` recorder in Hub covers bindings.
