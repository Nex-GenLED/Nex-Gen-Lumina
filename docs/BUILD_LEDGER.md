# BUILD LEDGER — shipped artifact identity

One row per build that leaves this machine. **Purpose: given a crash report, a
TestFlight build, or a Play release, recover exactly which commit shipped.**

**Why this file exists:** the iOS and Android build numbers **do not match**.
`codemagic.yaml` overwrites pubspec's build number with Codemagic's own
`PROJECT_BUILD_NUMBER` counter before building the IPA:

```yaml
BUILD_NUM=${PROJECT_BUILD_NUMBER:-$(date +%s)}
sed -i '' "s/^version: .*/version: ${VERSION_NAME}+${BUILD_NUM}/" pubspec.yaml
```

Only the version *name* (`2.5.10`) comes from pubspec on iOS. Android takes both
name and code from pubspec. So **the git SHA is the only identifier common to
both platforms** — it is the join key, and it is why this ledger is not
optional.

## STANDING BUILD CONVENTIONS — binding from +79 onward

Adopted 2026-08-17 out of the +78 build session. Each earned its place by
failing, or nearly failing, in a way the exit code did not report.

**1. Tag the bump commit itself. The ledger commit lands after, outside the tag.**
The tag then **is** the app-bytes SHA — an exact iOS↔Android join with no
exclusion diff to compute. (+77 tagged the docs commit following the bump, which
is why its row had to prove equivalence with
`git diff --stat <bump> build-77 -- . ':(exclude)docs'`. +78 tagged `dc7fa54`
directly; nothing to prove.)

**2. Verify release signing by IDENTITY — read the signer CN out of the
artifact. Never by build exit code.** With `key.properties` or the keystore
absent, Gradle **silently falls back to debug signing and reports success**; Play
rejects it at upload, long after the build looked fine. (From 2026-09-20 the
signing-input guard in convention 3 refuses a release build whose inputs are
absent, so that particular path is closed. This check stays mandatory regardless:
the guard verifies the *inputs*; only this verifies the *artifact*.) Check:

```
jarsigner -verify -verbose:summary -certs <aab> | grep -iE "^\s*X.509|CN="
```

Expect `CN=Tyler Honeycutt, OU=Nex-Gen LED LLC`. A `PKIX path building failed`
warning alongside `jar verified` is **expected** for a self-signed release key
and is not a signing failure.

**3. A fresh build worktree needs three ignored inputs, and they come from the
MAIN repo — never from a prior build worktree. ENFORCED BY THE BUILD, not by
memory (from 2026-09-20).** They are gitignored (`.gitignore:105` and
neighbours), so a new worktree has none of them:

```
android/key.properties                          112 B
android/app/nex-gen-lumina.keystore            2776 B   (whatever `storeFile` in key.properties names)
android/app/google-services.json                712 B
```

Install them with **`bash scripts/signing_inputs.sh install`** — it copies from
the main repo, refuses any path that is not git-ignored, and verifies the result.
That is the only sanctioned way to put them into a build worktree. The worktree
`git status` must stay **empty**.

*Why this matters.* The main repo's copies are the single source of truth for who
signs a Lumina release and which Firebase project it talks to. A copy taken from
another worktree is a copy of a copy: if one is ever stale, truncated, swapped
during a key rotation, or tampered with, hand-to-hand copying carries it forward
build after build and nothing notices — the build still succeeds, and the signer
CN (convention 2) still reads correctly for any key issued under the same name.
**So a release built from inputs that were not verified against the canonical set
*before* the build is untrusted — even if they turn out to match afterwards.**
"Checked after the fact and they happened to match" is luck recorded as a result,
not a control: the artifact already exists by then, its versionCode is already
consumed, and the check only ever happens if the session remembers it.

*Why it is enforced rather than remembered.* As a rule to remember, this
convention failed in **three of the last five Android builds — +97, +101, +102**
(+99 and +100 complied). +97's deviation is recorded in its row below; +101's and
+102's in their release reports (`release-101-report-2026-09-19.md` §7,
`release-102-report-2026-09-20.md` §8). Each time the inputs were taken from the
nearest build worktree and compared with the main repo only afterwards. They
matched each time. Nothing bad shipped; the safeguard simply was not there.

*The enforcement* is **`android/signing-inputs-guard.gradle`**, applied from
`android/app/build.gradle`. Once the task graph is known and **before any task
runs**, every build whose graph contains a release task of `:app` compares the
three inputs **byte for byte** with the main repo's copies and refuses to build —
`SIGNING-INPUT GUARD: RELEASE BUILD REFUSED - NOTHING WAS BUILT` — if any is
missing or differs. It is in Gradle because that is the only place every release
build passes through: releases are cut with `flutter build appbundle` directly,
not through `build.sh`, so a check that lived only in `build.sh` would not have
fired for any of the three deviations. (`build.sh` runs the same comparison as an
early pre-flight; the guard is the enforcement.) Specifically:

- **Bytes, not sizes.** The old wording asked for a size diff. A keystore with one
  flipped bit is the same 2776 B; the guard catches it, a size diff does not.
- **"Main repo"** = the main working tree of this git repository, the first entry
  of `git worktree list`. Nothing is hardcoded. In the main repo itself the inputs
  *are* the canonical set, so only their presence is checked.
- **There is no skip flag, deliberately.** `LUMINA_SIGNING_CANONICAL_DIR` (for a
  separate clone, which cannot discover the main repo) names *where to compare
  against*; it does not switch the comparison off.
- **Absent inputs are refused too.** This closes the hazard convention 2
  describes: a release build with no `key.properties` used to succeed.
- When `CM_KEYSTORE_PATH` is set (CI signing from the secret store),
  `key.properties` and the keystore are out of scope; `google-services.json` is
  still checked.
- Debug and profile builds are not affected.

What the guard does **not** do: it proves the bytes used are the canonical bytes;
it cannot know *where a matching copy came from*. That is the right control —
provenance stops mattering once identity is established before the build — but it
means convention 2 (read the signer out of the artifact) is still required:
the guard checks the inputs, convention 2 checks the output.

A ledger row records the guard's result as `Signing inputs: GUARD OK` (the three
`IDENTICAL to the main repo` lines appear in the build log). A row that has to
say "deviation" should no longer be possible.

**4. The rule under all three:** *delivery is not content.* A successful deploy
proves delivery, never content; a successful build proves neither. Verify the
thing itself — the compiled artifact, the signer, the manifest, the device's
`/json/state` — not the exit code of the step that was supposed to produce it.

**5. Before any `build-*` tag, run analyze + test under Codemagic's Flutter version
with `TZ=UTC0`. Green on this PC's SDK proves nothing about the gate.** Adopted
2026-09-30 out of build-110: every gate here was green on Flutter 3.41.2 in
Central time, and Codemagic (stable = 3.47.5, a UTC Mac) failed the tag on three
tests that never ran under either condition — a sunset assertion written against
the local clock face, and a `ListTile` inside a coloured card that 3.47's debug
assertion rejects. Nothing reached TestFlight; build-111 carried the fixes.

Codemagic's SDK is kept as a standalone SDK at
`%USERPROFILE%\.lumina\sdk\flutter` (outside the repo and outside the everyday
`C:\develop\flutter`; refresh it when the pin in `codemagic.yaml` moves).

**Codemagic's SDK as of 2026-11-11: Flutter 3.47.9 (Dart 3.13.7), PINNED.**
`codemagic.yaml` names the version (`flutter: 3.47.9`) instead of `flutter: stable`,
so a new stable release no longer changes the gate without a commit here. It was
pinned on 2026-11-11, after tag `build-124` failed the gate on Flutter 3.50.0 (the
+124 entry under Operational flags). 3.47.9 was stable from 2026-10-29 to
2026-11-11; before it, 3.47.5.
- **Moving the pin.** Move it only after gating on the new SDK: run this
  convention's gates (analyze, the `TZ=UTC0` suite and the golden) under the new
  version on the exact commit that will be tagged, all clean. Then change
  `flutter:` and the comment above it in `codemagic.yaml`, and this paragraph, in
  one commit. Known blocker for 3.50.0 (Dart 3.14.0): 22 text-scale tests fail
  because the bundled-font load in `loadAppFontsForTest`
  (`test/helpers/text_scale_harness.dart`) leaves a fonts-change relayout frame
  pending at teardown; that helper needs its own fix first.
- **The standalone copy** at `%USERPROFILE%\.lumina\sdk\flutter` still reads
  3.47.5 and is due a refresh.
- **The +123 candidate** (`feat/123-candidate`) was gated on 3.47.9 from a scratch
  install. Analyze 0 / 12 / 362 was line-for-line identical to 3.47.5's; the suite
  and the golden matched 3.41.2; the `pub get` rewrites were identical to 3.47.5's.
  Details are in `docs/release/build_123_candidate.md` §2.

An SDK unpacked under a long path (about 100 characters) needs the archive
extracted through the `\\?\` prefix, and three things after that:
- empty `.dartignore` markers in the SDK's `dev/`, `examples/` and `packages/`,
  because `flutter analyze` walks the whole SDK repo;
- the first-run `pub cache preload` done in batches, because one command line
  overflows Windows' limit;
- the SDK's `.pub-preload-cache` then removed, as the tool does itself.

The standalone path is short and needs none of this.

From the release worktree, on the exact commit that will be tagged:

```
FL="$USERPROFILE/.lumina/sdk/flutter/bin/flutter.bat"
$FL --version                                   # must match the pin in codemagic.yaml
$FL pub get                                     # resolves from the COMMITTED lock
$FL analyze --no-fatal-warnings --no-fatal-infos   # the yaml's exact flags: errors fail
TZ=UTC0 $FL test                                # 0 failures
git checkout -- pubspec.lock analysis_options.yaml   # toolchain rewrites; never commit
```

Read it right: `TZ=UTC0` gives Windows Dart a zero base offset but keeps the
system daylight rule, so winter-dated code runs at UTC and summer-dated code at
+60 min — enough to expose a clock-face assumption, not a perfect UTC clone. The
Codemagic SDK's `pub get` (3.47.5 and 3.47.9 alike) rewrites `pubspec.lock` (SDK-pinned transitive bumps) and
migrates `analysis_options.yaml` (platform/build excludes); Codemagic makes the
same rewrites on its clone, so gate against them and then restore both. After the
tag, poll the GitHub check-run on the tag SHA until `completed` and read its step
list; a red "Test and analyze" step means the tag shipped nothing, and the fix
goes on a NEW bump + tag (never rewrite a public tag).

**6. Before the bump, the guides are verified against the facts file.** Adopted
2026-10-09 out of the documentation overhaul (`docs/overhaul-2026-10/`): every guide
had drifted two or more builds behind, three documents told dealers to flash
controllers, and voice assistants that never worked were advertised. From now on:

```
node scripts/docs_guard.mjs              # 0 failures required; under a second; no Flutter needed
node scripts/docs_guard.mjs --links-all  # optional: every markdown link under docs/
```

- Re-stamp every `docs/FACTS.md` row the build changes (statement, status, build,
  verified date) in the same commit as the bump, and add the build's entry to
  `docs/guides/internal/31-release-notes.md` with the tester text from its ledger row.
- The ledger row records the guard's summary line.
- Nothing unshipped is described as available in any guide; the guard refuses it.
- `codemagic.yaml` is not changed for this (owner decision 2026-10-09); the guard is
  run by hand on this PC, like the gates in convention 5.

## Operational flags

### ANDROID +136 — AAB built 2026-12-08 from `c43c5b8` (= tag `build-136`) — built and verified, NOT uploaded to Play

| item | value |
|---|---|
| Source | Tag `build-136` = `c43c5b8` (tag object `56e9fbd`), the bump commit `chore(version): 2.5.10+136` (convention 1), so this bundle carries the same app code as iOS +136 below. Built in the worktree `lumina-b136-android`, created 2026-12-08 21:48:53Z with `git worktree add --detach` at `c43c5b8`; its `git status --short --ignored` was empty before the signing inputs went in. A first attempt that day (21:47Z to 21:53Z) stopped before building: its brief named the `lumina-b134` worktree as the source of the signing inputs, that worktree no longer had them, and nothing was copied from anywhere else. Build report: `Documents\Lumina Audits\2026-12-08\android_136_aab_report.md`. |
| Build | Local Flutter 3.41.2 / Dart 3.11.0 (the store recipe), `TZ=UTC0`, after `flutter clean` + `flutter pub get` (`git status --short` empty after `pub get`): `flutter build appbundle --release --obfuscate --split-debug-info=build/debug-info/android`, with `JAVA_HOME` set to the Adoptium JDK 17.0.17 for that command only (the Gradle client and daemon both ran on it). No dart-define, no Gradle bypass flag. Built 2026-12-08 22:39:36Z to 22:50:01Z (16:39 to 16:50 CST); Gradle `bundleRelease` 610.9 s; flutter exit 0. `git status --short` empty after the build. |
| Android artifact | `Documents\Lumina Android Releases\nex-gen-beyond-2.5.10-136.aab` (the owner's Documents folder; earlier bundles there are named `lumina-2.5.10-<n>.aab`), **66,643,757 bytes**, sha256 `f90c5581966274148ce86270e12662500649ba5421a1071a4fb3e8cb3a37e296`; copied 2026-12-08 22:51:09Z with `cp -n -p`, and the copy's sha256 equals the worktree original's. Merged release manifest: package `com.nexgenled.lumina`, **versionCode 136** / versionName 2.5.10, `android:label="Beyond"`. Base module present (manifest and 5 dex files); native libraries for arm64-v8a, armeabi-v7a and x86_64. 4,144,759 bytes smaller than +134 (70,788,516 bytes): build 136 removed a 4,600,614-byte image asset (deleted on both the compliance branch, `f15b7c5`, and the rename branch, `5ddb294`). |
| Signer | `keytool -printcert -jarfile` with the JDK 17 keytool: one signer certificate, SHA-256 `96:6A:…:6D:DF`, identical to the held +134 bundle's, read the same way the same day: the same upload key as +128, +133 and +134. The build report does not reproduce the certificate's owner line. |
| Signing inputs | Installed from the main checkout with `bash scripts/signing_inputs.sh install` at 22:36:32Z: `IDENTICAL to the main repo` for `android/key.properties` (112 B), `android/app/nex-gen-lumina.keystore` (2776 B) and `android/app/google-services.json` (712 B), then `OK: installed from the main repo and verified.` Yes/no checks before the build: `google-services.json` names the production project, yes; `key.properties` has non-empty `storeFile`, `storePassword`, `keyAlias` and `keyPassword`, and the store file exists, yes. The guard's own `SIGNING-INPUT GUARD: OK` line is not in the log (Flutter's non-verbose output hides Gradle lifecycle lines, as with +133); the build was not refused. Neither `key.properties` password value appears in the build log (0 / 0). The three copies were **left in the worktree**: `scripts/signing_inputs.sh` has only `verify` and `install` (#201), and the +133 and +134 sessions deleted theirs by literal path. Deleting them is the owner's call. |
| Android shell vs 133 | `git diff --stat build-133 build-136 -- android`: 15 files, all from the rename. The launcher icon: the five legacy mipmaps replaced, and an adaptive icon added (`mipmap-anydpi-v26/ic_launcher.xml`, five density foregrounds, `ic_launcher_background` `#0A0F20` in `values/colors.xml`; no round icon). The label: `AndroidManifest.xml` `android:label` and `strings.xml` `app_name`, both "Beyond". A comment in `res/xml/actions.xml`. No Gradle file changed: `android/gradle`, `settings.gradle`, both `build.gradle` files and `gradle.properties` are identical to build-133. |
| Symbols | Dart obfuscation symbols are only in the build worktree, `C:\Flutter Projects\lumina-b136-android\build\debug-info\android\`: `app.android-arm.symbols` 7,091,208 B, `app.android-arm64.symbols` 8,158,568 B, `app.android-x64.symbols` 8,151,624 B. **Not copied to Documents** (the brief did not ask for it); earlier builds staged them as `symbols-2.5.10-<n>\`. Keep them: they are needed to read Play crash reports from this build. Native debug symbols are embedded in the bundle (`BUNDLE-METADATA/com.android.tools.build.debugsymbols/`, three ABIs). |
| Store listing | `Documents\Lumina Android Releases\play-store-icon-512.png`, exported for the Play listing: 512 × 512, 8-bit RGBA, 339,623 bytes, sha256 `ec70c5ed9d821ed883788adc2c7d88eb22f20450f807fc643ed8cb0e77933a0a`, a Lanczos resize of `assets/launcher_icon/icon_1024.png` at the tag. Fully opaque; the artwork draws its own rounded frame, so Play's mask will show a rounded tile inside its own rounded shape. Not uploaded. No 1024 × 500 feature graphic was found or made (build report, step 9 and C7). Owner's next steps (build report): set the listing app name to "Nex-Gen Beyond", and decide whether to upload this icon or a frameless version. |
| Records | The build report (Source, above). The build log was written to a session scratch folder that may be wiped. |
| Upload | **NOT uploaded to Google Play**; Google Play was not contacted (2026-12-08). The last Android upload on record is +128 on 2026-11-16 (ANDROID +128 below). +133 (ANDROID +133 below) and +134 were built and not uploaded. +134 has no row in this ledger: its bundle is `Documents\Lumina Android Releases\lumina-2.5.10-134.aab`, 70,788,516 bytes, sha256 `963610cd59b85138f723e53447a4b1fd895a18e7c18d004dac75947aedee938a`, built with the same command on Flutter 3.41.2 / Dart 3.11.0, signed with the same certificate (`ANDROID_134_ledger_row.txt` in the same folder). Before uploading, confirm in Play Console that no earlier upload used versionCode 136 or higher. |
| Marker | Not recorded: the build report does not mention `.android-versioncode-state`; the bundle was built with `flutter build appbundle` directly. |
| **Next Android bundle** | **versionCode must be 137 or higher.** 136 is consumed by this build whether or not it is uploaded. |
| Rollback | Nothing to roll back: not uploaded. |

### +136 — build-136 tagged 2026-12-08 05:33:32Z (2026-12-07 23:33:32 CST) (Codemagic build number: not recorded) — the app renamed on screen to Nex-Gen Beyond ("Beyond" under the icon) with new icon and button artwork, store-compliance hygiene, corrected Local Schools colours and two Christmas colourways, installer add-by-IP for existing customers and whole-house power and brightness, short dismissible status messages and larger channel power controls; carries 135 — TestFlight number and distribution not recorded

| item | value |
|---|---|
| Tag | `build-136` = `c43c5b8` (annotated and unsigned, made the same way as `build-135`; tag object `56e9fbd`; on the bump commit `chore(version): 2.5.10+136`; convention 1), pushed 2026-12-08; origin's peeled ref is `c43c5b8ef68196147fdd90be7e823bb7fab0224d`. Branch `release/build-136`, cut from `build-135` (`6d49464`), pushed as a new branch (`origin/release/build-136` = `c43c5b8`). main untouched (origin `699a498`). The version commit was made three times before any push (`61b967bf`, then `652f2906`, then `c43c5b8`), so that later fixes sat below it; neither earlier commit was pushed. Integration report: `Documents\Lumina Audits\2026-12-07\build_136_integration_report.md` (cited below by section). |
| Base | `6d49464` (= `build-135`). First-parent `6d49464..c43c5b8` (10): six merges, in this order: `491c78d` `fix/school-card-colors` @ `9ef21c7`; `0a5529a` `fix/store-compliance-hygiene` @ `f15b7c5`; `8c0044b` `feat/christmas-colorways` @ `311ebd5`; `a2d9ba5` `fix/installer-ip-and-house-power` @ `9f7f80f`; `1a20283` `fix/ux-popups-and-channel-toggles` @ `4b90df4`; `4d5dfec` `feat/rename-nex-gen-beyond` @ `5ddb294` (merged last on purpose). Then `cd6c126` fix(installer); `e90b0bf` test only (two allowlist entries of the rename's guard test that the compliance copy fix made stale); `02928d8` test only (the sign-out notice test corrected); `c43c5b8` bump (`pubspec.yaml` and `lib/app_version.dart`). `fix/sync-mirror-message-and-team-removal` (`814bd5e`) was not merged. Outside `docs/`: 193 files, +16,025 / −1,198 against build-135 (`lib/` 104 files, +4,718 / −1,075; `test/` 34 files, +11,168 / −74; `ios/` 22 files, `android/` 15, `functions/` 8, `assets/` 5, `web/` 2, `alexa-skill/` 1, `google-home/` 1, and `pubspec.yaml`). `docs/`: one line of an archived guide. Conflicts (merge 5 in `lib/main.dart`; merge 6 against the compliance branch's stopgap icons and nav button) were resolved by keeping both sides or taking the rename's files; none needed a decision about behaviour (integration report §2). |
| Contents | **build 136 = build 135 + the Nex-Gen Beyond rename + store-compliance hygiene + school-card colours + two Christmas colourways + installer add-by-IP and whole-house power + one messenger for status messages and larger channel power controls.** Rename (`4d5dfec`): the display name becomes Nex-Gen Beyond ("Beyond" under the icon on Android and iOS, "Beyond AI" for the assistant), names live in `lib/branding.dart`, and the launcher icons and the in-app button use the Nex-Gen Beyond artwork; identifiers are unchanged. Store hygiene (`0a5529a`): Movies folders and palettes get generic names, golf event-mark keywords and a third-party character search alias are removed, controller copy names the controller's own setup Wi-Fi network, and a third-party names guard test is added. School cards (`491c78d`): Local Schools gains 2-colour and 3-colour cards for two schools, with colour values tuned for the lit result. Christmas (`8c0044b`): Red, Green & Yellow and Red, Green & Blue, tuned for the lit result. Installer and house (`a2d9ba5`): installers can add a controller by IP for an existing customer; New Install stops instead of overwriting an already-installed customer; the installer session warns before signing out for inactivity; the power circle, brightness slider and voice power and brightness reach every controller in the house (`kWholeHouseFanOut` and `kHouseKeepsInstallTimeExclusions` both `true`). Messages and channels (`1a20283`): every status message goes through one messenger (info 2 s; errors and warnings 4 s with Dismiss; one at a time; tap or swipe dismisses; lifted above the dock), and per-channel power is a large chip on Home and a Channels sheet on the pattern screens. `cd6c126`: the installer's inactivity sign-out notice keeps its text and is now an error message (4 s, Dismiss) instead of a plain 10-second message, which the messenger would cut to 2 s. Carries 135 and 134. No candidate note was written for this build. |
| Version | `2.5.10+136`: `pubspec.yaml` `version:` and `lib/app_version.dart` `kAppVersion`, bumped together as every earlier version commit did, although the release brief named only `pubspec.yaml` (P3-60; integration report §6). The build-135 tag message (2026-12-02) names the App Store submission under review as TestFlight 363 (2.5.10 build 128); the build-136 tag message does not mention the submission. |
| Not changed | `git diff --stat build-135 build-136 -- codemagic.yaml firestore.rules firestore.indexes.json ios/Runner.xcodeproj ios/Podfile` is EMPTY: the iOS release build keeps Flutter 3.47.9, Xcode 26.6 and CocoaPods 1.16.2. No Android Gradle file changed (ANDROID +136, Android shell vs 133). Changed by the rename (`7b834fb`), source only: `functions/index.js` and seven files under `functions/src` (one new, `functions/src/branding.ts`), `alexa-skill/lambda/handlers/discovery.js` and `google-home/functions/index.js`; no deploy (Functions, below). |
| Static checks | `git diff --check build-135..c43c5b8` clean; no conflict markers; every pubspec asset and font path and every literal `assets/…` path in `lib/` exists; no secret-type file in the diff; the Android adaptive icon resolves; the 15 iOS AppIcon PNGs are RGB with no alpha and all listed in `Contents.json`. The icon generator was not run (integration report §5). |
| Gates on `c43c5b8` | `TZ=UTC0`, after `flutter clean`, one SDK at a time. Flutter 3.47.9 (the Codemagic pin, `~/.lumina/sdk/flutter-3.47.9`), 2026-12-08 00:08Z to 00:25Z: `dart analyze` **0 errors / 12 warnings / 339 infos**, the per-issue list (severity, file, code, message) identical to build-135's on the same SDK (0 new, 0 gone); suite **7,238 pass / 39 skip / 0 fail**, no load failures; the six branches' targeted suites 967 pass / 0 fail. Its `pub get` rewrites of `analysis_options.yaml` and `pubspec.lock` (#125) were reverted. An earlier targeted run on the head before `02928d8` (00:01Z to 00:06Z) had 966 pass / 1 fail: the sign-out notice test, corrected in `02928d8`. Flutter 3.41.2 (`C:/develop/flutter`), 05:09Z to 05:28Z: `pub get` rewrote nothing; `dart analyze` **0 errors / 12 warnings / 334 infos**, 0 new and 0 gone against build-135 on 3.41.2 (0 / 12 / 334); suite **7,238 pass / 39 skip / 0 fail**, no load failures. Golden and `docs_guard`: not in the integration report. Logs: `Documents\Lumina Audits\2026-12-07\gate_logs\b136_*`. |
| Debug APK | Flutter 3.47.9 with JDK 17, `flutter build apk --debug`: **FAILED**, "Your project's Gradle version (8.12.0) is lower than Flutter's minimum supported version of 8.14.0" (#125, pre-existing; build-135 fails the same way). For information only, the same command with `--android-skip-build-dependency-validation` built (versionCode 136, label "Beyond"); not installed, and no release artifact uses that flag. Flutter 3.41.2 with JDK 17, `flutter build apk --debug` with no bypass flag: **built**, 05:28:17Z to 05:32:03Z (Gradle `assembleDebug` 212.8 s); `aapt2`: package `com.nexgenled.lumina`, versionCode 136, versionName 2.5.10, targetSdk 36, label "Beyond", 182,550,267 bytes; not installed. |
| Functions | No deploy. `npm ci` OK (`package-lock.json` unchanged); `tsc --noEmit` 0 errors; `node --check` OK on `functions/index.js`, `alexa-skill/lambda/handlers/discovery.js` and `google-home/functions/index.js`. Plain `npm test` fails 23 of 28 suites ("Cannot find module '../../lib/…'"), the same at build-135 (P3-53); `test:unit` (`tsc && jest`) passes **28 of 28 suites, 623 of 623 tests**. `functions/lib` was restored afterwards. Emulator tests not run. |
| Disk | The first gate window stopped at 2026-12-08 00:37Z (2026-12-07 18:37 CST) when free disk fell to 9.48 GB during the informational 3.47.9 APK build; the 3.41.2 gates, the push and the tag ran in a second window, 05:05Z to 05:34Z, with at least 26.75 GB free throughout. Nothing was deleted for space. |
| Codemagic | Not contacted or watched; the tag starts the iOS Release workflow by itself. Check-run not read. |
| iOS build number | Not recorded. |
| Distribution | Not recorded. |
| Bench | The school-cards branch note (2026-12-04) asked for a bench check of the colour values before this merge; the branch was merged as instructed, and that check was still open as far as the integration session knew (integration report §10). |
| Android | Built from this tag on 2026-12-08, versionCode 136, not uploaded to Play: see ANDROID +136 above. |
| Docs guard | `docs_guard` on this docs commit: `docs_guard: 44 files checked, 143 facts, 3 failure(s), 0 warning(s)`. All 3 are already present at the tag (`c43c5b8`): the bold label **ENTER LUMINA** in `docs/guides/customer/00-getting-started.md:23` and its two Drive exports, because the rename made the sign-in button `'ENTER ${kProductShortName.toUpperCase()}'`. Not fixed in this commit. |
| Rollback | If withdrawn: expire the build in App Store Connect. No withdrawal text was written: there is no candidate note for builds 134 to 136. |

### +135 — build-135 tagged 2026-12-03 01:16:41Z (2026-12-02 19:16:41 CST) (Codemagic build number: not recorded) — the iOS release build pinned to Xcode 26.6 and CocoaPods 1.16.2 after build 134's Xcode 27.2 build was killed at launch on iOS 27; carries 134 (ten Christmas colour palettes, a Local Schools folder in Game Day) — TestFlight number and distribution not recorded

| item | value |
|---|---|
| Tag | `build-135` = `6d49464` (annotated, unsigned, tag object `503b04c`, on the bump commit `chore(version): 2.5.10+135`; convention 1). Branch `feat/135-candidate` (also on origin), at `6d49464`. The tag message: "pins the iOS release build to Xcode 26.6 and CocoaPods 1.16.2, the toolchain that built build 133, after build 134's Xcode 27.2 build failed to launch on iOS 27." |
| Base | `7661595` (= `build-134`). First-parent `7661595..6d49464` (3): `4c653e7` ci(ios), `codemagic.yaml`, iOS Release workflow environment only, `xcode: latest` → `26.6` and `cocoapods: default` → `1.16.2`; `3708cf2` test(ci), `test/config/codemagic_ios_release_toolchain_test.dart` (three tests); `6d49464` bump (`pubspec.yaml` and `lib/app_version.dart`). 4 files, +96 / −4 against build-134; nothing under `docs/`. |
| Contents | **build 135 = build 134 + the iOS toolchain pin. No app code change** (`lib/` changes only `app_version.dart`). Why (`4c653e7`): build 134 (TestFlight 372) was built with Xcode 27.2 because of `xcode: latest`; the Runner does not adopt the UIScene lifecycle, so UIKit kills that build at launch on iOS 27 (#200). Xcode 26.6 and CocoaPods 1.16.2 are the toolchain Codemagic #369 used for build 133. The new test reads `codemagic.yaml` as text and fails unless the iOS Release workflow gives `xcode` 26.6 and `cocoapods` 1.16.2, once each, and neither is `latest`, `edge` or `default`; its message says not to move to Xcode 27 until the Runner adopts UIScene. Migrating the Runner to UIScene is separate, later work. |
| Build 134 (no row of its own) | Tag `build-134` = `7661595` (annotated, tag object `d4f0757`), tagged 2026-12-01 06:26:10Z (00:26:10 CST). First-parent `44c7c55..7661595` (3): `4901601` docs only (build 133's records); `b64d60a` merge of the Christmas palettes and Local Schools cards (`6edd041`); `7661595` bump. Its tag message: ten new Christmas colour palettes and a Local Schools folder in Game Day with cards for two schools; carries 133 and 131. TestFlight 372, built with Xcode 27.2; UIKit kills it at launch on iOS 27 (`4c653e7`). Android: a bundle was built and not uploaded (ANDROID +136, Upload). No candidate note was written for it. |
| Version | `2.5.10+135`. The tag message names the App Store submission under review as TestFlight 363 (2.5.10 build 128). |
| Not changed | `git diff --stat build-134 build-135 -- functions firestore.rules firestore.indexes.json ios android` is EMPTY; `codemagic.yaml` changes only the two pin lines. |
| Gates on `6d49464` | Not recorded for the tag: no ledger row or candidate note was written for 135 at the time. Measured later as build 136's baseline (integration report §7 and §12), `dart analyze` on `6d49464`: Flutter 3.47.9 **0 errors / 12 warnings / 339 infos**; Flutter 3.41.2 **0 / 12 / 334**. The suite was not run on it then. |
| Codemagic | Not recorded. Check-run not read. |
| iOS build number | Not recorded. |
| Distribution | Not recorded. |
| Functions | No deploy recorded; no functions, rules or indexes change (Not changed, above). |
| Android | No bundle recorded from this tag. |
| Docs guard | Not recorded: no docs commit was made for 135. |
| Rollback | If withdrawn: expire the build in App Store Connect. No withdrawal text was written: there is no candidate note for builds 134 to 136. |

### ANDROID +133 — AAB built 2026-11-28 from `44c7c55` (= tag `build-133`) — built and verified, NOT uploaded to Play

| item | value |
|---|---|
| Source | Tag `build-133` = `44c7c55` (tag object `7d4acd2`), the bump commit `chore(version): 2.5.10+133` (convention 1), so this bundle carries the same app code as iOS +133 below. Built in the worktree `lumina-b133`, detached at `44c7c55`. |
| Build | Local Flutter 3.41.2 / Dart 3.11.0 (the store recipe): `flutter build appbundle --release --obfuscate --split-debug-info=build/debug-info/android`. Built 2026-11-28 04:34:31Z to 04:46:36Z (2026-11-27 22:34 to 22:46 CST); Gradle `bundleRelease` 688.9 s; flutter exit 0. |
| Android artifact | `Documents\Lumina Android Releases\lumina-2.5.10-133.aab` (the owner's Documents folder), **70,787,506 bytes**, sha256 `a2d417179d9a67ac56b857592ca0c535f404258d68aa56a36f961925777611ce` (`lumina-2.5.10-133.aab.sha256` alongside; re-hashed 2026-11-30 after the copy out of the build worktree, matches, and the copy is byte-identical to the worktree original). **versionCode 133** / versionName 2.5.10; package `com.nexgenled.lumina`; minSdk 24 / targetSdk 36 / compileSdk 36. |
| Signer | `jarsigner`: jar verified. `CN=Tyler Honeycutt, OU=Nex-Gen LED LLC, O=Nex-Gen LED LLC, L=Blue Springs, ST=MO, C=US`; certificate SHA-1 `8E:4A:35:82:8B:32:BA:52:B9:93:25:25:B8:5E:B4:D4:FD:0A:57:DA`, SHA-256 `96:6A:36:4E:24:DB:4D:36:6F:6C:EF:F6:EA:26:80:34:16:9D:82:64:76:A8:2F:F1:71:A7:68:B9:A1:C8:6D:DF`, the same certificate as `lumina-2.5.10-128.aab` (SHA-256 identical). |
| Manifest vs 128 | `git diff --stat build-128 build-133 -- android ios functions firestore.rules firestore.indexes.json codemagic.yaml` is EMPTY: no Android or iOS shell change since +128. |
| Symbols | `Documents\Lumina Android Releases\symbols-2.5.10-133\app.android-{arm,arm64,x64}.symbols` (7,061,256 / 8,101,720 / 8,110,376 bytes; three files). Keep them: they are needed to read Play crash reports from this build. The build produced no `mapping.txt` and no native-debug-symbols zip. |
| Records | In the same folder: `android133_build.txt` (build log), `verify_133.txt` (bundletool, jarsigner and keytool verification log) and `ANDROID_133_ledger_row.txt` (the note this row is written from). |
| Upload | **NOT uploaded to Google Play** (owner, 2026-11-30). Status: built and verified, not uploaded to Play. The last Android upload is +128 on 2026-11-16 (ANDROID +128 below); no Android bundle is recorded for 129 to 131, and there is no build 132. |
| Marker | `.android-versioncode-state` (main checkout, git-ignored) not changed for this bundle; it reads 128, the value set at ANDROID +128. |
| **Next Android bundle** | **versionCode must be 134 or higher.** 133 is consumed by this build whether or not it is uploaded. |
| Rollback | Nothing to roll back: not uploaded. |

### +133 — build-133 tagged 2026-11-28 03:43:59Z (2026-11-27 21:43:59 CST) (Codemagic build number: 369) — a saved design keeps and applies each channel's own look and Home shows "Saving…", the power button relights every channel after a timed OFF, expired lease rows are never re-sent, the lease expiry sweep runs when the controller becomes ready; carries 131 — the customers' TestFlight group received it automatically

| item | value |
|---|---|
| Tag | `build-133` = `44c7c55` (annotated, tag object `7d4acd2`, on the bump commit `chore(version): 2.5.10+133`; convention 1). Branch `feat/133-candidate`, cut from `feat/131-candidate` at `7877cc7`. main untouched (`699a498`). |
| Base | `3191e4b` (= `build-131`). First-parent `3191e4b..44c7c55` (6): `aa47f8e` `7877cc7` docs only (build 131's ledger row, TestFlight number and release-notes entry; the App Store submission and T-E6 lines); `4f13081` merge `feat/132-saved-designs` @ `0d58634`; `ac0fa3a` merge `feat/133-schedule-reliability` @ `b000d31`; `cc22a50` docs only (candidate note, FACTS T-B3, #197 and #198); `44c7c55` bump (`pubspec.yaml` and `lib/app_version.dart`). Outside `docs/`: 39 files, +5,729 / −145 against build-131 (`lib/` 20 files, +1,122 / −143: the 19 files of the two merges and `app_version.dart`; `test/` 18 files, +4,606 / −1; the `pubspec.yaml` version line). |
| No build 132 | The version goes from +131 to +133. The bump commit's message: "Build 132 was folded into this candidate, so there is no +132 build." No `build-132` tag exists. |
| Contents | **build 133 = build 131 + saved designs per channel (the 132 work) + three schedule-reliability fixes.** Saved designs (`4f13081`): Save As Custom Pattern and the Now Playing save read the controller once at the tap and store each playing channel's own look; My Designs' Apply and a favourite tapped on Home send each stored channel its own look (direction is not restored); Home shows "Saving…" while the save reads the lights, and a failed read saves nothing and says so; the Pattern Editor's SAVE updates the saved design it was opened from; Home's Color Sequence says only the first three colours light; the Favorites picker says why it refuses a painted design. Schedule reliability (`ac0fa3a`): power-on relights all channels after a timed OFF (`46aca0a`: when the last poll, at most 30 seconds old, shows every channel off, the power circle's ON names every channel); expired lease rows are never re-sent (`3ba6623`); the lease expiry sweep runs when the controller becomes reachable (`e3e08ec`: after 2 seconds ready, at most once every 30 seconds), and the lease manager and the schedule sync share one timer-table lock. Files #191 to #198. Carries 131. Notes: `docs/release/build_133_candidate.md`. FACTS T-B1 updated 2026-11-30. |
| **Old 130 queue** | The queue moved from 130 to 131 (healer re-read, lease sweep, tuner hardening, Info values) is NOT in this build either (candidate note, section 5). No later build is named for it here. |
| Version | `2.5.10+133`. The App Store submission remains TestFlight 363 (build 128), version 2.5.10, Waiting for Review (owner, 2026-11-30); the tag message names it too. **If Apple approves 2.5.10, every later build must be 2.5.11.** |
| Not changed | `git diff --stat build-131 build-133 -- functions firestore.rules firestore.indexes.json codemagic.yaml ios android` is EMPTY. |
| Gates on `44c7c55` | **Unknown in this row:** the measured results on the tag are not recorded in the repo or in the tag message. The candidate note (section 7) gives the expected values from the two branches' own gates: Flutter 3.47.9 analyze 0 errors / 12 warnings / 339 infos, Flutter 3.41.2 analyze 0 / 12 / 334, `TZ=UTC0` suite 6,837 pass / 39 skip / 0 fail on both, golden 1 / 1, `docs_guard` 44 files / 143 facts / 0 / 0. |
| Codemagic | iOS Release #369, started by the tag: green, 15 m 56 s, Mac mini M2, Flutter 3.47.9 (owner, 2026-11-30). |
| Functions | No deploy recorded. No functions, rules or indexes change (Not changed, above). |
| Check-run | Not read. |
| iOS build number | **369**: TestFlight `2.5.10 (369)` (owner, 2026-11-30), the next number after 368 (+131). It is Codemagic's `PROJECT_BUILD_NUMBER`, not pubspec's +133. |
| Distribution | **The customers' TestFlight group received it automatically; the planned Bench hold was not in place** (owner, 2026-11-30). The date the group received it: unknown. |
| Bench | The candidate note (section 6) lists nine checks for this build and two carried from 131, done by the owner. Whether any was run before the customers' group received the build: unknown. The power-on fix was not dropped (candidate note, section 8): `46aca0a` is in the tag. |
| Android | Built from this tag on 2026-11-28, versionCode 133, not uploaded to Play: see ANDROID +133 above. |
| Docs guard | `docs_guard` on this docs commit: 44 files / 143 facts / 0 failures / 0 warnings, run under both SDKs' environments (the guard is a Node script). |
| Rollback | If withdrawn: expire the build in App Store Connect. Withdrawal text, and which build is "the previous build": `docs/release/build_133_candidate.md` section 2. |

### +131 — build-131 tagged 2026-11-25 13:55:56Z (07:55:56 CST) (Codemagic build number: 368) — two-colour Glitter sparkles bright white again, Design Studio's per-light brightness on Apply, Clean Up and Lumina's entry delete finish when their screen closes, relay timing tests on fake time; carries 130

| item | value |
|---|---|
| Tag | `build-131` = `3191e4b` (annotated, tag object `cb36dc4`, on the bump commit `chore(version): 2.5.10+131`; convention 1), pushed 13:56:04Z. Branch `feat/131-candidate`, cut from `feat/124-colour` at `a9c63c2`; `feat/124-colour` not moved (`a9c63c2`). main untouched (`699a498`). |
| Base | `321dc7a` (= `build-130`). First-parent `321dc7a..3191e4b` (8): `7dc8071` `a9c63c2` docs only (build 130's ledger row, TestFlight number, release-notes entry, candidate note); `3fb5816` merge `fix/relay-timing-test` @ `a0e4c18`; `9af72d7` merge `fix/ref-after-await-sweep` @ `f3b4bbe`; `f39dbc6` merge `fix/design-apply-brightness` @ `4d01aa6`; `bac1d61` merge `fix/glitter-white-sparkle` @ `5ef987c`; `ab822af` docs only (candidate note); `3191e4b` bump (`pubspec.yaml` and `lib/app_version.dart`). Outside `docs/`: 16 files, +1,959 / −163 against build-130 (`lib/` 5 files: the four fixes and `app_version.dart`; `test/` 10 files; the `pubspec.yaml` version line). |
| Contents | **build 131 = build 130 + relay timing tests on fake time + overload Clean Up and Lumina entry-delete dead-ref fixes + Design Studio per-light brightness on Apply + Glitter white sparkle (revert of `2c43e55`).** Test-only: the relay fail-fast test (the flaky failure of Codemagic 366) and the auth hanging flag-write test run on fake time. My Schedule's overload Clean Up sheet (`lib/features/schedule/schedule_overload_banner.dart`) and Lumina's entry delete (`lib/features/ai/lumina_conversation_driver.dart`) no longer read through a disposed ref after an await, so they finish, and report what was removed, when their screen closes mid-delete. Apply and Preview on lights send each light at its own brightness (`lib/features/design/manual_editor/design_apply.dart`, `g.color` → `g.litColor`), as the scheduled preset already did. Two-colour Glitter (effect 87) sparkles bright white again, as in build 123 (`lib/features/wled/wled_payload_utils.dart` back to its state before `2c43e55`). Notes: `docs/release/build_131_candidate.md`. FACTS T-E6 updated 2026-11-25 (commit 7877cc76): the Glitter revert shipped in build 131. |
| **Old 130 queue** | The queue moved from 130 to 131 (healer re-read, lease sweep, tuner hardening, Info values) is NOT in this build either. No later build is named for it here. |
| Version | `2.5.10+131`. Apple had not approved 2.5.10 as of 2026-11-25 (owner), so the version name stays 2.5.10. The App Store submission is TestFlight 363 (build 128), resubmitted on version 2.5.10 on 2026-11-17 (manual release, same review notes) in place of 357, which was removed from App Review that day; still Waiting for Review on 2026-11-25 (owner). The `build-131` tag message's "submission 363" is right. **If Apple approves 2.5.10, every later build must be 2.5.11.** *Corrected 2026-11-25:* this line said the tag message names 363, build 130's row names 357, and which one was under review was not checked. |
| Not changed | `git diff --stat build-130 build-131 -- functions firestore.rules firestore.indexes.json codemagic.yaml ios android` is EMPTY. |
| Gates on `3191e4b` | `TZ=UTC0`, after `flutter clean`, on both SDKs. Flutter 3.47.9 (the Codemagic pin): analyze **0 errors / 12 warnings / 341 infos** (the SDK's own `dart analyze`; that SDK copy's `flutter analyze` wrapper stops on a long path inside the SDK); suite **6,673 pass / 39 skip / 0 fail** (06:02–06:09Z); golden 1 / 1; `docs_guard` 44 files / 143 facts / 0 failures / 0 warnings. Flutter 3.41.2: analyze **0 errors / 12 warnings / 336 infos**; suite **6,673 pass / 39 skip / 0 fail** (06:10–06:17Z); golden 1 / 1; `docs_guard` 44 / 143 / 0 / 0. On each SDK the per-issue analyze list (severity, file, message and lint, line numbers removed) is identical to build 130's. 6,673 = 6,655 + 0 (relay timing) + 3 (dead-ref) + 11 (per-light brightness) + 4 (Glitter: 8 added, 4 deleted). Both runs outside both flake windows; no test failed. `pubspec.lock` and `analysis_options.yaml` restored; worktree clean. 3.50.0 not run. |
| Functions | No deploy. No rules, indexes, hosting or config change. |
| Check-run | Not read. |
| iOS build number | **368**: TestFlight `2.5.10 (368)` (owner, 2026-11-25); the owner confirmed it is on their phone. It is the next number after 367 (+130), so no Codemagic build ran between them. It is Codemagic's `PROJECT_BUILD_NUMBER`, not pubspec's +131. |
| Bench | Pending, done by the owner: per-light brightness on the spare bench controller (a design with dimmed lights: Apply, and Preview on lights), and the two-colour Glitter look (bright-white sparkle). |
| Android | No bundle recorded from this tag. A bundle from it would be versionCode 131; 129 and 130 are unused (no Android row after ANDROID +128). Marker not touched. |
| Docs guard | 44 files / 143 facts / 0 failures / 0 warnings on the tag, on both SDKs' gate runs; the docs commit's run is in its message. |
| Rollback | If withdrawn: expire the build in App Store Connect. Withdrawal text, and which build is "the previous build": `docs/release/build_131_candidate.md` section 2. |

### +130 — build-130 tagged 2026-11-17 17:58:30Z (11:58:30 CST) (Codemagic build number: 367; 365 and 366 were failed attempts of the same tag) — Delete This Entry works when the entry is opened from the week strip or month view; carries 129 — installed on the owner's phone, NOT released to testers

| item | value |
|---|---|
| Tag | `build-130` = `321dc7a` (annotated, tag object `fd60654`, on the bump commit `chore(version): 2.5.10+130`; convention 1), pushed 17:58:45Z. Branch `fix/entry-sheet-dead-ref`; `feat/124-colour` fast-forwarded `a9cfc49..321dc7a` and pushed (no force). main untouched (`699a498`). |
| Base | `37cf275` (= `build-129`). First-parent `37cf275..321dc7a` (7): `927bf99` `ebf24fe` `e1da1ec` `a9cfc49` docs only (ledger rows 126–129, TestFlight numbers, release-notes entries, candidate notes); `c16864a` test, failing on the old code; `0a364ce` the entry detail sheet acts through its own ref, never a popped caller's; `321dc7a` bump (`pubspec.yaml` and `lib/app_version.dart`). Outside `docs/`: 5 files, +295 / −39 against build-129. |
| Contents | **build 130 = build 129 + schedule entry-detail delete dead-ref fix (`lib/features/schedule/my_schedule_page.dart`).** A row of the day sheet (week strip, month view, a multi-entry day card) handed the popped sheet's ref to the entry detail sheet; after the confirmation, Delete This Entry threw `Bad state: Cannot use "ref" after the widget was disposed` and removed nothing (since build 82; the owner hit it 3 times on 2.5.10+129, 18 times across 10 accounts since 2026-10-20). Also carries 129, which was never released to testers (and 129 carries 127 and 128). Notes: `docs/release/build_130_candidate.md`. FACTS not edited: T-D17 and T-D18 stay BUILT NOT SHIPPED (129 candidate) and T-B1 still names 128 as the newest released build. |
| **Old 130 queue → 131** | The queue that was planned for build 130 (healer re-read, lease sweep, tuner hardening, Info values) is NOT in this build. It moves to **build 131**. |
| Version | `2.5.10+130`. The App Store submission is TestFlight 363 (build 128), resubmitted on version 2.5.10 on 2026-11-17 (manual release, same review notes) in place of 357, which was removed from App Review that day; still Waiting for Review on 2026-11-25 (owner). **If Apple approves 363, every later build must be 2.5.11.** *Corrected 2026-11-25:* this line said App Store submission 357 (2.5.10) was still Waiting for Review on 2026-11-17. |
| Not changed | `git diff --stat build-129 build-130 -- functions firestore.rules firestore.indexes.json codemagic.yaml ios android` is EMPTY. |
| Gates on `321dc7a` | Flutter 3.47.9 (the Codemagic pin), `TZ=UTC0`, after `flutter clean`: analyze **0 errors / 12 warnings / 341 infos** (the SDK's own `dart analyze`; that SDK copy's `flutter analyze` wrapper stops on a long path inside the SDK; per-issue list identical to the `0a364ce` record); suite **6,655 pass / 39 skip / 0 fail** (17:32–17:54Z, outside both flake windows); golden 1 / 1; `docs_guard` 44 files / 143 facts / 0 failures / 0 warnings. `pubspec.lock` and `analysis_options.yaml` restored; worktree clean. 3.41.2 and 3.50.0 not run for the tag. |
| Functions | No deploy. No rules, indexes, hosting or config change. |
| Check-run | Not seen as of 18:16Z, 18 minutes after the tag push: no Codemagic check-run on `321dc7a`; the commit's only check suite is the one GitHub opened at the branch push (17:17:51Z), still `queued`. Build-129's check-run appeared 14 s after its tag. The tag is not moved or re-pushed (convention 5). **Codemagic did receive the tag and built it three times, all from `321dc7a` (owner, 2026-11-17):** **365** failed at Build IPA (Xcode could not download the Firebase packages from `dl.google.com`, a DNS error on the build machine; the gate had passed); **366** failed the test gate on one flaky test, `test/models/remote_command_status_test.dart` "CloudRelayRepository honours server-written terminal statuses > a server fail-fast (failed/no_bridge_paired) resolves at once as a failure and is not relabelled timeout", whose line 96 bound `elapsed < 150 ms` got exactly 150 while the log shows the status changed at 3 ms and the result was failed / `no_bridge_paired` (the code was right; the wall-clock bound tripped on a loaded Mac mini M2; the same commit passed it on 365 and on this PC); **367** passed the gate and built, and Codemagic marked it failed only because App Store Connect's API returned a 500 at the distribution step, after the upload. |
| iOS build number | **367**: TestFlight `2.5.10 (367)` (owner, 2026-11-17), the third Codemagic build of this tag; the owner installed it on their phone and confirmed Delete This Entry works. Not released to testers. The tag message's "expected 365" is wrong and cannot be changed. **Skipped 365–366: failed production attempts of this same tag and SHA** (Check-run above), not staging builds; a different reason from the staging-build gaps of ledger convention 7 (on `backend/dealer-tools-staging-env`, not yet on this branch). It is Codemagic's `PROJECT_BUILD_NUMBER`, not pubspec's +130. |
| Android | Not built, not uploaded. versionCode 129 and 130 are unused; a bundle from this tag would be versionCode 130. Marker not touched. |
| Docs guard | 44 files / 143 facts / 0 failures / 0 warnings on the tag; the docs commit's run is in its message. |
| Rollback | Nothing to roll back until it is released. If released and withdrawn: expire the build in App Store Connect; TestFlight 363 (+128) stays available. Withdrawal text: `docs/release/build_130_candidate.md` section 2. |

### ANDROID +128 — AAB built 2026-11-16 from `9759da3` (= tag `build-128`) — UPLOADED 2026-11-16 to Play Closed testing, available to testers

| item | value |
|---|---|
| Source | Tag `build-128` = `9759da3`, the bump commit `chore(version): 2.5.10+128` (convention 1), so this bundle carries the same app code as iOS +128 below. Built in a scratch worktree checked out at `9759da3`. |
| Build | Local Flutter 3.41.2 (the store recipe): `flutter build appbundle --release --obfuscate --split-debug-info=build/debug-info/android`. |
| Android artifact | `Documents\Lumina Android Releases\lumina-2.5.10-128.aab` (the owner's Documents folder), **70,691,527 bytes**, sha256 `405a6bbb6b87261e3c51711009c8febf23edaff694a80780d6f1d8084195001a` (`lumina-2.5.10-128.aab.sha256` alongside; re-hashed 2026-11-16, matches). **versionCode 128** / versionName 2.5.10. |
| Signer | Read from the artifact on 2026-11-16 (`keytool -printcert -jarfile`): `CN=Tyler Honeycutt, OU=Nex-Gen LED LLC, O=Nex-Gen LED LLC, L=Blue Springs, ST=MO, C=US`; certificate SHA-1 `8E:4A:35:82:8B:32:BA:52:B9:93:25:25:B8:5E:B4:D4:FD:0A:57:DA`, SHA-256 `96:6A:…:6D:DF`, the same certificate as +121 and +122 (the main checkout's upload keystore). |
| Manifest vs 122 | `git diff --stat build-122 build-128 -- android ios functions firestore.rules firestore.indexes.json codemagic.yaml` touches `codemagic.yaml` (the Flutter 3.47.9 pin, build-125) and `functions/src/teamLedColors.ts` with its unit test (source only, from the +124 colour work; no functions deploy): nothing under `android/` or `ios/`, so no Android or iOS shell change since +122. |
| Symbols | `Documents\Lumina Android Releases\symbols-2.5.10-128\app.android-{arm,arm64,x64}.symbols` (7,086,184 / 8,136,472 / 8,137,896 bytes; three files). Keep them: they are needed to read Play crash reports from this build. |
| Upload | **UPLOADED 2026-11-16 (Monday) by the owner**: manual Play Console upload to **Closed testing**, available to testers. versionCode 128 is now burned on Play. The previous Android upload was +122 on 2026-11-04 (ANDROID +122 below); no Android bundle was uploaded at 123–127. A +126 bundle was built (`lumina-2.5.10-126.aab`, versionCode 126) and **never uploaded**; it cannot be uploaded now, since 128 is on Play. |
| Marker | `.android-versioncode-state` (main checkout, git-ignored) set 122 → **128** on 2026-11-16. `build.sh` reads it as the versionCode of the last completed Android build and refuses only an equal value; it does not refuse a lower one, so pubspec must still be bumped by hand. |
| **Next Android bundle** | **versionCode must be 129 or higher.** `build-129` (`37cf275`) already reads `2.5.10+129` in `pubspec.yaml`. |
| Rollback | Halt the rollout in Play Console. Testers who already have 128 keep it until a higher code ships; the rest stay on 122. |

### +129 — build-129 tagged 2026-11-16 16:24:58Z (10:24:58 CST) (Codemagic build number: 364) — brightness patterns; built and installed on the owner's phone for bench, NOT released to testers

| item | value |
|---|---|
| Tag | `build-129` = `37cf275` (annotated, on the bump commit `chore(version): 2.5.10+129`; convention 1). Branch `feat/129-candidate`; `feat/124-colour` fast-forwarded to `37cf275` and pushed. |
| Base | `9759da3` (= `build-128`). First-parent `9759da3..37cf275` (6): `ca6af58` merge `origin/feat/129-brightness-patterns` (`c922bb8`); `566b980` `8c43804` the keep guard's full-table case gets its own Failed copy; `4b7561c` `880f334` a test comment and an analyze fix; `37cf275` bump. 27 files, +3,760 / −616 against build-128. |
| Contents | Per-light brightness tiles painted through Design Studio, Wave 6 and Wave 18 cards in every Kelvin style's Brightness Patterns folder with an Adjust sheet (brightest, dimmest, cycle length, shape, offset, per-light custom tile); per-light Dim / Full / Ramp in the Design Studio editor; the six shipped brightness presets render as previewed; the full-timer case gets its own Failed copy. Effect 65 now sends `c1 0`, so the autopilot Game Day event, the pre-game colorloop, the AI rotation, the sync effect picker and stored customer effect-65 payloads change. Carries 127 and 128. Notes: `docs/release/build_129_candidate.md`; bench: `docs/bench/brightness_patterns_129_bench_2026-11-14.md`. FACTS T-D17 and T-D18 stay BUILT NOT SHIPPED (129 candidate). |
| Not changed | `git diff --stat build-128 build-129 -- functions firestore.rules firestore.indexes.json codemagic.yaml ios android` is EMPTY. |
| Gates on `37cf275` | From the tag message: 3.47.9 analyze 0 / 12 / 341, 3.41.2 analyze 0 / 12 / 336; `TZ=UTC0` suite **6,652 pass / 39 skip / 0 fail** on both; golden 1 / 1; `docs_guard` 44 files / 143 facts / 0 failures. 3.50.0 information only (the 26 known text-scale failures). |
| Functions | No deploy. No rules, indexes, hosting or config change. |
| Check-run | Not read. |
| iOS build number | **364**: TestFlight `2.5.10 (364)` (owner, 2026-11-16). Codemagic built the tag and the owner installed it on their phone for the bench; it was not released to testers. It is Codemagic's `PROJECT_BUILD_NUMBER`, not pubspec's +129. |
| Android | Not built, not uploaded. versionCode 129 is unused; it is the next Android number (ANDROID +128 above). |
| Rollback | Nothing to roll back: no tester has it. If it is later released, 128 (TestFlight 363) stays available. |

### +128 — build-128 tagged 2026-11-15 04:18:08Z (2026-11-14 22:18:08 CST) (Codemagic build number: 363) — the dated-entry detail sheet clears the dock and scrolls, Lumina AI deletes dated calendar entries after a confirmation card; carries 127's table ownership — RELEASED to testers 2026-11-16

| item | value |
|---|---|
| Tag | `build-128` = `9759da3` (annotated, on the bump commit `chore(version): 2.5.10+128`; convention 1). Branch `feat/128-entry-delete`; `feat/124-colour` fast-forwarded to `9759da3` and pushed. |
| Base | `de4766b` (= `build-127`). First-parent `de4766b..9759da3` (5): `6b122dc` Step 1 tests, failing at `de4766b`; `f070be0` the detail sheet draws above the glass dock, scrolls, and pins Edit / Delete in a footer; `6e00bf0` Lumina deletes dated calendar entries (the model proposes, the app confirms); `32a1c25` candidate notes and FACTS; `9759da3` bump. 20 files, +2,604 / −127 against build-127. |
| Contents | **Detail sheet** (T-D16): the dated-entry detail sheet opens above the glass nav bar, scrolls its details, and keeps Edit This Day and Delete This Entry in a footer that never scrolls away, at every text size. **Lumina AI delete** (T-L6): "delete the entries you created", "remove Friday's entry", a date range; the model only describes which entries, the app resolves them and shows a confirmation card with count, dates and names; `claudeProxy` is a pass-through, the action list is client-only. **Also carries +127** (T-D12 to T-D15), which was never distributed. Notes: `docs/release/build_128_candidate.md`. |
| Not changed | `git diff --stat build-127 build-128 -- functions firestore.rules firestore.indexes.json codemagic.yaml ios android` is EMPTY. |
| Gates on `9759da3` | From the tag message: 3.47.9 and 3.41.2 analyze 0 errors / 12 warnings (348 and 343 infos); `TZ=UTC0` suite **6,591 pass / 39 skip / 0 fail**; golden 1 / 1; `docs_guard` clean. 3.50.0 information only (the 26 known failures). |
| Functions | No deploy. No rules, indexes, hosting or config change. |
| Check-run | Not read. |
| iOS build number | **363**: TestFlight `2.5.10 (363)`, **released to testers on Monday 2026-11-16** (owner). It is Codemagic's `PROJECT_BUILD_NUMBER`, not pubspec's +128. |
| Android | Built and uploaded 2026-11-16: see ANDROID +128 above. |
| Docs guard | Run on the ledger-flip commit (branch `docs/ledger-126-129`); the summary line is in that commit's message. |
| Rollback | iOS: expire the build in App Store Connect; TestFlight 361 (+126) stays available. Android: halt the rollout in Play Console (ANDROID +128). Nothing to revert in git unless the owner says so. |

### +127 — build-127 tagged 2026-11-14 22:10:54Z (16:10:54 CST) (Codemagic build number: 362) — table ownership, kept rows and keep guard, verified lease zeroing, drift detection — BUILT, NEVER DISTRIBUTED to testers; its content shipped inside 128

| item | value |
|---|---|
| Tag | `build-127` = `de4766b` (annotated, on the bump commit `chore(version): 2.5.10+127`; convention 1). Branch `feat/127-table-ownership`; `feat/124-colour` fast-forwarded to `de4766b` and pushed. |
| Base | `bd29c38` (= `build-126`). First-parent `bd29c38..de4766b` (6): `491384f` cases (a)–(e), failing at `bd29c38`; `d3856cb` lease writers and the sunrise-off toggle keep every row they do not own, and a lease record is removed only after its zero-write is confirmed; `a1ddc83` sync keeps a refused schedule's rows and never sends a table that drops an enabled schedule; `9101807` drift detection at the LAN launch; `32785ee` candidate notes and FACTS; `de4766b` bump. 29 files, +3,786 / −336 against build-126. |
| Contents | **Ownership for every timer write** (T-D12), **kept rows and the keep guard** (T-D13), **verified lease zeroing** (T-D14), **drift state** at launch (T-D15). Notes: `docs/release/build_127_candidate.md`. |
| Not changed | `git diff --stat build-126 build-127 -- functions firestore.rules firestore.indexes.json codemagic.yaml ios android` is EMPTY. |
| Gates on `de4766b` | The gates table in `docs/release/build_127_candidate.md` §6 was left blank; the review of 2026-11-14 was clean. The build-128 tag message records the first gates on the stacked tree (6,591 / 39 / 0 at `9759da3`). |
| Functions | No deploy. No rules, indexes, hosting or config change. |
| Check-run | Not read. |
| iOS build number | **362**: TestFlight `2.5.10 (362)` (owner, 2026-11-16). Codemagic built the tag, but the build was never distributed to testers; 128 superseded it the same day. It is Codemagic's `PROJECT_BUILD_NUMBER`, not pubspec's +127. FACTS T-D12 to T-D15 are therefore SHIPPED (128), not (127). |
| Android | Not built. versionCode 127 is unused and now unusable, since 128 is on Play. |
| Rollback | Nothing to roll back: no tester has it. |

### +126 — build-126 tagged on `bd29c38` (commit dated 2026-11-13 15:57:30Z, 09:57:30 CST; lightweight tag, no tag timestamp) (Codemagic build number: 361) — sync reliability: queued not dropped, sync status row and chip, owed re-sync, Firestore mirror, the editor's plain-words line

| item | value |
|---|---|
| Tag | `build-126` = `bd29c38` (lightweight). **Deviation from convention 1:** the bump commit is `3bfcd6d` (`chore(release): bump to 2.5.10+126`); five commits follow it on the tag — `52dbe44` and `7cf9c03` (two deferred-state detail strings), `593b8ac` and `bd29c38` (bench plan docs) and `a0d2bd0` (a test name) — so the tag, not the bump, is the build point. Branch `feat/126-candidate`; `feat/124-colour` fast-forwarded to `bd29c38` and pushed. |
| Base | `9a440b0` (build-125's commit `b9a53da` plus its ledger row; same app bytes). First-parent `b9a53da..bd29c38` (12): `87943ad` merge slice A `feat/126-sync-queue-24h`; `76954ad` merge slice C `feat/126-schedule-editor-sentence`; `239cbfe` merge slice B `feat/126-sync-resync-status`; `d409a04` cross-slice test and its fix; `9263e75` FACTS T-D6 to T-D11 and notes; `3bfcd6d` bump; `52dbe44` `593b8ac` `7cf9c03` `a0d2bd0` `bd29c38`. 25 files, +3,729 / −43 against build-125. |
| Contents | **Queue, not drop** (T-D7): a sync requested during another's verification runs once after it clears. **Sync status** (T-D6): the My Schedule row and the Home chip, five states with Retry. **Owed re-sync** (T-D8): one automatic re-sync per trigger between 9:00 and 15:00 local. **Firestore mirror** (T-D9): `schedule_sync` on the user record. **Editor sentence** (T-D10): "Lights on at 5:00 PM, off at 7:00 AM the next morning."; a 24-hour label re-opens on its saved time. **Written-not-verified** (T-D11). Slice D (`feat/126-sync-readback`) is NOT in. Notes: `docs/release/build_126_candidate.md`; bench plan: `docs/bench/sync_reliability_126_bench_plan.md`. |
| Not changed | `git diff --stat build-125 build-126 -- functions firestore.rules firestore.indexes.json codemagic.yaml ios android` is EMPTY. |
| Gates on `bd29c38` | Session record 2026-11-12/13: `TZ=UTC0` suite 6,479 pass / 39 skip / 0 fail on 3.47.9 and 3.41.2, analyze and golden clean. The gates table in `docs/release/build_126_candidate.md` §6 was left blank. |
| Functions | No deploy. No rules, indexes, hosting or config change. |
| Check-run | Not read. |
| iOS build number | **361**: TestFlight `2.5.10 (361)` (owner, 2026-11-16). It is Codemagic's `PROJECT_BUILD_NUMBER`, not pubspec's +126. |
| Android | An AAB was built (`lumina-2.5.10-126.aab`, versionCode 126, obfuscated; a first attempt, `lumina-2.5.10-126-593b8ac-DO-NOT-UPLOAD.aab`, was cut from `593b8ac`, three commits short of the tag) and **never uploaded**. versionCode 126 is now unusable, since 128 is on Play. |
| Rollback | iOS: expire the build in App Store Connect; TestFlight 360 (+125) stays available. |

### +125 — build-125 tagged 2026-11-11 on `b9a53da` — PASSED Codemagic's gate on the pinned Flutter 3.47.9; iOS 360 uploaded to TestFlight the night of 2026-11-11 (CST); Android not built

| item | value |
|---|---|
| Tag | `build-125` = `b9a53da` (the bump to 2.5.10+125 on `feat/124-colour`, same app changes as build-124 plus the SDK pin in `codemagic.yaml`). |
| Outcome | Codemagic's "iOS Release" run for the tag passed "Test and analyze (build gate)" and uploaded the IPA: TestFlight shows Lumina 2.5.10 (360). Whether Apple's beta review has cleared it for external testers is not verified; this row says "uploaded to TestFlight", not "available to testers". |
| SDK | Pinned 3.47.9 (`flutter: 3.47.9` in `codemagic.yaml`), inferred from the gate passing: Flutter 3.50.0 fails the gate with the 22 known text-scale failures (the +124 entry), so a pass means the pin was honoured. The run's "Installing SDKs" line was not read. |
| iOS build number | 360. 359 was presumably consumed by the failed build-124 run, which produced nothing; inferred from the gap, not read from Codemagic. |
| Android | Not built, not shipped. No bundle, APK or Play upload is known from this run; versionCode 125 is unused. |
| Docs guard | `docs_guard: 44 files checked, 129 facts, 0 failure(s), 0 warning(s)` on the ledger-flip commit. |
| Open items | (1) Fix `loadAppFontsForTest` (`test/helpers/text_scale_harness.dart`) for Flutter 3.50.0 as its own change. (2) The pin moves only after the exact tagged commit passes the gates on the new SDK (convention 5). (3) Xcode (latest) and CocoaPods (default) still float in `codemagic.yaml`. |

### +124 — build-124 tagged 2026-11-11 20:45:53Z (14:45:53 CST) — FAILED Codemagic's gate on Flutter 3.50.0; produced nothing

| item | value |
|---|---|
| Tag | `build-124` = `38def5a` (the bump to 2.5.10+124 on `feat/124-colour`). Left where it is: a public tag is never moved, deleted or re-pushed (convention 5). |
| Outcome | Codemagic's "iOS Release" run for the tag failed at "Test and analyze (build gate)": 6,371 pass / 39 skip / 22 fail. Nothing was built, signed or uploaded, so build 124 never reached TestFlight. Android was not built; versionCode 124 is unused. |
| Cause | `codemagic.yaml` said `flutter: stable`, and Flutter 3.50.0 (Dart 3.14.0) became stable on 2026-11-11 at 18:46Z, two hours before the tag push. The local gates had run on 3.41.2 and 3.47.9. Under 3.50.0, 22 text-scale tests fail with "An animation is still running even after the widget tree was disposed": the bundled-font load in `loadAppFontsForTest` (`test/helpers/text_scale_harness.dart`) triggers a fonts-change relayout whose frame is still pending at teardown. Reproduced here on 3.50.0 at both `38def5a` and `build-123`, the same 22 tests; none fail on 3.41.2 or 3.47.9. App code is not involved. |
| Fix | build-125: Flutter pinned to 3.47.9 in `codemagic.yaml` (convention 5), and the same app bumped to 2.5.10+125. The test-helper fix for 3.50.0 is a separate, later change. |

*No +123 row exists in this ledger, on `feat/124-colour` or on `release/store-submission-consolidated` (checked 2026-11-16). build-123 (`9615ff2` = tag `build-123`, TestFlight 358, shipped 2026-11-08; FACTS T-B1 and `docs/release/build_123_candidate.md`) is the only tagged build from +120 onward without a row. The row is owed; it is not reconstructed here. The +120, +121, +122 and ANDROID +121 / +122 rows below were copied unchanged on 2026-11-16 from `release/store-submission-consolidated` at `3458308`.*

### ANDROID +122 — AAB built 2026-11-03 from `f7b8317` (= tag `build-122`) — UPLOADED 2026-11-04 to Play Closed testing

| item | value |
|---|---|
| Source | Tag `build-122` = `f7b8317`, the bump commit (convention 1), so this bundle carries the same app code as iOS +122 below. Built in the worktree `lumina-122-cut` at `f7b8317`; `git status` empty before and after. |
| Build | Local Flutter 3.41.2 (3.47.5 cannot build Android here, #125), after `flutter clean` + `pub get`: `flutter build appbundle --release --obfuscate --split-debug-info=build/debug-info/android`. 9.5 min with a fresh Gradle daemon. Two earlier attempts failed in Gradle 8.12's transform cache ("Could not read workspace metadata": seven half-written entries dated 2026-11-02 17:41); the seven directories were deleted by explicit path and the idle daemon, which still held them in its in-memory index, was stopped with the project's `gradlew --stop`. Nothing else in the cache was touched. |
| Android artifact | `C:\Flutter Projects\lumina-b122-artifacts\lumina-2.5.10+122-f7b8317.aab`, **70,447,001 bytes**, sha256 `35fd4e4d688ebbf96c5d9434c109d3a589a9da00ffea8b822627f27f8a46128d` (`SHA256.txt` alongside; re-hashed 2026-11-04, matches). Bundle manifest (bundletool 1.18.3): **versionCode 122** / 2.5.10 / minSdk 24 / targetSdk 36 / compileSdk 36. 16 KB page sizes: 6/6 64-bit libraries aligned. |
| Signer | Read from the artifact on 2026-11-04 (`keytool -printcert -jarfile`): `CN=Tyler Honeycutt, OU=Nex-Gen LED LLC, O=Nex-Gen LED LLC, L=Blue Springs, ST=MO, C=US`; certificate SHA-256 `96:6A:…:6D:DF`, the same certificate as +121 (the main checkout's upload keystore). Signing inputs came from the environment only, as for +121: `CM_KEYSTORE_PATH` points at the main repo's keystore, nothing was copied, and the passwords were never printed. The only file placed in the worktree was the git-ignored `android/app/google-services.json`, byte-checked against the main checkout's. |
| Manifest vs 121 | Merged-manifest permissions (19) identical to +121. `git diff --stat build-121 build-122 -- android ios functions firestore.rules firestore.indexes.json codemagic.yaml` is EMPTY: no Android or iOS shell change since +121. |
| Symbols | `C:\Flutter Projects\lumina-b122-artifacts\debug-info-android\app.android-{arm,arm64,x64}.symbols` (6,976,788 / 8,011,152 / 8,019,568 bytes); the worktree keeps `build/debug-info/android`. Keep them: they are needed to read Play crash reports from this build. |
| Upload | **UPLOADED 2026-11-04 by the owner**: manual Play Console upload to **Closed testing**. versionCode 122 is now burned on Play. |
| Marker | `.android-versioncode-state` (main checkout, git-ignored) set 121 → **122** on 2026-11-04. |
| **Next Android bundle** | **versionCode must be 123 or higher.** |
| Rollback | Halt the rollout in Play Console. Testers who already have 122 keep it until a higher code ships; the rest stay on 121. |

### +122 — build-122 tagged 2026-11-04 16:51Z (10:51 CDT) (Codemagic build number: 357) — sunset-to-sunrise and overnight schedules land on the right days, a one-night or Game Day schedule keeps the regular ones, a scheduled pattern reaches every zone, Neighborhood Sync says when a start did not go through, and the layout is restored after a controller restart

| item | value |
|---|---|
| Tag | `build-122` = `f7b8317` (lightweight, the bump commit `chore(release): bump to 2.5.10+122`; convention 1). Release line: `git merge --no-ff release/122-cut` in `lumina-110-release` → merge commit `3157ebf` (parents `0cd3187`, `f7b8317`), pushed `0dcb81a..3157ebf`, then the tag pushed. A fast-forward was impossible: the release line already carried the two ledger-only commits `07596d3` and `0cd3187` past build-121, so the tag sits on the merge's second parent, not on the branch tip. |
| Base | `0dcb81a` (= `build-121`). `release/122-cut` = `release/122-candidate` at `3cc7798` + the bump. First-parent `0dcb81a..f7b8317` (10): `ab52763` merge `fix/122-timer-table`; `7fdb9e7` merge `fix/122-segments-restore`; `895a6a1` merge `fix/122-sync-start`; `19788b9` merge `fix/122-consult-error`; `5cc77f5` the fan-out payload carries only the keys applySyncPattern keeps; `a8ab9c8` bench reads hour 254 as a sunset row; `52b5fec` `e0ac315` `3cc7798` lease-merge solar boundary tests; `f7b8317` bump. 86 files, +10,416 / −1,053 against build-121. |
| Contents | **Timer table** (`fix/122-timer-table`): one shared builder for the WLED timer table — clock rows in slots 0–7, sunrise in slot 8 and sunset in slot 9 with a disabled placeholder so a lone sunset survives a reboot, overnight OFF days shifted to the next day, sun OFFs merged into the off macro, a named refusal when a schedule cannot fit, and sun-bounded schedules refused while solar scheduling is off. **Lease merge** (`fix/122-timer-table`, `fix/122-segments-restore`): a one-night or Game Day lease composes with the regular schedules' clock rows instead of replacing them, and defers while the schedules or the solar flag are still loading. **Pattern on a schedule**: the preset fans out to every zone, not only the first. **Segments restore** (`fix/122-segments-restore`): layout guard, geometry re-heal, restart watch, segment-count save read-back, revert capture for Light Up Now, frame-rate marker re-arm, error sink. **Neighborhood Sync** (`fix/122-sync-start`): start feedback when a start fails or the flag read times out, the initiator is never dropped, the fan-out payload is whitelisted. **Consultation** (`fix/122-consult-error`): the demo consultation failure reads as a plain line with Add details / Retry and is recorded. What's New text (489 characters, both stores) is in the cut notes. |
| Not changed | `git diff --stat build-121 build-122 -- functions firestore.rules firestore.indexes.json codemagic.yaml ios android` is EMPTY. The ledger on the cut equals build-121's. |
| Gates on `f7b8317` | Local 3.41.2: version tests 12 / 0; analyze 0 / 12 / 357; `TZ=UTC0` tests **5,889 pass / 39 skip / 0 fail** (build-121 = 5,649, so +240). On the candidate `3cc7798` (lib/ and bench/ identical to the tag): schedule suites 808 / 0, golden 1 / 1. `node scripts/docs_guard.mjs` on the cut: 44 files, 119 facts, 0 failures, 0 warnings. PII scan of the 10,416 added lines `0dcb81a..f7b8317`: clean (only `demo@example.com` and the test MAC `aa00000000a1`). |
| Bench | The +122 candidate at `52b5fec` (lib/ and bench/ identical to the tag) on the 0.15.4 spare, 2026-11-03: timer-table steps 15 / 15, the real sunset ON observed at the controller's computed 17:15, and the sunrise OFF confirmed on 2026-11-04 (off, preset 2, table unchanged, no restart). Items needing the app on a controller were not run. Full record in the bench session's `BENCH_122_RESULTS.md`. |
| Functions | No deploy. No rules, indexes, hosting or config change. |
| Check-run | GitHub check-run `126739975796` "iOS Release" on `f7b8317`: completed / **success** 2026-11-04 17:24:18Z (12:24 CDT), 32:51 after the 16:51:27Z start. It was opened as `126726654405`, which stays `in_progress`, as with +109 onward. Codemagic build `6aeb628f81c4fc36161bea26`. 14/14 steps green; Test and analyze 11:07, Build IPA 6:23, Publishing 1:39. GitHub's API exposed the opening run only 11 minutes after it started (its check-suite was created 17:02:08Z) and the result run after 17:55Z; a lag to expect, not a missing build. Because the tag sits on the merge's second parent, GitHub also auto-created a `codemagic-ci-cd` check-suite on the branch tip `3157ebf` that stays `queued` forever; it is not a build. |
| iOS build number | **357**: TestFlight `2.5.10 (357)`. The owner read it from App Store Connect on 2026-11-04. It is Codemagic's `PROJECT_BUILD_NUMBER`, not pubspec's +122 (see the header and `codemagic.yaml` "Set build number"). |
| Android | Built 2026-11-03 and uploaded 2026-11-04: see ANDROID +122 above. |
| Rollback | iOS: do not submit the build, or expire it in App Store Connect; TestFlight 356 (+121) stays available. Android: halt the rollout in Play Console (see ANDROID +122). The release line keeps `3157ebf`; nothing to revert in git unless the owner says so. |

### ANDROID +121 — AAB built 2026-10-29 from `0dcb81a` (= tag `build-121`) — UPLOADED 2026-11-02 to Play Closed testing

| item | value |
|---|---|
| Source | Tag `build-121` = `0dcb81a`, the bump commit (convention 1), so this bundle carries the same app code as iOS +121 below. Built in the worktree `lumina-121-td7` at `0dcb81a`; `git status` empty after. |
| Build | Local Flutter 3.41.2 (3.47.5 cannot build Android here, #125), after `flutter clean` + `pub get`: `flutter build appbundle --release --obfuscate --split-debug-info=build/debug-info/android`. 23 min cold. |
| Android artifact | `C:\Flutter Projects\lumina-b121-artifacts\lumina-2.5.10+121-0dcb81a.aab`, **70,383,952 bytes**, sha256 `2d762f5eeef2fca949eba3dec024eb2045e3a22d56c6d11525df1532705b07e0` (`SHA256.txt` alongside; re-hashed 2026-11-02, matches). Bundle manifest (bundletool 1.18.3): **versionCode 121** / 2.5.10 / minSdk 24 / targetSdk 36 / compileSdk 36. 16 KB page sizes: 6/6 64-bit libraries aligned. |
| Signer | Read from the artifact on 2026-11-02 (`keytool -printcert -jarfile`): `CN=Tyler Honeycutt, OU=Nex-Gen LED LLC, O=Nex-Gen LED LLC, L=Blue Springs, ST=MO, C=US`; certificate SHA-256 `96:6A:…:6D:DF`, the main checkout's upload keystore. Signing inputs came from the environment only: `CM_KEYSTORE_PATH` points at the main repo's keystore, nothing was copied, and the passwords were never printed. The only file placed in the worktree was the git-ignored `android/app/google-services.json`, which the guard byte-checks. |
| Manifest vs 116 | Merged-manifest permissions identical to 116. The only Android shell change since 116 is the Maps removal (`04eacd0`, build 120): the Maps API-key meta-data, the Maps package query, the required glEs 2.0 feature and the Apache HTTP legacy library are gone. |
| Symbols | `C:\Flutter Projects\lumina-b121-artifacts\debug-info-android\app.android-{arm,arm64,x64}.symbols` (6,952,332 / 7,994,464 / 7,995,504 bytes). Keep them: they are needed to read Play crash reports from this build. |
| Upload | **UPLOADED 2026-11-02 by the owner**: manual Play Console upload to **Closed testing**. versionCode 121 is now burned on Play. No Android bundle was ever built at 117–120, and none can be uploaded now, since each is below 121. |
| Marker | `.android-versioncode-state` (main checkout, git-ignored) set 116 → **121** on 2026-11-02. |
| **Next Android bundle** | **versionCode must be 122 or higher.** `fix/122-segments-restore` (`76d213e`) is still numbered `2.5.10+121` in both `pubspec.yaml` and `lib/app_version.dart`. Bump it to +122 just before the Android bundle is cut, so the bump commit is the build point; a bundle cut from it as-is would be versionCode 121 and Play would reject it. Not bumped now: no version change on that branch without the owner's go. |
| Rollback | Halt the rollout in Play Console. Testers who already have 121 keep it until a higher code ships; the rest stay on 116. |

### +121 — build-121 tagged 2026-10-26 03:49Z (2026-10-25 22:49 CDT) (Codemagic build number: 356) — controller time zone from the profile's full IANA zone (TD-7)

| item | value |
|---|---|
| Tag | `build-121` = `0dcb81a` (lightweight, the bump commit `chore(release): bump to 2.5.10+121`; convention 1). Release fast-forwarded `afc3bdc` → `0dcb81a` in `lumina-110-release` and pushed, then the tag pushed. |
| Base | `afc3bdc` (= `build-120`). Branch `fix/121-td7-timezone`, five commits plus the bump: `1f73bb6` `dfe29dc` `caf1ccd` `658ef56` `38f2da2` `0dcb81a`. |
| Contents | `1f73bb6`: the time/location push sends a zone only when the profile's IANA zone maps; an unmapped zone leaves the controller's zone alone, and more US zones map. `dfe29dc`: the healer never writes a fixed offset, and controllers pinned to an offset re-heal. `caf1ccd`: the profile editor stops writing its own time zone. `658ef56`: the phone's zone is read only when a heal is due. `38f2da2`: an unrecognized zone shows "Time zone not changed: this profile's zone isn't recognized yet." and never the raw abbreviation. |
| Not changed | `git diff --stat build-120 build-121 -- functions firestore.rules firestore.indexes.json codemagic.yaml ios android` is EMPTY. |
| Gates on `0dcb81a` | Local 3.41.2: analyze 0 / 12 / 355, tests 5,649 pass / 37 skip / 0 fail. 3.47.5: analyze 0 / 12 / 360, tests 5,649 / 37 / 0 (build-120 = 5,628, so +21). `node scripts/docs_guard.mjs`: 44 files, 119 facts, 0 failures, 0 warnings. PII scan of `afc3bdc..38f2da2`: clean. |
| Functions | No deploy. No rules, indexes, hosting or config change. |
| Check-run | GitHub check-run `121391279813` "iOS Release" on `0dcb81a`: completed / **success** 2026-10-25 23:01 CDT. It was opened as `121388307226`, which stays `in_progress`, as with +109 onward. Codemagic build `6adecdc2f2f481e66a6bd3f7`. 14/14 steps green; Test and analyze 5:58, Build IPA 3:02, Publishing 1:26. |
| iOS build number | **356**: TestFlight `2.5.10 (356)`. The owner read it from App Store Connect on 2026-11-02 and checked it against the Codemagic run for tag `build-121`. It is Codemagic's `PROJECT_BUILD_NUMBER`, not pubspec's +121 (see the header and `codemagic.yaml` "Set build number"). |
| Android | Built 2026-10-29 and uploaded 2026-11-02: see ANDROID +121 above. |
| Rollback | Rollback note not written: this row was recorded after the fact, from the cut notes. |

### +120 — build-120 tagged 2026-10-22 21:17Z (16:17 CDT) (Codemagic build number: 355) — store-readiness pass, feature hides, flash caps (Strobe family 230, Lightning 40/60), cfg writes carry the frame rate, large-text layout, Maps removed

| item | value |
|---|---|
| Tag | `build-120` = `afc3bdc` (lightweight, the bump commit `chore(release): bump to 2.5.10+120`; convention 1). Release fast-forwarded `afcb6f8` → `afc3bdc` in `lumina-110-release` and pushed, then the tag pushed. |
| Base | `afcb6f8` (= `build-119` `83b9ccc` + its ledger row). 45 first-parent commits `afcb6f8..afc3bdc`. |
| Contents | Grouped from `git log --first-parent afcb6f8..afc3bdc`. **Controller writes:** `fa8ef16` `d48c057` `7baeba9`, every cfg write carries `hw.led.fps` (a missing key reads as unlimited on 0.15.x), with a one-shot frame-rate heal and 42 as the substituted rate. **Large text:** `758f5a3`–`23a4a45`. **Hides:** `05483c5` `7c8ece7` `301ee2a` `046ae07` (Game Day crews, the neighborhood broadcast, Discover Nearby and the public listing, Group Schedule) and `68dddeb` (Movies & Superheroes). **Flash safety:** `801db83` `408aeca` `048b0e7` `aebb234` `15f3fd0` `28dda44` `c1fe727`: Strobe family capped at 230, Lightning clamped to speed 40 / intensity 60 on every write and out of the celebration picker and the Halloween / Stormy Seas / Thunderstorm suggestions, the fan-out payload normalized. **Store readiness:** `d462a25`–`5c20ad9`: iPhone only, portrait only; permission strings; the simulated-controller paths; the deletion dialog; the privacy manifest. **Store window:** `0fc8cc6` `04eacd0` `e3342aa`: GPS only while a Welcome Home config exists, `google_maps_flutter` removed, Lumina AI asks before it sends anything. **Names:** `d7bcd70` `7c29e93` `b1d1891` `2e79751` `b9201f3`: names, brands and effect labels. **Also:** `6cd6d0b`, a member-side stale sync-command guard (4 h); `62663cf`, seven customer strings; `2ed68a8`, the signed-out demo says Lumina AI needs an account. **Debt note:** `fecfe17` (#168). |
| Shell changes | `git diff --stat build-119 build-120 -- functions firestore.rules firestore.indexes.json codemagic.yaml ios android` changes six files: `android/app/src/main/AndroidManifest.xml`, `ios/Runner.xcodeproj/project.pbxproj`, `ios/Runner/AppDelegate.swift`, `ios/Runner/Info.plist`, `ios/Runner/PrivacyInfo.xcprivacy`, `ios/Runner/Runner.entitlements`. No change under `functions/` or to rules, indexes or `codemagic.yaml`. |
| Gates | Run on `fecfe17`, the bump's parent: local 3.41.2 analyze 0 / 12 / 355, tests 5,628 pass / 37 skip / 0 fail; 3.47.5 analyze 0 / 12 / 360, tests 5,628 / 37 / 0 (re-run; the first run had one wall-clock failure in a file the branch does not touch, and 3.47.5 did not run because of a pub.dev socket error). On the bump `afc3bdc`: analyze equal to the gate, 61 version tests green, `docs_guard` 44 files / 119 facts / 0 / 0. PII scan of the 43 commits: clean. |
| Functions | No deploy. |
| Check-run | GitHub check-run `120107372242` "iOS Release" on `afc3bdc`: completed / **success** 2026-10-22 16:46 CDT. It was opened as `120094256236`, which stays `in_progress`. Codemagic build `6ada7d526a1999f83b2564b5`. All 14 steps green; Test and analyze 18:54, Build IPA 5:00, Publishing 1:49. |
| iOS build number | **355**: TestFlight `2.5.10 (355)`. The owner read it from App Store Connect on 2026-11-02 and checked it against the Codemagic run for tag `build-120`. It is Codemagic's counter, as for +121. |
| Android | NOT built. `pubspec.yaml` read `+120`. versionCode 120 is now unusable, since 121 is on Play. |
| Rollback | Rollback note not written: this row was recorded after the fact, from the cut notes. |

### +119 — build-119 tagged 2026-10-20 20:31:11Z (15:31:11 CDT) (Codemagic build number: pending) — first App Store candidate: Autopilot, weekly generation and Simple Mode withheld; Neighborhood Sync bottom band fixed

| item | value |
|---|---|
| Tag | `build-119` = `83b9ccc` (lightweight, like `build-118`; the bump commit itself, `chore(release): bump to 2.5.10+119`, so the tag is the app-bytes SHA — convention 1; this row lands after, outside the tag). Release fast-forwarded `9f81ec3` → `83b9ccc` by a push from the branch worktree (the main checkout's local release branch was not moved) and the tag pushed 15:31 CDT. |
| Base | `9f81ec3` (= `build-118` `4ad2694` + its ledger row). Branch `feat/119-hide-and-polish`, six commits: `0f6b35a` `8ecfa98` `c47e9e9` `3a7aa14` `d45f3f7` `83b9ccc`. |
| Contents — the hides | Three constants in `lib/features/feature_visibility.dart`, all false, each with a Provider twin for tests: `kAutopilotVisible`, `kWeeklyScheduleGenerationVisible`, `kSimpleModeVisible`. Lumina Autopilot (`0f6b35a`): `autopilotEnabledProvider` reads false while hidden, which stops the scheduler, the on-connect and Sunday regenerations, the stale-regen listener and Autopilot sync events; `setEnabled` / `generateAndPopulateSchedules` return early; My Schedule loses the suggestions card, the Autopilot row and baseline tile, the "or … turn on Autopilot" nudge and the generate button (the list pads for the dock itself); the profile editor's Autopilot card, the installer handoff's autonomy tiles and the first-run copy follow; `/autopilot/first-week`, `/autopilot/calendar` and `/autopilot-schedule` stay registered but redirect to the Schedule tab; a pending local weekly-brief notification is cancelled once per launch. Game Day's per-team "Autopilot" toggle is NOT hidden (owner decision 2026-10-20: it is Game Day). Simple Mode (`8ecfa98`): card gone from System and from the handoff; the notifier reads false and drops writes while hidden, so a device with it saved ON comes up on the full dock and keeps its saved choice. Nothing stored for a customer is read differently or rewritten; existing generated entries stay with their badges. Counts at cut time (read-only query): 61 user docs, 7 with Autopilot on (2 Proactive), 17 with generated calendar entries, 20 affected in any way, 0 Simple Mode favorites docs. |
| Contents — Neighborhood Sync (`d45f3f7`) | The group-list action bar and the onboarding's last page padded for the dock twice (a SafeArea plus `navBarTotalHeight` read from a context above it): a 112 px (SE) to 146 px (notched) black band above the dock with the buttons 58–64 % down the screen. Layout only: the bar keeps its own 12 px padding, the onboarding spacer is 8 px. Pinned at 375×667, 390×844, 393×852 and 430×932 by `test/features/neighborhood/neighborhood_sync_dock_band_test.dart`. |
| Not changed | Everything in 118 including the installer grey-screen fix; every string; Game Day; the ladder repair (still dry run); `functions/`, rules, indexes, `codemagic.yaml`, `ios/`, `android/`. The server `sendWeeklyBrief` function still runs Sundays 18:30 UTC for Autopilot-on accounts (none has `autopilot_events`, so it has nothing to send) — a functions-window decision. |
| Tests | `test/features/feature_visibility/hidden_features_119_test.dart` (9: the flags, the gate with a profile that says ON, scheduler never started, no-op generation and enable, route target, Simple Mode saved ON reads OFF and is not rewritten, the "returns later" path through the twins); the handoff screen asserts no autonomy tiles and no Simple Mode card; the System-tab dock test asserts no Simple Mode card; the commercial parity suite runs with Autopilot visible; the first-run copy test follows the hide; the dock-band test (8). |
| Gates on `83b9ccc` | After `flutter clean`, `TZ=UTC0`: local 3.41.2 analyze 0 errors / 12 warnings / 355 infos · 5,407 pass / 37 skip / 0 fail — 3.47.5 analyze 0 / 12 / 360 · 5,407 / 37 / 0, lock + yaml restored. `git diff --name-only 4ad2694 83b9ccc` is the 19 files of the six commits plus `pubspec.yaml`, `lib/app_version.dart` and `docs/BUILD_LEDGER.md` (the +118 row, `9f81ec3`); `-- functions firestore.rules firestore.indexes.json codemagic.yaml ios android` is EMPTY. `node scripts/docs_guard.mjs`: 44 files, 119 facts, 0 failures, 0 warnings. PII and banned-phrase scan of every added line and commit message `9f81ec3..83b9ccc`: clean (synthetic account, documentation address, identifiers, the word "pin"). |
| Functions | No deploy. No rules, indexes, hosting or config change. |
| Config | None. |
| Check-run | GitHub check-run `118881749884` "iOS Release" on `83b9ccc`: completed / **success** 2026-10-20 20:31:12Z → 20:56:02Z (25 min; opened as `118869641595`, which stays `in_progress` — the result arrived under the new id, as with +109 to +118). Codemagic build `6ad7cf90064e933257c4ab14`. Every step OK: Preparing build machine 0:31 · Fetching app sources 0:06 · Installing SDKs 1:06 · Set up keychain 0:02 · Fetch signing files 0:03 · Add certificates to keychain 0:02 · Set up code signing settings 0:03 · Test and analyze (build gate) 16:09 · Set build number 0:01 · Install CocoaPods 0:23 · Build IPA 4:47 · Dump signed entitlements 0:02 · Publishing 1:26 · Cleaning up 0:01. |
| iOS build number | pending (TestFlight shows the Codemagic number; the owner records it from the walk sheet, `walk_119.md` step 0) |
| Android | NOT built (#125). `pubspec.yaml` reads `+119`; `.android-versioncode-state` still reads 116. |
| Rollback | below |

**Rollback: what persists if build 119 is expired and testers go back to 118.** This build writes nothing new to Firestore, to the phone or to any controller. Going back to 118 brings back the Autopilot row, the generate button, the Simple Mode card and the tall band above the Neighborhood Sync buttons; an account whose stored Autopilot preference is ON resumes its weekly generation on 118. Build 118 is otherwise identical.

**Tester text (return to 118):**
> Build 119 has been withdrawn. Open TestFlight → Nex-Gen Lumina → Previous Builds → install the newest 2.5.10 below it. Your schedules, teams, designs and favorites stay. Two things come back: the Autopilot switch and "Generate This Week's Schedule" on the Schedule tab, and the Simple Mode card under System. If you see anything wrong after switching, tell us the date and time. Send reports to general@nex-genled.com with the date and time.

### +118 — build-118 tagged 2026-10-15 17:45:46Z (12:45:46 CDT) (Codemagic build number: pending) — HOTFIX for the installer-mode grey screen introduced in 117

| item | value |
|---|---|
| Tag | `build-118` = `4ad2694` (lightweight, like `build-117`; the bump commit itself, `chore(release): bump to 2.5.10+118`, so the tag is the app-bytes SHA — convention 1; this row lands after, outside the tag). Release fast-forwarded `6b5a6b8` → `4ad2694` and the tag pushed 12:45:46 CDT. |
| Base | `6b5a6b8` (= `build-117` `fc1f24b` + its ledger row). Branch `fix/118-installer-grey`. |
| Contents — the grey screen (hotfix) | Owner report 2026-10-14: in installer mode, opening a customer's account (Existing Customer) went grey; adding a controller in that customer's own session went grey again; a sign-out/in showed the controller connected. The device error sink held three records of Riverpod's `ConcurrentModificationError`, all `2.5.10+117`, none on any earlier build. Symbolized (Codemagic artifact `app.ios-arm64.symbols`, build `6acfc47f12cce3cb996833da`): thrown inside the provider scheduler's refresh three flushes deep, no app frame. Reproduced 2026-10-15 on the real providers (`test/features/installer/installer_switch_reentry_wide_test.dart`, "up>open") and bisected: the account change resets the controller selection, so the repository is rebuilt INSIDE the refresh (channels → hardware config → repository), and two listeners read providers synchronously from within that rebuild — the ladder bus-change watcher's two listeners (`base_ladder_repair_providers.dart`, 117 code) and the heal-on-connect listener's healer read (`wled_providers.dart`, pre-existing, proven in the chain). Both now run one microtask later with a disposal guard; order of effects and final state unchanged (`ba7c2e0`). 116 never hit it because its selection did not reset on an account change (#118), so the repository did not change in that frame. |
| Not changed | The selection chain (#118 commits 2–3), the connection-stamp listener (bisected: not in the chain), every string, the ladder repair itself, Game Day. No friendly error screen yet (a Reload that rebuilds the shell needs a root-restart; deferred to 119). |
| Gates on `4ad2694` | After `flutter clean`, `TZ=UTC0`: local 3.41.2 analyze 0 errors / 12 warnings / 355 infos · 5,389 pass / 37 skip / 0 fail — 3.47.5 analyze 0 / 12 / 360 · 5,389 / 37 / 0, lock + yaml restored. Gated tip `ba7c2e0`; `git diff --name-only ba7c2e0 4ad2694 -- lib test pubspec.yaml` is exactly `lib/app_version.dart` and `pubspec.yaml`. `node scripts/docs_guard.mjs`: 44 files, 119 facts, 0 failures, 0 warnings. PII and banned-phrase scan of every added line and commit message `6b5a6b8..4ad2694`: clean (synthetic accounts, documentation addresses, identifiers only). Regression test proven: "up>open" throws on the unfixed code (fix stashed), passes with it. |
| Functions | No deploy: `git diff --stat 6b5a6b8 4ad2694 -- functions firestore.rules firestore.indexes.json codemagic.yaml ios android` is EMPTY. No rules, indexes, hosting or config change. |
| Config | None. |
| Check-run | GitHub check-run `116591435730` "iOS Release" on `4ad2694`: completed / **success** 2026-10-15 17:45:50Z → 18:15:13Z (29 min; opened as `116577662951`, which stays `in_progress` — the result arrived under the new id, as with +109 to +117). Codemagic build `6ad1114e45beff93db29e656`. Every step OK: Preparing build machine 0:39 · Fetching app sources 0:08 · Installing SDKs 1:30 · keychain/signing 0:12 · **Test and analyze (build gate) 18:11** · Set build number 0:02 · Install CocoaPods 0:19 · Build IPA 6:22 · Dump signed entitlements 0:03 · **Publishing 1:37** · Cleaning up 0:01. The publish step was green at its usual length; the upload itself was not read from App Store Connect. |
| iOS build number | pending (TestFlight shows the Codemagic number; the owner records it from the walk sheet) |
| Android | NOT built (#125). `pubspec.yaml` reads `+118`; `.android-versioncode-state` still reads 116. |
| Rollback | below |

**Rollback: what persists if build 118 is expired and testers go back to 117.** This build writes nothing new to Firestore, to the phone or to any controller. Going back to 117 brings the grey screen back for exactly the two paths above (open a customer in installer mode; add a controller while the app is open); the workaround on 117 is to force-quit and reopen — the write had already landed both times on 10-14. Build 116 is the safe fallback for installer work: it never recorded this error.

**Tester text (return to 117):**
> Build 118 has been withdrawn. Open TestFlight → Nex-Gen Lumina → Previous Builds → install the newest 2.5.10 below it. Your schedules, teams, designs and favorites stay. One thing comes back: the screen can go blank grey right after an installer opens your account or after a controller is added while the app is open — if it does, close the app fully and reopen it; your controller is saved. If you see anything wrong after switching, tell us the date and time. Send reports to general@nex-genled.com with the date and time.

### +117 — build-117 tagged 2026-10-14 18:05Z (13:05 CDT) (Codemagic build number: 352) — Repair base lighting after a bus change, controller selection by record id, the canonical outputs for new buses, and voice, help and bridge text that no longer promises what the app cannot do

| item | value |
|---|---|
| Tag | `build-117` = `fc1f24b` (lightweight, like `build-116`; it is the bump commit itself, `chore(release): bump to 2.5.10+117`, so the tag is the app-bytes SHA — convention 1; this row lands after, outside the tag). Release fast-forwarded `d454944` → `fc1f24b` and the tag pushed 2026-10-14 13:05 CDT, after the branch `build/117-prep` was pushed at the same tip. |
| Base | `d454944` (= `c283d62`, the +116 ledger commit, + the documentation overhaul merge `94d436f` and its row). `ab86ee0` merges it into `build/117-prep` with no conflicts: documents, `scripts/docs_guard.mjs`, `docs_guard_allow.txt` and `docs_exports.sh` only, nothing under `lib/`, `test/`, `pubspec`, `functions/`, rules, indexes or `codemagic.yaml`. |
| Contents — ladder repair after a bus change (#183, #184) | A bus added outside the app left presets 1 and 2 naming fewer buses than the controller had; the server gate blocked the account and nothing in the app could clear it. The repair now plans presets 1 and 2 whenever they do not state `on` for every live bus, rebuilds them from the controller's bus list in the manual shape, reads back each save, and stops at the first save that does not persist (`5ecca38`). The Game Day screen shows **Repair base lighting** when the status says the ladder needs it, names the cause and the action in plain words, asks first (up to five presets, about a minute, never your schedules, a copy kept), reports each step, and offers "Put back the previous settings" if it stops (`250da68`). "Opening the app at home repairs them" is gone from every status line (`86be650`). Debt entries `cfe6241`. Merged as `79e8639` from `fix/ladder-repair-bus-change` @ `86be650`. |
| Contents — controller selection (fix/118, commits 2 and 3 of 3) | A selection is a controller record by id at its current address; one resolver re-chooses on every change to the account, its records or the records deleted from this phone, and follows a record whose address changes (`f2199ba`, cherry-picked from `8a74ac9`). "Set as Active" becomes **Use this controller**, offered only when the account has two or more records with an address; **Which controller should this phone use?** is asked once when two or more answer on this network and nothing says which; a selection that is none of the account's records now says so instead of "remote access isn't set up" (`4999063`, from `cbe4e82`). Debt #175 and #176 marked done (`20914d0`, from `ffa1d00`). Commit 1 of 3 shipped in +116. |
| Contents — new buses take outputs 2, 14, 16, 18 (#187) | The hardware editor gave a new port a GPIO from a list that matches no output on the installed units (a fourth port got GPIO 3) and the standard push had a different wrong fallback. New ports now take 2, 14, 16, 18; ports 5 to 8 read "No output on this controller" and cannot be switched on unless the device already has a bus there; a new port with no output is never written. Existing buses keep the pins the device reports — no migration (`5618829`). |
| Contents — strings, items 1 to 7 of the strings proposal | 1 the bridge pair message says "This bridge needs servicing. Contact your installer." (`00d8a73`) · 2 Settings → Voice Assistants reads "Siri Shortcuts on iPhone. App shortcuts on Android." with no "New" badge (`9e1e227`) · 6 the Help Center no longer answers "Can I cut the strips?" (`618fd6d`) · 7 Lumina's Audio Mode reply no longer says "Try updating your firmware" (`699e359`) · 4 the Simple Mode dialog and the installer hand-off list read "Siri Shortcuts (iPhone)" (`dccf386`) · 3 the voice guide drops the Google Home and Alexa cards and keeps Siri, the Android app-shortcuts box and Home Assistant, hero rewritten (`1c16e4d`) · 5 the placeholder Google Home setup URL and the fallback that opened it are removed (`d078849`). Item 9 is #184 above. Items 8 and 10 to 28 are NOT in this build. Item 29 (customer email and reminder text) is server-side and was deployed separately on 2026-10-13 from `fix/email-line-voltage-text` @ `f66da59` (two functions, base `a836a3e`); it is not part of this tag and has no row yet. |
| Gates on `fc1f24b` (the tagged tip itself; nothing to carry) | After `flutter clean`, `TZ=UTC0`: local 3.41.2 analyze 0 errors / 12 warnings / 355 infos · 5,340 pass / 37 skip / 0 fail — 3.47.5 analyze 0 / 12 / 360 · 5,340 / 37 / 0, `pubspec.lock` and `analysis_options.yaml` restored. Same numbers on `d078849` before the merge and bump (`git diff --name-only d078849 fc1f24b -- lib test pubspec.yaml` is exactly `lib/app_version.dart` and `pubspec.yaml`). Accessibility matrix (1.0 / 1.75 / 2.0, Bold Text on), the nine text-scale files, on `d078849`: 155 of 155 on both SDKs. `node scripts/docs_guard.mjs` after the merge, after the bump and on the tip: 44 files, 119 facts, 0 failures, 0 warnings. PII scan of every commit message and added line `c283d62..fc1f24b`: no customer data or credential (company mailboxes, documentation and default-network addresses, a synthetic test id, placeholders; the legacy bridge account name and one public default setup-network password sit in earlier documentation commits already on origin). The 12 warnings did not move. |
| Functions | No deploy with this build: `git diff --stat d454944 fc1f24b -- functions firestore.rules firestore.indexes.json codemagic.yaml ios android` is EMPTY. No rules, indexes, hosting or config change. |
| Config | None. |
| Check-run | GitHub check-run `116028660246` "iOS Release" on `fc1f24b`: completed / **success** 2026-10-14 18:05:51Z → 18:27:06Z (21 min; opened as `116018356890`, which stays `in_progress` — the result arrived under the new id, as with +109 to +116). Codemagic build `6acfc47f12cce3cb996833da`. Every step OK: Preparing build machine 0:22 · Fetching app sources 0:07 · Installing SDKs 0:52 · keychain/signing 0:11 · **Test and analyze (build gate) 13:42** · Set build number 0:01 · Install CocoaPods 0:21 · Build IPA 4:05 · Dump signed entitlements 0:03 · **Publishing 1:29** · Cleaning up 0:01. The publish step was green at its usual length; the upload itself was not read from App Store Connect. |
| iOS build number | 352 — from the Codemagic artifact bundle name `Nex-Gen-Lumina_352_artifacts.zip` of build `6acfc47f12cce3cb996833da` (downloaded 2026-10-15 for the symbols); not read from App Store Connect |
| Android | NOT built (#125). `pubspec.yaml` now reads `+117`, so the next Android artifact is versionCode 117; `.android-versioncode-state` still reads 116 (the +116 bundle was built 2026-10-07 and never uploaded). |
| Rollback | below |

**Rollback: what persists if build 117 is expired and testers go back to 116.** No Firestore collection or document path is added by this build's code, and no function, rule or config changed.
1. **Repair base lighting.** A repair a customer ran wrote presets 1 and 2 (and any of 3, 4 and 5 it planned) on THEIR controller; those stay, they now name every bus, and 116's gate reads them as healthy. The app keeps a copy of the previous presets for its own "Put back the previous settings" button. On 116 the repair card and button are gone, and the old status sentence "Opening the app at home repairs them" returns.
2. **Controller selection.** The choice saved for an account on a phone is stored locally on that phone and is simply ignored by 116. "Use this controller" is "Set as Active" again, always offered, and the "Which controller" prompt is gone.
3. **Outputs.** A controller configured by 117 keeps the pins written to it; 116 offers the old pin list for NEW ports only.
4. **Text.** On 116 the Settings card reads "Set up Siri, Google, or Alexa control" with a "New" badge, the voice guide shows its linking cards again (they do not work), the Help Center answers "Can I cut the strips?" again, and the bridge pair message tells a customer to reflash the bridge. Those are the reasons not to leave testers on 116 longer than needed.

**Tester text (return to 116):**
> Build 117 has been withdrawn. Open TestFlight → Nex-Gen Lumina → Previous Builds → install 2.5.10 (116). Your schedules, teams, designs and favorites stay. A few things go back to how they were: Game Day no longer offers Repair base lighting (a repair you already ran stays in place), "Use this controller" is "Set as Active" again, and the voice guide and Help Center show their older text, including options that do not work. If you see anything wrong after switching, tell us the date and time. Send reports to general@nex-genled.com with the date and time.

### DOCS MERGE — `docs/overhaul-2026-10` @ `15ac615` merged 2026-10-12 as `94d436f` — documents only; no functions, rules, config or app change; no build

| item | value |
|---|---|
| Merge | `94d436f` = the `--no-ff` merge of `docs/overhaul-2026-10` @ `15ac615` (the documentation overhaul, Phases 1–8: `docs/FACTS.md`, the guide set under `docs/guides/`, the archive, the docs guard, the Drive exports and print forms, the firmware-version analysis) into `release/store-submission-consolidated` @ `c283d62`. Pushed as the branch; no tag, no version bump. |
| Tree check | `git diff --name-only c283d62 94d436f` lists 141 files: `docs/**`, `scripts/docs_exports.sh`, `scripts/docs_guard.mjs`, `scripts/docs_guard_allow.txt`, five `audit/*.md`, `CLAUDE.md`, `README.md`, `SECURITY.md`, and three Markdown notes (`esp32-bridge/README.md`, `alexa-skill/DEPLOYMENT.md`, `google-home/DEPLOYMENT.md`; the owner's stated exception). Nothing under `lib/`, `functions/`, `android/`, `ios/`, `web/`, `test/`, `bench/`, `esp32-bridge/src/`; no `pubspec.yaml`, `codemagic.yaml`, rules or indexes. The merged tree equals the branch tree (release had not moved from the merge base). |
| Guard | `node scripts/docs_guard.mjs`: 44 files checked, 119 facts, 0 failure(s), 0 warning(s); `--links-all`: 44 files checked, 119 facts, 0 failure(s), 516 warning(s) (the warnings are archived engineering records with repo-root-relative links, historical). |
| Functions / rules / config | None. Nothing deployed; no build triggered (`codemagic.yaml` triggers on `build-*` tags only). |
| Exports | Not regenerated by the merge; `docs/drive-exports/` is the branch's 2026-10-12 state. The Drive swap is the owner's step per `docs/drive-exports/DRIVE_SWAP_CHECKLIST.md`. |
| Rollback | `git push origin c283d62:release/store-submission-consolidated --force-with-lease=release/store-submission-consolidated:<this row's commit>` returns release to the pre-merge tip (the branch `docs/overhaul-2026-10` keeps everything); or `git revert -m 1 94d436f` to keep history. |

### +116 — build-116 tagged 2026-10-07 02:27Z (the evening of 2026-10-06 CDT) (Codemagic build number: pending) — compact Recent Patterns card, and the selected controller belongs to the account that chose it

| item | value |
|---|---|
| Tag | `build-116` = `d103d84` (the `--no-ff` merge of `release-candidate/116` @ `684b8db` into `release/store-submission-consolidated`; the bump 2.5.10+116 rides on the branch as `684b8db`; this row lands after, outside the tag) |
| Base | `9be91a1` (= `build-115` `e055540` + its ledger row + the bridge-rules merge and its ledger row) |
| Contents — Recent Patterns (fix/117, in full) | Explore's Recent Patterns card keeps its 120 dp width and drops from 100 to a 66 dp MINIMUM height (it grows at Larger Text instead of overlapping, as the old fixed card did at 2.0x). A new line names the effect a tap plays, from the #167 catalog (12 Fade, 52 Running Dual, 63 Pride 2015, …; an entry with no effect reads "Solid", which is what a tap sends). One semantics button per card; a tooltip carries the full name. Tapping is unchanged (same payload, same "recent" use); viewing writes nothing (`890073f`, `b0f02be`, merged as `d57bb34`). |
| Contents — controller selection (fix/118, commit 1 of 3 ONLY) | The owner's trigger: after signing out of one account and into another on the same phone, nothing worked until "Set as Active". The selected address now belongs to the account that chose it: any change away from a signed-in account (sign-out, another account, an installer entering or leaving a customer) drops it, so the new account's own controller is selected with its record id, and the #92 identity check runs before the first write. Deleting the active controller releases its address (`99a95b0`, cherry-picked from `7339314`). Commits 2 (`8a74ac9`, select by record id, re-resolved on every change) and 3 (`cbe4e82`, "Use this controller", the "Which controller" prompt, the stale-selection sentence) are NOT in this build: they stay on `fix/118-controller-selection` for a later build after a device walk. Debt #175 partly done, #176 open (`7f37781`). |
| Gates on `d103d84` | Carried from the gated branch tip: `git diff --stat release-candidate/116 d103d84` is EMPTY and the trees are equal, so the `684b8db` results in the next row are the tag's results. PII scan of every added line and commit message `9be91a1..684b8db` clean. |
| Branch gates (`684b8db`, after `flutter clean`) | local 3.41.2: analyze 0 / 12 / 355 · 5,228 pass / 37 skip / 0 fail (re-run; the first local run had one failure, `live_score_badge_refresh_test` "UPDATES on a score change", a 60 ms wall-clock wait under heavy load — 5/5 in isolation, untouched by this build) — 3.47.5 `TZ=UTC0`: 0 / 12 / 360 · 5,228 / 37 / 0, lock + yaml restored · guard + 118 account-switch + 117 together 24 / 0, golden byte-identical · functions/ + rules byte-identical · branch pushed (branch only) |
| Functions | No deploy: `functions/` and `firestore.rules` byte-identical to `9be91a1`. No rules, indexes or config changed. |
| Config | None. |
| Check-run | GitHub check-run `112606113687` "iOS Release" on `d103d84`: completed / **success** 2026-10-07 02:27:25Z → 02:46:22Z (19 min; opened as `112601372500`, which stays `in_progress` — the result arrived under the new id, as with +109, +112, +114 and +115). Every step OK: Preparing build machine 0:20 · Fetching app sources 0:05 · Installing SDKs 0:53 · keychain/signing 0:05 · **Test and analyze (build gate) 11:35** · Set build number 0:00 · Install CocoaPods 0:15 · Build IPA 3:37 · Dump signed entitlements 0:02 · **Publishing 1:58** · Cleaning up 0:01. |
| iOS build number | pending |
| Android | NOT built (#125). The next Android artifact must be ≥ versionCode 116. |
| Rollback | below |

**Rollback: what persists if build 116 is expired and testers go back to 115.** This build writes nothing new to Firestore, to the phone's storage or to any controller; nothing needs cleaning up.
1. **Recent Patterns** goes back to the taller card with no effect line. Recent entries, favorites and designs are unchanged (viewing never wrote anything).
2. **Controller selection.** On 115 the previous account's controller address survives a sign-out again, so after switching accounts on a shared phone a tester may need Settings → Set as Active once more. Nothing is stored either way (the selection is held in memory only).

**Tester text (return to 115):**
> Build 116 has been withdrawn. Open TestFlight → Nex-Gen Lumina → Previous Builds → install 2.5.10 (115). Your schedules, teams, designs and favorites stay. Two things go back to how they were: the Recent Patterns cards on Explore are taller again and don't name their effect, and if you sign out and into a different account on the same phone you may need Settings → System & Device Management → Controllers → Set as Active before the lights respond. If you see anything wrong after switching, tell us the date and time.

### RULES DEPLOY — shared bridge identity limited to firmware 1.2's operations — 2026-10-05

| item | value |
|---|---|
| Deployed | 2026-10-05 15:10:26–15:11:30 UTC: `firebase deploy --only firestore:rules --project icrt6menwsv2d8all8oijs021b06s5` from `security/bridge-rules` at `32290c2` (worktree clean). Rules only. |
| Live ruleset | `cloud.firestore` → `b5a1764a-32e4-4c0a-978a-63304ef991dd`, released 2026-10-05T15:11:31Z, byte-identical to `firestore.rules` at `32290c2` (= this branch from `39ac4c2` on) |
| Previous ruleset (rollback target) | `f7b0658e-3aa1-4a25-ab51-bcb876282a27`, released 2026-09-20T01:14:09Z, byte-identical to `firestore.rules` at `5e09663` and `7bc8c3e` |
| Merge | `39ac4c2` = `--no-ff` of `32290c2` into this branch at `7bc8c3e`. The merge diff is byte-identical to `32290c2`'s: `firestore.rules`, `functions/test/emulator/bridgeLeastPrivilegeRules.emulator.test.ts`, one README line. Branch push only; no tag, no build, no version change. |
| Change | The bridge branches admit only what bridge firmware 1.2 does. **commands**: list only with `status == "pending"`, no get; update only `status` / `completedAt` / `error` / `result`, only pending → executing and pending/executing → completed/failed. **bridge_status**: no read; only doc `current`, only the seven heartbeat fields, typed. **bridge_registry**: get only (no list); create only as the full 14-field self-registration; every changed field must hold the value the firmware writes; no user pairing arm for the bridge identity. |
| Not changed | Owner, staff, installer, user-pairing and anonymous paths; functions, indexes, storage, config. |
| Tests | `bridgeLeastPrivilegeRules.emulator.test.ts`: 100 raw-REST requests against this ruleset and the previous one, 202/202 — 39 deltas, all the bridge identity going ALLOW → DENY, none for any other caller. Full emulator suite 420/422; the 2 are the pre-existing #119 `commercialRules` cross-dealer cases (baseline 218/220, same two). PII scan of every added line and both commit messages clean. |
| Pre-deploy (14:50Z, read-only) | Live ruleset == `7bc8c3e` rules (MATCH). 15 paired bridges online, all firmware 1.2, heartbeats < 30 s, each paired user doc delegating to the account its registry doc names. Last 24 h: 62 completed, 2 failed, 0 pending / executing / expired. No Game Day fire job scheduled in the next 2 h or in flight. |
| Post-deploy (read-only) | Live == branch (MATCH). All 15 bridges' heartbeats written under the new rules by 15:13:47Z, every one < 32 s old. Bench relay commands from a phone on cellular (ping, getState, getInfo / Remote Access check, applyJson / brightness) all completed in 1.6–9.2 s (p50 4.2 s); 0 pending or executing; `errors` flat on the bridge that ran them. |
| Evening re-check | 17:00 CDT on natural traffic, rollback decision deadline 17:30 CDT (before the 18:15 CDT bench Game Day window). A rollback gets its own row. |
| Rollback (instant) | Re-point the release; no recompile: `curl -X PATCH -H "Authorization: Bearer $(gcloud auth print-access-token)" -H "x-goog-user-project: icrt6menwsv2d8all8oijs021b06s5" -H "Content-Type: application/json" "https://firebaserules.googleapis.com/v1/projects/icrt6menwsv2d8all8oijs021b06s5/releases/cloud.firestore" -d '{"release":{"name":"projects/icrt6menwsv2d8all8oijs021b06s5/releases/cloud.firestore","rulesetName":"projects/icrt6menwsv2d8all8oijs021b06s5/rulesets/f7b0658e-3aa1-4a25-ab51-bcb876282a27"}}'`. Then GET the release to confirm it names `f7b0658e`. |
| Rollback (recompile) | `git worktree add --detach <tmp> 5e09663`, then from `<tmp>`: `firebase deploy --only firestore:rules --project icrt6menwsv2d8all8oijs021b06s5`. After either rollback, revert `39ac4c2` on this branch so the next rules deploy does not re-apply it. |
| Hazard | Any rules deploy from a branch that lacks `39ac4c2` silently reverts this. Bridge firmware 1.3 writes fields this ruleset denies on commands, bridge_status and bridge_registry: widen the bridge allowlists in a rules deploy before any 1.3 unit is flashed. |

### +115 — build-115 tagged 2026-10-04 (Codemagic build number: pending) — Lumina on every channel, favorites you saved (cap 2), celebration length, and a celebration that always ends

| item | value |
|---|---|
| Tag | `build-115` = `e055540` (the `--no-ff` merge of `fix/116-lumina-channels-favorites` @ `f77be06` into `release/store-submission-consolidated`; the bump 2.5.10+115 rides on the branch as `ee06511`; this row lands after, outside the tag). The branch is named 116 after its tracker batch; the build is 115. |
| Base | `5e09663` (= `build-114` + its ledger row) |
| Contents — Lumina (#163) | One look for the house reaches every participating channel as one fully stated segment each. Team, holiday and multi-night builders pinned `id:0`, and a cloud reply could too, so multi-channel homes lit channel 1 only. A channel picked on the Home bar no longer narrows Lumina. The reply card says "Sent to: All N channels" from the write's own report instead of a hard-coded "All Zones" (`3a55d58`). |
| Contents — favorites (#164) | Nothing adds a favorite on its own: the habit learner's automatic favorites (`7b166b7`, made visible in +110) and every other automatic writer are removed. A cap of two saved favorites, with a one-batch Replace and "You can keep 2 favorites. Remove one to add another." Home's "+" hides at the cap (`cc787dd`). Home shows only the favorites the customer saved. Automatic (`auto_added: true`) favorites are never deleted or changed: they stay in the data, are not shown and do not count. The white tiles do not count (`c775459`). |
| Contents — diagnostics (#166) | No widget `ref` after an await on the Game Day screen (`72d20d6`). None in any `dispose` (`InstallerSetupWizard`, plus an app-wide guard test). `app_version` on every `debug_errors` record (`28bb927`). The remaining async sites are ranked in debt #166 for the next build. |
| Contents — effect names (#167) | Every effect name a customer reads is the controller's own: fx 12 = Fade, not "Theater Chase"; 41 Lighthouse, 43 Rain, 52 Running Dual, 63 Pride 2015. Covers the schedule card and detail, Lumina names, the multi-night planner and the Game Day design label. No effect id changes (#168 decided: keep the effects) (`d6fa852`). |
| Contents — celebrations (#169, #170) | **Length** (app half): Short x0.5 / Medium x1 (today; absent = Medium) / Long x2 of each event's current duration. Every celebration is clamped to 5–60 s in code. A Length picker sits under Speed with touchdown seconds (8 / 15 / 30). An NFL extra point plays nothing. A two-point conversion plays at Short (`f960983`). **Always ends**: before playing, the phone stores a marker (`celebration_in_progress.v1`) holding the capture and a deadline (clamped length + 10 s). Playback stops at the deadline. A resume, cold start or controller connect finishes a leftover marker: to the capture, or the base look if the capture is lost, with OFF staying off. A team the server runs is left to the server (`dc87ca1`). |
| Also | Debt and spec docs (`8e041c7`, `bf01844`). Bump (`ee06511`). The two tracked `evidence/` probe fakes follow the #170 interface (`f77be06`, analyzer only). |
| Gates on `e055540` | Carried from the gated branch tip: `git diff --stat f77be06 e055540` is EMPTY and both trees are `18b2f59`, so the `f77be06` results in the next row are the tag's results. PII scan of every added line and commit message `5e09663..f77be06` clean. |
| Branch gates (`f77be06`, 2026-10-04, after `flutter clean`) | local 3.41.2: analyze 0 / 12 / 355 · 5,205 pass / 37 skip / 0 fail — 3.47.5 `TZ=UTC0`: 0 / 12 / 360 · 5,205 / 37 / 0, lock + yaml restored · the 12 warnings are identical to the `8e041c7` gate · `functions/` `9002c3a` == base · branch pushed (branch only). The first run, on `ee06511`, found 4 analyzer errors in the two `evidence/` fakes; fixed in `f77be06` and re-gated from scratch. |
| Functions | No deploy: the `functions/` tree is `9002c3a`, byte-identical to `5e09663`. No rules, indexes or config changed. The server half of celebration length (S5b) is not built, so server-run celebrations play today's lengths. |
| Config | None. |
| Check-run | GitHub check-run `111566766277` "iOS Release" on `e055540`: completed / **success** 2026-10-04 23:58:03Z → 2026-10-05 00:18:33Z (20.5 min; opened as `111562902113`, which stays `in_progress` — the result arrived under the new id, as with +109, +112 and +114). Every step OK: Preparing build machine 0:25 · Fetching app sources 0:05 · Installing SDKs 1:05 · keychain/signing 0:05 · **Test and analyze (build gate) 12:11** · Set build number 0:01 · Install CocoaPods 0:21 · Build IPA 4:32 · Dump signed entitlements 0:01 · **Publishing 1:36** · Cleaning up 0:00. |
| iOS build number | pending |
| Android | NOT built (#125). The next Android artifact must be ≥ versionCode 115. |
| Rollback | below |

**Rollback: what persists if build 115 is expired and testers go back to 114.** This build wrote nothing to any controller beyond what the customer applied, and nothing needs cleaning up.
1. **Favorites are hidden, not deleted.** The automatic favorites the retired habit learner wrote are still in each account's data. 114 shows every favorite again, and its learner starts writing automatic ones again on resume. Favorites saved on 115 are ordinary favorites, which 114 shows and its learner leaves alone.
2. **Dated celebration markers.** A phone that was interrupted mid-celebration on 115 may hold a local `celebration_in_progress.v1` marker (capture, start and end-by time). 114 never reads it; it stays on the phone, unused.
3. **Celebration length.** Teams set to Short or Long carry `celebration_length` on `users/{uid}/game_day_autopilot/{team}`. 114 ignores it and plays today's lengths. 114 writes team docs with `update()`, so the field survives for a later 115. An extra point celebrates again on 114.
4. **Lumina.** On 114, team, holiday and multi-night looks light channel 1 only again on multi-channel homes, and the card says "All Zones" again.
5. **Effect names** go back to the old labels (fx 12 reads "Theater Chase"). The looks do not change.
6. **`debug_errors`.** Records from 115 carry `app_version`; 114's do not. Both read fine.

**Tester text (return to 114):**
> Build 115 has been withdrawn. Open TestFlight → Nex-Gen Lumina → Previous Builds → install 2.5.10 (114). Your schedules, teams, designs and roofline stay. A few things go back to how they were: Lumina may change only one of your channels for a team look, My Favorites can fill with patterns you use often again, and celebrations play their standard length. If you see anything wrong after switching, tell us the date and time.

### +114 — build-114 tagged 2026-10-02 (Codemagic build number: pending) — roofline (+113), Game Day/ladder (+114) and the design-card fix (+115 bug 2) in ONE build

| item | value |
|---|---|
| Tag | `build-114` = `18ac60b` (the `--no-ff` merge of `fix/114-gameday-app` @ `a1e7d74` into `release/store-submission-consolidated`; the bump 2.5.10+114 rides on the branch as `f582a25`; this row lands after, outside the tag) |
| Base | `a35e30e` (= `build-112` + its ledger row) |
| One build, three packages | **+113 roofline**: `3d2c1bd`, `fb975c1` from `fix/113-roofline-segments`, merged into the branch as `7ff431b`. Its bump `db05af1` (2.5.10+113) was DROPPED, so **113 is never built or shipped**: no iOS build 113, no Android versionCode 113. **+114 Game Day step C + ladder correctness**: `be7199f`..`3f82e10`. **+115 bug 2 (design card) and the multi-channel audit**: `845f2de`, `1057421` from `fix/115-multichannel-and-design-card`, merged into the branch as `a1e7d74`. 115 carries no bump, so there is no 115 version either. |
| Contents — roofline (+113) | Sections merge/delete. Unique section ids `ch{n}_at{start}`. Live Trace delete. Strip-first channel length (#133, a behaviour change). Walkthrough sections list with merge-delete, Undo and Start over. Segment Setup gets a channel picker and merge-delete. Clean-up with backup: `segments_backup*` on the pixelMap channel doc, carried forward by `savePixelMap`. `scripts/pixelmap_cleanup_dry_run.js` is read-only without `--confirm` and was never run (`3d2c1bd`). Segment Setup is installer-only; Design Studio "Roofline setup" opens the walkthrough (`fb975c1`). Debt #130–#133 done, #134–#137 filed. |
| Contents — Game Day + ladder (+114) | Base look Lumina Blue/Solid, written but never asserted (`be7199f`). Healer publishes `base_ladder_restore_lit` / `base_ladder_dark_channels` (`82821d3`). One-time guarded on-connect ladder repair; healer step (e) removed (`38b5397`, hardened in `62a1c76`, `de1eda6`). **The repair writes only on an explicit `connect_repair:"repair"`; otherwise it is a dry run**, and the restore is exact, including OFF (`f3054cf`). The dry-run review record is written once per result, not per connect (`3f82e10`). Repair banner (`cd679c8`). `gameday_server` reader (`dd13a3d`). Served-lease skip + LAN retraction (`a7df640`; tri-state launch fix `eae2ef9`). Engine observe mode (`5e97b10`; launch window `bdc3eff`). Server/Phone/Blocked banner, badge and timeline tag (`7583b00`). alert_sensitivity honoured (`3e721b8`). §5 in-app copy (`e1e72a4`). Debt #143–#150 (`8828dad`; owner notes `85f6b8b`). Bump (`f582a25`). Golden + UTC-safe tests (`6b09c71`, `fb76bb3`). |
| Contents — design card (+115) | **Bug 2 / #152 DONE (`845f2de`):** the Static setup chips (Blocks / Alternating) and the "LEDs per color" row now follow the design card's own state, not the previewed effect. Previewing Chase or Glitter no longer removes them, and tapping a chip returns to Static. Blocks hides the grouping row (fx 83 + pal 5 ignores `grp`); Alternating shows it. The wire is unchanged. Also: a multi-channel segment contract test pinning every app Game Day path on a three-channel controller. Debt #151 (server start payload; a note for the Game Day/functions window, not applied), #153, #154 (lease fallback names no channel) and #155 filed, plus two audits (`1057421`). |
| Gates on `18ac60b` | Carried from the gated branch tip: `git diff --stat fix/114-gameday-app 18ac60b` is EMPTY and both trees are `fb58067`, so the `a1e7d74` results in the next row are the tag's results. PII scan of every added line and commit message `a35e30e..18ac60b` clean. |
| Branch gates (`a1e7d74`, 2026-10-02, after `flutter clean`) | local 3.41.2: analyze 0 / 12 / 355 · 5,075 pass / 37 skip / 0 fail — 3.47.5 `TZ=UTC0`: 0 / 12 / 360 · 5,075 / 37 / 0, lock + yaml restored · test sets 113 roofline 65, 114 Game Day/lease/ladder 228, 115 design card 56 = 349 together, 0 fail · `functions/` `9002c3a` == base · PII scan of `a35e30e..a1e7d74` clean · each package pair shares only `docs/BUGS_AND_DEBT.md` |
| Branch gates (`7ff431b`, before 115, 2026-10-02, after `flutter clean`) | local 3.41.2: analyze 0 / 12 / 355 · 5,019 pass / 37 skip / 0 fail — 3.47.5 `TZ=UTC0`: 0 / 12 / 360 · 5,019 / 37 / 0, lock + yaml restored · combined roofline + Game Day/lease/ladder set 293 / 0 · PII `a35e30e..7ff431b` clean · branch pushed (branch only) |
| Functions | No deploy from this build: the `functions/` tree is `9002c3a`, byte-identical to `a35e30e`. Server steps A+B were deployed separately on 2026-10-02 (the planner publishes `users/{uid}.gameday_server`; only allowlisted accounts are served). Every account the server does not serve reads "not served", which means 112's Game Day behaviour plus the ladder fixes. Server follow-ups: #146/#150 (ESPN slate branch), #151 (Game Day/functions window). |
| Config | None needed at release. `config/base_ladder_repair.connect_repair`: only the exact value `"repair"` writes presets. Absent, unreadable or any other value is a dry run (review record only, once per result). `"off"` and `enabled:false` both mean off. State at tag: the document is ABSENT (read-only check 2026-10-02 19:19Z), so every 114 phone runs the repair as a dry run. |
| Check-run | GitHub check-run `110998457058` "iOS Release" on `18ac60b`: completed / **success** 2026-10-02 19:16:12Z → 19:37:25Z (21 min; opened as `110990784860`, which stays `in_progress` — the result arrived under the new id, as with +109 and +112). Every step OK: Preparing build machine 0:22 · Fetching app sources 0:06 · Installing SDKs 0:54 · keychain/signing 0:05 · **Test and analyze (build gate) 13:05** · Set build number 0:00 · Install CocoaPods 0:17 · Build IPA 4:18 · Dump signed entitlements 0:01 · **Publishing 1:55** · Cleaning up 0:01. |
| iOS build number | pending |
| Android | NOT built (#125). 113 was never built; the next Android artifact must be ≥ versionCode 114. |
| Rollback | below |

**Rollback: what persists if build 114 is expired and testers go back to 112.** Nothing needs cleaning up; 112 either reads or ignores everything below.
1. **Roofline section ids.** Channels marked with the 113 walkthrough keep ids `ch{n}_at{start}`, which 112 reads as ordinary segment ids. Re-marking a channel on 112 brings back 112's id scheme and its duplicate-id bug (#131) for that channel.
2. **`segments_backup`, `segments_backup_at`, `segments_backup_reason`** exist on a pixelMap channel doc only where someone ran Segment Setup's clean-up on 114; the fleet script was never run. 112 never reads them, and 112's full save of that channel DROPS them. If a backup is needed, restore it before any 112 save by copying `segments_backup` back over `segments`.
3. **Segment Setup** is installer-only on 114. On 112, any signed-in user can open it again, with its channel-0 default (#132).
4. **Ladder repair records stay as history; 112 never reads them.**
   - On the controller doc `users/{uid}/controllers/{id}`:
     - `base_ladder_repair`: dry-run review records (`state:"dry_run"`, plan, gate, dark channels). Repair records exist only where `connect_repair:"repair"` was set: `started` with `backup_json`, then `repaired` / `partial` / `failed`, with `restore`.
     - `base_ladder_restore_lit` and `base_ladder_dark_channels`, with their `_at`, `_source`, `_publish_count` and `_previous` stamps.
   - In the phone's local storage: the backup and one-time marker (`base_ladder_backup.v1.<id>`, `base_ladder_connect_repair.v1.<id>`), unused by 112.
5. **Presets.** In dry run, nothing was rewritten. Where a repair ran, the presets stay in Lumina Blue: a lit ladder that 112 accepts without re-saving. The old bodies are in `backup_json`. Presets that 114's schedule sync created were made in Lumina Blue, and 112 keeps them.
6. **Design card (+115).** Nothing is stored: #152 is display-only and the wire is byte-identical. On 112, previewing another effect hides the Static setup chips again, and the grouping row shows under Blocks.
7. **Game Day.**
   - A lease that 114 retracted for a served night is re-armed by 112 only when its sweep promotes that night again (home Wi-Fi, app open, inside 48 h). The server still fires served nights.
   - 112 goes back to `allEvents`, so there are more celebrations.
   - 112 shows the old gate banner, and its healer step (e) returns.
   - `gameday_server` is server-owned and untouched.

**Tester text (return to 112):**
> Build 114 has been withdrawn. Open TestFlight → Nex-Gen Lumina → Previous Builds → install 2.5.10 (112). Your schedules, teams, designs and roofline stay. A few things go back to how they were: Segment Setup opens for everyone again, the Blocks / Alternating choice on a design card disappears again while you preview another effect, Game Day no longer says whether it runs from our servers or this phone, and score celebrations go back to celebrating every score. If you see anything wrong after switching, tell us the date and time.

### +112 — build-112 tagged 2026-10-01 (Codemagic build number: pending)

| item | value |
|---|---|
| Tag | `build-112` = `1035425` (the bump commit; this row lands after, outside the tag) |
| Base | `a87f725` (= `79098d5` + the docs branch `docs/build-111-smoke-debt-2026-10-01`, #121–#127 filed) |
| Contents | the +112 "specific-day scheduling" package, merged `2a0e29f` from `fix/112-dated-scheduling` (`fec255c`..`6b9b6d5`): dated entries carry a WLED payload through the `calendar_entry_payload` sidecar older builds leave alone (`fec255c`); off-LAN sync writes nothing and a deferred lease re-arms on the next LAN sweep, #123 (`fd9f59b`); multi-night phrases detected and one gate decides recurring, #122 (`78fd273`); both Lumina paths write dated nights unless asked to repeat, Game Day holds its date at the write, #121 + Policy B (`d635780`); "Just this day" in the "+" editor and an add action on every day sheet, #124 (`16215ed`); debt `4305de5` (#121–#124, #127 done; #128, #129 filed); sun-time tests compare the instant (`6b9b6d5`); bump 2.5.10+112 (pubspec + `lib/app_version.dart`). Code tree == the branch tip byte-for-byte (`git diff --stat 6b9b6d5 1035425 -- . ':(exclude)docs'` empty apart from the bump). |
| Gates, local SDK (3.41.2) on `1035425` after `flutter clean` | analyze 0 err / 12 baseline warnings / 355 infos · Flutter 4,762 pass / 38 skip / 0 fail |
| Gates, Codemagic SDK (3.47.5 / Dart 3.13.4, `TZ=UTC0`) on `1035425` after `flutter clean`, from the COMMITTED lock | analyze 0 err / 12 warnings / 360 infos (identical to the +111 gate) · Flutter 4,762 pass / 38 skip / 0 fail · lock + yaml restored, tree clean · PII scan of every message and added line `79098d5..1035425` clean |
| Functions | no deploy: `functions/` byte-identical to the 2026-09-30 deploy `8b3bcdf` (`git diff 8b3bcdf 1035425 -- functions/` empty). No config, rules or functions touched. |
| Check-run | GitHub check-run `110503647374` "iOS Release" on `1035425`: completed / **success** 2026-10-01 17:07:13Z → 17:48:45Z (41 min; first surfaced on the commits endpoint as `110493587413`, the result arrived under the new id — see the standing note). Every step OK: Preparing build machine 0:35 · Fetching app sources 0:08 · Installing SDKs 1:13 · keychain/signing 0:08 · **Test and analyze (build gate) 15:00** · Set build number 0:01 · Install CocoaPods 0:22 · **Build IPA 5:32** · Dump signed entitlements 0:01 · **Publishing 1:20** · Cleaning up. Polled unauthenticated (`gh` is not installed on this PC): `scratchpad/poll_checkrun.sh` + `cr_steps.js`. |
| iOS build number | pending (`PROJECT_BUILD_NUMBER`) |
| Android | NOT built — #125 (Flutter 3.47.5 needs Gradle ≥ 8.14, wrapper pinned 8.12). Next Android artifact must be ≥ versionCode 112. |
| Gotcha recorded | running the 3.47.5 tests in a worktree whose `.dart_tool`/`build` were produced by 3.41.2 throws `Asset 'shaders/ink_sparkle.frag' … Runtime stages buffer failed verification` in the first widget test of ~46 files — `flutter clean` before each SDK's gate (convention 5 now says so in practice). |
| Rollback | **What persists if 112 is expired.** (1) Dated entries written by 112 — the customer's own ("Just this day": type user, no tag) and Lumina's (type user, `sourceTag lumina_ai`) — stay in `users/{uid}.calendar_entries`; builds 109–111 read them as ordinary dated entries (the inline `wledPayload` key is ignored, never thrown on) and their lease renders the entry colour as a solid; 111's next calendar save drops the inline key. (2) The `calendar_entry_payload` sidecar field stays on the user doc untouched (109–111 never read or write it) and is harmless; a later 112+ read restores the look from it as long as the row's name + colour still match. (3) Nothing is written to any controller by the rollback; a night 112 armed on the LAN keeps its lease preset (26–41) and timer until it expires or the sweep clears it, exactly as 111 would handle its own. (4) Recurring items are unchanged in shape. No data cleanup is needed; `scripts/_lumina_ai_entries.js` (main checkout, untracked) now LISTS payload-carrying dated user entries in its dry run and never deletes them. **Tester text:** "Open TestFlight → Nex-Gen Lumina → Previous Builds → install 2.5.10 (111). Your schedules and nights stay; a one-night look saved on 112 shows as a solid colour on 111 until you move back to 112." |

### +111 — build-111 tagged 2026-09-30 (Codemagic build number: pending)

| item | value |
|---|---|
| Tag | `build-111` = `aec40f5` (the bump commit; this row lands after, outside the tag) |
| Base | `2c895ed` (= the +110 tree) |
| Contents | everything in +110, plus `e4399d4` (sunset test compares the UTC instant), `ce02d50` (two Flutter 3.47 lint rules silenced inline, behaviour unchanged), `7b7dc79` (walkthrough marks list gets its own `Material`; Flutter 3.47 debug assertion), and the docs/gitignore commits since +110: `0c983b5` (+110 row), `92e0e32` (ignore the Lumina-entries cleanup script and `/backups/`), `54730a1` (`#119`), `ff0132b` (`#120`); bump 2.5.10+111 (pubspec + `lib/app_version.dart`) |
| Why a new tag | build-110 failed Codemagic's gate on tests that were green here: this PC ran Flutter 3.41.2 in Central time, Codemagic runs stable 3.47.5 on a UTC Mac. Convention 5 below is the standing answer. |
| Gates, local SDK (3.41.2) | analyze 0 err / 12 baseline warnings · Flutter 4,605 pass / 38 skip / 0 fail · functions unit 618/618 · emulator 203/206 (three pre-existing failures, `#119` + `#120`) |
| Gates, Codemagic SDK (3.47.5 / Dart 3.13.4, `TZ=UTC0`) on `aec40f5` from the COMMITTED lock | `pub get` resolves (three SDK-driven transitive bumps, identical on every run) · analyze 0 err / 12 warnings / 360 infos (committed `analysis_options.yaml` gates identically to the tool-migrated one) · Flutter 4,605 pass / 38 skip / 0 fail · PII scan of every commit since `2c895ed` clean · tree clean after restoring the two toolchain rewrites |
| Functions | no deploy: `functions/` byte-identical to the 2026-09-30 deploy `8b3bcdf` |
| iOS build number | pending (`PROJECT_BUILD_NUMBER`) |
| Android artifact | Built 2026-09-30 17:09–17:13 CDT from `e6280c8` (= `aec40f5` + docs-only commits; `git diff --stat aec40f5 e6280c8 -- . ':(exclude)docs'` empty) with the LOCAL Flutter 3.41.2 SDK: `app-release.aab`, **70,564,664 bytes**, sha256 `70abc5a995f850bb79285de2372c73a23b2bb960ce2be3a6f6204e41593139e5`, Gradle `bundleRelease` 251.9 s, `--obfuscate --split-debug-info`. Baked `android:versionCode="111"` / `versionName="2.5.10"` (merged manifest). Signer read from the artifact: `CN=Tyler Honeycutt, OU=Nex-Gen LED LLC`, `jar verified`. Keystore by path (`CM_KEYSTORE_PATH` into the main repo, no copy); `google-services.json` byte-identical to main; guard passed. **NOT uploaded** — versionCode 111 is burned the moment it is. |
| Artifact location | `C:\Flutter Projects\lumina-b111-artifacts\lumina-2.5.10+111-aec40f5.aab`, symbols in `...\debug-info-android\` (arm, arm64, x64), `SHA256.txt` alongside (re-verified `OK` after copy). `.android-versioncode-state` = 111 in the worktree and the main repo. |
| Why 3.41.2 for Android | Flutter 3.47.5's Gradle plugin refuses Gradle < 8.14 ("Your project's Gradle version (8.12.0) is lower than Flutter's minimum supported version of 8.14.0") and its migrator rewrites `android/gradle.properties` (`android.builtInKotlin=false`, `android.newDsl=false`). Meeting it is a tracked-file change to the wrapper (8.12 → 8.14) and a re-check of AGP 8.7.3 / Kotlin 2.1.0, i.e. a new bump + tag, not build-111. Every prior AAB on this machine was built with the local SDK; the tagged tree passed every gate under both. Rewrites restored; tree clean. |

### +110 — build-110 tagged 2026-09-30 (Codemagic build number: pending)

| item | value |
|---|---|
| Tag | `build-110` = `2c895ed` (the bump commit; this row lands after, outside the tag) |
| Base | `9e5376a` (release after package E2) |
| Contents | relay-without-bridge app half `d838f75` + tests `0269282` + `#118` `b66fe43`; +110 E2 follow-ups D1–D6 and Policy B (`f4385cd`..`dcc639c`); bridge-audit ledger `#109`–`#116` `8b27bca`; bump 2.5.10+110 (pubspec + `lib/app_version.dart`) |
| Functions | no deploy: `functions/` byte-identical to the 2026-09-30 deploy `8b3bcdf` |
| Gates | analyze 0 err / 12 baseline warnings · Flutter 4,605 pass / 38 skip / 0 fail · functions unit 618/618 · emulator 203/206, three failures identical on `9e5376a` (commercialRules cross-dealer DENIED ×2 = rules gap, filed `#119`; two `beforeEach(wipe)` 5 s hook timeouts; healer suite needs the README Auth-emulator config) · PII scan clean · tree clean |
| Code tree | identical to local `bench/110-combined` `1d3105d` except `docs/BUGS_AND_DEBT.md` |
| iOS build number | pending (`PROJECT_BUILD_NUMBER`) · Android not built |
| Pushed | release `9e5376a..2c895ed` and tag `build-110`, 2026-09-30 ~12:15 CDT; authorised by the owner with the emulator failures documented above |
| Outcome | Codemagic gate failed (sunset test assumed local clock face); superseded by +111 |

### FUNCTIONS DEPLOY — relay eligibility (no relay command without a paired bridge) — 2026-09-30

| item | value |
|---|---|
| Deployed | 2026-09-30 14:17–14:21 UTC, from `fix/relay-without-bridge` at `0269282` (working tree clean; functions commit `8b3bcdf`, app commit `d838f75`) |
| Functions | `executeWledCommand`, `sweepExpiredCommands`, `probeControllerHealth`, `collectControllerHealth` — `--only` those four, nothing else touched |
| Base | `9e5376a` (release/store-submission-consolidated after package E2). `9a08062..9e5376a` changed nothing under `functions/` |
| Previous live version | the 2026-08-19 nodejs22 full deploy, `a836a3e`; the four functions' load sets were byte-identical to `9e5376a` apart from this change |
| Read back | `updateTime` 14:20:58–14:21:00Z on all four; the live `executeWledCommand` source zip's `index.js` is byte-identical to the branch's, and `lib/relayEligibility.js` (`no_bridge_paired`), `lib/sweepExpiredCommands.js`, `lib/probeControllerHealth.js`, `lib/collectControllerHealth.js` each carry the change (grep-verified, per the "delivery is not content" rule) |
| App half | NOT shipped. `d838f75` is on the branch only — no version bump, no tag, no merge to release (bench run pending). Build-109 clients benefit anyway: a bridge-less account's relay command now resolves `failed` in ~1 s instead of `timeout` after 45 s |
| Pre-deploy checks | fleet scan: 0 accounts with a fresh heartbeat or a completed bridge-mode command in 7 d without a paired registry row, 0 mid-pairing rows; predicate resolved every paired bridge (13/13) as paired against production; pairing wizard's untargeted ping proven exempt (emulator) |
| Tests | functions unit 618/618; emulator suite 13/13; app full suite 4,521 pass / 38 skip / 0 fail; analyzer 0 errors, 12 warnings (baseline) |
| Behaviour change | bridge-mode command for a uid with no `bridge_registry` row paired to it → `status: failed`, `error: no_bridge_paired` at create time; sweeper text distinguishes "no bridge paired" from "bridge offline"; daily probe skips unpaired and `monitoring_exclude: true` accounts; collector honours the flag. Paired accounts, webhook mode and the wizard ping are unchanged |
| Post-deploy | 15-minute log watch of `executeWledCommand` and a Firestore read of every `no_bridge_paired` verdict (see the session report); `monitoring_exclude: true` set on the reviewer demo account and the bench test account, audit JSON in the private memory tree |
| Hazard | the separate voice-integration repo also exports `executeWledCommand` (nodejs20) to this project; a functions deploy from there would silently revert the fail-fast |

### FUNCTIONS RUNTIME nodejs20 -> nodejs22 — DEPLOYED AND READ BACK 2026-08-19

**Deployed SHA `a836a3e`, which IS `origin/main`.** Node.js 20 was deprecated
2026-04-30 and is **decommissioned 2026-10-30**, after which this project could not
have deployed functions at all. Moved before that became an outage rather than after.

| item | before | after |
|---|---|---|
| `firebase.json` runtime | nodejs20 | **nodejs22** |
| `engines.node` | "20" | **"22"** |
| firebase-functions | ^7.0.3 | **^7.3.2** |
| @types/node | ^20.11.0 | **^22.20.1** |
| firebase-admin | ^13.6.0 | **UNCHANGED** (13.10.0) |
| typescript | 5.9.3 | **UNCHANGED** |
| deployed function count | 46 | **45** (one orphan deleted) |

**#93 — THE PREDEPLOY HOOK, AND IT WAS PROVEN ABLE TO FAIL BEFORE IT WAS TRUSTED**
(`a8fd7d2`). `firebase deploy` uploaded whatever `functions/lib/` happened to hold;
nothing tied that directory to `src/`. Now `predeploy: ["npm --prefix functions run
build"]` runs `tsc` exit-checked on every deploy. **Not** the `$RESOURCE_DIR` template
— firebase spawns predeploy through `cmd.exe` here, where `$VAR` does not expand.

The proof, not the config line, was the deliverable. With a deliberate TS2322 planted:
`Error: functions predeploy error: Command terminated with non-zero exit code 2`,
exit 1, **stopped AT predeploy — never reached "preparing functions directory for
uploading"**. Restored: `+ functions: Finished running predeploy script.` -> `Dry run
complete!`, exit 0. Both runs `--dry-run`, so the refusal cost production nothing.

⚠️ **`noEmitOnError` is NOT set, and the broken artifact DID land in `lib/`.** tsc
emitted `lib/_predeploy_proof.js` while failing. The deploy was blocked by the **exit
code alone**, not by tsc withholding output. The hook makes bad output unshippable; it
does not make `lib/` self-consistent. Setting the flag trades broken-fresh for
stale-working — a different failure mode, not a better one. Left as a deliberate call.

**#94 — CLOSED. firebase-admin was deliberately LEFT BEHIND, and that is the decision.**
v14 was attempted first as the obvious companion and measured: **183 compile errors
across 31 backend files** — it removes the namespaced API (`admin.firestore()`,
`admin.auth()`, `admin.firestore.FieldValue`, every `admin.firestore.*` type position).
It is **not required**: v13 declares `engines: node >=18` and runs on nodejs22
unchanged. Taking it would have rewritten every backend function on the same night as a
45-function production deploy, where a regression could not be attributed to either
change. Filed **#106 (P2)** with the census; it must land **solo**. The 23 TS7006s are
the real work — those implicit `any`s were inferred FROM the namespaced types and now
need signatures written by hand, where a wrong one type-checks while changing what the
code accepts.

**THE ORPHAN, and it blocked the first deploy.** `firebase deploy` aborted exit 1:
`processLuminaCommand` was deployed but absent from source, and deletion cannot proceed
non-interactively. **Nothing was deployed on that run** — no partial state. It was dead:
removed from source in `c007325` (2026-07-09), whose own commit message reads *"next
`firebase deploy --only functions` will prompt to delete processLuminaCommand -- answer
yes for that function only"*. Zero callers in `lib/` or `esp32-bridge/`. Deleted, then
redeployed. **46 deployed = 45 real + 1 orphan** — which is exactly why the expected
count was 45.

**VERIFICATION — READBACKS, NEVER EXIT CODES:**

- **(a) RUNTIME.** `firebase functions:list`: **45/45 `nodejs22`**, zero stragglers,
  `processLuminaCommand` absent.
- **(b) SHA ANCESTRY.** Deployed `a836a3e` == `origin/main`; `18b61c9` is an ancestor.
  Working tree clean at deploy time — nothing uncommitted in `functions/`.
- **(c) CONTENT — a deploy proves delivery, never content.** Two independent proofs:
  the #78 marker (`ledCount: null` present, stale `ledCount: 300` **absent**) AND
  `lib/` **byte-identical to a fresh compile** of the committed src (sha256 over all
  `lib/**/*.js` unchanged across a rebuild). The chain `src@a836a3e -> lib/ -> uploaded`
  is closed.

**POST-DEPLOY SMOKE — all readback-verified:**

- **Remote command end-to-end, to the bench.** Forced `probeControllerHealth`:
  `controllers=15 written=8 skipped={"backoff_weekly":7} errors=0`. `executeWledCommand`
  fired on doc-create and routed to **ESP32 Bridge Mode** (`type: getInfo`). Command
  `fire_health_192_168_1_150_1787104515` -> **status `completed`**, `controllerIp
  192.168.1.150`, no error, **completed 6 s after write** (01:55:15 -> 01:55:21), result
  carrying live WLED info (`ver,vid,cn,release,leds,...`). Health record:
  `lastProbeOutcome: completed`, `consecutiveFailures: 0`, **WLED 0.15.1 / 290 LEDs** —
  the pinned firmware and the known seg0 span. Doc -> bridge -> controller -> readback.
- **`collectControllerHealth` tick completing.** `{"controllers":15,"probed":8,
  "missing":7,"seeded":0,"written":15}` — the pre-deploy baseline exactly.
- **`joinNeighborhood` answering, WITHOUT joining.** HTTP **401** in **0.44 s** with the
  function's OWN message `"Sign-in required to join a crew."` / `UNAUTHENTICATED` — not a
  generic platform 401, so the module graph loaded and the handler ran. The auth guard is
  the first statement, before any join logic. `/neighborhoods` re-read after: **0 docs,
  still empty.** The street test is undisturbed.

⚠️ **A FORCED OFF-CYCLE COLLECT READS `probed:0` AND IT IS NOT A REGRESSION.** The first
forced tick returned `probed:0, missing:15` against a baseline of `probed:8`. `missing`
means *no probe document to fold*: `probeControllerHealth` runs **09:15 UTC** and
`collectControllerHealth` **09:30** folds what it wrote, so a collect with no preceding
probe has nothing to classify — and the `alreadyFolded` idempotence guard re-classifies
already-folded probes as missing too. Running probe-then-collect restored `probed:8`.
Recorded so it is never diagnosed as a runtime fault.

**`noEmitOnError` — FINDING CLOSED 2026-08-19.** The #93 entry left this open as
a deliberate call: the flag trades broken-fresh output for stale-working output,
which is a different failure mode rather than a strictly better one. **Ruled:
set it.** The asymmetry is in the DEFENDERS, not the failure modes. Stale-working
`lib/` now has two — the predeploy hook rebuilds on every deploy, and the 3c
byte-comparison against a fresh compile catches it — while broken-fresh has
none: a `lib/` holding half-emitted output from a failed compile is invisible to
everything that reads it locally. **Consistency beats freshness when the
inconsistency is invisible.**

**Verified, same standard as the hook.** A deliberate `TS2322` planted in a new
`src/_noemit_proof.ts`, AND a valid `export const NOEMIT_PROOF_MARKER` appended
to the real `src/fireJobs.ts` — so the proof covers the case the ruling is
actually about, a half-emitted directory, not merely the bad file. Build exit 1,
`error TS2322`, and `lib/` measured before and after:

| measure | before | after failed build |
|---|---|---|
| sha256 over all `lib/**/*.js` + `*.d.ts` | `f72b87b2…5e00` | **`f72b87b2…5e00`** |
| file count | 144 | **144** |
| newest mtime | `1787107128.22` | **`1787107128.22`** |

`lib/_noemit_proof.js` **ABSENT** — under the old config the identical input
emitted it. And `NOEMIT_PROOF_MARKER` appears **0** times in `lib/fireJobs.js`:
the VALID change was withheld too. That is the whole point — tsc now emits all
or nothing, so a failed compile can no longer leave a directory that is part-new
and part-old with nothing to reveal it. Restored, rebuilt, hash back to
`f72b87b2…5e00` and 144 files.

**#98 END-TO-END SMOKE — DEFERRED BY DESIGN, not owed.** `teardownTeamFires` is
deployed and unit-proven (10 tests; naive prefix fails exactly the collision
test, `delete()` fails 3 including "NEVER deletes"), but it has not been driven
against a real planner-minted job: there were **0 scheduled `fire_jobs`
fleetwide** at deploy time, so any smoke tonight would have had to fabricate the
document under test. **Ruled: wait for Thursday's paired-cycle session.** The
re-armed planner mints real `scheduled` rows on the bench uid, and deleting a
test team config then exercises the `onDocumentDeleted` teardown against genuine
planner output — a simulator must fail everywhere the real component fails, or
its passes are void. The fabricated-doc version is the **fallback only** if
Thursday's cycle is descoped.

**STANDING STATE INTO THURSDAY:** `write_jobs` **false** — not re-armed, and it
stays that way until that deliberate session. `nfl_chiefs` is `enabled:true`, so
re-arming from known state is a decision to make rather than a default to
inherit. Order: re-arm deliberately → full paired start/end on the bench →
#98 teardown live → gate decision for the Greece window.

**ROLLBACK:** redeploy from `18b61c9` (pre-#93/#94). That is why the SHA-ancestry check
is a gate and not a formality.

### SUITE BASELINE — authoritative line, corrected 2026-08-18

**Current baseline: `2449 passed · 4 skipped · 0 failed`** — as of `2026-08-18`,
post-#95-item-1, post-orientation-pin, post-capture-replay-coverage. Start every
delta from this number.

**Three movements since the +80 row's `2416 / 3 / 0`, and all are accounted for:**

| | passed | skipped | why |
|---|---|---|---|
| +80 build-time | 2416 | 3 | the row below |
| \+ #95 item 1 tests | **2436** | 3 | +18 `participation_override_test`, +2 header pins |
| \+ ladder test gated | 2435 | 4 | −1 pass, +1 skip — same test, moved |
| \+ orientation pin tests | 2441 | 4 | +6 `geometry_wire_pin_test` — `rev`/`mi` fenced |
| \+ capture-replay coverage | **2449** | **4** | +4 celebration revert, +4 schedule-sync restore |

**CAPTURE-REPLAY IS NOW A NAMED CLASS, and the coverage gap behind the `rev`
leak is closed.** `a356b5f` fenced `rev`/`mi` at the wire but recorded that the
suite went `2441 / 4 / 0` with **zero** geometry assertions on either replay
site — the pin was working and nothing drove the paths that leaked. Both sites
are now driven end-to-end:
`celebration_revert_capture_replay_test.dart` and
`schedule_sync_capture_replay_test.dart`, 4 tests each, asserting the tap point
(pre-strip, fence-independent), the wire (post-strip, look intact, `len` still
exempt) and the real exit (un-stubbed `applyJson`, the pin actually fires).
**Proven able to fail:** with `kGeometryKeys` reverted to `['start', 'stop']`,
6 of the 8 fail; the 2 that hold are the negative controls, which carry no
geometry.

**The census found 5 more instances of the shape and changed no production
code** — `alert_trigger_service`, `sports_alert_service`, `autopilot_scheduler`,
the Neighborhood pre-sync scene (SharedPreferences-durable) and snapshot Scenes
(**Firestore-durable**). All exit through `applyJson`, so all were already
fenced the day they were written. That is the wire-pin bet paying out. **Still
filed:** the two durable sites write geometry into storage that outlives the
session, so a snapshot Scene is a latent debug-build assert whenever it is
applied. Full census: `audit/ORIENTATION_ON_THE_WIRE.md` §6–§7.

**The −1 is not a lost test.** `base_ladder_repair_live_test` was passing
*silently and vacuously* (see below); gating it on `skip: !kRunHw` moves it from
the pass column to the skip column. **Nothing regressed, and no test was
deleted.** Expect `2436 / 3` again — one more pass, one fewer skip — on any run
with `--dart-define=RUN_HW=true`, plus 3 more from `preset_heal_live_test`.

**Why this block exists.** A session reading down this file hit
*"**2164 is the new baseline**"* (in the **+73** section) and did its arithmetic
from there — 250 tests stale. That line is not wrong; it is **dated**, and
nothing marked it as superseded. Ledger rows are historical records, so the
"current" baseline must live in exactly one place or the newest reader finds
the oldest number. This is that place.

| build | passed | skipped | failed |
|---|---|---|---|
| +72 | 2160 | 3 | 1 |
| +73 | 2164 | 3 | 1 |
| +79 | 2382 | 3 | 0 |
| **+80** | **2416** | **3** | **0** |

**The 4 skips are fully accounted for, and the count is now the signal.** All 4
are `skip: !kRunHw` (`RUN_HW=false` by default): 3 in
`test/hardware/preset_heal_live_test.dart` and 1 in
`test/hardware/base_ladder_repair_live_test.dart`. **Nothing else in the tree
carries a `skip:`, so any other number is a real finding** — a 5th skip is a
test someone quietly disabled.

**`base_ladder_repair_live_test`: the "pre-existing hardware red" note in the
+72/+73 rows is STALE, and until 2026-08-18 the test was worse than red — it
was a test that could not fail.** What was believed, and what was true:

1. **Its header claimed the `hardware` tag excluded it from the default suite.**
   There is **no `dart_test.yaml`** in this repo, so `@Tags(['hardware'])` acts
   on nothing. **It ran in every default `flutter test`.**
2. **It self-guarded with `if (!reachable) return;`** — an early return, which
   the runner reports as a **PASS**, not a skip. On a machine that could not see
   the bench it could not fail; on one that could, it wrote to the live rig.
3. **⚠️ On THIS machine it was not inert.** `192.168.1.150` answers
   `/json/state` with HTTP 200 from the dev box, so a plain `flutter test`
   **damaged and repaired preset slot 3 (`NGL Dim`) on the live bench
   controller** — real POSTs, real flash writes. It ran that way **three times
   on 2026-08-18** during the #95 item-1 work, passing each time, so **the
   ladder is left repaired, not damaged**. Re-verify slot 3 before any smoke run
   that depends on the base ladder.

**FIXED 2026-08-18** — gated on `skip: !kRunHw`, the proven in-tree mechanism,
and the reachability probe is now a hard `expect` **inside** the body: a run
explicitly requested with `RUN_HW=true` against a missing bench now FAILS, which
is the thing the operator needs told. `@Tags(['hardware'])` is kept as correct
intent — it starts working the day a `dart_test.yaml` lands — but is never again
the guard. **A plain `flutter test` no longer touches hardware.**

**Filed, not fixed:** `test/features/ai/lumina_security_test.dart:19` claims its
end-to-end tests "are marked `@Tags(['integration'])`". **No test in that file
carries any annotation** — the header describes a convention that was never
applied. Not the same one-line shape (those want a Firebase emulator, not a
LAN), and nothing there opens a socket, so it is a stale comment rather than a
live hazard. Worth a pass when someone next touches that file.

**Sweep, so this class is closed rather than spot-fixed:** `test/` was checked
for every other instance — `@Tags` (2 hits: this file, and the stale comment
above), real socket construction (`HttpClient()` / `Socket.connect` /
`RawDatagramSocket` / `http.Client()` — **1 hit, this file**), and
early-return-on-unreachable (**1 hit, this file**). Every other test naming
`192.168.x.x` uses it as a mock string. **No other live-hardware test exists in
the tree.**

### BENCH RIG FACTS — corrections standing as of 2026-08-18

**1. THE BENCH CONTROLLER IS THE ETHERNET BUILD. `wifi.ap:true` IS NOT AN
OUTAGE.** Two notes — one from earlier on 2026-08-18, one from the overnight
session — read `ap:true` with an empty `bssid` as an AP-fallback event, i.e. as
evidence the controller had lost connectivity. **Both are WRONG and are
superseded by this line.** The rig is wired via a mesh node; `ap:true` with an
empty `bssid` is simply the **idle radio** on a controller that is not using
Wi-Fi for its uplink. Nothing was falling back, and no outage occurred.

Any future reading of `ap:true` on this rig must be interpreted against the
Ethernet uplink before it is called a fault. *(The two superseded notes could
not be located in the tracked tree — not in this ledger, `BUGS_AND_DEBT.md`,
`audit/` or `docs/`. If they live in a session log or scratch file, annotate
them there and point at this line.)*

**2. THE ARMED SUNRISE TIMER IN FLASH IS BENIGN RESIDUE — LEAVE IT.** The
controller carries an armed sunrise timer (`macro:2` = **NGL Off**, `dow:127`).
It is **Game-Day-era residue**: it turns the strip **off** at dawn, which is the
desired end state anyway. Noted so a future audit does not read it as a live
schedule or "repair" it. **Do not remove it** without a reason beyond tidiness.

### DISK CLEANUP 2026-08-18 — build worktrees retired, symbols preserved

**Fleet state at time of cleanup:** Play closed track and TestFlight both serve
**build 79** (iOS 310). **+77 was never distributed on either platform.** Nothing
removed below backs a build any user can currently be running.

**ARCHIVED FIRST, verified before anything was deleted.** Seven symbol sets
copied to `debug-info-archive/{version}+{code}/` (gitignored at `.gitignore:203`,
deliberately outside `build/` so `flutter clean` cannot reach it). Flat
`.symbols` layout, matching the existing `2.3.0+15`/`+16` convention:

| Archive path | Files | Bytes |
|---|---|---|
| `2.5.10+74/` | 3 | 22,067,948 |
| `2.5.10+75/` | 3 | 22,080,184 |
| `2.5.10+76/` | 3 | 22,110,908 |
| `2.5.10+77/` | 3 | 22,127,600 |
| `2.5.10+78/` | 3 | 22,183,664 |
| `2.5.10+unlabelled-0811/` | 3 | 22,263,632 |
| `2.5.10+54/` | 3 | 21,994,892 |

Every set verified by file count, total bytes, **and** byte-for-byte `cmp`
against its source before the corresponding worktree was touched. +78 archived
as insurance despite being withdrawn pre-distribution — iOS 308 exists on ASC.

**REMOVED:**

- Build worktrees `lumina-b74` … `lumina-b78` (all five clean; all five detached
  HEADs confirmed ancestors of `main`, so no unique commits were lost).
- The stale scratchpad worktree `…/6cbcf28d-…/scratchpad/rebase-wt`. Its HEAD
  `3dcab54` was **not** an ancestor of main — but `git patch-id` proved both its
  commits byte-identical to commits already on `main` (`bcf6ea3`) and on the
  pushed branch `fix/neighborhood-join-membership` (`315b400`/`ab00f35`), and
  carried forward in the kept `lumina-r75`. Nothing unique was lost.
- Stale `build/` in the five kept feature worktrees (`lumina-sunrise-off`,
  `lumina-gameday`, `lumina-p0-3`, `lumina-r75`, `lumina-f3`) — worktrees
  themselves retained and verified clean afterward.
- `submission_artifacts/` — 3× v2.3.0 AABs from May 2026, superseded; this
  ledger records their distribution history.

**KEPT:** `lumina-b79` (current build), `lumina-b80` (build in flight at cleanup
time), and all seven feature worktrees.

**Reclaimed: ~8.97 GB.**

**GOTCHA worth keeping — `git worktree remove` fails on Windows MAX_PATH.** All
five removes died with `Filename too long` against the deep `build/`
intermediates, **but git had already unlinked the worktree admin data before
failing** — leaving the trees deregistered from `git worktree list` while the
directories survived on disk. Recovery is just deleting the orphaned folders;
`rm -rf` clears the long paths git itself could not. If a worktree vanishes from
the list but its folder remains, this is why: it is a half-completed remove, not
a corrupted repo.

**DEFERRED, not skipped:** `flutter clean` in the main repo and the
`~/.gradle/caches` wipe were both held — the +80 release build was actively
writing when the cleanup ran, and a Gradle cache wipe mid-build would burn
versionCode 80. Run both once +80 lands. Pub cache (`%LOCALAPPDATA%\Pub\Cache`)
is a deliberate keep.

### +79 GEOMETRY INCIDENT — CLOSED 2026-08-18

**Reported as:** a design apply on the +79 field build destroyed a controller's
segment layout — post-apply `/json/state` showed ONE segment spanning 0-290,
seg 1 deleted with its `rev:true`, seg 0 re-bound 0-128 → 0-290.

**ROOT CAUSE: a power-cycle plus `bootps:0`. Not a software geometry write.**
Software attribution is **ruled out**, not merely unproven — both candidate
paths are dead or unreachable on +79:

- The **custom-effects catalog** (the leading hypothesis, and the only builder
  family whose output matches the observed shape byte-for-byte) is behind **two
  independent gates**: `isCustomEffect` is hardcoded `false`, and
  `LuminaEffectController._isRunning` is never assigned `true`. Nothing can
  route to it. See **#103**.
- Every **live** apply path was traced to a fence that holds on +79 —
  `applyChannelFilter` (#89) strips bounds, `buildChannelPowerPayload` (#95)
  emits id-only segs, the seven design builders (#76) are clean.

The collapse is the documented reboot behaviour: seg 0 spans the strip and
there is no seg 1 until a preset reloads. With `bootps:0` no preset reloaded,
so nothing restored the layout — and, as below, nothing was ever going to.

**THE FALSE ALARM FOUND A REAL CLASS.** The reported cause was wrong and the
investigation was still worth every hour of it: chasing a geometry write that
had not happened turned up a geometry *repairer* that could not fire, four
under-counted emitter censuses, and a catalog of dead builders that would have
re-armed the whole class the day anyone flipped one boolean. A wrong hypothesis
that is investigated properly is not a wasted investigation.

**FIXES LANDED**

| SHA | What |
|---|---|
| `23a00c1` | **Chokepoint geometry pin at both wire exits.** Debug: assert. Release: strip + log. Provisioning gets a separate DOOR (`applyGeometryJson`), not a flag. Fences `applyToDevice`'s bypass, the custom effects, `_postUpdate` and the relay by construction. |
| `e5c39c8` | **Connect-time segment-shape check** (healer step (d.5)), ordered before the preset heal. Heal-only-broken; stands aside on ignorance; readback-gated. Bounds only. |

**LESSONS RECORDED**

1. *A census of builders is a list maintained by hand; a pin at the single exit
   cannot under-count.* Four censuses (#76 → #88 → #89 → #95) each missed a
   member of the same family.
2. *Repair machinery reachable only as a side-effect of an unrelated trigger is
   not repair machinery.* See the entry below.
3. *Dead code that states geometry is a loaded gun pointed at whoever re-enables
   it.* Hence #103's standing constraint, recorded in the source file itself.

**STILL OPEN:** the hang-point trace (the app must DEGRADE, never freeze, on
shape mismatch — the connect-time check shrinks the window, it does not remove
it), then smokes and the cut.

### PRE-DISTRIBUTION SMOKE SET (a)–(d2) — standard from +80

The full set in one place. **Every one is run on the TAG BUILD installed on
hardware, and every result cites the readback** — `curl /json/state` (or
`/json/cfg`) output pasted, not summarised. "Verified" with no readback is not
verified.

(a)–(c) are the +79 set, carried forward verbatim. (d1)–(d2) are new at +80 and
exist because +79's set passed on a rig whose geometry happened to be intact.

**(a) rev-survival.** Design apply, then `ps=1`, then `ps=2`. After each:

- both segments present
- bounds `seg0[0,128) len=128` and `seg1[128,290) len=162` **unmoved**
- `seg1 rev:true` **standing**
- geometry diff **empty**

**(b) single-channel apply.** Target `seg0`, exclude `seg1`. The #67 contract
verbatim:

- `seg1` goes **`on:false` and NOT ONE OTHER FIELD MOVES** — `fx pal sx ix col
  grp spc` all unchanged
- bounds intact, `rev:true` intact
- **no true geometry written anywhere**

> **Method note, recorded because it produced a false FAIL on a passing device.**
> The first +79 scoring pass failed because the script **assumed** which segment
> was targeted. The device resolves it — `on:true` marks the targeted seg — and
> the labels were then confirmed by Tyler (front of the home = `seg0`; "bench
> ch1" is the roofline zone name on `seg1`). **Never assume the mapping; read it
> from the device.** Same failure mode as reading `seg[0]` as the design seg
> (#89's `firstDesignSeg`).

**(c) tap-to-wake — THE ONE THAT GATES THE SHIP.** With `seg1` **dark AND
non-participating** (the combination that was unrecoverable on +78), tap its
power icon:

- it **wakes**: `on false → true`
- the wake writes **power only** — no `start`/`stop`/`len`/`rev`/`mi`/`of`, no
  design field touched
- `seg0` undisturbed

### SMOKE (d) — GEOMETRY SURVIVAL. Standard pre-distribution from +80.

Two halves; **both** must pass, and the readback must be pasted, not summarised.

**(d1) Boot survival.** Power-cycle the bench → wait for WiFi rejoin → open the
app → read `/json/state`:

- segment **count** == 2
- **bounds** `seg0[0,128)` `seg1[128,290)`
- **`rev`**: seg0 `false`, seg1 **`true`**
- **app control works** — a power toggle lands and reads back

**(d2) Apply with a channel deselected.** Deselect Bench Ch1 → apply the pattern
from the +79 repro → read `/json/state`:

- segment **count still 2** (seg 1 not deleted)
- **bounds unchanged** — seg 0 still `[0,128)`, *not* `0-290`
- **seg 1 `rev` still `true`**
- and the wire log shows no bounds on that apply:

```
adb logcat -d | grep LUMINA_WIRE
```

Expect `bounds=NONE` on the apply's line. A line reading
`bounds=seg[0](id=0):start+stop` is a FAIL even if the geometry happened to
survive — it means a builder is still stating geometry and only the pin saved it.

**Why `rev` is non-negotiable here:** it is the field the recovery path does
*not* restore (#102/+81), so a smoke checking only count and bounds would pass
on a half-repaired rig — the layout would look healed while one channel ran
backwards.

### THE "HEALER" WAS A PSAVE GUARD, NEVER A CONNECT-TIME HEALER — 2026-08-18

Recorded because the machinery looked present and was reported as present. It
was not, and the gap cost ~30 minutes of a destroyed bench layout with the app
connected the whole time.

**The claim that was wrong.** "The healer re-provisions collapsed geometry on
connect." Everyone reading `ControllerDefaultsHealer._reprovisionSegments` and
`evaluateGeometryGate` concluded that, including this session at first.

**What was actually true.** Every geometry-repair call site in the codebase sat
INSIDE a preset-save path:

| Call site | Gate it sat behind |
|---|---|
| `controller_defaults_healer.dart` on-preset heal | `if (broken.isEmpty) return;` — only when an ON-preset was *unsatisfied* |
| `schedule_sync.dart` `psaveIfChanged` | only when a preset needed writing |
| `sunrise_off_service.dart` | a preset save |
| `calendar_entry_lease_manager.dart` | a preset save |

`_expectedShapeFor` was not called until *after* the `broken.isEmpty` early
return, so on a healthy-preset controller **the segment shape was never read at
all**. The healer's own comment says it plainly — *"One extra GET, and only on
the broken path."*

**So the gate was a GUARD ON PSAVE** — "don't bake collapsed geometry into the
base layer" — **not a HEALER OF GEOMETRY.** Prevention, not repair. Geometry
repair had **no trigger of its own**: a controller that booted collapsed but had
healthy presets stayed collapsed indefinitely.

**Closed by the +80 connect-time check** (step (d.5), ordered BEFORE the preset
heal so any psave that does run captures the corrected layout). Heal-only-broken
— a matching layout writes nothing. Stands aside on ignorance (unreadable buses
or unreadable state), gates on disagreement — the same boundary the geometry
gate settled. Readback-gated: a 2xx proves delivery, never content.

**Bounds only.** `rev` restoration is +81: bus `rev` and segment `rev` were
measured to agree on the bench (bus1 `rev=true` / seg1 `rev=true`), so restoring
it is legitimate — but adding `rev` to `SegmentShape` changes the gate's
equality and would start classifying rev-disagreeing devices as drifted, which
is a live behaviour change needing its own bench verification. Approved
principle, recorded verbatim: **"restore what the controller's own buses state;
never assert what only the app believes."**

**The generalisable lesson.** *Repair machinery reachable only as a side-effect
of an unrelated trigger is not repair machinery.* Four censuses under-counted
the geometry EMITTERS (#76 → #88 → #89 → #95); this is the same failure one
level up — the geometry REPAIRER was counted as existing because the function
existed, without anyone asking what calls it.

### GAME DAY TEARDOWN 2026-08-18 — two armed fires retracted, gate rolled back, ghost config removed

Not a build row. A fleet-affecting operational event, recorded here because it
changed `config/gameday_planner` and because it closes one **#72** instance.

**Trigger.** A customer-visible ghost card on the Game Day screen — mono two-dot
icon, bare "MLB" label, no team name, live "Light Up Now" — reported after the
Royals were deleted, and appearing/disappearing with the Chiefs entry.

**What it actually was.** Not Royals residue. The Royals were removed *cleanly*
(profile arrays stripped, `mlb_royals` config deleted). The ghost was
`users/wrQRUUKyXyc0deyuu0ORS6wsovO2/game_day_autopilot/**mlb_twins**`, a
**four-key** document:

```
{ enabled: true, espn_team_id: "9", sport: "mlb", updated_at: 2026-08-13T15:42:20.112Z }
```

`created_at` null; no `team_name`, no `team_slug`, no colors. Every rendered
symptom is a `fromFirestore` default: absent name -> `''`; absent colors ->
`0xFF000000`/`0xFFFFFFFF` (the mono dots); `sport:"mlb"` -> the bare label. It
rendered at all because `gameDayTeamsProvider` matches on
`token.contains(configName)` and **`anyString.contains('')` is always true** in
Dart, and it vanished with the last team because that provider returns early on
an empty selection set. Chiefs was never coupled to it — Chiefs merely satisfied
the non-empty precondition. Filed **#101**.

**Live exposure at discovery, 2026-08-18T18:57Z.** Two `state:"scheduled"`,
`type:"applyJson"` jobs, both on the bench uid, both `fireAt`
**2026-08-18T23:10:00Z** — **4 h 13 m out** — both targeting `192_168_1_150`:

| job | planned | payload | why it existed |
|---|---|---|---|
| `gd_mlb_royals_401816580_start` | 17:10:06Z | 130 B `on+bri+seg` | planned while the config still existed; team deleted after; **nothing tore it down** |
| `gd_mlb_twins_401816596_start` | 17:10:07Z | 133 B `on+bri+seg` | the ghost was `enabled:true`, so the planner kept selecting it |

Not ping. Real payloads. The gate was `write_jobs:true` scoped to exactly this
uid, so the exposure was real rather than theoretical.

**Actions, in order, each verified by readback:**

| # | Action | Verification |
|---|---|---|
| 1 | both jobs `state` -> `"cancelled"` + `cancelled_reason` + `cancelled_at` (19:05:15Z) | re-read: state `cancelled`, `fireAt` and payload **preserved** |
| 2 | `game_day_autopilot/mlb_twins` **deleted** (content preserved first) | re-read `exists:false`; account left with `nfl_chiefs` only, matching its `sports_teams:["Kansas City Chiefs"]` |
| 3 | `config/gameday_planner` `write_jobs` -> **false** | re-read: `uid_allowlist`, `notes`, `armedReason`, `scopedBy` all **byte-identical**; `rollback_note` + `rolled_back_at` appended |

**Final sweep:** `fire_jobs` fleetwide **17 total / 15 completed / 2 cancelled /
0 scheduled / 0 missing a `state` field**; **47 configs fleetwide, 0 malformed**
(none missing `team_name` or `team_slug`). The ghost was a **single artifact**,
not a class already in the field.

**RETRACTED, NOT DELETED — the convention this session set.** A retracted job is
`state:"cancelled"` + `cancelled_reason` + `cancelled_at`, with `fireAt` and
`payload` left intact. `"cancelled"` is deliberately **not** in the
`FireJobState` union yet; it is inert everywhere (`decideDispatch` tests
`!== "scheduled"`; both dispatch queries filter `scheduled`/`dispatched`), which
is the safe way to introduce a state. Tyler's ruling, recorded: *"a state that
means deliberately retracted by a human is semantically distinct from skipped
(the system declining automatically), and blurring those two would destroy the
audit trail's meaning at exactly the moment it matters."* Formalizing it in the
union is follow-through under **#98**.

**#72 INSTANCE 3 — EXPLAINED, and closed as drift.** The entry under
`### GLOBAL-ARM WORKSHEET — census 2026-08-13` reads *"No session and no commit
accounts for the change … Bench re-armed via `mlb_twins`"* and files it under
**rig state moves between sessions**. It was not drift. The re-arm *was* the write: someone hand-minted `mlb_twins` with exactly
the fields `planGameDayFires` reads — `enabled` for the `.where()` clause,
`sport`+`espn_team_id` for the ESPN lookup — and none the Game Day card reads.
The doc's `updated_at` is that same day. **One unexplained-drift instance
converted to an explained, attributed hand-write.** #72's pattern claim drops
from three-for-three to two-for-three; re-read the remaining two before treating
the pattern as established.

**LESSON — binding on the next shadow run.** *Bench arming by hand-minted document
leaves artifacts the UI renders as ghosts.* A doc written against the server's
query is not a doc the client can display, remove, or reason about — this one was
**unremovable from the UI** (`_confirmRemove` passes an empty slug; the profile
strip matches nothing and the `.doc('')` delete throws and is swallowed, while
the snackbar reports success). Arm either **through the client path**, or with the
**full field set** a real `addTeam` would write. Never with the server's minimum.

**Defects filed from this session:** **#98** (no fire-job teardown on team delete
— production-proven), **#99** (`decideDispatch` never re-reads config/team; the
#66 guard's blind spot), **#100** (client/server slug divergence), **#101** (the
ghost-rendering pair + the live button). **#92** gained a HOLD: `migrationConfigsFor`
falls back to the same `0xFF000000`/`0xFFFFFFFF` pair, so wiring it would mint
this exact shape **fleetwide** on accounts that never opted into Game Day.

**RE-ARM IS A DELIBERATE ACT.** `uid_allowlist` and the original `notes` were left
intact for the next test session. **#98 and #99 are marked 🚫 BLOCKS RE-ARM** —
setting `write_jobs:true` again before they are fixed reopens the same orphan
class, unattended.

### #76 SEVERITY CAP — CLOSED AND WIRED, 2026-08-14

| # | Layer | Where | Status |
|---|---|---|---|
| 1 | builders no longer emit geometry | seven payload builders | `70726ac` |
| 2 | ladder path never asserts it | `_fullStripOnSegments` | pre-existing, verified |
| 3 | rig configured to catch the class | bench, two segments | restored 2026-08-14 |
| 4 | **gate refuses a drifted save** | `gatedPresetSave` chokepoint | **LIVE** `1aef6d1` |

**Live line.** The gate runs at `gatedPresetSave`, the single chokepoint three
of five save paths call. **Verified by a watched bench connect, 2026-08-14
17:36:20Z:** the healer executed non-vacuously (all three fact families
republished — participation 12->13, boundaries 14->15, ladder fact 2->3),
`presets.json` came through **byte-identical** (`sha256 b66e1185`, 13246 bytes),
segments unchanged at `0[0,128) 1[128,290)`, and the **match branch wrote
nothing**. A refusal would have skipped the heal; a mis-classified drift would
have re-provisioned and re-saved. Neither happened.

**Asterisks of record — what is NOT proven:**

- **#3 `CalendarEntryLeaseManager` is not wired.** Its `_WriteAttempt.
  savePresetFailed` triggers an in-memory registry rollback, and a gate refusal
  is not that. Needs a `gateRefused` state rippling into 4+ call sites with
  rollback semantics — its own reviewed change.
- **Drift and total-loss re-provision are proven by tests plus the pre-wiring
  live classification, NOT by physical drift.** Deliberate: the rig does not get
  broken to watch it recover, having already lost its layout once this week.

**Stand-aside boundary, stated so it is not re-litigated by accident:**
**unreadable stands aside; a readable disagreement always gates.** The gate
guards against a KNOWN mismatch, not against ignorance. This was a spec change
forced by wiring — the original said unreadable refuses, and 14 real test
failures showed that on the sunrise-off path a refusal ABORTS the timer write,
so one transient read failure would leave a customer's lights on at sunrise.
It also brought the gate into line with #67, W4 and the readiness gate, where
unknown is explicitly not bad — the original spec was the odd one out.

**Baseline of record: 2302 / 3 skipped / 0 failed.** Lineage 2282 -> 2301 ->
2302. **2305 discarded — unreconciled, and it appears in no measured run.**

### +78 CONTENT ACCUMULATING — opened 2026-08-17

Not a build row. Opened when `feat/gameday-unified-monitoring` merged; becomes a
row when +78 is built.

**METHOD LINE, verbatim and adopted:** *content gates are written from `git log`,
never from session summaries.* The merge review that produced this section was
run that way and it is the reason the entries below say what they say — the
branch's own commit messages claimed a migration, a screen demotion and a 30s
poll cadence, and the inventory found the first unwired, the second absent, and
the third caller-less.

#### Merged: `f59299c` (branch reviewed at `47a143b`, corrected at `478d18f`)

Unified monitoring model, C10 `start_time_passed` + #90 `daylight_game` planner
rows, C11 dead-code deletion. Merge-base `25a0a29`; **zero code-file overlap**
with main's own advance, which is why it merged clean.

Pre-merge correction of record: `live_scoring_enabled` shipped **with no writer
anywhere in `lib/`**, so the arming gate was permanently on and no UI could turn
it off — the user-facing "Live Scoring" switch writes `score_celebration_enabled`
(49 of 50 live configs carry it). `setLiveScoring` now writes both; both parsers
fall back `live_scoring_enabled ?? score_celebration_enabled ?? true`. See
`BUGS_AND_DEBT.md` #79's merge-review block.

#### Reconciliation — three inputs could NOT be verified against this tree

Recorded rather than adopted, per the `2305 discarded` precedent on the line
above: *unreconciled, and it appears in no measured run.*

| Input | This tree measures | Disposition |
|---|---|---|
| **32 claimed / 82 present** | Branch git log = **2 commits, 12 files** (3 / 18 with the correction commit). | **Unreconciled.** Likely cause named below. |
| **Unclaimed W-track** (device targeting, speed, brightness norm) | **Absent** from the branch-only diff (`25a0a29..478d18f`) under both exact and loose grep. | Needs its own source before it can carry an inventory line. Not attributable to this merge. |
| **Migration neutered to stub-repair-only** | `migrationConfigsFor` still has **zero callers**; no stub-repair code exists. **#92 stands as filed.** | Decision recorded (below); implementation **not in this tree**. |
| **Baseline 2389 / 3 / 0** | **2346 / 3 / 0**, measured twice on `f502f37`, delta reconciled exactly (+27 / +10 / −2 = +35 on 2311). | **2346 is the measured baseline.** 2389 appears in no run here. |

**Likely cause of 82, worth naming because it is the exact failure the method
line guards against:** diffing *merge-base → merge-commit* (`25a0a29..f59299c`)
sweeps in main's own #76/#88/design/schedule work and reports **27 files /
1432 insertions** for `lib/` + `functions/` alone. A content gate built that way
attributes main's work to the branch. The branch-only range is
`25a0a29..478d18f`.

#### Decisions recorded

- **monitored × celebrations = coherent-by-design** (A4 option 1's intent).
  Adopted. One fact preserved so it is not rediscovered as a bug:
  `AlertTriggerService.handleAlertEvent` opens `WledService('http://$ip')` per
  controller and animates for any *monitored* team **without consulting
  `score_celebration_enabled`**. "Monitored" therefore already means "lights the
  house", LAN-direct. Any later monitoring-without-lighting mode must gate that
  path too.
- **#91 filed, not fixed** — the worker's own applies bypass the #67 full
  partition, and this merge makes that emitter live for the first time. A fix
  needs the full device channel list in the background isolate, which the mirror
  does not persist.

#### finding f — CLOSED. Record the reason precisely.

Closed, and nothing on main — that much is agreed. But the relayed reason
("existed in early branch commits, deleted by its own author pre-merge") is
**not supported by this repo**, and the ledger should not credit a cleanup that
cannot be shown to have happened:

- absent at `c7d9a9e` (first branch commit) and at `47a143b`;
- absent from the branch's cumulative diff;
- branch reflog is **linear** — created from main at `25a0a29`, three commits,
  no rewrite, no force-push, so there is no earlier branch commit to have held it;
- both dangling commits in the repo are unrelated (2026-07-22 schedule-picker
  WIP; 2026-06-03 config fix) and neither contains it.

**Reason of record: never present in any reachable commit.** The relay error was
indeed the only error — but it was an error of *invention*, not of *timing*.

#### Accumulating for the +78 build session

1. This merge (`f59299c` + `f864a84`, `f502f37`).
2. Four filed P2s, each its own change: seg-deletion · hero-image **#80** ·
   **#88** defaults · **#3** `gateRefused`.
3. **`of` chokepoint fix** — the one real find from the `sync_direction_clobber`
   investigation below.

#### `sync_direction_clobber` — NOT REPRODUCIBLE. No server-side twin exists.

Investigated 2026-08-17 as the last blocker before the street test at Ellie's.
**No fix was written, because there is nothing on that path to strip.** Recorded
as evidence rather than closed as fixed — the distinction the method line exists
to protect.

**Census, by FIELD NAME across both trees** (not by walking builders — that is
the method that under-counted three times: #76's seven, #88's four, and
BUG-GD-PICKER-1's third sibling):

| Scope | `rev` | `mi` | `of` | `start`/`stop` | `grp`/`spc` |
|---|---|---|---|---|---|
| `functions/src/**` | **0** | **0** | **0** | **0** | **0** |
| `lib/features/neighborhood/**` | **0** | **0** | **0** | **0** | 14 |

**`applySyncPattern` never constructs a seg.** `payload` arrives in the request
envelope from the client and is forwarded:

- **self-apply** ([:250](../functions/src/applySyncPattern.ts#L250)) —
  `JSON.stringify(payload)`, verbatim.
- **crew fanout** ([:770](../functions/src/applySyncPattern.ts#L770)) →
  `partitionBroadcastPayload` ([:586](../functions/src/applySyncPattern.ts#L586)),
  whose only seg-touching line is
  `{ ...design, id: ch, on: true }` / `{ id: ch, on: false }`. It spreads the
  client's design object and adds `id`/`on`. It authors no fields of its own.

Chain closed end to end: the three fanout callers write no geometry and carry no
`getState()` snapshot into the fanout; `executeWledCommand`
([functions/index.js:440-474](../functions/index.js#L440)) uses the stored
payload string as the HTTP body unmodified.

**Why the "server-side twin" framing was wrong:** #76 was scoped to client
BUILDERS because that is where geometry was authored. Sync has no builder at
either end — the server is a forwarder and the client senders are thin. There
was never a twin.

**STREET TEST IS SAFE ON DIRECTION.** Ellie's `rev:true` survives a broadcast by
construction: no code on the path is capable of writing `rev`. Client-side
sibling: **#76** (seven builders, geometry-clean, hardware-verified in the +77
smoke). Two riders to carry into the night, neither a blocker:

1. Post-#67 the fanout partitions per target, so a member's non-participating
   channels go `{id, on:false}` — **dark**, not unchanged. Her controller doc
   reads `participating_channels: [0,1]`, so nothing of hers goes dark.
2. ~~Open design question~~ **ANSWERED 2026-08-17 — keep the round-trip.** Sync
   carries the sender's `grp`/`spc` through Firestore
   ([neighborhood_models.dart:833](../lib/features/neighborhood/neighborhood_models.dart#L833)
   and four siblings). #88 filed that as a defect **on the assumption grp/spc
   were geometry**; the reclassification makes them design, under which sharing
   them IS the feature — a candy-cane broadcast arriving solid would be the bug.
   **No code change was required:** both Sync models declare `grp`/`spc` as
   non-nullable ints defaulting to 1/0, the payload extractor seeds those
   defaults and only overwrites from a source seg that has them, and both
   emitters write them unconditionally — so a Sync payload always carries the
   sender's opinion or the default, and can never leave a receiver's stale
   spacing in place. Verified by reading; #88's three Sync bullets struck as
   not-a-defect. Touched nothing directional.

#### `of` — the chokepoint the builder-scoped audit could not see

**The one real find.** [wled_payload_utils.dart](../lib/features/wled/wled_payload_utils.dart)
carried `if (s.containsKey('fx')) s.putIfAbsent('of', () => 0);` inside
`normalizeWledPayload`, so **every fx-bearing local apply asserted `of: 0`** and
flattened any installed segment offset — every pattern tap, schedule fire,
celebration and sync self-apply. `of` is on #76's geometry list and the
2026-08-17 reclassification moved only `grp`/`spc` out of it.

It outlived #76 because **it is not a builder** — it is the shared function every
builder's output flows through, and none of the seven wrote `of`. Third
appearance of the same census error. Removed; pinned by
`segment_offset_survives_apply_test.dart` against a merge-semantics fake device,
not against the pure function alone.

**Does NOT affect the fanout** — that path never crosses `normalizeWledPayload`.
No street-test risk either way.

**Blast radius, stated because it narrows the claim:** Lumina **never provisions a
nonzero `of`** — not `wled_config_pusher`, not `hardware_config_screen`, nowhere.
A segment only acquires an offset from OUTSIDE the app: the WLED web UI, a
dealer's manual setup, or a template flash. So the injection was a real geometry
write on every apply, but it only ever destroyed something for customers who
hand-configured an offset. Same shape as #76's own support answer — the app
silently undoing what the customer set up by hand — which is why it is worth
fixing and not why it is urgent.

**AND A LINE THAT MUST NOT BE CROSSED, recorded at the function itself.** The
obvious next move — make this chokepoint strip `rev`/`mi`/`of`/`start`/`stop`
outright, finishing #76 for every builder AND every pre-#76 stored blob in one
line — **would silently disable #76's own layer 4.** FOUR provisioning paths
write `{id, start, stop}` *through* `applyJson`, and each is the geometry gate's
repair arm: `ControllerDefaultsHealer._reprovisionSegments`, and the gate
reprovisions in `SunriseOffService`, `ScheduleSyncService` and (since **#3**)
`CalendarEntryLeaseManager`. Strip bounds here and all four report success while
writing nothing — the gate re-reads the same drifted shape, refuses forever, and
its legible refusal becomes a permanent one. The residual exposure that idea was
reaching for is real (payloads authored pre-#76 and persisted still carry
geometry, and fixing builders cannot retroactively clean them) but belongs at the
**replay boundary**, which no provisioning path crosses — or to a migration.

#### Deploy plan of record

**Nothing is deployed.** Server halves deploy targeted and **before +78
distributes**, per the +74 rule — assert the deployed SHA is an ancestor of main
first (`git merge-base --is-ancestor <sha> main`).

There is **no server half of the migration** to deploy: `migrationConfigsFor` is
client-only and unwired, and `functions/src/` contains no Game-Day migration
(the migration files there are the *schedules* subcollection work). So the
deploy is the two planner rows alone:

```
firebase deploy --only functions:planGameDayFires
```

#### DEPLOYED — `planGameDayFires`, 2026-08-17T15:38:15Z

Timestamp is the function's own `updateTime` (`gcloud functions describe
… --gen2`), not the shell's wall clock.

| | |
|---|---|
| Function | `planGameDayFires(us-central1)`, Node 20 2nd Gen — **sole function touched** |
| SHA | `7735cad`, ancestry-verified against main before deploy (+74 rule) |
| Result | `Successful update operation` · **exit 0** |
| Now live | C10 `start_time_passed` + #90 `daylight_game` rows |

Planner skips are now **attributable** — `{uid, teamSlug, eventId, reason,
fireAt}`. The next tick that skips a daylight game names the team instead of
reporting a bare `daylight_game: N`. **The Royals-vs-Ellie asymmetry is closed:**
two of the planner's skip reasons wrote rows and two did not, and that asymmetry
was the bug, not either row alone.

**First attempt FAILED — record it, it will recur.** `Error: User code failed to
load. Cannot determine backend specification. Timeout after 10000.` This is the
Firebase CLI's *source-discovery* step, not the code: the entry point loads in
**970 ms** and exports **45** functions including `planGameDayFires`.
**Nothing was deployed on the failed attempt** — it aborts before upload.
Cleared by `FUNCTIONS_DISCOVERY_TIMEOUT=120`:

```
FUNCTIONS_DISCOVERY_TIMEOUT=120 firebase deploy --only functions:planGameDayFires
```

#### CONVENTION — `firebase deploy` does NOT compile. Build first, every time.

`firebase.json` has **no predeploy hook**, so `firebase deploy` ships whatever
already sits in `functions/lib/`. TypeScript edits that were never compiled
deploy as **stale JS, and the deploy still reports success.**

**A deploy's success proves DELIVERY, never CONTENT.** Same family as the
verification lessons already in this repo — a green result that was never
measured against the thing it claims.

Every functions deploy is therefore preceded by, in order:

1. `npm run build` — **exit-checked**, not eyeballed;
2. **verification that the change exists in the compiled artifact**, e.g.
   `grep -c 'reason: "daylight_game"' functions/lib/planGameDayFires.js`;
3. only then `firebase deploy --only functions:<name>`.

This deploy followed it. Both rows were confirmed present in
`lib/planGameDayFires.js` before upload. Permanent fix filed as **#93** — a
`predeploy` hook so the toolchain enforces this instead of a human remembering.

#### Server-ahead-of-client — correct, and deliberate

The server half now leads the client, which is the **right** direction under the
+74 rule (the rule exists to stop the inverse: a client stranded against server
data it expects and cannot get). No client dependency exists in either
direction here — both rows are pure observability, a row where a counter already
bumped — so an un-upgraded client and the new planner disagree only about what
the log *names*, never about what fires.

**Still no server half of the migration** to deploy. If one is written later it
joins this command, and the before-+78 ordering starts to matter for real.

#### BENCH POKES DEFERRED — decision of record, 2026-08-17

Two hardware checks are **deliberately not being run before +78 cuts.** Recorded
with the reasoning so the gap is a decision, not an omission.

Live bench state, captured 2026-08-17 (`.150`, read-only, nothing written):

```
seg0 [0,128) len=128 of=0 grp=1 spc=0 rev=false mi=false fx=0
seg1 [128,290) len=162 of=0 grp=1 spc=0 rev=true  mi=false fx=0
```

1. **`seg1 rev=true` still holds** — the Ellie-shaped rig survives from the +77
   smoke, so the direction assertion's precondition is intact and free.
2. **`of=0` on both segments — the rig is BLIND to the `of` class**, exactly as
   it was blind to `rev` before #76. A bench run against this state would prove
   only that a function which writes no `of` writes no `of`.
3. **`seg0 spc=0` — the #88 residue is GONE.** The `20260817T014938Z` capture
   read `spc=2`; something has flattened it since.

Making either catchable needs a durable write, and durability needs a `psave`
against ladder presets 1/2 — the operation with the frozen-segment capture and
ambient-seg history, on a shared rig, with the street test still ahead.

**Tyler's call: don't poison the rig tonight.** The `of` bug's blast radius is
narrow (above), the fix is removal and is already pinned by unit test regardless
of bench state, and that same ladder `psave` has been declined twice this week
for good reason. Both pokes — a durable nonzero `of`, and a re-poisoned `spc` —
move to a **dedicated deliberate session AFTER Ellie's test**, not competing
with it.

**Consequence for the +78 smoke plan: staged item (c) is DROPPED as written.**
It read *"seg0 spc residue flattened by a compliant apply"* and there is no
residue left to flatten. The unit pin (`design_spacing_defaults_test`) plus the
scope-check recorded in `normalizeWledPayload`'s own docstring are the evidence
of record for the cut. The remaining smoke is (a) the rev-survival re-run —
precondition confirmed intact above — and (b) the single-channel design apply
proving both segments survive with bounds untouched.

### GEOMETRY GATE IMPLEMENTED 2026-08-14 — #76's severity cap is closed

`lib/features/schedule/geometry_gate.dart`. Geometry clobbering now has four
independent layers, and the gate is the one that makes the damage
**non-durable**:

| # | Layer | Where |
|---|---|---|
| 1 | builders that no longer emit geometry | seven payload builders, `70726ac` |
| 2 | a ladder path that never asserts it | `_fullStripOnSegments` emits `{id,on}` only |
| 3 | a rig configured to catch the class | bench restored to two segments |
| 4 | **a gate that refuses a drifted re-provision, legibly** | this |

1-3 shrink the window in which geometry can be wrong. **Only 4 stops a `psave`
taken during that window from baking it into the base layer**, where it loads
every night. That is the difference between a bad evening and a bad install.

**Compares COUNT and BOUNDS only.** `rev`/`mi`/`of`/`grp`/`spc` are excluded by
design: the pixel map does not own them, and refusing on a correctly-installed
reversed channel the app has no record of would be **#76's mistake with the
sign flipped** — the app's model overriding the installation instead of
flattening it. Pinned as a test.

**Branches:** `match` (proceed, and it must write NOTHING — asserted),
`drift` (same count, bounds moved), `totalLoss` (count differs — the 2026-08-14
reboot collapse, a proven input, and one a preset load cannot undo because
bounds live in cfg). Drift and totalLoss share one repair shape: write the
expected layout, then **prove it by reading back**.

**A write that reports success is not evidence.** Pinned by a test where the
provisioner returns `true` and the shape does not change: the gate re-reads,
sees the mismatch, and refuses. An unreadable device also refuses and writes
nothing — the only safe answer to "I could not tell" is "do not save".

**Refusal message names both shapes** and says why the preset was left alone:
*a stale-but-correct ladder beats a freshly-saved wrong one, because the wrong
one is durable and loads every night.*

**THE INTERACTION WITH THE NON-CONVERGENCE GUARD, pinned in a test.** They ask
different questions — the gate asks *is the device in a state worth saving?*,
the convergence guard asks *has saving stopped helping?* **A gate refusal is NOT
a repair attempt**: no save happened, so counting it would burn the convergence
budget on a condition a save was never going to fix, and would eventually
silence the gate's own legible refusal behind a generic non-convergence one.
Ten consecutive gate refusals leave the repair budget untouched; a gate that
PROCEEDS does feed the guard, and the other guard stops it at three.

**Verified against the live bench, without touching it.** The match branch was
confirmed against the real device (`0[0,128) 1[128,290)` -> `match`, no write).
For drift I fed the gate a deliberately WRONG EXPECTATION rather than
mis-bounding a copy of the pixel map — the device is never mutated at all,
which is strictly safer than snapshot/mutate/restore and proves the same
classification.

19 gate tests. Suite **2301 / 3 skipped / 0 failed** (from 2282). `flutter analyze lib/ test/`: 0 errors.

### ROOT-ON RESOLVED 2026-08-14 — the alarm was mine, not the fleet's

**VERDICT: root `on:false` IS storable. The predicate is satisfiable. There is
no fleet-wide disruption loop from this cause.** My previous pass escalated the
opposite as a live possibility; it was wrong, and the correction matters more
than the finding.

**Source evidence** (WLED `v0.15.1`, `wled00/json.cpp`, `serializeState`):

```cpp
if (includeBri) {
  root["on"] = (bri > 0);
  root["bri"] = briLast;
  root[F("transition")] = transitionDelay/100;
}
```

Root `on` is written **only when `includeBri` is set**, and `ib` is that request
flag. It is not "omitted when false" — it is omitted when brightness is not
included. Unambiguous from source, so **no psave experiment was needed** and the
approved scratch-slot budget went unused.

**So the losing side was my manual repair.** `buildNglOffPresetState` sends
`ib: true` and always has; its own doc says *"`ib: true` persists root `on:false`
into the stored preset."* My hand re-save on 2026-08-14 omitted `ib`, which is
why preset 2 came back with root keys `[mainseg, n]` and no `on`. The app was
never wrong.

**Bench corrected** via the gated sequence (geometry verify -> set live off ->
save with `ib:true` -> read back):

```
preset 2 root keys: [bri, mainseg, n, on, transition]
   on = False      ROOT on:false STORED: True
   segs: [(0, False), (1, False)]
```

**A stale comment was contradicting the code and is fixed.** `schedule_sync.dart`
claimed *"OFF preset 2 is intentionally left without ib"* while the builder sent
`ib: true`. Had anyone acted on the comment and removed the flag, they would have
created the exact unsatisfiable-predicate loop this pass went looking for. The
comment now carries the `serializeState` cite.

### NON-CONVERGENCE GUARD — the general fix the root-on scare earned

Implemented even though the specific case was benign, because the failure mode
is real and cheap to foreclose: an unsatisfiable predicate makes `psaveIfChanged`
re-save every sync, and **`psave` applies live**, so it is a visible flicker on
every connect with each individual save reporting success.

`preset_repair_convergence.dart` + wiring in `psaveIfChanged`. Three consecutive
attempts without the predicate flipping -> refuse with a legible reason naming
the preset, the name and the count. A satisfied predicate resets the counter, so
an intermittent failure cannot accumulate into a permanent refusal. The limit is
above 1 deliberately: one failure is ordinarily a transient write. A throwing
counter **fails open** — the guard must never become a new way to fail. Store is
process-scoped, so a relaunch re-attempts, which is correct when the controller
may since have been repaired.

**The rule: a repair that does not converge is a bug report, not a retry.**

### GEOMETRY GATE — spec written

`docs/SYNC_GEOMETRY_LAYER.md`, appendix. Lives at the healer's ladder-repair
entry, immediately before the first `psaveIfChanged`. Three branches — match,
drift, **total loss** (the reboot collapse, a proven input). Compares segment
**count and bounds only**: `rev`/`mi`/`of`/`grp`/`spc` are deliberately NOT
compared, because the pixel map does not own them and refusing on a correct
install whose reversal the app has no record of would be #76's mistake with the
sign flipped. Readback re-verification is mandatory after any re-provision.

**The two guards compose and are distinct:** the gate asks *is the device in a
state worth saving?*, the convergence guard asks *has saving stopped helping?* A
gate refusal must not count as a repair attempt — the save never happened.

### PRESETS.JSON REPAIRED via /edit — and two firmware facts fell out of it

**The corruption mechanism, recorded as its own finding.** `psave`/`pdel` can
leave garbage in the TRAILING PADDING of flash-resident `presets.json`. Here: 12
non-space bytes (`0x05`, `0x01`, `l`, `"`, and 8 × `0xFF`) sitting between the
last slot's closing brace and the file's final `}`. Strict JSON parse fails; the
slots themselves are untouched and still load.

**No preset operation can repair it.** `pdel` rewrote the file and a full ladder
re-save rewrote two slots — the padding region survived both, byte-identical.
`psave` rewrites slot CONTENT and preserves padding. A reboot does not clear it
either. **Recovery requires a filesystem-level rewrite.**

**RECOVERY PROCEDURE (route (a)) — use this if it ever appears in the field:**

1. `GET /edit?download=/presets.json` — keep as backup.
2. Locate the last valid slot's closing `}`; everything between it and the final
   `}` must be whitespace. **Verify no slot key (`"N":{`) and no quoted field
   name appears in that region** — if either does, STOP: it is not padding.
3. Blank that region to spaces, **preserving file length**, keep the final `}`.
4. Verify locally: strict-parses, and every slot is byte-identical to a tolerant
   parse of the original. Here: **12 bytes changed, 0 slots differing, 0 lost.**
5. `POST` multipart to `/edit` with `filename=/presets.json`.

**Result:** parses clean end-to-end, **18 populated slots** intact (ladder 1-5,
schedule 10/26-31/33/36/38/40/41/160), `ps=1` and `ps=2` both load onto two
segments, and `test/hardware/base_ladder_repair_live_test.dart` — which had
started failing on the corrupt file — **passes again**.

> ### ⚠️ FIRMWARE FACT: WLED 0.15.1 WILL NOT STORE ROOT `on:false` IN A PRESET
>
> Investigating the root-on discrepancy (item 3) produced a harder finding than
> expected. Preset 1 stores `on: true`. Preset 2, saved with `"on":false` inline
> **and the strip genuinely off beforehand**, stores **no `on` key at all**:
>
> ```
> preset 1 root keys: [bri, mainseg, n, on, transition]   on = True
> preset 2 root keys: [mainseg, n]                        on = None
> ```
>
> `isNglOffPresetSatisfied` **requires** the def to assert root `on:false`, and
> its doc calls a segments-only preset 2 "legacy" and re-saves it. If the
> firmware cannot store that key, **the predicate can never be satisfied** — the
> healer would re-save preset 2 on every evaluation, and `psave` applies its
> state live, so that is a visible disruption on every connect.
>
> **NOT RESOLVED, and deliberately not chased further** — diagnosing it needs
> more `psave` cycles than the approved scope allows. Two possibilities worth
> distinguishing next pass: the original preset 2 carried the key (written by an
> older firmware or a different path) and my re-save lost it; or it never did and
> the predicate has been failing quietly all along. **The second would mean the
> ladder repair has been re-saving preset 2 on every heal, fleet-wide.**
> The bench is currently in the unsatisfied shape either way.

### BENCH INCIDENT ARC — closed 2026-08-14, and it is the geometry gate's motivating evidence

**1. Cause (self-inflicted).** Proving WLED captures geometry into presets, I
set `seg1 rev:true`, `psave`d scratch slot 245, `pdel`d it. From that point
`/presets.json` returned 13246 bytes with 8 stray non-ASCII bytes in the trailing
padding, breaking strict JSON at char 12719.

**2. `pdel` rewrite did not clear it. Reboot did not clear it.** Identical length
and identical fault offset after both. `Content-Length` matches bytes received,
so the transfer is complete — **the file on flash is malformed**, not the read.

**3. The reboot then collapsed `seglc` 2 -> 1**, and — the load-bearing finding —
**a preset reload could NOT restore the geometry.** `{"ps":2}` restored
per-segment on-state onto a one-segment layout. Segment BOUNDS live in cfg; a
preset carries state, not shape. **Recovery required a cfg write; no preset
operation could have done it.**

**4. Recovered geometry-first**, the exact sequence the gate will enforce:

```
GATE STEP 1  verify geometry   seg0 [0,128)  seg1 [128,290)   -> PASS
GATE STEP 2  psave ladder onto verified geometry (presets 1 and 2)
GATE STEP 3  verify
```

Executed by hand once because the ladder path cannot run standalone today. **That
manual sequence IS the gate's contract.** Had step 1 failed, step 2 must not run —
which is precisely what would have baked a one-segment layout into the base ladder.

**RESULT — what is fixed and what is not:**

| | |
|---|---|
| Geometry | ✅ `seg0 [0,128)`, `seg1 [128,290)`, readback-confirmed |
| Ladder presets | ✅ `1 'NGL On'` and `2 'NGL Off'`, **both segments**, `rev:false`, captured from the restored layout |
| `ps=1` / `ps=2` | ✅ both load correctly onto two segments |
| All 19 slots | ✅ recoverable — ladder 1-5, schedule 10/26-31/33/36/38/40/41/160 intact |
| `presets.json` strict parse | ❌ **STILL FAILS** — the same 8 stray bytes survive a full ladder re-save |
| `readPresets()` tri-state | ❌ still `unknown` |
| W4 `base_ladder_asserts_segments` | ❌ still publishes **null**, not `true` |

**Item 2's acceptance criteria are therefore PARTIALLY met.** The dogfood run
proved the sequence and restored the ladder; it did **not** repair the file. A
psave rewrites slot contents but preserves the padding region where the stray
bytes live, so no amount of re-provisioning clears them.

**Remaining repair options, neither taken — both need approval:**
(a) `/edit` filesystem download → strip the 8 bytes → re-upload `presets.json`;
precise, preserves all 19 slots, but is a filesystem write.
(b) Delete `presets.json` and let WLED recreate it — **destroys the schedule and
lease slots** and is not acceptable without a rebuild plan.

**One behavioural change to note:** re-saved preset 2 leaves root `on:true` with
both segments off (this firmware stores off-state per segment). The strip is dark
either way, but the previous stored shape had root `on:false`.

**Why this matters beyond the bench.** The incident is the geometry gate's
motivating evidence, and it adds a proven input to its spec: the mismatch branch
must handle **TOTAL geometry loss** — segment count collapsed, not merely bounds
drifted. Reboot collapse is no longer hypothetical.

### BENCH: presets.json malformed by a scratch-slot experiment — REBOOT DID NOT RECOVER IT

**Self-inflicted, not a field failure.** Diagnosing #76 I set `seg1 rev:true`,
`psave`d to scratch slot 245 to prove WLED captures geometry, then `pdel`d it.
Slot 245 is gone, but `/presets.json` has returned malformed output ever since:
valid JSON to ~char 12660, then padding and 8 non-ASCII bytes, `len 13246`.
It parsed clean earlier the same day.

**Reboot did NOT fix it** (approved recovery, performed 2026-08-14): identical
length, identical fault offset afterwards. The damage is on flash, not a flush
artifact. `pdel` had already rewritten the file, so whatever is wrong survives a
rewrite.

**The ladder itself is intact and functional.** Recovered by tolerant parse:
`1 'NGL On'` and `2 'NGL Off'`, both with two segments. `{"ps":2}` loads
correctly. Only the JSON *read* is broken.

**P1-52 note — add to the unparseable-presets guard's rationale:** `psave`/`pdel`
against a scratch slot can malform the stored file, and a reboot does not
necessarily repair it. That is a second, reproducible source for the condition
the guard exists to survive — the guard is not merely defending against a bad
HTTP read.

**Live consequences on the bench, both benign-by-design:**
`readPresets()` returns `PresetsReadState.unknown`, so W4 publishes
`base_ladder_asserts_segments` as **null** (unmeasured, not false) — the
tri-state doing its job. The healer's ladder repair will likewise judge the
presets unreadable rather than empty, which is what P1-52 exists for.

### BENCH: the reboot collapsed the segment layout 2 -> 1, and a preset load did NOT restore it

Both documented reboot behaviours fired. The strip **booted lit**
(`on=true bri=128`, the `def.on` fact) and the **segment layout collapsed**:

```
post-reboot   segs=1
after ps=2    seg0 [0,290) on=false rev=false     <- ONE segment, not two
```

The recorded expectation was that a preset reload restores the two-segment
layout. **It did not.** Segment BOUNDS live in `cfg` (`seglc`), not in the
preset, so the preset restored per-segment on-state onto a layout that no longer
has a seg1. **The bench is now single-segment**, which changes the rig's shape
for every geometry test — including the #76 blind-spot work it was meant to
support.

Restoring two segments is a **controller cfg write**, which the standing
constraint says to flag rather than perform. Not done; awaiting direction.

### FIELD FINDINGS — Ellie sync night, 2026-08-12 (recorded 08-14)

Three findings, **one root: the system has no model of the physical house.**
Filed as #76 / #77 / #78; the layer that dissolves all three is specced in
[`docs/SYNC_GEOMETRY_LAYER.md`](SYNC_GEOMETRY_LAYER.md).

- **#76 (P1, ship-soon) — design payloads clobber installation geometry.** Her
  reversed channel 2 was stamped `rev:false` by the design template and ran
  backwards until she fixed it by hand in WLED. Root cause:
  `editable_pattern_model.dart:187-193` emits `'rev': direction == left` and
  `'mi': direction == centerOut`, so any pattern not authored "left" un-reverses
  a correctly-provisioned channel. Seven builders write geometry; all are listed
  in the bug entry.
  **THE RULE, complement to #67:** design payloads assert DESIGN fields only
  (`fx/col/pal/sx/ix/on/bri`); geometry (`rev/mi/start/stop/of/grp/spc`) belongs
  to provisioning. #67: unstated segment state is inherited state. #76: **state
  that isn't yours to state must not be stated.**
- **#77 (P2) — multi-channel continuity.** Her two front channels rendered the
  design independently: one design, two visual runs, a seam at the boundary.
  Structural fix is the geometry layer; interim phasing hacks deliberately NOT
  scoped yet, because the coordinate system would only have to unpick them.
- **#78 (P2) — join fabricates geometry.** `joinNeighborhood.ts:359-360` writes
  `ledCount: 300, rooflineMeters: 15.0` (= **49.2 ft**) for every member; the
  client mirrors the same defaults as `fromFirestore` fallbacks. Neither number
  is measured, and nothing ever reports "unknown" — so no consumer can tell a
  real 300-pixel home from a placeholder.

**BENCH FINDING that changes #76's fix, proven on `.150` 2026-08-14:**

```
seg1 rev=true   (live write)
{"ps":2}  ->  seg1 rev=false
```

**Geometry is stored inside presets.** So (a) the clobber self-heals at the next
base-preset boundary for any account with a floor — Ellie's ran backwards for the
evening, not permanently; and (b) **a customer who fixes it in WLED without
re-saving the preset loses the fix at the next boundary**, which is the worse
case and belongs in the support answer.

**Bench blind spot ESCALATED, not silently done.** Both bench segments run
forward, so the rig cannot catch this class. Making one `rev:true` *permanently*
is not a state write — it requires re-saving the base ladder presets, a `psave`
against presets 1/2, the operation carrying the frozen-segment capture and
ambient-seg history. Live-only reversal is reverted by the first preset load.
**Needs a decision before the rig is changed.**

**E — milestone evidence stands, and its limits are stated.** Her house converged
via **self-apply on her own LAN** (0.16.1 Dig-Octa), and the **cross-network join**
is real. Neither is the crew fanout. **R-5 remains AMBER** pending the deliberate
street test.

**IP:** the feet-based multi-home composition in item 3 of the geometry spec is
assessed novel and server-side — **counsel before any public disclosure**, per the
IP timeline doc. The spec doc carries the notice at the top.

### CENSUS CORRECTED + R-5 STAYS AMBER — 2026-08-14

**The worksheet census was stale, and I published a stale row.** Ellie
(`5oHhaEaf`) was recorded as failing R1. She does not: `schedules` array len 1,
subcollection 1, and the planner's own persisted verdict is
`gameday_gate_blocking: []` — **armed**. Her R2 is `true` (W4's fact, published
from her hardware) and R3 is present. **All three green.**

That stale row nearly produced a worse error. Asked to check whether her house
was stranded on a sync design, the census answer would have been "no floor to
recover it." The live read said otherwise. **Read the account, not the
worksheet** — the worksheet is a snapshot with a date on it.

**Fresh census, 2026-08-14, read live:**

| uid | account | R1 | R2 | R3 | verdict |
|---|---|---|---|---|---|
| `wrQRUUKy` | bench | OK | **true** | OK | **ARMED** |
| `cndlN3nm` | chris_cipollone | OK | unknown | OK | **ARMED** |
| `5oHhaEaf` | **Ellie** | OK | **true** | OK | **ARMED** |
| `Ayf0rqwN` | textim6 | — | unknown | OK | log-only `[no_floor]` |
| `YcSGiwes` | Blue Line | OK | unknown | — | log-only `[no_facts]` |
| `Pqptfawp` | dnicholas0131 | — | unknown | OK | log-only `[no_floor]` |
| `j8eXTfcs` | marc ⚑ #53 | — | unknown | OK | log-only `[no_floor]` |
| `EHRfYGyf` | cpaschall10 | — | unknown | — | log-only `[no_floor, no_facts]` |
| `NmDukd5r` | jjdyer1 | — | unknown | — | log-only `[no_floor, no_facts]` |
| `reviewer` | reviewer | — | unknown | — | log-only `[no_floor, no_facts]` |

**ARMED 3, no-floor 6, of 10.** Two corrections to the figures in the request:
it is **3 armed, not 4** — `Ayf0rqwN` graduated **`no_facts`** on 2026-08-13, not
`no_floor`, and its persisted verdict is still `["gated_no_floor"]`. And
**6 floors remain, not 5.** Easy to conflate two graduations; recorded so the
worksheet is not corrected into a second wrong number.

**R2 has started moving.** Two accounts now read `true` (bench and Ellie) where
the whole fleet was `unknown` yesterday — W4 collecting per account exactly as
designed, with no server change.

**THE TRUE STATE, not the flattering one:**

- `config/sync_fanout` = `enabled:true`, `group_allowlist:["OqWsIyvNUwYjel6Dbzwl"]`
  — **Ellie's group**. Her house is **one `fanout:true` away from being
  commanded**. This is a **STAGED LIVE WIRE**, deliberate, for the street test.
  The previous scoping's "no customer" safety property is gone by choice, and
  the allowlist is therefore NOT what protected her last night.
- **The two-homes crew-fanout milestone has NOT occurred.** Last night was
  **host-only self-apply** (four commands, all in Tyler's own queue, all
  targeting `.150`) plus a genuine **cross-network join** earlier. Both real,
  neither is the milestone.
- **R-5 stays AMBER** pending the deliberate test in
  [`docs/STREET_TEST_RUNBOOK.md`](STREET_TEST_RUNBOOK.md).

**#75 filed (P3):** host-only and crew fanout stamp the same `sync_fanout`
source string; the only discriminator is the target queue. It already caused a
misreading of last night's data.

### Sync cleanup + fanout RESCOPED — 2026-08-13

Production `/neighborhoods` held three groups. Two were internal test artifacts
and were deleted with their subcollections enumerated explicitly (Firestore does
not cascade):

```
06m7bMxKNjolhsRXV5MJ  "demo test"  commands/1  members/2
8b25LBEhS51H65VHKGQ1  "demo"       commands/1  members/2  rate_limits/state
```

Verified after: both group docs gone, **0 residual subcollection docs**,
`/neighborhoods` = 1. `/neighborhood_public` was already empty. **No user doc
referenced any deleted group id** — scanned every user for all three ids, zero
hits, so no denormalized cleanup was needed.

**`/invitations` is NOT Sync** and was left alone: those two pending docs are
household-sharing invites (`installation_id`, `permissions`,
`primary_user_id: j8eXTfcs` = marc@tapsonmain.com).

> **THE THIRD GROUP WAS KEPT, AND THE PREMISE THAT WOULD HAVE DELETED IT WAS
> WRONG.** The cleanup brief described the real Tyler+Ellie group as something
> that "gets created fresh when Tyler and Ellie run the live street test." It
> already existed: `OqWsIyvNUwYjel6Dbzwl` — *"Let's Hope This Works"*, created
> 2026-07-28, whose second member `ecochran08@yahoo.com` reads
> `display_name: "Ellie Cochran"`, `bridge_paired: true`, bridge `10.0.0.112`,
> controller `20_e7_c8_f4_d5_38` at `10.0.0.32`. Deleting it would have dropped a
> remote household's membership and forced a re-join by invite code. Audit-first
> is what caught it.

**Fanout rescoped in the same pass**, readback-confirmed:

```
BEFORE group_allowlist=["8b25LBEhS51H65VHKGQ1"]   enabled=true
AFTER  group_allowlist=["OqWsIyvNUwYjel6Dbzwl"]   enabled=true
```

> ⚠️ **THIS IS A DELIBERATE WIDENING, NOT A LIKE-FOR-LIKE MOVE.** The previous
> entry justified itself as *"bench-created … no customer."* The new target
> contains a **real second home**: a fanout in this group commands **Ellie's**
> lights, not a bench rig. That is presumably the point — it is the live
> street-test group — but the safety property the old scoping relied on is gone,
> and the next fanout run is against someone's house. `enabled:false` remains the
> instant rollback, no deploy.

### `config/sync_fanout` — SCOPED ENABLE, 2026-08-12T21:15:10.089Z

```
{ enabled: true, group_allowlist: ["8b25LBEhS51H65VHKGQ1"] }
```

**Fanout live for exactly one group: "demo" (`8b25LBEhS51H65VHKGQ1`).**

Chosen because it is bench-created and its only members are
`tyler.honeycutt@nex-genled.com` (controller `192_168_1_150`) and
`nex-genadmin@nex-genled.com` (controller `80_f3_da_b3_76_64`) — **no customer**.

> **`OqWsIyvNUwYjel6Dbzwl` ("Let's Hope This Works") is deliberately EXCLUDED.**
> It contains `ecochran08@yahoo.com` with a real controller
> (`20_e7_c8_f4_d5_38`). Fanout writes commands to *other people's* controllers,
> so enabling that group would put a customer's lights under another member's
> control. `06m7bMxKNjolhsRXV5MJ` is also excluded — it was the F-3 join-test
> target and is left untouched so that verification's evidence stays clean.

Verified against the **deployed** parser reading the **live** flag doc:

```
demo      8b25LBEhS51H65VHKGQ1  ->  true
demo test 06m7bMxKNjolhsRXV5MJ  ->  false
CUSTOMER  OqWsIyvNUwYjel6Dbzwl  ->  false
```

**ROLLBACK: `enabled: false`. Instant, no deploy** — both the CF and the client
re-read the flag live.

`applySyncPattern` imports only `firebase-functions` and `firebase-admin`, shares
no module with `planGameDayFires`, and was deployed with `--only
functions:applySyncPattern`, so the planner keeps its existing revision.



### §4 two-node fanout verification — 2026-08-12. Three runs, 3/4, and the feature does not work.

Runbook step 4/5, group `8b25LBEhS51H65VHKGQ1`. A = bench controller `.150`
(Tyler), B = stub endpoint + bridge simulator draining `nex-genadmin`'s queue.
Recorded in full because each run failed differently and only the third failure
was the product's.

**Run 1 — 21:40Z, 0/4.** Every fanout returned 400 and the harness printed
`reason=null` four times. The body carried no `initiatorUid`, which
`applySyncPattern` rejects at the top of the handler — before the membership
gate, the flag read, and the rate-limiter reservation. That last one is why
fanout#2 reported `retryAfterMs=0`: no slot was ever reserved, so *both* the
convergence and rate-limit failures were one defect wearing two costumes. The
`reason=null` was its own bug — the CF names rejected fields in `error`, which
the harness never read. Fixed in `44c7f17`; `initiatorUid` is derived from the
`--a-token` rather than passed as a flag, because the CF asserts
`decoded.uid === initiatorUid` and two sources for one fact is how the next
mismatch gets written.

**Run 2 — 21:40Z, 3/4. First cross-account propagation in the feature's
history.** The command landed in a non-initiator's queue, the bridge-sim
delivered it, B reflected `fx=88 pal=5` exactly, and fanout#2 was refused with
`retryAfterMs=14669`. A did not converge. The server had already said why —
`members=1 commands=1 skipped=1` — in three fields the harness discarded. A's
member doc was `participationStatus:"paused"`, and since the fanout arm
*returns*, the host-only self-write never runs when fanout is on, so a paused
initiator's own house is never commanded (**#69**). A's evidence line read
`A fx=0 pal=5` against a broadcast of `fx=88 pal=5` and looked like a partial
apply; nothing had been applied at all — the rig rests on `pal=5` on both
segments and one field coincided. A convergence assertion resting on a
pre-existing value is not evidence, so the harness now snapshots A first and
reports a pre-matching baseline as INCONCLUSIVE rather than passing it.

**Run 3 — 22:03/22:04Z, 3/4 — and the real one.** A's member doc flipped to
`participationStatus:"active"` (**permanent**; active is the correct resting
state for the test crew). The flip worked exactly as intended:
`served=2 wrote=2 skipped=0`. The rig still never moved:

```
controllerId: "192_168_1_150"   controllerIp: ""
error: "ERROR: HTTP -1"          status: "failed"
```

`resolveMemberTargets` discards the IP for any member whose doc carries a
denormalized `controllerId` array — the normal shape — so **every crew fanout
command ever written names no destination** (**#70**, P1). Neighborhood Sync has
never reached hardware. It survived three runs because the bridge-sim POSTs to
its own stub and never reads `controllerIp`: it reported *delivered* for a
command byte-identical to the one the real bridge refused. Closed harness-side
in `0c5fd92` — a simulator more capable than the thing it simulates does not
verify it.

**Assertions, verified against raw evidence rather than the harness's
self-report** (Firestore queues and `.150 /json/state` read directly):

| # | Assertion | Verdict |
|---|---|---|
| 1 | CF wrote into a NON-initiator's queue | **PASS** — `served=2 wrote=2 skipped=0`, docs present in both queues |
| 2 | B reflects the broadcast | **PASS for the stub, VOID for hardware** — same empty `controllerIp` a real bridge rejects |
| 3 | A converges | **FAIL** — `#70`; A's commands `status=failed`, rig unchanged at `fx=0` |
| 4 | 2nd fanout <18s refused | **PASS** — `retryAfterMs` 14826 / 14875 |

**The gate held.** "Stop unless the non-initiator converges" was set to catch a
non-working fanout, and the fanout *does* work — the CF's routing, membership
verification, allowlist scoping, and rate limiting are all proven. What is
broken is one line of address resolution beneath it.

**Bench restored** to `on=false bri=200 ps=2`, identical to the post-end-fire
baseline. Ellie's bridge `D4E9F4FA9D40` was never reachable: her crew
`OqWsIyvNUwYjel6Dbzwl` is excluded by the `group_allowlist` above, and no
command doc was written to any account outside the two test uids.

**Run 4 — 22:27Z, TRUE 4/4. Neighborhood Sync reached hardware for the first
time.**

```
A baseline fx=0 pal=5 on=true
fanout#1 -> status=200 ok=true served=2 wrote=2 skipped=0
bridge-sim drained 1 command(s)
A converged after ~2s (real bridge)
fanout#2 -> status=200 ok=false reason=rate_limited
4/4
```

`#70` fixed in `06e36dc`, deployed `--only functions:applySyncPattern` at
**22:20:40Z**. The denorm branch now joins each id against
`/users/{uid}/controllers` with one `getAll`; an addressless target is written
`status:"failed" error:"no_address"` instead of dispatched at an empty host.
A failed join deliberately does **not** fall through to the subcollection scan —
that would command controllers the member never named, widening the blast radius
on an error path.

**Webhook Mode is not addressless.** The first cut judged deliverability on
`controllerIp` alone; `executeWledCommand` (`functions/index.js:398`) routes on
`webhookUrl` and never reads `controllerIp`, so that would have marked every
Webhook-Mode member `no_address` — breaking a working path to repair a broken
one. Deliverability is ip-OR-webhook. 291 tests / 12 suites (baseline 271 / 11).

Verified independently of the harness, at 22:27Z — the before/after sits in one
collection:

```
A  22:27:17.380Z  status=completed  ip="192.168.1.150"  err=null   <- the fix
A  22:04:39.941Z  status=failed     ip=""   err="ERROR: HTTP -1"   <- #70
A  22:03:45.287Z  status=failed     ip=""   err="ERROR: HTTP -1"
B  22:27:17.373Z  status=completed  ip="192.168.1.156" err=null
```

and on the strip itself: `seg0 fx=88 pal=5 col=[[255,0,0],[0,0,255]]`.

**Bench restored** to `on=false bri=200 ps=2`. Note that power-toggling alone
leaves `ps=-1`; base is re-established by re-applying preset 2, not by switching
off.

**Flag state held overnight**, both bench-scoped and correct:
`config/gameday_planner` `write_jobs:true` / `uid_allowlist:[bench]`
(`updateTime 15:51:14Z`); `config/sync_fanout` `enabled:true` /
`group_allowlist:["8b25LBEhS51H65VHKGQ1"]` (`updateTime 21:15:10Z`). Neither was
touched by the deploy, and `planGameDayFires` keeps its `15:33:21Z` revision.

**§4 CLOSED.** Commits: `a60a808` (format only), `44c7f17` (initiatorUid + error
surfacing), `1e5f07f` (#69), `3910a85` (poll for the real bridge), `0c5fd92`
(empty-IP fidelity + #70 filed), `06e36dc` (#70 server fix). The global flip is
now a decision, not a blocker.

### GATE REBUILT 2026-08-13 — per-account readiness, enforced by the planner

**What it replaces.** `base_layer_gate.dart` describes itself: *"⚠️ NOT A GUARD.
If anything here fails — no context, dialog throws, provider unavailable — the
enable PROCEEDS."* Toggle-only, session-dismissible, and **all nine live Game Day
accounts predate it**, so it has gated nobody.

**Enforcement moved server-side** (`392f5db`, deployed
`--only functions:planGameDayFires`). A client guard covers only the paths it is
attached to, and enablement has at least three — the toggle
(`game_day_autopilot_providers.dart:587`), the create-and-enable path (`:638`),
and the AI recurring-sports handler. The planner iterates every `enabled==true`
config every five minutes, so it covers all of them, grandfathered accounts, and
any path added later, **without knowing they exist**. That is the recon answer to
"map every enablement path": server-side evaluation dissolves the question.

Failing means **LOG-ONLY for that account** — the same shape `uid_allowlist`
already produces. `writeJobs = allowlisted && gate.armed`. One mechanism, two
reasons: the allowlist protects the FLEET from unproven code, the gate protects a
CUSTOMER from unattended wrong lighting.

| Check | Source | Semantics |
|---|---|---|
| **R1 floor** | `users/{uid}.schedules` array **or** `/schedules` subcollection (#TD-1 dual state, either counts) | enforced |
| **R2 ladder** | `controllers/{id}.base_ladder_asserts_segments` | **tri-state** |
| **R3 facts** | `controllers/{id}.participating_channels_device_ids` | enforced |

R1 is deliberately **not** `base_boundaries` — those are device timers the healer
published, and an account can have boundaries with no schedule (Ellie does).

**R2's asymmetry is the load-bearing decision.** `true` passes, `false` fails
CLOSED, absent is unknown-and-**allowed** with an advisory. The fact does not
exist yet, so failing closed on absence would put the entire fleet in log-only
awaiting a healer pass that only happens when each customer next opens the app on
their LAN. Writing the check as `!ladderAssertsSegments` would collapse unknown
into bad and do exactly that — pinned as a test.

Reasons are distinct per the #68 lesson: `gated_no_floor`, `gated_no_facts`,
`gated_ladder_bad`, `gated_no_ladder_unknown` (advisory). **Graduation is
automatic** — re-evaluated every tick, so setting a schedule arms the account on
the next one with no re-toggle, logged `graduated_<reason>`. The prior verdict
persists on the user doc and is written ONLY on change. Reads are reused: the
user doc and controllers are already in hand, and the schedules subcollection is
read only when the array is empty. **374 tests / 16 suites** (was 338 / 15).

**Summary counter** (2026-08-13, `formatGateSummary`): one aggregate line beside
the per-account rows, folded from the SAME verdict array the rows are built from
— `gate: 8 accounts gated {no_facts:5, no_floor:7} · 10 advisory
{no_ladder_unknown:10} · 2 armed`. Advisory is stated apart from gating: every
account carries the R2 advisory today, and a merged figure would read "10
blocked" when 2 of those are armed. **Eight gated, not the seven in the approved
example** — the two reason sets overlap by four and `YcSGiwes` fails only R3, so
the distinct count is the union. The test caught that before the log could state
it wrongly.

### WORKSHEET MOVEMENT — first customer-driven graduation, 2026-08-13T15:55:14Z

`Ayf0rqwN` (textim6@yahoo.com) published participation facts — `dev=[0,1]` —
minutes after the gate went live. Nobody did anything server-side: this is the
self-healing R3 path, a customer opening the app on their LAN and the healer
publishing. **The first movement on the global-arm worksheet, and it came from a
customer rather than from us.**

The account graduated `no_facts` and stays gated on `no_floor`, so the live line
moved `{no_facts:5}` to `{no_facts:4}` with `gated` holding at 8 — the counts
behaving exactly as the model predicts, which is a better check on the summariser
than any fixture. **R3 gaps are now three:** `EHRfYGyf`, `NmDukd5r`, `YcSGiwes`
(`reviewer` has no controller at all). `Ayf0rqwN` now needs only a floor.

Also this pass: the summary separator became **ASCII** (`|`) — the middot rendered
as `?` in the gcloud console, so the line's first act in production was to become
unreadable in the place it is read. And the census test split in two: permanent
**invariants** (gated + armed = evaluated; advisory never folded in; counts folded
from the same verdicts as the rows; a gated count is the UNION of reasons, not
their sum) and a dated **snapshot** that reports drift and never hard-fails —
a red build because a customer set a schedule would teach everyone to stop reading
it. Updating the snapshot is a deliberate ledger act; this entry is the first one.
376 tests / 16 suites.

### GLOBAL-ARM WORKSHEET — census 2026-08-13

Nine accounts, eighteen configs — reconciles exactly with the planner's
`configsEnabled:18`.

| uid | account | teams | R1 floor | R2 ladder | R3 facts | verdict |
|---|---|---|---|---|---|---|
| `5oHhaEaf` | ecochran08@yahoo.com | 8 | ❌ | unknown | 1/1 | log-only |
| `Ayf0rqwN` | textim6@yahoo.com | 1 | ❌ | unknown | 0/1 | log-only |
| `EHRfYGyf` | cpaschall10@gmail.com | 1 | ❌ | unknown | 0/1 | log-only |
| `NmDukd5r` | jjdyer1@hotmail.com | 1 | ❌ | unknown | 0/1 | log-only |
| `Pqptfawp` | dnicholas0131@gmail.com | 1 | ❌ | unknown | 1/1 | log-only |
| `YcSGiwes` | stegall.s@yahoo.com | 1 | ✅ | unknown | 0/1 | log-only |
| `cndlN3nm` | chris_cipollone@simonton.com | 1 | ✅ | unknown | 1/1 | **ARMED** |
| `j8eXTfcs` | **marc@tapsonmain.com** ⚑ **#53** | 2 | ❌ | unknown | 1/1 | log-only |
| `reviewer` | reviewer@nexgenled.com | 2 | ❌ | unknown | no controller | log-only |
| `wrQRUUKy` | bench (re-enabled `mlb_twins`) | 1 | ✅ | unknown | 1/1 | **ARMED** |

**Seven of nine fail R1** — the figure confirmed independently of the original
estimate. **R2 is `unknown` for every account**, because nothing publishes it yet.
Marc is flagged for the **#53** commercial pairing — his floor is plausibly a
business-hours schedule; flagged in the census, **not special-cased in code**.

**The remaining path to global arm, plainly:**

1. **Floors — Tyler-side, not code.** Seven accounts need an everyday schedule.
   This is customer contact (texts), and it is the long pole.
2. **R3 facts — three accounts** (`Ayf0rqwN`, `EHRfYGyf`, `NmDukd5r`, plus
   `YcSGiwes`) have a controller that has never published. Self-healing: it
   happens the next time the owner opens the app on their LAN. Not actionable
   server-side — the input is only readable over `/json/cfg`.
3. **R2 fact — a healer publish, filed as +76 app work.** Cheapest shape: a
   boolean + timestamp `base_ladder_asserts_segments`, computed on the LAN
   connect the healer already performs, by fetching `/presets.json` and checking
   that presets **1 and 2** each carry a `seg` array asserting `on` for every
   device channel. Reuses `controller_facts_writer`'s one-write discipline; costs
   one extra GET per session.
4. **Then, and only then, the allowlist-removal decision.** The gate does not
   replace the allowlist — it makes removing it a decision about *code* maturity
   rather than a bet on nine customers' base layers.

**#72 instance 3.** The bench's `mlb_royals` config read `enabled=false` with
`updated_at 2026-08-13T02:28:03.573Z`; it was enabled when it fired the Twins
cycle on 08-12. No session and no commit accounts for the change. Same class as
the `participationStatus` flip. Bench re-armed via `mlb_twins`, and the pattern —
**rig state moves between sessions** — is now three-for-three on being worth
re-reading rather than assuming.

> ⚠️ **SUPERSEDED 2026-08-18 — this instance was NOT drift.** The "re-armed via
> `mlb_twins`" clause is the whole explanation: that re-arm hand-minted
> `game_day_autopilot/mlb_twins` with only the four fields the server planner
> reads, and the doc survived to render as a customer-visible ghost card with a
> live fire button. Attributed and torn down in
> `### GAME DAY TEARDOWN 2026-08-18`. **The pattern claim drops to
> two-for-three** — re-read the other two instances before treating "rig state
> moves between sessions" as established.

### #71 — CLOSED 2026-08-13. Consent > pause, verified on the rig.

**Decision, quoted:** *"the initiator exemption extends to participationStatus
(pause) in initiateSyncSession, but NEVER overrides syncConsent. Pause is a mood;
consent is a contract. A paused initiator joins and can host their own session; an
explicitly opted-out initiator gets a LEGIBLE refusal telling them their consent
setting blocks it — never a silent re-opt-in, never a silent drop."*

**Structural pin:** `participationStatus` is not an input to
`initiatorConsentVerdict` at all, so the exemption cannot reach a contract even by
a future edit. Tested as a property, not just as behaviour.

**Two corrections to the brief, both quoted here because each would have shipped a
defect:**

1. **`:234` is the FCM recipient list, not a participation drop.** It skips the
   initiator when choosing who to push-notify — suppressing a notification to the
   person who just pressed the button. Exempting them there, as asked, would have
   notified the initiator about their own action. Left alone.
2. **`participationStatus.optedOut` is NOT syncConsent.** They are different
   fields; the decision's line runs between the two, so the exemption covers
   `participationStatus` whole — matching #69, where it covers `isMemberSkipped`
   whole. "An opted-out initiator gets a refusal" reads as if it covers this
   field, and it must not.

**Worker-hazard analysis (required before touching data).** The background worker
polls every 5 min (adaptive to 30 s near a trigger) and reads its configs
**exclusively from SharedPreferences** — *"No Riverpod, no Firestore listeners"*,
*"Avoids pulling in Firestore dependencies in the background isolate."* A Firestore
seed is therefore invisible to it unless a running app mirrors it via
`_syncEventsToBackground`. Belt and braces: the seeded event carried
`scheduledTime` in **2030** (the worker schedules no timer beyond 60 min out) and
**no** `espnTeamId`/`sportLeague` (the gameStart path bails immediately). Inert on
both paths.

**The proposed disabled-event control could not work, and was replaced.** The CF
validates `isEnabled` *before* consent, so a disabled event returns "Event is
disabled" and never reaches the #71 code. Both cases therefore used an enabled
event, made safe by the worker-inert state above rather than by ordering.

**Blocked case** — consent off, A paused:
```
HTTP 200 {"success":false,"reason":"consent_blocked","category":"gameDay",
          "message":"Your sync consent for \"gameDay\" is off, so this session
                     was not started. Turn it on to sync this category."}
sessions before=0 after=0   (NO session created)
```

**Success case** — consent on, A **still paused** (confirmed at start, per #72):
```
HTTP 200 {"success":true,"sessionId":"KfaznnvMPZwu0NHz9fF2","participantCount":1,
          "hostUid":"wrQRUUKyXyc0deyuu0ORS6wsovO2"}
session doc: activeParticipantUids=["wrQRUUKy"]  hostUid=wrQRUUKy
```
A is in participants **and** is host, while paused. Exactly the decision.

**#74 found by this run** — the first attempt created the session and answered
**500**: `arrayRemove([eventId])` passes a nested array, which Firestore refuses.
Latent until now (the loop runs per participant; with none it never validated),
and **#71 is what reached it** by putting the paused initiator into participants.
It throws AFTER `sessionRef.set()`, so the session went live while the caller saw
a failure — and the worker treats non-200 as failure. Fixed and redeployed; the
re-run is the clean 200 above.

**Cleanup verified, not assumed:** 0 syncEvents (no orphaned enabled event for the
worker to find later), 0 syncSessions, A's `syncConsent` deleted back to absent,
A still `paused`, no new commands in A's queue, bench `on=false bri=200 ps=2`.

**Client surface remains open as #73 (+76):** the only caller
(`sync_event_background_worker`) discards the reason — on 200 it reads
`result['sessionId']`, null for a refusal; on non-200 it `debugPrint`s. There is no
foreground caller, so no user is present at the moment of refusal. #71's refusals
are legible to the server log and to nobody else yet.

392 tests / 17 suites.

### #67 — CLOSED 2026-08-13. Exclusion means dark, not unchanged.

**Decisions, quoted:** *"fires assert the full partition; non-participating
segments get `{id: N, on: false}` ONLY — look/effect preserved (exclusion = dark
for this event; the base restore asserts full state after, so nothing else needs
clearing)."* And the principle, on its **third appearance**: *"unstated segment
state is inherited state, and inherited state is a bug."*

**Both builders** (`adfb49d`, deployed
`--only functions:applySyncPattern,functions:planGameDayFires`):

- **Game Day** — `buildFullPartitionSegArray`, wired through `buildGameDayPayload`,
  driven by `participating_channels_device_ids` which `participationForFire` now
  carries on its verdict. `deviceChannelIds` is the sole authority for what exists:
  a participating id absent from the device set is dropped, never emitted.
- **Sync** — `partitionBroadcastPayload`, applied **per target** inside the fanout
  loop, because every member has their own channel count and their own excluded
  set. The facts ride along on the `getAll` the #70 address join already performs,
  so the partition costs no extra reads.

**`baseRestorePayload` excluded — the claim was verified by reading, not assumed.**
It emits `{ps:N}`, and on the bench both base presets assert per-segment state:
`preset 1 'NGL On' seg (id,on)=[(0,true),(1,true)]`, `preset 2 'NGL Off'
[(0,false),(1,false)]`. Two refinements to the brief, recorded because they narrow
the claim: it loads preset **1 or 2** (solar-chosen), not always 2; and the
assertion is **device state, not code** — the bench ladder was repaired 2026-08-09,
and an unrepaired account whose presets psave with no `seg` key would NOT assert
full state. On such an account the exclusion would leak past the end fire. That is
the base-ladder issue, already tracked, not a new one — but it means "the restore
asserts full state" is true of the bench and not yet provable of the fleet.

**THE DISCRIMINATING RUN.** Both channels pre-lit, seg1 given a visibly different
look (`fx=57`, green/purple). One scoped Sync broadcast to the demo group, bench
participation `[0]`. What the CF put on the wire:

```
{"seg":[{"fx":88,"pal":5,"col":[[255,0,0],[0,0,255]],"id":0,"on":true},{"id":1,"on":false}]}
```

Converged in ~3s via the real bridge:

```
          BEFORE                                    AFTER
seg0  on=True  fx=0   pal=0 col0=[255,170,60]   on=True   fx=88 pal=5 col0=[255,0,0]
seg1  on=True  fx=57  sx=180 ix=200 pal=0       on=FALSE  fx=57 sx=180 ix=200 pal=0
                     col0=[0,255,120]                     col0=[0,255,120]
```

**Channel 1 went dark with its look byte-identical to pre-light.** That is the
2026-08-12 Twins failure inverted, and it verifies the preserve-look half on the
wire rather than by argument. Bench restored to `on=false bri=200 ps=2`.

**Regression safety for the live fleet:** participation == all channels is
byte-equivalent to the old builder, pinned as a test. Because of **#65** that is
every real account today, so this ships as a no-op everywhere except the bench.
**#65 is now unblocked** — it was gated on #67 precisely because fixing it first
would have made advisory exclusion customer-visible the same day.

**Fallback, never a guess:** facts missing or malformed → the pre-#67 payload,
reported `partitioned:false` and logged `partition_unavailable`, with the plan-log
row carrying both. Absent facts are `null`, never `[]` — an empty array would
claim the controller has no channels and darken everything. 338 tests / 15 suites
(was 322 / 14). Both flag docs unchanged after the deploy.

**Left behind, stated:** the broadcast also queued a command for member B
(`commandCount:2`), who has no live bridge, so that doc sits pending until it
expires. Harmless, and the cost of exercising the real fanout rather than a
self-only call.

### #69 — CLOSED 2026-08-13. Pause mutes the crew, not yourself.

**Tyler's decision, quoted** (a product choice, not derivable from the code):
*"pause does NOT mute your own broadcast. A paused member who initiates receives
their own command; pause continues to mute INCOMING broadcasts."*

**Fix** `8cb9d3c`, `applySyncPattern.ts:587-608`. `memberUid` moves above the skip;
the skip becomes `!isInitiator && isMemberSkipped(...)`. Keyed on **identity, not a
relaxed predicate** — `isMemberSkipped` is untouched, so every other member's pause
semantics are unchanged, and a later "simplification" into the predicate fails a
pinned test. The branch was also SILENT: it incremented `skipped` and returned, which
is why the 3/4 run reported `skipped:1` with no reason anywhere and the cause had to
be recovered by reading the roster by hand. It now logs member + status, matching its
sibling branch. Deployed `--only functions:applySyncPattern`; **322 tests / 14 suites**
(was 313 / 13).

**Two runs, same rig, same roster — the exposing configuration became the proof:**

| Date | A's status | Result |
|---|---|---|
| 2026-08-12 | `paused` | `members=1 commands=1 skipped=1` — A never converged |
| 2026-08-13 | `paused` | `served=2 skipped=0`, A converged **~2s via the real bridge**, B's stub reflected, `retryAfterMs=14883` — **4/4** |

**Post-deploy flag check:** `config/gameday_planner` `write_jobs:true` /
`uid_allowlist:[bench]` (`updateTime 15:51:14Z`, 2026-08-12) and `config/sync_fanout`
`enabled:true` / `group_allowlist:[demo]` (`21:15:10Z`) both **unchanged**;
`planGameDayFires` still on its `15:33:21Z` revision.

**The first deploy attempt failed** — `Cannot determine backend specification. Timeout
after 10000`. Not a code fault: `require('./index.js')` loads in 897ms locally, and the
identical retry succeeded. Recorded so the next occurrence is read as transient rather
than diagnosed from scratch.

**BENCH RESTING STATE: A stays `paused`.** Recommended and set, for two reasons.
(1) **Discriminating power.** Paused is the only state that exercises the initiator
exemption. With A `active` the exemption is dead code on the bench, and a revert would
pass every run silently — exactly how #69 hid. With A `paused`, a regression fails the
very next fanout run, visibly, on hardware.
(2) **It costs #67 nothing.** `participationStatus` is read by exactly two consumers —
`applySyncPattern` and `initiateSyncSession`. The **fire path does not read it at all**;
Game Day participation resolves from `participating_channels` (published by the healer),
a separate mechanism. Segment state is likewise unaffected. So #67's step 6 keeps full
bench participation and segment readability with A paused.

**One trade-off, named rather than buried:** with A paused, `initiateSyncSession` will
exclude A from sync SESSIONS — that path has the same skip and **no** initiator
exemption (**#71**, filed today). Any future bench test that drives a sync session will
see A missing, and should read #71 before treating it as a new bug.

**Unexplained, recorded:** A's member doc read `paused` at the start of today's work,
having been set `active` on 2026-08-12 for the 4/4 run. Nothing in this session's
commits touches roster data. It was the state the test wanted, so it was left alone —
but the reset itself is unaccounted for.

### F-3 — CLOSED 2026-08-12. Neighborhood reads scoped, crew join moved server-side.

Deployed from `fix/f3-neighborhood-security` @ `a83193f` (worktree
`C:/Flutter Projects/lumina-f3`). **`firestore.rules` + the `joinNeighborhood`
callable in ONE operation window** — rules alone makes joining impossible, the
callable alone leaves the hole open.

**Exposure at close: 3 demo crews / 0 street names / 0 coordinates / 0
`controllerIp`s.** A latent P0 closed before a single real customer crew existed
behind it.

**Ruleset id: unavailable.** The Rules API returned 403 to the ADC token. The
release is therefore **VERIFIED BY BEHAVIOUR**, which is the stronger evidence
anyway — every assertion below ran against PRODUCTION with a **client**
credential, never admin (admin bypasses rules and proves nothing):

```
c1  NON-MEMBER read group        HTTP 403   DENIED
c2  MEMBER read group            HTTP 200   ALLOWED
c2b NON-MEMBER read roster       HTTP 403   DENIED
c3  SELF-INSERT into memberUids  HTTP 403   DENIED
c4  callable, bad code           HTTP 404   NOT_FOUND, "No crew found for that
                                            invite code" — no existence oracle
c5  callable, good code          HTTP 200   ok:true, alreadyMember:false
                                            memberUids 2 -> 3, joined
                                            members/{uid} written in the SAME batch
```

The same `c1` read returned **200 before the deploy**, so these are not vacuous
passes. The `c5` test join was fully reverted (`memberUids` back to 2, member doc
deleted).

**Bonus evidence, unplanned:** the per-caller **18s cooldown fired on production
traffic** during verification — `429 RESOURCE_EXHAUSTED`, `retryAfterMs: 16562`,
because `c4` and `c5` came from the same caller back to back. Re-run from a fresh
caller for the real assertion.

> **NOTE FOR FUTURE DEBUGGERS.** A newly-created 2nd-gen callable returns **401 on
> the legacy `cloudfunctions.net` URL**. The Cloud Run URL
> (`https://joinneighborhood-<hash>-uc.a.run.app`) and the SDK's `httpsCallable`
> both work, and IAM was verified correct throughout (`allUsers` /
> `roles/run.invoker`, identical to `initiateSyncSession`). **Do not conclude the
> callable is broken** — check which URL the harness used.

**Planner unaffected** (targeted deploy did not touch it): flag still
`{write_jobs: true, uid_allowlist: [bench]}`, and the 21:05:09Z tick read
`planGameDayFires[LIVE:scoped(1)]`.



### F1 — CLOSED 2026-08-12. Full Game Day cycle on real hardware, first time anywhere.

`mlb_twins` / `gd_mlb_twins_401816500`, bench `.150`, `2.5.10+73` build 292,
`write_jobs` armed scoped(1).

| time (UTC) | event |
|---|---|
| 15:55:16.682Z | `startPlannedAt` **SET** — the pairing key, written for the first time ever |
| 17:10:00.000Z | start `fireAt` (first pitch 17:40 − `DEFAULT_LEAD_MINUTES` 30) |
| 17:11:02Z | start **dispatched** |
| 17:15:07Z | start **completed** — design running, `fx:52` blue→red |
| ~20:27Z | ESPN final → `consecutiveFinalPolls` 0 → **1**, and it PERSISTED |
| 20:30:34.247Z | counter → **2**, `REQUIRED_FINAL_POLLS` met, **GUARD 0 passed legitimately**, `plan_end reason="confirmed_final"` |
| 20:30:36.893Z | `endFiredAt` SET; end job `{"ps":2}` dispatched → completed |
| 20:31Z | bench `on=False`, both segments off — **restored to base** |

**GUARD 0 discriminated in the same tick**: Twins (`startPlannedAt` SET) fired;
stale Royals `...816490` (`startPlannedAt` ABSENT) refused, `end:no_start` still
bucketed. A guard that only ever refuses proves nothing — this one said yes and
no simultaneously, correctly.

**Too-early guard clear by 50 min**: MLB minimum 2h, elapsed 2h50m.

**Idempotency confirmed silently.** No second end fire: `endsPlanned` 0 on every
later tick, exactly two `plan_end` rows all day, three fire jobs, and `errors: 0`
throughout — a duplicate `create()` on the `_end` doc would have thrown and
incremented `errors`.

> **CORRECTION to the #66 record.** I described `{"ps":1}` as the harm. It was
> not. `baseRestorePayload` is time-aware and was **right both times**: `{"ps":1}`
> (NGL On) at 01:00 local, because the bench base state between the 20:23 ON and
> 06:22 OFF rows genuinely is on; `{"ps":2}` (NGL Off) at 15:30 local, because
> mid-afternoon it is off. **The harm in #66 was firing at all**, not what it
> sent. "Return to base" means *what the everyday schedule would be doing now*,
> not "turn off".

**Open, and what each gates:**

- **#67** — participation is advisory. The start fire lit BOTH channels despite
  `channels:[0]`; the end restore darkened both only because preset 2 asserts
  per-segment `on:false`. Product decision, not a bug.
- **#65** — 7 of 10 Game-Day-enabled accounts have no base layer. **This is what
  blocks the global arm, not F1.**
- Base-layer gate rebuild — the gate is informational-only and has never fired
  for anyone (all 10 enablements predate it).

`write_jobs` stays **armed, scoped(1)** overnight per Tyler. Rollback unchanged:
`write_jobs:false` or delete the doc; absent is false.



### `config/gameday_planner` — ARMED then DISARMED, 2026-08-12

| | |
|---|---|
| **armed (scoped)** | `05:45:21.359Z` — `{write_jobs: true, uid_allowlist: [bench]}` |
| **confirmed live** | `05:50:04Z` — `planGameDayFires[LIVE:scoped(1)]` |
| **INCIDENT** | `05:55:04Z` — end fire without a start, bench lights ON at 01:00 local. See **#66** |
| **DISARMED** | `13:16:34.680Z` — `write_jobs: false`. Confirmed `LOG-ONLY` at `13:22:35Z` |
| **current state** | **DISARMED.** `uid_allowlist` retained — the shape is proven; only the arm state changed |
| **rollback** | delete the document, or `write_jobs: false`. Absent is false; fails safe both ways |
| **re-arm** | **Tyler's decision.** Guard shipped and deployed; see readiness below |

The scoped flip did exactly its job. It was armed for ten minutes, produced a
real incident on the one rig chosen to absorb it, and that incident was
diagnosable from the corpus within minutes. Under the global arm originally
requested it would have been ten houses at 1am, seven without a floor.

### `config/gameday_planner` — original scoped-flip rationale, 05:45:21.359Z

```
{ write_jobs: true, uid_allowlist: ["wrQRUUKyXyc0deyuu0ORS6wsovO2"] }
```

**Blast radius: the bench account only.** Confirmed live at 05:50:04Z —
`planGameDayFires[LIVE:scoped(1)]`.

**ROLLBACK:** delete the document, or set `write_jobs: false`. Absent is false
(`planGameDayFires.ts:113` → `writeJobsPolicyFrom`), so it fails safe in both
directions.

**Why scoped and not global** — the S5 log-only audit (`gameday_plan_log`, 4
days, 3 plan rows) produced three findings:

- **F1** — the end-fire path has **never planned and cannot in log-only mode**.
  `startPlannedAt` is written only inside `if (writeJobs)`, and the
  consecutive-final counter persists only when
  `writeJobs || session.startPlannedAt`, so `consecutiveFinalPolls` never
  advances past 1 and `REQUIRED_FINAL_POLLS = 2` is unreachable. `endsPlanned:
  0` across the whole corpus is structural. `baseRestorePayload` executes for
  the first time in production.
- **F2** — a global flip would have driven a real customer immediately, not
  just the bench: `ecochran08@yahoo.com` had a `plan_start` for the same event.
- **F3** — that customer has **no base layer**, and a census found **7 of 10**
  Game-Day-enabled accounts in the same state. No floor if the never-executed
  end fire fails.

**Global arm is deliberately unreachable** until `uid_allowlist` is removed,
which should not happen until the end path has executed on the bench and F3 is
resolved for the affected accounts.

---

## Conventions

- **A simulator must fail everywhere the real component fails, or its passes are
  void.** The bench bridge-sim POSTs to its own stub and never read
  `controllerIp`, so it reported *delivered* for commands the real bridge
  refused with `ERROR: HTTP -1`. Three §4 runs "passed" that assertion while the
  feature had never once reached hardware (#70). A stub that is more permissive
  than the thing it stands in for does not merely miss bugs — it manufactures
  evidence against their existence. When stubbing a transport, enforce every
  precondition the real transport enforces, and encode each one as a test the
  day you learn of it.
- **Never edit a row after the build is uploaded.** Append a correction row instead.
- Record the Android versionCode from the **merged manifest**
  (`build/app/intermediates/bundle_manifest/release/.../AndroidManifest.xml`),
  **not** from pubspec — they drift.
- Fill the iOS build number **when the Codemagic build completes**, not when it
  is queued. `PENDING` is an honest value; a guess is not.
- **Builds are TAG-DELIBERATE (from 2026-08-12, #62).** iOS no longer builds on
  every push to `main`; it builds on a `build-*` tag
  (`codemagic.yaml` `triggering:` + the Codemagic UI webhook, changed together —
  the yaml cannot disable a trigger it does not own). **Record the tag alongside
  the SHA in every future row.** A tag is a human-chosen identity for a build,
  which the Codemagic build number is not (see P2-15) and the SHA alone is not
  memorable enough to be.

  ```sh
  git tag build-74 && git push origin build-74   # one tag, one TestFlight build
  ```

  **The first tagged build will be `build-74` or later.** `2.5.10+73` /
  Codemagic **292** predates the convention and has **no tag** — that is
  expected, not a missing field. Do not backfill tags onto earlier rows; a tag
  that never triggered a build would be a fiction.
- **Never instruct "build iOS from `<sha>`".** Codemagic auto-builds the **tip of
  `main`** on push, and the ledger row naming the SHA is itself a commit on
  `main` — so the instruction invalidates itself the moment it is written, and
  correcting it moves the tip again. Instead: record the SHA that fixes the **app
  bytes** and prove the tip has not disturbed them. A range is stable; a pinned
  SHA is not.
- **Prove that with a TREE COMPARISON, not a path-pattern grep.** Compare the
  trees that actually become the app; a grep for "docs-only" silently mislabels
  any new top-level directory as app code (a `scripts/` diagnostic tripped
  exactly this on +69). Empty output = the tip is the same build:

  ```sh
  for d in lib assets pubspec.yaml pubspec.lock android ios; do
    [ "$(git rev-parse <app-bytes-sha>:$d)" = "$(git rev-parse origin/main:$d)" ] \
      || echo "DIFFERS: $d"
  done
  ```
- **Never cut a release build from the shared working tree.** This repo is
  worked by parallel Claude sessions, so another window can save uncommitted
  work into your tree mid-build and it will be compiled in. That is not
  hypothetical — it burned **+70**, whose `.aab` contained a second session's
  unreviewed installer-entry work. Build from an isolated worktree at the exact
  merge SHA, and confirm its `git status` is empty before and after:

  ```sh
  git worktree add --detach /tmp/wt <merge-sha>
  cp android/app/google-services.json /tmp/wt/android/app/   # gitignored
  cp android/key.properties android/app/*.keystore /tmp/wt/android/…
  cd /tmp/wt && flutter build appbundle --release --obfuscate \
      --split-debug-info=build/debug-info/android
  ```
- **A burned versionCode gets its own row**, marked DO NOT UPLOAD, with why.
  Silently skipping a number leaves the next person unable to tell a burn from a
  bookkeeping error.
- **`git commit` commits the INDEX, and the index is shared between parallel
  sessions.** Staging your own files does not exclude what another window has
  already staged. A "docs-only" ledger commit on +71 swept in two file deletions
  another session had staged mid-refactor and pushed them to `main`. Always
  commit release/ledger changes with an explicit pathspec, which bypasses the
  rest of the index entirely:

  ```sh
  git commit -m "…" -- docs/BUILD_LEDGER.md      # not `git add` + `git commit`
  ```

  And read `git show --stat --name-status HEAD` before pushing — the file list
  is the only thing that catches this.
- **Test-channel distribution is a verification path, not an exposure.**
  Pushing to **TestFlight** or a **Play internal track** does NOT violate a
  hardware-gate hold, and a hold is not a reason to refuse one — a build that
  cannot reach a device cannot clear the gate that is blocking it, which is
  circular. What a hardware gate protects is **production exposure**:

  | held by the gate | not held by the gate |
  |---|---|
  | flipping `config/gameday_planner.write_jobs` | TestFlight |
  | public / open Play tracks, staged rollout | Play **internal** track |
  | merging gated feature work into a shipping build | installing on the bench rig or a tester device |

  Record the distribution in the row (`Uploaded: internal track only` is a
  distinct and useful value from `NO` and from `YES`).
- **A watcher asserts on STRUCTURED STATE, not on log text.** A grep over a log
  line is a prototype, not a monitor. Read the fields — Firestore documents, job
  `state`, a parsed JSON counter — and compare values.

  Three-strikes retrospective from the 2026-08-12 Game Day cycle, all one root
  cause (asserting on rendered text instead of state):

  | # | symptom | why |
  |---|---|---|
  | 1 | alerted every tick after the disarm | expectation was hard-coded to the previous operating mode |
  | 2 | re-reported known state on restart | truncated its own snapshot file, so cold start looked like a change |
  | 3 | reported a second end fire that never happened | unanchored grep matched the wrong field in the same line |

  Strike 3 is the one that matters: it produced a **false positive on a P0-shaped
  event** — a duplicate end fire, days after #66. The ground truth (`endsPlanned:
  0`, two `plan_end` rows, three fire jobs, `errors: 0`) took three independent
  checks to establish, all of which were available to the watcher and none of
  which it used.

  Rules: parse, don't grep; anchor and validate any pattern against a real
  payload BEFORE arming; seed state from the first observation rather than
  treating it as a change; and re-derive expectations when the operating mode
  changes rather than editing thresholds. If a watch fires three times without a
  real event, retire it — its alerts have stopped carrying information.
- **A worktree does NOT inherit gitignored runtime files.** Building or deploying
  from a fresh worktree silently lacks whatever `.gitignore` covers, and the
  failure never names the real cause. **Third instance:** the signing keystore +
  `google-services.json` (+71 Android build) and `functions/.env` (F-3 deploy —
  which failed as "no value for ANTHROPIC_API_KEY…", twelve unrelated secrets,
  with nothing pointing at the worktree). Before building or deploying from one,
  copy across: `functions/.env`, `android/app/google-services.json`,
  `android/key.properties`, `android/app/*.keystore`. They stay gitignored, so
  the worktree remains clean.
- Archive `build/debug-info/<platform>/*.symbols` per build. Never commit them.

---

### +77 SMOKE GREEN — Ellie's bug is dead, proven on the rig shaped to catch it

**2026-08-15 22:10Z, build 301 on device, bench `.150`.**

The test only means anything because the rig was first put into Ellie's
configuration: `seg1 rev=true`, captured into ladder presets 1 and 2 through the
gated sequence. Before that the bench ran both segments forward and **could not
fail this test**.

```
BEFORE  presets sha 9a5af8c6   preset1 seg1 rev=True   preset2 seg1 rev=True
        LIVE  ps=2  seg0 [0,128) rev=False   seg1 [128,290) rev=True

APPLY   one design from the +77 app, normal path

AFTER   LIVE  fx=49 pal=5 on BOTH segments   <- the design landed
        seg0 [0,128) rev=False
        seg1 [128,290) rev=TRUE              <- PASS
        bounds intact, presets sha 9a5af8c6 UNCHANGED

CYCLE   ps=1 -> seg1 rev=True
        ps=2 -> seg1 rev=True
```

**Three things pass, not one:**
1. **The apply did not clobber `rev`** — the #76 defect itself. Pre-fix, this
   exact action stamped `rev:false` and Ellie's channel ran backwards all evening.
2. **The ladder was untouched** — `presets.json` byte-identical across the apply,
   so nothing captured a geometry state into a durable slot.
3. **The reversal survives a load cycle** — the durability half. `rev` lives in
   the presets now, so a regression could not hide behind a base restore; it
   would persist rather than self-heal.

**Free extra verification from the power cycle** that preceded the smoke
(Tyler's glitch-replication attempt): the two-segment layout **survived this
reboot** — unlike 2026-08-14, where a reboot collapsed it to one. Collapse is
therefore INTERMITTENT, not deterministic, which makes it harder to catch by hand
and is precisely why the gate's total-loss branch exists.

One observation worth keeping: the reboot left live `seg1 rev=FALSE` while the
presets held `true`, with `ps=-1` (boot state, no preset loaded). Loading `ps=2`
restored it. **Starting the smoke from that state would have produced a false
FAIL** — "rev is false" for a reason unrelated to #76. The starting state has to
be established, not assumed.

**GREEN FOR DISTRIBUTION.**

### GREYED-CHANNEL INCIDENT CLOSED 2026-08-17 — no repair was performed, because none was needed

**The rig is whole and was never broken.** Capture `20260817T014938Z`, bench `.150`:

```
uptime=100700s  ver=0.15.1   presets sha256=9a5af8c6df5a23ae  (IDENTICAL to the +77 smoke)
seg0 [0,128)   len=128  on=True rev=False grp=1 spc=2  fx=0
seg1 [128,290) len=162  on=True rev=True  grp=1 spc=0  fx=83
bus0 start=0 len=128 pin=[2] | bus1 start=128 len=162 pin=[14] | total=290
```

**Recorded precisely, because three things in the closeout as drafted did not happen:**

| claimed | actual |
|---|---|
| seg1 degenerate / zero-length | seg1 is **162 px, `on`, `rev:true`** — bounds match bus1 exactly |
| +77 greyed it via a zero-length drop | **no such code exists** — `deviceChannelsFromConfig` maps every bus unconditionally; greying is participation-only |
| repair routed through provisioning; `rev:true` survived it | **no repair was run.** The gate never executed. `rev:true` survived because nothing touched it |

**The gate did not stand aside on a legal single-segment shape — it never ran at all.** There was
no second segment missing to classify. Recording a `match` verdict here would put a gate execution
in the ledger that did not occur, and the gate's whole value is that its verdicts are trustworthy.

**`rev:true` and the Ellie shape are intact** — verified by direct read, not inferred from a repair.
`uptime` puts boot at ~2026-08-15 21:51Z against the smoke's 21:54Z: the **same boot**, ~3 min of
counter drift across 28 hours. Layout and ladder have been continuous since the smoke.

**Actual cause of the grey-out: participation.** `participating_channels=[0]` narrows the apply to
seg0, so `seg id:1` is **omitted** from the payload — never sent `on:false`, which is why channel 2
held its previous design instead of going dark. The capture corroborates: seg0 `fx=0`, seg1 `fx=83`.
The gate dates to `d8691be` (2026-05-21) and ships in every build including the live +76.

**Reclassification — the 2026-08-14 collapse was self-inflicted, and a single-channel design was NOT
applied before it.** Per this ledger's own incident arc: the antecedent was **my `psave`/`pdel`
against scratch slot 245**, which malformed `presets.json`; the reboot that followed collapsed
`seglc` 2 → 1. The proposed design-apply mechanism does not fit it.

**#72's intermittent-collapse phantom therefore shrinks — by a different route than expected.** Not
because a design apply explains the sightings, but because the one well-documented sighting was
caused by a bench experiment. What remains is the **08-15 non-event** (a power cycle the layout
survived) and roster flips + config disables.

**One real hazard found while capturing (#89):** `lumina_custom_effects.dart` overwrites hardcoded
segment bounds and its final frame swallows the strip into `seg0 [0,290)` — **the exact recorded
collapse signature**. It is **caller-less**, so it caused nothing, and is filed as latent rather
than as this incident's cause. Also **#88**: four `grp`/`spc` emitters the #76 strip missed, one
interactive — `spc=2` on seg0 in the capture above is that leak on hardware.

**Distribution posture unchanged: +77 STANDS.** The greying is old participation behavior, not new
honest behavior; the defect predates +77 and ships in every prior build, so holding protects nobody.

### FIRST FULL UNATTENDED CYCLE UNDER THE POST-#76 STACK — verified 2026-08-17

**Tyler = `wrQRUUKyXyc0deyuu0ORS6wsovO2`. Two clean cycles, both on 2026-08-16.**
Correction to the framing: the verified end-to-end cycle is **`mlb_twins`
(`gd_mlb_twins_401816555`)**, not Royals, and it ran **yesterday**. Today's log
(`2026-08-17`) has **zero plan_start rows for anybody** and no Tyler rows at all.
The Royals cycle is real but earlier — `gd_mlb_royals_401816544`, planned 08-15,
ended 08-16T03:55Z.

**Plan rows → command execution, paired:**

| event | plan row | command | delta |
|---|---|---|---|
| `mlb_royals_…544` | `plan_end` `03:55:04.807Z` `confirmed_final` | `fire_job` `03:56:08.915Z` `{"ps":1}` | +64s |
| `mlb_twins_…555` | `plan_start` `17:40:00.000Z` ch `[0]` 133 B `partitioned:true` | `fire_job` `17:40:03.362Z` | **+3s** |
| `mlb_twins_…555` | `plan_end` `21:20:12.654Z` `confirmed_final` | `fire_job` `21:21:03.939Z` `{"ps":2}` | +51s |

**START FIRE, VERBATIM** (`2026-08-16T17:40:03.362Z`, `status=completed`):

```json
{"on":true,"bri":200,"seg":[
  {"id":0,"on":true,"fx":0,"sx":128,"ix":128,
   "col":[[255,255,255,0],[255,255,255,0]]},
  {"id":1,"on":false}]}
```

- **#67 FULL PARTITION — PASS.** Participation is `[0]`; seg1 is **named and
  explicitly `on:false`** rather than omitted. Every channel asserted. The row's
  `bytes:133` matches the stored payload exactly, so the planner's accounting and
  the wire agree.
- **#76 CLEAN — PASS.** `fx`/`sx`/`ix`/`col` only. **No `rev`, `mi`, `grp`, `spc`,
  `of`, no `start`/`stop`.** Contrast Ellie's pre-strip 08-13 payload, still in her
  queue, which carries `"grp":1,"spc":0,"of":0,"frz":false` — the shape the strip
  removed.
- **#88 note:** `grp`/`spc` are **absent**, not asserted. This cycle **predates** the
  assert-to-`1`/`0`-when-unused rule, exactly as expected. Absence now, assertion is
  the future state.
- **GUARD 0 (#66) — PASS, and visible.** `end_skipped_no_start` rows appear for
  `…twins_401816555` on both 08-15 and 08-16 **before** its start was planned, then
  stop once the start exists. The guard refused an unrequested end and said so.
- **Base restore picked the right rung, twice.** Royals → `{"ps":1}` (NGL **On**) at
  03:56Z = **22:56 CDT**; Twins → `{"ps":2}` (NGL **Off**) at 21:21Z = **16:21 CDT**.
  Lights on at night, off in daylight. The ladder chose by time of day, not by habit.

**Device state across the window** (post-cycle capture `2026-08-17T01:58:27Z`):
`presets sha256 9a5af8c6df5a23ae` — **unchanged** from the closeout baseline, so the
cycle psaved nothing. `seg0 [0,128)`, `seg1 [128,290)` both present; **`seg1 rev=true`**.
The layout's continuity here is **native, not repaired** — no repair has ever been
performed on this rig.

#### Allowlist removal: this cycle is necessary evidence, and it is NOT sufficient

**Tyler is the only un-scoped uid.** Every other account's `plan_start` carries
`scopedOut:true` — planned, then suppressed by the `write_jobs` uid allowlist. So
"the fleet planned 7 starts on 08-16" means **one** of them reached hardware.

**The blocker, straight out of the same log:**

```
uid=Ayf0rqwN  ch=[0,1,2]  partitioned=FALSE  note=partition_unavailable   08-15
uid=Ayf0rqwN  ch=[0,1,2]  partitioned=true                                08-15
uid=Ayf0rqwN  ch=[0,1,2]  partitioned=FALSE  note=partition_unavailable   08-16
```

A three-channel account whose partition facts **come and go between ticks**. Remove
the allowlist today and that account fires an **unpartitioned** payload at a
3-channel house — #67's exact failure mode, live, on a schedule nobody is watching.
Intermittent is worse than absent: a pre-flight check would have passed it on 08-15.

**Second limit, stated plainly so it is not glossed:** every Tyler fire is
`channels:[0]` on a 2-channel rig. It proves the pipeline and the 2-channel
partition. It does **not** exercise 3+ channels, which is precisely where
`partition_unavailable` lives.

**Verdict: bank it as the pipeline's first clean production-shaped cycle. The gate
for widening is `partitioned:true` on EVERY plan_start for a candidate uid across
consecutive ticks — not this cycle's success.**

#### Celebrations, 4th check: still silent

Tyler's newest 12 commands: `fire_job` ×3, `health_probe`, and un-sourced writes.
**Zero `game_day`-sourced commands.** His `mlb_royals` config has
`score_celebration_enabled=true`, so the config gate would have passed — consistent
with the trace earlier this session, which found the blockers upstream (poller armed
off the sports-alert list, `_sessions` unpopulated by a manual start). That trace DID
run and its verdict stands; this is a fourth confirming data point, now on build 301.
**The fix is still unmerged on `feat/gameday-unified-monitoring`.**

### RECORDS — method, evidence roles, and provenance (2026-08-17)

Companion to the closure entry below; that entry carries the numbers, this one
carries what they are *for*.

#### 1. Method line

> **Measure the population, don't generalise the sample.**

The unreachable-feature verdict came from one config. The population says the
opposite:

```
50 game_day_autopilot configs, all users
PRESENT = 49  (true 49 / false 0)
ABSENT  =  1  -> wrQRUUKy / mlb_twins, 4-key stub
live setter: setLiveScoring -> Live Scoring switch, game_day_screen.dart :385 / :1411
```

The stub sat in the one seat that made it look systemic — it is the config whose
cycle actually ran on 08-16. **A sample drawn from the thing you are investigating
is the least representative sample available**, because investigation goes where
the anomaly is. Counting cost one query.

#### 2. The Ellie control row carries TWO findings, not one

| | |
|---|---|
| same game, same tick, `skip_day_games=false` | `plan_start` `2026-08-16T19:37:00Z` |
| Tyler, `skip_day_games=true` | skipped, **no row written** |

- **Evidence for #90.** One per-config field decided a game, and the planner
  recorded nothing. `daylight_game` bumps a counter and `continue`s. The 08-16
  summary reads `daylight_game: 9` and names no team. Correct behaviour is not
  the same as accounted-for behaviour.
- **Evidence for the allowlist file.** Her config **plans on real games** —
  ESPN resolution, participation, partition all succeeded and produced a
  `plan_start`. **Only `scopedOut:true` stops it reaching hardware.** She is a
  ready candidate whose readiness is already demonstrated, not assumed. Weigh
  against `Ayf0rqwN`, whose partition facts flip between ticks — the two
  together are why widening must be per-uid on observed `partitioned:true`
  across consecutive ticks, not a fleet flip.

#### 3. Provenance — finding f is RELAYED-WITHOUT-PROVENANCE

A fixed-IP fanout (unawaited HTTP to `192.168.1.11` / `.222`) was relayed for
deletion. **It does not exist in any tree reachable from here.** Searched:

```
main lib/ + functions/src/          0 hits
feat/gameday-unified-monitoring     0 hits in lib/  (2 hits are TEST FIXTURES:
                                    connection_method_screen_test, handoff_verification_test)
lumina-gameday .-f3 .-r75 .-voice .-sunrise-off .-p0-3   0 hits each in lib/
no `192.168.*.222` literal anywhere at all
```

The Game Day worker has one `http.post` (to `$_functionsBaseUrl/applySyncPattern`,
resolved) and one `unawaited` (the 15 s revert timer). **Recorded as relayed
without provenance; Tyler is putting the existence question to the originating
window.** Nothing was deleted. If it is real it is real somewhere else, and the
deletion should happen there — the concern itself is sound and not disputed.

### THE TWO SILENT GAMES — CLOSED 2026-08-17. Both questions answered; the
### fleet-wide premise did not survive measurement.

**Dodgers 08-13 and Royals 08-16 are CLOSED.** Neither was a celebrations failure,
and in neither case did execution reach `onScoreAlertEvent` at all.

| game | first unsatisfied condition | verdict |
|---|---|---|
| **Dodgers 08-13** | `start_time_passed` — config created after its own fire time | no show → no session |
| **Royals 08-16** | `daylight_game` — Tyler's `skip_day_games=true`, first pitch 15:07 CDT | **worked as configured** |
| **Twins 08-16** (the cycle that ran) | stub config lacks `score_celebration_enabled`; the worker mirror reads `?? false` | armed off |

Ellie is the control for the Royals case: **same game, same tick,
`skip_day_games=false`, and she received a `plan_start` at `19:37Z`.** One
per-config field decided it. Both planner skips are **silent** — counter bumped,
no row (C10, and its twin **#90**).

#### The "absent fleet-wide" premise is inverted — measured, not assumed

```
50 game_day_autopilot configs across all users
PRESENT = 49   (value true = 49, false = 0)
ABSENT  =  1   -> wrQRUUKy / mlb_twins, a 4-key stub
```

**`score_celebration_enabled` is present and `true` on 49 of 50 live configs, and a
live setter exists** — `setLiveScoring`
([game_day_autopilot_providers.dart:692](../lib/features/autopilot/game_day_autopilot_providers.dart#L692)),
wired to the **Live Scoring switch on the Game Day team card**
(`game_day_screen.dart:385`, `:1411`). The feature is **not** unreachable by design
accident; it is armed at the config layer fleet-wide.

**The single absence is Tyler's own `mlb_twins` — which is exactly the config whose
cycle ran on 08-16.** A 1-in-50 stub sat in the one seat where it would be mistaken
for a fleet-wide condition. The branch's #79 saw the same stub and generalised from
it; the count is the correction.

**What that leaves standing.** The real fleet-wide blockers are unchanged and are
NOT the config field: the score poller is armed off **sports-alert** configs, and
`_sessions` is never populated by a manual start. Blocker 3 narrows from "celebrations
default off" to **"a stale or stub-derived mirror reads `?? false` against a model
that defaults `true`"** — the two layers disagreeing, which is the same defect the
count now bounds to one config.

#### Not filed: the fixed-IP fanout

Asked to delete an unawaited HTTP fanout to hardcoded `192.168.1.11` / `.222` from
the worker this week. **No such code exists in this repository.** No literal
matching `192.168.*.11` or `192.168.*.222` appears anywhere in `lib/` or
`functions/src/`, and none in the autopilot / sports-alerts / neighborhood service
trees at all. The Game Day worker has exactly **one** `http.post`
([:554](../lib/features/autopilot/game_day_autopilot_background_worker.dart#L554)) —
to `$_functionsBaseUrl/applySyncPattern`, the Cloud Function, resolved not hardcoded —
and exactly **one** `unawaited` ([:173](../lib/features/autopilot/game_day_autopilot_background_worker.dart#L173)),
the 15-second revert timer. **Nothing was deleted, because there is nothing to
delete.** If it exists, it is in another window's tree — the ask stands there, not here.

## 2.5.10+99 — field-install fixes. Android AAB built and verified. iOS = TestFlight build 335.

> **STATUS: Android artifact exists and is signed with the release key.**
> versionCode 99 is **CONSUMED**. **NOT UPLOADED to Play.** Codemagic `iOS Release`
> for `build-99` completed **success** 2026-09-18T19:47:43Z.
> **The full local gate was NOT run for this build — see the gate row. Read it
> before treating +99 as equivalent to a gated build.**

| Field | Value |
|---|---|
| **Tag** | **`build-99`** — annotated, tag object `456c2c6b14880b3b4c197d0c83989888ea19b54f`, points at `0695733`, the bump commit itself (standing convention 1). `origin/release/store-submission-consolidated` and `origin/dev/post-submission` were both **fast-forwarded** `e575d32..0695733` (no force, no merge commit). `main` was **not** moved — it is still `699a498` (`+97`), 28 commits behind this line. |
| **Git SHA (app bytes)** | **`069573339f0ae3230ed07c6f3b36642bc264fd2e`** |
| **Version name** | `2.5.10` |
| **Android versionCode** | **99 — CONSUMED.** `pubspec.yaml` and `kAppVersion` (`lib/app_version.dart`) moved together in `0695733`; `kStaffAuthTelemetryAppVersion` is an alias of `kAppVersion` on this line. |
| **+98** | `build-98` (`e575d32`) ran Codemagic `iOS Release` to success 2026-09-18T04:51:55Z. **No +98 AAB is known to have been built**; treat 98 as consumed regardless. |
| **Android artifact** | Built `2026-09-18` from `0695733`: `app-release.aab`, **68,623,118 bytes** (65.4 MB), sha256 `9a73ca67e32435ba6194ceec1e066feccfa4ab3fdf0eb366c661c3569530c5dc`, Gradle `bundleRelease` 403.9 s. Merged manifest (not pubspec) `versionCode="99"` / `versionName="2.5.10"` / `targetSdkVersion="36"`. The bundle's proto manifest was **not** separately cross-checked this time. **NOT UPLOADED.** |
| **Artifact location** | `C:\Flutter Projects\lumina-b99-artifacts\lumina-2.5.10+99-0695733.aab`, symbols in `...\debug-info-android\`, `SHA256.txt` alongside (re-verified `OK` after copy). A plain folder, **not** a git worktree. Note the flatter layout than `lumina-b97-artifacts`. |
| **Signer** | `CN=Tyler Honeycutt, OU=Nex-Gen LED LLC, O=Nex-Gen LED LLC, L=Blue Springs, ST=MO, C=US`, SHA1 `8E:4A:35:82:8B:32:BA:52:B9:93:25:25:B8:5E:B4:D4:FD:0A:57:DA` — verified by identity, `jar verified`. |
| **Signing inputs** | Copied from the **main repo** (convention 3). md5 main == worktree for all three: `google-services.json` `7df11c93…d492`, `nex-gen-lumina.keystore` `d019d3ec…645d`, `key.properties` `539a84cf…8335` — identical to +96/+97. Worktree `git status` empty before and after the build. |
| **Android symbols** | `app.android-arm.symbols` (6,847,076 B), `app.android-arm64.symbols` (7,874,040 B), `app.android-x64.symbols` (7,866,088 B). Native debug symbols also embedded in the bundle (3 `debugsymbols` entries). |
| **iOS** | Codemagic `iOS Release` **success**. **TestFlight `2.5.10 (335)`** — read off TestFlight by Tyler 2026-09-18 and installed on his device; the number comes from Codemagic's `PROJECT_BUILD_NUMBER`, not pubspec (**#87** — no read-only Codemagic token, so it was not machine-verified). iOS `CFBundleVersion` 335 ↔ Android versionCode 99 ↔ git `0695733`. The login screen shows `v2.5.10` only (`kAppVersionName`, by design), so it cannot distinguish +99 from +98 — use the TestFlight build number. |
| **Local gate at tag time** | **PARTIAL — stated plainly.** `flutter analyze` was run on the **two changed Dart files only** (`device_setup_page.dart`, `bridge_setup_screen.dart`): 0 errors, 0 warnings, 2 pre-existing `prefer_interpolation_to_compose_strings` infos on untouched lines. **The full-tree analyze and `flutter test` were NOT run.** Codemagic's own analyze step passed (the build would have failed otherwise). Neither Dart change was exercised on a device — there is no test device. |
| **Build host** | Windows; same toolchain as +97. |

### What +99 carried

`git log e575d32..0695733` — four commits, five files:

- **`09e53c3` `firestore.rules` — `staffMayReach()` keys on `owner_id`.** SERVER-SIDE,
  and **already live** as ruleset **`fdaecb9d`** (deployed 2026-09-18T19:18Z; rollback
  = `c433942c` = the rules at `e575d32`). It is in this build's tree only so the next
  rules deploy from this line does not revert it; it changes no app bytes. Verified by
  byte-comparing the live ruleset to this file, a 14-case Rules `:test` suite against
  both rulesets, and a client-credential probe against production.
  Cause: `createUserWithEmailAndPassword` signs the wizard in as the new customer for
  ~1 s, `sync_notification_service._storeToken` `set(merge)`s the FCM token and thereby
  CREATES `/users/{customerUid}`; the P0-5 rule keyed its claim-only fallback on the doc
  not existing, so the pixelMap write in the atomic controller migration was DENIED and
  the retry dead-ended on "No existing customer matches this email". Hit on a real
  customer install 2026-09-18.
- **`4d9afaa` `bridge_setup_screen.dart`** — the verify ping sends `controllerIp: ''`.
  It used to send `selectedDeviceIpProvider`, which the command-safety S1 create rule
  denies unless it is in `controller_ips` — a false "Verification error:
  permission-denied" on a paired, heartbeating bridge.
- **`6318968` `device_setup_page.dart`** — Apple audit **S-9**: check
  `FlutterBluePlus.adapterState` before scanning and say when Bluetooth is off /
  unauthorized / unavailable / unsupported. Also makes the pre-existing
  permission-denied message visible (it was written to `_statusText`, which only renders
  inside the Wi-Fi form).
- **`0695733`** — the bump.

**Not in +99, still open:** the install retry dead-end itself (`email-already-in-use`
with a stub doc cannot self-recover — moot while the rules fix is live, but the app has
no recovery path). **Play B-6 was closed by decision, not code:** analytics is declared
REQUIRED; the privacy-policy sentence promising an in-app opt-out must be removed on the
web side before submission.

## 2.5.10+97 — targetSdk 36. Android AAB built and verified. iOS build number PENDING.

> **STATUS: Android artifact exists and is signed with the release key.**
> versionCode 97 is **CONSUMED**. **NOT UPLOADED to Play.** iOS app code is
> unchanged from +96; `build-97` was pushed anyway so both platforms carry the
> same version identity — see the iOS row below.

| Field | Value |
|---|---|
| **Tag** | **`build-97`** — annotated, tag object `406d36de84427d25ed3824c63130a060f487da6a`, points at `5b7804b`, the bump commit itself (standing convention 1). `main` was **fast-forwarded** to `5b7804b` (its parent is `d2925ef`, main's tip at merge time), so the bump commit is also the merge result — no merge commit, nothing to prove equivalent. |
| **Git SHA (app bytes)** | **`5b7804bce47045e2b02ef3a0cb1a00320831a5e5`** |
| **Version name** | `2.5.10` |
| **Android versionCode** | **97 — CONSUMED.** `kStaffAuthTelemetryAppVersion` moved in the same commit (`pubspec.yaml` `2.5.10+97`, `staff_auth_telemetry.dart:57` `'2.5.10+97'`). |
| **Android artifact** | Built `2026-09-16` from `5b7804b`: `app-release.aab`, **68,611,733 bytes** (65.4 MB), sha256 `39ad7649e5e8ca87326913585bbee74efef515c744abc2a13f92a6ec61ac4d83`, Gradle `bundleRelease` 218.0 s. Merged manifest (not pubspec) `versionCode="97"` / `versionName="2.5.10"` / `package="com.nexgenled.lumina"`, `minSdkVersion="24"` / `targetSdkVersion="36"` — cross-checked against the bundle's own proto manifest (`versionCode` 97, `versionName` 2.5.10, `minSdkVersion` 24, `targetSdkVersion` 36, `compileSdkVersion` 36). No `FOREGROUND_SERVICE*` token in either. **NOT UPLOADED.** |
| **Artifact location** | `C:\Flutter Projects\lumina-b97-artifacts\build\app\outputs\bundle\release\app-release.aab`, symbols in `C:\Flutter Projects\lumina-b97-artifacts\build\debug-info\android\`. A plain folder, **not** a git worktree, so `flutter clean` and worktree cleanup cannot reach it. Copied 2026-09-16 out of the `%TEMP%` build worktree; the copy re-verified at 68,611,733 bytes, sha256 `39ad7649e5e8ca87326913585bbee74efef515c744abc2a13f92a6ec61ac4d83`, and all three `.symbols` files sha256-match their originals. |
| **Signer** | `CN=Tyler Honeycutt, OU=Nex-Gen LED LLC, O=Nex-Gen LED LLC, L=Blue Springs, ST=MO, C=US` — verified by **IDENTITY** (standing convention 2), `jar verified`. Keystore md5 `d019d3ec43e7fb0c10ed2b68a658645d`, same as +96. `PKIX path building failed` + "self-signed" + "no timestamp" warnings are expected and are not signing failures. |
| **Signing inputs (convention 3 deviation)** | The three ignored inputs were copied from the `lumina-114-fix` build worktree, **not** from the main repo as convention 3 requires. Checked after the fact against the main repo: `google-services.json` 712 B md5 `7df11c93…d492`, `nex-gen-lumina.keystore` 2776 B md5 `d019d3ec…645d`, `key.properties` 112 B md5 `539a84cf…8335` — **byte-identical in all three**, so no stale input reached this build. Worktree `git status` empty before and after the build. |
| **Android symbols** | Present — built with `--obfuscate --split-debug-info=build/debug-info/android`: `app.android-arm.symbols` (6,849,852 B), `app.android-arm64.symbols` (7,858,936 B), `app.android-x64.symbols` (7,859,352 B). Native symbols for Play are additionally embedded in the bundle (`BUNDLE-METADATA/com.android.tools.build.debugsymbols/`). |
| **16 KB page size** | Every 64-bit `.so` in the bundle has LOAD alignment ≥ 16 KB (`libapp.so` / `libflutter.so` 0x10000, `libdatastore_shared_counter.so` 0x4000, arm64-v8a and x86_64). Play enforces this for targetSdk ≥ 35. |
| **iOS** | **PENDING.** `build-97` pushed 2026-09-16 for version parity; iOS app code is identical to +96 (the diff touches only `android/`, the version line, and a Dart telemetry constant). The Codemagic build number is NOT recorded because no read-only Codemagic API token exists (**#87**) — read it from the build page or TestFlight and amend this row. |
| **Local gate at tag time** | `flutter analyze` **0 errors**, 12 warnings / 373 infos — the issue list is line-for-line identical to +96's counts and to the pre-merge run on the same tree, with **0 issues on the one Dart line the release changed** (`staff_auth_telemetry.dart:57`). `flutter test` (all suites except `test/hardware`) **2,955 passed · 0 failed**, identical to +96. Run twice: once before the build, and again on `5b7804b` as the post-merge gate before `main` was fast-forwarded. |
| **Build host** | Windows, `JAVA_HOME` = Adoptium JDK 17.0.17. Android SDK platform 36 + build-tools 36.1.0 installed; AGP 8.7.3 built `compileSdk = 36` with no unsupported-SDK warning in the build log. |

### What +97 carried

**No app-behaviour change. The Play targetSdk 36 requirement, nothing else.**
`git diff d2925ef 5b7804b` is 4 files, 5 lines: `compileSdk` and `targetSdk`
35 → 36 in `android/app/build.gradle`; the subproject `compileSdkVersion` override
in `android/build.gradle` 35 → 36 (left at 35 it would force every plugin to
compile against 35); `pubspec.yaml` `+96` → `+97`; `kStaffAuthTelemetryAppVersion`.

**Android 16 (API 36) behaviour review — nothing required a code or manifest
change.** (API 36 is Android 16; Android 15 is API 35, which +96 already
targeted, so the Android 15 changes — edge-to-edge enforcement, the dataSync FGS
time limit — were already in force.)

- **Edge-to-edge:** API 36 ignores `windowOptOutEdgeToEdgeEnforcement`. The app
  never set it, so it has been edge-to-edge since targetSdk 35. No change.
- **Predictive back:** at target 36 on Android 16, `onBackPressed` /
  `KEYCODE_BACK` are no longer dispatched by default; `OnBackInvokedCallback` is
  used instead. `MainActivity.kt` and `ShortcutManagerPlugin.kt` do not override
  back. Flutter 3.41's `FlutterActivity` already registers an
  `OnBackInvokedCallback` whenever the framework handles back (36 is Flutter's own
  default target). `lib/` has 4 `PopScope`, 0 `WillPopScope`; the shell's
  `canPop: false` scope in `main_scaffold.dart` keeps the callback registered, so
  non-Home-tab → Home is unchanged. **Not device-verified** — no Android test
  device since 2026-09-14. Hand-check on an Android 16 phone: back from a nested
  page, back from a non-Home tab, the segment-setup dirty-discard dialog, and that
  forced password reset still cannot be backed out of.
- **Foreground service:** none ships (see the corrected +96 item 4). The API
  35/36 FGS restrictions become relevant only if
  `kSportsBackgroundServiceEnabled` is turned back on.
- **`BLUETOOTH_SCAN` / `NEARBY_WIFI_DEVICES`:** no Android 16 runtime-permission
  timing change found. Android 16's bond-loss handling does not touch Improv
  provisioning (no bonding). Local-network protection is developer opt-in only at
  API 36, not enforced — it will matter for LAN WLED control when a later release
  enforces it.
- **Large screens:** API 36 ignores orientation/resizability locks at sw ≥ 600dp.
  The app sets none (`setPreferredOrientations` / `screenOrientation` absent). No
  change.

### Before this AAB can be uploaded

1. **Confirm Play's highest uploaded versionCode is below 97.**
2. Items 2–5 of +96's "Before this AAB can be uploaded" apply unchanged (item 4
   as corrected).

## 2.5.10+96 — Android AAB built and verified. iOS build number PENDING.

> **STATUS: Android artifact exists and is signed with the release key.**
> versionCode 96 is **CONSUMED** (a built AAB spends its code whether or not it
> is uploaded). **NOT UPLOADED to Play.** The iOS side was tagged and handed to
> Codemagic; its build number is not yet recorded — see the iOS row below.

| Field | Value |
|---|---|
| **Tag** | **`build-96`** — annotated, tag object `69667bdd6c577ef0b49e4089d29ac5ff608fbbfb`, points at `7b4366c`, the bump commit itself (standing convention 1). |
| **Git SHA (app bytes)** | **`7b4366cc16d8abbaee89e3618fe2ec178141e456`** |
| **Version name** | `2.5.10` |
| **Android versionCode** | **96 — CONSUMED.** `kStaffAuthTelemetryAppVersion` moved in the same commit; both verified in-tree at `7b4366c` before building (`pubspec.yaml` `2.5.10+96`, `staff_auth_telemetry.dart:57` `'2.5.10+96'`). |
| **Android artifact** | Built `2026-09-16`: `app-release.aab`, **68,611,531 bytes** (65.4 MB), sha256 `f13a9780113fd0cb205badf0918013d99c1476eed68ec4ba36a38231180b5801`, Gradle `bundleRelease` 283.9 s. Merged manifest (not pubspec) `versionCode="96"` / `versionName="2.5.10"` / `package="com.nexgenled.lumina"`, `minSdkVersion="24"` / `targetSdkVersion="35"` — cross-checked against the bundle's own proto manifest (`versionCode` → `"96"`, `versionName` → `"2.5.10"`). **NOT UPLOADED.** |
| **Artifact location** | `C:\Flutter Projects\lumina-114-fix\build\app\outputs\bundle\release\app-release.aab`. **Do NOT run `flutter clean` in that worktree** — that is how +86's artifact was destroyed. |
| **Signer** | `CN=Tyler Honeycutt, OU=Nex-Gen LED LLC, O=Nex-Gen LED LLC, L=Blue Springs, ST=MO, C=US` — verified by **IDENTITY** (standing convention 2), `jar verified`. Same upload key as +85/+86 (keystore md5 `d019d3ec43e7fb0c10ed2b68a658645d`). `PKIX path building failed` + "self-signed" + "no timestamp" warnings are expected and are not signing failures. |
| **Android symbols** | Present — built with `--obfuscate --split-debug-info=build/debug-info/android`: `app.android-arm.symbols` (6,795,252 B), `app.android-arm64.symbols` (7,804,336 B), `app.android-x64.symbols` (7,804,752 B). Native symbols for Play are additionally embedded in the bundle (`BUNDLE-METADATA/com.android.tools.build.debugsymbols/`). |
| **iOS** | **PENDING.** `build-96` was pushed 2026-09-16 and is the only trigger `ios-workflow` honours. The Codemagic build number is NOT recorded here because no read-only Codemagic API token exists (**#87**) — read it from the build page or TestFlight and amend this row. |
| **Local gate at tag time** | `flutter analyze` **0 errors**, 12 warnings / 373 infos, with **0 issues on any line the release's merges changed**. `flutter test` (all suites except `test/hardware`) **2,955 passed · 0 failed**. |
| **Build host** | Windows, `JAVA_HOME` = Adoptium JDK 17.0.17 (the `java` on PATH is JDK 8 — Gradle must be given 17 explicitly, or `bundleRelease` runs on the wrong JDK). |

### What +96 carried

**#114, both halves.** `+95` (`build-95`, `947517e`) shipped the routing
DIAGNOSTICS: the Direct / Via Bridge badge and a per-command routing record
batched to `users/{uid}/debug_errors`. `+96` adds the routing FIX those records
justified.

Evidence that produced the fix, from the +95 build's own records (2026-09-16,
Tyler home on home Wi-Fi the whole time): at `14:31:00Z` `connectivity_plus`
reported `types:["mobile"]` — cellular only — and the app routed every command
through the bridge until `14:53:28Z`. Relay latency 1.9–34.5 s against ~70 ms on
the LAN. The network-name check never failed; it was never reached.

The fix: when Wi-Fi is not reported as the active interface, probe the
controller (`GET /json/info`, 1200 ms cap) before concluding remote — it answers
→ local, it is silent → remote, no controller IP known → the pre-fix behaviour
and the pre-fix reason. Every other branch is untouched and pinned by tests that
assert the probe is not even consulted. Also fixes the 3–7 s tail where the
repository followed the last EMITTED status instead of the freshest COMPLETED
check.

### Before this AAB can be uploaded

1. **Confirm Play's highest uploaded versionCode is below 96.** Records show
   codes consumed up to ~91 with several never uploaded, so 96 should clear —
   but only Play Console can confirm, and **an upload consumes a code even when
   the build is never submitted**.
2. **Upload is manual.** No Play service-account credential exists on this
   machine (the only key in `~/.lumina` is the Firebase admin key).
3. **Data Safety form must match what the app actually collects** — precise
   location, camera, microphone, photos, address, phone, plus diagnostics to
   `debug_errors`. `audit/OVERNIGHT_PRIVACY_AUDIT.md` F2/F5/F6 records the
   current disclosures as understated.
4. **Permissions Play will ask to justify:** `RECORD_AUDIO`, `CAMERA`,
   `ACCESS_FINE_LOCATION`, `NEARBY_WIFI_DEVICES`, `BLUETOOTH_SCAN`. No
   background-location permission is declared.
   *Corrected 2026-09-16 (before any upload of +96):* this item originally also
   listed `FOREGROUND_SERVICE_DATA_SYNC` and `RECEIVE_BOOT_COMPLETED`. **Neither
   ships.** `AndroidManifest.xml` strips both — and `FOREGROUND_SERVICE`, and the
   `flutter_background_service` `BackgroundService` — with `tools:node="remove"`,
   so the app declares no foreground service and Play asks for no FGS
   declaration. Verified absent from +96's merged manifest
   (`lumina-114-fix/build/app/intermediates/merged_manifests/release/processReleaseManifest/AndroidManifest.xml`)
   and from +97's merged manifest and bundle proto manifest.
5. **65 MB** because `minifyEnabled = false` in the release build type
   (**P3-54**). Well under Play's limit, but it is the reason for the size.

## 2.5.10+87 — LIVE. CI outcome PENDING. First build off a unified main.

| Field | Value |
|---|---|
| **Tag** | **`build-87`** — points at `63e94b1`, **the bump commit itself** (standing convention 1). |
| **Git SHA (app bytes)** | **`63e94b100eacf7c659b71c44020caf131959dbea`** — `chore(release): 2.5.10+87`. **iOS↔Android join key.** |
| **Ledger SHA** | This row is committed **AFTER** the tag, outside it — the tag **is** the app-bytes SHA, no exclusion diff. |
| **Branch at build time** | `main` (= `origin/main` at tag time) |
| **Version name** | `2.5.10` |
| **Android versionCode** | **87 — NOT YET CONSUMED. No AAB has been built.** Deliberate: see the note below. |
| **Android artifact** | **NONE.** Not built. |
| **iOS** | ⏳ **PENDING** — `build-87` pushed to origin, `ios-workflow` triggered by the `build-*` tag pattern. Outcome unknown to the session that wrote this row; no Codemagic credential here. **Fill from the dashboard.** |
| **Local gate at tag time** | `flutter analyze` **exit 0 — 0 errors**, 12 warnings, 373 infos (the 12/373 baseline) · `flutter test` **2808 passed · 4 skipped · 0 failed** · run 11:13 local, deliberately outside #64's 22:30–00:00 window. Zero failing files. |
| **Server state** | Unchanged by this build. `purgeUserAccount` and `storage.rules` were deployed at +85's merge; nothing server-side moved for +86 or +87. |

### Why no Android AAB was built for +87 — and this is the point of the row

**+85 and +86 were both built and both burned without shipping** (rows below).
Android consumes a versionCode at BUILD time, not at upload, so each of those
cost a code for nothing. +87 breaks that pattern on purpose: **the AAB waits
until the iOS gate is confirmed green.** If `build-87` fails at step 7 the way
`build-86` did, versionCode 87 is still spendable and the next attempt costs
nothing extra. Build the AAB from **this same tag** once CI is confirmed.

### Content over +86

One merge, test-only: **`723083a`** — the two socket-binding tests stop
hardcoding `127.0.0.2` and discover a reachable non-simulation host at runtime,
skipping cleanly (`markTestSkipped`, a recorded skip) when none exists. `lib/`
untouched, verified by `git diff --stat -- lib/`.

⚠️ **That fix is NOT confirmed to be what broke build-86.** A clean-checkout
reproduction of `build-86` on the build machine came back fully green — analyze
0 errors, 2808/4/0, all 12 socket cases passing — so the hypothesis could not be
reproduced locally and remains unproven. What is established is that
`127.0.0.2` routes on Windows/Linux (all of 127/8 is loopback) but **not on
macOS**, where `lo0` carries only `127.0.0.1` unless aliased — and
`ios-workflow` runs on `mac_mini_m2`. This removed a well-founded candidate. **If
build-87's gate fails again, the cause is elsewhere and the step's inner log is
required** — build-86's was not captured, which is why this is still a guess.

## 2.5.10+86 — BURNED. iOS gate FAILED at step 7. DO NOT UPLOAD.

> **STATUS: BURNED.** versionCode 86 is CONSUMED — an Android AAB was built —
> and **nothing shipped on either platform**. The iOS build never produced an
> artifact, and the Android AAB was never uploaded. Superseded by **+87**.

| Field | Value |
|---|---|
| **Tag** | **`build-86`** — annotated, tag object `6d52549a0e3564f7581bc1b7d4e9dad417c726b7`, points at `2e59eff`, the bump commit itself. |
| **Git SHA (app bytes)** | **`2e59eff0d8f82e7676593f45b899dad2f5f2af95`** |
| **Version name** | `2.5.10` |
| **Android versionCode** | **86 — CONSUMED.** `kStaffAuthTelemetryAppVersion` moved in the same commit; both verified in-tree at `2e59eff` before building. |
| **Android artifact** | Built `2026-08-27`: `app-release.aab`, **72,789,926 bytes**, sha256 `c8705f64cc6277c0e441760c3079958a7a42e283e1a591c7c05279701321b6e8`, Gradle `bundleRelease` 319.4 s. Merged manifest (not pubspec) `versionCode="86"` / `versionName="2.5.10"` / `package="com.nexgenled.lumina"`. **NOT UPLOADED.** |
| **Signer** | `CN=Tyler Honeycutt, OU=Nex-Gen LED LLC, O=Nex-Gen LED LLC, L=Blue Springs, ST=MO, C=US` — verified by **IDENTITY** (standing convention 2), `jar verified`. Same upload key as +85 (keystore md5 `d019d3ec43e7fb0c10ed2b68a658645d`). |
| **Android symbols** | **NONE.** Built without `--obfuscate --split-debug-info`, so no `.symbols` files exist. A crash report from this build could not have been symbolicated. |
| **iOS** | ❌ **FAILED.** Codemagic step 7, **"Test and analyze (build gate)"**, exited **1**. Every later step — Build IPA, signing, publishing — was **skipped**. No IPA, no TestFlight submission. |
| **Local gate at tag time** | `flutter analyze` 0 errors, 12/373 · `flutter test` **2808 · 4 skipped · 0 failed**. **The local gate was GREEN on the exact tagged SHA** — which is the whole problem: the failure is environment-specific, not code-specific. |

### ⚠️ THE ARTIFACT NO LONGER EXISTS, AND THAT WAS AN ACCIDENT

The AAB was destroyed after the fact: `flutter clean` was run in
`C:\Flutter Projects\lumina-b86` while reproducing CI conditions, which wiped
`build/`. Recorded rather than quietly omitted — **versionCode 86 is spent and
there is now no artifact to show for it.** Nothing was lost that mattered (it
was never going to ship, and it had no symbols), but the sequence is worth not
repeating: **do not run `flutter clean` in a build worktree whose artifact has
not been copied out.** +85's artifact survived only because it was copied to
`C:\Flutter Projects\lumina-b85\` first.

### What +86 carried

Two merges, five fixes — and it was the **first** build to contain any of them,
since `build-85` → `74036fb` predates both:

- **`4154160`** — the "Light Up Now" **native crash**. `revert_wled_payload` was
  persisted as a raw Map — a verbatim `/json/state` read, so always containing
  `seg[].col: [[r,g,b,w], …]`. Firestore rejects nested arrays, and the iOS SDK
  does so by raising an NSException and aborting the process **below the Dart
  VM**: `EXC_CRASH`/`SIGABRT`, uncatchable by any `try/catch`. Incident
  `51AD90DC-5A9F-4F34-B34C-FB70F82D04B2` on `2.5.10(321)`. Now `jsonEncode`d,
  with all three session writes guarded by `sanitizeForFirestore`.
- **`90a7d68`** — Game Day direct-apply hardening **A–D**: the apply is awaited
  and failures reported (the unattended scheduled path could previously fail in
  total silence); the poller is paused around both applies; `_postJson` moved
  off `http.post` to the pooled client with explicit `Content-Length`; a
  4096-byte apply ceiling, provisioning exempt.

**None of this reached a device.** It ships first in **+87**.

## 2.5.10+85 — BURNED. Superseded before upload. DO NOT UPLOAD.

> **STATUS: BURNED.** versionCode 85 is CONSUMED — the AAB was built and
> verified — but it was **never uploaded to Google Play**, and it was superseded
> hours later when `main` gained the crash fix and the A–D hardening. Uploading
> it now would ship a build missing both. Superseded by **+86**, then **+87**.

| Field | Value |
|---|---|
| **Tag** | **`build-85`** — points at `74036fb`, the bump commit itself. |
| **Git SHA (app bytes)** | **`74036fb23435b7e3fa7df0447fda2ff4fa98adc2`** — `chore(release): 2.5.10+85` |
| **Version name** | `2.5.10` |
| **Android versionCode** | **85 — CONSUMED.** `kStaffAuthTelemetryAppVersion` moved in the same commit, both verified in-tree before building. |
| **Android artifact** | Built `2026-08-26`: `app-release.aab`, **68,525,311 bytes**, sha256 `df59f7dac9523fcbad9d27629a678fdc21fb6f8d906e3f6b3b75f6c56ff02806`, Gradle `bundleRelease` 326.4 s. Merged manifest (not pubspec) `versionCode="85"` / `versionName="2.5.10"`. **NOT UPLOADED.** |
| **Signer** | `CN=Tyler Honeycutt, OU=Nex-Gen LED LLC, …` — verified by **IDENTITY**, `jar verified`. `PKIX path building failed` alongside it is expected for a self-signed release key and is not a failure. |
| **Android symbols** | **PRESENT and preserved** — built with `--obfuscate --split-debug-info`. `app.android-arm.symbols` (6,818,932 B), `arm64` (7,831,808 B), `x64` (7,830,328 B). |
| **Artifact location** | `C:\Flutter Projects\lumina-b85\` — AAB and all three symbol files, copied out of the temp build worktree and verified byte-for-byte (size + md5) after the copy. **Still on disk.** |
| **iOS** | Tag pushed; `ios-workflow` triggered. **Outcome never reported to this ledger.** Record it if it matters, or leave as unknown — nothing shipped from it either way. |
| **Local gate at tag time** | `flutter analyze` 0 errors, 12/373 · `flutter test` **2775 passed · 4 skipped · 0 failed** (the pre-A–D, pre-crash-fix baseline). |

### Why it was superseded

+85 was cut from `main` at `74036fb`, **before** the two merges listed under
+86. Within hours `main` gained the Light Up Now crash fix and the A–D
hardening, at which point +85's bytes were a build missing a confirmed,
100%-reproducible native crash on a shipping button. It was left in place
deliberately — the artifact and its symbols are the only ones of the three that
still exist — but it must not be uploaded.

## 2.5.10+83 — sync pacing; integration test vehicle

> **Cut from `integration/test-build-2026-08-24`, NOT from `main`.** As of this
> row `4d614fa` is **not an ancestor of `main`** — `git merge-base --is-ancestor
> 4d614fa main` is false. A crash report that resolves to this build resolves to
> a branch commit; do not expect to find it by walking `main`.

| Field | Value |
|---|---|
| **Tag** | **`build-83`** — lightweight, points at `4d614fa`, **the bump commit itself** (standing convention 1). |
| **Git SHA (app bytes)** | **`4d614fa`** — `chore(release): 2.5.10+83 for the integration test build`. **iOS↔Android join key.** |
| **Ledger SHA** | This row is committed **AFTER** the tag, outside it — the tag **is** the app-bytes SHA, no exclusion diff to compute. |
| **Branch at build time** | `integration/test-build-2026-08-24` |
| **App-bytes ancestry** | `a76e2b9` (+82) **+** `187dd9e` (shared HTTP clients) **+** `f3a2dba` (pace controller writes / suspend polling / batch the populate), merged as `6416105`. `e221b65` is docs-only. |
| **Version name** | `2.5.10` |
| **Android versionCode** | **83** — `kStaffAuthTelemetryAppVersion` moved in the SAME commit; verified in-tree at `4d614fa` (`pubspec.yaml` `2.5.10+83` / `staff_auth_telemetry.dart:57` `'2.5.10+83'`). **Treat versionCode 83 as CONSUMED** — a built AAB spends its code whether or not it is uploaded. |
| **Android artifact** | `PENDING` — size, `jarsigner -verify` result and merged-manifest `versionCode` not recorded by this session. Read the code from the **merged manifest**, never pubspec. |
| **Signer** | `PENDING` — must be verified by **IDENTITY** per standing convention 2 (`CN=Tyler Honeycutt, OU=Nex-Gen LED LLC`), never by build exit code. |
| **Test suite at build time** | `PENDING` — not captured before the build. From this build forward `codemagic.yaml` runs `flutter test` + `flutter analyze` as a gate step ahead of `Set build number`, so the count becomes a build-log artifact rather than a thing to remember. |
| **iOS** | `PENDING` — Codemagic build number not recorded. Fill it when the build completes, not while queued. |
| **Distribution** | `PENDING`. |

## 2.5.10+82 — Game Day celebrations + the sports-alerts fold; cut for the Play upload

> **Cut from `integration/test-build-2026-08-24`, NOT from `main`.** `a76e2b9`
> is **not an ancestor of `main`** as of this row.

| Field | Value |
|---|---|
| **Tag** | **`build-82`** — lightweight, points at `a76e2b9`, **the bump commit itself** (standing convention 1). |
| **Git SHA (app bytes)** | **`a76e2b9`** — `chore(release): 2.5.10+82 for the Play upload`. **iOS↔Android join key.** |
| **Ledger SHA** | Committed **AFTER** the tag, outside it. |
| **Branch at build time** | `integration/test-build-2026-08-24` |
| **Version name** | `2.5.10` |
| **Android versionCode** | **82** — `kStaffAuthTelemetryAppVersion` moved in the SAME commit; verified in-tree at `a76e2b9`. **versionCode 82 CONSUMED.** |
| **Android artifact** | `PENDING` — size / `jarsigner` / merged-manifest read not recorded by this session. |
| **Signer** | `PENDING` — verify by IDENTITY per standing convention 2. |
| **Test suite at build time** | `PENDING` — not captured. |
| **iOS** | `PENDING` — build number not recorded. |
| **Distribution** | Commit subject says **"for the Play upload"**; whether the AAB was actually uploaded is `PENDING` — confirm in Play Console. The subject records intent, not delivery. |

### Content gate — `0842e6e` (+81) `..` `a76e2b9` (+82)

**Written from `git log`, never from a session summary.** 20 commits in the
range — 4 merges and 16 non-merge — of which **13 touch app bytes**
(`lib`, `assets`, `pubspec.*`, `android`, `ios`):

| SHA | App-byte files | What |
|---|---|---|
| `e7fd58b` | 1 | reserve the glass dock so detail actions are tappable |
| `71429c6` | 2 | orphaned prefs configs no longer arm monitoring |
| `0d89d70` | 2 | one header on the routed detail path, not two |
| `00ade26` | 4 | wire the sports-alerts adoption migration; stop writing the disjoint store |
| **`900761e`** | **11** | fold alerts onto the Game Day team card, retire the screen |
| **`66ea94a`** | **6** | second design slot — the celebration effect + its picker |
| `254cbbf` | 1 | automatic contrast check for celebrations |
| `cf09040` | 4 | fire the user's chosen celebration, keep the timing table |
| `3d79576` | 4 | celebrate a win |
| `2c06411` | 3 | a manual join self-expires instead of arming the schedule |
| `eabd54e` | 2 | commercial celebration parity through one shared firing path |
| `001a5d3` | 1 | move the Alerts row under Autopilot |
| `a76e2b9` | 2 | the bump itself (`pubspec.yaml` + `staff_auth_telemetry.dart`) |

The other 7 carry no app bytes: 4 merges (`ca9e30c`, `fdf1732`, `805bc8c`,
`4e60b36`) and 3 docs-only commits (`c50d3dd`, `2d40a04`, `d09e622`).

## 2.5.10+81 — PENDING. Ledger entry BLOCKED on an owed re-verify.

> ## ⚠️ STATUS: `PENDING` — this row is deliberately incomplete.
>
> **`audit/PARTICIPATION_REENTRY.md` §4, verification item 4, reads: "§7.2d
> re-verify … **OWED — blocks the +81 ledger entry**."** The healer's
> participation leg changed — it now awaits the `_explicit` override before
> publishing. Its dispositions, dedup memo and single-write property are
> unchanged *by inspection*, but **§7.2d GREEN was measured on +73, without that
> await**. Until Leg A (dedup) is re-run and
> `participation_publish_disposition` is confirmed still transitioning
> `offered` and writing **zero on a second heal**, this build's status is not
> known.
>
> **A status is not guessed here.** `PENDING` is an honest value; a guess is
> not. Items 2, 3 and 5 in that same table are also `OWED` and additionally
> **need this build** to be exercised at all — the include-back affordance is
> committed but absent from the +80 field build, where the chip is still
> `onTap: null`.
>
> **Fill this row only after §7.2d Leg A re-runs green.** Do not promote it on
> the strength of the build having completed.

| Field | Value |
|---|---|
| **Tag** | **NONE.** There is no `build-81` tag — `git tag --list 'build-8*'` returns `build-80`, `build-82`, `build-83` only. Standing convention 1 was not applied to this build, so there is **no tag that is the app-bytes SHA**; the bump commit below is the only identifier. |
| **Git SHA (app bytes)** | **`0842e6e`** — `chore(release): 2.5.10+81 for the integration test build`. **iOS↔Android join key.** |
| **Branch at build time** | `integration/test-build-2026-08-24` — **not `main`, and not an ancestor of `main`.** |
| **App-bytes ancestry** | Base `main` @ **`c14368d`** **+** `feat/design-card` @ **`18479ba`** **+** `feat/schedule-v3-model` @ **`8368255`** (that branch moved during the session — pinned so the build is reproducible), merged as `ec05ae1` / `be3ed43`, then bumped. Source-branch tips per `audit/INTEGRATION_TEST_BUILD.md` @ `5cb8d63`. |
| **Version name** | `2.5.10` |
| **Android versionCode** | **81** — `kStaffAuthTelemetryAppVersion` moved in the SAME commit; verified in-tree at `0842e6e`. **Treat versionCode 81 as CONSUMED**: the branch inherited +80 from `main` and neither feature branch bumped it, so building at +80 would have burned a code `main` still needed. |
| **Android artifact** | `PENDING` |
| **Signer** | `PENDING` — verify by IDENTITY per standing convention 2. |
| **Test suite at build time** | `PENDING` |
| **iOS** | `PENDING`. Note there is no `build-81` tag and the workflow triggers on `tag_patterns: build-*`, so **no tag-triggered iOS build exists for +81**. |
| **Hardware verification** | ❌ **BLOCKING — see the status box above.** `PARTICIPATION_REENTRY.md` §4 items 2, 3, 4, 5 all `OWED`; item 4 is named as the blocker on this row. |
| **Distribution** | `PENDING`. |

## 2.5.10+80 — the geometry contract: pinned at the wire, healed on connect

| Field | Value |
|---|---|
| **Tag** | **`build-80`** — points at `53a9f53`, **the bump commit itself** (standing convention 1). |
| **Git SHA (app bytes)** | **`53a9f53`** — `chore(release): bump to 2.5.10+80`. **iOS↔Android join key.** |
| **Ledger SHA** | This row is committed **AFTER** the tag, outside it — so the tag **is** the app-bytes SHA and there is **no exclusion diff to compute**. |
| **App-bytes ancestry** | `7367e4b` (+79) **+** `1bc76ee` (#96) **+** `23a00c1` (wire pin) **+** `e5c39c8` (connect-time heal) **+** `2e55685` (repro pin; its `lib/` change is a library-header comment only). |
| **Version name** | `2.5.10` |
| **Android versionCode** | **80** — `kStaffAuthTelemetryAppVersion` moved in the SAME commit and verified in-tree before building. **versionCode 80 CONSUMED.** |
| **Android artifact** | `app-release.aab` · **68,384,006 bytes** · `jarsigner -verify` → **jar verified** · merged manifest `versionCode="80"` / `versionName="2.5.10"` (read from the **merged manifest**, not pubspec) · built 2026-08-18 from isolated worktree `lumina-b80` at tag `build-80`, `git status` **empty before AND after**. Obfuscated; symbols at `build/debug-info/android/` (arm 6.41 MB, arm64 7.37 MB, x64 7.37 MB). |
| **Signer** | `CN=Tyler Honeycutt, OU=Nex-Gen LED LLC, O=Nex-Gen LED LLC, L=Blue Springs, ST=MO, C=US` — verified by **IDENTITY**, per standing convention 2, never by exit code. |
| **Test suite at build time** | **2416 passed · 3 skipped · 0 failed**, run in `lumina-b80` at `build-80` **BEFORE** the build. (+79 was 2382 — the delta is the 34 new geometry tests.) |
| **Hardware smokes** | ⏳ **PENDING — (a)–(d2). The AAB is HELD until they pass on the tag build**, same posture as +79. |
| **iOS** | Not built by this session. |
| **Server state** | Unchanged. `functions/` freeze held throughout; **`config/gameday_planner` `write_jobs` remains `false`** (rolled back 2026-08-18) — re-arming is a deliberate act and is blocked on **#98/#99**. |

### Content gate — `build-79..build-80`, every commit attributed

**Written from `git log`, never from a session summary** (the method line, applied).
Eight commits; **four touch app bytes**:

| SHA | App bytes | What |
|---|---|---|
| `f68ceba` | — | docs: #95 wake-write half passes |
| `8006027` | — | docs: #95 all three smokes pass |
| `774c489` | — | docs: +79 AAB row |
| **`1bc76ee`** | **4 files** | **#96** — controller add/delete/rename through `effectiveUserUid` |
| `9622c51` | — | docs: Game Day teardown |
| **`23a00c1`** | **8 files** | chokepoint geometry pin at both wire exits; `applyToDevice` contract comment corrected |
| **`e5c39c8`** | **1 file** | connect-time segment-shape check |
| **`2e55685`** | **1 file** | repro pin (the `lib/` change is a library-header constraint comment) |
| `a466671` | — | docs: smoke set (a)–(d2), #104 |

> **#96 RIDES ALONG, and it was NOT in the stated scope.** The scope call named
> three landed items; the gate is **four**, because `1bc76ee` sits between the
> tags. Recorded here rather than discovered later — this is exactly the check
> that caught the sports-alerts restructure NOT being in +77.

### What this build actually changes

1. **A geometry pin at the single wire exit** (`23a00c1`). An apply never states
   geometry. Debug asserts; release strips and logs. Provisioning gets a
   separate DOOR (`applyGeometryJson`), not a flag. Fences `applyToDevice`'s
   bypass, the custom-effects builders, `_postUpdate` and the relay **by
   construction** — four builder-shaped censuses (#76/#88/#89/#95) each
   under-counted this family; a pin at the exit cannot.
2. **Geometry repair gets a trigger of its own** (`e5c39c8`). Every prior repair
   call site sat inside a preset-save path, so a controller that booted
   collapsed with healthy presets stayed collapsed indefinitely. Step (d.5)
   runs on connect, ordered before the preset heal so any `psave` captures the
   corrected layout.
3. **Installer-serviced controller writes hit the right account** (`1bc76ee`).

### Carried OPEN, not fixed

- **#104** — Game Day shape-mismatch stall. Degrade-legibly requirement stands;
  the connect-time heal shrinks the window and **cannot** remove it. Diagnosis
  experiment runs post-cut.
- **#102** — `rev` restoration (+81).
- **#103** — custom-effects redesign. Catalog **unreachable** behind two gates;
  standing constraint recorded in the source file itself.

## 2.5.10+79 — #95, the channel that could not be woken

Supersedes the withdrawn **+78**. Same content plus the one fix that withdrew it.

| Field | Value |
|---|---|
| **Tag** | **`build-79`** — points at `7367e4b`, the bump commit itself (standing convention 1). |
| **Git SHA (app bytes)** | **`7367e4b`** — `chore(release): bump to 2.5.10+79`. **iOS↔Android join key.** |
| **App-bytes ancestry** | `100174a` (+77) **+** the +78 content (`f59299c` unified monitoring & C10/#90 rows, `9735ed7` #89, `46b0d97` #80, `721e26e` #88, `ee28686` #3, `25b8531` #76 `of`) **+** `c204577` **#95**. |
| **Ledger SHA** | Ledger row committed AFTER the tag, outside it — so the tag **is** the app-bytes SHA, no exclusion diff to compute. |
| **Version name** | `2.5.10` |
| **Android versionCode** | **79** — `kStaffAuthTelemetryAppVersion` moved in the same commit, verified in-tree before building. |
| **Android artifact** | `app-release.aab` · **68,366,071 bytes** · `jarsigner -verify` → **jar verified** · merged manifest `versionCode="79"` / `versionName="2.5.10"` · built 2026-08-17 from isolated worktree `lumina-b79` at tag `build-79`, `git status` empty **before and after**. Obfuscated; symbols at `build/debug-info/android/` (arm, arm64, x64). **versionCode 79 CONSUMED.** |
| **Signer** | `CN=Tyler Honeycutt, OU=Nex-Gen LED LLC, O=Nex-Gen LED LLC, L=Blue Springs, ST=MO, C=US` — verified by **identity**, per standing convention 2. |
| **iOS** | **Build 310**, `2.5.10`. Built from `build-79` — **confirmed behaviourally on hardware**, see below. |
| **Test suite at build time** | **2382 passed · 3 skipped · 0 failed**, run in `lumina-b79` at `build-79` **before** the build. |
| **Hardware smokes** | **(a), (b), (c) ALL PASS** on bench `.150`, read from `/json/state`. See **#95** in `BUGS_AND_DEBT.md`. |
| **Server state** | `planGameDayFires` deployed 2026-08-17T15:38:15Z (C10 + #90 rows). Server leads client — correct per +74; both rows pure observability, no client dependency. |

### The iOS build number was confirmed by BEHAVIOUR, not by a build record

The app carries no `package_info_plus` and every build is version `2.5.10`
(**#62**), so "310 came from `build-79`" could not be read off the device, and
this session has no Codemagic credential. It was settled by the fix itself: the
greyed, non-participating **bench ch1** chip **rendered a power icon**. On +78
that icon was suppressed by the `!disabled` term #95 removed — so its presence
*is* the +79 bytes. A behavioural discriminator beats an unverifiable
attribution, and this one is worth reusing whenever a build number cannot be
traced.

### Distribution

Android AAB and iOS 310 both exist and are smoke-verified. **Neither is
distributed by this session** — Play closed track and TestFlight are Tyler's
step.

## 2.5.10+78 — WITHDRAWN PRE-DISTRIBUTION. Chain complete, smokes passed, does NOT ship.

> **STATUS: WITHDRAWN 2026-08-17, before any distribution.** Chain complete
> (Android AAB + iOS 308), both smokes passed on hardware — and then
> post-smoke hardware testing found a **release-blocking regression**, **#95**:
> after a single-channel design apply, the untargeted channel rendered with no
> control of any kind and no way back. **versionCode 78 is CONSUMED** and is not
> reusable. Superseded by **+79**.
>
> Nothing reached the Play closed track or TestFlight. iOS 308 exists on App
> Store Connect as an uploaded build and must not be promoted.
>
> **Kept in full, not deleted.** The row below is the identity record for an
> artifact that exists, was signed, and was uploaded to ASC — exactly what this
> ledger is for. A withdrawn build with a consumed versionCode is the case where
> identity matters most, because it is the one nobody remembers a year later.



| Field | Value |
|---|---|
| **Tag** | **`build-78`** — points at `dc7fa54`. |
| **Git SHA (app bytes)** | **`dc7fa54`** — `chore(release): bump to 2.5.10+78`. **iOS↔Android join key.** |
| **App-bytes ancestry** | `100174a` (+77) **+** the `feat/gameday-unified-monitoring` merge (`f59299c`, incl. C10 + #90 planner rows and the Live-Scoring writer fix `478d18f`), the four P2 fixes, and the #76 `of` chokepoint (`25b8531`). |
| **Ledger SHA (tagged)** | `build-78` == `dc7fa54`; the ledger row for this build is committed **after** the tag, so `git diff --stat dc7fa54 build-78 -- . ':(exclude)docs'` is EMPTY by construction. |
| **Version name** | `2.5.10` |
| **Android versionCode** | **78** — `kStaffAuthTelemetryAppVersion` verified at `2.5.10+78` in the same tree **before** building. |
| **Android artifact** | `app-release.aab` · **68,367,494 bytes** · `jarsigner -verify` → **jar verified** · merged manifest `versionCode="78"` / `versionName="2.5.10"` · built 2026-08-17 from isolated worktree `lumina-b78` at tag `build-78`, `git status` empty **before and after**. Obfuscated; symbols at `build/debug-info/android/` (arm, arm64, x64). **versionCode 78 CONSUMED.** |
| **Signer** | `CN=Tyler Honeycutt, OU=Nex-Gen LED LLC, O=Nex-Gen LED LLC, L=Blue Springs, ST=MO, C=US` — the **release** keystore, checked explicitly (see below). The `PKIX path building failed` warning is expected for a self-signed release key and is not a signing failure. |
| **iOS** | **Build 308** — tag-triggered from `build-78`, SHA **`dc7fa54` confirmed**, reported 2026-08-17. `2.5.10`, bundle `com.nexgenled.command`, App Store distribution, min iOS 15.0, signing cert expires 2027-04-28. Identity fields independently verified against the tagged source (`PRODUCT_BUNDLE_IDENTIFIER`, `IPHONEOS_DEPLOYMENT_TARGET = 15.0`, version name) — all match at `dc7fa54`. **This is the chain build.** |
| **iOS — not in chain** | **Build 305** — predates the tag push, source SHA unverified, **EXPIRED**. Superseded by 308. Recorded so it is not mistaken for a +78 artifact later. |
| **Smoke tests** | **Both PASS on hardware** (bench `192.168.1.150`), verified by **`/json/state` reads, not UI**. See below. |
| **Test suite at build time** | **2379 passed · 3 skipped · 0 failed**, run in `lumina-b78` at `build-78` **before** the build. |
| **Server state at build** | `planGameDayFires` deployed 2026-08-17T15:38:15Z (C10 + #90 rows). Server leads client — correct per +74, no client dependency either way. |

### SMOKE TESTS — both PASS, bench `192.168.1.150`, read from `/json/state`

Verified by **JSON state reads, not UI**. That distinction is the whole value:
every geometry defect in this repo's history looked correct in the UI.

**(a) rev-survival.** `seg 1 rev=true` survived a design apply **plus** a
`ps=1` / `ps=2` cycle. Post-cycle read: both segments intact, bounds
`0–128` / `128–290`, `rev:true` still standing on seg 1. **Identical to +77
behaviour** — no regression from the `of` chokepoint change.

**(b) Fix 1, single-channel apply.** Single-channel design applied to seg 0.
Post-apply read:

- both segments present — **no deletion** (#89 class clear);
- untargeted seg 1 bounds **fully intact** (`start 128` / `stop 290` / `len 162`);
- seg 1 exactly `on:false` **and nothing else written** — the #67 exclusion
  contract, *"non-participating segments get `{id:N, on:false}` ONLY"*;
- `rev:true` **still intact through the apply**;
- targeted seg 0 carried only design fields (`fx 83`, `col`, `pal 5`, `on`,
  `bri`) with **`grp`/`spc` at 1/0** — #88's assert-when-unused contract;
- **no geometry written anywhere** — #76 regression clear.

Both the #89 class and the #76 regression are clear on hardware, not by argument.

### iOS build-number reconciliation — ONE OPEN DISCREPANCY

The chain build is **308** and 305 is expired; both are recorded above as
directed. One thing does not reconcile and is left visible rather than smoothed:

**The Codemagic artifact summary read into this session on 2026-08-17 reported
`Version code: 306`** — not 305, not 308 — for a `2.5.10` / `com.nexgenled.command`
/ App Store build, with `altool` beginning an upload of `Lumina.ipa` to App Store
Connect at 18:08:46. That is primary evidence of a **306** artifact existing.

Three readings, unresolved: 306 was a tag-triggered run superseded by 308 (a
re-run after a failed upload); or 306 is the build recorded elsewhere as 305; or
the number was transposed in one of the two reports. **`PROJECT_BUILD_NUMBER`
increments per run**, so 305→306→…→308 across pre-tag and tag-triggered runs is
entirely consistent — which makes the first reading most likely and none of them
provable from here.

**Why it is not dropped:** this ledger exists so a crash report resolves to a
commit. An artifact whose existence is evidenced but whose disposition is
unrecorded is exactly the ambiguity the file is meant to prevent — and a bare
`2.5.10` version name cannot distinguish these builds from one another (**#62**).
**One line from the Codemagic build list closes it:** what 306 was, and whether
it reached App Store Connect. Until then, 308 stands as the chain build on
Tyler's confirmation, and 306 is neither claimed nor denied.

The earlier gap note is superseded: 302–305 are now understood as pre-tag runs,
per the 305 disposition above.

### Two build-input failures worth recording — both cost a code in the past

**1. The first `bundleRelease` FAILED and consumed nothing.**
`Execution failed for task ':app:processReleaseGoogleServices' — File
google-services.json is missing.` A fresh worktree does not get it: it is
**gitignored** (`.gitignore:105`), along with the signing material. No AAB was
produced, so **versionCode 78 was not consumed by the failure** — the code is
consumed by a *built artifact*, not by an attempt.

**Three ignored inputs must be copied into every build worktree**, from the main
repo (the source of truth), not from the previous build worktree:

```
android/app/google-services.json        712 B
android/app/nex-gen-lumina.keystore    2776 B
android/key.properties                  112 B
```

Sizes were diffed against the source after copying, and `git status` in the
worktree stayed **empty** — all three are ignored, so they cannot dirty the tree
or leak into a commit.

**2. Signing was verified by IDENTITY, not by exit code.** Without
`key.properties` + the keystore, a release build does **not** fail — Gradle falls
back to debug signing and reports success, and Play rejects the upload later. So
the signer CN was read out of the artifact and checked to be the Nex-Gen release
key. Same rule as the functions deploy earlier today: **a successful build proves
delivery, never content.**

## 2.5.10+77 — #76's cap closed and wired; geometry stops being fabricated

| Field | Value |
|---|---|
| **Tag** | **`build-77`** — points at the docs-only commit following `100174a`. |
| **Git SHA (app bytes)** | **`100174a`** — `chore(release): bump to 2.5.10+77`. **iOS↔Android join key.** |
| **App-bytes ancestry** | `2aa5c15` (+76) **+** the #76 builders, the non-convergence guard, the geometry gate, its wiring, and #78's client half. |
| **Ledger SHA (tagged)** | The `build-77` tag. `git diff --stat 100174a build-77 -- . ':(exclude)docs'` is EMPTY. |
| **Version name** | `2.5.10` |
| **Android versionCode** | **77** — `kStaffAuthTelemetryAppVersion` moved in the same commit. |
| **Android artifact** | `app-release.aab` · **68,331,830 bytes** · `jarsigner -verify` → **jar verified** · merged manifest `versionCode="77"` / `versionName="2.5.10"` · built 2026-08-14 from isolated worktree `lumina-b77` at tag `build-77`, `git status` empty **before and after**. Obfuscated; symbols at `build/debug-info/android/`. **versionCode 77 CONSUMED.** |
| **iOS** | **Build 301** — tag-triggered from `build-77`, commit **`4f3ab11`**, confirmed against the Codemagic build record 2026-08-15. **No manual twin this time** (+76 produced 297 tag + 298 manual; +77 produced one build from one tag). Chain COMPLETE. |
| **Uploaded** | `<PENDING>` |
| **Supersedes** | **+76** |

**Content gate — six commits, all attributed, nothing unexpected:**
`70726ac` #76 builders · `e1332b6` non-convergence guard + root-on ·
`65ff312` geometry gate · `1aef6d1` gate wiring · `27471bf` #78 server ·
`f4477a7` #78 client.

**The sports-alerts restructure is NOT in this build** — another window's work,
not on `main`. The expectation was corrected before the bump rather than after,
which is the only reason this row is trustworthy.

**#78 shipped ORDERED, server first.** `joinNeighborhood` writes `null`
(deployed `--only functions:joinNeighborhood`) before the client stopped
fabricating. An old client reading `null` falls back to its own 300/15.0 —
today's behaviour exactly. Shipping the client first would have left a +77
client reading old member docs and still seeing a real-looking 300. The client
half had the SAME defaults as `fromFirestore` fallbacks, so without it the
server fix would have been inert.

**The line #78 draws:** stored values stop lying; render-time code may assume a
number, but locally, named (`kAssumedLedCount`), and never written back. The
member editor now prefills EMPTY when unknown — a pre-filled 300 invites the
user to press save and promote a placeholder into a "confirmed" measurement.

> **MY MISS, recorded as an UNFLAGGED OMISSION — not a deferral.** #78's interim
> was item 5 of the +76 build prompt. I did W1–W4, the bump and the tag, and
> simply did not do it, and it did not appear in my +76 report as outstanding.
> A deferral is a decision; this was neither decided nor visible. It surfaced
> only because +77's content gate compared against an expectation. **The audit
> lesson: a build report must enumerate the prompt's items and their status,
> not just describe what was built** — describing the work cannot reveal work
> that is absent.

**BENCH IS NOW ELLIE-SHAPED, permanently.** Via the gated sequence — bounds
verified `0[0,128) 1[128,290)`, then `seg1 rev:true` live, then both ladder
presets re-saved with `ib:true`:

```
preset 1  root on=True   seg0 rev=False  seg1 rev=TRUE
preset 2  root on=False  seg0 rev=False  seg1 rev=TRUE
ps=1 -> seg1 rev=True     ps=2 -> seg1 rev=True     presets parse clean, 18 slots
```

`rev` now **survives a preset load**, which is the exact behaviour that reverted
it on 2026-08-14 and the reason the rig could not previously catch #76's class.
The rig lives in the configuration that catches the bug.

**Suite 2311 / 3 skipped / 0 failed** (from 2302). `analyze lib/ test/`: 0
errors. Functions 392 / 17 unchanged.

---
## 2.5.10+76 — every legible server refusal gets a customer surface

| Field | Value |
|---|---|
| **Tag** | **`build-76`** — points at the docs-only commit following `2aa5c15`. |
| **Git SHA (app bytes)** | **`2aa5c15`** — `chore(release): bump to 2.5.10+76`. **iOS↔Android join key.** |
| **App-bytes ancestry** | `7796a40` (+75) **+** W4, the gate reader, W2+W3, W1. |
| **Ledger SHA (tagged)** | The `build-76` tag. `git diff --stat 2aa5c15 build-76 -- . ':(exclude)docs'` is EMPTY. |
| **Version name** | `2.5.10` |
| **Android versionCode** | **76** — `kStaffAuthTelemetryAppVersion` moved in the same commit. |
| **Android artifact** | `app-release.aab` · **68,316,478 bytes** · `jarsigner -verify` → **jar verified** · merged manifest `versionCode="76"` / `versionName="2.5.10"` · built 2026-08-13 from isolated worktree `lumina-b76` at tag `build-76`, `git status` empty **before and after**. Obfuscated; symbols at `build/debug-info/android/`. **versionCode 76 CONSUMED.** |
| **iOS** | **Build 298** (manual, Branch `main`, commit `f7323c2`) — the artifact TestFlight served and the one on-device. **Build 297** is its tag-triggered twin (GitHub webhook, tag `build-76`, same commit `f7323c2`). **Both are valid +76 artifacts, byte-identical in source.** Confirmed from the Codemagic build records 2026-08-13. |
| **Uploaded** | `<PENDING>` |
| **Supersedes** | **+75** |

**Theme: a refusal nobody sees is still a silent drop.** Three server-side
guards shipped legible refusals in the preceding days — #69/#71 consent, the
readiness gate, #67's partition — and every one of them was legible to the
server log and to nobody else.

**W4 — the R2 fact** (`b0bfa05`). The healer measures
`base_ladder_asserts_segments` on the LAN connect it already performs: do
presets **1 and 2**, the only two `baseRestorePayload` can load, each carry a
`seg` array with an explicit `on` for every device channel? `null` is not
`false` three times over (no bus list, `PresetsReadState.unknown`, relay rather
than LAN) because `false` moves an account into log-only and a failed GET must
never do that. `deviceEmpty` IS `false` — we looked, there are no presets. A
segment present but SILENT about `on` counts as not asserted: precisely the
inherited-state case #67 exists to eliminate. Zero-mutation on reconnect is
pinned, since the disposition mirror nearly broke the equivalent guarantee.
**This begins hardening R2 per account with no server change — the gate already
consumes the field.**

**W2 — the gate's client state** (`8bd6237`, `5d50353`). Eight of ten live
accounts are held in log-only and saw a UI that looked armed. The banner
reflects the planner's persisted verdict, names the missing item, and offers the
one fix performable in-app. Armed renders NOTHING; graduation is said ONCE,
device-locally. Advisory renders nothing at all — `gated_no_ladder_unknown` is
ours to collect (W4), not the customer's to fix. The reader never invents a
refusal: absent, empty and malformed all read as armed.

**W3 — the badge** (`5d50353`). Only the UPCOMING branch consults the gate; live
and final are reports of fact and cannot be wrong about the future. The verdict
is READ at the call site rather than polled by the badge, so its own cadence
stays uncoupled — the coupling that once froze it for celebrations-off users.

> **W3 SCOPE, and the residual stated plainly.** Gated-state only. `will-fire`
> needs `users/{uid}/fire_jobs` and `skipped(reason)` needs a per-user mirror of
> skip reasons; **neither is client-readable** — no rule matches either path and
> there is no recursive wildcard under `users/{userId}`. Wiring them needs a
> rules deploy, which moves on its own clock per the +74 lesson rather than
> riding a client build. **Residual: a non-gated account whose specific game was
> skipped still shows plain "Today".** That is incomplete honesty, not a false
> promise — that account does fire, just not for that game. Filed as follow-up;
> the fleet-wide `gameday_plan_log` must never be client-exposed.

**W1 — the refusal surface** (`5cb3852`, #73). `initiateSyncSession` has **no
foreground caller**: at the moment of refusal there is no user, no BuildContext
and no Riverpod, so a snackbar is structurally impossible. Persist always,
notify for `consent_blocked`/`consent_missing`, **silent for**
`skip_next_active` — they asked to skip it. Dedup keyed **(eventId, reason)**:
the notification announces the TRANSITION, the banner shows the STANDING state,
pinned by a test running ten worker attempts across one blocked night and
asserting exactly one announcement. The key excludes message and timestamp, so a
reworded server message cannot re-notify. **Permission gates immediacy, never
legibility** — persistence runs first and unconditionally, every notification
failure path is swallowed, and with notifications denied the banner is fully
functional. No new dependency.

**The 297 "gap" is resolved, and my reading of it was wrong.** I recorded 295 → 296 → 298 as an
unexplained gap that *weakened* the no-stray-build inference. The opposite was true: **297 IS the
tag build**, fired by the GitHub webhook on tag `build-76` exactly as the #62 pipeline is designed
to. 298 was a manual duplicate started at 12:32 from Branch `main`, on the same commit. The
tag-only trigger has not drifted; there was never a stray push-build. Recorded because the
inference, not just the number, is what needed correcting — a numbering gap can mean a build
succeeded twice as easily as it can mean something ran that should not have.

> **CONVENTION — prefer re-running the TAG build over a manual `main` start.** A manual build
> from Branch `main` is safe only while `main`'s tip still equals the tag. Here it did, so 297 and
> 298 carry identical source. But `main` moved within the hour (five docs-only commits followed
> `f7323c2`), and a manual `main` build started after that would carry a different SHA — same app
> bytes, different identity, and the ledger's join key stops matching the artifact. The tag is the
> deliberate act; re-run it rather than reaching for the branch.

> ⚠️ **OPEN — BOTH BUILDS "finished with post-processing failed".** The same step failed on 297
> and 298, which makes it systematic rather than a flake. Submission itself succeeded — 298 reached
> TestFlight and the device — so the failure is downstream of the build and upload. Suspected
> dSYM/artifact publishing. **Step name pending from the log**; filed when Tyler reports it. Until
> then the symbol files for +76 should not be assumed archived on Codemagic's side — the local
> Android `build/debug-info/` symbols are unaffected.
**Suites:** Dart **2272 / 3 skipped / 0 failed**, from +75's 2218 — +23 (W4),
+15 (gate reader), +16 (W1). `flutter analyze lib/ test/`: **0 errors**.
Functions unchanged at **392 / 17** — no server code in this build, and **no
deploys were performed**.

**Carried forward:** the +75 on-device join smoke is still PENDING. One
fresh-account invite-code join on +76 closes it for both builds.

---
> ### THE JOIN-SMOKE ACCOUNT WAS A CUSTOMER — SMOKE VALID, JOIN REVERTED
>
> The account used was **`YcSGiwesJuS7Qsh1aql0Qh1jqYh2` = stegall.s@yahoo.com** — not a fresh
> test account. It is a **real customer**, row 6 of the Game Day census, with a real controller
> (`80_f3_da_b3_b8_20`, `192.168.1.250`).
>
> The smoke result stands: the join path works on device, which is what it was there to prove.
> What does NOT stand is the reason `sync_fanout` was scoped to this group. The flag record says:
> *"Chosen because it is bench-created and its only members are tyler.honeycutt and
> nex-genadmin — **no customer**."* **That premise is now false.**
>
> Their member doc is `participationStatus:"active"`, so the fanout loop would serve them, and
> `resolveMemberTargets` would resolve `192.168.1.250` from their controllers subcollection.
> **The next crew broadcast in the demo group would write commands to a customer's lights.**
> Not spontaneous — a fanout only runs when someone initiates one — but the next `fanout-verify`
> run would do it.
>
> They have no `syncConsent` doc, so `initiateSyncSession` would skip them; `applySyncPattern`
> does not consult consent at all, so the fanout path is the exposed one.
>
> **REVERTED 2026-08-13, verified in both places.** Tyler confirmed Blue Line was a genuine
> non-member, so the smoke is VALID and the flag is closed for +75 and +76. The membership was
> then removed, because a commercial customer's bar is not a rig asset:
>
> ```
> memberUids (2): wrQRUUKy, KOerj0ui      Blue Line present: false
> members/{blueline} exists: false        member docs remaining: 2
> ```
>
> **Blue Line's own state untouched**, checked before and after: 1 controller
> (`80_f3_da_b3_b8_20`), 75 user-doc keys, 3 Game Day configs, `gameday_gate_blocking` unchanged
> at `["gated_no_facts"]`. Crews they belong to: 0 — the demo crew was their only one, which is
> why removal restores them exactly to where they started. The member doc had no subcollections,
> so nothing was orphaned.
>
> `arrayRemove(U)` — the ELEMENT, not `[U]`. **#74 is one week old** and this is the same call
> shape that took `initiateSyncSession` down.
>
> **The fanout scoping premise is restored:** the demo group's only members are again
> `tyler.honeycutt` and `nex-genadmin`, which is what `config/sync_fanout`'s allowlist entry
> claims.
>
> **STILL WANTED: a dedicated outsider-uid rig asset.** A known clean non-member has been needed
> three times this week. Five-minute setup whenever Tyler makes one — a purpose-built test
> account, recorded here as a rig asset, so the next smoke never reaches for a customer.

## 2.5.10+75 — F-3's app half ships; the +74 join regression is closed

| Field | Value |
|---|---|
| **Tag** | **`build-75`** — points at the docs-only commit that follows `7796a40`; app bytes are `7796a40`. |
| **Git SHA (app bytes)** | **`7796a40`** — `chore(release): bump to 2.5.10+75`. **iOS↔Android join key.** |
| **App-bytes ancestry** | `850c0db` (+74) **+** the rebased F-3 app half **+** join-navigation **+** leave-sync restore. |
| **Ledger SHA (tagged)** | The `build-75` tag. `git diff --stat 7796a40 build-75 -- . ':(exclude)docs'` is EMPTY. |
| **Version name** | `2.5.10` |
| **Android versionCode** | **75** — merged manifest. `kStaffAuthTelemetryAppVersion` moved in the same commit. |
| **Android artifact** | `app-release.aab` · **68,283,657 bytes** · `jarsigner -verify` → **jar verified** · built 2026-08-13 from isolated worktree `lumina-b75` at tag `build-75`, `git status` empty before **and** after. Obfuscated; symbols at `build/debug-info/android/` (arm, arm64, x64). **versionCode 75 CONSUMED.** |
| **iOS** | **Build 296** — reported by Tyler 2026-08-13 for the `build-75` tag. **Trigger and checked-out SHA NOT independently confirmed:** this session has no Codemagic credential, so "triggered by the tag, built from `0769e70`" rests on the tag-only webhook plus Tyler's attribution, not on a read of the build record. Corroboration, not proof: +74 was 295 and +75 is 296 with no gap, which is consistent with no stray push-build having run between the two tags. |
| **Uploaded** | **DISTRIBUTED 2026-08-13** — Play **closed testing track** + **TestFlight** (iOS 296, tag `build-75`). Supersedes +74 on BOTH tracks. |
| **Supersedes** | **+74** (join regression) — superseded on both tracks. |
| **OPEN AT DISTRIBUTION** | ✅ **CLOSED 2026-08-13 — on-device join smoke PASSED on +76 (iOS 298).** A non-member account joined the demo crew by invite code; the app confirmed "Welcome to demo" and the server shows `memberUids` at 3 with an `active` member doc. The +74 regression path is verified fixed ON DEVICE, for +75 and +76 both. Was: ⚠️ pending. Posted on the strength of the F-3 c5 callable proof in production (membership written same-batch, server-side). The app's UI wiring TO that callable is unit-tested (`neighborhood_join_reflects_in_ui_test.dart`, 6 cases) but **has not been exercised on a device**. Closed by exactly one thing: **a fresh-account join by invite code on +75**. Until then the claim is "the server accepts the join" — not "the app performs it". |

**Why this build exists**

+74 shipped F-3's rules live with its app half stranded on an unmerged branch.
Reproduced against production with CLIENT credentials — 403 PERMISSION_DENIED for
a non-member **and** for a member. Joining a crew was broken for every caller.

**Rebase resolution, file by file** (`rebase/f3-onto-main`, 5 commits replayed +
2 cherry-picked, zero conflicts):

- `functions/src/applySyncPattern.ts` — **main's copy survives, verified by
  reading.** `mergeDenormTargets` / `db.getAll(...)` / `no_address` (#70) and
  `readSyncFanoutPolicy` / `fanoutsForGroup` / `group_allowlist` (scoped fanout)
  all present. The "keep main wholesale" policy was never actually exercised:
  **the F-3 branch never touched this file.** The 172-line diff reported on
  2026-08-13 was main being AHEAD, not the branch diverging — a distinction worth
  recording, because "no conflict" here is structural, not luck.
- `lib/features/neighborhood/` — branch's version taken. Callable
  `joinNeighborhood`, `/neighborhood_public` discovery; the client-side
  `where('inviteCode')` + `arrayUnion([uid])` self-insert is gone. The nearby-groups
  overlap auto-merged correctly: the public card calls `joinPublicGroup(group.id)`,
  not the invite-code path, which is right because the projection carries no code.
- `firestore.rules` — **byte-identical to `a83193f`, the source that was actually
  deployed.** `git diff a83193f HEAD -- firestore.rules` is empty, so main and
  production have converged and the next rules deploy cannot silently drift prod.
- `lib/features/neighborhood/neighborhood_sync_engine.dart` — rebased copy has 10
  lines the branch lacked: main's S3b `publishParticipatingChannels`. Main's work
  preserved, not clobbered.

**Suite reconciliation** — Dart **2218 passed / 3 skipped / 0 failed**, from
+74's 2165. Every one of the +53 accounted for:

| Source | Δ |
|---|---|
| `test/bench/fanout_verify_test.dart` (new) | +33 |
| `neighborhood_join_reflects_in_ui_test.dart` (new) | +6 |
| `neighborhood_sync_engine_teardown_test.dart` (12 → 15, **modified, not new**) | +3 |
| `pre_sync_scene_persistence_test.dart` (new) | +11 |
| **total** | **+53** |

The join-membership branch contributes **20**, not the +21 carried in the plan.
Not a loss: all three of its test files are byte-identical to the branch tip
(`git diff fix/neighborhood-join-membership HEAD -- <files>` empty), so nothing
was dropped in the cherry-pick — the +21 figure was simply imprecise. Functions
suite **313 / 13 suites** (was 291 / 12; `joinNeighborhood.test.js` adds 22).
`flutter analyze lib/ test/` — **0 errors**.

**PRE-DISTRIBUTION CONTENT GATE** — `git log 850c0db..build-75 -- lib functions
firestore.rules`, every commit named:

| Commit | Workstream |
|---|---|
| `7796a40` | release — version bump |
| `6caefa5` | join-membership — leave-sync restore |
| `bcf6ea3` | join-membership — join-navigation / UI reflect |
| `71e7fb8` | F-3 (rebased from `a83193f`) |

Four commits, nothing unattributed, nothing unexpected.

**Must-be-present, read AT THE TAG** (`git show build-75:<file>`), not inferred
from the merge:

- `functions/src/applySyncPattern.ts` → `mergeDenormTargets`, `db.getAll(...)`,
  `no_address` (#70 `06e36dc`) and `readSyncFanoutPolicy`, `fanoutsForGroup`,
  `group_allowlist` (scoped fanout `dab5b27`). Both commits confirmed ancestors
  of `build-75`. **Neither reverted.**
- `lib/features/neighborhood/neighborhood_service.dart` → `httpsCallable(
  'joinNeighborhood')`, `joinPublicGroup`, `/neighborhood_public`. F-3's app half
  is in the build.

**A trap worth recording: `a83193f` is NOT an ancestor of `build-75`.** The
rebase reshaped it into `71e7fb8`; the content survives, the hash does not. An
ancestry test on a deployed SHA therefore raises a FALSE ALARM after any rebase.
The correct test is per-path content equality —
`git diff a83193f build-75 -- firestore.rules functions/src/joinNeighborhood.ts
functions/index.js` → **0 lines on all three**. Do not diff whole directories for
this: the target legitimately carries other work, so a non-empty directory diff
proves nothing in either direction.

**RULES FREEZE LIFTED as of `0769e70`.** Rules deploys from `main` are safe —
main and production are equivalent by source and by behaviour (below).
**FUNCTIONS DEPLOYS REMAIN FROZEN until the #69 prompt.**

### Pre-distribution smoke plan (Tyler, on device, against production)

Nothing is posted to either track until these pass. This is the +74 lesson: that
build was internally consistent and still shipped a dead join path, because no
one exercised the path end-to-end before distribution.

**a. Build-number check FIRST, before any testing.** Read what Codemagic reports
for the `build-75` tag, then confirm the installed app shows the SAME number
(Settings → version). On 2026-08-11 TestFlight served a stale 288 while 291 was
the real build and a hardware run was attributed to the wrong artifact. If the
numbers differ, STOP — every later result is unattributable.

**b. Join a crew by invite code** — the exact path dead in +74. Use a test
account that is NOT already a member. Expected: the join succeeds, the crew
appears in the list, and membership is written SERVER-side by the callable (the
client no longer writes `memberUids`). A silent no-op or a permission error is a
FAIL, and `bcf6ea3` specifically made a silent failure surface as a message.

**c. Nearby-group discovery** renders from `/neighborhood_public` — public crews
appear with NO invite code exposed, and joining one goes through
`joinPublicGroup(groupId)`, not the invite-code path.

**d. If either fails, capture before retrying:** the exact on-screen error text;
the build number from (a); whether the account was already a member; and the
Cloud Function log for `joinNeighborhood` around the attempt
(`gcloud logging read 'resource.labels.service_name="joinneighborhood"'`). A
client-side permission error and a callable-side refusal look identical on the
handset and are diagnosed from opposite ends.
**Rules/functions convergence, verified both ways.** Source: `git diff a83193f HEAD`
is **0 lines** for `firestore.rules`, `functions/src/joinNeighborhood.ts` and
`functions/index.js` — main now equals the source that was actually deployed on
2026-08-12. Behaviourally, against the LIVE ruleset with client credentials:

```
GET /neighborhoods/8b25LBEh...  MEMBER     (wrQRUUKy)       -> HTTP 200  readable
GET /neighborhoods/8b25LBEh...  NON-MEMBER (f3_repro_probe) -> HTTP 403  denied
```

which is exactly `allow read: if isGroupMember() || isGroupCreator()`. The source
identity alone would not have proved this — the Rules API still 403s to the ADC
token, so behaviour is the evidence and source identity is the corroboration.

**No deploy in this step.** The rules freeze can lift now that main and production
have converged; **functions deploys remain frozen until Prompt 2.**

---
## 2.5.10+74 — legacy installer entries retired; first build carrying a verified crew fanout

| Field | Value |
|---|---|
| **Tag** | **`build-74`** — the deliberate act that produced the iOS build (#62). The tag points at the docs-only commit that follows `850c0db`; the app bytes are `850c0db` (see below). |
| **Git SHA (app bytes)** | **`850c0db`** — `feat(staff): retire the legacy installer entry points; bump to 2.5.10+74`. **iOS↔Android join key.** |
| **App-bytes ancestry** | `1d95104` (+73) **+** the staff-entry retirement — **and nothing else.** Corrected 2026-08-13: the original row credited "F-3 security" and "the #70 fanout fix" here. Both are real and both are LIVE IN PRODUCTION, but neither is app bytes — #70 is `functions/` (deployed 22:20:40Z, independent of any build) and F-3 is `firestore.rules` + a callable, whose **app-side half is not on `main` at all** (see the WARNING below). The full app-bytes delta is: `git diff --stat 1d95104 build-74 -- lib pubspec.yaml` → 10 files, +223/-856. |
| **Ledger SHA (tagged)** | The `build-74` tag, docs-only on top of `850c0db`. Verified with a tree comparison, not a grep — `git diff --stat 850c0db build-74 -- . ':(exclude)docs'` is EMPTY, so the tag builds byte-identical app code. Deliberately named by TAG, not by hash: a commit cannot state its own SHA (amending to insert it changes it), and that self-invalidating reference has bitten this ledger before. |
| **Version name** | `2.5.10` |
| **Android versionCode** | **74** — merged manifest (`android:versionCode="74"`, `android:versionName="2.5.10"`), read from the manifest and not from pubspec. `kStaffAuthTelemetryAppVersion` moved to `2.5.10+74` in the same commit; they are one fact in two files. |
| **Android artifact** | `app-release.aab` · **68,271,666 bytes** · `jarsigner -verify` → **jar verified** · built 2026-08-12 from isolated worktree `lumina-b74` at tag `build-74`, `git status` empty before **and** after. Obfuscated; symbols at `build/debug-info/android/` (arm, arm64, x64) — archive, never commit. **versionCode 74 is now CONSUMED: a built AAB consumes its code even if never uploaded.** |
| **iOS** | **Build 295**, from tag `build-74` (Codemagic). |
| **Uploaded** | iOS to TestFlight; Android AAB to the **Play closed testing track** (both reported by Tyler 2026-08-13). |
| **STATUS** | ⚠️ **SUPERSEDED by +75 — JOIN REGRESSION.** Shipped with F-3's rules live but its app half absent, so joining a crew by invite code fails. See the warning below. Not a distribution candidate. |
| **Supersedes** | **+73** |

**Contents since +73**

- **Legacy installer entry points retired** (`audit/INSTALLER_ENTRY.md`). Two
  parallel entries existed, both live, both minting real server-side staff
  tokens, landing on two different destinations. `/staff/pin` superseded the
  legacy path on 2026-04-09 but only the login-screen caller was migrated — the
  documentation was not stale, the code was. `installer_pin_screen.dart` (361
  lines) and `admin/admin_dashboard_screen.dart` (248) deleted with routes
  `/installer/pin` and `/admin/pin`; Day 1 / Day 2 session-expiry gates
  repointed to `staffPin`.
- **The Settings 5-tap is gone.** This was the entry Tyler had been using in the
  field. On this build installer mode is reachable only via the login-screen
  logo 5-tap or the visible "Installer" button on `/link-account`.
- **The `/link-account` "Media" button removed** — it pushed a 4-digit staff PIN
  screen while `MediaAccessCodeScreen` expects a 6-character media code, on the
  default path of every fresh sign-up including a reviewer's. Repointing it
  would not have fixed it: `media_codes`/`media_access_logs` have no
  `firestore.rules` coverage, `/media` is in no `appRedirect` allow-list, and the
  screen fabricates an `installerSessionProvider` with no minted token.
- **`/sales/pin` and the visible "Installer" button KEPT deliberately** — the
  former because `sales_landing_screen` still bounces to it on session expiry,
  the latter because it is an open submission-review question and not something
  to change silently under a release.
- **Server work verified before this build, not after** — #70 (crew fanout wrote
  `controllerIp:""`, so no real bridge could ever execute it) fixed in `06e36dc`,
  deployed 22:20:40Z, and proven on hardware at **4/4** the same evening:
  `A converged after ~2s (real bridge)`, strip carrying `seg0 fx=88 pal=5`
  red/blue, A's command `completed` against `ip="192.168.1.150"`. Also carries
  F-3 and the #66 end-fire guard. **The fanout fix is server-side and is already
  live for the demo group regardless of this build** — +74 does not gate it.

> ### ⚠️ WARNING — F-3 IS DEPLOYED BUT ITS APP HALF IS NOT IN THIS BUILD
>
> Discovered during the +74 identity verification, 2026-08-13. F-3 lives on
> branch `fix/f3-neighborhood-security` (`a83193f`), which was **never merged to
> `main`**. Its rules and `joinNeighborhood` callable were deployed to production
> from the worktree on 2026-08-12; its **285 lines of `lib/features/neighborhood/`
> changes ship only in a build, and +74 does not contain them.**
>
> The deployed rule is `allow read: if isGroupMember() || isGroupCreator()`, and
> self-insertion into `memberUids` is refused. +74's `NeighborhoodService.joinGroup`
> still does the pre-F-3 thing — queries `/neighborhoods` by `inviteCode`, then
> `update({memberUids: arrayUnion([uid])})` and writes `members/{uid}` client-side.
> A non-member cannot perform that read.
>
> **Expected consequence in +74: joining a crew by invite code fails with
> permission-denied, and so does nearby-group discovery** (the
> `/neighborhood_public` projection reader is branch-only). Creating a group and
> existing members' in-crew function are unaffected.
>
> **REPRODUCED against production 2026-08-13** with CLIENT credentials (not the
> admin SDK, which bypasses rules). Ran +74's exact first step - a `runQuery` on
> `/neighborhoods` filtered by `inviteCode` - for the "demo" group:
>
> ```
> NON-MEMBER (synthetic uid f3_repro_probe)
>   HTTP 403 {"error":{"code":403,"message":"Missing or insufficient permissions.",
>             "status":"PERMISSION_DENIED"}}
> MEMBER     (wrQRUUKy, in the group)
>   HTTP 403 {"error":{"code":403,"message":"Missing or insufficient permissions.",
>             "status":"PERMISSION_DENIED"}}
> ```
>
> **Worse than derived: the MEMBER is denied too.** A collection query is allowed
> only when its constraints prove every matched document satisfies the rule; a
> filter on `inviteCode` proves nothing about `memberUids`, so Firestore refuses
> the query outright rather than filtering it. `joinGroup` therefore fails for
> EVERY caller in +74, not only for new joiners. The caveat is closed.
>
> Merging the branch is **not** a clean fix: its `functions/src/applySyncPattern.ts`
> predates the scoped fanout (`dab5b27`) and the #70 address fix (`06e36dc`), so a
> naive merge reverts both. Rebase onto `main` and keep `main`'s copy of that file.
>
> **Do not deploy `firestore.rules` or `functions` from `main` until this is
> resolved** — `main`'s rules predate F-3 and would reopen the P0.

**Hardware state at cut:** bench `.150` restored to `on=false bri=200 ps=2`.
Controller config untouched — type 30 / RGB order 1 remains source of truth.

---

## 2.5.10+73 — participation reads buses from the healer's own cfg

| Field | Value |
|---|---|
| **Git SHA (app bytes)** | **`1d95104`** — `chore(release): bump to 2.5.10+73`. **iOS↔Android join key.** |
| **App-bytes ancestry** | `4f76b56` (+72) **+** the bus-source rewire. |
| **Version name** | `2.5.10` |
| **Android versionCode** | **73** — merged manifest (`android:versionCode="73"`, `android:versionName="2.5.10"`) |
| **Android artifact** | `app-release.aab` · **68,296,715 bytes** · `jarsigner -verify` → **jar verified** · built 2026-08-12 from an isolated worktree at `1d95104`, `git status` empty before **and** after |
| **iOS** | **Build 292**, from `1d95104`. Installed build verified against Codemagic **before** connecting (`2.5.10 (292)`), and distinct from 291 — which is what makes the 05:04:23.001Z run attributable to +73 rather than to a lucky +72. |
| **Uploaded** | **NO.** TestFlight distribution for §7.2d is a verification path, not production exposure (Conventions). |
| **Supersedes** | **+72** |

**Contents since +72**

- **Bus-source rewire** — participation resolves the bus list from
  `ControllerClockInfo.hardware`, parsed from the `/json/cfg` the healer has
  already fetched, instead of `deviceHardwareConfigProvider`. §7.2d proved that
  provider hands back a **stale cached null at the same instant the healer's own
  read succeeds** (#63). `wled_service.dart`'s inline `hw.led` parsing was
  extracted to `hardwareConfigFromCfg()` and `getConfig()` rewired to it, so both
  paths share **one** parser.
- **Approved decision reversal** — "the caller owns the bus-list derivation" is
  reversed for the bus leg only. The original constraint (no second parser, no
  `ref` in the healer) is better served by this shape than by the provider. The
  **roofline** leg is unchanged: still the caller's awaited Firestore future.
- **`noBusesConfigured`** disposition added — "we read `hw.led` and the
  controller reports no LED outputs", now distinguishable from "we could not
  read it". `shapeUnknown` is retained although it should be unreachable from
  the healer path: an unreachable disposition that fires anyway is the signal
  worth having.

**What the 20s bound covers now:** the **roofline await only**. The bus leg no
longer crosses a provider boundary and cannot time out.

**Verification:** suite run **from `1d95104` inside the build worktree** —
**2159 passed · 3 skipped · 6 failed**, of which 1 is pre-existing
(`base_ladder_repair_live_test`) and **5 are #64**, a midnight-wrap defect in the
lease integration test, reproduced at pre-change HEAD in a clean worktree.

Re-run after local midnight on the same tree, no code change:
**2164 passed · 3 skipped · 1 failed** — the pre-existing hardware test alone.
**2164 was the baseline AT +73** — superseded; see "SUITE BASELINE —
authoritative line" near the top of this file for the current number, and for
why `base_ladder_repair_live_test` is no longer red. Up 4 from +72's 2160 (3 parser / one-fetch tests,
1 disposition test). #64 is deterministic, not flaky: the same five went red at
23:45 and green at 23:59.

### §7.2d ON +73 (build 292) — **GREEN. First participation publish from the healer on real hardware.**

Ran 2026-08-12 **05:04:23.001Z**. Read with a client credential.

```
participating_channels                 [0, 1]
participating_channels_device_ids      [0, 1]
participating_channels_source          healer      <- was neighborhood_sync
participating_channels_at              05:04:23.001Z   <- was 2026-08-11T18:20:14.409Z
participating_channels_publish_count   1           <- appeared
participation_publish_disposition      offered
participation_publish_disposition_at   05:04:23.001Z
base_boundaries                        3 rows, MATCH to timers.ins, count 3 -> 4
light.gc.col                           2.8
```

Disposition transition: `SKIPPED(bus list resolved empty — shape unknown)` →
**`offered`**.

**Step 6 confirmed again:** all three families carry the identical `_at`
(`05:04:23.001Z`) — participation, base boundaries and the mirror in one
`set(merge: true)`.

**The `[0, 1]` assertion is evidence-based, not assumed.** The bench roofline
holds one segment (channel 0, `isPrimary: true`), so the resolver's answer is
primaries `{0}` ∪ untraced device channels `{1}` = `[0, 1]`. Correct, and not a
superset.

**Build identity mattered and was checked.** `offered` is byte-identical in +72
and +73, so Firestore alone cannot tell them apart — a +72 build could have
produced this result if `deviceHardwareConfigProvider` happened to be warm, which
is exactly the timing luck +73 removes. Build **292** (≠ 291) is what makes this
attributable.

#### Leg A — DEDUP ON HARDWARE: **GREEN**

Second heal via a Wi-Fi cycle (endpoint key change — a genuine healer re-run, not
a backgrounding, which would not re-fire the listener and would pass vacuously).
App process kept alive throughout.

```
participating_channels             publish_count 1 -> 1  (+0)   value changed: no
base_boundaries                    publish_count 4 -> 4  (+0)   value changed: no
participation_publish_disposition  offered -> offered
all _at unchanged at 05:04:23.001Z
```

**Zero mutations.** All three memos held — including the disposition memo, which
is the one that would have silently turned this from a 0-write pass into a
1-write regression when the mirror shipped.

#### Leg B — ROOFLINE DISCRIMINATION: **GREEN**. `[0]`, first ever.

The rig was made discriminating first. **Live source determined from code, not
assumed:** `currentRooflineConfigProvider` maps
`streamPixelMapChannels(uid, controllerId)` through
`aggregatePixelMapChannelsToConfig`, so the live collection is **`pixelMap`** —
`roofline_config` is legacy migration-only and writing there would have changed
nothing.

Written (permanent, per Tyler) to
`users/wrQRUUKyXyc0deyuu0ORS6wsovO2/controllers/192_168_1_150/pixelMap/1`,
which did not previously exist:

```json
{"channel_index": 1, "source_pixel_count": 162, "map_version": 1,
 "is_stale": false, "name": "Bench ch1 (secondary)",
 "segments": [{"id": "ch1-secondary", "channel_index": 1,
               "is_primary": false, "pixel_count": 10, "points": [], ...}]}
```

Every field was checked against `RooflineSegment.fromJson` before writing — all
default safely, so no other consumer breaks. `source_pixel_count: 162` matches
bus 1's real length, so `pixelMapStalenessProvider` does not flag it.

Result after a Wi-Fi cycle:

```
participating_channels                 [0]          <- was [0, 1]
participating_channels_device_ids      [0, 1]       <- device shape still both buses
participating_channels_previous        [0, 1]       <- FIRST time this field has been written
participating_channels_publish_count   1 -> 2
participating_channels_at              05:21:54.099Z
base_boundaries                        DEDUPED (count 4, _at still 05:04:23.001Z)
participation_publish_disposition      offered, DEDUPED (_at still 05:04:23.001Z)
```

`tracedChannels {0,1}`, `primaryChannels {0}`, `untraced {}` ⇒ `[0]`. **The
"traced but NOT primary ⇒ EXCLUDED" branch executed against real hardware for
the first time anywhere**, and the roofline await demonstrably held — a sampled
(unresolved) roofline would have produced `[0, 1]`.

`_previous: [0, 1]` is also its first hardware exercise: an in-session change,
so the memo was warm and the superseded value was recorded rather than deleted.

**The bench rig is now discriminating for the roofline leg** and the segment
stays in place. Cross-ref **#65**: this branch remains **unreachable in
production** until some code path can set `is_primary: false` — so this proves
the resolver and the await, not that any customer is in this state.

#### Single-write property — the accurate count

Two hardware confirmations of families sharing one `_at`, not four:

| run | families in the write | shared `_at` |
|---|---|---|
| 04:19:08.171Z (+72) | base boundaries + disposition | **yes** |
| 05:04:23.001Z (+73) | participation + base boundaries + disposition | **yes** |
| Leg A | none — all deduped | n/a (0 writes) |
| Leg B | participation only | n/a (1 family) |

Legs A and B confirm the complementary property — that non-writing families are
**not** dragged into a write — which is what makes the shared-`_at` result
meaningful rather than incidental.

---

## 2.5.10+72 — facts-publish disposition mirror

| Field | Value |
|---|---|
| **Git SHA (app bytes)** | **`4f76b56`** — `chore(release): bump to 2.5.10+72`. **iOS↔Android join key for both artifacts.** |
| **App-bytes ancestry** | `01ab2b4` (+71 bytes) **+** `680abc6` (disposition mirror, its dedup memo, enum-label distinctness). `a0cde1e` and the other commits in between are docs/tools-only. |
| **Version name** | `2.5.10` |
| **Android versionCode** | **72** — merged manifest (`android:versionCode="72"`, `android:versionName="2.5.10"`) |
| **Android artifact** | `app-release.aab` · **68,296,487 bytes** · `jarsigner -verify` → **jar verified** · built 2026-08-11 from an isolated worktree at `4f76b56`, `git status` empty before **and** after |
| **iOS** | **Build 291**, from `998307b` — verified byte-identical to `4f76b56` across `lib/assets/pubspec/android/ios`, contains the mirror commit `680abc6`, stamps `2.5.10+72`. **TestFlight served build 288 first** (an older `2.5.10` artifact); the device had to be updated to 291 before §7.2d could run. **#62 materialised exactly as filed** — the version name is identical across builds, so only the build number distinguishes them. |
| **Uploaded** | **NO** (Android). iOS: `codemagic.yaml` sets `submit_to_testflight: true`, so a green build **auto-submits** — see the VOID note below. TestFlight is a verification path, not production exposure (Conventions). |
| **Supersedes** | **+71**, wholesale. |
| **SUPERSEDED BY +73** | `1d95104`. +72 was correct and it did its job — see the §7.2d result below. |

**Contents since +71**

- **Disposition mirror** (`680abc6`) — `participation_publish_disposition` (+ `_at`)
  written on **every** facts-publish attempt including `offered`, so an absent
  field means "the healer never attempted here" and can never mean "attempted
  and skipped". `ControllerHealReport.factsPublish` is in-process only and
  `debugPrint` is nulled under `kReleaseMode`, so before this a skip left **zero
  external evidence** — the blindness that made §7.2d undiagnosable.
  One formatter (`participationDispositionLabel`) feeds both the log line and
  the field. The mirror carries its own dedup memo so it rides an existing write
  and a fully-deduped connect still costs **zero** mutations.

**Why +71 is superseded rather than burned:** it was a correct build —
worktree-clean, jar verified, 68,296,168 bytes — simply sealed before the mirror
existed, and never uploaded, so nothing depends on it.

**Verification:** suite run **from `4f76b56` inside the build worktree** —
**2160 passed · 3 skipped · 1 failed** (`base_ladder_repair_live_test` —
pre-existing, reproduced at baseline). `flutter analyze lib/ test/` no errors.

### §7.2d ON +72 (build 291) — RED, and legibly so

First run with the mirror. Verbatim from the controller document:

```
participation_publish_disposition
    SKIPPED(bus list resolved empty — shape unknown)
    at: 2026-08-12T04:19:08.171Z
```

| step | result |
|---|---|
| participation published | **RED** — `_source` still `neighborhood_sync`, no `publish_count` |
| base boundaries | **GREEN** — 4 rows → 3 after the lease expired, exact match to `timers.ins`, `publish_count` 2 → 3 |
| `gc.col` | **GREEN** — 2.8 |
| disposition mirrored | **GREEN** — first mirrored outcome |
| **step 6 on hardware** | **GREEN** — `base_boundaries_at` and the disposition `_at` are the SAME instant, `04:19:08.171Z`. Both families rode one `set(merge:true)`. First hardware confirmation of the one-write guarantee. |

**The mirror paid for itself immediately.** The same run would previously have
produced a base-boundary update and total silence on participation; instead it
named the cause in one line, and the root cause (#63) was diagnosable without a
second bench cycle. Fixed in **+73**.

Also confirmed live: the solar sentinel moved from readback index 3 → 2 when the
lease row expired and compaction closed the gap — the content-based (`hour ==
255`) classification held through a real index shift that would have
misclassified it under the original index-based rule.

### ⚠️ VOID — two Codemagic builds that must not be trusted

`680abc6` and `a0cde1e` carry the **+72 mirror code** but predate this bump, so
they still stamp `kStaffAuthTelemetryAppVersion = '2.5.10+71'`.

**Why they are void — stated accurately.** The "versionCode 71 on +72 bytes"
framing is Android-only and does **not** apply to these: `codemagic.yaml`
overwrites the iOS build number with `PROJECT_BUILD_NUMBER`, so no iOS build was
ever going to be stamped 71 or 72. The two real defects are:

1. **No ledger row can identify them.** They match neither the +71 row
   (different `lib`) nor this +72 row (different SHA). Given a crash report from
   one, the shipped commit is unrecoverable — the exact failure this file exists
   to prevent.
2. **Telemetry misattributes.** They report as `2.5.10+71`, so S-5
   dealer-adoption would credit their events to +71.

**They auto-submit.** With `submit_to_testflight: true`, a green build from
either is pushed to TestFlight without further action. Cancel them if running;
if either already went green, expire/remove the TestFlight build and do not
promote it. Superseded by the `4f76b56` build in every respect.

### Codemagic triage — tonight's SHAs

| SHA | classification |
|---|---|
| `a712180` `2a15b83` `aa8298b` `42746bd` `6d86668` `d8da74a` | **+71 app bytes.** A green build from any of these is the +71 iOS artifact: verified, NOT uploaded, superseded by +72 |
| `680abc6` `a0cde1e` | **VOID** — +72 code, +71 telemetry stamp, no ledger identity |
| **`4f76b56`** and later | **+72** — the TestFlight candidate for §7.2d |

---

## 2.5.10+71 — healer participation ordering fix

| Field | Value |
|---|---|
| **Git SHA (app bytes)** | **`01ab2b4`** — the `--no-ff` merge of `release/2.5.10+71`. **iOS↔Android join key.** |
| **SHA range for this release** | `9e8607c..01ab2b4` defines the app bytes; later commits for this release are docs-only. Verify with the tree comparison in Conventions — **not** a path grep. |
| **Version name** | `2.5.10` |
| **Android versionCode** | **71** — merged manifest (`android:versionCode="71"`, `android:versionName="2.5.10"`) |
| **Android artifact** | `app-release.aab` · 68,296,168 bytes · built 2026-08-11 19:11 · `jarsigner -verify` → **jar verified** |
| **Built from** | **An isolated `git worktree` checked out at `01ab2b4`**, not the main working tree — see the +70 row. Worktree `git status` was empty before and after the build, so no in-flight edit could reach the artifact. |
| **iOS** | **TRIGGERED 2026-08-11** by the push that landed this row; Codemagic builds the **tip**, which was `42746bd` at that moment. Build number and exact SHA **`PENDING`** — fill both from Codemagic when it completes, not while queued. Whatever tip it took, it is the same build: every commit after `01ab2b4` in this release is docs- or test-only, and `lib`, `assets`, `pubspec.yaml`, `pubspec.lock`, `android`, `ios` are identical trees. **So the IPA and the +71 AAB are the same app bytes.** |
| **iOS build number ≠ 71, by design** | `codemagic.yaml` takes only the version *name* (`2.5.10`) from pubspec and overwrites the build number with its own `PROJECT_BUILD_NUMBER`. The git SHA is the join key; a build-number mismatch here is expected and is not a defect. |
| **Sibling artifact** | Android **`2.5.10+71`** — `app-release.aab`, **68,296,168 bytes**, `jarsigner -verify` → *jar verified*, built 2026-08-11 19:11 from an isolated worktree at `01ab2b4`. **Built, NOT uploaded.** |
| **Uploaded** | NO — neither platform |
| **SUPERSEDED BY +72** | `4f76b56`. +71 was correct and complete; it was sealed before the disposition mirror existed and nothing was ever distributed from it. Retained as a row for identity, not as a candidate. |

**Contents since +69**

- **Participation ordering fix** (`89ca43e`) — +69 published base boundaries but
  **never** participation. Both participation inputs are asynchronous and
  neither has resolved when the healer fires at t=0:
  `deviceHardwareConfigProvider` is a FutureProvider doing its own `/json/cfg`
  GET (empty bus list ⇒ correct-but-permanent refusal), and
  `currentRooflineConfigProvider` is a **StreamProvider** (no segments ⇒ the
  resolver reads "untraced install" and would publish a **superset**). The
  caller now hands the healer a `Future<ParticipationInput?>`, awaited on the
  fire-and-forget path with a 20s bound. Heals unaffected.
- **The silence, fixed structurally** — a skipped publish left no log line, no
  field and no report entry, which is why a bench run caught this and nothing
  else did. `ParticipationDisposition` enumerates every skip reason,
  `FactsPublishOutcome.describe()` logs one line always, and
  `ControllerHealReport.factsPublish` exposes the outcome as an awaitable.

**Verification:** Dart suite **2148 passed · 3 skipped · 1 failed**
(`test/hardware/base_ladder_repair_live_test.dart` — pre-existing, reproduced at
baseline), run **inside the clean worktree**. `flutter analyze lib/ test/` no
errors. Step 6 (both families in one `set(merge:true)`) is now pinned by counting
document mutations via a snapshot listener.

**Pre-flight for the iOS counterpart (2026-08-11):** production Firebase
(`icrt6menwsv2d8all8oijs021b06s5`); `kSimulationMode = false`;
`kStaffTokenSafetyMargin = 50 min`; `debugPrint` nulled under `kReleaseMode` in
`main.dart:129`; no `192.168.1.150` on an executable path (four hits in `lib/`,
all doc comments); no strip-before-release markers; **`PrivacyInfo.xcprivacy`
traced into the Runner target's `PBXResourcesBuildPhase` (`97C146EC…`)** — not
merely a group member, so it actually ships.

**Added after the AAB, test-only** (`aa8298b`): a regression guard pinning the
`currentRooflineConfigProvider` **await**. Mutation-verified — swapping the await
for `.valueOrNull` reproduces `ParticipationInput([0, 1] of [0, 1])` where `[0]`
is correct, i.e. the untraced-install superset. Suite with it: **2153 passed · 3
skipped · 1 pre-existing**.

**Participation re-verification on hardware is OWED** — `audit/HEALER_PUBLISH.md`
§7.2d. +69 proved base boundaries; participation has never once published from
the healer on a real device.

**NOT deployed:** Cloud Functions, `firestore.rules`, and
`config/gameday_planner.write_jobs` NOT flipped.

---

## 2.5.10+70 — BURNED, NEVER SHIPPED. DO NOT UPLOAD.

| Field | Value |
|---|---|
| **Status** | **Artifact built, then DELETED. versionCode 70 is consumed and must never be reused.** |
| **Why** | The `.aab` was built from the main working tree at 17:37 while a **parallel session** saved uncommitted work-in-progress into that same tree at 17:20–17:21 (`lib/app_router.dart`, `lib/features/auth/staff_pin_screen.dart`, `lib/features/auth/link_account_screen.dart`, `lib/features/site/settings_page.dart`). The Dart compile picked them up. The artifact therefore contained another session's unreviewed, untested, uncommitted code. |
| **Disposition** | Deleted from `build/app/outputs/bundle/release/`. No commit was ever made at +70; the version bump went straight to +71. The other session's files were left untouched and uncommitted. |

**The lesson, promoted to Conventions:** this repo is worked by parallel sessions,
so **a release build must never be cut from the shared working tree.** +71 was
built in an isolated `git worktree` at the exact merge SHA, whose `git status`
was empty before and after.

---

## 2.5.10+69 — healer publishes device-only facts on connect

| Field | Value |
|---|---|
| **Git SHA (app bytes)** | **`e4bd463`** — the `--no-ff` merge of `release/2.5.10+69`. **iOS↔Android join key.** The last commit in this release that changes what the app does. |
| **SHA range for this release** | **`ec9db58..e4bd463` defines the app bytes; every commit after it on `main` for this release is docs-only.** Verified, not assumed: `lib/`, `assets/`, `pubspec.yaml`, `pubspec.lock`, `android/`, `ios/` are byte-identical trees across the range. Recorded as a range so the SHA is not chased with corrections. |
| **Which SHA to build iOS from** | **The tip of `main`, whatever it is** — Codemagic auto-builds the tip on push, and *this row is itself inside the range it describes*, so naming one SHA is self-defeating: every ledger correction moves the tip. Any tip that leaves the app-byte trees untouched is the same build. Check before triggering (see below) — **empty output means safe**. |
| **Version name** | `2.5.10` |
| **Android versionCode** | **69** — verified from the merged manifest (`android:versionCode="69"`, `android:versionName="2.5.10"`), not pubspec |
| **Android artifact** | `build/app/outputs/bundle/release/app-release.aab` · 68,295,738 bytes · built 2026-08-11 16:25 |
| **Built from** | The **working tree**, before the commits below existed. Verified content-identical to `e4bd463`: no `lib/` file changed after the build — the only post-build edits were to `audit/HEALER_PUBLISH.md`, which is not compiled. |
| **iOS** | **NOT YET TRIGGERED.** Build number is `PENDING` — fill it when Codemagic finishes, not when it is queued. Codemagic takes only the version *name* (`2.5.10`) from pubspec and overwrites the build number with its own `PROJECT_BUILD_NUMBER`, so the iOS build number will NOT be 69 and is not expected to be. Expect the iOS SHA to be a docs-only descendant of `e4bd463` (see the row above) — record the actual SHA here when it completes. |
| **Uploaded** | NO |

**Contents since +68**

- **Healer publish** (`f041463`) — `participating_channels` and `base_boundaries`
  now publish from the on-connect defaults healer, one `set(merge:true)`, zero
  writes when both families dedup. Closes the gap where publishing required an
  autopilot evaluation or a hand-run neighborhood sync, which left five accounts
  at `never_resolved` through a 24-hour shadow. `deviceChannelIds` and the
  resolved set are **parameters**, not a `ref` — the healer stays
  dependency-light on a path that runs for every controller on every connect.
- **Predicate/range consolidation** (`b9c9ec9`) — `carriesAnyEnabledEntry`, the
  `timers.ins` extractor, and the preset-id ranges each had a second
  implementation. No behaviour change; verified standalone (clean analyze, 465
  schedule tests) before the feature was stacked on it.

> ⚠️ **BEHAVIOUR CHANGE.** A participation resolution computed against an
> **empty bus list is no longer published**. `[]` is a *usable* server-side
> verdict meaning "light nothing", and the healer publishes far earlier in a
> session than the old call sites did, so the pre-load window would have
> darkened houses that expected a show.

> ⚠️ **WRITE RATE IS ONCE PER APP SESSION PER CONTROLLER**, not
> zero-when-healthy — the dedup memo is process-scoped and never reads
> Firestore. A relaunch republishing an unchanged value is the designed
> self-heal, pinned by tests in both directions. Do not "fix" it.

**Verification:** device-side bench-verified against `.150` on 2026-08-11,
**read-only** — base boundaries match `timers.ins` exactly, `gc.col` still 2.8
before and after, ladder (presets 1/3/4/5) intact, zero cfg writes. The bench
found and fixed a real defect first: **WLED compacts the `/json/cfg` readback**,
so the slot-8 solar sentinel arrives at index 3 and classifying solar by array
index published it as a clock row at `hour: 255`. Dart suite **2137 passed · 3
skipped · 1 failed** (`test/hardware/base_ladder_repair_live_test.dart` —
pre-existing, proven by re-running with the change stashed). `functions`
`npx jest test/unit` 8 suites / 237 tests. `flutter analyze lib/ test/` no
errors.

**App-side verification OWED** — `audit/HEALER_PUBLISH.md` §7.2b. The bench
tablet was unavailable, so the protocol is written against a phone on home
Wi-Fi: install +69, open the app on-LAN, do **not** run a neighborhood sync, and
read `users/wrQRUUKyXyc0deyuu0ORS6wsovO2/controllers/192_168_1_150` **with a
client credential, not the Admin SDK**.

**NOT deployed with this build:** Cloud Functions, `firestore.rules` (no rules
change is needed — the controllers subcollection is already owner-writable), and
**`config/gameday_planner.write_jobs` NOT flipped**. Nothing server-side reads
`base_boundaries` yet; this build publishes inputs only, with no arbitration.

---

## 2.5.10+68 — base-layer gate for Game Day + P1-8 closed

| Field | Value |
|---|---|
| **Git SHA (build from this)** | **`585b574`** — the `--no-ff` merge of `release/2.5.10+68`, and the state `main` built from. **iOS↔Android join key.** |
| **SHA range for this release** | `08ae0b6..585b574`. Any docs-only commit AFTER this (e.g. this ledger row) does not change app bytes and remains valid for +68 — recorded as a range so the SHA is not chased with corrections. |
| **Version name** | `2.5.10` |
| **Android versionCode** | **68** — verified from the merged manifest (`android:versionCode="68"`), not pubspec |
| **Android artifact** | `build/app/outputs/bundle/release/app-release.aab` · 68,264,238 bytes · built 2026-08-10 14:12 |
| **iOS** | **BUILDING from `e3eeb3a`** (triggered 2026-08-10). Differs from the Android tree `585b574` by `docs/BUILD_LEDGER.md` ONLY — verified docs-only, so **app bytes are identical** and the two platforms are the same build despite different SHAs. |
| **Uploaded** | NO |

**Contents since +67**

- **Base-layer gate** (`e2edd64`) — six Game-Day-enabled accounts have no everyday schedule (Tim Kelly, Chris Paschall, Jim Dyer, Darrin Nicholas, **Taps On Main — commercial**, Demo Home). A failed end signal leaves the design running with no next boundary to return the house. Prompts on enable, never refuses, never auto-creates, **fails OPEN**. Enum is `absentInFirestore` not `absent` (census counts Firestore intent, not device reality) and **a test pins that name**. Happy path does not consume the session slot.
- **P1-8 closed** (`cf6d0a2`) — stale `Sunset` assertion corrected; the test was wrong, the code was right (`b6ca2f1` removed that default because it fabricated `hour:25` timers that never fire).
- Carried from the +67→+68 window: **B3 newest-wins** (`f7bd784`) and **A3 dated-entry overwrite guard** (`94fca3a`), merged as `b3214a1`; **CHANNEL_GROUPING_SCOPE §0** (`08ae0b6`).

**Verification:** `flutter analyze lib/` whole-tree — **0 errors, 0 warnings** (373 pre-existing info). Dart suite **2036 passed / 3 skipped / 0 FAILED — fully green for the first time in weeks**. `functions` `npm run build` exit 0 (explicit check). Functions suite 8/8, 237 tests.

**NOT deployed with this build:** Cloud Functions, `firestore.rules` (`config/base_ladder_repair` committed but undeployed — the switch fails open), and **`config/gameday_planner.write_jobs` NOT flipped**.

> ⚠️ **`write_jobs` stays gated until this build REACHES DEVICES.** The gate existing in code is not the same as customers having it. Until then the six accounts are unwarned.

---
## 2.5.10+67 — base ladder root fix + _presetForAction routing

| Field | Value |
|---|---|
| **Git SHA (build from this)** | **`037a83c`** — current `main`. This is what a build off `main` produces today, and the **iOS↔Android join key**. |
| **Android .aab cut at** | `bea0d68` (the `--no-ff` merge of `release/2.5.10+67`; build commit `c400d62`). `037a83c` adds only this ledger entry — **docs-only, app bytes identical**, so the artifact is valid for `037a83c`. Pushed to origin 2026-08-09. |
| **Version name** | `2.5.10` |
| **Android versionCode** | **67** — verified from the merged manifest (`android:versionCode="67"`), not pubspec |
| **Android artifact** | `build/app/outputs/bundle/release/app-release.aab` · 68,241,882 bytes · built 2026-08-09 16:54 |
| **iOS** | **PENDING** — Codemagic not triggered. It will build `037a83c` off `main`; record that SHA, not the merge commit |
| **Uploaded** | NO |

**Contents since +66**

- **Base ladder root fix** (`4e1a3a0`) — ON presets captured ambient segment state and fired dark. Nothing asserted `seg.on` on save, so any `psave` taken while a channel was off baked it in permanently; 4 of 5 ON presets on the bench were damaged at 4 different moments. `buildNglOnPresetState` writes `seg` explicitly at all four `psaveIfChanged` sites AND `isNglOnPresetSatisfied` asserts segment state — either alone is inert. **The healer had the identical defect** and would have re-damaged every repair on the next connect. Kill switch `config/base_ladder_repair` **fails OPEN**, deliberately opposite to `solar_scheduling`.
- **`_presetForAction` routing** (`6aa6785`) — `contains('off')` was a substring test running first, so `"Pattern: 1 On 4 Off - Solid"` resolved to the OFF preset; that label is on two accounts today. Now returns `int?` with anchored matching; unrecognised labels refuse rather than defaulting to macro 1.
- Team consolidation (`7dd018b`), S3b participation denormalization (`e6b0b67`).
- **functions/** (`0cd5bec`) — S3 dispatcher (deployed earlier), S5 Game Day planner + ESPN end signal and S4 `endsAt` companion **log-only and UNDEPLOYED**, S6 health source.
- Debt log (`34c681e`) — P1-52 `pdel` corrupts `presets.json`; P1-53 chunked-POST gotcha.

**Fleet exposure for the ladder defect is ZERO, structurally** — no scheduled boundary routes to the ladder because every schedule in the fleet carries a `wledPayload` and gets its own 10–25 pattern slot. That is a coincidence, not a guard: one payload-less schedule makes it non-zero.

**NOT deployed with this build:** Cloud Functions, and `firestore.rules` (the `config/base_ladder_repair` rule is committed but undeployed — the switch fails open, so a missing rule costs the ability to PULL it, not the fix).

**Verification:** `flutter analyze lib/` whole-tree — 0 errors, 0 warnings, 368 pre-existing info. Dart suite 2010 passed / 3 skipped / 1 pre-existing failure (`cloud_ai_processor_normalize`, proven unrelated by stashing to HEAD). `functions/` `npm run build` exit 0 (explicit check, not piped). Functions suite 8/8, 237 tests. Hardware test on `.150` passed.

---
## 2.5.10+66 — gamma cfg-write chokepoint + S6 controller-health functions

| Field | Value |
|---|---|
| **Git SHA** | `d4f124f818b5a5a215e81f741522a65edfd78481` (`d4f124f`) — the build commit (version bump) |
| **Merged to main** | two `--no-ff` merges ahead of it: `6ca15e4` (gamma, from `fix/gamma-cfg-chokepoint` @ `ef91660`) and `ec2925e` (S6, from `feat/s6-controller-health` @ `985c23a`). **Pushed to origin 2026-08-07** |
| **Version name** | `2.5.10` |
| **Android versionCode** | **66** — verified from the merged manifest (`android:versionCode="66"`), not pubspec |
| **Android artifact** | `build/app/outputs/bundle/release/app-release.aab` · 68,231,469 bytes · built 2026-08-07 11:22 |
| **Android build flags** | `--release --obfuscate --split-debug-info=build/debug-info/android` |
| **Android signing** | `jar verified` — CN=Tyler Honeycutt, OU=Nex-Gen LED LLC (correct upload key), SHA256withRSA 2048-bit |
| **Android symbols** | `build/debug-info/android/app.android-{arm,arm64,x64}.symbols` — archive these, never commit |
| **Android track** | **NOT UPLOADED** — Tyler uploads |
| **iOS Codemagic build number** | **PENDING** — not triggered by this session |

> ### WHAT SHIPPED: THE GAMMA FIX. This is the first app-code change since +62.
>
> **Colour gamma was being wiped fleetwide, durably, by the app itself.** Root cause is a WLED
> 0.15.1 firmware deserializer defect: any `POST /json/cfg` omitting `light.gc` resets
> `gammaCorrectCol`/`gammaCorrectBri` to false and `serializeConfig()` persists it to `cfg.json`
> on LittleFS — it survives reboot. `gc.val` is preserved by a separate code path; that
> `col`-resets-while-`val`-survives asymmetry is the fingerprint.
>
> All eight of Lumina's cfg writers omitted `light.gc`, so every schedule sync, calendar-lease
> sweep, healer heal and installer hardware push disabled gamma on its way past — a no-op
> re-sync with byte-identical timers did it too. Every controller in the fleet is affected;
> the visible harm is washed/amber rendering on every colour until repair.
>
> - **Fix 1** — `normalizeWledCfgPayload` asserts `light.gc` at the **write boundary**, on all
>   three cfg transports (`WledService._postConfig`, `wled_config_pusher._postConfig`,
>   `CloudRelayRepository.applyConfig`). Same shape as `normalizeWledPayload`/`frz` for state.
> - **Fix 2** — the defaults healer's step (e) AudioReactive write wiped the gamma step (d) had
>   just set, while reporting `gammaHealed: true`. Gamma is now step (f), last cfg write, before
>   the reboot; `gammaHealed` now means VERIFIED (it was set on readback mismatches, and hard
>   failures were swallowed silently).
> - **Fix 3** — deleted the dead `{'loc':…}` write in edit_profile (F-8). `loc` is not a WLED
>   cfg key; its only effect was triggering the deserializer.
>
> **Bench-verified 9/9 on rig `.150`** via `scripts/_verify_gamma_chokepoint.dart`, which drives
> the real `WledService` and reads `/cfg.json` — the LittleFS **file**, not the live serialise.
> Its test 1 is a control asserting the raw defect still reproduces, so the suite cannot pass
> vacuously on patched firmware. Timers, NTP and coords all still land.
> Diagnosis `audit/GAMMA_BUG.md`, fix `audit/GAMMA_FIX.md`.
>
> **Also on main, NOT in the app binary:** S6 controller-health telemetry (`functions/` only —
> daily read-only getInfo probe, collect, fleet alerts, push digest). **NOT DEPLOYED**;
> `FLEET_HEALTH_DIGEST_TO` must be set first. See `audit/CONTROLLER_HEALTH.md` §7.
>
> **Not deployed this build:** `functions/` (S6 + the C5 caps still pending from +65).
> **`firestore.rules` UNTOUCHED** — no rules change is pending; last touched by `bb12cb6`.
>
> `kStaffAuthTelemetryAppVersion` bumped to `2.5.10+66` in the same commit so S-5
> dealer-adoption telemetry records the right build.

> ### Pre-release sweep (the one that caught #84)
>
> `TEMPORARY` / strip-before-release / test-only sweep over `lib/`: **clean** — every hit is
> "contemporary", "temporary password", or an `@visibleForTesting` seam. `kSimulationMode`
> `false`. `kStaffTokenSafetyMargin` at its real value (`Duration(minutes: 50)`, documented
> against the 60-minute custom-token TTL). `debugPrint` nulled in release
> (`main.dart:129`). Firebase `icrt6menwsv2d8all8oijs021b06s5` consistent across
> `firebase_options.dart`, `.firebaserc` and `google-services.json`; package
> `com.nexgenled.lumina`. **No `192.168.1.150` in any executable path** — all rig references in
> `lib/` are doc comments, and the rig harness lives in `scripts/` (not compiled into the app).
> `PrivacyInfo.xcprivacy` confirmed still in the Runner target's Resources build phase
> (`97C146EC…`, `project.pbxproj:273`) after pbxproj churn.

> ### ⚠ +65 AND EARLIER ARE SUPERSEDED — DO NOT UPLOAD
>
> A built AAB consumes its versionCode whether or not it is uploaded.
> **Next Android build ≥ +67.** Superseded and unuploaded: +65, +64, +63, +62, +61, +60.

**Test suite at build time:** 1945 passed · 3 skipped · 1 failed
(`cloud_ai_processor_normalize` — pre-existing and stale, unrelated).
`flutter analyze lib/` — 0 errors, 0 warnings. `functions`: 143/143 jest,
`node --check index.js` clean.

---

## 2.5.10+65 — rebuild at versionCode 65 (no app-code change since +64)

| Field | Value |
|---|---|
| **Git SHA** | `361c958` — the build commit (the version bump itself) |
| **Merged to main** | built directly on `main`; no feature branch — the bump is the only change |
| **Version name** | `2.5.10` |
| **Android versionCode** | **65** — verified from the merged manifest (`android:versionCode="65"`), not pubspec |
| **Android artifact** | `build/app/outputs/bundle/release/app-release.aab` · 68,237,538 bytes · built 2026-08-05 16:23 |
| **Android build flags** | `--release --obfuscate --split-debug-info=build/debug-info/android` |
| **Android signing** | `jar verified` — CN=Tyler Honeycutt, OU=Nex-Gen LED LLC (correct upload key) |
| **Android symbols** | `build/debug-info/android/app.android-{arm,arm64,x64}.symbols` — archive these, never commit |
| **Android track** | **NOT UPLOADED** — Tyler uploads |
| **iOS Codemagic build number** | **n/a** — Android-only rebuild; no IPA cut at this version |

> ### WHAT CHANGED SINCE +64: NO APP CODE.
>
> `git diff 68786e9..361c958 -- lib/ android/ ios/` is empty apart from the two version constants.
> Everything on `main` since +64 is server-side or documentation:
>
> - **`firestore.rules` DEPLOYED** (ruleset `93c99c50`) — `config/solar_scheduling` + the
>   `controller_ips` command-safety rule. **This is why +65 behaves differently from +64 in the
>   field despite identical app code:** +64's solar surfaces were shut only because the rules
>   blocked the flag read. Any build from `68786e9` onward un-gates solar now that the rule is live.
> - **`scheduledDataCleanup` DEPLOYED** — first retention run, 3,985 documents.
> - **C5 cleanup-query caps** in `functions/` — committed, **NOT deployed**.
>
> `kStaffAuthTelemetryAppVersion` bumped to `2.5.10+65` in the same commit so S-5 dealer-adoption
> telemetry records the right build.

> ### ⚠ +64 IS SUPERSEDED — DO NOT UPLOAD
>
> A built AAB consumes its versionCode whether or not it is uploaded. The +64 artifact is
> quarantined on disk as `versionCode64-68786e9-DO-NOT-UPLOAD-superseded.aab.bak`.
> **Next Android build ≥ +69.** +68 BUILT 2026-08-10, not uploaded. Superseded and unuploaded: +67, +66, +64, +63, +62, +61, +60.

---

## 2.5.10+64 — solar LIVE + comparator wired + privacy manifest + #84 strip

| Field | Value |
|---|---|
| **Git SHA** | `68786e9e745b28ce45bb637cc76e267d6d07b736` (`68786e9`) — the build commit |
| **Merged to main** | `dad7329382e1d379cef5ebeeb1213f45b85d031f` (`dad7329`, `--no-ff`), **pushed to origin 2026-08-05** |
| **Branch at build time** | `feat/solar-live-comparator-privacy` (off `main` @ `7e04b00`) |
| **Version name** | `2.5.10` |
| **Android versionCode** | **64** — verified from the merged manifest (`build/app/intermediates/merged_manifest/release/processReleaseMainManifest/AndroidManifest.xml`), not pubspec |
| **Android artifact** | `build/app/outputs/bundle/release/app-release.aab` · 68,237,290 bytes · built 2026-08-05 13:04 |
| **Android build flags** | `--release --obfuscate --split-debug-info=build/debug-info/android` |
| **Android symbols** | `build/debug-info/android/app.android-{arm,arm64,x64}.symbols` — archive these, never commit |
| **Android track** | **NOT UPLOADED** — Tyler uploads |
| **iOS Codemagic build number** | **277** — uploaded to App Store Connect 2026-08-05 |
| **iOS workflow** | `ios-workflow` ("iOS Release"), **started manually** — `codemagic.yaml` still has no `triggering:` block (re-verified this build) |
| **iOS branch built** | `main` @ `dad7329` |
| **iOS distribution** | TestFlight **internal only** (no `beta_groups:` in `codemagic.yaml`) |

> ### 🔑 JOIN KEY — all three identities of this build
>
> | Identity | Value |
> |---|---|
> | **Git build commit** | **`68786e9`** (`68786e9e745b28ce45bb637cc76e267d6d07b736`) |
> | **Git merge commit** | **`dad7329`** (`dad7329382e1d379cef5ebeeb1213f45b85d031f`) |
> | **Android versionCode** | **64** |
> | **iOS build number** | **277** |
>
> A tester who reports "build 277" is reporting on `68786e9` / `dad7329`, which is the same code as
> Android `versionCode 64`. The numbers differ only because `codemagic.yaml` overwrites pubspec's
> build number with its own `PROJECT_BUILD_NUMBER` counter.

**Contents.** *Solar:* `config/solar_scheduling.enabled = true` went LIVE 2026-08-05
(readback-confirmed) — it had **never existed** since solar was declared live 2026-07-28, so four
accounts had solar silently refused for eight days. Bench gate passed properly this time: a slot-9
row **FIRED at 11:27:09 against a computed sunset of 11:27**. `solarTimersLanded` +
`CfgPushOutcome.solarMismatch` wired into `pushCfgWithVerify` the same day — before it, solar rows
verified clean whether or not they landed. *Privacy:* #84 instrumentation stripped (it wrote
PII-bearing diagnostics to Firestore in release builds), `_safePreview` → `_safeShape`,
`debug_errors` retention at 30d, and `ios/Runner/PrivacyInfo.xcprivacy` declaring **12** data types
and wired into the Runner target's **Resources build phase**.

**Three findings from this build worth keeping:**
- `GET /settings/s.js?p=5` exposes the controller's **computed** sunrise/sunset — `/json/info` and
  `/json/state` have no solar field. Verifies the computation without firing.
- Coordinate writes do **not** recompute; a **reboot** does. Longitude-only is exactly 4 min/degree.
- WLED 0.15.1 stores the solar offset **SIGNED** (`-30` reads back `-30`, not `226`) — measured.

**Test suite at build time:** 1934 passed · 3 skipped · 1 failed (`cloud_ai_processor_normalize` —
pre-existing stale P1-8). **`flutter analyze lib/` WHOLE: 0 errors, 0 warnings** (368 pre-existing
info). Whole-lib was used deliberately: the `CfgPushOutcome` addition broke an exhaustive switch in
`sunrise_off_service.dart` that a file-scoped analyze had missed.

> ### ⚠ HARDWARE DEBT — now owed on +60, +61, +62, +63 AND +64
>
> - **Token refresh 4.2** — undischarged since +60.
> - **Commissioning a-d (P0-5/P0-6/P0-7)** — blocked by rig pairing state; carries to the next
>   genuine install.
> - **P1-50 step 6** — undo/erase confirmed in the RUNNING editor on a handset. Only the wire
>   equivalent is proven.
> - **`PrivacyInfo.xcprivacy` in the built IPA — still unconfirmed.** See the note below; the
>   successful upload does NOT establish it. Low effort to close, low risk if it slipped.

> ### ⚠ WHAT THE SUCCESSFUL UPLOAD DOES AND DOES NOT PROVE
>
> Build 277 uploaded to App Store Connect cleanly. It is tempting to read that as confirmation that
> `PrivacyInfo.xcprivacy` shipped in the IPA. **It does not**, and this project's own history is the
> counter-example: the file was created **today**, in `68786e9` — yet **2.5.6 went live and 2.5.7+43
> uploaded successfully with no app-level privacy manifest at all.** If a missing manifest failed
> upload validation, those uploads could not have happened.
>
> More precisely, upload validation checks **required-reason API declarations**
> (`NSPrivacyAccessedAPITypes`, e.g. ITMS-91053) — and those can be satisfied entirely by the
> bundled plugins' own manifests (`shared_preferences_foundation` ships one). The part this build
> actually adds — **`NSPrivacyCollectedDataTypes`, the 12 first-party data types** — is **not
> validated at upload at all**. It feeds the privacy report, while the App Privacy "nutrition label"
> comes from the ASC questionnaire, filled in by hand.
>
> **To actually close this**, do one of:
> 1. In App Store Connect, generate the **privacy report** for build 277 and confirm the 12
>    first-party data types appear; or
> 2. Download the Codemagic IPA artifact, unzip, and confirm
>    `Payload/Runner.app/PrivacyInfo.xcprivacy` exists.
>
> Either takes a couple of minutes and turns a structural argument into an observation.
>
> ### ⚠ Same join-key caveat — the iOS build number will NOT be 64
>
> `codemagic.yaml` overwrites pubspec's build number with
> `BUILD_NUM=${PROJECT_BUILD_NUMBER:-$(date +%s)}`. **Match on `68786e9` / `dad7329`.**

---

## 2.5.10+63 — frozen-segment fix (seg.frz cleared on every segment write)

| Field | Value |
|---|---|
| **Git SHA** | `a3468058d3eab379095786d48084cd09607b2f20` (`a346805`) — the build commit |
| **Merged to main** | `d0c4753aa0c49dbaf7708dea8ab513b55b577f31` (`d0c4753`, `--no-ff`), **pushed to origin 2026-08-05** |
| **Branch at build time** | `fix/frozen-segment-clear` (off `main` @ `8326c47`) |
| **Version name** | `2.5.10` |
| **Android versionCode** | **63** — verified from the merged manifest (`build/app/intermediates/merged_manifest/release/processReleaseMainManifest/AndroidManifest.xml`), not pubspec |
| **Android artifact** | `build/app/outputs/bundle/release/app-release.aab` · 68,239,711 bytes · built 2026-08-05 09:55 |
| **Android build flags** | `--release --obfuscate --split-debug-info=build/debug-info/android` |
| **Android symbols** | `build/debug-info/android/app.android-{arm,arm64,x64}.symbols` (2026-08-05 09:55) — archive these, never commit |
| **Android track** | **NOT UPLOADED** — Tyler uploads |
| **iOS Codemagic build number** | `PENDING` — fill when the build completes |
| **iOS workflow** | `ios-workflow` ("iOS Release"), **started manually** — `codemagic.yaml` still has no `triggering:` block (re-verified this build) |
| **iOS branch to build** | **`main` tip.** Commits after the merge `d0c4753` are docs-only, so `lib/ android/ ios/ pubspec.yaml codemagic.yaml test/` are byte-identical to the build commit. Stable identifiers are **`a346805`** (build) and **`d0c4753`** (merge) |
| **iOS distribution** | TestFlight **internal only** (no `beta_groups:` in `codemagic.yaml`) |

**Contents:** `normalizeWledPayload` clears `seg.frz` on any seg entry without an `i` key — one
chokepoint covering both transports and ~66 `applyJson` call sites. New pure
`ensurePsaveClearsFreeze` synthesizes `{id, frz:false}` for seg-LESS psaves, so the
schedule-fired ON-presets (1/3/4/5) cannot be poisoned. Participation lookup wrapped `try/catch`
with a segment-0 fallback (`savePreset` had no I/O of its own before this).

**Why:** a per-pixel write sets `seg.frz = true` on WLED 0.15.1; a frozen segment does not run its
effect, so every segment-level colour/effect write was stored, answered 200, read back correctly —
and never reached the LEDs. Found by **wire replay** after three source-reading passes each produced
a wrong hypothesis; every Dart layer was correct and the defect was one WLED field never sent.
The `psave` half is the durable one: a preset saved while frozen re-freezes on every load and cannot
render its own colours, and schedule sync always-psaves from live state.

**Fleet exposure at time of fix: ZERO** — no account holds a single `pixelMap` document (all 24 user
docs scanned).

**Test suite at build time:** 1893 passed · 3 skipped · 1 failed (`cloud_ai_processor_normalize` —
pre-existing stale P1-8 assertion). 1878 baseline + 15 new = 1893, so no test was lost. Analyze on
all changed files: **0 errors, 0 warnings** (28 pre-existing info).

**Hardware verification: 5 of 6 on 192.168.1.150.** Freeze → fixed segment write clears and renders
→ per-pixel still paints (ordering `base(frz:false) → per-pixel` verified, not assumed) → psave
while frozen stores `[False, False]` (pre-fix `[True, False]`) → loading it does not re-freeze.
Rig restored byte-equal.

> ### ⚠ HARDWARE DEBT CARRIED FORWARD — now owed on +60, +61, +62 AND +63
>
> - **Token refresh 4.2** — undischarged since +60.
> - **Commissioning a-d (P0-5 / P0-6 / P0-7)** — **blocked by rig pairing state**, not by time.
>   `bridge_discovery_service.dart:90` filters `status == 'unpaired'`, so the already-paired bench
>   rig never appears and the wizard cannot reach the roofline step. No supported app-side unpair
>   exists (`/api/reset` over LAN or a re-flash). Carries to the next genuine install.
> - **NEW: P1-50 step 6** — undo/erase confirmed in the RUNNING editor on a handset. Only the wire
>   equivalent is proven. **P1-50 stays OPEN until this is done.**
>
> ### ⚠ Same join-key caveat — the iOS build number will NOT be 63
>
> `codemagic.yaml` overwrites pubspec's build number with
> `BUILD_NUM=${PROJECT_BUILD_NUMBER:-$(date +%s)}`. Only the version *name* survives from the repo.
> **Match on `a346805` / `d0c4753`.**

> ### ⛔ THIS AAB IS SUPERSEDED — DO NOT UPLOAD
>
> The +63 artifact above was built **before** the #84 instrumentation was stripped, so it still
> contains `captureBug84`, which performs a **Firestore write to `users/{uid}/debug_errors`
> carrying `errorMessage` and `stackTrace` in release builds**. That is a data-collection path that
> must not go to review undeclared.
>
> The strip landed after this build (see the commit following `d0c4753`). **`main` no longer matches
> this AAB.** A fresh build is required before any upload, and it must take **versionCode ≥ 64** —
> 63 is consumed by the artifact on disk.
>
> The Git SHA / versionCode rows above remain accurate for *this artifact*; they are kept so a
> crash report against it can still be resolved.

---

## 2.5.10+62 — P0-9a tri-state lease-ledger gate

| Field | Value |
|---|---|
| **Git SHA** | `306f3d233097a181c5866e69979ef4410dc6a15b` (`306f3d2`) — the build commit |
| **Merged to main** | `43e85c8457e3ebb8173f769ae986bc617cb8170c` (`43e85c8`, `--no-ff`), **pushed to origin 2026-08-03** |
| **Branch at build time** | `fix/p0-9a-lease-tristate-gate` (off `main` @ `c0ebe36`) |
| **Version name** | `2.5.10` |
| **Android versionCode** | **62** — verified from the merged manifest (`build/app/intermediates/merged_manifest/release/processReleaseMainManifest/AndroidManifest.xml`), not pubspec |
| **Android artifact** | `build/app/outputs/bundle/release/app-release.aab` · 68,239,152 bytes · built 2026-08-03 13:33 |
| **Android build flags** | `--release --obfuscate --split-debug-info=build/debug-info/android` |
| **Android symbols** | `build/debug-info/android/app.android-{arm,arm64,x64}.symbols` (2026-08-03 13:33) — archive these, never commit |
| **Android track** | **NOT UPLOADED** — Tyler uploads |
| **iOS Codemagic build number** | `PENDING` — fill when the build completes |
| **iOS workflow** | `ios-workflow` ("iOS Release"), **started manually** — `codemagic.yaml` still has no `triggering:` block (re-verified this build) |
| **iOS branch to build** | **`main` tip** — just pick the branch; Codemagic defaults to its tip. Every commit after the merge `43e85c8` is **docs-only** (`docs/`, `audit/`), so `lib/ android/ ios/ pubspec.yaml codemagic.yaml test/` are byte-identical to the build commit and the IPA is the same from any of them. Deliberately NOT pinned to a SHA here — naming a tip in a file that lives on the tip just chases itself. The stable identifiers are **Git SHA `306f3d2`** (build commit) and **`43e85c8`** (merge); record the actual built SHA below when Codemagic reports it |
| **iOS distribution** | TestFlight **internal only** (no `beta_groups:` in `codemagic.yaml`) |

**Contents:** P0-9 part (a) only — the tri-state lease-ledger gate.
`activeLeaseTimers()` returns a sealed `LeaseLedgerLoading | LeaseLedgerEmpty | LeaseLedgerReady`
instead of a bare list, so "no leases" and "ledger not loaded yet" stop sharing one representation.
`_initialized` is consulted in production for the first time (it existed, was set correctly, and was
read only by a `@visibleForTesting` getter). `calendarLeaseActiveTimersProvider` reads the flag
*stream* rather than the sync adapter, which collapsed `AsyncLoading → false` and licensed the same
clobber one level up. `syncAll` refuses the cfg write on `Loading`
(`ScheduleSyncResult.deferredLeaseLedger`, neutral UI, bounded 3-attempt backoff retry).

**Verification:** suite 1878 pass / 3 skipped / 1 fail (pre-existing stale
`cloud_ai_processor_normalize`, P1-8). `flutter analyze` on all changed files: 0 errors, 0 new
warnings. **Bench end-to-end on 192.168.1.150** (real `syncAll`, real `WledService`): cold-ledger
sync wiped a live lease and returned `success=true` (case 0), gate leaves the table byte-identical
with no POST (case 1), warm sync arms schedule + lease together (case 2). Rig restored to baseline
and verified. Full report: `audit/LEASE_TRISTATE.md`.

**Ships into, but does NOT change:** solar is still OFF fleetwide —
`config/solar_scheduling` has never existed in either Firebase project, and this build does not
create it. **Still open:** P0-9b (ledger durability — reinstall / second device) and P0-9c
(`_kLeaseStorageKey` not uid-namespaced).

> **Note on numbering.** This was requested as "+61". versionCode **61 was already consumed** by the
> build below — merged (`c5c7baf`), pushed, ledgered, and its AAB preserved on disk as
> `versionCode61-816aa1b-solar-and-clobber-guard.aab.bak`. Re-cutting +61 would have made the pushed
> +61 row describe contents it does not have, so this is **+62**. The solar fix and all-stub clobber
> guard listed in the +62 request shipped in +61; +62 adds only the lease gate on top.

---

## 2.5.10+61 — solar failure made legible + all-stub clobber guard

| Field | Value |
|---|---|
| **Git SHA** | `816aa1b538e947ad8d801bfe1d26f2349ff019db` (`816aa1b`) — the build commit |
| **Merged to main** | `c5c7baf1f280ce07d22eee4114d3dfce1ec5e911` (`c5c7baf`, `--no-ff`), **pushed to origin 2026-08-03** |
| **Branch at build time** | `fix/solar-legible-and-clobber-guard` (off `main` @ `624d347`) |
| **Version name** | `2.5.10` |
| **Android versionCode** | **61** — verified from the merged manifest (`build/app/intermediates/merged_manifest/release/processReleaseMainManifest/AndroidManifest.xml`), not pubspec |
| **Android artifact** | `build/app/outputs/bundle/release/app-release.aab` · 68,237,215 bytes · built 2026-08-03 12:18 |
| **Android build flags** | `--release --obfuscate --split-debug-info=build/debug-info/android` |
| **Android symbols** | `build/debug-info/android/app.android-{arm,arm64,x64}.symbols` (2026-08-03 12:17) — archive these, never commit |
| **Android track** | **NOT UPLOADED** — Tyler uploads |
| **iOS Codemagic build number** | `PENDING` — fill when the build completes |
| **iOS workflow** | `ios-workflow` ("iOS Release"), **started manually** — `codemagic.yaml` still has no `triggering:` block (re-verified this build) |
| **iOS branch built** | `main` @ `c5c7baf` |
| **iOS distribution** | TestFlight **internal only** (no `beta_groups:` in `codemagic.yaml`) |

**Contents:** `presetErrors` text now renders at both display sites (was a bare count, discarding
the composed remedy); abort message rewritten without the `internal:` prefix; five UI surfaces
gated on the solar flag (editor, autopilot baseline, AI prompt schema, commercial events,
neighborhood sync); `_offTrigger` default flipped off solar; `shouldSkipClobberingWrite` +
`countRefusal` at five refusal points; both display sites reordered so warnings survive the
`!success` branch. Audit trail: `audit/SOLAR_FIX.md`, `audit/ALL_STUB_GUARD.md`,
`audit/ALL_STUB_CLOBBER.md`, `audit/ELLIE_SUNSET.md`.

**Test suite at build time:** 1867 passed · 3 skipped (hardware-gated) · 1 failed
(`cloud_ai_processor_normalize` — pre-existing stale P1-8 assertion, pins behavior deliberately
removed by `b6ca2f1`; count matched the expected baseline exactly, so no stash proof was needed).
Analyze on all changed files: **0 errors, 0 warnings** (15 pre-existing info-level lints).

**Known-open at ship:** solar still does not work — this build makes the failure legible and stops
it spreading; `config/solar_scheduling` is deliberately NOT created. The flag flip is gated on a
solar comparator that does not exist (`isRealEnabledTimer` excludes `hour == 255`). **P0-9** open —
lease timers occupy general slots 0-7, protected only by a same-write merge from a device-local
SharedPreferences ledger. `firestore.rules` deliberately untouched (controller_ips mid-soak).

> ### ⚠ Same join-key caveat as +60 — the iOS build number will NOT be 61
>
> `codemagic.yaml` still overwrites pubspec's build number:
> `BUILD_NUM=${PROJECT_BUILD_NUMBER:-$(date +%s)}`, then `sed`s it into pubspec. Only the version
> *name* (`2.5.10`) survives from the repo. **Android `versionCode 61` and the iOS build number
> identify the same code only through `816aa1b` / `c5c7baf`.** Match on the SHA.

---

## 2.5.10+60 — commissioning silent-failure closeout

| Field | Value |
|---|---|
| **Git SHA** | `d92262fbf86cc5aafbd95fd76e5e339d8783b8cf` (`d92262f`) — the build commit |
| **Merged to main** | `4bd2227f339807fb08626a7f5ba6319669498a4a` (`4bd2227`, `--no-ff`), **pushed to origin 2026-07-31** |
| **Branch at build time** | `fix/commissioning-silent-failures` (off `main` @ `c20ed83`) |
| **Version name** | `2.5.10` |
| **Android versionCode** | **60** — verified from the merged manifest (`build/app/intermediates/bundle_manifest/release/processApplicationManifestReleaseForBundle/AndroidManifest.xml`), not pubspec |
| **Android artifact** | `build/app/outputs/bundle/release/app-release.aab` · 68,227,800 bytes · built 2026-07-31 11:29 |
| **Android build flags** | `--release --obfuscate --split-debug-info=build/debug-info/android` |
| **Android symbols** | `build/debug-info/android/app.android-{arm,arm64,x64}.symbols` — archive these, never commit |
| **Android track** | **NOT UPLOADED** — Tyler uploads |
| **iOS Codemagic build number** | `PENDING` — fill when the build completes |
| **iOS workflow** | `ios-workflow` ("iOS Release"), started **manually** — `codemagic.yaml` still has no `triggering:` block |
| **iOS branch built** | `main` @ `4bd2227` |
| **iOS distribution** | TestFlight **internal only** (no `beta_groups:` in `codemagic.yaml`) |

> ### ⚠ The iOS build number will NOT be 60 — the SHA is the join key
>
> `codemagic.yaml` overwrites pubspec's build number before building:
> `BUILD_NUM=${PROJECT_BUILD_NUMBER:-$(date +%s)}`, then `sed`s it into pubspec. Only the
> version *name* (`2.5.10`) survives from the repo. `PROJECT_BUILD_NUMBER` is **Codemagic's
> own counter**, so iOS will ship as `2.5.10+<codemagic counter>` — some number that is not
> 60, and not predictable from here.
>
> **Android `versionCode 60` and the iOS build number identify the same code only through
> `d92262f` / `4bd2227`.** When matching a TestFlight build or a crash report to this change,
> match on the SHA.

**What shipped:** three fixes on the commissioning surface, all the same class — reporting
success for work that did not happen.

- **P0-7** — the roofline pixel-map save could fail silently and the wizard advanced anyway.
  Now a blocking retry gate; the cause is logged and shown; an empty capture still passes
  through. No offline-queue option (it would relocate the failure, not fix it).
- **P0-6** — `migrateInstallerControllersToCustomer` swallowed every failure, so a denied
  migration handed over a customer account with no controllers. Now throws, with a Retry/Stop
  dialog matching `_restoreInstallerAuthWithRetry`; Stop reports the install as FAILED.
- **Token refresh + anon-fallback telemetry** — `_restoreInstallerAuth` re-mints the staff
  custom token from the cached PIN instead of dropping to `signInAnonymously()`. **This build
  is the D4 dependency**: it must be adopted, and the `installer_anon_fallback` count must
  reach zero, before the resource rules tighten.

**firestore.rules:** no new changes in this build. It carries the **already-deployed** P0-5
fix (ruleset `ec8d918f-c279-4925-b8b2-168e96638586`, live `2026-07-31T15:10:10Z`), committed
here so the repo matches production. D4 is not in this build.

**Test suite at build time:** 1857 passed · 3 skipped · 1 failed
(`cloud_ai_processor_normalize` — pre-existing, P1-8, proven by stash). `flutter analyze`
clean on all six changed files.

**Rules verification at build time:** 16/16 against the **live** ruleset via the Rules `:test`
API (including cross-dealer DENY), plus a 31-path deployed-vs-live regression with 0
behavioral differences.

**Hardware verification at upload: NONE.** All three owed debts — token refresh §4.2,
commissioning a–d, and Part B (Design Studio slices 0–5) — are consolidated into one runnable
session in `audit/HARDWARE_VERIFICATION_+60.md`. Nothing in this build has been exercised on
the rig. The P0-6 Retry/Stop dialog is additionally not widget-testable (no auth-mocking
dependency); its mechanism is unit-pinned, the dialog is not.

**Known-open at ship:** P3-60 (`kStaffAuthTelemetryAppVersion` is hand-bumped — verified
`2.5.10+60` for this build, but it will drift), P3-61 (aborting after account creation is
unrecoverable in-app), P3-62 (stale line-number cross-references), F-5a/F-5b (account
deletion — unrelated to P0-7 despite the label collision, still open).

---

## 2.5.10+59 — ON-presets self-heal master power

| Field | Value |
|---|---|
| **Git SHA** | `d2e4d5b043b58a3e5c32e82697a36d015effecab` (`d2e4d5b`) |
| **Branch at build time** | `fix/preset-master-power-heal` (off `main` @ `393af46`) |
| **Version name** | `2.5.10` |
| **Android versionCode** | **59** — verified from the merged manifest |
| **Android artifact** | `build/app/outputs/bundle/release/app-release.aab` · 68,206,827 bytes |
| **Android build flags** | `--release --obfuscate --split-debug-info=build/debug-info/android` |
| **Android symbols** | `build/debug-info/android/app.android-{arm,arm64,x64}.symbols` |
| **Android track** | Play **Closed testing** — **UPLOADED 2026-07-30**, confirmed Closed (not Internal; Internal would not advance the 12-tester production-access streak) |
| **iOS Codemagic build number** | `PENDING` — fill when the build completes |
| **iOS workflow** | `ios-workflow` ("iOS Release"), started **manually** (no `triggering:` block) |
| **iOS branch built** | `PENDING` — build from `main` (merged as `9d4fa99`) |
| **iOS distribution** | TestFlight **internal only** (no `beta_groups:` in `codemagic.yaml`) |
| **Merged to main** | `9d4fa99` (`--no-ff`), pushed 2026-07-30 — **merged ahead of the device smoke test at owner's direction**; see that commit's body |

**What shipped:** ON presets 1/3/4/5 now assert root master power, so a fired
ON-timer turns the lights on instead of loading a design into a dark master.
Fixes the name-only skip predicate that made `9158c00` (2.5.10+50) inert on
every controller commissioned before it, and adds an on-connect healer so
existing controllers repair without the customer editing a schedule.

**Hardware verification (bench rig 192.168.1.150, WLED 0.15.1, vid 2507300):**

- Pre-merge: end-to-end timer fire — `ps 2→1` **and** `state.on == true`. Bench
  harness 18/28 → 27/28.
- **Post-merge, with the SHIPPED build on a real device** (evidence commits
  `73a3745`, `adb256a`, `c09d086`): all four ON presets deliberately broken and
  confirmed `root_on=ABSENT` → **first connect healed all four** to
  200/51/102/153 → **second connect: no flash, zero writes**, presets
  byte-identical to the healthy baseline and `state.on` still false. The
  psave-storm hard stop is **cleared**.
- Four presets were broken rather than one on purpose: a single broken preset
  exercises the predicate but skips the settle / retry / final-readback path,
  which exists because four back-to-back psaves produced a false green during
  development.

**Smoke coverage at upload: partial.** Connect + heal + idempotency (checklist
steps 1-4) are verified. **Steps 5-13 are NOT** — schedule create/edit/delete,
boundary firing, calendar-lease interaction, sunrise-off, brightness presets.
The lease interaction is the highest-risk gap: schedule-vs-lease clobbering has
shipped before and this change touches the same preset-write path.

**Test suite at build time:** 1834 passed · 3 skipped (hardware-gated) · 1
failed (`cloud_ai_processor_normalize` — pre-existing, proven by re-running with
the change stashed).

**Known-open at ship:** `P3-56` (ON-preset definitions in two places), bench
`layout drift` baseline artefact (needs `probe --update`).

---

## Rows before this one

This ledger starts at **2.5.10+59**. Earlier builds predate it; their identity
must be reconstructed from `git log` (`chore(release):` and `chore: bump to`
commits) and the Play Console / App Store Connect upload history. Reconstructing
them retroactively is not recommended — record forward, do not guess backward.
