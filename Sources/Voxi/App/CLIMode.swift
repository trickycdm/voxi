import Foundation
import os

/// Headless verification harness:
///
///     Voxi.app/Contents/MacOS/Voxi --transcribe <wav-path> [--engine <id>] [--model <id>]
///
/// Downloads the model if needed (progress on stderr), transcribes the file,
/// prints the transcript to stdout, and exits 0/1. `AppDelegate` must call
/// `CLIMode.runIfRequested()` first thing in `applicationDidFinishLaunching`
/// and skip normal startup when it returns true.
enum CLIMode {
    /// Parsed form of the CLI invocation. Pure and unit-testable.
    struct TranscribeRequest: Equatable, Sendable {
        enum Pipeline: Equatable, Sendable {
            /// Print the raw transcript only.
            case transcribe
            /// Transcribe then run the dictation refinement pass; print the result.
            case dictate
        }

        var wavPath: String
        var pipeline: Pipeline = .transcribe
        var engineID: String = ASREngineRegistry.defaultEngineID
        var modelID: String?
    }

    enum ParseOutcome: Equatable, Sendable {
        /// No CLI flag: launch the app normally.
        case notRequested
        case invalid(String)
        case request(TranscribeRequest)
        /// Run the refiner eval corpus (no audio involved). Optional path to
        /// a text file with one transcript per line; nil = built-in corpus.
        /// A nil `backend` evaluates the saved settings; otherwise they are
        /// neither read nor written. `model` is a GGUF id, or `plain` /
        /// `guided` for the Apple backend. `prewarm` warms the backend before
        /// each case, as recording start would.
        case refineEval(
            inputPath: String?, backend: RefinerBackendID? = nil,
            model: String? = nil, prewarm: Bool = false)
    }

    /// Parses everything after the executable path.
    static func parse(_ args: [String]) -> ParseOutcome {
        if args.contains("--refine-eval") {
            return parseRefineEval(args)
        }

        let pipelineFlags: [String: TranscribeRequest.Pipeline] = [
            "--transcribe": .transcribe, "--dictate": .dictate,
        ]
        // Any "--" argument is meant for this harness, so a mistyped or retired
        // flag fails loudly. Cocoa's own launch arguments use a single dash.
        guard args.contains(where: { $0.hasPrefix("--") }) else { return .notRequested }

        var wavPath: String?
        var pipeline: TranscribeRequest.Pipeline = .transcribe
        var engineID: String?
        var modelID: String?
        var index = 0
        while index < args.count {
            let arg = args[index]
            switch arg {
            case "--transcribe", "--dictate", "--engine", "--model":
                index += 1
                guard index < args.count, !args[index].hasPrefix("--") else {
                    return .invalid("missing value for \(arg)")
                }
                switch arg {
                case "--engine": engineID = args[index]
                case "--model": modelID = args[index]
                default:
                    wavPath = args[index]
                    pipeline = pipelineFlags[arg]!
                }
            default:
                return .invalid("unknown argument \(arg)")
            }
            index += 1
        }
        guard let wavPath else { return .invalid("missing audio file path") }
        var request = TranscribeRequest(wavPath: wavPath, pipeline: pipeline)
        if let engineID { request.engineID = engineID }
        request.modelID = modelID
        return .request(request)
    }

    private static func parseRefineEval(_ args: [String]) -> ParseOutcome {
        let usage = "--refine-eval takes only an optional transcript-file path, "
            + "--backend rules|local-llm|apple, --model <id> and --prewarm"
        guard args.first == "--refine-eval" else { return .invalid(usage) }

        var inputPath: String?
        var backend: RefinerBackendID?
        var model: String?
        var prewarm = false
        var rest = args.dropFirst()
        if let first = rest.first, !first.hasPrefix("--") {
            inputPath = first
            rest = rest.dropFirst()
        }
        while let flag = rest.popFirst() {
            if flag == "--prewarm" {
                prewarm = true
                continue
            }
            guard flag == "--backend" || flag == "--model",
                  let value = rest.popFirst(), !value.hasPrefix("--") else {
                return .invalid(usage)
            }
            if flag == "--model" {
                model = value
            } else if let id = RefinerBackendID(rawValue: value),
                      [.rules, .localLLM, .apple].contains(id) {
                backend = id
            } else {
                return .invalid(usage)
            }
        }
        if model != nil, backend != .localLLM, backend != .apple {
            return .invalid("--model needs --backend local-llm or apple")
        }
        return .refineEval(inputPath: inputPath, backend: backend, model: model, prewarm: prewarm)
    }

