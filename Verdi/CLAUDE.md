# Verdi

The app is called **Verdi** and builds as `Verdi.app`. Its bundle identifier is `com.verdi.app`,
Swift module, Xcode project, targets and schemes use Verdi names. At first launch, the app copies
UserDefaults, Application Support data and Keychain credentials from the previous WorkSummary
identity, keeps the old data in place, and recognizes old `WorkSummary` worktree locks.

A macOS app for AI-powered GitHub pull request reviews.

## Quick Start / Agent Onboarding

### Build & Run (Local Development)

```bash
# 1. Open the project in Xcode
open Verdi/Verdi.xcodeproj

# 2. Build & run from Xcode (⌘R)
#    - Target: Verdi (scheme "Verdi")
#    - Destination: My Mac (macOS)
#    - Code signing: disabled (already configured — no Apple cert needed)

# OR build from CLI
xcodebuild -project Verdi/Verdi.xcodeproj \
  -scheme Verdi \
  -destination 'platform=macOS' \
  -derivedDataPath Verdi/.derivedData \
  CODE_SIGNING_ALLOWED=NO build

# 3. Launch the built app
open Verdi/.derivedData/Build/Products/Debug/Verdi.app
```

### Project Overview

**Verdi** is a native macOS front end for reviewing GitHub pull requests with coding agents (Claude Code by default, Codex CLI or a custom command as alternatives). It browses PRs across your repositories, runs the review, and presents the result as a diff with findings on their lines, which you can accept, edit, reject, add to, and post back to GitHub.

**What Sets It Apart:**
- **Reviews run against a local checkout.** The PR is checked out into a pooled git worktree of your clone, the diff and changed files are read once by the app and handed to every agent, and agents are told not to fetch anything from GitHub again.
- **Choose review depth.** Quick and Balanced use one agent, Deep two grouped agents, Exhaustive four grouped agents; custom Auto configurations can still scale by PR size. PRs above the team's split line are only reviewed after you confirm.
- **You see what it costs.** Every review streams its activity live and reports cost, tokens, turns, and the model each agent used. A Stop button ends a review at any point.
- **Findings are consolidated.** Parallel agents' findings are deduplicated heuristically and then, unless you switch the pass off, checked once more by a small model, so the review you read has no repeats.
- **The basis of every review is yours to set, per repository.** Reviewer rules, guidance files pasted from the repository at the merge base, the words findings are labelled with (standard, Copilot style or custom), and which Claude Code configuration, and so which account, pays. Each review logs what it rested on.
- **It watches for you, quietly.** A poller finds the PRs where your review is requested, by name or through the teams you pick, reviews the ones that are ready with the configuration you choose for it, flags the ones that are not with a note you can send to the author, and sends one summary notification per check.

### Requirements

