import Foundation

/// Which refiner backend the user selected in Settings. Declaration order is
/// the order Settings lists them in.
enum RefinerBackendID: String, Codable, CaseIterable, Sendable {
    case rules
    case apple
    case localLLM = "local-llm"
    case openAICompat = "openai-compat"
    case anthropic

    var displayName: String {
        switch self {
        case .rules: "Built-in cleanup"
        case .apple: "Apple's on-device model"
        case .localLLM: "Qwen on-device model"
        case .openAICompat: "Your own server"
        case .anthropic: "Anthropic API"
        }
    }
}

/// Persisted refinement settings. Stored as JSON in UserDefaults.
///
/// NOTE: API keys living in UserDefaults is an accepted v1 tradeoff for a
/// local, single-user tool; migrating them to the Keychain is a known
/// follow-up.
struct RefinerConfig: Codable, Equatable, Sendable {
    var backend: RefinerBackendID = .rules

    /// Selected GGUF model for the on-device backend.
    var localModelID: String = LocalLLMCatalog.recommended.id

    var openAIBaseURL: String = "http://localhost:11434"
    var openAIModel: String = ""
    var openAIAPIKey: String = ""

    var anthropicAPIKey: String = ""
    var anthropicModel: String = AnthropicRefiner.defaultModel

    static let defaultsKey = "voxi.refinerConfig"

    init() {}

    /// Lenient decoding: every field falls back to its default when absent,
    /// so config persisted by an older build survives new fields being added.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = RefinerConfig()
        backend = try container.decodeIfPresent(RefinerBackendID.self, forKey: .backend) ?? defaults.backend
        localModelID = try container.decodeIfPresent(String.self, forKey: .localModelID) ?? defaults.localModelID
        openAIBaseURL = try container.decodeIfPresent(String.self, forKey: .openAIBaseURL) ?? defaults.openAIBaseURL
        openAIModel = try container.decodeIfPresent(String.self, forKey: .openAIModel) ?? defaults.openAIModel
        openAIAPIKey = try container.decodeIfPresent(String.self, forKey: .openAIAPIKey) ?? defaults.openAIAPIKey
        anthropicAPIKey = try container.decodeIfPresent(String.self, forKey: .anthropicAPIKey) ?? defaults.anthropicAPIKey
        anthropicModel = try container.decodeIfPresent(String.self, forKey: .anthropicModel) ?? defaults.anthropicModel
    }

    static func load(from defaults: UserDefaults = .standard) -> RefinerConfig {
        guard let data = defaults.data(forKey: defaultsKey),
              let config = try? JSONDecoder().decode(RefinerConfig.self, from: data) else {
            return RefinerConfig()
        }
        return config
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    /// The configured LLM refiner, or nil when the selected backend is rules
    /// or its required fields are missing/invalid (→ rules-only operation).
    func makeLLMRefiner(session: URLSession = .shared) -> (any Refiner)? {
        switch backend {
        case .rules:
            return nil
        case .localLLM:
            guard let descriptor = LocalLLMCatalog.descriptor(for: localModelID),
                  LocalLLMCatalog.isDownloaded(
                    descriptor,
                    under: VoxiPaths.modelsDir(engineID: LocalLLMCatalog.engineID))
            else {
                return nil  // model missing → rules-only, dictation never breaks
            }
            return LocalRefiner(modelID: localModelID)
        case .apple:
            guard #available(macOS 26.0, *), AppleModelAvailability.current == .available else {
                return nil
            }
            return AppleRefiner()
        case .openAICompat:
            let urlString = openAIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let model = openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !model.isEmpty,
                  let url = URL(string: urlString),
                  url.scheme != nil, url.host != nil else {
                return nil
            }
            let key = openAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            return OpenAICompatRefiner(
                baseURL: url,
                model: model,
                apiKey: key.isEmpty ? nil : key,
                session: session
            )
        case .anthropic:
            let key = anthropicAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return nil }
            let model = anthropicModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return AnthropicRefiner(
                apiKey: key,
                model: model.isEmpty ? AnthropicRefiner.defaultModel : model,
                session: session
            )
        }
    }
}

/// Result of a chained refinement: the cleaned text plus which backend
/// actually produced it (for history's `refinerID`).
struct RefinementOutcome: Sendable, Equatable {
    var text: String
    var refinerID: String
    var usedLLM: Bool
    /// Why the LLM's work was not used; nil when it was, or none was configured.
    var fallback: Fallback?

    enum Fallback: Sendable, Equatable {
        /// The backend threw.
        case failed(String)
        /// `CleanupGuard` refused the output (carried for the eval harness;
        /// it is transcript content, so never log it).
        case rejected(CleanupGuard.Rejection, output: String)
    }
}

/// Runs the configured LLM refiner when there is one, with automatic
/// fallback to the rule-based refiner on ANY error, or on output that
/// `CleanupGuard` refuses — so refinement can never break the dictation loop.
/// Dictionary spellings are enforced on whatever an LLM wrote.
struct RefinerChain: Sendable {
    let llm: (any Refiner)?
    let rules: RuleBasedRefiner
    /// Which dictations reach `llm`; nil sends every one.
    var policy: ModelUsePolicy?
    /// The most a dictation waits for `llm` before the rules take over. The
    /// on-device backends stop sooner; this also covers a model still loading
    /// and a stalled connection. Below the pill's 15 s "Timed out".
    var timeLimit: Duration = .seconds(10)

    init(
        config: RefinerConfig,
        dictionary: @escaping @Sendable () -> [DictionaryTerm] = { [] },
        session: URLSession = .shared
    ) {
        self.llm = config.makeLLMRefiner(session: session)
        self.rules = RuleBasedRefiner(dictionary: dictionary)
        self.policy = .dictation
    }

    /// Direct injection, primarily for tests.
    init(llm: (any Refiner)?, rules: RuleBasedRefiner) {
        self.llm = llm
        self.rules = rules
    }

    /// The backend that will be tried first.
    var activeRefinerID: String { llm?.id ?? rules.id }

    func prewarm(context: RefinementContext) async {
        await llm?.prewarm(context: context)
    }

    func refine(_ transcript: String, context: RefinementContext) async -> RefinementOutcome {
        var fallback: RefinementOutcome.Fallback?
        if let llm, policy?.allows(transcript) != false {
            do {
                let output = try await Deadline.run(
                    timeLimit, timeoutError: RefinerError.backendUnavailable("took too long")
                ) {
                    try await llm.refine(transcript, context: context)
                }
                let terms = rules.terms(merging: context)
                // Both sides get the dictionary, so a respelling it asks for
                // never reads as a lost word.
                let text = RefinementRules.enforceDictionary(output, terms: terms)
                let source = RefinementRules.enforceDictionary(transcript, terms: terms)
                guard let rejection = CleanupGuard.rejection(input: source, output: text) else {
                    return RefinementOutcome(text: text, refinerID: llm.id, usedLLM: true)
                }
                voxiLog.warning("Refiner \(llm.id, privacy: .public) output rejected, using rules: \(rejection.rawValue, privacy: .public)")
                fallback = .rejected(rejection, output: output)
            } catch {
                voxiLog.warning("Refiner \(llm.id) failed, falling back to rules: \(error.localizedDescription)")
                fallback = .failed(error.localizedDescription)
            }
        }
        let text = (try? await rules.refine(transcript, context: context)) ?? transcript
        return RefinementOutcome(text: text, refinerID: rules.id, usedLLM: false, fallback: fallback)
    }
}
