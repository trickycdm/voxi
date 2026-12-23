import SwiftUI

/// Content of the main Hub window: History, Dictionary, and Settings. Hosted by
/// HubWindowController in a controller-owned NSWindow.
struct HubView: View {
    @State private var section: HubSection = .history

    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var appState = appState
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
        // The menu can ask while another section is showing.
        .onChange(of: appState.fixWordEntry?.id, initial: true) { _, id in
            if id != nil { section = .history }
        }
        .sheet(item: $appState.fixWordEntry) { entry in
            if let history = appState.historyStore, let dictionary = appState.dictionaryStore {
                FixWordView(model: FixWordModel(
                    entry: entry,
                    service: FixWordService(history: history, dictionary: dictionary)))
                    .id(entry.id)
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch section {
        case .history:
            if let store = appState.historyStore {
                HistoryView(
                    store: store,
                    fixingWord: appState.fixWordEntry != nil,
                    onFixWord: appState.requestFixWord)
            } else {
                databaseUnavailable
            }
        case .dictionary:
            if let store = appState.dictionaryStore {
                DictionaryView(store: store)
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
