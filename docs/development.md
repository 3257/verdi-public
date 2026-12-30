# Develop Verdi

[← Overview](../README.md)

The app and its Xcode project live in `Verdi/`. `VerdiCore` contains shared production code, while `VerdiLauncher` is the executable entry point. `VerdiFixtureApp` is a separate offline UI test host. `SessionReplayKit/` is a local Swift package with [its own guide](../SessionReplayKit/README.md). See [Verdi/CLAUDE.md](../Verdi/CLAUDE.md) and [AGENTS.md](../AGENTS.md) for architecture and contribution constraints.

The Xcode project is generated from `Verdi/project.yml` with XcodeGen. Edit the YAML and regenerate; do not hand-edit the project file.

See also the [release notes](../RELEASE_NOTES.md) and the [provider model catalog](model-catalog.md), which says how to maintain the list of models.

The app uses no remote package, so a build downloads nothing. If you add one, commit the `Package.resolved` file that Xcode writes under `Verdi/Verdi.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/`; `Verdi/.gitignore` already allows it.

## Build

```bash
xcodebuild -project Verdi/Verdi.xcodeproj -scheme Verdi \
  -destination 'platform=macOS' -derivedDataPath Verdi/.derivedData \
  CODE_SIGNING_ALLOWED=NO build
```

## Validate

```bash
python3 scripts/check_architecture.py
python3 scripts/verify_all.py
scripts/test_all.sh --ui
```

The UI suite needs an unlocked macOS desktop. It uses a disposable fixture app and stores results under `artifacts/ui-tests/`; it does not use production credentials or stores. The [validation report](testing/VALIDATION_REPORT.md) distinguishes completed checks from planned or deferred flows. The [golden image catalog](testing/golden-snapshots/README.md) is a reviewed regression baseline. [Build-time records](testing/BUILD_TIMES.md) have their own workflow.

## README media

The README's video and pictures come from `testShowcaseWalkthrough`, a UI test that runs only when it gets the showcase seed. The seed is fictional demo data from `scripts/showcase_fixtures.py`. The test needs an unlocked desktop, as the UI suite does.

```bash
python3 scripts/generate_fixtures.py --output-dir /path/to/seed --scenario showcase
TEST_RUNNER_VERDI_SHOWCASE_SEED=/path/to/seed xcodebuild test \
  -project Verdi/Verdi.xcodeproj -scheme VerdiUITests -destination 'platform=macOS' \
  -derivedDataPath Verdi/.derivedData \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
  -only-testing:VerdiUITests/VerdiUITests/testShowcaseWalkthrough
```

`testShowcaseFeatureStills` takes the feature and settings pictures from the same seed, with no video. Run it the same way; its log names the folder after `SHOWCASE_STILLS=`.

The walkthrough's log names the frame folder after `SHOWCASE_FRAMES=`. Both folders hold `still-*.png` pictures; copy them to `docs/user-guide/readme/` without the `still-` prefix. The walkthrough runs in dark mode with the Dracula palette, the tidy review screen and the findings deck. Make the video with `ffmpeg` installed:

```bash
python3 scripts/showcase_video.py /path/to/frames
```

## Local data and diagnostics

App records live in `~/Library/Application Support/Verdi/`, including repositories, queries, reviews, notes, watcher events, and worktree slots. Tokens that you save in Settings live in Keychain, not those JSON files. Diagnostic sharing is opt-in.

Before its public release, the app had the name WorkSummary and the bundle identifier `com.extras.WorkSummary`. The first launch copies that app's preferences, records and Keychain credentials and keeps the original records. For this reason the entitlements list the `com.extras.WorkSummary` Keychain group, and some internal labels keep the `com.extras` prefix. A new installation has nothing to migrate, and the step does nothing. See [Privacy](PRIVACY.md) and [third-party notices](../THIRD_PARTY_NOTICES.md).

To inspect a local UI run's screenshots, open its gallery under `artifacts/ui-tests/<run-id>/`. To export named XCTest attachments:

```bash
python3 scripts/ui-tour/export-gallery.py /path/to/VerdiUITests.xcresult \
  --output-dir /path/to/ui-screenshot-gallery
```
