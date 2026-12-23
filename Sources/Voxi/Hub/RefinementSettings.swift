import SwiftUI

/// Editing state for the Refinement settings section. `config` is a working
/// copy: backend + model selection persist the moment they change, credential
/// fields wait for the explicit Save. Round-trip, auto-save split, and
/// dirty-tracking are unit-tested.
@MainActor
@Observable
final class RefinementModel {
    enum TestState: Equatable {
        case idle
        case testing
        case ok(String)
        case failed(String)
    }

    var config: RefinerConfig {
        didSet {
            if config != oldValue { testState = .idle }
            autoSavePickerChanges(oldValue: oldValue)
        }
    }
    private(set) var savedConfig: RefinerConfig
    private(set) var testState: TestState = .idle

    let appleAvailability: AppleModelAvailability

    private let defaults: UserDefaults
    private let unloadLocalModel: @Sendable () async -> Void
    /// The latest unload, so tests can wait for it.
    private(set) var unloading: Task<Void, Never>?

    init(
        defaults: UserDefaults = .standard,
        appleAvailability: AppleModelAvailability = .current,
        unloadLocalModel: @escaping @Sendable () async -> Void = {
            await LocalLLMEngine.shared.unload()
        }
    ) {
        self.defaults = defaults
        self.appleAvailability = appleAvailability
        self.unloadLocalModel = unloadLocalModel
        let loaded = RefinerConfig.load(from: defaults)
        config = loaded
        savedConfig = loaded
    }

    var isDirty: Bool { config != savedConfig }

    /// Only the credential backends need the explicit Save button — backend
    /// and model selection persist on change.
    var showsSaveButton: Bool {
        config.backend == .openAICompat || config.backend == .anthropic
    }

    /// Picking a downloaded model means using it, so the backend follows.
    func useLocalModel(_ modelID: String) {
        var updated = config
        updated.backend = .localLLM
        updated.localModelID = modelID
        config = updated
    }

    func save() {
        config.save(to: defaults)
        savedConfig = config
    }

    /// Backend + on-device model choice aren't credentials: persist them the
    /// moment they change (a selected model row that silently needed Save was
    /// a trap). Credential fields stay behind isDirty/Save.
    private func autoSavePickerChanges(oldValue: RefinerConfig) {
        guard config.backend != oldValue.backend
                || config.localModelID != oldValue.localModelID else { return }
        var persisted = savedConfig
        persisted.backend = config.backend
        persisted.localModelID = config.localModelID
        persisted.save(to: defaults)
        savedConfig = persisted
        if oldValue.backend == .localLLM, config.backend != .localLLM {
            unloading = Task { [unloadLocalModel] in await unloadLocalModel() }
        }
    }

    /// Tests the *currently edited* configuration (no save required).
    func testConnection() async {
        testState = .testing
        if config.backend == .rules {
            testState = .ok("Built-in cleanup is always available.")
            return
        }
        if config.backend == .apple, appleAvailability != .available {
            testState = .failed(appleAvailability.explanation)
            return
        }
        guard let refiner = config.makeLLMRefiner() else {
            testState = .failed(config.backend == .localLLM
                ? "On-device model not downloaded — download it below."
                : "Configuration incomplete — fill in the required fields.")
            return
        }
        do {
            try await refiner.testConnection()
            testState = .ok("Connected to \(refiner.displayName).")
        } catch {
            testState = .failed(error.localizedDescription)
        }
    }
}

/// What dictation is really cleaned up by, which is not always what was
/// picked. Pure, so every combination is testable.
struct RefinementStatus: Equatable, Sendable {
    var text: String
    /// The chosen method cannot run, so the built-in cleanup stands in.
    var isFallback = false