    /// Call at app launch. Returns true when Voxi was started in CLI mode and
    /// normal app startup must be skipped; the process exits when the
    /// transcription finishes.
    @MainActor
    static func runIfRequested() -> Bool {
        switch parse(Array(CommandLine.arguments.dropFirst())) {
        case .notRequested:
            return false
        case .invalid(let why):
            logToStderr("error: \(why)")
            logToStderr("""
            usage: Voxi --transcribe|--dictate <wav-path> [--engine <id>] [--model <id>]
                   Voxi --refine-eval [transcripts.txt] [--backend rules|local-llm|apple] [--model <id>] [--prewarm]
            """)
            exit(1)
        case .request(let request):
            Task {
                await execute(request)
            }
            return true
        case .refineEval(let inputPath, let backend, let model, let prewarm):
            Task {
                await executeRefineEval(
                    inputPath: inputPath, backend: backend, model: model, prewarm: prewarm)
            }
            return true
        }
    }

    /// Runs each corpus transcript through a refiner chain and reports what
    /// the guard did, how long each call took, and any chatbot replies. The
    /// prompt-iteration loop for the on-device backends; exits 0 only when no
    /// case trips the chatbot heuristics.
    @MainActor
    private static func executeRefineEval(
        inputPath: String?, backend: RefinerBackendID?, model: String?, prewarm: Bool
    ) async -> Never {
        let cases: [LocalLLMEvalCorpus.Case]
        if let inputPath {
            guard let content = try? String(contentsOfFile: inputPath, encoding: .utf8) else {
                logToStderr("error: cannot read \(inputPath)")
                exit(1)
            }
            cases = content.split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .map { LocalLLMEvalCorpus.Case(input: $0, expectation: "clean, don't answer") }
        } else {
            cases = LocalLLMEvalCorpus.cases
        }

        var chain = refineEvalChain(backend: backend, model: model)
        chain.policy = nil // measure the model at every length
        logToStderr("refiner under eval: \(chain.activeRefinerID) \(model ?? "")")
        if chain.llm == nil {
            if let backend, backend != .rules {
                let why = backend == .apple
                    ? AppleModelAvailability.current.explanation : "model not downloaded or unknown"
                logToStderr("error: \(backend.rawValue) is unavailable: \(why)")
                exit(1)
            }
            logToStderr("evaluating the rules refiner")
        }

        var failures = 0
        var stats = RefineEvalStats()
        for (index, evalCase) in cases.enumerated() {
            if prewarm {
                await chain.prewarm(context: RefinementContext())
                try? await Task.sleep(for: .seconds(1)) // the user is still speaking
            }
            let start = Date()
            let outcome = await chain.refine(evalCase.input, context: RefinementContext())
            let elapsed = Date().timeIntervalSince(start)
            let verdict = LocalLLMEvalCorpus.verdict(input: evalCase.input, output: outcome.text)
            if verdict.isChatbotResponse { failures += 1 }
            stats.record(elapsed, outcome: outcome)

            let words = evalCase.input.split(separator: " ").count
            let status = switch outcome.fallback {
            case .none: outcome.usedLLM ? "ACCEPTED" : "RULES"
            case .rejected(let rejection, _): "REJECTED \(rejection.rawValue)"
            case .failed(let why): "FELL-BACK \(why)"
            }
            print("[\(index + 1)/\(cases.count)] \(status) (\(String(format: "%.2f", elapsed))s, \(words)w) \(evalCase.input)")
            if case .rejected(_, let refused) = outcome.fallback {
                print("    model wrote: \(refused.replacingOccurrences(of: "\n", with: "\\n"))")
            }
            print("    -> \(outcome.text.replacingOccurrences(of: "\n", with: "\\n"))")
            if verdict.isChatbotResponse {
                print("    CHATBOT: \(verdict.reason) — expected: \(evalCase.expectation)")
            }
        }
        print(stats.summary)
        print(failures == 0 ? "all \(cases.count) cases passed" : "\(failures)/\(cases.count) cases FAILED")
        terminate(failures == 0 ? 0 : 1)
    }

