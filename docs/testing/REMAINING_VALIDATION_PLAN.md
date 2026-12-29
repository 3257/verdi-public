# Verdi validation coverage plan

## Settings redesign follow-up (2026-10-20)

Background AX follow-up (2026-10-22): `python3 scripts/ui-tour/settings.py` passed 16
focused checks and captured 15 fixture-only images without activating the fixture, sending
keyboard/mouse events, or using XCUITest. It covers nine Settings panes, four Review subpages,
CLI/custom effort transitions, a native slider increment, repository Save/reopen and Cancel.
It exits 2 for partial coverage: search/text editing, model/provider popup selection, relaunch
persistence, and golden repeatability/comparison remain unvalidated by this run. Screenshots
use the app's existing debug capture path and are not composited desktop or golden evidence.
Evidence: `/private/var/folders/sn/nvx23fy52clc3s2pkl8lz4k40000gn/T/verdi-settings-ax-tmhc3suj/`.
The AX driver now respects `--no-activate` during launch and startup as well as actions; if
background launch cannot create a window, it fails instead of activating or sending keys.

The focused settings/revalidation unit checks and both production/fixture builds pass. Desktop
checks are pending because macOS's **Enable UI Automation** authentication was cancelled before
the runner could start. Run the focused repository-override, provider-isolation and setup-routing
UI cases after authenticating; do not use the earlier UI evidence for the redesigned controls.
Then capture and inspect the dedicated `settings` golden group, promote only intended changes,
and verify that group's A/B repeatability and committed comparison. The catalog includes the new
revalidation and repository-editor cases; their baselines have not been promoted.

## Goal and completion rules

Complete the 48 documented flows covering the 110 feature inventory with behavioral tests,
native UI checks, reproducible screenshot baselines, and explicit external-service checklists.
Keep tests in the isolated fixture app or test targets. Never add test detection or alternate
test behavior to production startup or views.

Track four evidence layers per flow: service assertions, UI assertions, visual baseline cases,
and integration/manual evidence. Use `passed`, `failed`, `blocked`, `not_run`, `manual_pending`,
and `not_applicable`. A marker, screenshot, or successful pane opening alone is not coverage.
Link existing tests instead of rewriting already-covered contracts.

Completion means every recipe step maps to an assertion or manual check; every visible path has
transition evidence; every golden has a reproducible environment and passing behavior check; all
automated data and dependencies are isolated; and no unexplained skip is reported as covered.

## Phase 1 — Repair test boundaries and evidence collection

### Notifications

- Make the fixture notification manager a single app-lifetime instance. Scheduling, recorded
  calls, and pending tap actions must share it.
- Route watcher and review notification calls through the same service dependency used by saved
  queries and notification navigation.
- Put authorization, scheduling, add, pending-request lookup, and removal behind an injectable
  notification-center client. Exercise the production request builder with a capturing client;
  the fake must not use `UNUserNotificationCenter`.
- Verify daily/weekly identifiers and payloads, cancellation, review completion/failure payloads,
  watcher summaries, authorization denial, and one-shot pending-action consumption.

### Crash reporting

- Extend `CrashReportingSDKLifecycle` to capture breadcrumbs, errors, scope values, and user ID.
- Inject local error recording so provider tests do not write the developer's session store.
- Test the real provider with a capturing fake: consent and DSN gate startup; domain/code remain
  reportable; error descriptions and `userInfo` stay local; opt-out closes the SDK.
- Reuse existing consent, invalid/missing DSN, initialization failure, and retry tests. Real
  Sentry delivery and a real crash remain manual checks.

### Evidence validation

- Reject unknown scenarios, missing scenario identity, missing completion/summary, failed
  assertions, and marker-only substitutes for required assertions.
- Keep expected fake failures (such as GitHub 422) explicit; do not classify every `gh.*fail`
  event as a test failure.
