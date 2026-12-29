# Feature walkthrough and screenshot plan

For the Swift architecture branch, phase evidence and the focused manual checklist are in
[`../ARCHITECTURE_AUDIT.md`](../ARCHITECTURE_AUDIT.md). Architecture, boundary and hosted sheet
tests supplement the flow plan; they do not replace live account/provider validation.

## Deliverable now

`FEATURES.md` is the requirements source. `scripts/feature_flows.py` recursively walks its heading and nested-feature hierarchy (or directories of `FEATURES*.md` files) and joins it to the reviewed recipes in `flow-recipes.json`.

Run from the repository root:

```sh
python3 scripts/feature_flows.py
python3 scripts/feature_flows.py --check
python3 -B -m unittest discover -s scripts/tests -v
```

Outputs:

- [generated/FLOWS.md](generated/FLOWS.md): readable inventory, source locations, execution steps, expected outcomes, evidence and cleanup.
- [generated/flows.json](generated/flows.json): the same plan plus the complete feature tree, stable feature IDs and source hashes, for an executor to consume.

All 110 current features map to 48 flow recipes with 171 base screenshot checkpoints. Loops in recipes (each palette, severity scheme, list, error case, etc.) must be expanded into distinct cases by the executor; 171 is not the final screenshot count. These are planning mappings, not passing tests or complete branch coverage.

The extractor makes no model calls and needs no Xcode build. It does not infer clickable controls from prose. The recipes are deliberately authored: a feature list alone cannot specify correct selectors, fixture state or expected API calls. New features appear as `needs_flow`; missing/renamed or ambiguous recipe references fail validation. Changes to the reviewed catalog hash also fail `--check` so changed requirements cannot silently inherit an old plan. After reviewing the changes, update the recipes and the `reviewed_sources` hash (`shasum -a 256 FEATURES.md`) and regenerate.

## Execution design

### Isolated smoke execution

`scripts/test_all.sh --ui` runs the native `VerdiUITests` scheme against the separate
`VerdiFixtureApp` executable. Demo stores are generated during the test build, bundled
with the UI tests and copied into a fresh temporary folder per test. Credentials are fake;
smoke tests never require the user's Keychain. Ad hoc signing (`CODE_SIGN_IDENTITY=-`) lets
macOS launch the UI runner without a developer certificate or signing Keychain access.

Launch the app, accessibility driver and UI runner from an execution context with access to the
unlocked macOS desktop. A restricted shell can reject Launch Services or abort AppKit during
registration before the app's window is created. Confirm the launch context and crash stack before
reporting a product crash. Use fresh temporary derived data if an old test bundle cannot be
replaced. The primary-destination test asserts that the In progress heading is below Back/Forward
and keeps a screenshot after that assertion passes.

The findings regression selects one row, then repeats Down/Space, Up/Space, J/Space and K/Space
three times, asserting selected counts of 2, 1, 0 and 1. The scripted reviewed-PR walkthrough
captures each focused row and checks CPU recovery after the flow. These steps exposed both an
automatic-scroll layout loop and a keyboard callback overwriting newer selections. Do not replace
them with an assertion that the findings screen merely opens. Offline fixtures include cached
diffs and saved discussion; semantic model passes are disabled in fixture startup.

Saved-review coverage also edits a finding with navigation letters, cancels and saves drafts,
and cancels deletion. Discussion coverage toggles People and Bots, checks the empty filter
state, and scrolls while keeping Done reachable. Verification fixtures contain eight archived
runs with completed, failed and stopped outcomes, plus long evidence for confirmed, refuted
and unresolved claims. Native tests open saved run details, return to history, and assert that
its scrollbar moves. The accessibility tour expands verdicts through the native accessibility
action and verifies independent evidence and history scrolling. XCTest's simulated disclosure
click was unreliable on this macOS version, so that interaction belongs in the accessibility
layer rather than a guessed coordinate assertion. These recorded runs never invoke a provider
or the Git mirror.

