import CoreGraphics
import Foundation
import Testing
@testable import Voxi

@MainActor
@Suite struct HotkeyControllerTests {
    private func scratchDefaults() -> UserDefaults {
        let suite = "voxi-hotkey-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test func defaultsAreTheContractDefaults() {
        let controller = HotkeyController(defaults: scratchDefaults())
        #expect(controller.pushToTalkBinding == .defaultPushToTalk)
        #expect(controller.toggleBinding == .defaultToggle)
        #expect(controller.commandBinding == .defaultCommand)
        #expect(controller.permissionStatus == .unknown)
    }

    @Test func bindingsRoundTripThroughUserDefaults() {
        let defaults = scratchDefaults()
        let custom = ChordBinding(control: true, option: true)
        let customToggle = ChordBinding(control: true, option: true, keyCode: 49)

        do {
            let controller = HotkeyController(defaults: defaults)
            controller.pushToTalkBinding = custom
            controller.toggleBinding = customToggle
        }
        let reloaded = HotkeyController(defaults: defaults)
        #expect(reloaded.pushToTalkBinding == custom)
        #expect(reloaded.toggleBinding == customToggle)
        #expect(reloaded.commandBinding == .defaultCommand) // untouched -> default
    }

    @Test func corruptStoredBindingFallsBackToDefault() {
        let defaults = scratchDefaults()
        defaults.set(Data("not json".utf8), forKey: "hotkey.binding.pushToTalk")
        let controller = HotkeyController(defaults: defaults)
        #expect(controller.pushToTalkBinding == .defaultPushToTalk)
    }

    @Test func holdFnOffTheMainThreadStreamsBeganThenEnded() async {
        let controller = HotkeyController(defaults: scratchDefaults())
        let tap = controller.tap // never start()ed: no real tap in tests

        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInteractive).async {
                _ = tap.process(kind: .flagsChanged, keyCode: 63,
                                flags: CGEventFlags.maskSecondaryFn.rawValue, isRepeat: false)
                _ = tap.process(kind: .flagsChanged, keyCode: 63, flags: 0, isRepeat: false)
                continuation.resume()
            }
        }
        controller.stop() // finishes the stream

        var streamed: [HotkeyEvent] = []
        for await event in controller.events {
            streamed.append(event)
        }
        #expect(streamed == [.actionBegan(.pushToTalk), .actionEnded(.pushToTalk)])
    }

    @Test func fnUsageTypeReadDoesNotCrash() {
        // Value depends on the machine; just prove the read path works.
        let value = HotkeyController.appleFnUsageType()
        if let value {
            #expect((0...3).contains(value))
        }
        _ = HotkeyController.fnKeyTriggersSystemAction
    }
}
