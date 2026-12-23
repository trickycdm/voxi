<p align="center">
  <img src="docs/assets/banner.svg" width="100%" alt="Voxi: local-first dictation for macOS">
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B-013E37?labelColor=06251F" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Apple_Silicon-native-013E37?labelColor=06251F" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/Swift-6_strict_concurrency-013E37?labelColor=06251F" alt="Swift 6">
  <img src="https://img.shields.io/badge/licence-MIT-FFEFB3?labelColor=06251F" alt="MIT licence">
</p>

Hold a key, say what you mean, let go. Your words appear at the cursor of whatever app you are in, punctuated and cleaned up, and no audio ever leaves your Mac.

## What you get

- **On-device transcription** on Apple Silicon: Parakeet (default, via FluidAudio) or WhisperKit. Models download on first use and run locally.
- **A refiner that cannot strand you.** The built-in cleanup is instant, works fully offline and is the default. You can opt in to a model for dictations of 6 to 60 words — Apple's on-device model (macOS 26+), a Qwen model (downloaded once, runs in-process), your own Ollama / LM Studio / llama.cpp endpoint, or the Anthropic API with your own key; if the model errors, is too slow (on-device) or drops or adds words, the built-in cleanup is used instead.
- **Three-tier insertion.** Accessibility API first, pasteboard if that fails, AppleScript as an opt-in last resort.
- **History with full-text search**, a personal dictionary for the words ASR keeps mangling, and a floating pill with a live waveform and the name of the mic that is actually listening.
- **Teach it a word in seconds.** Choose **Fix a Word…**, click what Voxi got wrong, type what it should be. It goes into your dictionary and the dictation is corrected too.
- **No accounts, no telemetry.**

## The look

The palette is racing green and cream, worn like a vintage enamel badge. The floating pill commits to the dark "Night Race" capsule on every desktop, so you always know it at a glance; the windows follow your system appearance with a light "Paddock" theme and a dark one built from the same tokens. The design rules live in [`steering/DESIGN_SYSTEM.md`](steering/DESIGN_SYSTEM.md).

<p align="center">
  <img src="docs/assets/icon.png" width="112" alt="Voxi app icon: cream waveform roundel on racing green">
</p>

## Everyday use

| Chord | What happens |
|---|---|
| **fn** (hold) | Push-to-talk. Speak, release, text lands at the cursor. **Esc** cancels. |
| **fn + Space** | Hands-free toggle for long dictation. |

All chords are configurable in Hub → Settings → Hotkeys. If fn triggers the system Globe action, set *System Settings → Keyboard → "Press 🌐 key to" → Do Nothing*; onboarding walks you through it.

The menu bar roundel has **Paste Last Dictation**, which puts your latest words at the cursor again, and **Fix a Word…**, which teaches Voxi a spelling from that dictation (every History entry offers it too). It also opens the **Hub**: history with full-text search, your dictionary, and settings for the mic, ASR engine and model downloads, refiner backends, and launch at login.

**Permissions.** Voxi needs Microphone (capture) and one broad permission for global hotkeys and text insertion: it has to notice the Fn key in any app and type at the cursor wherever it is. Onboarding requests both and re-checks them live.

- **macOS 27.3 and later:** *System Settings → Privacy & Security → System & App Protection Override*. Turn Voxi on (or add it with +) and choose **Override System Protections**. **Choose Apps** limits Voxi to those apps, and Fn may not work elsewhere.
- **Earlier versions:** *System Settings → Privacy & Security → Accessibility*. Turn Voxi on.

macOS describes this as broad access: it lets an app control your Mac and your other apps.

## Build and run

Requires Xcode 27.3+ (for the macOS 27.3 SDK), XcodeGen (`brew install xcodegen`), and macOS 14+ on Apple Silicon.

```sh
xcodegen generate
xcodebuild -project Voxi.xcodeproj -scheme Voxi -configuration Debug -derivedDataPath build -skipMacroValidation build
open build/Build/Products/Debug/Voxi.app
```

The `.xcodeproj` is generated and gitignored. Edit `project.yml`, then rerun `xcodegen generate`.

A note for contributors: the project signs with a real Apple Development identity (team set in `project.yml`) because macOS keys TCC grants off the signing identity; ad-hoc signing would make you re-grant permissions on every rebuild. If grants go stale anyway: `tccutil reset Accessibility com.colin.voxi`.

## Poke it from the terminal

The whole pipeline runs headlessly, with no mic or permissions needed. This is also the automated integration surface.

```sh
BIN=build/Build/Products/Debug/Voxi.app/Contents/MacOS/Voxi
$BIN --transcribe Tests/Fixtures/audio/dictation.wav    # raw ASR
$BIN --dictate    Tests/Fixtures/audio/correction.wav   # ASR + refinement
# engines: --engine parakeet|whisperkit [--model <id>]
```

## Tests

Tests use Swift Testing and run in-process against the app binary. Generate the spoken fixtures first:

```sh
./Scripts/make-test-audio.sh   # WAV fixtures via `say` (gitignored)
xcodebuild -project Voxi.xcodeproj -scheme Voxi -configuration Debug -derivedDataPath build -skipMacroValidation test
```

## How it is put together

```
Hotkeys → Capture → Transcription → Refinement → Insertion
Pill (status panel)   Hub (history / dictionary / settings)   Persistence (GRDB + FTS5)
```

One module per concern, joined by small protocols. A new speech engine or refiner backend is one file plus one registry line; if a change needs more than that, the seam is wrong. `docs/architecture.md` has the module map and decision log, and contributor conventions live in `CLAUDE.md` and `steering/`.

## Licence

MIT. See [LICENSE](LICENSE).

The Parakeet speech models are downloaded, not bundled, and are CC-BY-4.0: NVIDIA Parakeet TDT 0.6B v3 and moondream Parakeet Ultra, in Core ML conversions by FluidInference.
