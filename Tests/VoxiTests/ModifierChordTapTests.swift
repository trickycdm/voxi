import CoreGraphics
import Foundation
import os
import Testing
@testable import Voxi

/// Drives the scalar processing path only: no real tap, no Accessibility, no
/// posted CGEvents.
@Suite struct ModifierChordTapTests {
    private static let fnFlags = CGEventFlags.maskSecondaryFn.rawValue

    private func escapeDown(_ tap: ModifierChordTap) -> Bool {
        tap.process(kind: .keyDown, keyCode: 53, flags: 0, isRepeat: false)
    }

    @Test func escapeIsSwallowedOnlyDuringAnExternalSession() {
        let tap = ModifierChordTap()
        #expect(!escapeDown(tap))
        tap.externalSessionActive = true
        #expect(escapeDown(tap))
    }

    @MainActor
    @Test func processingCompletesWhileTheMainThreadIsBlocked() {
        let tap = ModifierChordTap()
        let events = OSAllocatedUnfairLock<[HotkeyEvent]>(initialState: [])
        tap.onEvent = { @Sendable event in events.withLock { $0.append(event) } }
        let done = DispatchSemaphore(value: 0)
        let flags = Self.fnFlags

        let thread = Thread {
            _ = tap.process(kind: .flagsChanged, keyCode: 63, flags: flags, isRepeat: false)
            _ = tap.process(kind: .flagsChanged, keyCode: 63, flags: 0, isRepeat: false)
            done.signal()
        }
        thread.qualityOfService = .userInteractive
        thread.start()

        // Blocks the main thread: a processing path that needed it would time out.
        #expect(done.wait(timeout: .now() + 1) == .success)
        #expect(events.withLock { $0 } == [.actionBegan(.pushToTalk), .actionEnded(.pushToTalk)])
    }

    /// Voxi's own ⌘V reaches its own tap. Built but never posted here.
    @Test func recognisesKeyEventsVoxiCreated() throws {
        let source = try #require(CGEventSource(stateID: .privateState))
        let event = try #require(CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true))
        #expect(ModifierChordTap.isPostedByVoxi(event))

        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0) // as from a real keyboard
        #expect(!ModifierChordTap.isPostedByVoxi(event))
    }

    @Test func concurrentStateChangesDuringProcessingAreSafe() {
        let tap = ModifierChordTap()
        tap.onEvent = { @Sendable [weak tap] _ in
            // Re-entering from the sink would deadlock if the lock were still held.
            _ = tap?.externalSessionActive
        }
        let flags = Self.fnFlags

        DispatchQueue.concurrentPerform(iterations: 4_000) { i in
            switch i % 4 {
            case 0:
                _ = tap.process(kind: .flagsChanged, keyCode: 63,
                                flags: i % 8 == 0 ? flags : 0, isRepeat: false)
            case 1: tap.externalSessionActive = i % 8 == 1
            case 2: tap.resetChordState()
            default: tap.updateBindings(.defaults)
            }
        }

        tap.externalSessionActive = false
        tap.resetChordState()
        #expect(!escapeDown(tap))
    }
}
