# Releasing Voxi

Descriptive runbook for shipping a signed, notarised DMG to the marketing site. The invariants live in `CLAUDE.md` and `steering/MACOS_PLATFORM.md` (per-config identity split; never publish an unnotarised artifact); this doc is the procedure.

## Prerequisites (one-time, already done on Colin's Mac)

- "Developer ID Application" certificate in the login keychain (created via Xcode → Settings → Accounts → Manage Certificates).
- notarytool keychain profile `voxi-notary`, stored **in the login keychain file**: `xcrun notarytool store-credentials voxi-notary --apple-id … --team-id F7H963S3B4 --keychain ~/Library/Keychains/login.keychain-db` with an app-specific password (generate one at account.apple.com → Sign-In and Security → App-Specific Passwords; keep it in your password manager). The `--keychain` matters: from Xcode 26.6, `store-credentials` without it writes to the data-protection (iCloud-syncable) keychain, and that item disappeared mid-release right after `xcodebuild -exportArchive` on six consecutive attempts (2026-08-28) — `history` passed in preflight, `submit` then reported "No Keychain password item found". release.sh passes the same `--keychain` on every notarytool call, so a profile stored anywhere else is invisible to it by design.
- `gh` authenticated; the marketing site repo's Cloudflare secrets configured (see that repo's `docs/DEPLOYMENT.md`).
- Sparkle EdDSA key in the login Keychain ("Private key for signing Sparkle updates", created 2026-07-19). The first `sign_update` run from a freshly downloaded tools copy raises a Keychain access dialog — click Always Allow or the release stalls at stage 8.
- **The login keychain must be unlocked** when release.sh runs, and the profile must actually exist there (`xcrun notarytool history --keychain-profile voxi-notary --keychain ~/Library/Keychains/login.keychain-db` is the direct test; `--verbose` shows the keychain error code). A locked keychain (after sleep/lock) makes notarytool report "No Keychain password item found for profile: voxi-notary" — the profile isn't gone, it's just invisible; a non-interactive shell can't trigger the unlock prompt. Fix: `security unlock-keychain ~/Library/Keychains/login.keychain-db` in a terminal, then rerun (hit at 0.4.2, 2026-07-27).

## Procedure

1. **Bump versions** in `project.yml`: `CFBundleShortVersionString` (X.Y.Z) and `CFBundleVersion` (monotonic integer — bump on every release, including re-releases of the same marketing version). Run `xcodegen generate` and commit the regenerated `Resources/Info.plist` with it, or release.sh leaves the tree dirty.
2. **Build**: `./Scripts/release.sh X.Y.Z`. Stages: preflight (incl. `Scripts/privacy-preflight.sh` — the PRIVACY_AUDIT.md gate) → xcodegen → Release archive → export → signature checks → notarise + staple the .app → DMG (signed) → notarise + staple the DMG → Gatekeeper assessment → Sparkle appcast item (EdDSA-sign the DMG, insert into `appcast.xml`). Fails closed at every gate. `--skip-notarise` runs only the local stages (useful for shaking out build issues without notarisation round-trips).
3. **Manual verification** (required before publishing; hardened runtime and TCC cannot be verified headlessly):
   - Quarantine-simulate: `xattr -w com.apple.quarantine "0083;$(printf %x $(date +%s));Safari;" dist/Voxi-X.Y.Z.dmg`, open, drag to /Applications, launch. Expect the Gatekeeper "verified" flow, no malware warning.
   - Expect TCC re-prompts on the dev machine (Release presents a different identity than the Debug build — see `steering/MACOS_PLATFORM.md`).
   - End-to-end dictation into another app; a Parakeet transcription (model load under hardened runtime); CLI harness `--dictate` from the installed binary; login-item toggle.
   - Resource budget: dictate once, wait about five minutes, then run `./Scripts/resource-check.sh`. It must pass (idle CPU ≤0.5%, footprint ≤300 MB).
4. **Tag + publish** — the appcast commit must land on `main` (it is the update feed) and should be pushed with or before the tag:
   ```sh
   git add appcast.xml && git commit -m "appcast: vX.Y.Z" && git push
   git tag vX.Y.Z && git push origin vX.Y.Z
   gh release create vX.Y.Z dist/Voxi-X.Y.Z.dmg --repo trickycdm/voxi --title "Voxi X.Y.Z" --generate-notes
   URL=$(gh release view vX.Y.Z --repo trickycdm/voxi --json assets -q '.assets[0].url')
   gh workflow run publish-dmg.yml --repo trickycdm/voxi-marketing-site -F dmg_url="$URL" -F version=X.Y.Z
   ```
   This leaves a short gap in which the feed names a DMG that is not there yet. To avoid it (done for 0.8.0), upload the DMG as a draft first, push `main` and the tag together, then publish the draft:
   ```sh
   gh release create vX.Y.Z dist/Voxi-X.Y.Z.dmg --repo trickycdm/voxi --draft --target main --title "Voxi X.Y.Z" --notes-file <notes>
   git push --atomic origin main vX.Y.Z
   gh release edit vX.Y.Z --repo trickycdm/voxi --draft=false --latest
   ```
   The workflow uploads to R2 as the stable `Voxi.dmg` key plus `Voxi-X.Y.Z.dmg`.
5. **Post-publish gate**: download `https://voxi.colmack.com/download/Voxi.dmg` in a real browser, install, confirm Gatekeeper accepts.

## Rollback

Re-publish the previous versioned DMG to the stable key:
`gh workflow run publish-dmg.yml --repo trickycdm/voxi-marketing-site -F dmg_url=<previous release asset URL> -F version=<prev>` — the stable `Voxi.dmg` key is a moving pointer; versioned keys are immutable history.

## Notes

- The DMG is ~39 MB (21 MB before FluidAudio 0.18, which bundles text-to-speech code Voxi does not use); ASR models (~480 MB for Parakeet v3) download on first run to `~/Library/Application Support/Voxi/Models`.
- dSYMs for crash symbolication stay in `dist/Voxi.xcarchive` — keep the archive for released versions (copy aside before the next release wipes `dist/`). Running release.sh from a separate `git worktree` avoids that, and leaves a Debug build running from `build/` alone.
- **Auto-updates (Sparkle 2, added 2026-07-19):** installed apps poll `https://raw.githubusercontent.com/trickycdm/voxi/main/appcast.xml` (SUFeedURL) and download the GitHub release DMG named in the newest `<item>`. Sparkle compares `sparkle:version` against `CFBundleVersion` — hence the monotonic-bump rule in step 1; a release whose CFBundleVersion did not change is invisible to updaters (release.sh dies if the appcast already has that version). The EdDSA private key lives only in Colin's login Keychain ("Private key for signing Sparkle updates"); losing it means shipped apps reject future updates (re-keying requires a manual re-install), so back it up (`generate_keys -x <file>`) somewhere safe. The updater runs in Release builds only — Debug shares the bundle id and must not write Sparkle's scheduling defaults.
- **Post-publish updater gate**: with a previous release installed, open Hub window → rail footer under the version stamp → check for updates must offer the new version, install it, and relaunch.
