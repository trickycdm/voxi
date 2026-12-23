import AppKit
import Foundation

/// Runs one voice session end-to-end: capture → transcribe → refine →
/// insert (dictation) or enqueue a card (command). Owned by AppState; kept
/// separate so the pipeline is readable in one place.
@MainActor
final class DictationCoordinator {
    enum SessionKind: Equatable {
        case dictation
        case command
    }

    /// Non-nil while audio is being captured.
    private(set) var activeSession: SessionKind?

    private let capture: AudioCapture
    private let registry: ASREngineRegistry
    private let inserter: TextInserter
    private let historyStore: HistoryStore
    private let dictionaryStore: DictionaryStore
    private let cardStore: CardStore

    /// How long `capture.start` took for the current session, for the trace.
    private var micStartDuration: Duration?

    /// Personal dictionary snapshot, refreshed when a session starts.
    private var dictionaryTerms: [DictionaryTerm] = []

    /// Hooks the shell (pill / menu bar) attaches to. All optional so the
    /// pipeline works headless.
    var onStateChange: ((PillState) -> Void)?
    var onCardQueued: ((ActionCard) -> Void)?
    /// Fires after a dictation lands in the target app — the shell attaches
    /// the post-insert correction observer here.
    var onInserted: ((_ insertedText: String, _ targetAppBundleID: String?) -> Void)?

    init(
        capture: AudioCapture,
        registry: ASREngineRegistry,
        inserter: TextInserter,
        historyStore: HistoryStore,
        dictionaryStore: DictionaryStore,
        cardStore: CardStore
    ) {
        self.capture = capture
        self.registry = registry
        self.inserter = inserter
        self.historyStore = historyStore
        self.dictionaryStore = dictionaryStore
        self.cardStore = cardStore
    }

    // MARK: - Hotkey event entry point

    func handle(_ event: HotkeyEvent, hotkeys: HotkeyController) {
        switch event {
        case .actionBegan(let action):
            let kind: SessionKind = (action == .commandMode) ? .command : .dictation
            if activeSession != nil {
                // Retarget convention from ChordStateMachine: a new actionBegan
                // while capturing means the same audio continues under the new kind
                // (Fn PTT upgraded to Fn+Ctrl command, or latched by Fn+Space).
                activeSession = kind
                onStateChange?(.recording(mode: kind.pillMode, level: 0))
                return
            }
            beginSession(kind, hotkeys: hotkeys)

        case .actionEnded:
            guard activeSession != nil else { return }
            finishSession(hotkeys: hotkeys)

        case .cancel, .aborted:
            guard activeSession != nil else { return }
            cancelSession(hotkeys: hotkeys)
        }
    }

    // MARK: - Session lifecycle

    private func beginSession(_ kind: SessionKind, hotkeys: HotkeyController) {
        let micStarted = ContinuousClock.now
        do {
            try capture.start(deviceUID: UserDefaults.standard.string(forKey: "audio.inputDeviceUID"))
        } catch {
            voxiLog.error("Capture failed to start: \(error.localizedDescription)")
            onStateChange?(.notice("Microphone unavailable"))
            return
        }
        micStartDuration = micStarted.duration(to: .now)
        activeSession = kind
        hotkeys.sessionActive = true
        // Physical confirmation the mic is hot; no-op without a Force Touch trackpad.
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        onStateChange?(.recording(mode: kind.pillMode, level: 0))
        Task { [weak self] in
            guard let self else { return }
            let terms = await self.loadDictionaryTerms()
            self.dictionaryTerms = terms
            // Warm the on-device refiner's KV cache while the user speaks.
            // Same terms snapshot as process() uses, so the prefilled prefix
            // matches the generate-time prompt for this session. Command mode
            // skips it — the local backend hands cards to the rules path.
            let config = RefinerConfig.load()
            if config.backend == .localLLM, case .dictation = kind {
                await LocalLLMEngine.shared.prefill(
                    systemPrefix: LocalLLMPrompts.stablePrefix(vocabulary: terms.map(\.canonical)),
                    modelID: config.localModelID
                )
            }
        }
    }

    private func cancelSession(hotkeys: HotkeyController) {
        capture.cancel()
        activeSession = nil
        hotkeys.sessionActive = false
        onStateChange?(.idle)
        voxiLog.info("Dictation cancelled")
    }

    private func finishSession(hotkeys: HotkeyController) {
        guard let kind = activeSession else { return }
        // Taken now: a new session may overwrite micStartDuration while this one processes.
        let trace = PipelineTrace(released: .now, micStart: micStartDuration)
        activeSession = nil
        onStateChange?(.processing)

        // Note the app dictated into *before* any await. This is only used for the
        // history row and correction learning: the text itself goes to whichever
        // app is frontmost at insertion time.
        let targetApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        Task { [weak self] in
            guard let self else { return }
            let audio = await self.capture.stop()
            hotkeys.sessionActive = false
            await self.process(audio: audio, kind: kind, targetApp: targetApp, trace: trace)
        }
    }

