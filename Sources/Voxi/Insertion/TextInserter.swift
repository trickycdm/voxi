import AppKit

/// How the user wants text delivered.
enum InsertionMethod: String, Codable, Sendable, CaseIterable {
    /// Probe AX first; pasteboard when the focused element can't take the write.
    case auto
    /// Always clipboard + synthesized Cmd+V.
    case pasteboardAlways
    /// Clipboard + Cmd+V driven by System Events (needs Automation permission).
    case appleScript
}

struct InsertionSettings: Codable, Sendable, Equatable {
    var method: InsertionMethod = .auto
    /// Restore the previous clipboard after a pasteboard insert (changeCount-guarded).
    var restoreClipboard: Bool = true
    /// Mark writes org.nspasteboard.ConcealedType so managers treat them as sensitive.
    var markConcealed: Bool = false
    /// Delay before restoring the clipboard; floored at 300ms at use site.
    var restoreDelayMilliseconds: Int = 300
    /// Learn wrong→right dictionary pairs from the user's edits right after
    /// an insertion (PostInsertObserver).
    var learnCorrections: Bool = true

    static let defaultsKey = "insertionSettings"

    init() {}

    /// Lenient decoding: fields added in later builds fall back to their
    /// defaults instead of resetting the whole persisted struct.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = InsertionSettings()
        method = try container.decodeIfPresent(InsertionMethod.self, forKey: .method) ?? defaults.method
        restoreClipboard = try container.decodeIfPresent(Bool.self, forKey: .restoreClipboard) ?? defaults.restoreClipboard
        markConcealed = try container.decodeIfPresent(Bool.self, forKey: .markConcealed) ?? defaults.markConcealed
        restoreDelayMilliseconds = try container.decodeIfPresent(Int.self, forKey: .restoreDelayMilliseconds) ?? defaults.restoreDelayMilliseconds
        learnCorrections = try container.decodeIfPresent(Bool.self, forKey: .learnCorrections) ?? defaults.learnCorrections
    }

    static func load(from defaults: UserDefaults = .standard) -> InsertionSettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let settings = try? JSONDecoder().decode(InsertionSettings.self, from: data)
        else { return InsertionSettings() }
        return settings
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

/// Orchestrates one insertion: secure-field gate → read surroundings → smart
/// formatting → tier selection (probe BEFORE inserting — tier-2 failure is
/// not detectable after the fact).
@MainActor
final class TextInserter {
    var settings: InsertionSettings
    private let formatter = SmartFormatter()
    private let applePaster = AppleScriptPaster()

    init(settings: InsertionSettings = .load()) {
        self.settings = settings
    }

    /// Whether the focused field is a password field, which `insert` refuses.
    var targetIsSecureField: Bool {
        AXFocus.frontmostTarget().map(AXFocus.isSecureField) ?? false
    }

    func insert(_ text: String) async throws -> InsertionOutcome {
        guard let target = AXFocus.frontmostTarget() else {
            throw InsertionError.noFocusedElement
        }
        if AXFocus.isSecureField(target) {
            throw InsertionError.secureField
        }
        switch SecureInput.evaluate(targetPID: target.appPID, targetBundleID: target.appBundleID) {
        case .allow:
            break
        case .heldByTarget(let holderName):
            throw InsertionError.secureInputHeld(by: holderName)
        case .heldByUnknown:
            throw InsertionError.secureInputHeld(by: nil)
        }

        let isElectron = AXFocus.isElectronApp(bundleURL: target.appBundleURL)
        if isElectron {
            // Best-effort nudge so surroundings reads have a chance of working.
            AXFocus.enableManualAccessibility(pid: target.appPID)
        }

        let reading = AXFocus.readSurroundings(of: target.element)
        let formatted = formatter.format(
            text,
            before: reading.textBeforeCaret,
            unreadable: reading.surroundings.unreadable)
        guard !formatted.isEmpty else {
            // Nothing left after trimming; touch nothing.
            return InsertionOutcome(tier: .accessibility, insertedText: "")
        }

        switch settings.method {
        case .appleScript:
            try await PasteboardInserter.insert(formatted, settings: settings) { [applePaster] in
                try applePaster.paste()
            }
            return InsertionOutcome(tier: .appleScript, insertedText: formatted)

        case .pasteboardAlways:
            try await pasteboardInsert(formatted)
            return InsertionOutcome(tier: .pasteboard, insertedText: formatted)

        case .auto:
            let decision = Self.autoTierDecision(
                hasElement: target.element != nil,
                isElectron: isElectron,
                canSetSelectedText: target.element.map(AXFocus.canSetSelectedText) ?? false,
                hasEnabledPasteItem: {
                    target.element != nil || AXFocus.hasEnabledPasteMenuItem(pid: target.appPID)
                }
            )
            switch decision {
            case .tryDirectThenPasteboard:
                // Force-unwrap safe: decision requires hasElement.
                switch AXDirectInserter.insert(formatted, into: target.element!) {
                case .inserted:
                    return InsertionOutcome(tier: .accessibility, insertedText: formatted)
                case .caretDidNotMove:
                    break // nothing landed; pasteboard tier is safe
                case .indeterminate(let why):
                    // May have partially landed — retrying would double-insert.
                    throw InsertionError.allTiersFailed("AX write indeterminate: \(why)")
                }
            case .pasteboard:
                break
            case .clipboardFallback:
                // The user's words must land somewhere they control.
                PasteboardInserter.writeForUser(formatted)
                throw InsertionError.noPasteTarget
            }
            try await pasteboardInsert(formatted)
            return InsertionOutcome(tier: .pasteboard, insertedText: formatted)
        }
    }

    enum AutoTierDecision: Equatable {
        case tryDirectThenPasteboard
        case pasteboard
        case clipboardFallback
    }

    /// Pure tier decision for `.auto` (unit-tested). Electron skips tier 1
    /// (AX writes return .success without inserting). When there is no
    /// focused element at all we are blind about where a synthetic ⌘V would
    /// land — the menu-bar duck-typing probe (lazily evaluated, it's an AX
    /// walk) decides between pasteboard and the clipboard fallback.
    static func autoTierDecision(
        hasElement: Bool,
        isElectron: Bool,
        canSetSelectedText: Bool,
        hasEnabledPasteItem: () -> Bool
    ) -> AutoTierDecision {
        if hasElement, !isElectron, canSetSelectedText {
            return .tryDirectThenPasteboard
        }
        return hasEnabledPasteItem() ? .pasteboard : .clipboardFallback
    }

    private func pasteboardInsert(_ text: String) async throws {
        try await PasteboardInserter.insert(text, settings: settings) {
            try await PasteboardInserter.postCmdV()
        }
    }
}
