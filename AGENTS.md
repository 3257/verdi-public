# Verdi agent guide

Verdi is a native macOS SwiftUI app for reviewing GitHub pull requests with local CLI or API
providers. The user-facing product name is **Verdi**; keep `Verdi` in Swift module names,
paths, bundle identifiers, storage keys and test imports unless a migration is explicitly planned.

## Read first

- `README.md` — setup, user workflow and supported features.
- `FEATURES.md` — bundled user-facing feature inventory; update it when a feature changes.
- `Verdi/CLAUDE.md` — detailed architecture, design constraints and provider/review internals.
- `docs/testing/PLAN.md` — UI walkthrough and smoke-test expectations.
- `docs/testing/VALIDATION_REPORT.md` — the generated per-flow × 4-layer handoff, results and
  external checks deferred until mock seams exist.
- `docs/ARCHITECTURE_AUDIT.md` — implemented boundaries, evidence and remaining work.

## Build and test

Use the macOS scheme. Local verification does not require code signing:

```bash
xcodebuild -project Verdi/Verdi.xcodeproj \
  -scheme Verdi \
  -destination 'platform=macOS' \
  -derivedDataPath Verdi/.derivedData \
  CODE_SIGNING_ALLOWED=NO build

xcodebuild -project Verdi/Verdi.xcodeproj \
  -scheme Verdi \
  -destination 'platform=macOS' \
  -derivedDataPath Verdi/.derivedData \
  CODE_SIGNING_ALLOWED=NO test
```

When Xcode or SwiftPM cannot write user caches in a restricted environment, set
`CLANG_MODULE_CACHE_PATH` and `SWIFT_MODULE_CACHE_PATH` under `/private/tmp`, or use the connected
Xcode environment. Run `git diff --check` before committing.

GUI launches, accessibility drivers and XCUITests need access to the unlocked macOS desktop
session. When a restricted shell rejects Launch Services or aborts in `_RegisterApplication`
before app startup, retry the authorized GUI operation outside that shell sandbox and inspect
the resulting process before diagnosing a product crash. Run UI tests with ad-hoc signing as in
`scripts/test_all.sh --ui`; no developer certificate or signing Keychain is needed.

Build into `Verdi/.derivedData` by default, for every scheme, including `VerdiFixtureApp`. When
the repository is inside iCloud Drive or another File Provider domain, the provider adds
FinderInfo extended attributes to generated bundles. Codesign rejects these attributes, and
Xcode's test loader can fail to load a test bundle from the synced path. In that case
`scripts/test_all.sh` uses Xcode's stable per-project default DerivedData location. Do not
create per-task derived-data directories under `/private/tmp` or elsewhere; each one is a
multi-GB copy that nothing deletes. If Xcode cannot replace an old test bundle, delete
`VerdiTests.build`, `PlugIns/VerdiTests.xctest` and `VerdiTests.swiftmodule`
under `Verdi/.derivedData`, or run `rm -rf Verdi/.derivedData` and rebuild.

The project is generated: edit `Verdi/project.yml`, then run `xcodegen generate` from
`Verdi`. Never hand-edit `project.pbxproj`. New architecture work has dedicated reliability,
boundary and design suites. Run `python3 scripts/check_architecture.py`, script tests and feature
flow checks before the full macOS suite. Keep offline fixture runs separate from the production
app and its storage; planned flow coverage is not evidence that a UI walkthrough passed.

## Regression and golden baseline workflow

- Treat `docs/testing/VALIDATION_REPORT.md`, `docs/testing/FIXTURE_COVERAGE.md`, and
  `docs/testing/REMAINING_VALIDATION_PLAN.md` as the current evidence map. Check the affected flow
  before changing behavior; add or extend assertions at the owning unit, integration, fixture UI, or
  AX-tour boundary in the same change. A test plan or generated screenshot alone is not behavioral
  evidence. Keep regression tests when fixing bugs; replace coverage only with an equally strong
  check and an explicit reason.
- Keep every offline run disposable: fixture UI data belongs under a per-run temporary root, and
  fixture-only setup belongs in `VerdiFixtureApp`/the fixture scripts—not production startup
  or views. Live GitHub writes, real-account routing, OS permission prompts, and external Sentry
  delivery stay deferred until their boundaries can be safely mocked; do not run against live
  services to complete a checklist.
- Run the narrowest affected test first, then `python3 scripts/verify_all.py`. Before handoff run
  `scripts/test_all.sh --ui`; update `docs/testing/validation-results.json` only from successful
  recorded results, regenerate with `python3 scripts/validation_report.py`, and verify the report is
  in sync. The Notes archive modal is not enumerated by XCUITest on this macOS runner; exercise its
  authenticated/wrong-password states and native save-panel cancel path with
  `python3 scripts/ui-tour/notes_archive.py --scenario all`.
