import Testing
@testable import Voxi

@Suite struct AccessLevelTests {
    @Test func belowTwentySevenThreeTrustIsAllOrNothing() {
        #expect(AccessLevel.resolve(trusted: false, allApplications: nil) == .noAccess)
        #expect(AccessLevel.resolve(trusted: true, allApplications: nil) == .full)
    }

    @Test func fromTwentySevenThreeSomeAppsIsSeparated() {
        #expect(AccessLevel.resolve(trusted: false, allApplications: false) == .noAccess)
        #expect(AccessLevel.resolve(trusted: true, allApplications: false) == .someApps)
        #expect(AccessLevel.resolve(trusted: true, allApplications: true) == .full)
        // The two reads are not atomic: the all-apps answer wins.
        #expect(AccessLevel.resolve(trusted: false, allApplications: true) == .full)
    }

    @Test func statusReportsLimitedWhetherOrNotTheTapStarted() {
        typealias Status = HotkeyController.PermissionStatus
        for running in [true, false] {
            #expect(Status.resolve(access: .noAccess, tapRunning: running) == .waitingForTrust)
            #expect(Status.resolve(access: .someApps, tapRunning: running) == .limited)
        }
        #expect(Status.resolve(access: .full, tapRunning: true) == .active)
        #expect(Status.resolve(access: .full, tapRunning: false) == .tapFailed)
    }

    @Test func statusMapsBackToItsAccessLevel() {
        typealias Status = HotkeyController.PermissionStatus
        #expect(Status.unknown.accessLevel == .noAccess)
        #expect(Status.waitingForTrust.accessLevel == .noAccess)
        #expect(Status.limited.accessLevel == .someApps)
        #expect(Status.active.accessLevel == .full)
        #expect(Status.tapFailed.accessLevel == .full)
    }

    @Test func tapFollowsAccessAndRebuildsWhenItChanges() {
        typealias Action = HotkeyController.TapAction
        for builtUnder: AccessLevel? in [nil, .someApps, .full] {
            #expect(Action.resolve(access: .noAccess, builtUnder: builtUnder) == .tearDown)
        }
        #expect(Action.resolve(access: .someApps, builtUnder: nil) == .start)
        #expect(Action.resolve(access: .full, builtUnder: nil) == .start)
        #expect(Action.resolve(access: .someApps, builtUnder: .someApps) == .start)
        #expect(Action.resolve(access: .full, builtUnder: .full) == .start)
        #expect(Action.resolve(access: .full, builtUnder: .someApps) == .rebuild)
        #expect(Action.resolve(access: .someApps, builtUnder: .full) == .rebuild)
    }
}

@Suite struct AccessibilityCopyTests {
    private let old = AccessibilityCopy(isProtectionOverride: false)
    private let new = AccessibilityCopy(isProtectionOverride: true)

    @Test func nameFollowsTheOSVersion() {
        #expect(old.name == "Accessibility")
        #expect(new.name == "System & App Protection Override")
        #expect(old.settingLabel == "Accessibility permission")
        #expect(new.settingLabel == new.name)
        #expect(old.insertionBlocked.contains("Accessibility"))
        #expect(new.insertionBlocked.contains("System & App Protection Override"))
    }

    @Test func instructionsMatchTheScreenTheUserSees() {
        #expect(new.instructions.contains("“Override System Protections”"))
        #expect(new.instructions.contains("“Choose Apps”"))
        #expect(!old.instructions.contains("Override"))
        #expect(!old.instructions.contains("Choose Apps"))
    }

    @Test func menuItemShowsWheneverAccessIsNotFull() {
        #expect(old.menuTitle(for: .noAccess) == "Grant Accessibility Permission…")
        #expect(new.menuTitle(for: .noAccess) == "Allow System & App Protection Override…")
        for copy in [old, new] {
            #expect(copy.menuTitle(for: .someApps) == "Give Voxi Access to All Apps…")
            #expect(copy.menuTitle(for: .full) == nil)
        }
    }
}
