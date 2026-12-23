import AppKit
import Foundation
import Observation
import os

let voxiLog = Logger(subsystem: "com.colin.voxi", category: "app")

/// Central coordinator. Owns the module controllers and routes events between
/// them (hotkey → capture → transcription → refinement → insertion), and fans
/// state out to the pill.
@MainActor
@Observable
final class AppState {
    private(set) var database: AppDatabase?
    private(set) var historyStore: HistoryStore?
    private(set) var dictionaryStore: DictionaryStore?

    let registry = ASREngineRegistry(engines: ASREngineRegistry.makeDefaultEngines())
    let capture = AudioCapture()
    let inserter = TextInserter()
    let hotkeys = HotkeyController()
    let pill = PillController()

    private(set) var coordinator: DictationCoordinator?
    private(set) var hubWindow: HubWindowController?

    private var eventTask: Task<Void, Never>?
    /// Display-only auto-gain for the pill waveform (see DisplayAutoGain).
    @ObservationIgnored private var pillGain = DisplayAutoGain()

    private(set) var lastError: String?

    /// Whether there is a dictation for the menu's history items to act on.
    private(set) var hasHistory = false
    /// The dictation the Hub should show in the "Fix a Word" sheet.
    var fixWordEntry: HistoryEntry?
    @ObservationIgnored private var historyTask: Task<Void, Never>?

    func start(updater: UpdaterController) {
        voxiLog.info("Voxi starting")
        hubWindow = HubWindowController(appState: self, updater: updater)
        do {
            let db = try AppDatabase()
            database = db
            let history = HistoryStore(database: db)
            let dictionary = DictionaryStore(database: db)
            historyStore = history
            dictionaryStore = dictionary

            let coordinator = DictationCoordinator(
                capture: capture,
                registry: registry,
                inserter: inserter,
                historyStore: history,
                dictionaryStore: dictionary
            )
            self.coordinator = coordinator

            wirePill(coordinator: coordinator)
            watchHistory(history)
        } catch {
            lastError = "Database unavailable: \(error.localizedDescription)"
            voxiLog.fault("AppDatabase init failed: \(error.localizedDescription)")
        }

        hotkeys.start()
        eventTask = Task { [weak self] in
            guard let self else { return }
            for await event in self.hotkeys.events {
                self.coordinator?.handle(event, hotkeys: self.hotkeys)
            }
        }

        // Prewarm the selected ASR engine so the first dictation isn't slow.
        Task { [registry] in
            do {
                _ = try await registry.loadSelected()
                voxiLog.info("ASR engine prewarmed")
            } catch {
                voxiLog.notice("ASR prewarm skipped: \(error.localizedDescription)")
            }
        }

        // Same for the on-device refiner model (1-3 s load otherwise paid on
        // the first dictation).
        let refinerConfig = RefinerConfig.load()
        if refinerConfig.backend == .localLLM {
            Task {
                do {
                    try await LocalLLMEngine.shared.ensureLoaded(modelID: refinerConfig.localModelID)
                    voxiLog.info("on-device refiner prewarmed")
                } catch {
                    voxiLog.notice("on-device refiner prewarm skipped: \(error.localizedDescription)")
                }
            }
        }
    }

    func shutdown() {
        voxiLog.info("Voxi shutting down")
        eventTask?.cancel()
        historyTask?.cancel()
        hotkeys.stop()
    }

    func openHub() {
        hubWindow?.show()
    }

    // MARK: - Last dictation

    func requestFixWord(_ entry: HistoryEntry) {
        openHub()
        // Asking again for the open sheet must not reset what was typed.
        if fixWordEntry?.id != entry.id { fixWordEntry = entry }
    }

    func fixLastDictation() {
        Task {
            guard let entry = try? await historyStore?.recent(limit: 1).first else { return }
            requestFixWord(entry)
        }
    }

    func pasteLastDictation() {
        guard let historyStore else { return }
        let paste = PasteLastDictation(
            latest: { try await historyStore.recent(limit: 1).first },
            insert: { [inserter] text in _ = try await inserter.insert(text) },
            notify: { [weak self] message in
                // A notice must not replace the recording pill.
                guard let self, self.coordinator?.isCapturing != true else { return }
                self.pill.transition(to: .notice(message))
            })
        Task {
            // Let the menu finish closing so the target app has its focus back.
            try? await Task.sleep(for: .milliseconds(150))
            await paste.run()
        }
    }

    private func watchHistory(_ store: HistoryStore) {
        historyTask = Task { [weak self] in
            do {
                for try await rows in store.observeRecent(limit: 1) {
                    self?.hasHistory = !rows.isEmpty
                }
            } catch {
                voxiLog.warning("History observation ended: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Pill wiring

    private func wirePill(coordinator: DictationCoordinator) {
        coordinator.onStateChange = { [weak self] state in
            guard let self else { return }
            if case .recording = state {
                self.pillGain.reset()
                self.pill.activeInputName = InputDeviceNaming.resolvedName(
                    uid: UserDefaults.standard.string(forKey: "audio.inputDeviceUID"),
                    devices: AudioCapture.listInputDevices())
            }
            self.pill.transition(to: state)
        }
        capture.onLevel = { [weak self] level in
            guard let self else { return }
            self.pill.level = self.pillGain.process(level)
        }
        // The pill's ✕/✓ mirror Esc and chord-release respectively. Ending a
        // session from the mouse leaves the keyboard-side chord state (e.g. a
        // toggle latch) dangling — reset it so Esc isn't swallowed afterwards.
        pill.onCancel = { [weak self] in
            guard let self, let coordinator = self.coordinator else { return }
            coordinator.handle(.cancel, hotkeys: self.hotkeys)
            self.hotkeys.resetChordState()
        }
        pill.onDone = { [weak self] in
            guard let self, let coordinator = self.coordinator else { return }
            coordinator.handle(.actionEnded(.pushToTalk), hotkeys: self.hotkeys)
            self.hotkeys.resetChordState()
        }
    }
}
