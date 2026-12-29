# Fixture coverage and scenario-authoring guide

The test inventory maps 49 documented flows across service assertions, fixture scenarios,
native UI tests, local integrations, and manual checks. Fixture scenarios run only in the separate
fixture binary; every fixture branch in shared sources is
behind `#if FIXTURE_RUNTIME`, and `Fake*`/`Fixture*` files are excluded from
the `Verdi` target in `project.yml` (verify with
`strings Verdi.debug.dylib | grep -c FixtureScenarioRunner` → `0`).

## Coverage (49 flows)

Regenerate with `python3 scripts/fixture_coverage_table.py` (asserts all 49
flows are mapped). Depth, strongest first: **asserted** (in-app assertions +
evidence manifest) → **partial** → **unit** (`VerdiTests`) → **integration**/**manual**
(boundary recipes, never fixture scope) → **open**.

| Flow | Mode | Coverage | By |
| --- | --- | --- | --- |
| `first-run-onboarding` | manual | **partial** | the fixture executable registers the onboarding window with isolated missing, needs-configuration and ready provider/GitHub states (--setup-provider-missing, --setup-provider-needs-configuration, --setup-ready) and --ui-fresh-install clears the disposable profile; XCUITest covers Skip, Done readiness, configured-install bypass, reopening setup, Review Settings deep-linking, copied provider install/sign-in commands, Check again/Advanced model controls, offline repository verification success/failure, and guided clone progress/registration; unit tests cover launch/finish decisions, activation-refresh cooldown, provider setup guides, one-shot Settings pane routing, repository verification command/response parsing, and injected clone process success/failure; all ten onboarding and landing golden states are committed in light and dark appearance, and onboarding A/B plus committed comparisons passed (20/20); live gh/provider readiness remains deferred until safe mock seams exist |
| `browse-repository` | smoke | **partial** | main-smoke asserts per-repository counts, that the same PR number is listed under each repository separately, duplicate numbers across repos, and draft presence; XCUITest switches repository through the query picker and asserts the listing is replaced by the other repository's rows (same numbers, other repository) and opens a known PR to verify its rendered description, commit history and comment belong to it; the golden baseline browsing-narrow-1200-light is committed; resizing the query/results divider remains a manual layout check |
| `pagination-and-search` | fixture | **partial** | PRResultPager unit tests append a later page, keep the existing rows and reject duplicates; GitHubRESTServiceTests assert the page parameter and the next-page token; XCUITest loads the seeded second page (5 -> 8 rows, no repeats) and filters Reviewed PRs and Activity by text then clears; golden baselines browsing-dense-1280-light and browsing-no-results-1280-light are committed |
| `saved-query-lifecycle` | fixture | **asserted** | saved-query-lifecycle |
| `involvement-and-drafts` | fixture | **asserted** | involvement-and-drafts |
| `optional-team-and-prefix` | fixture | **partial** | GitHubTeamReviewFilter matches an org-qualified request exactly, so same-named teams in different organisations stay distinct (unit-tested and asserted by involvement-and-drafts); TeamFilterLabel qualifies duplicate names in the picker; effectiveOptionalFilters is unit-tested so a hidden team/prefix filter ignores its constraint and re-enabling restores the saved values; an XCUITest switches the query editor's Involvement to Team, opens the requested-team picker, selects an injected team and verifies the choice is marked |
| `row-badges-and-overlap` | fixture | **asserted** | investigation-smoke overlap + detail reviews |
| `navigation` | smoke | **asserted** | XCUITests open every primary destination, exercise query-control collapse, and restore both list and detail columns through Back/Forward history; golden baseline browsing-collapsed-controls-1280-light is committed |
| `workspace-restoration` | fixture | **partial** | BrowsingRestorationTests cover the stored-destination fallback matrix (a removed saved query or disabled repository falls back to All PRs; a removed review falls back to the Reviewed PRs list; hidden/empty sections, inactive in-progress and disabled Activity fall back safely); the BrowsingStateStore round-trip test covers destination and query-draft persistence; the window chrome no longer rides on macOS scene restoration: WindowStateStore round-trips the persisted split visibility, query-panel collapse and per-query PR search/repository filters, defaults when the payload is absent or invalid, and an XCUITest relaunches to assert the PR search filter and the collapsed query panel return; split column widths keep the AppKit autosave bridge |
| `reminders` | integration | **partial** | NotificationManagerTests assert request construction; real OS permission/display is deferred until it can be exercised through mocks |
| `provider-and-account` | fixture | **unit** | PRReviewProvider tests cover provider-scoped model catalogs/choices and the Codex model-fallback chain (bounds, source labels, auth/quota excluded, saved preference unchanged); the visible fallback notice and effective model are covered by InvestigationAvailabilityTests and the fallback-notice layout test in ArchitectureDesignTests |
| `worktree-lifecycle` | integration | **integration** | ReviewWorktreePoolTests use disposable local bare remotes to assert four-slot capacity, fifth-request refusal, release/reuse, dirty-slot preservation, cleanup, migration aliases and stale-lock ownership |
| `review-context` | fixture | **asserted** | provider-smoke |
| `tiers-models-and-budgets` | fixture | **asserted** | provider-smoke tier plan |
| `manual-readiness` | fixture | **asserted** | provider-smoke readiness |
| `preset-lifecycle` | fixture | **asserted** | review-presets; the Review settings pane with the Balanced preset summary and configuration picker is baselined as settings-review-1000-light |
| `batch-and-progress` | fixture | **unit** | BatchReviewQueue tests assert queue totals, outcomeSummary composition, finished state and clearFinished retention, and the progress panel's status text (pending/running/finished) now lives on the queue and is unit-tested; the scheduler is driven through an injected review runner to assert the app-wide ceiling, a lower per-repository cap, cancel stopping new reviews, Stop cancelling only the running review's process, and gate outcomes mapping to skip reasons; the panel carries identifiers and the golden baseline execution-progress-1280-light is committed |
| `consolidation-and-retry` | fixture | **unit** | ReviewMerger/SemanticDeduplicator tests cover consolidation; ReviewRetryPolicy unit tests pin the one-retry bound and its classification (transient only, never a Stop or a cancelled review); the visible retry state is covered by InvestigationAvailabilityTests (Retrying with …) and the progress retry/failed-state layout tests; posted/verdict persistence is covered by the store tests |
| `repository-account-and-routing` | integration | **integration** | needs gh accounts |
| `severity-words` | fixture | **partial** | SeverityScheme unit tests cover label/levels/parse/heading for standard, Copilot and custom words, and posting coordinator tests assert repository-specific wording; XCUITest changes Demo B from Copilot to Standard and asserts the findings-list chips, section headers, and new diff-comment severity picker use Critical rather than High; end-to-end saving and posting a new diff comment remains outside the offline fixture surface |
| `review-reading` | smoke | **asserted** | investigation-smoke validates stored prose; XCUITest asserts saved metadata, finding filters, rendered review notes and return to the diff; golden baselines review-selected-findings-1280-light, review-diff-1280-light and review-discussion-1280-light are committed and reproducible now that the seeded review timestamps are distinct |
| `finding-editing` | fixture | **asserted** | finding-editing |
| `finding-keyboard-actions` | smoke | **partial** | FindingKeyboard unit tests cover the ring (empty list, both ends clamp, a deleted current) and the edit-focus gate (FindingKeyboard.shouldHandle ignores Return/Space/letters/delete while a comment editor is open); XCUITest keeps the repeated arrow/J/K + Space selection regression and the finding-editor case asserts Return adds a newline and Escape leaves the finding untouched (conditionally skipped when macOS leaves the fixture app inactive for keyboard input; the foreground UI tour covers that case) |
| `posting-and-fallback` | fixture | **partial** | ReviewPostingSelection unit tests pin the view-level rules: only chosen, not-yet-posted findings are sent, only the ids the coordinator reported posted become applied, and a failed post keeps the selection retryable; ReviewPostingCoordinator tests drive the grouped review, the one-by-one fallback when it is refused, the 422 inline-to-general re-post, and post-failure reporting through an injected transport; finding-editing covers the fake post; the post-confirmation sheet with verdict controls is baselined as review-post-confirmation-1280-light; live gh/REST writes are deferred until a mock transport seam is available |
| `verdict-actions` | fixture | **partial** | XCUITest covers verdict choices/cancel while retaining selection; ReviewPostingTests cover author eligibility (canApprove) and the payload event for each verdict; ReviewPostingCoordinatorTests capture the chosen verdict (approve/request-changes) in the posted review; a store test persists posted ids plus the verdict and survives reload |
| `investigation-and-resume` | fixture | **asserted** | investigation-smoke; the golden baseline review-verification-history-1280-light is committed |
| `incremental-and-history` | fixture | **partial** | DeltaDiff unit tests cover size/files/old-line ranges, the since-review range and the read-only compare merge-base check, and a real-git test proves a worktree delta requires the reviewed commit to be an ancestor and rejects a rebased history; the no-new-commits gate, the composer's statuses and the persisted finding outcomes/carried ids are unit-tested; the end-to-end provider-driven re-review stays integration/manual |
| `reviewed-fate-badge` | integration | **integration** | parseFate states, isSettled, the hourly/force skip rule and the fate filter are unit-tested; the refresher is driven through an injected fetcher to assert it asks only eligible PRs, shares one fetch per PR, updates every saved review of that PR, and leaves settled fates and the saved review untouched; real gh fetching is deferred until the app's fetch boundary can be tested through mocks |
| `row-actions` | smoke | **partial** | XCUITest checks single-click detail selection, double-click detail opening, the named View Details / Open in Browser / Copy PR Number context actions (without activating browser or review), and that copy-number only changes the disposable clipboard; starting the context review action stays manual |
| `detail-stepping` | smoke | **partial** | XCUITest verifies filtered All-PRs stepping and boundaries, Reviewed PRs stepping with disabled ends, Activity stepping in newest-first order, and the single in-progress review exposing no Previous/Next controls; the reviewed-list step position (2 of 6 with PR #2 selected) is baselined as detail-stepping-1280-light |
| `review-memory` | fixture | **asserted** | ReviewMemoryTests cover per-repository prompt boundaries, unattributed legacy records, cross-repository fallback when no local history exists, and tombstone exclusion; an Insights XCUITest selects Demo A and verifies the visible prompt names fixture/repo-a and counts only its four posted findings instead of aggregating across repositories |
| `watcher-decisions` | fixture | **asserted** | involvement-and-drafts cover pure decision gates; PRWatcherEnvironmentTests inject identity, listing, readiness and review results to drive the real check loop without gh/provider processes, asserting the per-check cap and next-check deferral, readiness-blocker reporting only when its signature changes, and notify-only duplicate suppression without starting reviews |
| `watcher-duty` | fixture | **asserted** | XCUITest persists Friday-only schedule; PRWatcherEnvironmentTests drive the real loop with an injected clock, calendar, waiter, preference suite and repository list — on/off-duty checks, next-check scheduling (including timezone and midnight boundaries), pause holding the queue, interval-only restart not re-checking, restored-queue revalidation, Skip/Skip-all/Stop queue clearing with persisted snapshots, explicit check while paused without resuming polling, and a suspended review runner proving the active review finishes while queued work is retried on the next check; the golden baseline settings-watch-friday-1000-light is committed |
| `activity-and-digest` | fixture | **asserted** | WatcherDigestTests cover grouping, recency, deduplication and journal persistence; XCUITest builds a ui-smoke fixture of six dated events and asserts Activity kind and repository filters, opening a linked review, mark-as-seen persistence, and the Last 24 h digest sheet's five groups and dismissal; isolated XCUITests assert distinct day sections newest-first and that a journal row offers full review plus incremental review when a valid saved context pack exists; the golden baseline execution-watcher-digest is committed |
| `notification-routing` | integration | **partial** | NotificationManagerTests assert routing, authorization and cancellation; real OS delivery is deferred until a mockable permission/delivery seam is available |
| `watcher-menu-bar-and-dock` | integration | **integration** | needs menu bar + Dock |
| `notes-lifecycle` | fixture | **asserted** | notes-lifecycle |
| `notes-sync-and-git` | integration | **partial** | local Git commit integration tests prove unrelated dirty files stay out, and a disposable bare remote proves the commit-and-push path publishes the notes commit while a no-change run pushes nothing; EncryptedGitArchiveTests reject wrong passwords without changing local records, verify readable-copy bytes while preserving ciphertext, and reject archive/Git destinations without writing; XCUITest reaches the encryption controls, while scripts/ui-tour/notes_archive.py drives valid/wrong-password sheets, lists authenticated records, and opens then cancels the native save panel |
| `insights` | fixture | **asserted** | CalibrationReportTests assert totals, rates, tiers, repositories, incremental outcomes, provider filters and valid zero/empty values for an empty interval; XCUITest switches from an empty recent period to All time, filters out legacy records under a specific provider, restores them under Unknown provider, and returns to the empty recent range; the golden baseline settings-insights-1000-light is committed |
| `health` | fixture | **asserted** | HealthCheck tests cover status mapping and details; the Health pane XCUITest asserts the fixture's healthy offline result and both repository-routing entries and runs checks again; the golden baseline settings-health-1000-light is committed |
| `repositories` | fixture | **partial** | repository discovery tests; the Settings Repositories pane with both fixture repositories' enabled state and app-default routing is baselined as settings-repositories-1000-light; XCUITest covers required-field validation/Cancel, missing-identity guidance, a fixture-seeded offline team listing where Select all new adds only the unconfigured candidate, editing a repository's display name and confirming the rename (with its identity) survives a relaunch, and the storage-migration edit that persists the enabled state without losing IDs |
| `appearance` | fixture | **partial** | XCUITest asserts all palettes and text sizes with screenshots and restores the palette; the fixture default text size is restored by the next launch because the largest size pushes the picker's menu out of view; golden baselines appearance-<palette>-<light|dark> for all five palettes and appearance-text-extralarge-narrow are committed (original, nord, catppuccin, dracula, high-contrast) |
| `settings-and-about` | smoke | **partial** | XCUITest opens every settings pane, About, and exercises feature search; it toggles General telemetry consent across relaunch; the golden baseline settings-notes-1000-light is committed; editing the remaining panes' controls stays open |
| `session-and-debug` | fixture | **partial** | SessionRecorderTests and CommandLogTests; the Debug pane's presentation (recording toggle, JSONL/text/bug-report export and session statistics) is baselined as settings-debug-1000-light; an XCUITest toggles the session-recording switch in the pane and asserts the enabled/disabled state text follows it |
| `crash-reporting` | manual | **partial** | TelemetryConsentTests exercise an injected SDK and sanitized reporting; external Sentry delivery is deferred until a mock sink can capture delivery |
| `bug-report` | fixture | **partial** | BugReportTests assert report sections, retained repository/PR context, and redaction; an XCUITest clicks Copy bug report in the Debug pane and verifies the clipboard holds the composed report with the settings section and the home path redacted |
| `review-thread-actions` | integration | **integration** | needs gh writes |
| `storage-migrations` | fixture | **asserted** | StorageSchema tests cover legacy envelopes, idempotence and malformed payload preservation; a fixture XCUITest rewrites the repository store to a legacy bare payload, confirms both IDs load, triggers a save, asserts schemaVersion 1 and both IDs remain, then relaunches and verifies the saved state |
| `command-line-tool` | fixture | **unit** | CLICommandTests cover argument parsing, every command against in-memory stores and fakes (pasted links queued through the clipboard review plan with per-link outcomes, --again and --preset, prs review states and a failing repository, repos add verification and duplicate refusal, status), and the socket round trip with 0600 permissions, live and stale socket files and protocol mismatch; an offline run of the fixture app with --cli-socket drove version, repos, prs, review and status with the bundled tool; the production auto-launch is not exercised, because it would open the developer's real app |

Native XCUITests supplement this fixture-only table. They directly assert filtered-list detail
stepping and its boundary buttons, PR row copy/detail actions, review verdict choice cancellation,
verification-history scroll and saved-run details, watcher duty-day persistence after relaunch,
restoration of a newly created saved query after relaunch, and all five appearance palettes plus
all four text sizes. Navigation coverage opens every primary destination and proves that Back and
Forward restore the middle list and right-hand detail together. Their screenshot attachments are
exported from XCUITest result bundles into separate local galleries. Saved-review coverage also
checks stored metadata, severity filtering, and the readable review-notes sheet.


## Scenarios

| Scenario | Flows asserted | Manifest |
| --- | --- | --- |
| `main-smoke` | fake notification identity and exact PR-list counts, cross-repository number collisions, and draft presence; no screen navigation | `evidence-manifests/main-smoke.json` |
| `provider-smoke` | fake review, readiness, delta | `evidence-manifests/provider-smoke.json` |
| `saved-query-lifecycle` | create/edit/revert/reopen/delete | `evidence-manifests/saved-query-lifecycle.json` |
| `involvement-and-drafts` | Any/Needs me/Mine sets, drafts, teams, watcher gates | `evidence-manifests/involvement-and-drafts.json` |
| `finding-editing` | parse, select/edit/reject, fake post | `evidence-manifests/finding-editing.json` |
| `notes-lifecycle` | CRUD, disable, tombstone, prompt scope | `evidence-manifests/notes-lifecycle.json` |
| `review-presets` | built-ins, custom CRUD, delete refusal | `evidence-manifests/review-presets.json` |
| `investigation-smoke` | verdict save/resume, delta, prose, overlap, reviews | `evidence-manifests/investigation-smoke.json` |

Run one locally:

```sh
python3 scripts/generate_fixtures.py --output-dir artifacts/fixtures/<scenario> --scenario <scenario>
cd Verdi
./build/Build/Products/Debug/VerdiFixture.app/Contents/MacOS/VerdiFixture \
  --ui-fixture <scenario> --ui-fixture-root ../artifacts/fixtures \
  --ui-evidence ../artifacts/ui-tour/operations-<scenario>.jsonl
python3 scripts/validate_fixture_evidence.py --evidence artifacts/ui-tour/operations-<scenario>.jsonl \
  --scenario-checks --manifest docs/testing/evidence-manifests/<scenario>.json
```

## Authoring a new scenario

1. **Generator first** (`scripts/generate_fixtures.py`): add the JSON the flow needs.
   Seeds must decode through the real stores — dates are seconds since
   2001-01-01 (Swift's default codec), enum cases use app raw values
   (`"Open"`, `"Needs me"`), `SavedQuery` needs the `{"github": {"_0": …}}`
   wrapper, and non-optional `ReviewedPR` fields (`id`,
   `postedRecommendationIds`) are required despite their defaults.
2. **Fake serving it** (`Services/Fake*.swift`, fixture target only): map the new
   JSON into the existing model types. Never invent model shapes.
3. **Scenario method** (`Services/FixtureScenarios.swift`, fixture target only):
   drive the real stores/services, `assert` behaviour, record
   `FixtureEvidence` ops, screenshot state changes. Lifecycles that mutate a
   store the running app also owns (saved queries) must copy seeds to a scratch
   file — see `IsolatedFileStorage` in `runSavedQueryLifecycle`. Clean up
   everything the scenario creates.
4. **Validator** (`scripts/validate_fixture_evidence.py`): add the scenario's ops
   to `REQUIRED_OPS`, then `python3 scripts/evidence_manifest.py generate` to
   refresh the committed manifests.
5. **CI** (`.github/workflows/fixture-tests.yml`): add the scenario to the matrix
   list. One line; generate/run/validate/upload are shared.
6. **Docs**: extend the `COVERAGE` map in `scripts/fixture_coverage_table.py` and
   re-paste the table above.

Rules that keep the deal with production code:

- No `#if`-free fixture checks in shared sources. New fixture behaviour goes in
  `Fixture*`/`Fake*` files (excluded from the prod target) or behind
  `#if FIXTURE_RUNTIME`.
- Scenarios never write outside the fixture root. `ReviewedPRStore` paths are
  real Application Support — persist investigation-sized artefacts with the
  `Codable` round-trip under the fixture root instead (see
  `runInvestigationSmoke`).
- Seeds are a contract: if a scenario cannot load them, fix the generator, not
  the assertions. The `FixtureSchemaTests` unit suite pins the shapes inline.

## AX click-driving (local only)

`scripts/ui-tour/fixture_ax_check.py` attaches `AXDriver` to a held fixture app
(`--ui-fixture-hold`), checks window geometry, tree size and PR-row exposure,
and writes `artifacts/ui-tour/ax-check-<scenario>.json`. Exit codes: 0 pass, 1
fail, 2 blocked (locked screen, headless session, missing Accessibility
permission). CI never runs it. Extend per-flow with `assert-present` selectors;
the authoring rules above apply — selectors must describe real accessibility,
never test-only identifiers.
