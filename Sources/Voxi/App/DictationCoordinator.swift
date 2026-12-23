import AppKit
import Foundation

/// Runs one dictation session end-to-end: capture → transcribe → refine →
/// insert. Owned by AppState; kept separate so the pipeline is readable in one
/// place.
@MainActor
final class DictationCoordinator {
    /// True while audio is being captured.
    private(set) var isCapturing = false

    private let capture: AudioCapture
    private let registry: ASREngineRegistry
    private let inserter: TextInserter
    private let historyStore: HistoryStore
    private let dictionaryStore: DictionaryStore

    /// Counts recordings; the newest one owns the pill. An earlier dictation
    /// still being processed must not hide or replace what the pill shows for
    /// a recording started since.
    private(set) var session = 0

    /// How long `capture.start` took for the current session, for the trace.
    private var micStartDuration: Duration?

    /// Personal dictionary snapshot, refreshed when a session starts.
    private var dictionaryTerms: [DictionaryTerm] = []

    /// Hooks the shell (pill / menu bar) attaches to. All optional so the
    /// pipeline works headless.
    var onStateChange: ((PillState) -> Void)?

    init(
        capture: AudioCapture,
        registry: ASREngineRegistry,
        inserter: TextInserter,
        historyStore: HistoryStore,
        dictionaryStore: DictionaryStore
    ) {
        self.capture = capture
        self.registry = registry
        self.inserter = inserter
        self.historyStore = historyStore
        self.dictionaryStore = dictionaryStore
    }

    // MARK: - Hotkey event entry point

    func handle(_ event: HotkeyEvent, hotkeys: HotkeyController) {
        switch event {
        case .actionBegan:
            if isCapturing {
                // ChordStateMachine sends a second actionBegan when Fn+Space
                // latches a running push-to-talk hold: the same audio continues.
                onStateChange?(.recording(level: 0))
                return
            }
            beginSession(hotkeys: hotkeys)

        case .actionEnded:
            guard isCapturing else { return }
            finishSession(hotkeys: hotkeys)

        case .cancel, .aborted:
            guard isCapturing else { return }
            cancelSession(hotkeys: hotkeys)
        }
    }

    // MARK: - Session lifecycle

    private func beginSession(hotkeys: HotkeyController) {
        let micStarted = ContinuousClock.now
        do {
            try capture.start(deviceUID: UserDefaults.standard.string(forKey: "audio.inputDeviceUID"))
        } catch {
            voxiLog.error("Capture failed to start: \(error.localizedDescription)")
            onStateChange?(.notice("Microphone unavailable"))
            return
        }
        micStartDuration = micStarted.duration(to: .now)
        isCapturing = true
        session += 1
        hotkeys.sessionActive = true
        // Physical confirmation the mic is hot; no-op without a Force Touch trackpad.
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        onStateChange?(.recording(level: 0))
        Task { [weak self] in
            guard let self else { return }
            let terms = await self.loadDictionaryTerms()
            self.dictionaryTerms = terms
            // Warm the chosen model while the user speaks (the rules need
            // nothing). Same terms snapshot as process() uses, so a prefilled
            // prompt still matches.
            await RefinerChain(config: .load()).prewarm(
                context: RefinementContext(vocabulary: terms.map(\.canonical)))
        }
    }

    private func cancelSession(hotkeys: HotkeyController) {
        capture.cancel()
        isCapturing = false
        hotkeys.sessionActive = false
        onStateChange?(.idle)
        voxiLog.info("Dictation cancelled")
    }

    private func finishSession(hotkeys: HotkeyController) {
        guard isCapturing else { return }
        // Taken now: a new session may overwrite micStartDuration while this one processes.
        let trace = PipelineTrace(released: .now, micStart: micStartDuration)
        isCapturing = false
        onStateChange?(.processing)

        // Note the app dictated into *before* any await. This is only used for the
        // history row: the text itself goes to whichever app is frontmost at
        // insertion time.
        let targetApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        // Stopped here and not in the task: the next press can arrive before
        // the task runs, and would find the microphone still in use.
        let audio = capture.stop()
        hotkeys.sessionActive = false
        Task { [weak self, session] in
            await self?.process(audio: audio, targetApp: targetApp, trace: trace, session: session)
        }
    }

    /// Updates the pill for one dictation, unless a newer one has taken it over.
    private func show(_ state: PillState, for session: Int) {
        if session == self.session { onStateChange?(state) }
    }

    /// Internal so tests can run it without a microphone.
    func process(audio: CapturedAudio, targetApp: String?, trace: PipelineTrace, session: Int) async {
        let loudestRMS = audio.loudestWindowRMS
        let verdict = SignalGuard.verdict(peak: audio.peakLevel, rms: loudestRMS, duration: audio.duration)
        guard verdict == .speech else {
            voxiLog.notice("""
                Discarding capture: \(verdict.rawValue, privacy: .public) \
                (duration \(audio.duration, privacy: .public), peak \(audio.peakLevel, privacy: .public), \
                rms \(audio.rmsLevel, privacy: .public), loudest-window rms \(loudestRMS, privacy: .public))
                """)
            show(.notice(verdict == .noSignal
                ? "Microphone is sending no sound — check your input device"
                : "No speech detected — check your microphone"), for: session)
            return
        }
        var trace = trace
        trace.audioSeconds = audio.duration
        trace.loudness = (loudest: loudestRMS, clip: audio.rmsLevel)

        let terms = dictionaryTerms
        let vocabulary = terms.map(\.canonical)

        do {
            let engine = try await registry.loadSelected()
            let modelID = registry.loadedModelID ?? ""
            let hints = TranscriptionHints()
            let transcribeStarted = ContinuousClock.now
            let raw = try await engine.transcribe(samples: audio.samples, hints: hints)
            trace.record(.transcribe, from: transcribeStarted)
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                show(.notice("Nothing transcribed"), for: session)
                return
            }

            let chain = RefinerChain(config: .load(), dictionary: { terms })

            let refineStarted = ContinuousClock.now
            let outcome = await chain.refine(
                trimmed, context: RefinementContext(vocabulary: vocabulary))
            trace.record(.refine, from: refineStarted)
            guard !outcome.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                show(.notice("Nothing transcribed"), for: session)
                return
            }
            try await delivery(trace: trace, session: session).deliver(HistoryEntry(
                rawTranscript: trimmed,
                finalText: outcome.text,
                engineID: engine.id,
                modelID: modelID,
                refinerID: outcome.refinerID,
                targetAppBundleID: targetApp,
                durationSeconds: audio.duration
            ))
        } catch let failure as DictationDelivery.Failure {
            voxiLog.error("Insertion failed: \(failure.underlying.localizedDescription, privacy: .private)")
            show(.notice(failure.localizedDescription), for: session)
        } catch {
            voxiLog.error("Voice session failed: \(error.localizedDescription)")
            show(.notice(error.localizedDescription), for: session)
        }
    }

    // MARK: - Helpers

    private func delivery(trace: PipelineTrace, session: Int) -> DictationDelivery {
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
                // The pill goes idle as soon as the text lands, ahead of any
                // follow-up history write.
                self.show(.idle, for: session)
                voxiLog.notice("\(finished.line, privacy: .public)")
                return inserted
            }
        )
    }

    private func loadDictionaryTerms() async -> [DictionaryTerm] {
        guard let entries = try? await dictionaryStore.all() else { return [] }
        return entries.map { DictionaryTerm(canonical: $0.term, variants: $0.variants) }
    }
}