The watcher UI test changes duty days to Friday only, terminates the fixture app, relaunches it
with the fixture-only preference reset disabled, and verifies Friday remains selected. Normal test
launches still clear the fixture app's own preference domain for isolation; this relaunch path
uses only that disposable fixture identity and never reads or writes Verdi preferences.
The saved-query UI test also relaunches after creating and selecting a query, then checks that the
same query and its controls are restored from the fixture's persisted browsing state.
Detail stepping is asserted against a two-row filtered PR list in both directions, including disabled
Previous/Next controls at the filtered boundaries. Reviewed PR, In progress and Activity list
stepping still need explicit checks. The watcher persistence case proves a Friday-only schedule
survives relaunch; other duty-day combinations and off-duty decisions still need explicit checks.
Saved-query restoration covers one part of workspace restore; split widths, filters, hidden sidebar,
and deleted-destination fallback remain open.
Appearance coverage drives all five palette choices and all four text-size choices, checks the
selected values and palette descriptions, and attaches a named screenshot for every state before
restoring fixture defaults. Each palette still needs comparison under both macOS light and dark
appearances before this flow can be marked complete.

XCUITests should assert the state reached after each important interaction and attach a named
screenshot at that state with `XCTAttachment`. Export a result bundle into a browsable local
gallery with:

```sh
python3 scripts/ui-tour/export-gallery.py /path/to/VerdiUITests.xcresult \
  --output-dir /path/to/ui-screenshot-gallery
open /path/to/ui-screenshot-gallery/index.html
```

Keep screenshot names stable and descriptive so later runs can be compared by test and state.
The gallery is execution evidence for the screens reached by the tests; it does not claim that
unvisited features or unasserted behavior passed. The broad accessibility tour remains a
separate layer and should capture meaningful transitions and report expected versus observed UI.

For an accessibility walkthrough, build the fixture target and run:

```sh
python3 scripts/ui-tour/run.py --fixture --foreground \
  --app /path/to/Build/Products/Debug/VerdiFixture.app
```

`--fixture` rejects production applications and creates isolated demo stores. Keep deliberate
live account tours separate; `--attach` against the production app can exercise real account
and Keychain behavior and is not the default smoke-test command. No test detection is added
to production startup or views.

Use an accessibility smoke runner for the fast tour, driving one app process by accessibility identifier, role and label. Reuse the current build when its source fingerprint matches; rebuild only when app code changes. Keep XCUITest as an independent regression layer, especially for window lifecycle and OS interaction failures. Keep existing unit/service tests for behavior that UI screenshots cannot prove.

For the Settings subset without taking focus, run `python3 scripts/ui-tour/settings.py`.
It launches only the fixture app with disposable stores, uses AX actions and app-rendered
screenshots, and checks that the fixture remains inactive after each operation. It sends no
keyboard/mouse events. Evidence and an HTML gallery are written to a unique temporary directory.
Exit 2 means the supported subset passed with explicit gaps; it does not imply full UI or golden
validation. Search/text input, popup selection and relaunch persistence remain outside this subset.

Recipes have four modes:

| Mode | Environment | What counts as evidence |
| --- | --- | --- |
| `smoke` | Open app with known demo data | Actions, changed UI state and screenshots |
| `fixture` | Isolated stores, fake providers/services and controllable clock | UI evidence plus store, request, process or decision assertions |
| `integration` | Disposable local repos, notification test account or explicit test services | Actual boundary behavior and logs, with UI evidence where relevant |
| `manual` | Controlled telemetry/crash test environment | Explicitly recorded manual result and report IDs |

Many features have several layers. For example, a screenshot can show the pause control; proving off-duty days spend nothing requires a fake clock and an assertion that no provider was launched. A pane opening never counts as its contained features passing. The fast tour runs the `smoke` recipes first; complete validation requires the other modes and their prerequisites.

## Implementation packets for later models

Execute these in order. Each packet has a bounded outcome and an acceptance check; no new architecture decision should be needed to start it. This document is the handoff, not an instruction to execute these packets during the planning step.

### 1. Reliable app ownership and accessibility driver

Scope: new `scripts/ui-tour/` driver and narrowly scoped accessibility identifiers in views.

