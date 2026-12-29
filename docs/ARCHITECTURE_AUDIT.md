# Swift architecture and design implementation

This document records an architecture refactor that is part of `main`. The work was done before
the first commit of this repository, so its branch and base commit are not in this history. The
test counts below are the counts at the time of that work; the suites have grown since. The
refactor preserved product identity, persisted formats, repository/account choices and the
existing palette/navigation. It did not migrate the encrypted archive or replace Git history.

## Phases

| Phase | Implementation | Validation |
| --- | --- | --- |
| 1 — Reliability | Bounded async GitHub process capture; explicit app-owned review tasks; ordered progress; serialized investigation writes; coalesced checkpoints; visible save failures | 28 focused tests |
| 2 — Boundaries | Separate provider adapters/parsers and prompt builder; injected code preparation; immutable export settings; temporary review directories and isolated mirror fixtures | 139 tests across 17 suites |
| 3 — Design | Shared sheet headers, scrolling bodies, footers, operation status and retry banners; stopped/failed history status; readable banner text | 12 focused tests, including light/dark/increased-contrast sheet rendering |
| 4 — Regression gates | Agent/Swift guides, architecture checks, test-host isolation, explicit query/watcher fixtures, note recovery and cleanup ownership | Full suite: 1,055 tests across 172 suites; 15 script tests |

## Ownership and boundaries

- `ReviewSessionTasks` retains app work. Closing progress does not cancel a review. Stop cancels
  registered tasks and processes. Bounded interrupted-session cleanup has an explicit app owner.
- `ReviewEventDelivery` drains ordered events before final state. `VerificationCheckpointWriter`
  coalesces saves and restarts if a checkpoint arrives while its owner is finishing.
- `AsyncProcessRunner` puts blocking process I/O on a bounded OperationQueue, drains pipes
  concurrently and handles cancellation/timeouts. Environment/auth selection remains with callers.
- `ReviewContextPreparation` owns fetching, staging and lease cleanup, with injectable settings
  and fetch functions. Providers stay transport-neutral. The shared provider file is now 487 lines,
  down from 1,743; adapters/parsers and prompt construction have separate files.
- `InvestigationArchive` serializes read/merge/write transactions; atomic replacement alone does
  not prevent concurrent results from overwriting each other.
- `ReviewExportConfiguration` supplies an immutable operation snapshot. Injected stores do not
  automatically mirror; production convenience initializers enable mirroring explicitly. Workers
  use the password supplied at their boundary without a hidden Keychain fallback.
- `ReviewNotesStore` retains pending edits and unreadable files. Retry merges recovered saved notes
  with pending edits. A failed write leaves the editor open.

## Design conventions

Review progress, verification details/history and archive reading share `AppSheetHeader`.
Long evidence uses `AppSheetBody`; archive actions use `AppSheetFooter`. `AppOperationStatusView`
distinguishes running/completed/failed/stopped. `AppMessageBanner` handles fallback warnings and
persistence errors, with primary-colored text and palette-colored semantic icons.

Other screen families were inspected. Native settings Forms, onboarding's dedicated window and
the three-column browser retain their own layouts. Posting keeps `AppNotice` because it needs Copy
details and Dismiss. These are intentional differences, not candidates for one universal container.

## Evidence

- Full suite: `/private/tmp/verdi-architecture-full-tests.log`.
- Offline investigation walkthrough: 16 assertions passed; scenario and manifest validation passed.
- Offline notes walkthrough: 12 assertions passed; scenario and manifest validation passed.
- Fixture logs/screenshots: `/private/tmp/verdi-architecture-fixtures`.
- Hosted sheet layout captures: `/private/tmp/verdi-architecture-design`.
- Architecture/script/feature-flow checks passed. Feature coverage has 110 features, 48 recipes and
  171 planned checkpoints; planned checkpoints are not executed screenshot coverage.
- No paid review, live provider call, GitHub posting or archive push was needed for validation.