    static func inUse(
        _ config: RefinerConfig,
        apple: AppleModelAvailability,
        localModelDownloaded: Bool
    ) -> RefinementStatus {
        func standIn(_ why: String) -> RefinementStatus {
            RefinementStatus(text: "In use now: built-in cleanup. \(why)", isFallback: true)
        }
        func model(_ name: String) -> RefinementStatus {
            let words = ModelUsePolicy.dictation.words
            return RefinementStatus(
                text: "In use now: \(name) for dictations of \(words.lowerBound) to "
                    + "\(words.upperBound) words, built-in cleanup for the rest.")
        }
        switch config.backend {
        case .rules:
            return RefinementStatus(text: "In use now: built-in cleanup.")
        case .apple:
            return apple == .available ? model("Apple's model") : standIn(apple.explanation)
        case .localLLM:
            guard localModelDownloaded,
                  let descriptor = LocalLLMCatalog.descriptor(for: config.localModelID) else {
                return standIn("The selected Qwen model is not downloaded.")
            }
            // "Qwen 3.5 2B — best cleanup" → "Qwen 3.5 2B".
            return model(descriptor.displayName.components(separatedBy: " —")[0])
        case .openAICompat:
            return config.makeLLMRefiner() == nil
                ? standIn("Enter the server's address and model, then Save.")
                : model("your server")
        case .anthropic:
            return config.makeLLMRefiner() == nil
                ? standIn("Enter an API key, then Save.")
                : model("Anthropic")
        }
    }

    /// One sentence per option: what it adds and what it costs. Times are
    /// rounded from `--refine-eval` on an M4 Max.
    static func summary(of backend: RefinerBackendID) -> String {
        switch backend {
        case .rules:
            "Instant: removes ums and repeated words and tidies punctuation."
        case .apple:
            "Usually adds about half a second to polish punctuation and apply some spoken corrections."
        case .localLLM:
            "Usually adds about half a second (less with the small model) and keeps the model in memory, but leaves most spoken corrections as said."
        case .openAICompat:
            "Sends the text to a server you run, such as Ollama or LM Studio; speed and quality depend on its model."
        case .anthropic:
            "Sends the text to Anthropic over the internet, using your API key, which they bill."
        }
    }
}

/// Download/delete state for the on-device GGUF models, presented through the
/// same `ModelRowView` rows as the speech models (descriptors mapped to
/// `ASRModelInfo`). Selection lives in `RefinerConfig.localModelID` and
/// persists on change via RefinementModel's auto-save.
@MainActor
@Observable
final class LocalLLMModel {
    private(set) var rows: [ASRModelInfo] = []
    /// modelID → 0...1 while a download is in flight.
    private(set) var downloadProgress: [String: Double] = [:]
    var errorMessage: String?

    private let downloader = LocalLLMDownloader()
    private let modelsDir: URL

    init(modelsDir: URL = VoxiPaths.modelsDir(engineID: LocalLLMCatalog.engineID)) {
        self.modelsDir = modelsDir
    }

    func refresh() {
        rows = LocalLLMCatalog.curated.map { descriptor in
            ASRModelInfo(
                id: descriptor.id,
                displayName: descriptor.displayName,
                sizeMB: descriptor.sizeMB,
                isDownloaded: LocalLLMCatalog.isDownloaded(descriptor, under: modelsDir),
                isRecommended: descriptor.isRecommended
            )
        }
    }

    func download(_ modelID: String) async {
        guard let descriptor = LocalLLMCatalog.descriptor(for: modelID),
              downloadProgress[modelID] == nil else { return }
        downloadProgress[modelID] = 0
        do {
            try await downloader.download(descriptor, to: modelsDir) { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self, self.downloadProgress[modelID] != nil else { return }
                    self.downloadProgress[modelID] = progress
                }
            }
            errorMessage = nil
        } catch {
            errorMessage = "Download failed: \(error.localizedDescription)"
        }
        downloadProgress[modelID] = nil
        refresh()
    }

    func delete(_ modelID: String) async {
        guard let descriptor = LocalLLMCatalog.descriptor(for: modelID) else { return }
        await LocalLLMEngine.shared.unload()
        await downloader.delete(descriptor, from: modelsDir)
        refresh()
    }
}

struct RefinementSettingsSection: View {
    @State private var model: RefinementModel
    @State private var localModels: LocalLLMModel

    init(model: RefinementModel = RefinementModel(), localModels: LocalLLMModel = LocalLLMModel()) {
        _model = State(initialValue: model)
        _localModels = State(initialValue: localModels)
    }

    var body: some View {
        refinementSection
        onDeviceModelSection
    }

