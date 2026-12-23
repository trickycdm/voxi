# Insertion — Module Steering

**Put refined text at the cursor of whatever app is frontmost — reliably, or not at all.** Inherits the root invariants; AX/pasteboard platform detail in `steering/MACOS_PLATFORM.md`.

## Purpose & boundary

Three tiers, orchestrated by `TextInserter`: AX direct write (`AXDirectInserter`) → pasteboard + synthetic ⌘V (`PasteboardInserter`, the workhorse) → AppleScript keystroke (`AppleScriptPaster`, **opt-in setting, never auto-fallback**). `AXFocus` reads the focused element and detects secure/Electron contexts; `SmartFormatter` decides casing/spacing from the character before the caret. Consumers call `TextInserter` and get an `InsertionOutcome`.

## Public surface

- `TextInserter` — `@MainActor`; the only entry point for insertion. Its pure `autoTierDecision` is the unit-tested `.auto` decision table.
- `InsertionMethod`, `InsertionOutcome`, `InsertionError`, `InsertionSettings` — `InsertionContract.swift` + `TextInserter.swift`.
- `SmartFormatter` — pure, unit-tested.
- `CorrectionInference` (pure wrong→right diff heuristic) + `PostInsertObserver` (post-insert polling shell) — the correction-learning loop; AppState wires learned pairs into the dictionary. Gated by `InsertionSettings.learnCorrections`.

## Status & rules

- **Probe BEFORE inserting** (`AXUIElementIsAttributeSettable`) — a tier-2 failure is undetectable after the fact; tier order and the probe are load-bearing.
- **Verify AX writes by caret advance, measured in UTF-16** (`(text as NSString).length`) — Chromium returns AX `.success` without inserting.
- **Refuse secure fields**: `AXSecureTextField` subrole → no insertion, ever. The machine-global `IsSecureEventInputEnabled()` flag alone must NOT refuse — MDM/endpoint agents hold it session-long and it killed all insertion on managed Macs. `SecureInput` resolves the holder PID from the IORegistry (`IOConsoleUsers`, via `IORegistryGetRootEntry` — the `IOService:/` path form silently lacks the property) and refuses only when the holder is the target app (or unidentifiable).
- Pasteboard restore only if `changeCount` is unchanged after ≥300 ms, and only when the user toggle allows (macOS 15.4+ shows pasteboard-read alerts).
- **`PasteboardInserter.insert` returns once the paste is posted**, not once the clipboard is restored. The wait and restore run in one tracked, unstructured task; the next insert awaits it before snapshotting, or it would save our transcript as the user's clipboard. A throwing paste schedules no restore. Because the text may not be on screen at return, `PostInsertObserver` waits `settleDelay` before its baseline read.
- Electron apps skip tier 1 (denylist heuristic + best-effort `AXManualAccessibility`).
- **No focused element → menu-bar duck-typing probe** (`AXFocus.hasEnabledPasteMenuItem`: enabled ⌘V Paste item, no other modifiers) decides between tier 2 and the clipboard fallback (`writeForUser` + `InsertionError.noPasteTarget`) — never a blind ⌘V into an app with no paste target. The fallback copy is deliberately NOT marked transient.
- `AXFocus.fullText` falls back to AXTextMarker ranges for WebKit content that returns nothing via `kAXValue` — this also powers the post-insert observer's readback in browsers.

## Gotchas

- Synthetic ⌘V uses `CGEventSource(stateID: .privateState)` with explicit `.maskCommand`, 10 ms between events — changing timings breaks slow apps first; test in Slack/Electron.
- AppleScript uses `key code 9 using command down`, not `keystroke "v"` (⌘-QWERTY layouts); compiled `NSAppleScript` is main-thread-only and needs the Automation permission (`NSAppleEventsUsageDescription`).
- `AXUIElementSetMessagingTimeout(el, 0.3)` guards against hung apps — don't remove it.
- Headless tests can't drive real insertion; `SmartFormatter` and tier-selection logic are unit-tested, the rest is listed manual verification (dictate into TextEdit, a browser, an Electron app, a password field).