The full suite exposed a mock-store export reaching Keychain. Injected mirroring is now disabled,
and unit/integration tests link the shared Verdi framework without launching an app host.
A tiny production launcher starts normal app services; no XCTest detection changes startup or views.
Framework resources resolve through VerdiResources.bundle. Reminder scheduling and PR
metadata checks use injected services in isolated tests. Five older failures
were repaired with explicit query/team/weekday fixtures and prompt expectations matching pinned
code context. Tests are not globally serialized to conceal races.

## Follow-up validation on 3 October

- Shared `VerdiCore` framework with a small production launcher; unit and integration
  targets have empty `TEST_HOST` and `BUNDLE_LOADER` settings. Production does not inspect XCTest.
- Explicit Keychain activation at the application entry point, injected reminder scheduling and
  injected head/readiness metadata replace test-dependent production behavior and live test calls.
- Full hostless unit suite: 1,058 tests across 172 suites passed. Release build passed. Nineteen
  Python tests and architecture/feature inventory checks passed.
- Hostless integration suite: 28 tests passed, including read-only GitHub listing/detail checks
  using the local authenticated CLI. No provider review, posting or archive push was invoked.
- Bundled verification keeps one native button mounted across its state change; reviewed-list
  tags use UUIDs and defer navigation beyond AppKit's selection callback. Component layout/state
  tests pass. The running app logged an NSTableView reentrancy warning while the regression was
  reported; this is evidence for hardening, not proof of the precise cause of the blank columns.
- Interactive verification of the first review row, Select All, shared progress and completed
  results remains pending: the screen was locked, so macOS returned no accessibility windows.
  The disposable fixture now has isolated review markdown, unique review IDs and bounded running
  activity for that walkthrough. Marker-only fixture assertions are not interactive UI evidence.

## Follow-up: watcher persistence and verification sizing (4 October)

- Duty-day clicks now persist directly in their action using the latest stored selection, before
  changing presentation or restarting the watcher. Friday-only restoration and last-day protection
  are covered using isolated preference suites. The live installation had Friday saved; other
  bundle identities had all days saved, so the reported reset's exact cause is not established.
- Active rows separate status, repository/cost badges, title, elapsed time and latest activity,
  using shared spacing. Hosted running/failed captures cover 240, 320 and 480-point columns.
- The live app logged layout recursion and reentrant table updates. The user reproduced blank
  columns on the updated build and reported spontaneous recovery. A synthetic warning reproduced
  5,185 points of height at a zero-width column probe; scroll placement alone still failed.
  Scroll placement plus a readable minimum text width reduced that measurement to 433 points,
  with 145 and 97 points at 400 and 900-point widths. The regression fails without this change.
- 22 focused tests in two suites passed, including parameterized layout cases. Logs:
  `/private/tmp/verdi-bundle-sizing-tests.log` (failed reproduction) and
  `/private/tmp/verdi-bundle-sizing-fixed-tests.log` (passing repair).
- After the requested restart, the user confirmed that the column layout was intact during
  bundled verification. The sizing reproduction does not establish that every possible cause
  of the blank columns is resolved.

## Follow-up: Codex verification context and retry presentation (4 October)

- The live six-finding run completed with three tool calls and six needs_human verdicts. Saved
  evidence explicitly said changed implementations were not inspected because the budget prompt
  said changed contents were already inline. In this run, no changed file contents were inline
  and the large diff was staged on disk. This was an instruction conflict, not evidence that the
  six claims were incorrect or that the provider transport failed.
- Review budgets now describe actual inline/on-disk context instead of forbidding reads of
  changed code. Individual, bundled, external-comment and resumed verification use a separate
  verdict budget. Omitted changed implementations remain readable.
- Codex default rejection can identify a catalog model from the standard error without reading
  configuration or retaining raw errors. It uses that model's lighter chain; an unidentified
  default tries Sol before Luna. Preferences and the selected findings/commit remain unchanged.
- Retry status clears when tool work starts; the switch notice remains in the warning and saved
  activity as wrapping status prose. Older phase notices wrap rather than clipping horizontally.
