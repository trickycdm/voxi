import SwiftUI

/// Content of the main Hub window: History, Dictionary, and Settings. Hosted by
/// HubWindowController in a controller-owned NSWindow.
struct HubView: View {
    @State private var section: HubSection = .history

    @Environment(AppState.self) private var appState

    var body: some View {
        HStack(spacing: 0) {
            HubRailView(selection: $section)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.voxiPaper)
        }
        // Full bleed under the hidden titlebar; the rail owns the top edge.
        .ignoresSafeArea(.container, edges: .top)
        // Matches the window's contentMinSize.
        .frame(minWidth: 880, minHeight: 520)
    }

    @ViewBuilder
    private var detail: some View {
        switch section {
        case .history:
            if let store = appState.historyStore {
                HistoryView(store: store)
            } else {
                databaseUnavailable
            }
        case .dictionary:
            if let store = appState.dictionaryStore,
                let learnedStore = appState.learnedCorrectionStore
            {
                DictionaryView(store: store, learnedStore: learnedStore)
            } else {
                databaseUnavailable
            }
        case .settings:
            HubSettingsView()
        }
    }

    private var databaseUnavailable: some View {
        ContentUnavailableView(
            "Database Unavailable",
            systemImage: "externaldrive.badge.exclamationmark",
            description: Text(appState.lastError ?? "Voxi could not open its local database.")
        )
    }
}