    /// With an explicit backend the chain is built from default settings, so
    /// the saved ones are never read.
    private static func refineEvalChain(backend: RefinerBackendID?, model: String?) -> RefinerChain {
        guard let backend else { return RefinerChain(config: .load()) }
        if backend == .apple, let model {
            guard #available(macOS 26.0, *), let output = AppleRefiner.Output(rawValue: model) else {
                logToStderr("error: --model for apple is plain or guided (needs macOS 26)")
                exit(1)
            }
            return RefinerChain(llm: AppleRefiner(output: output), rules: RuleBasedRefiner())
        }
        var config = RefinerConfig()
        config.backend = backend
        if let model { config.localModelID = model }
        return RefinerChain(config: config)
    }

    /// llama.cpp's Metal backend can assert inside atexit teardown after the
    /// model has run, turning a successful eval into SIGABRT. `_exit` skips
    /// atexit handlers; flush both streams first since it also skips their
    /// flush.
    private static func terminate(_ code: Int32) -> Never {
        fflush(stdout)
        fflush(stderr)
        _exit(code)
    }

    @MainActor
    private static func execute(_ request: TranscribeRequest) async -> Never {
        do {
            let registry = ASREngineRegistry(engines: ASREngineRegistry.makeDefaultEngines())
            guard let engine = registry.engine(withID: request.engineID) else {
                let known = registry.engines.map(\.id).joined(separator: ", ")
                throw ASREngineError.transcriptionFailed(
                    "unknown engine '\(request.engineID)' (known: \(known))")
            }

            let models = try await engine.availableModels()
            let modelID: String
            if let requested = request.modelID {
                modelID = requested
            } else if let pick = models.first(where: \.isRecommended) ?? models.first {
                modelID = pick.id
            } else {
                throw ASREngineError.modelNotDownloaded("<engine has no models>")
            }

            if !(models.first(where: { $0.id == modelID })?.isDownloaded ?? false) {
                logToStderr("downloading \(engine.id)/\(modelID)…")
                let reporter = ProgressReporter()
                try await engine.downloadModel(modelID) { fraction in
                    reporter.report(fraction)
                }
                logToStderr("download complete")
            }

            logToStderr("loading \(engine.id)/\(modelID)…")
            try await engine.load(modelID: modelID)

            let url = URL(fileURLWithPath: request.wavPath)
            let samples = try AudioFileLoader.loadSamples16kMono(from: url)
            logToStderr("transcribing \(String(format: "%.1f", Double(samples.count) / 16_000))s of audio…")

            let text = try await engine.transcribe(samples: samples, hints: TranscriptionHints())
            await engine.unload()

            switch request.pipeline {
            case .transcribe:
                print(text)
            case .dictate:
                let chain = RefinerChain(config: .load())
                let outcome = await chain.refine(text, context: RefinementContext())
                logToStderr("refiner: \(outcome.refinerID)")
                print(outcome.text)
            }
            terminate(0)
        } catch {
            logToStderr("error: \((error as? LocalizedError)?.errorDescription ?? String(describing: error))")
            terminate(1)
        }
    }

    private static func logToStderr(_ message: String) {
        fputs(message + "\n", stderr)
    }
}

/// Throttles download-progress callbacks (which arrive on arbitrary queues)
/// down to one stderr line per 5% step.
private final class ProgressReporter: Sendable {
    private let lastStep = OSAllocatedUnfairLock(initialState: -1)

    func report(_ fraction: Double) {
        let step = Int((fraction * 100).rounded(.down)) / 5
        let shouldPrint = lastStep.withLock { last in
            guard step > last else { return false }
            last = step
            return true
        }
        if shouldPrint {
            fputs("  \(step * 5)%\n", stderr)
        }
    }
}