- Acquire a single-run lock. Detect XCUITest or another UI run targeting Verdi and refuse a conflicting run; do not kill unrelated builds or user processes.
- Attach to one PID and resolve the main window by identity. Track exactly which process/windows the runner creates. Launch at most once if needed; report launch/permission failures explicitly.
- Implement bounded `find`, `click`, `type`, `select`, `scroll`, `wait-for`, `assert-present`, `assert-value` and window-only screenshot operations. Prefer Accessibility actions to coordinates. Report ambiguity instead of silently selecting the first match.
- Capture an accessibility tree on failure. Use bounded polling for a concrete state rather than long fixed sleeps. Cancellation writes a partial report and cleans up only owned resources.
- Name icon-only controls consistently. Verify the actual accessibility role for About search and palette credits: previous XCUITest selectors are still failing there, and their guessed roles are not reliable evidence.

Acceptance: open Settings and return to All PRs repeatedly in one session, capture one readable window screenshot, and report missing/ambiguous controls as failures. No concurrent runner may fight for the app. Record elapsed time so the speed improvement is measured.

### 2. Read-only smoke executor and HTML gallery

Depends on packet 1. Scope: driver orchestration, smoke recipes, report rendering; no paid actions.

- Consume the generated plan. Implement named handlers for the five smoke recipes: `browse-repository`, `navigation`, `review-reading`, `row-actions`, `settings-and-about`.
- Expand per-pane/per-tab/per-case loops to explicit step IDs. Bind handlers to stable IDs; natural-language recipes are specifications, not executable shell commands.
- Check prerequisites before actions. Missing review/detail data is `blocked`, never `passed`. Preserve the selected repository, filters, window size and clipboard where altered.
- Capture before/after meaningful transitions and on failure; record the actual assertion, observed value and screenshot path for each step. Capture only Verdi windows. Scroll long panes and capture each relevant region.
- Generate a local HTML gallery and Markdown report grouped recursively by feature, linking shared flows without executing them twice. Include all 110 features, including unimplemented/blocked ones.

Acceptance: a single command runs the smoke subset against demo data, produces actual PNGs and a complete report, and exits nonzero for failed/blocked requested flows. Capture elapsed build, launch and flow times separately. Complete the tour on the local machine before marking it ready.

### Confidence explanation responsiveness

Open Recommendations on a reviewed PR with findings, then run
`python3 scripts/ui-tour/confidence.py --cycles 20 --output /private/tmp/verdi-confidence-results.json`.
This checks that there is one posting control, repeatedly opens and dismisses confidence
explanations by button and Escape, verifies only one popover appears, and navigates to Diff
with an explanation open before returning to Recommendations. It records CPU/memory samples
and sanitized pass/fail results. The test attaches to the running app and does not post or
edit findings. It needs Accessibility permission and the foreground for Escape.

The general tour also samples CPU after it stops sending UI actions. A sustained CPU burst
during navigation is retained in the report; it fails the responsiveness check if the app
does not return below 20% CPU for three consecutive samples within 15 seconds of idle time.
Memory and thread-count limits remain independent checks. Keep failed attempt reports when
rerunning a phase after a repair, and run the remaining phases even if one phase fails.

### Dedicated external-comment tour

Run `python3 scripts/ui-tour/run.py --only comments` in the background against a reviewed PR prepared with human and bot inline comments, a reply, and (for resolved-thread coverage) a resolved thread. The phase checks that line-addressed comments have their own diff rows, bot identity is badged, the Bots filter hides and restores bot comments, the resolved row starts collapsed and expands, every line-addressed diff thread is also listed in Discussion, and the named “Open in diff” action returns to that thread's file and line. It uses accessibility identifiers and named actions only; it never posts, replies, resolves, or changes thread state. Missing resolved or line-addressable fixture content is reported as a skipped subcheck; missing required bot/human conversation content remains a failure.

### 3. Demo state and service fixtures

Depends on packet 2. Scope: the separate fixture application target and isolated stores. Production
code must never detect XCTest or change startup/views when tests run. Unit and integration suites
link the shared framework without a production application host.

- Use a dedicated Application Support root and preference suite. Never replace user stores to install fixtures.
- Disable automatic watcher startup, real notifications, telemetry and paid CLI providers in demo mode. Supply deterministic fake GitHub responses and a fake streaming review executable; ensure all network and process launch routes honor this mode.
- Supply two repositories, known identity/team memberships, multiple pages of PRs, all badge states, review histories, cached diffs, verdicts, activities, notes and usage data.
- Supply error fixtures, controllable clock and disposable git repos for deeper tests. Capture provider/posting call counts as structured evidence.
- A reset restores only the demo root. Test bootstrap and cleanup need regression checks because their isolation matters.