- macOS 14.0+
- Xcode with Swift 6 language mode (all targets use it). Verified locally with Xcode 26.3 and 27.2; CI uses the `macos-latest` runner
- [GitHub CLI](https://cli.github.com/) — required for all GitHub operations
- [Claude Code](https://claude.com/claude-code) 2.x (default provider) — relies on `--output-format stream-json`, `--model`, `--tools`
- An AI review provider: Claude Code, [Codex CLI](https://github.com/openai/codex), or a custom CLI tool

### Code Signing (Local Dev)

The project has **code signing disabled** for local development so you can build/run without a valid Apple Developer certificate:

- `CODE_SIGNING_ALLOWED = NO` — disables signing entirely
- `CODE_SIGNING_REQUIRED = NO`
- `CODE_SIGN_IDENTITY = "-"` (ignored when signing is disabled)
- `CODE_SIGN_STYLE = Manual`
- `DEVELOPMENT_TEAM = ""` (empty in xcconfig)

These are set in both:
- `Verdi.xcodeproj/project.pbxproj` (Debug + Release)
- `Verdi/Config/Verdi.xcconfig`

> **Note:** For distribution/TestFlight, you'll need a proper `DEVELOPMENT_TEAM`, valid provisioning profile, and `CODE_SIGNING_ALLOWED = YES` — override in `Local.xcconfig`.

### Common Tasks

| Task | Command |
|------|---------|
| Clean build | `xcodebuild -project Verdi/Verdi.xcodeproj -scheme Verdi clean` |
| Run tests | `xcodebuild test -project Verdi/Verdi.xcodeproj -scheme Verdi -destination 'platform=macOS'` |
| Run full test suite | `scripts/test_all.sh` (add `--ui` for isolated fixture UI smoke tests) |
| Update packages | File → Packages → Update to Latest Package Versions (in Xcode) |
| Reset derived data | `rm -rf Verdi/.derivedData` |
| Regenerate Xcode project | `cd Verdi && xcodegen generate` (after adding/removing files) |
| Generate feature flows | `python3 scripts/feature_flows.py` |

### Data Storage

All persistent data is stored in `~/Library/Application Support/Verdi/`:

| File | Contents |
|------|----------|
| `repositories.json` | Configured GitHub repositories |
| `savedQueries.json` | Saved GitHub PR queries |
| `reviewedPRs.json` | PR review metadata (which PRs reviewed, when, by which provider, fate) |
| `reviews/*.md` | Individual review content as markdown |
| `reviews/*.context.json` | Context pack per review (agent summaries, session ids, SHAs, tier) |
| `reviews/*.investigations.json` | Verdict, evidence, fix per investigated finding |
| `reviewPresets.json` | Custom review presets |
| `rejectedRecommendations.json`, `acceptedRecommendations.json` | Feedback that builds review memory |
| `watcherEvents.json` | Watcher's journal (newest 300 events) |
| `reviewNotes.json` | Review notes with tombstones |
| `worktrees/<owner>__<repo>/slot-N` | Pooled review worktrees (up to 4 per repo) + metadata |

Every JSON file is wrapped in a version envelope: `{"schemaVersion": n, "payload": …}`.

Tokens saved in Settings (GitHub, Bitrise) are stored in macOS Keychain under service
`com.verdi.credentials`. In the default mode the `gh` CLI holds the GitHub credentials.
The first launch copies legacy WorkSummary defaults, support data and credentials. It preserves
the original defaults and support data; the legacy Keychain item is deleted once the current item
holds its credentials, so a deleted token cannot return from it. New worktree locks use the `Verdi` prefix; existing `WorkSummary` locks remain
recognizable.

### Dependencies

Managed via Swift Package Manager:
- Sentry (optional crash and non-fatal reporting; configured with `SENTRY_DSN`)
- SessionReplayKit (local)

### Repository Structure

```
verdi/
├── Verdi/                    # Main macOS app (Xcode project)
│   ├── Verdi/                # Source code (Models, Services, ViewModels, Views)
│   ├── VerdiLauncher/        # Executable entry point of the app
│   ├── VerdiCLI/             # The `verdi` command line tool
│   ├── VerdiTests/           # Unit tests (Swift Testing and XCTest)
│   ├── VerdiIntegrationTests/
│   ├── VerdiUITests/         # Fixture UI tests
│   ├── Verdi.xcodeproj       # Generated by XcodeGen from project.yml (committed)
│   ├── Config/               # Shared xcconfig + Local.xcconfig.example for personal signing
│   ├── project.yml           # XcodeGen project spec
│   ├── README.md             # Pointer to the documents below
│   └── CLAUDE.md             # This file: architecture notes for coding agents
│
├── SessionReplayKit/         # Local SPM package (sibling directory, linked via project.yml)
│   ├── Sources/
│   ├── Tests/
│   ├── Package.swift
│   └── README.md
│
├── docs/                     # User guide, development, privacy and testing documents
├── scripts/                  # Utility scripts (test_all.sh, feature_flows.py, etc.)
├── FEATURES.md               # Complete feature list, bundled into the app and shown in About
└── README.md                 # Overview, setup and user workflow
```

---

## Tech Stack
- Swift 6 / SwiftUI
- macOS 14+
- `@Observable` macro for state management
- `async/await` for all async operations
- `gh` CLI for GitHub operations
- Keychain for credential storage
- Sentry for optional crash reporting
- SessionReplayKit for event tracking

## Scope: GitHub pull requests only

GitLab and Bitbucket adapters, the CI and issue-tracking service protocols, the Linear model, the Jira-era workflow model and sidebar section, the unused `QueryViewModel`/`QueryInputView`/`ResultsListView`, the `SourceBadge`, the UserDefaults migrator and the Jira-era team status summary (`SummaryGenerator`, `WorkItemSummaryView`, the unused `GitHubTabView` and `QueryParser`; the query form lives in `Views/GitHubQueryInputView.swift`) were removed in September 2026 (last present at commit `a030ee8`). They listed items but had no tests, and the review pipeline (`gh pr view`/`gh pr diff`, worktree fetch of `pull/N/head`, comment posting) is GitHub-only. To bring a host back: implement `GitHostingService`, add its `GitServiceType` case, and give the review pipeline a host-aware diff/comment path first. `GitServiceType` decodes unknown values as `.github` so old `repositories.json` files still load.

## Feature List (FEATURES.md)

`FEATURES.md` at the repository root is the single inventory of what the app does. `project.yml` adds it to the app target as a resource (`../FEATURES.md`, `buildPhase: resources`); `FeatureCatalog.bundled()` (`Models/FeatureCatalog.swift`) parses it at runtime and `AboutView` (`Views/AboutView.swift`) renders it in Settings → About and in the About window (`CommandGroup(replacing: .appInfo)` in `VerdiApp.swift`). Format: `# Title`, introduction, `## Section`, `- **Name** -- summary` bullets; anything else under a section is ignored. When you add, change or remove a user-facing feature, update the matching bullet in the same commit. `FeatureCatalogTests.bundledCatalog` fails if a bullet does not parse.

### Keeping Documentation in Sync

The project maintains four documentation files that must stay aligned:

| File | Purpose | Update Trigger |
|------|---------|----------------|
| `FEATURES.md` | Source of truth for features; bundled in app | Every feature change |
| `README.md` | Public project overview | Major feature additions/removals |
| `AGENTS.MD` | Agent onboarding & run instructions | Architecture changes, new workflows |
| `Verdi/CLAUDE.md` | Architecture notes for coding agents | Architectural decisions, new patterns |

**Auto-update workflow:**

1. After any feature work, run the feature flow generator to verify completeness:
   ```bash
   python3 scripts/feature_flows.py
   ```
   This generates a plan with expected results and screenshot checkpoints — it does not run the app.

2. Before committing, ensure all four files reflect the change.

3. Use the test suite as a guard:
   ```bash
   scripts/test_all.sh
   ```
   This runs feature-flow coverage, Python planner tests, and the full XCTest suite.

### Regression Tests and Golden Baselines

- Start from `docs/testing/VALIDATION_REPORT.md` and the relevant flow in
  `docs/testing/FIXTURE_COVERAGE.md`; extend the existing regression test when behavior changes.
  Keep unit/service assertions, fixture UI assertions, and integration boundaries at their proper
  layer. Fixture data and storage stay disposable; never add XCTest detection or test-only behavior
  to production startup/views. Live GitHub writes, real-account checks, OS permission prompts, and
  Sentry delivery are deferred until safe mock seams exist.
- For focused work, run its test first, then `python3 scripts/verify_all.py`. Before handoff run
  `scripts/test_all.sh --ui`, update `docs/testing/validation-results.json` from successful results,
  regenerate `docs/testing/VALIDATION_REPORT.md`, and check the generated report. The Notes archive
  modal is a SwiftUI sheet that this macOS XCUITest runner does not enumerate; its disposable valid
  and wrong-password flows plus native save-panel cancellation are checked with:
  ```bash
  python3 scripts/ui-tour/notes_archive.py --scenario all
  ```
- Change the golden catalog in `scripts/golden_cases.py` whenever visual coverage is added or the
  intended capture changes. After the behavioral test passes, explicitly review/promote only the
  intended group, then run `scripts/golden_ui.sh verify` to prove both A/B reproducibility and
  agreement with committed snapshots. Commit reviewed PNGs, manifest/hash, catalog and generated
  evidence together. Never update a golden just because a test reported a pixel difference. Pure
  accessibility metadata changes do not require new images, but verify the capture pipeline if it
  was touched.

## Architecture Overview

### App Structure (3-Column NavigationSplitView)

```
┌─────────────────┬────────────────────────┬─────────────────────────┐
│   Sidebar       │   Middle Panel         │   Detail Panel          │
│   (180-250px)   │   (300-450px)          │   (400px+)              │
├─────────────────┼────────────────────────┼─────────────────────────┤
│ Saved Queries   │ GitHubQueryPanel       │ PRReviewView            │
│  (reminders     │ ReviewedPRsListPanel   │   PRDiffView            │
│   listed first) │ ReviewsInProgressPanel │   SideBySideDiffView    │
│  ┌─ All PRs ───┐ │ WatcherActivityPanel   │ placeholder until a PR  │
│  └─ Saved Qs ───┘ │                        │ or review is opened     │
│ Reviews         │                        │                         │
│  Reviewed PRs   │                        │                         │
│  In progress    │                        │                         │
│  Activity       │                        │                         │
└─────────────────┴────────────────────────┴─────────────────────────┘
```

**ContentView.swift** - Main app view, manages:
- `SidebarSelection` enum routing: `.savedQuery`, `.reviewedPRs`, `.reviewedPR`, `.reviewsInProgress`, `.watcherActivity` (sidebar view: `Views/AppSidebarView.swift`)
- ViewModels: `GitHubViewModel`
- Stores: `SavedQueryStore`, `ReviewedPRStore`, `ConfigurationStore`
- Navigation history with back/forward (⌘[ / ⌘])
- Safari-style tab bar when sidebar is hidden
- **"All PRs" built-in query** — appears under Saved Queries, browses every open PR across all repos with "Needs me" involvement; recreated on launch if deleted; filters editable. Reminders on saved queries fire daily/weekly notifications that open the query.

**First-run window.** `VerdiApp` owns a separate `Window` scene for `FirstRunSetupWindow`,
which uses the same provider and repository stores as Settings. On a fresh profile, `ContentView`
shows a small placeholder behind it and opens the setup scene once. Closing it releases the main
PR browser; only then is the built-in All PRs query seeded, so a repository added during setup can
be selected. Settings → General reopens the same window without replacing the main view.

**Column heights are a minimum, not a proposal.** AppKit sizes the split view from each column's
fitting size, and measures a column at zero width. Any text that may grow vertically without
bound at that width — `fixedSize(horizontal: false, vertical: true)` outside a `List` or
`ScrollView`, or a `.frame(maxWidth:)` around wrapping text — reports a height of a thousand points
or more, the split view then enforces it as the column's minimum, and the window clips the top and
bottom of every column in windowed mode (full screen is tall enough to hide it). `AppEmptyState`
uses a fixed width for this reason. Diagnose with `-dumpViews YES` (DEBUG builds print the AppKit
view tree with fitting sizes to stdout every six seconds); the tour asserts that the first sidebar
row starts below the toolbar.

### Data Flow

```
User selects item in Sidebar
    ↓
ContentView.handleSelectionChange()
    ↓
GitHubViewModel.applySavedQuery() or .executeQuery()
    ↓
GitHubService (gh CLI) or GitHubRESTService
    ↓
Results stored in ViewModel + QueryResultCache
    ↓
UI updates via @Observable
```

## GitHub Integration

**GitHubService.swift** - Uses `gh` CLI (not REST API directly)

**Connection modes** (`GitHubAuthMode` in `FeatureFlags.swift`, key `feature.github.authMode`):
- `.ghCLI` (default) — gh's own `gh auth login` session; `GH_TOKEN`/`GITHUB_TOKEN` are stripped from the subprocess env
- `.ghCLIWithToken` — gh with the stored PAT injected as `GH_TOKEN`
- `.restAPI` — `GitHubRESTService` with the PAT, gh fallback via `GitHubServiceComposite`

Every `gh` launch must go through `ExecutableFinder.configureGitHubEnvironment(for:)` so the mode is honoured.
Token resolution lives in `CredentialStoreProtocol.effectiveGithubToken(for:)`: instance Keychain → legacy Keychain. Shell `GITHUB_TOKEN` and `GH_TOKEN` values are cleared from app subprocesses and are never credential fallbacks.

**GitHub identity per repository** — Each repo can select the app default, a named `gh` CLI account, or a saved PAT profile. PAT profiles are labeled in Settings and stored in Keychain; repo settings keep only the profile ID. CLI accounts use gh's own token, and PAT profiles work with either token connection mode. `GitHubCLIAccounts` reads `gh auth status` and `gh auth token --user <login>`. `ExecutableFinder.tokenEnvironment(accountToken:mode:instanceToken:)` keeps repository identity ahead of the app-wide mode. REST requests resolve the same repository's PAT profile or selected CLI account; missing REST credentials fall back to CLI. `HealthChecker.repositoryAccountsCheck` flags a selected gh account that is no longer available.

**Reviews cannot change your gh account** — An agent that cannot see a repository used to try `gh auth switch`, which changes the account for every program on the machine. Review agents run no gh at all: `ClaudeCodeProvider.deniedTools` starts with `Bash(gh:*)` and keeps the specific gh entries plus `git push`, `git config` and `git -c` as a backstop. Even a read leaks: `gh pr view --jq '$ENV.GH_TOKEN'` prints the process environment through gojq. `ReviewProviderFunctionality.executeCLI` removes `GH_TOKEN` unless `CLIReviewProvider.receivesGitHubToken` (only `CustomProvider`). The app stages what agents used gh for: `pr.json` carries `checks` from `statusCheckRollup` (`ReviewContextPreparation.stagedChecks`), and the discussion is in the prompt.

### Key Commands Used:
```bash
# List PRs (no --search: the search API refuses internal/SSO-gated org repos with an empty result;
# the date window is applied client-side in GitHubService.isWithinRange). headRefOid feeds the
# watcher and incremental reviews; files feeds cross-PR overlap; reviewRequests/assignees/isDraft
# feed the Needs me filter. Drop none of them.
gh pr list -R owner/repo --state merged --json number,title,author,createdAt,mergedAt,closedAt,url,state,body,headRefName,headRefOid,files,reviewRequests,assignees,isDraft --limit 500

# View PR details
gh pr view 123 -R owner/repo --json number,title,author,createdAt,mergedAt,state,body,comments,reviews,commits,statusCheckRollup

# Fetch branches
gh api repos/owner/repo/branches --jq ".[].name"

# Post PR comment
gh pr comment 123 -R owner/repo --body "comment text"

# Post inline review comment
gh api repos/owner/repo/pulls/123/comments --method POST --input -
```

### ExecutableFinder Utility
Locates CLI tools (`gh`, `claude`, `codex`) in:
- `/usr/local/bin`
- `/opt/homebrew/bin`
- `~/.local/bin`

Configures subprocess environment with proper PATH and HOME for GUI app context.

### GitHubViewModel Flow:
1. `applySavedQuery()` or manual query setup
2. `executeQuery()` calls `GitHubService.listPRs()`
3. Results filtered client-side by ticket prefix regex
4. Cache via `QueryResultCache`

## PR Review System

**PRReviewProvider.swift** - Pluggable AI review providers

### Providers:
1. **ClaudeCodeProvider** - Uses `claude` CLI with `--print --output-format stream-json --verbose -p <prompt> --allowedTools "[WebFetch Task] mcp__swift-lsp__*"` (no gh: `--disallowedTools` starts with `Bash(gh:*)`, see Per-repository identity; git is left to the CLI's built-in read-only analysis, which refuses write flags such as `--output`, unlike a `Bash(git diff:*)` prefix rule; WebFetch and Task only when the tool limit is off). Read, Grep and Glob are deliberately not allow-listed: an allow rule approves every path, while the CLI alone approves them, and read-only Bash such as `cat`, inside the working directory and refuses other paths in print mode (verified with Claude Code 2.1.319, including subagents). A run without a checkout or staged context starts in `/var/empty` (`ReviewProviderCLIInvocation.launchDirectory`), not the shared temp folder plus `--model <alias>` when a model is chosen (`outputFormat = .claudeStreamJSON`)
2. **CodexProvider** - Uses `codex exec --json`, with read-only/non-interactive configuration
3. **CustomProvider** - User-defined command with `{url}` and `{prompt}` placeholders

### Review Flow:
1. User selects PR and clicks "Review" (`HeadlessPRReview.reviewPR` in `Services/HeadlessPRReview.swift`)
2. `prepareCodeContext` fetches the PR head (`gh pr view`) and diff once, resolves the local clone, leases a worktree slot (or stages a temp folder) and writes `pr.json` / `pr.diff` / `changed-files.txt`
3. `PRReviewPromptBuilder.buildPrompt(... codeContext:)` creates the prompt; `codeContextSection` tells agents where the checkout/diff is and forbids refetching. A changed-file list does not mean contents are inlined: omitted changed implementations and on-disk diffs remain readable. `investigationBudgetSection` uses verification verdicts rather than review confidence labels; focused checks can inspect complete changed functions and their callers. Retry notices are wrapping status entries, with retry state cleared by the first tool call; provider adapters resolve known rejected default-model IDs without reading configuration contents.
4. `MultiAgentReviewOrchestrator.execute` runs the provider subprocess(es) in the worktree, streaming `ReviewProgressEvent`s. It does not clear the process-registry key; `HeadlessPRReview.startReview` owns `ReviewProcessRegistry.finish` and keeps the cancelled marker active through saving so a Stop during finalization is never persisted or marked complete
5. Output parsed by `RecommendationParser`, merged by `ReviewMerger`, refined by `SemanticDeduplicator`
6. Result plus `ReviewUsage` stored in `ReviewedPRStore`; lease released, temp folder removed. Injected `ReviewedPRStore(storage:reviewsDirectory:)` requires an explicit directory; only the production convenience initializer resolves Application Support (or the fixture root)

### Review Tiers (`Services/ReviewTiering.swift`):
- `ReviewTiering.plan(strategy:lines:files:enabledAreas:)` → `ReviewPlan { tier, groups, toolBudget }`. Tiers: quick (≤150 lines & ≤5 files, budget 4), standard (≤500, budget 10), large (≤1200 or ≥16 files, budget 10, two `ReviewAgentGroup`s: deep = bugs/security/errorHandling/performance, light = style/testing/documentation/simplification), extraLarge (else, or ≥31 files, budget 12, one group per area). `.singlePass` → standard, `.parallelAgents` → extraLarge. Thresholds and per-tier tool budgets in `ReviewTierThresholds` / `ReviewTierSettings` (UserDefaults `review.tiers.thresholds`; older saved JSON without budget keys decodes with defaults).
- A group is identified by its `lead` area (UI chips, colour, `ReviewModelSettings.model(for: lead)`); `FocusAreaAgentResult.sectionTitle` carries the group's full name for the `##` heading.
- Size gate: `ReviewTiering.requiresConfirmation(lines:)` (default > 2000). `HeadlessPRReview.reviewPR(oversizedPolicy:)`: `.ask` shows an NSAlert, `.skip` (batch) returns `ReviewGateError.oversized`, which the queue renders as `.skipped`, not a failure; `.allow` proceeds; allowed oversized reviews get a size notice prepended.
- Single-agent prompts (`buildPrompt`) include `coverageInstructions(for:)` when 2+ areas are enabled: one pass and one `## <area>` section per area, "No findings." allowed, so the lone agent keeps the security/style lenses the parallel agents would have had.
- `PRReviewPromptBuilder.workBudgetSection(_:)` adds the "WORK BUDGET" paragraph; `buildGroupPrompt(group:…)` covers several areas (`buildFocusAreaPrompt` wraps it for one).

### Context Pack (`Models/ReviewContextPack.swift`):
- Every prompt ends with `ContextSummaryParser.promptInstructions`: agents append a `<context_summary>` block (PR intent, key symbols with file:line, files read outside the diff, open questions). `ContextSummaryParser.extract/strip` pull it out; `ReviewMerger.prepare` strips it from prose.
- `ClaudeStreamParser` emits `.session(id)` from the `system/init` event; `runProcess` returns `ProcessOutput { text, sessionId }`; `MultiAgentReviewOrchestrator.execute` returns `ReviewRunResult { output, agentContexts, plan }`.
- `HeadlessPRReview.reviewPR` fetches the PR head in a detached task and continues in `startReview` on the main actor (no gh call on the main thread). It writes `ReviewContextPack` (PR metadata, head/base/merge-base SHAs, changed files, tier, plan summary, per-agent `ReviewAgentContext` with label/lead area/model/session id/summary) to `<review>.context.json` beside the markdown. `ReviewedPRStore.contextPack(for:)` loads it. Consumers: incremental re-review and investigate (planned).

### Written review (`Models/ReviewMarkdown.swift`, `Views/ReviewSummaryView.swift`):
- `PRReviewTab` has three cases: recommendations, summary, diff. All three stay in the `ZStack` so scroll positions survive a switch.
- `ReviewMarkdownParser.prose(from:)` strips `<recommendations>`, `<finding_status>` and `<context_summary>`; it feeds both the Summary view and the Copy button. `parse(_:)` returns `[ReviewMarkdownBlock]` (heading/paragraph/listItem/quote/code/rule). Deliberately minimal: agent prose, not arbitrary Markdown. Blocks are not `Identifiable` on purpose, reviews repeat paragraphs like "No findings." across focus areas, so `ReviewSummaryView` identifies them by position.
- Inline spans use `AttributedString(markdown:options: .inlineOnlyPreservingWhitespace)`; runs with `.code` intent get a monospaced face, and those that `ReviewFileReference.parse` accepts become `verdi-file://` links. `OpenURLAction` in `ReviewSummaryView` turns those into the same `onNavigateToFile` call the findings list makes. A bare `Name.ext` is a file only when the extension is in `ReviewFileReference.fileExtensions`, otherwise `self.value` would be a link; a `/` in the path is enough on its own.

### Incremental Re-review (`Services/IncrementalReview.swift`):
- `HeadlessPRReview.reviewPR(incrementalFrom:)` builds an `IncrementalSeed` (reviewed SHA, prior findings parsed from the previous review file, posted ids, previous pack summary); stops with `ReviewGateError.noNewCommits` when the head is unchanged; skips the oversized gate unless preparation falls back to a full review.
- `prepareCodeContext` swaps the full diff for the delta: `DeltaDiff.fromWorktree` (`git merge-base --is-ancestor` then `git diff old..HEAD`; nil on rebase → full review; after the base branch is merged in, the delta keeps only files the PR changes since the merge base) or `DeltaDiff.fromGitHub` (compare endpoint with the diff Accept header), scoped by `DeltaDiff.scopeGitHubDelta` with the same rules: nil on rebase, and after a base merge only the PR's own files, with base-branch commits left out of the count. `ReviewCodeContext.incremental` carries `IncrementalReviewContext`; tier is chosen from `DeltaDiff.size`.
- Prompt: `PRReviewPromptBuilder.incrementalSection` (brief, PREVIOUS FINDINGS with ids, previous summary, `<finding_status>` format); diff labels switch to "DIFF OF THE NEW COMMITS".
- `FindingStatusParser` reads the block; `IncrementalReviewComposer.compose` writes the saved markdown (verdict list, "## New changes", recommendations = still-open prior + new) and the posted ids to carry to the new `ReviewedPR`. Pack agents include the previous pack's agents labelled "Previous · …".
- `FindingStatusParser` reads every complete block (one per parallel agent), item by item, inside code fences, with status synonyms; per id "open" wins. Prior findings without a verdict stay open and `ComposedIncrementalReview.statusUnavailable` drives a notice. `IncrementalReviewComposer.relocate` maps each carried finding through `DeltaDiff.sections`/`mapLine` to its line at the new head, keeping its id (`RecommendationParser.serialize` writes `id` only when it no longer matches the content); a rewritten line drops the line and suggestion so posting puts the finding in the review body. New findings that match a prior one exactly or by `RecommendationDeduplicator.isFuzzyMatch` are not new and re-open that prior finding. `ReviewContextPreparation` stages `pr.diff` after the delta swap, so a re-review's staged diff is the delta. A fallback to a full review re-applies the size gate after preparation and keeps posted ids whose findings are reported again.
- UI: "Review changes" in `PRReviewView` toolbar and the reviewed-list context menu, shown only when the review has a commit SHA and a pack.
- Outcomes: `DeltaDiff.oldLineRanges` + `IncrementalReviewContext.deltaTouches` flag prior findings whose lines the delta rewrote (prompt hint, "verify" note in the markdown). `ComposedIncrementalReview.carriedIds` and counts land on `ReviewedPR.findingOutcomes` / `carriedRecommendationIds` (both optional for old entries); badges in `ReviewedPRsListPanel`, header line in `PRReviewView`, "still open from previous review" / "new since <sha>" tags in `RecommendationListView`. `FindingOutcomes.resolved` (`[ResolvedFinding]`, optional for old entries) keeps the addressed and obsolete findings with the agent's note; `FollowUpSection` in `RecommendationListView` shows them in a disclosure at the top of the list (shown even when the review closed every finding). Old reviews recover the list from the "## Previous findings" Markdown via `IncrementalReviewComposer.parseResolved(markdown:)`, which is why `PRReviewView` passes `reviewContent` down. Severity section headers use `SeverityScheme.label(for:)`.

### Investigate a Finding (`Services/FindingInvestigator.swift`):
- `HeadlessPRReview.investigate(finding:review:store:resume:)` runs one agent via the now-internal `MultiAgentReviewOrchestrator.runProcess`, registered under `InvestigationCenter.processNumber` so `stopInvestigation` can cancel it. Fresh run: `prepareCodeContext` (worktree, inlined files) + `PRReviewPromptBuilder.buildInvestigationPrompt` (finding, pack summary, task, `InvestigationParser.promptInstructions`), budget 8, single-pass model. Resume: `--resume <session id>` of `InvestigationCenter.resumableAgent` (area matching the finding type), cwd = `pack.workingDirectory`, no context re-staging.
- Result `FindingInvestigation` (verdict confirmed/refuted/needs_human, summary, evidence, fix diff, usage, session) saved via `ReviewedPRStore.saveInvestigation` to `<review>.investigations.json`; live state in `InvestigationCenter.shared` (`@Observable`).
- UI: `InvestigationPanel` under each row in `RecommendationListView` (needs `review:` from `PRReviewView`): progress line while running, then a `VerdictChip` beside the finding's title that opens the compact `VerdictView` (verdict, cost, two-line summary, Details/Again). The diff's inline comments show `VerdictView` directly. In the list, Investigate, Edit and Delete are row actions shown on hover or keyboard focus and in the row's context menu; they fade rather than disappear, so rows keep their height. Details opens `InvestigationDetailSheet`: summary, evidence, fix; a Copy menu (summary / evidence / diff / everything as Markdown via `FindingInvestigation.markdown`); Add to comment appends `commentAddendum(includeFix:)` to the finding's comment so it posts to GitHub (the id is fixed at creation, so posted state survives); Use as suggestion; Investigate again (cheaper) / Resume reviewer (more expensive). Reopens any time. Wrapping texts in rows use `fixedSize(horizontal: false, vertical: true)` so LazyVStack measures their height correctly.
- Fix → suggestion: `DiffSuggestion.parse(unifiedDiff:)` accepts one file, one hunk, ≤ 10 new-side lines; `PRRecommendation.applySuggestion` sets `suggestion`, `suggestionLineCount`, `suggestionStartLine`; posting uses `SuggestionBlock.startLine` for the range. Button in `VerdictView`, applied through `onApplySuggestion` up to the list's binding (in-memory until posted).

### Continue in Terminal (`Services/ReviewTerminalHandoff.swift`, `Services/TerminalLauncher.swift`):
- `ReviewTerminalCenter.shared` (app-owned, `@Observable`) acquires a slot with `ReviewWorktreePool.acquire(preferredPath: pack.workingDirectory)` at the reviewed SHA, rewrites `.verdi/` from the local merge-base diff, builds a `TerminalScript` and opens it as a self-deleting `.command` file through `SystemTerminalOpener` (default terminal app, no Automation permission).
- A fork passes the forked agent's pack model and the review's `configuredEffort` (only low/medium/high/xhigh/max) through `buildInteractiveArguments(forkingSessionId:model:effort:)` (`ReviewTerminalHandoff.continuation`); a resumed Claude fork otherwise starts on the CLI defaults. Codex ignores them.
- Fork only when the lease lands in `pack.workingDirectory` and the CLI is the pack's provider (`ReviewTerminalHandoff.canFork`); otherwise a new session gets `seedPrompt` through a 0600 prompt file and the view shows `fallbackNotice`. Providers opt in with `.interactiveTerminal` and `buildInteractiveArguments(forkingSessionId:)`; shared code never switches on provider type.
- Slot hand-off: `pool.handOff(lease)` keeps the slot reserved for `handOffGracePeriod`; the script replaces Verdi's lock with one naming its own `$$` (`WorktreeLockReason.shellExpression`) and unlocks in an EXIT trap. The CLI runs without `exec` so the trap fires; INT gets a no-op handler, not `''`, so the CLI keeps Ctrl-C. A dead script leaves a stale lock that the existing sweep frees.
- The script exports only `CLAUDE_CONFIG_DIR` / `CODEX_HOME`; never GitHub tokens or provider credentials.
- Changed instruction files: after the lease, `ReviewContextPreparation.changedInstructionFiles(inCheckout:mergeBase:)` compares the checkout with the merge base (nil without a merge base or when git fails). `ReviewTerminalInstructionPrompt.make` (pure) returns nil for an empty list, else the title, text and choices; `ReviewTerminalInstructionAlert` (`TerminalLauncher.swift`) only shows it as a sheet and cancels when the app has no window. A provider that returns arguments from `buildInteractiveArgumentsWithoutRepositoryInstructions` gets "Open Without Repository Instructions" as the default; Claude Code returns `--setting-sources user` with no `--add-dir .`, the same way a review skips them. Codex returns nil, so it gets only "Open Anyway" and "Cancel" with no Return default. Cancel releases the lease and shows no message.

### Cross-PR Overlap (`Services/PROverlap.swift`):
- `gh pr list --json … files` populates `WorkItem.changedFiles`; `PROverlapComputer.annotate` fills `WorkItem.overlaps` (open PRs, same repo, shared files, most-shared first). `PROverlapIndex.shared` (MainActor) remembers the latest listing per `repo#number`.
- UI: `OverlapBadge` in `WorkItemRow` and `ResultRowView` with the shared files in the tooltip. Prompt: `codeContextSection` adds "OTHER OPEN PRs TOUCHING THE SAME FILES"; `reviewPR` reads the index after `prepareCodeContext` and sets `ReviewCodeContext.overlappingPRs`.

### Severity Scheme (`Models/SeverityScheme.swift`):
- `SeverityScheme` (kind standard/copilot/custom + `words` per canonical level; empty word = level off). Findings are always stored as canonical `RecommendationSeverity`; the scheme only changes the words agents are asked for (`RecommendationParser.promptInstructions(scheme:)`, `prioritySentence`), how words parse back (`severity(forWord:)`, canonical names and other schemes' words always accepted), the UI words (`label(for:)`, chips in `RecommendationListView`, picker in `CommentEntryView` via the `severityScheme` environment key set by `PRDiffView`) and the posted comment (`formattedComment(scheme:)`). `ConfiguredRepository.severityScheme` (optional) overrides `SeveritySchemeSettings.appDefault`; `SeveritySchemeSettings.scheme(forRepoPath:)` resolves it and `HeadlessPRReview` passes it to the orchestrator, prompt builders and `IncrementalReviewComposer.compose`. UI: `SeveritySchemePicker` in the repository editor and `DefaultSeveritySchemeSection` in the Review pane.

### Suggestion Blocks:
- `PRRecommendation.suggestion` / `suggestionLineCount` (JSON `suggestion`, `suggestion_lines`; optional, old data decodes). `postableSuggestion` guards: needs a line, at most `SuggestionBlock.maxLines` (10). `formattedCommentWithSuggestion` appends the ```suggestion fence.
- Posting: `RecommendationListView.postSelected` passes `endLine = line + lineCount - 1`; `GitHubService.inlineCommentBody` emits `start_line`/`line` for ranges. `RecommendationDeduplicator.mergeRecommendations` takes the other side's suggestion only when both point at the same line, with its start line, and keeps the base's `sourceArea`. Row shows a "suggestion" tag with the replacement in the tooltip.

**Your own comments on a line** — Every added line in the diff carries a speech-bubble marker; clicking it opens a box for a finding of your own, with title, body, and severity in the repository's words. It is approved from the start and posts alongside the agents' findings you selected.

**Conversation with review-time provenance** — Every new review saves the GitHub discussion it actually saw: general comments, review summaries, inline threads with replies, file and line, resolved/outdated state, and person/bot identity. Discussion in the diff window's inspector keeps that evidence separate from live replies added "Since this review"; older reviews show current discussion without pretending the reviewer saw it.

### Reading a review without stalling (`Views/RecommendationListView.swift`):
- `store.investigations(for:)` and `store.contextPack(for:)` read and decode a file on **every call**, and `SeveritySchemeSettings.scheme(forRepoPath:)` scans the repositories each time. They must never be computed properties used from `body`: `investigation(for:)` is called once per finding, so a nine-finding review read its investigations nine times per redraw. They now load into `@State` from `.task(id: reviewId)`.
- `IncrementalReviewComposer.parseResolved` runs for every review saved before `FindingOutcomes.resolved` existed, which is all older ones. It loads from `.task(id: reviewContent)`, not from `body`.
- The rule for this screen: anything that touches the disk, UserDefaults or a regex belongs in a `task`, keyed by what actually changes it.
- Confidence explanations use `RecommendationConfidenceButton`, a native button and transient `NSPopover` with wrapping AppKit labels. Its coordinator owns presentation independently of the lazy SwiftUI row; opening an explanation must not write row state or measure the recommendation list. Close the popover when the represented finding changes or the button is dismantled. Keep the single `postSelectedButton` in the header: a duplicate also duplicates its accessibility identifier and squeezes the controls.

- `ReviewFromActivityMenuItems` in `Views/WatcherActivityPanel.swift` starts a review from a journal entry, using `store.isReviewed(prNumber:repoPath:)` to offer the incremental variant and `ReviewProcessRegistry.shared.isRunning` to disable both while one runs. It calls the normal `reviewPR` entry point, so the readiness and size gates still apply.
- **Review changes (incremental re-review)** — after new commits, only the delta is reviewed. Previous findings get a verdict (addressed, still open, obsolete), still-open ones are carried over, already-posted comments are never posted twice, and a rebased PR falls back to a full review. No new commits costs nothing. `HeadlessPRReview.reviewPR(incrementalFrom:)` builds an `IncrementalSeed` (reviewed SHA, prior findings parsed from the previous review file, posted ids, previous pack summary); stops with `ReviewGateError.noNewCommits` when the head is unchanged; skips the oversized gate. `prepareCodeContext` swaps the full diff for the delta: `DeltaDiff.fromWorktree` (`git merge-base --is-ancestor` then `git diff old..HEAD`; nil on rebase → full review; after the base branch is merged in, the delta keeps only files the PR changes since the merge base) or `DeltaDiff.fromGitHub` (compare endpoint with the diff Accept header), scoped by `DeltaDiff.scopeGitHubDelta` with the same rules: nil on rebase, and after a base merge only the PR's own files, with base-branch commits left out of the count. `ReviewCodeContext.incremental` carries `IncrementalReviewContext`; tier is chosen from `DeltaDiff.size`. Prompt: `PRReviewPromptBuilder.incrementalSection` (brief, PREVIOUS FINDINGS with ids, previous summary, `<finding_status>` format); diff labels switch to "DIFF OF THE NEW COMMITS". `FindingStatusParser` reads the block; `IncrementalReviewComposer.compose` writes the saved markdown (verdict list, "## New changes", recommendations = still-open prior + new) and the posted ids to carry to the new `ReviewedPR`. Pack agents include the previous pack's agents labelled "Previous · …". UI: "Review changes" in `PRReviewView` toolbar and the reviewed-list context menu, shown only when the review has a commit SHA and a pack. Outcomes: `DeltaDiff.oldLineRanges` + `IncrementalReviewContext.deltaTouches` flag prior findings whose lines the delta rewrote (prompt hint, "verify" note in the markdown). `ComposedIncrementalReview.carriedIds` and counts land on `ReviewedPR.findingOutcomes` / `carriedRecommendationIds` (both optional for old entries); badges in `ReviewedPRsListPanel`, header line in `PRReviewView`, "still open from previous review" / "new since <sha>" tags in `RecommendationListView`. `FindingOutcomes.resolved` (`[ResolvedFinding]`, optional for old entries) keeps the addressed and obsolete findings with the agent's note; `FollowUpSection` in `RecommendationListView` shows them in a disclosure at the top of the list (shown even when the review closed every finding). Old reviews recover the list from the "## Previous findings" Markdown via `IncrementalReviewComposer.parseResolved(markdown:)`, which is why `PRReviewView` passes `reviewContent` down. Severity section headers use `SeverityScheme.label(for:)`.

- **Checked finding lines** (`Services/FindingLineResolver.swift`, `Models/FindingLineCheck.swift`). Agents return `anchor`, the flagged line's text, beside `line`; the inline prompt diff carries new-file line numbers (`DiffLineNumbering.annotate`) so nobody counts from `@@` headers. `HeadlessPRReview` runs `FindingLineResolver.resolveBlock` on the run output **before the worktree lease is released** (and on a resumed review's verified checkout): exact whole-line match first, then a long partial quote; nearest occurrence wins, ties go to commentable lines; a quote with fewer than three letters or digits never moves a finding. Results: `.verified`, `.corrected` (line moved, id rebuilt from the new line, `reportedLine` kept, a separate suggestion start shifted), `.unconfirmed` (never placed inline), `.noAnchor`; nil = no check ran (old review, own comment, unreadable file, or a quote missing from hunks-only text). Paths from model output are confined to the checkout and staged folders. `PRRecommendation.isPlaceable(in:)` / `unplacedReason(in:)` is the single placement rule: `GitHubService.partitionForReview` posts with it and `SideBySideDiffView` draws markers with it, listing the rest under the file. `FindingLineBadge` shows the outcome in the findings list, which loads the cached diff once per review when unposted file findings exist. Carried findings keep `lineCheck` through `IncrementalReviewComposer.relocate` because delta mapping is exact.
- `GitHubService.isLineRejected(_:)` spots the 422 GitHub returns for an inline comment whose line is not in the current diff. `postSelected` then retries once through `postPRComment` with `PRRecommendation.formattedCommentUnanchored(scheme:)`, which names the file and quotes the reported line as the reviewer's rejected claim, never as `file:line` fact: GitHub has just refused that line, so it is usually the agent's line that is wrong. Any suggestion block is dropped, since it only applies to the line it was anchored to. Those findings count as posted and are named in an orange notice, so the fallback is never silent.
- Failure banners put the message **under** the header row, never beside the buttons, and cap it with `lineLimit` and `frame(maxWidth: .infinity)`. `ExecutableFinder.describeFailure` puts a whole `gh` command on one line with nothing to break on; inside an `HStack` that minimum width propagated up and made the detail column demand more than the window, which squeezed the sidebar and the middle column to nothing. A blank left half with a rendered detail pane is this bug.

### One review, one view (`ContentView.swift`, `Views/PRReviewView.swift`):
- `detailPanel` applies `.id(review.id)` to `PRReviewView`. Without it SwiftUI reuses the same instance for the next review and carries its `@State` over: the previous PR's markdown, parsed findings, selected tab, diff scroll position and the in-flight posting indicator all appear under the new PR. Selecting another review while a post is in flight is the reproduction.
- A post that outlives its view still lands correctly: `markRecommendationsPosted` and `addAcceptances` take the review id and repo path captured when the loop started, and the binding writes become no-ops once the view is gone. Failures are written to the log as well as the banner, because the banner may no longer be on screen.
- `PRReviewView` reloads on `.task(id: review.id)`, not on `review`. The whole value changes every time the store records posted ids, and reloading then discarded edits and selections that had not been posted.
- `ReviewWorkspace` (`ViewModels/ReviewWorkspace.swift`) holds one review's `ReviewFindingState`, saved context, investigations and the diff window's navigation target. `ReviewWorkspaceRegistry.shared` keeps the most recently used ones, keyed by review id; the review screen and the diff window look theirs up on every render instead of holding it, so after an eviction both load the same new workspace. The first `load` sets the findings; later loads refresh saved context and posted marks but keep selections and edits.

### Main window sheets (`ContentView.swift`):
- The window has **one** `.sheet(item:)`, driven by `ContentView.MainWindowSheet` (`.newQuery`, `.digest(WatcherDigest)`). Two `.sheet` modifiers on one view collide on macOS, and a sheet whose content resolves to an empty view leaves the window blank: every pane draws nothing while the split-view dividers stay, which is exactly what a blank Verdi window looks like. The enum carries the digest so the body can never be empty.
- `PRWatcher.showDigest` is a request, not a command: `onChange` presents only when a digest exists, is non-empty and no sheet is up, and otherwise clears the flag so the next check offers it again. Closing the digest calls `dismissDigest()`, which marks the visit and clears the flag but **leaves `digest` set**, because niling it while the sheet is dismissing empties the sheet content mid-flight.

### PR Watcher (`Services/PRWatcher.swift`):
- `PRWatcher.shared` (MainActor, configured with the review store from `ContentView.onAppear`, started when `PRWatchSettings.enabled`). Loop: `check()` every `PRWatchSettings.intervalMinutes`; per enabled GitHub repo it runs `GitHubService.listPRs` with `involvement: .needsMe` and a one-year window, then `PRWatcher.decide(headSha:review:hasPack:reviewRunning:)` → skip / `.fullReview` / `.incrementalReview`. `WorkItem.headSha` (from `gh pr list --json headRefOid`) tells a new push from a reviewed one; `handledHeads` avoids repeats per session.
- Reviews run one at a time via `HeadlessPRReview.reviewPR(… oversizedPolicy: .skip)` with the arguments of `PRWatchSettings.reviewConfiguration` (`WatcherReviewConfiguration`, key `watch.reviewConfiguration`): `.repositoryDefault` (the default) passes no preset, tier or effort, so the repository's preset and effort apply as for a Review click; `.preset(id)` passes that preset; Quick alone keeps `tierOverride: .quick` and `effortOverride: "low"`. A deleted preset falls through to the repository default. `ReviewRunSummary` builds the "Will run" line in Settings → Watch and the repository editor from the same preset, plan and effort rules. Oversized PRs and notify-only mode use `NotificationManager.sendNeedsReviewNotification` (identifier `needs-review-…`, userInfo `prURL`); `ContentView.handleNotificationAction` opens the review or the PR.
- Settings: `PRWatchSettingsSection` in the Watch pane (enabled, interval 5–240 min, auto-review toggle, Check now, Last 24 h, last/next check, log).
- Same change, no re-review: with `PRWatchSettings.skipSameChange` (key `watch.skipSameChange`, default on) the check asks `WatcherEnvironment.prChangeIsSame` before it queues a re-review. That compares GitHub's PR diff at the reviewed commit and at the head with `DeltaDiff.sameOwnChange` (pure: files plus added and removed lines; context and hunk positions do not count). On a match `keepReview` saves the head in `ReviewedPR.sameChangeThroughSha`, which `decide` then skips, and journals a `.reviewed` event (no new event kind: an older build cannot read one). `renewApproval` approves the new head only when the kept review was approved, `approvalStands` answers false, and the automatic approval rules allow it. An unknown answer from GitHub runs the review.
- Automatic posting: `postAutomatically` gets verdicts from `WatcherEnvironment.verifyFindings` and `WatcherAutoPost.plan` (pure) decides. `PRWatchSettings.autoPostNeedsHuman` (`AutoPostNeedsHumanPolicy`, key `watch.autoPost.needsHuman`, default `.hold`) covers a blocking finding with the verdict `needs_human`: `.checkAgain` calls `recheckFindings` once for those findings and merges the answer, `.treatAsLow` passes `needsHumanBlocks: false` to the plan. A finding with no verdict always holds. `noted` appends the count of such findings left out to every post, approval and dry-run note.
- List filtering: `PRListFilterBar` (`Views/Components/PRListFilterBar.swift`, search + repository menu from the items, named per list through `accessibilityPrefix` so the four bars are distinguishable in the accessibility tree) and `PRListFilter.matches` are shared by `WorkItemResultsView`, `ReviewedPRsListPanel`, `ReviewsInProgressPanel` and `WatcherActivityPanel`; `PRListFilter.workItems` is the All PRs form of it, called by both the list and the header that counts it (`GitHubQueryPanel` owns that search state for this reason). Every panel prints "<shown> of <total>" at the trailing end of its heading row; Activity adds `WatcherKindChips`, and `WatcherEventStyle` holds the label/icon/tint per event kind. A filter with a few fixed values and more than one answer is `StateChips` (`Views/Components/StateChips.swift`, multi-select, empty set = All, "All" chip first): the PR state in the query form and the editor sheet, the fate in the reviewed list. One choice out of many is a `Picker` (repository); one choice out of a few, in a form with a label, is `AppSegmentedControl` (involvement). `StateChipOption` gives each state its word and its tone, so a state is the same colour in the chips and in `FateBadge`. Do not put a menu and removable chips on one filter. The old hard-coded iOS/Android segmented filter is gone.
- One prominent action per screen. `isPrimary` on an `ExpandableIconButton` marks the action the
  screen exists for, and nothing else: Review on the PR details screen, Review Selected on the batch
  bar, Search/Refresh on the query form. Every other expandable button stays quiet, including
  Re-review and Review changes in the review header, because that screen exists to read a finished
  review and re-running one spends money on every click. Weight tracks what the screen is for, not
  what the button does.
- Starting a review is always the same control: `ReviewActionButton` (an `ExpandableIconButton` that runs
  the preset in force, with the other presets on its right-click menu) in a toolbar or header, `ReviewPresetMenuItems` in a context menu, both in
  `Views/Components/ReviewActionButton.swift`. They offer **presets only**: a preset already carries its
  models and its effort, and two thoroughness dials on one menu made the choice harder, not finer. `ReviewPresetChoice.menuTitle`
  displays each choice's resolved effort and agent count, marks repository effort overrides, and leaves unknown
  size-based Auto values as size-based rather than claiming a fixed level. A plain
  click sends `ReviewRequest.default`, which `ReviewPresetStore.preset(chosen:repoPath:)` resolves to the
  repository's default or the one selected in Settings; the menu marks that one. Never wrap these in a `Menu`:
  macOS flattens a menu's label, which drops the capsule, the border and the label that grows on hover. Effort is still resolved
  behind it (`ReviewEffortSettings`) and is chosen in Settings, per repository or per preset.
- Actions on a finding come from one catalog: `FindingAction` (`Models/FindingAction.swift`) owns each
  action's title, SF Symbol, key, group and destructive role. Surfaces build a `FindingActionSet` (an
  action is offered only when it has a handler) and draw it with `FindingActionButton`,
  `FindingActionIcon`, `FindingActionStrip`, `FindingAgentMenu` or `FindingActionBar`
  (`Views/Components/FindingActionControls.swift`). Never type a symbol name for one of these actions
  in a view. `FindingActionsLayout` (Settings → Layout, `layout.findingActions`) picks the arrangement
  for the deck, the list row and the diff's inline card; `classic` keeps each surface's original
  buttons. `FindingActionTests` fails if an action reuses a status symbol (severity, confidence, type,
  verdict, GitHub thread) or another action's symbol or key.
- Row labels: a PR number is `PRNumberLabel`, a repository is `RepositoryBadge` and every state word (fate, Running/Queued/Failed, a watcher outcome, a commit SHA, a cost) is an `AppStatusBadge` with its `AppStatusTone` (`Views/Components/PRRowLabels.swift`). Do not hand-roll a pill out of padding, a background and a `clipShape`, and do not render a state as coloured text: one size and one shape for these in every list, or the same PR reads differently depending on which panel shows it.
- One click, one detail column: a click on any row opens its subject in the **detail column** and
  leaves the middle panel where it is; GitHub is always the right-click; a detail never opens in a
  sheet. `ContentView` keeps `selection` for the list in the middle and `detailRoute`
  (`DetailRoute`: review, pullRequest, reviewProgress) for the right, and Back/Forward restore the
  pair through `AppLocation`. `.reviewedPR` stays a sidebar destination and sets the detail route,
  because the tab bar and a notification tap both use it. `WorkItemDetailView` and
  `ReviewProgressSheet` take `isSheet`: it carries their close button and their minimum size, and
  a minimum size inside the column forces it wider than the window.
- Back/Forward occupy a reserved row above the middle panel. Keep navigation controls in the
  normal column layout so the hidden window title bar cannot float them over list headings or
  active review rows. Retain their keyboard shortcuts and accessibility labels.
- `ReviewWorkspace` owns `ReviewFindingState`, shared by the findings list and the diff window. Keyboard
  callbacks mutate its current observable array rather than an earlier render's array Binding.
  `RecommendationListView` owns native keyboard focus once; row focus is a visual ring.
  Its four severity groups use eager layout and explicit row IDs for nonanimated scrolling.
  Repeated Down/Up/J/K with Space must preserve other selections, keep the row visible and leave
  the app responsive. Offline discussion fixtures disable semantic model passes in their own
  entry point; production startup does not detect tests.
- Stepping through a list belongs to the detail column, not to a view inside it.
  `DetailNavigationBar` sits above whatever is open and walks `detailSiblings`, the ordered routes
  the panel handed over when it opened one (⌥← / ⌥→ do the same). Every panel supplies its own, so
  a review, a pull request and a running review all step alike, and `DetailRoute.key` is what finds
  the place: a `ReviewedPR` value is rewritten whenever findings are posted, so comparing whole
  routes would lose it.
- The open row is the selected row, and the detail column is the source of that truth: each list
  binds its selection to what `detailRoute` holds (`openItemID` / `openDetail` passed down by
  `ContentView`) and its setter opens what was picked, so the two cannot drift. Holding the
  selection in the list's own `@State` looks right until the detail moves by itself — the previous
  and next buttons inside `WorkItemDetailView` did exactly that and left the wrong row lit. Those
  buttons walk `pullRequestContext`, the filtered rows the person was looking at when they opened
  it, not the whole fetch.
- The open row is the selected row. Every list is a `List(selection:)` whose tag identifies the
  row's subject, and its `onChange` opens that subject on the right, so the highlight and the
  detail column can never disagree. Rows are therefore plain views with a `.tag`, not `Button`s: a
  button inside a selectable list swallows the click. The PR browser passes
  `selectionDisabled(isSelectionMode)`, because there the click ticks rows for a batch review.
- Row convention (reviewed, in-progress, queued, activity): no inline buttons. The row is a plain `Button` whose click opens the primary target (review sheet, review, or PR) and whose `.contextMenu` starts with `PRLinkMenuItems` (Open PR in Browser, Copy PR link) followed by the row's own actions. `ExpandableIconButton` is for toolbars and headers, not rows. New PR rows follow the same shape.
- The journal writes through `PRWatcher.scheduleJournalSave()`, a 300 ms debounce that hands a snapshot to a detached task. `WatcherJournal.save` encodes every kept event (300 of them, pretty-printed, ~176 KB) and rewrites the file, so the old per-event synchronous call stalled the main actor through a whole check.
- Notifications: `check()` collects `CheckNotice`s (needsYou, notReady, oversized, reviewed, failed) and `flushNotices()` sends one `sendWatcherSummaryNotification` per check via `PRWatcher.summarize` (single notice keeps its own title); skipped when `NSApp.isActive`. Watcher reviews pass `notifyPerReview: false` to `reviewPR`, so no per-review started/completed/failed banners. Tap → `SidebarSelection.watcherActivity`.
- Queue: `check()` decides every PR of a repository first, caps starts at `PRWatchSettings.maxReviewsPerCheck` (the rest are left unhandled for the next check), then runs them one at a time; `stop()` and `skipAll()` abort a queue in flight via `abortQueue`. `PRWatcher.queued` is shown in `ReviewsInProgressPanel` (sidebar `SidebarSelection.reviewsInProgress`) together with running/failed reviews; rows `ReviewInProgressRow` / `WatcherQueuedRow` live there.
- Readiness gate (`Services/PRReadiness.swift`): `PRReadinessChecker.fetch` runs `gh pr view --json isDraft,mergeable,reviewDecision,statusCheckRollup` plus a GraphQL `reviewThreads` query; `evaluate` (pure) returns `PRReadinessReport` with issues (failing/pending checks, conflicts, changes requested, unresolved threads with a Copilot count). `evaluate(ignoringThreadsBy:)` drops threads whose first comment is yours, so your own findings waiting on the author never make a PR unready; both callers pass `GitHubIdentityStore.current()?.login`. `PRWatchSettings.requireReady` (default on) makes `check()` skip such PRs: one notification and one `.notReady` journal event per change of `report.signature` (`notReadyFlagged`), no `handledHeads` entry so the PR is re-checked. `WatcherEvent.ownerMessage` drafts the note to the author (copy only, never posted). Digest group `notReady`.
- `NeedsMeSettings.selectedTeams(for:)` (UserDefaults `needsMe.selectedTeams`, lowercase slugs intersected with the identity's teams; the old `needsMe.includeTeamRequests` switch is read as "all teams" until a choice is saved) decides which team review requests count for the watcher and the Needs me filter. UI: `NeedsMeTeamsPicker` in the Watch pane lists the identity's teams as checkboxes with All/None and a Refresh that re-runs `GitHubIdentityStore.refresh()`.
- **Reminders on saved queries** — a saved query can send a daily/weekly notification at a chosen time; the notification opens that query. Queries with a reminder are grouped in their own sidebar section with their schedule, and each has a Test button that fires one now. `SavedGitHubQuery.reminder` holds `ReminderSchedule` (frequency, time, enabled); `NotificationManager` handles scheduling.
- Digest (`Services/WatcherJournal.swift`, `Views/WatcherDigestSheet.swift`): every outcome is a `WatcherEvent` in `watcherEvents.json` (cap 300); `WatcherDigest.build(events:since:)` groups events after `WatcherJournal.lastVisit` (reviewed wins over needs-you per PR). `PRWatcher.refreshDigest()` runs after each check and offers the sheet once per session via `showDigest`; `dismissDigest()` moves the last-visit mark. `ContentView` presents `WatcherDigestSheet` and opens reviews by id. The full journal is browsable in `WatcherActivityPanel` (sidebar `SidebarSelection.watcherActivity`, badge = new since last visit). Sidebar order under Reviews: Reviewed PRs, In progress, Activity. The app owns one `BatchReviewQueue.shared`, used by every window's saved query panels, In progress panel and sidebar badge; it saves its pending items (`SavedBatchReview`, `batchReviewQueue.json`) on every add or status change, and `ContentView.prepareLaunch` restores them once after `offerInterruptedReviewRecovery`, so a resumed PR is skipped as already running. Running items are not saved: the interrupted-review offer owns them; In progress shows pending batch items as Queued while running batch reviews appear through `ReviewedPRStore.reviewsInProgress`.

### Readiness gate on manual reviews (`Services/HeadlessPRReview.swift`):
- `reviewPR(readinessPolicy:)` takes `ReadinessPolicy` (`Services/ReviewTiering.swift`, alongside `OversizedPolicy`): `.ask` is the default, so every review started from a view is gated and the setting can silence it; `.skip` checks and refuses without any UI, which `BatchReviewQueue` passes; `.allow` does not check at all, which `PRWatcher` passes because it checked a moment earlier.
- The gate runs inside the `Task` in `reviewPR`, after the head lookup and before `startReview`, so it costs two gh calls only on a review someone clicked. `fetch` returning nil is "unknown", not "not ready".
- `confirmNotReadyReview` is an `NSAlert` with three buttons: Review Anyway, Copy Note to Author (`PRReadinessReport.ownerMessage`, copied to the pasteboard, then cancels), Cancel. Cancelling completes with `ReviewGateError.notReady(summary:)`. `PRReadinessReport.bulletList` renders the issues one per line.
- Required checks: `PRReadinessChecker.fetch` asks GraphQL for the threads and each check's `isRequired` in one call (`threadsAndChecksQuery`; a failed call falls back to `threadsQuery`) and `annotating` sets `Check.isRequired` by type, name and workflow. With at least one `isRequired == true`, a check that is explicitly `false` leaves `issues` and goes to `PRReadinessReport.nonBlockingChecks`; `nil` (unknown) and a repository with no required check keep today's behaviour. `signature`, `summary` and `ownerMessage` ignore `nonBlockingChecks`, so an optional failure never re-triggers the watcher. `HeadlessPRReview.fetchPRHead` annotates the head's rollup with `annotatingRequired` (one more GraphQL call per review), the review stages the failing optional checks in `ReviewCodeContext.failedNonBlockingChecks`, and `PRReviewPromptBuilder.nonBlockingChecksSection` turns them into a prompt section.
- Bitrise failures (opt-in): `FeatureFlags.bitriseEnabled` (`feature.bitrise.enabled`, default off) and the Keychain key `bitrise_token` (`CredentialStoreProtocol.bitriseToken`, edited in `BitriseTokenSettingsSection` under the toggle) gate `BitriseFailureLookup.attachFailures`, which `HeadlessPRReview` calls right after `failedNonBlockingChecks` (one lookup per distinct build, concurrent). `BitriseBuildReference` accepts only `https://app.bitrise.io/app/<app>/build/<build>` with plain slugs; the short `app.bitrise.io/build/<build>` form is skipped because the API has no build lookup without an app slug. `BitriseClient` sends GET only, `Authorization: <token>` with no prefix, 10 s timeout, and the transport is injectable for tests. It reads `/test-results?status=failed&status=error&limit=50` (nested suites, depth limit 12), then `/log/summary?status=failed` when no failed test case is returned. When every failed step carries only an exit status (or there is no failed step), it reads `/log` (the log tail chunks only, never the raw log), joins the chunks by `position`, strips ANSI codes and `[time]:` prefixes, and keeps lines such as `<id>: failed`, `(<id>) — failed` or `error:` (`BitriseClient.logFailureLines`, max 10 lines of 200 characters, one line per `<id>`); if that finds nothing, or a request fails, the step lines stay. Results land in `NonBlockingCheck.failures` and `nonBlockingChecksSection` renders up to 10 lines per check as untrusted one-line text. A lookup error keeps the lines found before it and adds one log line with the reason only.
- `PRReadinessSettings.warnBeforeManualReview` (`review.warnNotReady`, default on) switches it off; toggle in the "Before a Review" section of `Views/Settings/ReviewSettingsPane.swift`. Separate from the watcher's `requireReady` on purpose: one governs spending you can overrule in the moment, the other what runs unattended.

### Needs Me (`Services/GitHubIdentity.swift`):
- `GitHubIdentityStore` caches `gh api user` login and `gh api user/teams` (as `GitHubTeam` org/slug/name plus the flat `teamSlugs`) in UserDefaults for a day (`currentOrRefresh`); `parseTeams(tsv:)` is the pure parser. `GitHubRepositoryDiscovery.discover(identity:)` (`Services/GitHubRepositoryDiscovery.swift`) lists each team's repositories via `gh api orgs/<org>/teams/<slug>/repos` and merges them; `RepositoryDiscoverySheet` (Repositories pane, "From my teams…") adds the ticked ones as `ConfiguredRepository` entries. `GitHubIdentity.matchesReviewRequest` accepts logins and team slugs with or without the org prefix.
- `gh pr list --json … reviewRequests,assignees,isDraft` → `WorkItem.reviewRequests/assignees/isDraft`. `QueryInvolvement` (any / needsMe / mine) lives on `ParsedQuery`, `SavedGitHubQuery` (optional in JSON, default any) and `GitHubViewModel`; `GitHubService.filterResults` applies it via `QueryInvolvement.filter`. Without an identity nothing is filtered.
- UI: segmented picker in `GitHubQueryInputView` and `GitHubQueryEditorSheet`, summary in `GitHubQueryPanel`, `NeedsMeBadge` in `WorkItemRow`. Auto-review of needs-me PRs remains separate work.
- The GitHub tab runs through `GitHubServiceComposite` → `PRQuery` → `PullRequest`, not `GitHubService.listPRs` directly. `PRQuery.involvement` and the `PullRequest` fields `changedFiles/reviewRequests/assignees/isDraft` carry the data across; `GitHubViewModel.executeQuery` re-annotates overlaps and applies the involvement filter after conversion so the REST path (search results: assignees and draft only) is covered too.

### Review Notes (`Models/ReviewNote.swift`, `Services/ReviewNotesStore.swift`, `ReviewNotesSync.swift`):

- The Settings pane is titled **Notes & Findings**; internal `.notes` routing/storage identifiers remain stable.
- `GitExportFiles` is the shared mirror I/O boundary, including generated Markdown, full documents, feedback, review ledgers and verification ledgers. When encryption is enabled it writes only authenticated ciphertext with keyed opaque filenames. `EncryptedGitArchive` v1 uses PBKDF2-HMAC-SHA256 (600,000 iterations, random 32-byte archive salt) and CryptoKit AES-256-GCM, fresh nonces and authenticated format parameters. Application Support stores are unaffected. `ExportEncryptionSession` holds the password and derived keys in memory; an optional separate `com.verdi.export-encryption` Keychain entry remembers the password. Keychain writes update without deleting the old item first; errors retain the in-memory password and block missing-key exports. Passwords never enter UserDefaults, logs, process arguments or Git.
- Imports authenticate every encrypted file and validate paths before returning any plaintext to an importer. Settings Read back preflights all configured destinations and payload schemas before merging enabled record types. Wrong passwords/tampering cannot mutate local records. Existing plaintext files or history block encrypted writing/committing; migration/history replacement is separately reviewed. Do not implement automatic plaintext fallback or delete authoritative local records when keys are unavailable.
- `GitExportWorker` serializes encryption, archive checks, export writes and Git work away from the main actor. Manual actions use view-owned `.task(id:)` work with busy state and cancellation; `AutomaticReviewExports` coalesces automatic requests by record type and drains through ContentView's lifecycle task. Avoid spawning a fire-and-forget task for each store change. Read archive files authenticates the archive and lets the user explicitly save one readable JSON/Markdown copy outside archive and Git folders; it never changes the encrypted source or imports local records.
- `ReviewNote` is the app's own knowledge about reviewing a repository: `repoPath` (nil = everywhere), `covers` path globs, `text`, `origin` (handWritten / learned(prNumber:) / imported), dates, `isEnabled`, and `deletedAt`. Deletion is a tombstone, never a removal, so an import cannot resurrect it. `applies(toRepo:changedFiles:)` decides whether a review carries it.
- `GlobPattern` translates the glob subset (`*` within a segment, `**` across, `?`) into an `NSRegularExpression`; `**/` also matches zero folders. `fnmatch` was not used because it has no `**`.
- `ReviewNotesStore` (MainActor, Observable, `reviewNotes.json`, envelope v1) is the source of truth. `merged(existing:incoming:)` is nonisolated and pure: unseen notes are added, known ones win on `updatedAt`, and a tombstone is just another update.
- `ReviewNotesSync`, `ReviewMemorySync`, and `ReviewLedgerSync` mirror notes, opt-in accepted/rejected findings, and the metadata-only review ledger into one git destination. `ReviewNotesSyncMode` is `.dedicated` (one folder, typically its own repository) or `.inRepository` (a folder inside each clone, default `.review`; unscoped notes/feedback cannot be placed and are reported). The files are `<owner>__<repo>.json` plus generated `.md` for notes, `.feedback.json` for feedback, and `.reviews.json` for the compact ledger. Markdown is never read back. `ReviewNotesCommitPolicy` defaults to `.never`: the app writes files and stops, and `git add` is scoped to the configured mirror folder so nothing else is committed. Pushing happens only when explicitly chosen.
- `HealthChecker.notesSyncCheck` reports the target: an error when a note cannot be placed or when the commit policy needs a git repository the target is not inside, a warning when nothing versions the copy, otherwise the path and the count. `notesSyncStatus` gathers on the main actor and probes git off it, so the check itself stays pure.
- Nothing feeds notes into a prompt yet. That belongs with the reviewer-configuration work, deliberately kept separate from how they are stored.

### Review Memory (`Models/ReviewMemory.swift`, `FeedbackStore`):
- `postSelected` in `RecommendationListView` collects the posted findings and applies them **once**: one pass over the `recommendations` binding, one `FeedbackStore.addAcceptances`, one `markRecommendationsPosted`. Mutating either store inside the per-comment loop re-rendered the whole review screen and rewrote `acceptedRecommendations.json` for every comment, which is what a nine-comment post used to do.
- `ReviewScreenDataLoader` reads and parses the saved review, including legacy resolved findings, on its actor before returning the review-screen snapshot; list and diff views consume that preloaded result. `ReviewSummaryView` parses in a cancellable detached task keyed by `content`, not `init` or the main actor. The view is constructed on every render of the review screen, so parsing in `init` put a full markdown parse on the path of every unrelated state change.
- Posting a finding records an `AcceptedRecommendation` (`FeedbackStore.addAcceptance`, file `acceptedRecommendations.json`); rejections now carry `repoPath` (optional). `ReviewMemory.promptSection(repoPath:accepted:rejected:)` groups by type (min 2 entries, 3 examples, distinct reasons) into "Acts on / Ignores"; with `outcomes` (settled PRs only) only a fixed finding counts as acted on, while ignored, pushback and deferred posted findings join the rejections under "Ignores", each line carrying both counts, and a finding with no outcome counts neither way, from the reviewed repository only (`ReviewMemory.scope`). A repository with no history of its own gets no section: another repository's titles, reasons and author replies can belong to another client and reach another provider account. `scope`/`belongs` also accept the repository's own earlier names (`ConfiguredRepository.previousRepoPaths`, set in the repository editor's "Previous names" field or with `verdi repos set OWNER/REPO --previous-name OLD/REPO|none`, repeatable), because a rename or a move to another owner leaves the recorded `repoPath` and PR URLs under the old name; the callers (`HeadlessPRReview`, `ReviewMemorySection`) pass them and nothing is looked up over the network. Records without `repoPath` are placed by `PullRequestLink` from their `prURL`; records with neither are left out. Only the Insights overview (nil `repoPath`) spans repositories. `FeedbackStore.feedbackPromptSection(repoPath:)` = memory + the recent-rejections list; `HeadlessPRReview.reviewPR` passes the repo. Viewer with clear buttons: `ReviewMemorySection` in Insights.

### Insights (`Services/CalibrationReport.swift`, `Views/Settings/InsightsSettingsTab.swift`):
- `CalibrationLoader.sample(for:store:)` flattens a review (entry usage, parsed recommendations from the markdown, pack tier/models, investigation verdicts, `findingOutcomes`) into `ReviewSample`; `CalibrationReport.build(from:)` aggregates per `RecommendationType` (`AreaCalibration`, precision = confirmed/(confirmed+refuted)), per tier (`TierCalibration`, averages and model mix) and `IncrementalCalibration`. Pure and tested; the tab is read-only with a 30/90/all-time picker.

### Health Panel (`Services/HealthCheck.swift`, `Views/Settings/HealthCheckSection.swift`):
- A check can name its own fix: `HealthCheckResult.fix` is a `HealthFix` (`addCloneFolder`,
  `chooseNotesFolder`) that `HealthCheckSection` turns into a button, so a missing folder is
  answered where it is reported instead of in another pane. The checks stay pure and name the fix;
  the view performs it through `CloneFolderPicker` / `NotesFolderPicker`, which the Review and
  Notes panes use too.
- `HealthChecker.run` gathers inputs (gh + `GitHubCLISessionProbe`, provider `--version`, `GitHubIdentityStore`, `LocalCloneSettings`, `LocalCloneLocator`, `ReviewWorktreePool.slotSummary`) and the pure `*Check` functions turn them into `HealthCheckResult`s (ok/warning/error/info). Own Settings pane (`HealthSettingsTab`); runs on appear and on demand.

### Repository Review Guidance (`Models/RepositoryReviewGuidance.swift`):
- `ConfiguredRepository.reviewGuidance` (optional): `instructions`, `files` (paths from the repo root), and `instructionFiles`/`loadMCPServers`/`restrictTools` overrides. `ReviewAgentContextSettings.configuration(for:)` resolves overrides into `ReviewAgentContextConfiguration`, which `HeadlessPRReview` passes to `MultiAgentReviewOrchestrator.execute(agentContext:)` and on to `PRReviewProvider.buildArguments(…, agentContext:)` (5-arg overload; the 4-arg form uses the app setting). `ReviewGuidanceLoader.load` reads the files at the merge base (`git show <mergeBase>:<path>` in the worktree, or GitHub at the merge-base SHA) into `ReviewCodeContext.guidance`, never the PR head: the prompt tells agents to follow guidance, so a PR could otherwise rewrite its own review rules. Files the PR adds or edits are listed in `ReviewGuidanceSnapshot.changedByPR` and the prompt reviews those edits as code; `PRReviewPromptBuilder.guidanceSection` pastes them ahead of the preset (budget `ReviewGuidanceSnapshot.budget`). Log lines: "Repository guidance: …" and "Review basis: …". UI: `ReviewGuidanceEditor` disclosure in the repository editor.

### Agent Context & Retry:
- `ReviewAgentContextSettings` (`Services/Constants.swift`): `instructionFiles` (`InstructionFileScope` none/project/projectAndUser → `--setting-sources` "" / "" / "user"; project and projectAndUser add `--add-dir . --settings {"env":{"CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD":"1"}}` so the checkout's CLAUDE.md files load), `loadMCPServers` (off → `--strict-mcp-config`), `restrictTools` (default on → `--tools Bash,Read,Grep,Glob`; off also pre-approves Task/WebFetch, so the UI calls it web access). The `project` and `local` setting sources are never loaded: they are `.claude/settings*.json` in the PR checkout, and print mode skips the trust dialog, so their hooks ran and their `env` applied on the reviewer's Mac (verified with Claude Code 2.1.319); `--allowedTools` does not gate hooks. `cliArguments` are appended by `ClaudeCodeProvider.buildArguments` before `--model`/`--effort`; the dedup pass always runs with no instruction files and no MCP. The checkout holds the PR's own instruction files, so `ReviewContextPreparation.guardingInstructions` sets `ReviewAgentContextConfiguration.skipsRepositoryInstructions` (no `--add-dir`) when `changedInstructionFiles` finds a CLAUDE.md, AGENTS.md or `.claude/` path the PR changes, from the changed files plus `git diff --name-only <merge base> HEAD` in a checkout; a re-review that cannot compare skips too. Review, Investigate and finding questions apply it after preparation. Codex (`loadsRepositoryInstructionsItself`) cannot skip AGENTS.md, so it gets a logged warning and no claim. That warning is saved as `ReviewContextPack.instructionWarning`; `instructionWarningNotice` is its text for a person who posts, shown by `ReviewEvidenceNotice` as an `AppMessageBanner` under the review header and returned as `warning` by `verdi results` and by the dry run of `verdi post` and `approve`. It holds the watcher's automatic post and never blocks a confirmed manual post. Logged as "Agent context: …". UI: `ReviewAgentContextSection`.
- `OrchestratorError.isTransient` classifies provider errors (API error, overloaded, 5xx, timeouts) and both execution paths retry such a failure once, never after a Stop or a max-turns/budget stop.

### Multi-Agent Reviews:
- `MultiAgentReviewOrchestrator` takes `prSize` from the caller (no extra `gh pr view`), logs the plan, runs one agent per group in parallel with `group.model`
- `ReviewMerger.prepare` → heuristic tiers (ID, fuzzy same-file ±5 lines, cross-area ±10 lines) → `SemanticDeduplicator.run` (optional) → `ReviewMerger.assemble`; `merge` is the sync composition used by tests
- Focus areas: Bugs, Security, Performance, Style, Testing, Error Handling, Documentation, Simplification

### Provider Configuration (`Services/ClaudeConfig.swift`, `PRReviewProvider.swift`):
- `ClaudeConfigSettings.choice` (`cliDefault` / `personal` / `custom`, UserDefaults `claude.config.*`) and `CodexConfigSettings.homePath` (`CODEX_HOME`) resolve repository overrides before their app defaults. `ExecutableFinder.configureEnvironment(for:repoPath:)` applies only the selected provider's configuration, so a shell's unrelated credentials cannot leak into a review. Claude's default *removes* `CLAUDE_CONFIG_DIR`; Codex's default removes `CODEX_HOME`. Claude processes get the chosen configuration's `settings.json` `env`, which some scopes need because they pass `--setting-sources ""`; `ClaudeConfigSettings.applySettingsEnvironment` first drops inherited `AWS_*`, `ANTHROPIC_*`, `CLAUDE_CODE_USE_*` and `CLAUDE_CODE_OAUTH_TOKEN`, so a token from the launch environment never shadows the file. Claude parses `oauthAccount` from `.claude.json`; Health surfaces provider availability and repository-specific configuration. UI: the Review pane owns app defaults and the Repository editor owns explicit overrides.

### Semantic Duplicate Check (`Services/SemanticDeduplicator.swift`):
- Only findings sharing a file (or all general ones) form `DedupCandidateGroup`s; skipped when none
- Prompt lists them numbered per file; model answers `{"duplicates": [[n, n], ...]}`; `parseResponse` drops cross-file, single, repeated or out-of-range numbers
- Runs `claude --print --output-format json --tools "" --no-session-persistence [--model …]`, registered with `ReviewProcessRegistry` so Stop kills it; 90 s timeout; any failure keeps the heuristic result and logs a note
- Toggle `ReviewDedupSettings.useModelPass`; model `ReviewModelSettings.dedupModel` (default `haiku`); only when the provider is `ClaudeCodeProvider`

### Models (`ReviewModelSettings` in `Services/Constants.swift`):
- Built-in `ReviewPreset` plans pin provider models instead of falling through to the app or CLI default: Quick = one Sonnet/Sol at low effort; Balanced = one Opus/Sol at medium effort across bugs, security, error handling, performance and tests; Deep = two groups led by Bugs (Fable/Astra) and Performance (Sonnet/Sol) at high effort; Exhaustive = four groups led by Bugs, Security, Performance and Style (Claude Fable/Fable/Opus/Sonnet; Codex Astra/Astra/Sol/Luna) at high effort. Specialist Security is one Opus/Astra agent at high effort. `ReviewTiering.fixedGroups` supplies the two- and four-agent partitions; `forcedTier` still wins for explicit watcher behavior.
- Empty string = inherit the CLI default (no `--model`); otherwise `fable`/`opus`/`sonnet`/`haiku`, or a full name such as `claude-fable-5`, which the CLI also accepts
- Per focus area, single pass, and dedup. **`defaultAgentModels` names every area on purpose**: inheriting meant the same review ran on a different model depending on which Claude configuration it used, so the reasoning areas are pinned to `fable`, Style/Testing/Simplification to `sonnet`, Documentation and dedup to `haiku`. Single pass defaults to `fable`; a stored value (commonly `opus`, cheaper for a pass that covers everything) wins over it.
- A preset overrides both: `ReviewPreset.agentModels` (sparse, keyed by `ReviewFocusArea.rawValue`) and `singlePassModel`, resolved by `preset.model(for:)` / `preset.resolvedSinglePassModel` and injected through `ReviewTiering.plan(model:)`. An area the preset omits keeps the app default, so a preset can raise the reasoning areas without dragging the cheap ones up.
- UI: `ReviewModelSettingsSection` in `Views/Settings/MultiAgentSettingsSection.swift`, and the per-preset rows in `ReviewPresetSettingsSection`
- `ReviewPresetSettingsSection` puts Delete beside the picker for custom configurations, confirms removal, and cancels any pending custom-instructions save before changing or deleting the selection. Built-in configurations expose Reset and provider-specific model tuning. `ReviewPresetStore` applies built-in defaults version 2 once to saved built-ins, preserving custom instructions and thresholds while replacing old strategies, focus areas, effort and models; custom configurations are untouched.
- Effort: `ReviewEffortSettings.effort(for:repoPath:reviewOverride:presetEffort:)` → `--effort low|medium|high|xhigh|max` via `buildArguments(prURL:prompt:model:effort:)`; logged per run. Named defaults: Quick low, Balanced medium, Deep/Exhaustive/Security high. Custom Auto configurations fall back to the size plan's low/medium/high/xhigh mapping. **Four levels of choice, narrowest first**: the review's own, then `ConfiguredRepository.reviewEffort`, then `ReviewPreset.effort`, then the plan mapping. The pure form `effort(reviewOverride:repositoryEffort:presetEffort:tierEffort:)` is the tested one. `""` is a real answer meaning "send no flag", distinct from nil meaning "defer to the next level".
- `ReviewEffortSettings.explanation` is the help text shown beside every effort control. The CLI documents the list of levels but not what they do, so it says only what is verifiable; `ultracode` is deliberately not offered.

### Per-repository identity (`Services/RepositoryOverrideIndex.swift`, `GitHubCLIAccounts.swift`):
- `ConfiguredRepository` carries `githubAccount` or `githubTokenProfileID` for GitHub auth, `reviewProvider` plus custom-command fields, `claudeConfig`/`claudeConfigPath`, `codexHomePath`, `reviewEffort`, `defaultPresetId` and `previousRepoPaths`, all optional (or empty by default) so older `repositories.json` files load unchanged.
- `ConfigurationStore` publishes them to `RepositoryOverrideIndex` on `load()` and every save. The index is a lock-guarded snapshot **because the store is `@MainActor` while the environment for a subprocess is assembled wherever the call happens**; never make these resolvers main-actor only.
- `GitHubCLIAccounts` reads `gh auth status` (`parseAccounts`, pure) and `gh auth token --user <login>`, cached per process and dropped whenever the account list is re-read. `available()` and `fetchToken(forAccount:)` run gh through `AsyncProcessRunner`; the synchronous `token(forAccount:)` is a blocking bridge for command-environment setup only. `VerdiApp` calls `available()` once at launch so `GitHubAccountRouter` has a reach snapshot before the watcher runs; a refresh keeps the previous snapshot until the new one is stored. `validToken(from:)` rejects gh's prose, for example "no oauth token found for github.com account …", which would otherwise land in `GH_TOKEN`.
- A repository can select a `gh` account or a Keychain PAT profile. `ExecutableFinder.tokenEnvironment(accountToken:mode:instanceToken:)` keeps repository identity ahead of the app-wide mode. REST requests resolve the same repository's PAT profile or selected CLI account; missing REST credentials fall back to CLI. `HealthChecker.repositoryAccountsCheck` flags a selected gh account that is no longer available.
- `PRReviewProviderSettings.resolvedType(forRepoPath:)`, `ClaudeConfigSettings.resolved(forRepoPath:)` / `apply(forRepoPath:to:)`, and `CodexConfigSettings.resolvedHomePath(forRepoPath:)` follow the same repository-first rule; the orchestrator logs the resolved configuration, not the app-wide one.
- `ReviewPresetStore.preset(chosen:repoPath:)` resolves the preset: the review's choice, the repository's `defaultPresetId`, then the selected one. A stale id falls through rather than failing.
- `ClaudeCodeProvider.deniedTools` passes `--disallowedTools` with `Bash(gh:*)`, the specific gh entries, `git push`, `git config` and `git -c`. PR text is untrusted and can instruct the agent, and any gh call can print the token in its environment, so agents run no gh and get no `GH_TOKEN`. `Bash(verdi:*)` is denied too, and `CLICommandServer` refuses `post`, `approve` and `comment` from a peer that descends from the app (`CLIPeerOrigin`), and also every request for which `CLIRequest.changesSettingsOrSavedState` is true: `repos add|remove|set`, `skip`, and `watcher pause|resume|check`. Reads, `review` and `stop` stay open to such a peer. No CLI command writes `cli.allowPosting` or the watcher's automatic posting, automatic approval, dry run or author settings; keep it that way. Built-in agents inherit only the `ReviewAgentEnvironment` allowlist; `configureEnvironment` still adds the repository's token for custom commands. An agent that could not see a repository was observed running `gh auth switch`, which changes the account for every program on the machine. File access is confined by leaving Read/Grep/Glob off the allow list (see Providers above); personal settings loaded with the "Repository + personal" scope can still widen it with their own allow rules or `additionalDirectories`.

### Command Log (`Services/CommandLog.swift`):
- `ExecutableFinder.configureEnvironment` calls `CommandLog.track(process)` for every launch. `track` is `nonisolated static`: it registers the `Process.didTerminateNotification` observer synchronously on the calling thread (before the process can exit) and hands the record to the main actor without blocking, so process launch never waits on the main run loop; a fast process that exits before the record lands is completed via `pendingCompletions` when the record is installed. `CommandLog.redact` drops `-p` prompt bodies, `--body` text and token-shaped strings; `shellLine` quotes for Terminal; `hint(stderr:)` maps 307/404/401-403/422/429 to a likely cause. `ExecutableFinder.describeFailure(process, stderr:)` builds "message · Command: … · Likely cause: …" for `GitHubError.cliError`; the posting banners show it with Copy details. UI: `RecentCommandsSection` in the Debug pane.

### Session log and bug reports (`Services/Logging/LogRedactor.swift`, `BugReport.swift`):
- `CommandLog.finish` records every finished command as a `networkSuccess`/`networkFailure` event (service "cli", operation = executable, summary = scrubbed shell line); `ExecutableFinder.describeFailure` records an `errorNonFatal` with the scrubbed message. `LogRedactor.scrub` replaces `/Users/<name>` and `/home/<name>` with `~`, e-mails with `<email>`, and gh/GitHub PAT/Anthropic/Slack tokens plus Authorization headers and token query parameters with `<token>`; repository names and PR numbers are kept on purpose. `BugReport.compose()` (MainActor) = versions + settings summary (no account names) + `HealthChecker.run` + last 60 commands + `SessionRecorder.exportReadable()`, scrubbed as a whole. Button: Debug pane, "Copy bug report". Anything new that logs free text should pass through `LogRedactor.scrub`.

### Moved Repositories (`Services/RepositoryNameResolver.swift`):
- `RepositoryNameResolver.shared.canonicalPath(for:)` (`gh repo view --json nameWithOwner`, cached per process) is called by `GitHubService.postPRComment` / `postInlineComment` before any write: GitHub redirects reads from an old path but answers a POST with 307, which `gh api` does not follow. `HealthChecker.movedCheck` warns when the configured path differs from the canonical one.

### Local Clones & Review Worktrees:
- Slot matching resolves symlinks so the Verdi migration alias matches Git's legacy physical paths. Missing slots with dead Verdi locks are unlocked from the clone and their registrations removed before recreation; live and foreign locks remain busy.
- `LocalCloneLocator` (`Services/LocalCloneLocator.swift`) resolves the clone for a `ConfiguredRepository`: a valid `localPath` wins, else it scans `LocalCloneSettings.searchRoots` (default `~/WorkProjects`, depth 2) reading `.git/config` directly (no git subprocess) and matching `origin` to `owner/repo`. Ranking: exact owner match > same name under another owner (org move, accepted with a note) ; main clone > linked worktree ; shallower ; alphabetical. Scan results cached 30 s. A configured-but-broken path returns nil on purpose so Settings can show why.
- `ReviewWorktreePool` (actor, `Services/ReviewWorktreePool.swift`): up to `maxSlotsPerRepository = 4` slots at `~/Library/Application Support/Verdi/worktrees/<owner>__<repo>/slot-N`. `acquire` validates the clone, `git fetch origin pull/N/head <base>`, classifies slots from `git worktree list --porcelain` (leased here / locked by a live foreign pid / dirty ⇒ busy), reuses a same-branch slot with fetch+`checkout --detach`+`reset --hard`+`clean -fdq -e .verdi`, else any free slot, else creates one with `worktree add --detach`; `fresh` recreates. Slots are locked via `git worktree lock --reason "Verdi pid=…"` while leased. `release` unlocks; `removeAll` removes idle slots and refuses locked ones; `isStaleLock`/`unlockStaleLocks` clear locks whose owning pid is dead (run at launch from `ContentView.onAppear` for every repo with a clone, and from the "Unlock stale locks" button).
- `.verdi/` inside a worktree holds staged context and is excluded via `.git/info/exclude`. API-mode reviews stage the same files in `FileManager.temporaryDirectory/VerdiReview/<repo>-<pr>-<uuid>`. A review of a repository with no local clone emits `ReviewProgressEvent.withoutLocalClone` and saves `ReviewContextPack.reviewedWithoutLocalClone`; `LocalCloneNotice` shows the notice in review progress and on the saved review, and its Clone Locally… action reuses `FirstRunSetupReadiness` (`\.localCloneReadiness`, fixture doubles in the fixture app).
- PR description evidence (`Services/PRDescriptionEvidence.swift`): after `prepare`, `PRDescriptionEvidenceStager.stage` reads `body` and `body_html` with one `gh api` call (media type `full+json`), takes GitHub attachment links from the HTML (`PRDescriptionMediaParser`; signed links, so downloads carry no token and must never be logged), and writes `image-N.<ext>` and `video-N-frame-M.jpg` under `<context>/description/`. The image type comes from the bytes; SVG is refused. `clear(in:)` runs before every review because a worktree slot keeps `.verdi/`. `ReviewCodeContext.descriptionEvidence` feeds `PRReviewPromptBuilder.descriptionSection`; the summary is saved on `ReviewContextPack.descriptionEvidence` and drawn by `ReviewEvidenceNotice`. The switch is `ReviewContextSettings.readDescription` with the override `RepositoryReviewGuidance.readDescription`; staging media needs `ReviewProviderCapabilities.imageInput`.
- Stacked PRs (`Services/PRStack.swift`): `PRStackStager.stage` lists the repository's open PRs once (`gh pr list` with `headRefName,baseRefName,isCrossRepository`), takes the PR whose head is the reviewed PR's base and up to `maxAbove` PRs whose base is its head, and writes `pr-<n>.diff` under `<context>/stack/` (cleared before every review). `ReviewCodeContext.stack` feeds `PRReviewPromptBuilder.stackSection`; `ReviewContextPack.stackedPRs` records them for `ReviewEvidenceNotice`, and `[StackedPR].stackNote` goes before the review Markdown (also before an incremental composition) so the posted summary carries it. The pack's `headSha`, `mergeBaseSha` and `changedFiles` still describe the reviewed PR only. The switch is `ReviewContextSettings.readStackedPRs` with the override `RepositoryReviewGuidance.readStackedPRs`.
- `ReviewCodeContext` carries checkoutPath, SHAs, diff, changedFiles, contextDirectory, inlinedFiles/omittedFiles/filesDirectory; `inlineDiffLimit = 80_000` chars; `workingDirectory` = checkout or context dir (used as the CLI cwd).
- `ChangedFileInliner` (`Services/ChangedFileInliner.swift`) reads changed files once for all agents: `select` keeps diff order under `ReviewContextSettings.inlineFilesBudget` (150 KB) / `perFileLimit` (60 KB), skips binaries and project/asset files, and gives up above `maxFileCount` (40). `load` reads from the worktree; `fetchFromGitHub` uses `gh api …/contents/<path>?ref=<sha>` (4 at a time) and writes copies to `<tempdir>/files/`. The prompt's "CHANGED FILE CONTENTS" block tells agents not to re-read them. Toggle: `ReviewContextSettings.inlineChangedFiles`.
- Settings: `ReviewWorktreeSettings.useWorktrees` / `recreateForNextReview` (one-shot), `LocalCloneSettings.searchRoots`.

### Live Progress, Cost & Stop:
- `ClaudeStreamParser` turns stream-json lines into `.text` / `.toolCall(ReviewToolCall)` / `.result(text, isError, usage)`; `parseUsage` reads `total_cost_usd`, `usage.*`, `duration_ms`, `num_turns`, `modelUsage`
- `ReviewProgressEvent` → `ReviewedPRStore.applyProgress` → `ReviewInProgress` (phase, per-agent state/usage, capped `ReviewLogEntry` list) → `ReviewProgressSheet` / `BatchReviewProgressView`
- `ReviewPhase`: preparing → singlePass | runningAgents → merging → deduplicating → saving → finished
- `ReviewUsage` (`Models/ReviewedPR.swift`) is summed across agents and the dedup pass and stored on `ReviewedPR.usage`; formatting pinned to `en_US`
- Codex reports tokens only. `CodexPricing.rate(for:customRates:)` takes a rate typed in Settings (`CodexCostRates`, key `review.codex.costRates`, exact model ID, case-insensitive; an empty ID is the Codex default, the runs with no `--model`) before the built-in table. `CLIStreamState` reads the rates once per Codex process and hands them to `CodexStreamParser`. Verdi does not read `config.toml` to name the default model.
- `ReviewProcessRegistry` tracks every `Process` per review key; `cancel` sends SIGTERM then SIGKILL after 2 s; `OrchestratorError.cancelled` = "Stopped by user". Stop buttons live in the review sheet and batch rows (`BatchReviewQueue.stop(reviewId:)`).

### Batch Review:
- `BatchReviewStatus` has `.skipped(String)` beside `.failed(String)`; `BatchReviewQueue.status(for:)` maps `ReviewGateError.oversized`/`.notReady`/`.noNewCommits` to a skip and everything else to a failure, so a gate never reads as a broken review. `.notReady(issues:)` carries the issue list, stored on `QueuedReview.readinessIssues` so the row can offer `PRReadinessReport.ownerMessage`. `outcomeSummary` is the closing line; `isFinished` counts skips.
- `BatchReviewQueue` manages concurrent reviews
- A batch review has no `ReviewInProgress` until `startReview`, and a gate or a Stop ends it before that. `BatchProgressRow.rows(queue:tracked:)` (`Views/ReviewsInProgressPanel.swift`) gives the In progress panel those rows: waiting, Starting (in progress with no store entry), and Not reviewed (skipped, or failed with no store entry) with the reason, until `dismiss(reviewId:)` / `dismissNotReviewed()`. `enqueue(reviews:)` replaces a finished entry with the same id; kept, it made a second request for that PR do nothing.
- Overall batch-review concurrency (1-5, default 2) with an optional lower cap per repository
- Progress notifications via `NotificationManager`

### PR Diff View:
- The diff opens in its own window: `ReviewDiffWindowScene` (`Views/ReviewDiffWindow.swift`) is a `WindowGroup(for: UUID.self)` keyed by review id, so `openWindow(id: ReviewDiffWindow.windowID, value: review.id)` brings an open window forward instead of opening a second. The main window group keeps no id (see `VerdiAppDelegate`). The review screen sets `ReviewWorkspace.diffTarget` before opening the window to scroll it to a file and line. The window shows `PRDiffView(showsFileSidebar: true)` with an inspector for findings, discussion (`ReviewConversationView`) and review notes. The fixture app registers the same scene.
- Posting from the findings list and from the diff uses a bottom bar that exists only while something is selected, posting or verifying. There is no per-file post control.
- `PRDiffView` / `SideBySideDiffView` for side-by-side diff rendering
- `DiffFetcher` + `DiffParser` + `DiffCache` for diff data
- `CommentEntryView` for inline comments with severity levels (critical, warning, suggestion, nitpick)
- `DiffCommentViewModel` manages recommendation accept/reject workflow
- `FeedbackStore` tracks rejected recommendation feedback for AI improvement

## Credential Management

**CredentialStore.swift** - GitHub tokens in Keychain; `GITHUB_REPO` can set the default repository from the environment or shell config

### Storage Hierarchy:
1. Keychain (service: "com.verdi.credentials"), key `github_token` (legacy) or `<instance prefix>_token`; all keys live in one `all_credentials` item. `CredentialStore.unifiedLoadDecision` decides a cold load: the current item wins once it exists; the old `com.worksummary.credentials` item is migrated only while the current one is absent and deleted after the current item holds the credentials. A read that fails with anything but `errSecItemNotFound` (locked Keychain, denied prompt) writes nothing and blocks saves until a later read succeeds. Writes use `SecItemUpdate`, then `SecItemAdd` on `errSecItemNotFound`.
The default connection mode (gh CLI session) needs no token at all; see GitHub Integration above. `github_repo` in the Keychain / `GITHUB_REPO` in the environment or shell config name a default repository. GitHub token modes use only the token saved in Settings; inherited shell token variables are cleared.

## Persistence

**StorageProvider Protocol** - Abstraction for testability

### Production Storage:
`ApplicationSupportStorage` writes to `~/Library/Application Support/Verdi/`

### Files:
- `repositories.json` - Configured GitHub repos
- `savedQueries.json` - Saved GitHub queries
- `reviewedPRs.json` - Completed PR reviews
- `reviews/*.md` - Individual review content (markdown)
- `reviews/*.context.json` - Context pack per review (agent summaries, session ids, SHAs, changed files, tier)
- `reviews/*.investigations.json` - Verdict, evidence and fix per investigated finding
- `reviewPresets.json` - Custom review presets
- `rejectedRecommendations.json`, `acceptedRecommendations.json` - Feedback that builds review memory
- `watcherEvents.json` - The watcher's journal (cap 300 events)
- `worktrees/<owner>__<repo>/slot-N` + `slot-N.json` - Pooled review worktrees and their PR metadata

Every file is wrapped by `StorageSchema` (`Services/StorageSchema.swift`): `{"schemaVersion": n, "payload": …}`. Each store declares `static let schemaVersion` and calls `StorageSchema.decode(_:from:version:decoder:migrate:)` / `StorageSchema.encode(_:version:encoder:)`. Bare pre-envelope files decode as version 0 and are rewritten enveloped on the next save. To change a file's shape: bump the store's version and pass a `migrate` closure that rewrites the payload JSON one step at a time. Newer files still load when their payload decodes; otherwise `StorageSchema.Error.newerThanSupported` is thrown and logged.

Review preferences are `UserDefaults` keys: `review.worktrees.*`, `review.clones.searchRoots`, `review.models.*`, `review.dedup.modelPass`.

## Key Patterns

### Loading State Pattern
Prevents UI timing issues where summary appears before results list updates:
```swift
// Check both loading AND empty results for initial state
if isLoading && results.isEmpty {
    ProgressView("Searching...")
}
```

### Custom Codable for Migration
Handle missing fields in persisted data:
```swift
init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    serviceType = try container.decodeIfPresent(GitServiceType.self, forKey: .serviceType) ?? .github
    localPath = try container.decodeIfPresent(String.self, forKey: .localPath)
    // ... other fields with defaults
}
```

### Query Result Caching
`QueryResultCache` provides in-memory caching keyed by query ID for quick sidebar switching.

## Code Style Guidelines

### Test isolation belongs to targets and dependencies

Never add XCTest detection, test environment checks, test-bundle inspection or test-specific
startup/view branches to production code. Unit and integration tests link `VerdiCore`
(module `Verdi`) without an application host. Layout tests explicitly create individual
views using injected dependencies; full offline UI flows launch `VerdiFixtureApp`.
Native `VerdiUITests` target that fixture executable and copy build-generated seeds into
a disposable directory per test. Fake credentials replace Keychain access. Views must use
`CredentialStoreProvider.shared`, never construct a Keychain-backed `CredentialStore()` during
view initialization. Explicit live account/Keychain validation remains separate from smoke tests.

The production `Verdi` application target compiles only `VerdiLauncher`, which calls
the public `VerdiApp.main()` from the shared framework. The shared framework compiles the
actual production models, services and views once for the app and tests; it excludes fixture
doubles. Framework resources use `VerdiResources.bundle`; executable metadata uses
`Bundle.main`. Preserve app bundle identifiers, storage keys and existing test imports.

- Use `@Observable` macro, NOT `ObservableObject`
- Mark `@Observable` classes with `@MainActor`
- Use `async/await` for application coordination. The subprocess runner uses a bounded
  OperationQueue and concurrent GCD pipe readers deliberately: blocking Foundation I/O must not
  occupy MainActor or Swift's cooperative executor. Document comparable compatibility bridges.
- Prefer `foregroundStyle()` over `foregroundColor()`
- Use `clipShape(.rect(cornerRadius:))` over `cornerRadius()`
- Extract view logic into separate `View` structs, not computed properties
- Use `localizedStandardContains()` for user-input text filtering

## Project Generation (XcodeGen)

`Verdi.xcodeproj` is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`). Sources are directory globs, so **a new Swift file only needs to exist under `Verdi/`, `VerdiTests/` or `VerdiIntegrationTests/`**; then run:

```bash
cd Verdi && xcodegen generate
```

Do not edit `project.pbxproj` by hand or by script; change `project.yml` and regenerate. The generated project and the shared schemes are committed so the app builds from a fresh clone without XcodeGen installed.

### Language mode
- Every target is Swift 6 (`SWIFT_VERSION: "6.0"` in `project.yml`). Keep observable stores on `@MainActor` and cross-actor protocols `Sendable`. Prefer actor-owned test state or immutable fixtures. Mutable test mocks need an explicit synchronization or actor-isolation invariant before using `@unchecked Sendable`; do not introduce shared `nonisolated(unsafe)` test state. Freeze captured mutable values into `let`s before task-group or dispatch closures.
- Review sessions are retained by `ReviewSessionTasks` until completion; Stop cancels registered
  owners as well as provider processes. `ReviewEventDelivery` provides one ordered consumer joined
  before final state publication. `InvestigationArchive` serializes result transactions and
  `VerificationCheckpointWriter` coalesces app-owned history checkpoints. Notes expose failed saves
  and retain edits; unreadable notes files cannot be overwritten by an empty fallback.
- Provider adapters/parsers and the prompt builder live in separate files. Code preparation has
  injected fetch dependencies and settings, and releases acquired worktree leases on staging
  failures. Export operations capture immutable `ReviewExportConfiguration` through a task-local
  scope; mirror tests supply scoped settings and temporary `ReviewedPRStore` review directories.
- Review, verification and archive sheets use `AppSheetHeader`, `AppSheetBody` and
  `AppSheetFooter`; scrolling evidence must not move Done/Stop out of reach. Use
  `AppOperationStatusView` for operation state and `AppMessageBanner` for recoverable errors.
  Native settings Forms, onboarding and the navigation shell retain their documented layouts.

### Signing
- Team and bundle id live in `Config/Verdi.xcconfig` (committed default) and can be overridden per machine in `Config/Local.xcconfig` (gitignored; copy `Local.xcconfig.example`). Build settings in the xcconfig win over nothing in the pbxproj, which is why they are not set in `project.yml`.
- `GENERATE_INFOPLIST_FILE` is off for the app. Sentry is optional and reads its DSN from the `SENTRY_DSN` Info.plist key, populated by the matching build setting.

## Crash reporting provider (optional)

`CrashReportingProvider` is the SDK boundary; `CrashReportingService.shared` is the app-facing entry point. The Sentry provider reads its own `SENTRY_DSN` from Info.plist, so changing SDKs does not change app startup or logging callers. Set `SENTRY_DSN` in `Config/Local.xcconfig` for local reporting or pass it as an Xcode build setting in CI. Without a DSN or opt-in consent, errors and session events stay local. Sentry starts during app initialization only when both are present; unit tests and fixture runs skip it. Turning consent off closes Sentry. Default PII collection stays disabled; explicitly assigned user context can be sent while consent is enabled. Reported non-fatal errors retain only domain and code; descriptions and `userInfo` stay local.

## Xcode Gotchas

- Navigation columns are probed at zero width by AppKit. Wrapping notices with unrestricted
  vertical sizing can then report thousands of points of minimum height and clip every column.
  Keep dynamic verification notices in the scrolling surface with a readable measurement width;
  regress zero-width and normal-width sizing, not just the toolbar control's finite dimensions.

- Debug builds show "empty dSYM" warning - expected, resolves with Release builds
- Test target sometimes is not recompiled after source changes: delete `VerdiTests.build`, `PlugIns/VerdiTests.xctest` and `VerdiTests.swiftmodule` under DerivedData before `xcodebuild test`
- "code object is not signed at all" after switching signing: also delete `Verdi.build`, `Verdi.app` and `XCBuildData`
- New source files: just add them under the target folder and run `xcodegen generate` (see Project Generation)

## Settings Window (`Views/SettingsView.swift`)

`SettingsPane` lists the sidebar entries in order (General, Accounts, Repositories, Review, Watch, Notes, Health, Insights, Debug, About) with title, icon, group and `AppScreen.SettingsScreen`; `SettingsView` is a plain `HStack` of a `List(selection:)` sidebar and the detail, not a `NavigationSplitView` (the Settings scene has no toolbar for one to attach to, so panes scrolled under the title bar); `SettingsPaneView` switches on the pane. Pane bodies: `GeneralSettingsPane` (integrations + `GitHubAuthModeRow`, AI features, display), `CredentialsSettingsTab`, `RepositoriesSettingsTab`, `ReviewSettingsPane` (provider, `ReviewPresetSettingsSection`, `DefaultSeveritySchemeSection`, Before a Review, batch, `ReviewWorktreeSettingsSection`, `MultiAgentSettingsSection`, `ReviewModelSettingsSection`, `ReviewAgentContextSection`), `WatchSettingsPane` (`PRWatchSettingsSection`, notifications, reminders), `NotesSettingsPane` (the note list, its editor sheet and the git sync settings), `HealthSettingsTab`, `InsightsSettingsTab`, `DebugSettingsTab`, `AboutView`. Add a pane by adding a case, a group entry and a `SettingsScreen` case. `GitHubCLISessionProbe` lives in `Services/`.

## File Layout Notes

- `Services/HeadlessPRReview.swift`: review entry point (`reviewPR`, `prepareCodeContext`, `investigate`, size gate, alerts).
- `Views/WorkItemRow.swift`: `WorkItemRow` and the badges (`ReviewingBadge`, `ReviewedBadge`, `SourceBadge`, `StatusBadge`, `OverlapBadge`, `NeedsMeBadge`).
- `Views/ReviewProgressSheet.swift`, `Views/WorkItemResultsView.swift` (+ `BatchActionBar`), `Views/GitHubQueryInputView.swift` (the query form used by `GitHubQueryPanel`).
- `Views/SharedComponents.swift` now holds only button styles and `ExpandableIconButton`/`ExpandableReviewedButton`.
