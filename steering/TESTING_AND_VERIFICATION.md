# Testing & Verification

> _Cross-cutting standard — how we test, how we verify a change is done, and what review focuses on. Voxi uses Swift Testing (`@Suite`/`@Test`), running in-process against the app binary. Bundled as one discipline: write the test, prove it works, review the diff._

## Testing

- **Framework: Swift Testing** (`import Testing`, `@Suite`, `@Test`, `#expect`) — not XCTest. Suites group by module (`PersistenceTests`, `InsertionTests`); collaborators are faked via the module's small protocols or injected closures (e.g. `DictationDelivery`'s `save` and `insert`).
- **The pure-logic-extraction rule — the load-bearing pattern of this codebase.** Decisions are factored into pure, system-API-free types and tested exhaustively there: `ChordStateMachine` (hotkeys), `PillTimingPolicy` (pill show/hide), `RefinementRules`, `SmartFormatter`, `PillLayoutPolicy`, `MicTestGate`, `CLIMode.parse`. **New features must follow it**: if a behavior needs a mic, a window, or an event tap to test, extract the decision into a pure type first and test that. The thin shell around it gets manual verification instead.
- **Audio fixtures** are generated, not committed: run `./Scripts/make-test-audio.sh` (uses `say` + `ffmpeg`) before ASR-touching test runs.
- **The unit-test host skips normal app startup.** The host is Voxi itself, so `applicationDidFinishLaunching` returns early when `XCTestConfigurationFilePath` is set; otherwise a test run would open the user's real database and install a second event tap. Keep new startup work below that guard.
- **The on-device refiner eval** is env-gated because it loads the real model and runs for minutes: `TEST_RUNNER_VOXI_LOCAL_LLM_EVAL=1 xcodebuild … test -only-testing:VoxiTests/LocalLLMEvalTests`. Gotcha: xcodebuild only forwards env vars prefixed `TEST_RUNNER_` (the prefix is stripped inside the test process — the code checks `VOXI_LOCAL_LLM_EVAL`).
- **The headless CLI harness is the pipeline's integration surface** — no mic or permissions needed: `Voxi.app/Contents/MacOS/Voxi --transcribe|--dictate <wav> [--engine parakeet|whisperkit]`. Use it to verify ASR/refinement changes end-to-end.

### When to test

| Change type | Required coverage |
| --- | --- |
| Pure-logic type (state machine, policy, rules) | Unit tests: happy path + edge cases + at least one hostile input |
| New persisted field / migration | Round-trip test + previous-version upgrade test |
| Bug fix | **Regression rule, no exceptions:** a test that fails without the fix and passes with it |
| Mic / TCC / window / tap behavior | Pure-extracted decisions unit-tested; the shell gets a listed manual verification step |
| Menu-bar items / scene↔controller wiring | Manual click-through only — wiring bugs (e.g. a silently failing `NSApp.delegate` cast) compile clean and pass every unit test; both 0.4.1 fixes were this class, shipped because the GUI checklist was skipped |

### Test discipline

- **Behavioural, not implementation.** Assert outputs and effects, not internals. A test that breaks on a valid refactor is testing the wrong thing.
- **Fix bugs, never work around them in tests.** A test that passes by avoiding the real interaction is hiding a production bug.
- **Compare `CGFloat` results against plain literals in `#expect`.** `#expect(origin.y == -1080 + 96)` fails even when both sides print as `-984` — the macro evaluates the integer-literal arithmetic on its own before the comparison. Write `#expect(origin.y == -984)` instead.

## Verification before completion

1. `xcodegen generate` (if project.yml changed **or any source/test file was added, renamed, or deleted** — the `.xcodeproj` globs files at generate time, so a build after adding a file silently excludes it; a green test run proves nothing about a test file the project never compiled) → `xcodebuild … build` — zero errors, zero new warnings (strict concurrency warnings are bugs).
2. `xcodebuild … test` — full suite, not just the new tests. If you added a test file, confirm its suite name appears in the output.
3. **Self-review the diff** with hostile inputs in mind: edge cases, error paths at system boundaries, isolation annotations on new closures, duplication of existing helpers.
4. **Prove the feature works, not just the code.** Pipeline changes: run the CLI harness. UI/capture/hotkey changes: run the app and exercise the flow (dictate, watch the pill). If a step needs a human (permission grant, live mic), list it explicitly as a manual step — never claim it verified. Anything that animates, polls, observes or keeps memory: run `Scripts/resource-check.sh` against the running app.

## Diagnosing reported bugs

Check the runtime surfaces before deep code exploration — they carry ground truth the code can't (history rows and preferences often settle a question in minutes):

- **The database**: `sqlite3 -readonly "~/Library/Application Support/Voxi/voxi.sqlite"` — history rows and their timestamps say what actually happened.
- **Preferences**: `defaults read com.colin.voxi` — bindings and refiner config.
- **The CLI harness**: `--transcribe/--dictate` reproduces the pipeline headlessly; a green harness run isolates the fault to the interactive layer (chords, mic, TCC).
- **The literal symptom**: ask what the user actually sees before ranking hypotheses — "times out" turned out to mean "text appears at the cursor".

## Review focus

- **Logic correctness** — walk edge cases, not the happy path.
- **Isolation correctness** — every new framework callback annotated per `steering/CONCURRENCY.md`.
- **Platform contracts** — window lifecycle, tap rules, TCC per `steering/MACOS_PLATFORM.md`.
- **Duplication** — does a pure helper or store method already exist?
- **Data integrity** — migrations append-only, conformances updated in the same change.
