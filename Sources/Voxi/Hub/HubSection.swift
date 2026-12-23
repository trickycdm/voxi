import Foundation

/// The Hub's left-nav sections. Order defines the rail order and the
/// auto-generated ⌘1…⌘N shortcuts (HubRailView enumerates `allCases`).
enum HubSection: String, CaseIterable, Identifiable {
    case history
    case dictionary
    case settings

    var id: Self { self }

    var title: String {
        switch self {
        case .history: "History"
        case .dictionary: "Dictionary"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .history: "clock.arrow.circlepath"
        case .dictionary: "character.book.closed"
        case .settings: "gearshape"
        }
    }
}
