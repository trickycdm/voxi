/// Every user-facing word about the permission. macOS 27.3 renamed
/// "Accessibility" to "System & App Protection Override" and added a choice
/// between all apps and chosen apps, so the words follow the OS version.
struct AccessibilityCopy: Equatable, Sendable {
    /// True from macOS 27.3.
    let isProtectionOverride: Bool

    static var current: AccessibilityCopy {
        if #available(macOS 27.3, *) {
            AccessibilityCopy(isProtectionOverride: true)
        } else {
            AccessibilityCopy(isProtectionOverride: false)
        }
    }

    /// The name shown under System Settings → Privacy & Security.
    var name: String {
        isProtectionOverride ? "System & App Protection Override" : "Accessibility"
    }

    var stepTitle: String {
        isProtectionOverride ? name : "Accessibility Access"
    }

    var symbol: String {
        isProtectionOverride ? "lock.shield" : "accessibility"
    }

    /// Why Voxi asks, and how much it is asking for.
    var reason: String {
        "Voxi has to notice the Fn key in any app, and type at the cursor wherever it is. "
            + "This is broad access: it lets an app control your Mac and your other apps."
    }

    /// What to click in Settings.
    var instructions: String {
        isProtectionOverride
            ? "In Settings, turn Voxi on, or add it with +. Then choose “Override System Protections”. "
                + "“Choose Apps” limits Voxi to those apps, and Fn may not work elsewhere."
            : "In Settings, turn Voxi on. If it is not listed, add it with +."
    }

    /// What the limited state means and how to leave it.
    var limitedExplanation: String {
        "Voxi does not have access to every app. With “Choose Apps”, Fn may not work outside "
            + "the apps you chose. To use Voxi everywhere, choose “Override System Protections” in Settings."
    }

    var requestButton: String { "Request Access" }
    var openSettingsButton: String { "Open Settings" }

    /// Label of the Hub settings row.
    var settingLabel: String {
        isProtectionOverride ? name : "Accessibility permission"
    }

    var onboardingGranted: String {
        isProtectionOverride ? "Voxi has access to all apps" : "Accessibility access granted"
    }

    var onboardingPending: String { "Waiting for access…" }
    var onboardingLimited: String { "Limited access. You can continue." }

    var insertionBlocked: String {
        "Voxi does not have the \(name) permission, so it cannot press ⌘V"
    }

    /// Menu-bar item, nil when there is nothing left to grant.
    func menuTitle(for access: AccessLevel) -> String? {
        switch access {
        case .full: nil
        case .someApps: "Give Voxi Access to All Apps…"
        case .noAccess:
            isProtectionOverride ? "Allow \(name)…" : "Grant Accessibility Permission…"
        }
    }
}