Acceptance: demo mode can run offline; no real provider, git push or GitHub write is reachable. Confirm fixture reset leaves user data untouched. Screenshots contain only invented project/person names and can be used as examples.

### 4. Implement the fixture flows in batches

Depends on packet 3. Follow the detailed recipes in `generated/FLOWS.md`; implement and run one batch before starting the next.

1. Browsing and presentation: `pagination-and-search`, `saved-query-lifecycle`, `involvement-and-drafts`, `optional-team-and-prefix`, `row-badges-and-overlap`, `repositories`, `appearance`.
2. Reading and decisions: `manual-readiness`, `severity-words`, `finding-editing`, `incremental-and-history`, `activity-and-digest`.
3. Review execution and costs: `provider-and-account`, `review-context`, `tiers-models-and-budgets`, `preset-lifecycle`, `batch-and-progress`, `consolidation-and-retry`, `posting-and-fallback`, `investigation-and-resume`.
4. Watcher and durable state: `review-memory`, `watcher-decisions`, `watcher-duty`, `notes-lifecycle`, `insights`, `health`, `session-and-debug`, `bug-report`, `storage-migrations`.

Acceptance per batch: every variant has expected-vs-actual assertions, screenshots where the behavior is visible, required nonvisual evidence, cleanup and an actual result. Run twice to check reset/repeatability. Export relevant unit-test results for rules already covered there; link them rather than treating a UI image as proof.

### 5. Boundary tests and approved examples

Depends on packet 4. Integration recipes: `reminders`, `worktree-lifecycle`, `notification-routing`, `notes-sync-and-git`. Manual recipe: `crash-reporting`.

- Run git operations only on disposable local repos/local bare remotes. OS notification scenarios need a test session with the right permission state.
- Keep crash/telemetry cases outside the quick tour. Report them as pending until the controlled manual test has actually run.
- Select successful demo screenshots for examples. Review image contents and captions; live account screenshots stay local until reviewed. Do not turn failing/blocked states into success examples.
- Save an example manifest with feature/flow/case ID, action, expected/actual result, source revision, app version, palette, text size, window size and screenshot hash. Keep failures useful as diagnostics but out of the success gallery.

Acceptance: the final report accounts for every requested flow and every feature, with `passed`, `failed`, `blocked`, `not_implemented`, `manual_pending` or `not_run`. No unresolved state is counted as a pass. Approved examples are traceable to real executions.

## Artifact and command contract for the executor

Implemented accessibility-tour commands:

```sh
python3 scripts/ui-tour/run.py --fixture \
  --app /path/to/Build/Products/Debug/VerdiFixture.app
python3 scripts/ui-tour/run.py --fixture --only reviewed,reviewed-diff \
  --app /path/to/Build/Products/Debug/VerdiFixture.app
```

Each run gets `artifacts/ui-tour/RUN_ID/` containing `results.json`, `index.html`, screenshot files
and runtime profile samples. The gallery groups screenshots with the named checks, links the full
manifest, and shows skipped checks. The manifest records the source revision, app identity/version,
fixture mode, macOS version, screenshot dimensions and PNG SHA-256 checksums. Evidence is written
after each check so interrupted runs remain readable. Matrix cases should use variant folders, for
example `screenshots/appearance/dracula-dark/01.png`, so captures never overwrite each other.

`results.json` should carry run/app/source identity, fixture version, timings and per-flow/case/step status, assertion, expected, actual, screenshots, errors and cleanup result. A screenshot failure fails its checkpoint even if the UI assertion passed. A requested prerequisite failure makes the flow blocked; a missing handler is not implemented. A global launch failure leaves later steps not run with the same recorded cause.

Resume only a matching build/fixture/plan fingerprint; reset a flow's preconditions before rerunning it. Do not carry successful step states across changed recipes. Default screenshots and diagnostic dumps are local artifacts, excluded from git; promote only reviewed demo examples deliberately.