- Golden images are regression baselines, not generated documentation. If a change alters rendered
  pixels, add/update its deterministic case in `scripts/golden_cases.py`, capture the intended
  baseline with the relevant `scripts/golden_ui.sh run --group <group> --promote` only after the
  behavior test passes, inspect the diff, then run `scripts/golden_ui.sh verify` (A/B repeatability
  and comparison against committed images). Commit the catalog, approved images, manifest/hash and
  generated report together. Never promote merely to silence a comparison failure. Accessibility-
  only identifiers or nonvisual refactors do not justify golden churn; still run golden verification
  when they touch a capture path or its setup.

## Test isolation

- Never detect XCTest, test environment variables, loaded test bundles or test process names in
  production code to skip startup, substitute views or change application behavior.
- Unit and integration tests link the `VerdiCore` framework directly (Swift module
  `Verdi`); they have no production app test host. Explicitly host individual views for
  layout tests and inject storage/configuration/provider dependencies.
- Check how a screen looks with hosted snapshot tests (`HostedWindow` and `ViewSnapshot` in
  `VerdiTests/HostedViewSupport.swift`), not XCUITest: they need no app launch or Automation
  Mode and take about a second each. Baselines live in `VerdiTests/Snapshots`, one per macOS
  version, scale and time zone; record them with `TEST_RUNNER_VERDI_RECORD_SNAPSHOTS=1`.
  Load everything a view reads before hosting it (`ReviewWorkspace.load`,
  `fetchConversation`, `rememberDiff`), so a render is two layout passes and a draw: never wait
  on a view's own `.task` work with sleeps. Offscreen drawing cannot capture system materials such as the inspector column, so
  snapshot that content on its own. SwiftUI exposes only its AppKit-backed views to in-process
  accessibility, so keep XCUITest for end-to-end flows.
- `VerdiLauncher` contains the production executable entry point. `VerdiApp` starts
  normal production services without test checks. Offline UI walkthroughs use the separate
  `VerdiFixtureApp` target; fixture doubles must not ship in the production framework.
- Resolve shared resources through `VerdiResources.bundle`. Use `Bundle.main` only for
  executable identity/configuration. Keep existing `@testable import Verdi` imports.
- Native UI smoke tests target `VerdiFixtureApp`, with build-generated demo seeds copied
  into a disposable directory per test. They must not access the user's Keychain or production
  stores. Views use `CredentialStoreProvider.shared`; never construct `CredentialStore()` in a
  view initializer. Use injected/fake credential and Keychain boundaries; defer live-account or
  external-service checks until a safe mock seam exists.

## Architecture

- `ContentView` owns the three-column shell; `WindowNavigator` owns detail routing and history.
- `ConfigurationStore` owns configured GitHub repositories and repository-level overrides.
- `GitHubService` and the GitHub hosting adapters own GitHub access. GitHub subprocesses use
  `ExecutableFinder.configureGitHubEnvironment(for:)` so selected auth mode is respected. Provider
  subprocesses use their provider configuration and environment instead.
- `HeadlessPRReview` prepares the PR context, `MultiAgentReviewOrchestrator` runs agents, and
  `ReviewedPRStore` persists review results, context packs and investigations.
- Keep code preparation in `ReviewContextPreparation`, session ownership/progress in
  `ReviewSessionLifecycle`, and adapter/parser behavior in provider-specific files. Inject
  preparation dependencies and immutable settings at these boundaries instead of adding UI logic.
- Mirror operations use a scoped `ReviewExportConfiguration` snapshot. Tests supply this snapshot,
  in-memory stores and a temporary reviews directory; never mutate a developer's preferences or
  read/write their Application Support files to construct a fixture.
- `PRReviewProvider` is the provider boundary. Add provider behavior to the provider adapter,
  model catalog, capabilities and transport-neutral invocation layer; do not add Claude/Codex
  conditionals to shared review UI or orchestration.
- Provider selection is app-wide by default and may be overridden per repository. Model and
  provider configuration keys are provider-scoped so switching providers cannot reuse an invalid
  model id.

## Provider rules

- Claude Code and Codex are CLI providers; custom commands are also supported. API providers must
  implement the same transport-neutral provider protocol without pretending to be a CLI.
- Codex runs through `codex exec --json` with a read-only sandbox. Its native instruction loading
  currently combines project and global `AGENTS.md`; the app must explain unsupported narrower
  instruction scopes and offer the explicit broader-scope retry where appropriate.
- Codex cannot enforce Claude-style MCP/tool allowlists. Never silently claim that a restriction
  was applied; surface the limitation or require the user to disable the unsupported setting.
