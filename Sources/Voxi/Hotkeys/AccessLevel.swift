import ApplicationServices

/// How far the user has let Voxi go with the permission the event tap and
/// insertion need. From macOS 27.3 the user can allow only chosen apps.
enum AccessLevel: Equatable, Sendable {
    case noAccess
    case someApps
    case full

    /// `allApplications` is nil below macOS 27.3, which has no limited grant.
    /// `trusted` is `AXIsProcessTrusted()`, which from 27.3 is also true when
    /// only some apps may have been allowed.
    static func resolve(trusted: Bool, allApplications: Bool?) -> AccessLevel {
        if allApplications == true { return .full }
        guard trusted else { return .noAccess }
        return allApplications == nil ? .full : .someApps
    }

    /// Reads the live state without prompting. macOS says not to cache it.
    static func current() -> AccessLevel {
        var allApplications: Bool?
        if #available(macOS 27.3, *) {
            let options = [
                kAXTrustedCheckOptionTargetBundleIdentifier as String: kAXTrustedCheckTargetAllApplications
            ] as CFDictionary
            allApplications = AXIsProcessTrustedWithOptions(options)
        }
        return resolve(trusted: AXIsProcessTrusted(), allApplications: allApplications)
    }
}