- Preserve partial evidence for failed/cancelled runs. Upload logs, manifests, and screenshots
  even when validation fails; each gallery must use its own scenario's screenshots.
- Generate offline galleries with relative links and baseline/current/difference views.

Acceptance: tests prove stable fake identity, zero OS notification-center calls in fixture mode,
captured production notification requests, sanitized crash payloads, strict scenario completion,
and correct failure-artifact grouping.

## Phase 2 — Finish UI and behavioral flow coverage

### Browsing, navigation, and restoration

- `browse-repository` (switching and row content done): XCUITest switches repository through the
  query picker and asserts the listing is replaced by the other repository's rows with the same
  numbers; main-smoke asserts each repository lists separately; existing XCUITests verify a
  selected PR's description/commits/comments and that the row context menu starts no review. Open:
  resizing the query/results divider (layout).
- `pagination-and-search` (done): GitHub paging added (`PRQuery.page`; REST page token; gh CLI
  limit-growth; ViewModel merge via `PRResultPager`; Load More wired into the browser). Covered by
  `PRResultPagerTests`, the REST page/token tests, and XCUITest load-more plus Reviewed/Activity
  text-filter tests. The In-progress list has no fixture rows, so its shared filter is covered by
  the `PRListFilter` unit tests.
- `navigation`: assert actual content after Back/Forward and shortcuts, disabled boundaries,
  collapsed controls retaining filters, and hidden-sidebar navigation agreement.
- `detail-stepping`: assert previous/next identity and disabled boundaries in all four list types,
  including a filtered two-row list. XCUITest now also selects the single in-progress review and
  verifies no Previous/Next controls are offered for a one-row list.
- `workspace-restoration` (done): the fallback decision is extracted into `BrowsingRestoration` and
  unit-tested (removed/disabled saved query -> All PRs; removed review -> Reviewed PRs; hidden/empty
  sections, inactive in-progress, disabled Activity fall back safely), and `BrowsingStateStore`
  destination/draft persistence is round-tripped. The window chrome no longer depends on macOS scene
  restoration: `WindowStateStore` persists the split visibility, query-panel collapse and per-query
  PR search/repository filters (round-trip and default unit tests), and an XCUITest relaunches to
  assert the filter and collapsed panel return. Split column widths keep the AppKit autosave bridge.
- `optional-team-and-prefix` (matching/accumulation done): `GitHubTeamReviewFilter` now matches an
  org-qualified request exactly, so same-named teams in two organisations stay distinct and either
  selected team can match (unit tests + `involvement-and-drafts` assertions); `TeamFilterLabel`
  qualifies duplicate names in the picker; `effectiveOptionalFilters` keeps the saved team/prefix
  values while a filter is hidden and restores the constraint on re-enable. XCUITest switches the
  query editor's Involvement to Team, opens the requested-team picker, selects an injected team and
  verifies the choice is marked.
- `row-actions`: verify click/double-click/context actions and that copy-number only changes the
  disposable clipboard.
- `first-run-onboarding`: Fixture XCUITests cover readiness, repository verification, guided
  cloning, Skip/Done, and the landing states. All ten onboarding and landing states have light and
  dark baselines; onboarding A/B and committed comparisons passed 20/20. A fresh-profile walkthrough
  with real gh/provider access remains manual.

### Findings and review lifecycle

- `review-reading`: compare Recommendations, Diff, description, commits, discussion, and support
  context against fixture IDs; switching reviews must not retain old finding/detail state.
- `finding-keyboard-actions` (done): the ring arithmetic and the edit-focus gate are unit-tested
  (`FindingKeyboard.shouldHandle` ignores Return/Space/letters/delete while a comment editor is
  open); XCUITest keeps the repeated arrow/J/K + Space selection regression and adds Return
  (newline) / Escape (no change) assertions in the finding editor. The editor case skips when macOS
  leaves the fixture app inactive for keyboard input; the foreground UI tour covers it.
