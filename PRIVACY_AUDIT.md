# Voxi Privacy Audit

Voxi's privacy claims, stated precisely enough to be verified against the code —
by a person or by an AI assistant. Don't trust the marketing copy; re-run the
audit below and append a dated result.

## The claims

| # | Claim | What must be true in the code |
|---|-------|-------------------------------|
| 1 | Dictation audio never leaves the machine | Capture (`Sources/Voxi/Capture/`) feeds ASR engines that run on-device (FluidAudio Parakeet, WhisperKit). No audio buffer reaches any network API. |
| 2 | Transcripts leave the machine only via user-configured backends | The only code in `Sources/` that sends transcript text over the network is the refiner backends (`AnthropicRefiner`, `OpenAICompatRefiner`), both inert until the user selects one and fills in its settings. |
| 3 | Voxi never launches other programs | No `Process()`, `NSTask` or `posix_spawn` use in `Sources/`. Related but separate: Voxi opens System Settings panes on request, the opt-in AppleScript paste asks System Events to press ⌘V, and Sparkle installs updates and relaunches Voxi. |
| 4 | History and dictionary are local only | GRDB SQLite at `~/Library/Application Support/Voxi/voxi.sqlite`; no sync, no upload; history clearable in the Hub. |
| 5 | No telemetry, analytics, or crash-reporting SDKs | No such imports in `Sources/` or dependencies in `project.yml` (deps: WhisperKit, FluidAudio, GRDB, LLM.swift, Sparkle). |
| 6 | Transcript content and API keys are never logged | Every `voxiLog` interpolation carries error descriptions, or device and timing metadata — never transcript text or key material (`steering/CODING_CONVENTIONS.md` rule). |
| 7 | The complete network surface is enumerable | (a) user-configured refiner endpoints; (b) one-time model downloads from Hugging Face — speech models via WhisperKit/FluidAudio, on-device refiner GGUFs via `LocalLLMDownloader` (pinned revisions, SHA-256 verified); (c) Sparkle appcast + DMG from GitHub (Release builds only). Nothing else. The Qwen refiner performs inference fully in-process — transcripts never reach the network through it. The Apple refiner calls the system's on-device `SystemLanguageModel` (FoundationModels), not Private Cloud Compute, and Voxi opens no connection for it; what happens inside the system framework cannot be verified from this repo. |

Known accepted tradeoffs (documented in `docs/architecture.md` Open Items): LLM API
keys live in UserDefaults, not Keychain (migration is a parked work item).

## Re-run the audit

Paste into Claude Code (or any code-capable assistant) at the repo root:

> Audit this repository against the seven claims in PRIVACY_AUDIT.md. For each
> claim: find every code path that could violate it (search for URLSession,
> URLRequest, http, Process/NSTask launches, os_log/Logger calls interpolating
> transcript or key variables, analytics SDK imports, and any write of audio or
> transcript data to network APIs). Report pass/fail per claim with file:line
> evidence, and list every network callsite you found. Then append a dated row
> to the Results section with the commit hash and your findings.

Enforcement between audits: `Scripts/privacy-preflight.sh` (run by
`Scripts/release.sh` before every release) mechanically blocks tracked secrets,
private artifacts, telemetry SDK imports, and unreviewed network callsites.

## Results

| Date | Commit | Auditor | Result |
|------|--------|---------|--------|
| 2026-07-26 | 155e903 | Claude Code (Fable 5) | All 7 claims pass. Network callsites in `Sources/`: `AnthropicRefiner.swift:20` (api.anthropic.com, user-keyed), `RefinerConfig.swift:26` + `RefinementSettings.swift:77` (localhost default for OpenAI-compat, user-configured). Model downloads and Sparkle occur via their libraries as claimed. Log audit: all `voxiLog` interpolations are error descriptions/metadata/IDs. No telemetry SDK imports. Dispatch path: `QueueRunner` runs cards only from the explicit Dispatch UI action. |
| 2026-12-26 | 1937bd6 (0.8.0) | Claude Code (Opus 5.6) | All 7 claims pass, checked by searching `Sources/`, not by capturing traffic. Network callsites: `AnthropicRefiner.swift:83` and `OpenAICompatRefiner.swift:34`, `:63` (user-configured), `LocalLLMDownloader.swift:60` (model download); speech-model downloads and Sparkle are in their libraries. No process launches; the six `NSWorkspace.open` calls all open System Settings panes. No telemetry SDK imports. Log audit: interpolations are timings, levels, IDs and error descriptions. Some error descriptions carry no explicit `privacy:`, which os.Logger redacts by default. |