    /// Bay 1: the choice of method, its credential fields, and what is in use.
    private var refinementSection: some View {
        Section {
            ForEach(RefinerBackendID.allCases, id: \.self) { backend in
                backendRow(backend)
            }

            switch model.config.backend {
            case .rules, .localLLM, .apple:
                EmptyView()
            case .openAICompat:
                TextField(
                    "Base URL",
                    text: $model.config.openAIBaseURL,
                    prompt: Text("http://localhost:11434")
                )
                .autocorrectionDisabled()
                TextField(
                    "Model",
                    text: $model.config.openAIModel,
                    prompt: Text("e.g. llama3.2")
                )
                .autocorrectionDisabled()
                SecureField(
                    "API key (optional)",
                    text: $model.config.openAIAPIKey
                )
            case .anthropic:
                SecureField("API key", text: $model.config.anthropicAPIKey)
                TextField(
                    "Model",
                    text: $model.config.anthropicModel,
                    prompt: Text(AnthropicRefiner.defaultModel)
                )
                .autocorrectionDisabled()
            }

            HStack {
                if model.showsSaveButton {
                    Button("Save") { model.save() }
                        .disabled(!model.isDirty)
                }
                Button("Test Connection") {
                    Task { await model.testConnection() }
                }
                .disabled(model.testState == .testing)
                testStatus
            }

            inUseLine
        } header: {
            Text("Refinement").voxiPlaque()
        } footer: {
            Text("A model is only used for dictations of 6 to 60 words. If its answer drops or adds words, or takes too long, you get the built-in cleanup.")
        }
    }

    private func backendRow(_ backend: RefinerBackendID) -> some View {
        let selected = model.config.backend == backend
        return Button {
            model.config.backend = backend
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.sm) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(backend.displayName)
                        if backend == .rules {
                            Text("Recommended")
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.tint.opacity(0.15), in: Capsule())
                                .foregroundStyle(.tint)
                        }
                    }
                    Text(RefinementStatus.summary(of: backend))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if backend == .apple, model.appleAvailability != .available {
                        Label(model.appleAvailability.explanation, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(Color.voxiWarning)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var inUseLine: some View {
        let status = RefinementStatus.inUse(
            model.savedConfig,
            apple: model.appleAvailability,
            localModelDownloaded: isDownloaded(model.savedConfig.localModelID))
        return Label(
            status.text,
            systemImage: status.isFallback ? "exclamationmark.triangle" : "checkmark.circle"
        )
        .font(.callout)
        .foregroundStyle(status.isFallback ? Color.voxiWarning : Color.voxiSuccess)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func isDownloaded(_ modelID: String) -> Bool {
        localModels.rows.contains { $0.id == modelID && $0.isDownloaded }
    }

    /// Bay 2: the on-device model garage. Always present — model files exist
    /// independent of the selected backend, and this keeps the section
    /// anatomy identical to Speech.
    private var onDeviceModelSection: some View {
        Section {
            ForEach(localModels.rows) { info in
                let inUse = model.config.backend == .localLLM && model.config.localModelID == info.id
                // No "Recommended" badge here: the built-in cleanup is the
                // recommendation, and a second badge would contradict it.
                ModelRowView(
                    info: ASRModelInfo(
                        id: info.id, displayName: info.displayName, sizeMB: info.sizeMB,
                        isDownloaded: info.isDownloaded, isRecommended: false),
                    isSelected: inUse,
                    progress: localModels.downloadProgress[info.id],
                    onDownload: { Task { await localModels.download(info.id) } },
                    onDelete: { Task { await localModels.delete(info.id) } },
                    onSelect: { model.useLocalModel(info.id) },
                    note: info.isDownloaded && !inUse ? "Downloaded, not in use" : nil
                )
            }
            if let error = localModels.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(Color.voxiDanger)
            }
        } header: {
            Text("Qwen Models").voxiPlaque()
        } footer: {
            Text("Models are stored locally and can be deleted anytime.")
        }
        .task { localModels.refresh() }
    }

    @ViewBuilder
    private var testStatus: some View {
        switch model.testState {
        case .idle:
            EmptyView()
        case .testing:
            ProgressView()
                .controlSize(.small)
        case .ok(let message):
            Label(message, systemImage: "checkmark.circle.fill")
                .foregroundStyle(Color.voxiSuccess)
                .font(.callout)
        case .failed(let message):
            Label(message, systemImage: "xmark.circle.fill")
                .foregroundStyle(Color.voxiDanger)
                .font(.callout)
                .lineLimit(2)
        }
    }
}