- `severity-words` (scheme → list/post done): `SeverityScheme.heading(for:)` now centralizes the
  list's chip and section labels and is unit-tested for standard, Copilot and custom words;
  XCUITest switches the default vocabulary in Settings → Review and asserts the picker reflects
  Copilot style; an XCUITest changes Demo B's repository-specific scheme from Copilot to Standard and
  asserts the findings-list chips, severity section headers, and new diff-comment severity picker
  use Critical rather than High; captured posting text uses the repository's scheme (posting
  coordinator tests). Saving/posting a new diff comment remains outside the offline fixture surface.
- `verdict-actions` (done): author-dependent Approve is unit-tested (`canApprove`), the coordinator
  captures the chosen verdict (approve/request-changes) in the posted review, and marking findings
  posted records the ids plus the verdict and survives a reload; XCUITest covers verdict choices and
  cancel while retaining the selection.
- `posting-and-fallback` (done): extracted `ReviewPostingSelection` and unit-tested the view rules
  (eligible = chosen and not posted; only the ids the coordinator reported posted become applied; a
  failure keeps the selection retryable). The coordinator tests keep the grouped / one-by-one / 422
  re-post paths and the payload/anchoring tests. Real gh/REST posting stays manual_pending.
- `investigation-and-resume`: fake single and bundled provider streams; assert selected IDs, one
  bundle session, independent verdicts, history append, Stop, failure, and retry. Again on one
  finding checks only that finding.
- `incremental-and-history` (delta/no-op/dispositions done): a real-git test asserts the worktree
  delta contains the commits after the saved SHA and that an invalid merge base (a rebase) rejects
  it; DeltaDiff's size/files/ranges and the read-only compare merge-base check are unit-tested; the
  no-new-commits gate and the composer's retained dispositions and persisted outcomes are
  unit-tested. Open: the end-to-end provider-driven re-review.
- `batch-and-progress` (done): the scheduler is driven through an injected runner to assert the caps,
  skip reasons, totals, Stop and cancel paths; the progress panel's status text now lives on
  `BatchReviewQueue` and is unit-tested for pending/running/finished, and the panel carries
  identifiers for inspection. A live-panel golden capture stays a Phase 4 item.
- `consolidation-and-retry` (done): linked the merger/dedup tests; extracted `ReviewRetryPolicy` and
  unit-tested the retry bound and classification (one retry, transient only, never a Stop or a
  cancelled review); the visible retry state is covered by the investigator retry-status test and
  the progress retry/failed-state layout tests; persisted results are covered by the store tests.