    private func process(
        audio: CapturedAudio, kind: SessionKind, targetApp: String?, trace: PipelineTrace
    ) async {
        let loudestRMS = audio.loudestWindowRMS
        let verdict = SignalGuard.verdict(peak: audio.peakLevel, rms: loudestRMS, duration: audio.duration)
        guard verdict == .speech else {
            voxiLog.notice("""
                Discarding capture: \(verdict.rawValue, privacy: .public) \
                (duration \(audio.duration, privacy: .public), peak \(audio.peakLevel, privacy: .public), \
                rms \(audio.rmsLevel, privacy: .public), loudest-window rms \(loudestRMS, privacy: .public))
                """)
            onStateChange?(.notice(verdict == .noSignal
                ? "Microphone is sending no sound — check your input device"
                : "No speech detected — check your microphone"))
            return
        }
        var trace = trace
        trace.audioSeconds = audio.duration
        trace.loudness = (loudest: loudestRMS, clip: audio.rmsLevel)

        let terms = dictionaryTerms
        let vocabulary = terms.map(\.canonical)

        do {
            let engine = try await registry.loadSelected()
            let hints = TranscriptionHints(vocabulary: vocabulary)
            let transcribeStarted = ContinuousClock.now
            let raw = try await engine.transcribe(samples: audio.samples, hints: hints)
            trace.record(.transcribe, from: transcribeStarted)
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                onStateChange?(.notice("Nothing transcribed"))
                return
            }

            let chain = RefinerChain(config: .load(), dictionary: { terms })
            let modelID = registry.selectedModelID(for: engine.id) ?? ""

            switch kind {
            case .dictation:
                let refineStarted = ContinuousClock.now
                let outcome = await chain.refine(
                    trimmed,
                    context: RefinementContext(mode: .dictation, vocabulary: vocabulary)
                )
                trace.record(.refine, from: refineStarted)
                guard !outcome.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    onStateChange?(.notice("Nothing transcribed"))
                    return
                }
                try await delivery(targetApp: targetApp, trace: trace).deliver(HistoryEntry(
                    rawTranscript: trimmed,
                    finalText: outcome.text,
                    engineID: engine.id,
                    modelID: modelID,
                    refinerID: outcome.refinerID,
                    targetAppBundleID: targetApp,
                    durationSeconds: audio.duration
                ))

            case .command:
                let outcome = await chain.refineCard(
                    from: trimmed,
                    context: RefinementContext(mode: .command, vocabulary: vocabulary)
                )
                let card = ActionCard(
                    title: outcome.draft.title,
                    summary: outcome.draft.summary,
                    prompt: outcome.draft.prompt,
                    rawTranscript: trimmed,
                    refinedByLLM: outcome.draft.refinedByLLM,
                    dispatcherID: DispatcherRegistry.defaultDispatcherID,
                    paramsJSON: Self.defaultCardParams()
                )
                try await cardStore.insert(card)
                onStateChange?(.notice("Queued: \(card.title)"))
                onCardQueued?(card)
                try await historyStore.save(HistoryEntry(
                    rawTranscript: trimmed,
                    finalText: card.prompt,
                    engineID: engine.id,
                    modelID: modelID,
                    refinerID: outcome.refinerID,
                    targetAppBundleID: nil,
                    durationSeconds: audio.duration
                ))
            }
        } catch let failure as DictationDelivery.Failure {
            voxiLog.error("Insertion failed: \(failure.underlying.localizedDescription, privacy: .private)")
            onStateChange?(.notice(failure.localizedDescription))
        } catch {
            voxiLog.error("Voice session failed: \(error.localizedDescription)")
            onStateChange?(.notice(error.localizedDescription))
        }
    }

    // MARK: - Helpers

    private func delivery(targetApp: String?, trace: PipelineTrace) -> DictationDelivery {
        DictationDelivery(
            targetIsSecureField: { [inserter] in inserter.targetIsSecureField },
            save: { [historyStore] entry in
                try await historyStore.save(entry)
            },
            insert: { text in
                let insertStarted = ContinuousClock.now
                let inserted = try await self.inserter.insert(text).insertedText
                let insertEnded = ContinuousClock.now
                var finished = trace
                finished.record(.insert, from: insertStarted, to: insertEnded)
                finished.record(.total, from: finished.released, to: insertEnded)
                // Shell hooks fire as soon as the text lands, ahead of any
                // follow-up history write.
                self.onStateChange?(.idle)
                self.onInserted?(inserted, targetApp)
                voxiLog.notice("\(finished.line, privacy: .public)")
                return inserted
            }
        )
    }

    private func loadDictionaryTerms() async -> [DictionaryTerm] {
        guard let entries = try? await dictionaryStore.all() else { return [] }
        return entries.map { DictionaryTerm(canonical: $0.term, variants: $0.variants) }
    }

    /// Pre-fill the card's working directory from the recent-dirs MRU so a
    /// card is dispatchable with one click when the user works in one repo.
    private static func defaultCardParams() -> String {
        let recent = UserDefaults.standard.stringArray(forKey: "voxi.recentDirs")?.first ?? ""
        let params = ["workingDirectory": recent]
        guard let data = try? JSONEncoder().encode(params),
              let json = String(data: data, encoding: .utf8) else { return "{}" }
        return json
    }
}

private extension DictationCoordinator.SessionKind {
    var pillMode: PillState.RecordingMode {
        switch self {
        case .dictation: .dictation
        case .command: .command
        }
    }
}