- Usage and pricing are provider-owned. Claude reports provider usage; Codex may expose an
  estimated cost from the selected model, and unknown/default models must say when cost is
  unavailable.
- Do not inspect, log or report credential contents. Readiness checks may inspect executable
  presence and coarse local configuration/account metadata only.

## Review behavior

- Built-in configurations are Quick (one low-effort agent), Balanced (one medium-effort agent
  including security), Deep (two high-effort groups), Exhaustive (four high-effort groups), and
  specialist Security. Claude and Codex models are pinned separately. `ReviewPresetStore` applies
  built-in defaults version 2 once to existing saved built-ins while retaining custom presets,
  custom instructions and threshold tuning. The watcher runs `PRWatchSettings.reviewConfiguration`:
  each repository's default unless a configuration is chosen; Quick keeps the forced quick plan at
  low effort. `ReviewRunSummary` shows what a review will run and must resolve like the review.
- Reviews read the PR head and diff once, prefer a pooled local worktree, and stage reusable code
  context for agents. Preserve cancellation and the Stop action through every async layer.
- Re-reviews use the incremental context pack and review only new commits. The read-only Diff
  view’s “Since review” comparison must never invoke an AI provider, and must verify the saved SHA
  is still the GitHub merge base before showing a delta after a rebase or force-push.
- Findings, external GitHub discussion, review notes and incremental statuses have distinct UI
  semantics. Do not make external comments look like Verdi findings or allow old findings to be
  posted against a delta view.
- Keep one prominent action per screen, use shared status badges and review controls, and follow
  the three-column/detail-column navigation model documented in `Verdi/CLAUDE.md`.
- Use `AppSheetHeader`, `AppSheetBody` and `AppSheetFooter` for review and archive sheets.
  Keep actions outside scrollable evidence. Use `AppOperationStatusView` for running/completed/
  failed/stopped states and `AppMessageBanner` for persistence errors and model fallback warnings.
  Native Forms and the three-column browser remain their own layout patterns.
- Dynamic notices in navigation columns must not inflate their minimum height. Keep long
  verification warnings scrollable and test zero-width AppKit sizing probes as well as normal
  column widths; a finite layout at a normal width alone does not catch this regression.
- Findings use one keyboard focus owner and `ReviewFindingState` for current mutable data.
  Retained callbacks must not overwrite selections from an earlier render's array Binding.
  Give programmatic scrolling explicit row targets and stable geometry; test repeated arrow/J/K
  navigation with Space, including preservation of other selections and return to idle.
- Prompt budgets must describe actual context availability. A filename list is not file contents;
  allow inspection of changed implementations and omitted/on-disk files. Verification budgets
  return confirmed/refuted/needs_human verdicts, not review confidence labels. Keep fallback
  notices as wrapping status text and clear retry status when provider tool work starts.

## First-run setup and docs

- First-run setup is skippable and must not interrupt an existing configured installation. It uses
  the provider registry, detects GitHub CLI/provider readiness without reading secrets, supports
  repository discovery, and can be reopened from General Settings. It lives in the dedicated
  `FirstRunSetupWindow` scene; `ContentView` holds a placeholder until that window closes, then
  creates the built-in All PRs query using any repository added during setup.
- Keep onboarding provider-neutral so adding another provider or an API transport does not require
  a new onboarding-specific switch.
- If a user-facing feature changes, update the matching `FEATURES.md` bullet and the relevant
  README section in the same change. Keep examples and CLI flags aligned with the actual adapter.

## Swift and safety

- Target Swift 6. Prefer actors, structured concurrency and cancellation-aware tasks. Avoid locks
  when ownership can be expressed with an actor or isolated state; never create detached work that
  cannot be cancelled unless the operation is intentionally bounded and documented.
- Name the owner of async work: a view for transient data, a window for browsing state, and the app
  for reviews/watcher work. Closing progress must not stop a review; Stop cancels its owner and processes.
  Drain ordered progress events before publishing completion. Do not spawn a task for each event.
- Keep blocking subprocess waits outside SwiftUI rendering, MainActor, and Swift's cooperative
  executor. Use the async process runner's bounded queue for GitHub subprocesses; drain stdout and
  stderr concurrently. Actors serialize state but do not make blocking APIs nonblocking.
- Serialize read–modify–write persistence. Atomic file replacement alone does not prevent lost
  updates. Preserve edits and existing files on failure, expose unsaved state, and support retry.
- Every `@unchecked Sendable` type must document its synchronization invariant. Do not add the
  annotation just to silence diagnostics.
- Use `apply_patch` for source edits. Preserve unrelated user changes, especially project-file
  changes and worktree state. Do not reset or discard broad sets of files.
- Never include tokens, prompts, repository contents or secret configuration in command logs,
  diagnostics, telemetry or questionnaire payloads.