- `provider-and-account` (done): linked existing provider unit tests (provider-scoped model catalogs
  and choices; the Codex fallback chain's bounds and classification) and added a guard that a
  fallback leaves the saved model preference unchanged; the visible fallback notice/effective model
  is covered by `InvestigationAvailabilityTests` and the fallback-notice layout test.

### Watcher, settings, and durable data

- `watcher-duty` (done): injected clock/calendar/waiter tests cover on/off-duty scheduling, timezone
  and midnight boundaries, pause, interval-only restart, restored-queue revalidation, persisted
  Skip/Skip-all/Stop removal of pending entries, and explicit Check now while paused. A suspended
  fake review runner proves pause lets the active review finish, drops pending work, and leaves it
  eligible for the next check.
- `watcher-decisions` (done): pure decision matrix plus injected real-loop tests cover the per-check
  cap and next-check deferral, readiness blockers with signature-based duplicate suppression, and
  notify-only duplicate suppression without launching reviews. Fake identity/list/readiness/review
  operations keep the run offline and provider-free.
- `activity-and-digest` (done): fixed events; XCUITest covers distinct Activity day sections
  newest-first, day/outcome/repository filters, new indicators, linked-review routing, the full and
  incremental review context-menu choices (with an isolated valid context pack), digest membership,
  and Mark-as-seen persistence.
- `review-memory` (done): ReviewMemoryTests cover repository boundaries, unattributed legacy entries,
  cross-repository fallback when no local history exists, and tombstone exclusion. An Insights
  XCUITest selects a repository and verifies the visible prompt names that scope and excludes the
  other repository's posted findings.
- `insights` (done): CalibrationReportTests cover numeric totals/breakdowns by provider (including
  Unknown), period, repo, tier and outcome, plus valid empty intervals. XCUITest verifies the period
  and provider controls change the visible report, including restoring legacy records with Unknown.
- `health` (done): HealthCheck tests cover status mapping; fixture XCUITest asserts the visible
  offline healthy result, both repository routes, and re-running the checks.
- `repositories` (partial): repository enable/disable persistence and IDs survive the legacy-store
  migration relaunch test; XCUITest covers required-field validation/Cancel, missing-identity
  guidance, a fixture-seeded offline discovery listing where only the selected new repository is
  added, and editing a repository's display name and confirming the rename (with its identity)
  survives a relaunch.
- `settings-and-about`: XCUITest verifies each pane's content identity, known/unmatched/cleared
  feature search, About menu routing and window reopening, and toggles the General telemetry consent
  and verifies it survives a relaunch. Editing the remaining panes' controls stays open.
- `session-and-debug` / `bug-report`: parse export; assert only enabled interval is recorded,
  failure filtering, omitted prompts/tokens, and redaction of dummy home/email/token values. XCUITest
  toggles the Debug pane's recording switch (state text follows it) and clicks Copy bug report,
  verifying the clipboard holds the composed report with the settings section and redacted home path.
- `storage-migrations` (done): StorageSchema tests verify idempotence and preserve malformed bytes;
  an isolated XCUITest loads a legacy bare repository array, saves it as a versioned envelope,
  checks both repository IDs/state, and relaunches to confirm the upgraded store remains readable.
- `appearance`: five palettes × light/dark; every text size at standard/narrow widths; path depth,
  optional-control visibility, and restore behavior.

Acceptance per batch: exact expected values/IDs, call counts, and persistence assertions; clean
repeatability for stateful cases; screenshots of meaningful transitions. No provider executable
starts in these fake-provider flows.

## Phase 3 — Local integrations and stubbed services

- `worktree-lifecycle`: real temporary repos and local bare remotes; moved origin, four slots,
  fifth allocation, fallback staging, stale/live/foreign lock behavior, release, and cleanup.
  Compare `git worktree list`, lock owners, and directory inventory.
- `notes-sync-and-git`: central/per-repo import/export, tombstones, ledger-only Insights, local
  commit/push, unrelated dirty-file preservation. XCUITest enables the git mirror, reveals the
  export-encryption section, enables encryption and asserts the password field and locked state.
  The archive unit suite rejects wrong passwords without changing local records, verifies readable
  copy bytes while preserving ciphertext, and rejects archive/Git destinations without writing.
  `scripts/ui-tour/notes_archive.py --scenario all` seeds a disposable encrypted archive and checks
  the authenticated/wrong-password sheet states plus the selected-record native save-panel cancel
  path. Reuse existing crypto, tamper, Keychain failure, and plaintext-history tests; do not repeat
  those security assertions in UI tests.
- `reminders` / `notification-routing`: capturing notification client verifies real request
  construction, daily/weekly schedules, cancellation, watcher summary, foreground silence, denied
  status, and simulated activation routing. No real permission prompt in automation.
- `repository-account-and-routing` / `reviewed-fate-badge`: fake adapter asserts routed identity
  and refreshed badge state without credentials.
- `review-thread-actions`: fake adapter asserts reply/resolve payload, routed account, refreshed
  state, and immutable review-time snapshot. Actual GitHub writes remain manual.
- `watcher-menu-bar-and-dock`: fixture-process toggle persistence and app-owned menu item; Dock
  badge checked only with a controlled nonempty/empty queue.
- `crash-reporting`: fake SDK tests payload and consent behavior; actual Sentry nonfatal and crash
  delivery remain manual.

Every integration uses temporary roots and removes only test-owned data. Actual GitHub writes,
notification permission prompts, and Sentry delivery are reported `manual_pending` until performed.

## Phase 4 — Golden screenshots and reporting

Progress: the capture pipeline is in place. `scripts/golden_cases.py` is the curated catalog;
`scripts/capture_golden_snapshots.py` captures through the AXDriver, and
`scripts/promote_ui_golden.py` extracts the `testGolden*` XCUITest group attachments and
promotes reviewed images. `scripts/golden_ui.sh` rebuilds the UI test bundle incrementally and
then runs a single group (`run --group`, `verify --group`; `--no-build` skips the rebuild), so one group can
be re-captured and checked for reproducibility in seconds; `scripts/verify_all.py` runs the static
gates in one command. Signed UI-test builds use Xcode's default DerivedData (not
`Verdi/.derivedData`) because the repository sits under iCloud-synced `~/Documents`, where the
file provider re-adds `FinderInfo` xattrs and codesign rejects the bundle. The fixture honours
`--ui-window-size WxH`, `--ui-appearance light|dark`,
`--ui-palette <name>` and `--ui-text-size <name>` so a baseline is reproducible. Thirty-two
deterministic-input cases across eighteen flows are committed and re-capture within the comparison
tolerance: the dense list, no-results and collapsed controls at 1280×900 light, the narrow list at
1200×760 light, in-progress execution and the watcher digest at 1280×900 light, a stored review's
selected findings, diff, discussion and verification history at 1280×900 light, detail stepping and
the post-confirmation sheet at 1280×900 light, the Friday duty schedule plus the Notes & Findings,
Health, Insights, Review, Repositories and Debug panes in Settings at 1000×800 light, the largest
text size at 1200×760 light, first-run onboarding in its missing and ready states at 860×720 light,
and all five palettes (original, nord, catppuccin, dracula, high-contrast) in both appearances at
1280×900. The reviewed list is deterministic now that the seeded review timestamps are distinct: the
panel regroups reviews through a Dictionary, so equal dates reshuffled the list between launches,
which is what had deferred the review captures. Selection highlighting also became an explicit part
of the capture recipe: the verification-history steps inserted before the Diff capture moved
keyboard focus away from the list, which renders the selected row in its gray unfocused style, so
`testGoldenReview` re-clicks the already-selected row before capturing the diff — restoring the
focused-list state its baseline was promoted against. The full-suite regression pass
(`scripts/check_golden_vs_committed.py`) is what surfaced this; the isolated group re-verify that
promoted the neighbouring baselines had not re-compared the older one.