- The full hostless unit suite passed: 1,066 tests across 172 suites, including default/explicit
  fake-CLI fallback, retry boundaries, context variants, progress transitions and hosted layout.
  Log: `/private/tmp/verdi-codex-revalidation-full-tests.log`.
- Paid verification with the revised prompt remains a manual check after loading the new build.
  The running app was not restarted and its saved results were not edited.

## Full validation rerun — 4 October 2026

- Fresh build directories were used for the app and hostless tests. Debug and Release builds
  succeeded; the read-only GitHub integration suite passed all 28 tests.
- The complete hostless unit suite passed 1,067 tests across 172 suites. Twenty Python tests,
  architecture boundary checks, feature-flow validation and `git diff --check` passed.
- The smoke harness now resolves the selected application's actual bundle identifier, including
  developer overrides. Settings smoke selectors use the current Notes & Findings title.
- Generated demo repositories were missing required identity fields and severity words. The
  generator now emits valid records, and a regression test generates all seed stores and decodes
  repositories, queries, reviews, notes and presets with the application's real models.
- Nine offline scenarios passed their evidence manifests: 77 assertions and 35 captured images.
  Main-smoke and watcher-digest contain markers rather than behavioral assertions. The images
  still do not establish that interactive navigation passed; fixture assertions and screenshots
  must be reported separately.
- Live accessibility and native UI execution are pending an unlocked macOS session. The
  accessibility attempt stopped while opening Settings; a process sample showed a Keychain
  read waiting inside that rendering path. macOS subsequently reported the screen locked.
  The native runner was stopped rather than counting unavailable UI as passing coverage.
- Evidence logs live under `/private/tmp/verdi-validation-*`; the failed accessibility report
  remains in `artifacts/ui-tour/20261004-112134`. The fresh app is under
  `/private/tmp/verdi-validation-app-20261004/Build/Products/Debug/Verdi.app`.

## Review follow-up: cancellation, Codex pricing and store isolation (4 October, second pass)

- Stop now keeps its registry marker active through review finalization. `HeadlessPRReview` owns
  the `finish` call: it checks cancellation before the `.saving` phase, again after the review
  file is written, and removes the partial file/pack when Stop lands during saving. A review
  stopped in that window is reported as Stopped and is never marked complete. The failure path
  reads the marker before `finish` so a provider error racing Stop still reports Stopped.
- Codex `gpt-6.1-sol` (a catalog default) now has an explicit rate, matched before the generic
  `gpt-6-sol` substring. Its runs no longer show "Cost unavailable".
- `ReviewedPRStore` now requires an explicit `reviewsDirectory` for injected stores. Only the
  production convenience initializer resolves Application Support (or the fixture root); unit,
  boundary and fixture stores pass disposable directories, so constructing an injected store can
  no longer read or create the developer's real reviews folder.

## Remaining work

1. Provider transports retain existing provider-specific subprocess bridges. Migrate these with
   streaming/parser regressions separately; the refactor converted GitHub capture and metadata.
2. Worktree/archive compatibility helpers retain synchronous operations on background owners.
   A future async Git boundary should test process-group cancellation and descendants retaining pipes.
3. Older settings tests still restore shared preferences rather than injecting a full preference
   domain. New fixtures must use scoped configuration, in-memory stores and disposable folders.
4. Live account readiness, notification permissions and paid model accuracy need manual checks.

## Manual check

Build the app as [development.md](development.md) describes, then:

1. Open a saved review: check history, long evidence, Details and Done in a small window.
2. Start verification, close/reopen its sheet; it should keep running. Stop should show Stopped
   and retain that state in saved history.
3. Edit a note. A write error should retain edits and offer Retry. Restore access and retry before
   quitting; the note should save once.
4. Read a disposable encrypted archive and save a readable copy. A later failed copy should show
   an error instead of success styling.
5. Change query filters and sidebar entries; check navigation and repository overrides. Repeat
   sheets in your preferred palette and light/dark mode.

Finish any active review before replacing the running app. Do not run two builds of the app
simultaneously against the same local records.