Every documented flow now has an accounted visual checkpoint. `scripts/golden_cases.py` classifies
flows without their own PNG as **shared** (another baseline already shows the state, with a stated
reason — e.g. severity vocabulary on the selected-findings surface, verdict controls on the
post-confirmation sheet) or **not applicable** (no stable app-window surface — OS banners, native
file panels, transient menus, telemetry, clipboard export, prompt-only or background behavior).
`scripts/collect_golden_checkpoints.py` renders the full per-flow index to
`docs/testing/golden-snapshots/CHECKPOINTS.md` and `verify_all.py` fails if it goes stale;
`scripts/report_gaps.py` shows the checkpoint kind per flow and exits non-zero on unaccounted
flows; `scripts/check_golden_vs_committed.py` re-compares a fresh capture directory against the
committed standard. UI tests enter text fields with a pasteboard-backed XCTest paste helper instead
of per-character `typeText` events; the browsing group now captures the no-results state in
`testGoldenBrowsing`. Its previously committed screenshot showed only the partial query `ui` and a
transient notification, so after two identical captures the no-results baseline was explicitly
replaced. The browsing group now verifies 12/12 reproducible and 12/12 against committed. The
other text-entry UI cases (list filters, restored search, saved-query name, onboarding repository,
and Settings search) use the same helper and pass in a focused seven-test XCUITest run. Settings
export/read/error states and the Since-review delta remain uncaptured (the latter runs a live
merge-base check).

Commit curated PNGs and a manifest under `docs/testing/golden-snapshots/`; keep full execution
galleries under ignored local artifacts or temporary CI artifacts. Initial cases:

- Browsing: normal/narrow dense list, no results, collapsed controls, restored workspace.
- Review: selected findings, posted/verdict states, wrapped fallback warning, Diff, Discussion,
  verification history and saved-run details.
- Execution: active review progress and watcher digest.
- Settings: Friday schedule, Notes & Findings export/read/error, onboarding missing/ready.
- Appearance: all five palettes in both modes and largest text at narrow width.

Capture app-window content at 1280×900 and the constrained layout at 1200×760 (the three-column
split has a minimum wider than 960); Settings at 1000×800. Fix fixture dates,
locale `en_US`, timezone UTC, scale, appearance, and settled animation state. Do not mask content.
Manifest includes test/case IDs, dimensions, scale, OS build, Xcode version, fixture/source revision,
and PNG hash.

On a matching environment, compare decoded RGB pixels without resizing. A pixel differs when any
channel changes by more than 12/255; fail above 0.5% changed pixels. Dimension mismatch fails.
Environment mismatch reports comparison unavailable and cannot count as a visual pass. Produce
baseline/current/difference images and changed-pixel metrics. Baselines update only via an explicit
promotion command after behavior passes; tests never overwrite them.

Test the comparer with identical images, small tolerated color noise, moved controls, clipped text,
dimension mismatch, and environment mismatch. Repeat captures before approving each baseline.

## Phase 5 — Full validation and handoff

After each batch, run its focused unit/fixture/XCUITest/helper checks. At completion run
architecture and feature-flow checks, Python tests, full macOS unit/service suite,
`scripts/test_all.sh --ui` with an unlocked desktop and ad-hoc signing, the separate scripted
fixture accessibility tour, and golden comparison on the recorded environment. `scripts/test_all.sh`
times each phase and appends to the build-time ledger; promote a completed run into
`docs/testing/build-times.json` with `scripts/build_times.py promote --run-id <id>` and compare later
runs with `report` / `check --strict` (see `BUILD_TIMES.md`).

Two environment rules keep the run reproducible:

- UI runs pass `-parallel-testing-enabled NO`. With parallel testing several fixture instances fight
  to activate and macOS reports `Failed to activate application (current state: Running Background)`
  for every test; `test_all.sh` and `golden_ui.sh` pin it.
- The fixture seed is generated by a build phase (the `VerdiTests` and `VerdiUITests`
  post-build scripts) and read from the test bundle. Never read repository files from inside the
  sandboxed `xctest` process: macOS denies it with `Operation not permitted`, which is why the
  fixture-schema test no longer spawns `generate_fixtures.py` at test time. Keep
  `artifacts/ui-tests/` git-ignored.

Preserve failed/cancelled result bundles and galleries. Upload CI evidence for seven days and keep
scenario logs, manifest, and its own screenshots together. Report unavailable native CI desktop
capability explicitly. Update testing and agent guidance with dependency ownership, evidence rules,
golden comparison/promotion, and the ban on production test detection.

Final report links all 48 flows and their four evidence layers, results, screenshots, skips, and
deferred external checks. Live GitHub writes, real-account routing, OS permission/delivery, Sentry
delivery, and real gh/provider onboarding stay deferred until safe mock seams are available; do not
run them against live services to fill this report. It is generated into `docs/testing/VALIDATION_REPORT.md` by
`scripts/validation_report.py` from the coverage mapping and `docs/testing/validation-results.json`,
and `verify_all.py` fails if it is stale.
