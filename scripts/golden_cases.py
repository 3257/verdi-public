#!/usr/bin/env python3
"""Golden screenshot case catalog.

Curated cases from the Phase 4 plan. Each case names the documented flow it evidences, the
window it captures, the exact capture size and forced appearance, and the accessibility recipe
that reaches the state. The capture runner drives the fixture app through these steps and records
a PNG plus environment metadata; promotion into `docs/testing/golden-snapshots/` is a separate,
reviewed step.

Sizes follow the plan: the app window at 1280x900 and 960x760, Settings at 1000x800.

Recipes use the AXDriver JSON request shape: each step is `{"op": ..., "match": {...}, ...}`.
"""

import json
import pathlib

RECIPES = pathlib.Path(__file__).resolve().parents[1] / "docs" / "testing" / "flow-recipes.json"
MANIFEST = RECIPES.parent / "golden-snapshots" / "manifest.json"

# The capture runner launches the fixture with this scenario unless a case overrides it.
DEFAULT_SCENARIO = "ui-smoke"
DEFAULT_APPEARANCE = "light"

# Windows the runner knows how to target.
WINDOWS = ("main", "settings", "onboarding", "diff")

# Ops the capture runner understands.
OPS = ("click", "select", "wait-for", "wait-until-absent", "enter-text", "type", "press-key", "scroll",
       "open-settings", "close-settings")


def known_flows():
    """Documented flow ids, read from the recipes so this catalog cannot drift."""
    data = json.loads(RECIPES.read_text())
    flows = data["flows"] if isinstance(data, dict) and "flows" in data else data
    return {flow["id"] for flow in flows}


# The visual evidence layer per flow. Every documented flow needs a visual checkpoint, but not
# necessarily its own PNG — that would add maintenance burden without signal. Each flow is one of:
#   committed        it has its own curated baseline below (see CASES / the manifest)
#   shared           an existing baseline already shows this flow's visual state
#   not-applicable   no stable app-window surface (OS notifications, telemetry, clipboard
#                    export, transient menus, prompt-only behavior, background work)
SHARED_CHECKPOINTS = {
    "finding-editing": ("review-selected-findings-1280-light",
                        "the editor opens from a finding on the selected-findings surface"),
    "finding-keyboard-actions": ("review-selected-findings-1280-light",
                                 "the selected-findings ring state is what the keystrokes drive"),
    "severity-words": ("review-selected-findings-1280-light",
                       "the vocabulary renders as the list's chips and section headers"),
    "review-context": ("review-selected-findings-1280-light",
                       "staged context is reviewed on the same recommendations surface"),
    "reviewed-fate-badge": ("browsing-dense-1280-light",
                            "fate states render as badges on the dense list rows"),
    "row-badges-and-overlap": ("browsing-dense-1280-light",
                               "badges and overlap markers render on the dense list rows"),
    "involvement-and-drafts": ("browsing-dense-1280-light",
                               "draft chips and filter results render on the dense list"),
    "optional-team-and-prefix": ("browsing-dense-1280-light",
                                 "the query-controls chrome around the list is the same surface"),
    "saved-query-lifecycle": ("browsing-collapsed-controls-1280-light",
                              "saved queries live in the sidebar/query-controls chrome"),
    "workspace-restoration": ("browsing-collapsed-controls-1280-light",
                              "the restored chrome is the collapsed-controls state"),
    "manual-readiness": ("onboarding-missing",
                         "readiness gating is presented by the first-run checklist"),
    "provider-and-account": ("settings-review-1000-light",
                             "provider and model configuration is the Review settings pane"),
    "tiers-models-and-budgets": ("settings-review-1000-light",
                                 "preset, effort and model selection is the Review settings pane"),
    "consolidation-and-retry": ("execution-progress-1280-light",
                                "retry/failed status renders in the progress panel"),
    "verdict-actions": ("review-post-confirmation-1280-light",
                        "the verdict control is the post-confirmation sheet"),
    "review-memory": ("settings-insights-1000-light",
                      "the memory count and status render in the Insights pane"),
    "notes-lifecycle": ("settings-notes-1000-light",
                        "the Notes pane is the lifecycle surface"),
    "notes-sync-and-git": ("settings-notes-1000-light",
                           "import/export progress renders on the Notes pane; the file panels are native"),
    "watcher-decisions": ("execution-watcher-digest",
                          "decision outcomes are what the digest groups show"),
}

NOT_APPLICABLE_CHECKPOINTS = {
    # No app-window surface at all.
    "crash-reporting": "telemetry/consent is SDK and OS-level; there is no app window to baseline",
    "reminders": "OS notification banners are not app-window content",
    "notification-routing": "OS notification banners are not app-window content",
    "command-line-tool": "terminal output only; the reviews it queues show in the progress panel that batch-and-progress baselines",
    "bug-report": "the report is assembled and copied to the clipboard; no dedicated window",
    "storage-migrations": "no distinct UI; migration is covered by relaunch assertions",
    "worktree-lifecycle": "background worktree pooling has no window",
    "repository-account-and-routing": "routed identity is asserted against fake adapters; no unique visual",
    "review-thread-actions": "reply/resolve payloads are asserted against a fake adapter; no unique visual",
    "watcher-menu-bar-and-dock": "menu-bar and Dock presence is outside window content",
    # No stable deterministic visual in the fixture harness.
    "incremental-and-history": "the Since-review comparison runs a live merge-base check and the delta list is not pixel-stable; the diff surface itself is baselined by review-diff",
    "row-actions": "the row context menu is a transient NSMenu overlay, not stable window content; its effects are covered by the selection/detail baselines",
}


def validate_checkpoints(cases=None, flows=None, manifest_cases=None):
    """Every documented flow must have exactly one accounted visual checkpoint.

    A flow counts as committed only when the golden manifest holds a promoted baseline for it;
    a catalog case alone is a capture recipe, not evidence.
    """
    cases = CASES if cases is None else cases
    flows = known_flows() if flows is None else flows
    if manifest_cases is None:
        manifest_cases = json.loads(MANIFEST.read_text())["cases"]
    committed = {case["flow"] for case in manifest_cases}
    problems = []
    for flow in sorted(flows):
        kinds = []
        if flow in committed:
            kinds.append("committed")
        if flow in SHARED_CHECKPOINTS:
            kinds.append("shared")
        if flow in NOT_APPLICABLE_CHECKPOINTS:
            kinds.append("not-applicable")
        if not kinds:
            problems.append(f"{flow}: no visual checkpoint accounted for")
        elif len(kinds) > 1:
            problems.append(f"{flow}: multiple visual checkpoints ({', '.join(kinds)})")
    case_ids = {case["caseID"] for case in cases}
    for flow, (ref, _why) in SHARED_CHECKPOINTS.items():
        if flow not in flows:
            problems.append(f"{flow}: shared checkpoint for unknown flow")
        if ref not in case_ids:
            problems.append(f"{flow}: shared checkpoint {ref} is not a catalog case")
    for flow in NOT_APPLICABLE_CHECKPOINTS:
        if flow not in flows:
            problems.append(f"{flow}: not-applicable for unknown flow")
    return problems


CASES = [
    # --- Browsing ---------------------------------------------------------------
    {
        "caseID": "browsing-dense-1280-light",
        "flow": "pagination-and-search",
        "test": "capture:all-prs-dense",
        "window": "main",
        "width": 1280, "height": 900, "appearance": "light",
        "steps": [
            {"op": "click", "match": {"identifier": "sidebar-all-prs"}},
            {"op": "wait-for", "match": {"identifier": "all-prs-search"}},
            {"op": "wait-for", "match": {"value": "5 of 5"}, "timeout": 10},
        ],
    },
    {
        "caseID": "browsing-narrow-1200-light",
        "flow": "browse-repository",
        "test": "capture:all-prs-narrow",
        "window": "main",
        "width": 1200, "height": 760, "appearance": "light",
        "steps": [
            {"op": "click", "match": {"identifier": "sidebar-all-prs"}},
            {"op": "wait-for", "match": {"identifier": "all-prs-search"}},
            {"op": "wait-for", "match": {"value": "5 of 5"}, "timeout": 10},
        ],
    },
    {
        "caseID": "browsing-no-results-1280-light",
        "flow": "pagination-and-search",
        "test": "capture:all-prs-no-results",
        "window": "main",
        "width": 1280, "height": 900, "appearance": "light",
        "steps": [
            {"op": "click", "match": {"identifier": "sidebar-all-prs"}},
            {"op": "wait-for", "match": {"identifier": "all-prs-search"}},
            {"op": "enter-text", "match": {"identifier": "all-prs-search"}, "text": "ui-query-no-match-9e1a728b"},
            {"op": "wait-for", "match": {"value": "No Matching Results"}, "timeout": 10},
        ],
    },
    {
        "caseID": "browsing-collapsed-controls-1280-light",
        "flow": "navigation",
        "test": "capture:query-controls-collapsed",
        "window": "main",
        "width": 1280, "height": 900, "appearance": "light",
        "steps": [
            {"op": "click", "match": {"identifier": "sidebar-all-prs"}},
            {"op": "wait-for", "match": {"identifier": "query-controls"}},
            {"op": "click", "match": {"identifier": "query-controls-toggle"}},
            {"op": "wait-until-absent", "match": {"identifier": "query-controls"}},
        ],
    },
    # --- Appearance (generated below: five palettes in both modes) ---------------
    # --- Review -----------------------------------------------------------------
    {
        "caseID": "review-selected-findings-1280-light",
        "flow": "review-reading",
        "test": "capture:review-findings",
        "window": "main",
        "width": 1280, "height": 900, "appearance": "light",
        "steps": [
            {"op": "click", "match": {"identifier": "sidebar-reviewed-prs"}},
            {"op": "wait-for", "match": {"value": "Open reviewed pull request #1"}},
            {"op": "click", "match": {"value": "Open reviewed pull request #1"}},
            {"op": "wait-for", "match": {"identifier": "recommendations-scroll"}},
        ],
    },
    {
        "caseID": "review-diff-1280-light",
        "flow": "review-reading",
        "test": "capture:review-diff",
        "window": "diff",
        "width": 1280, "height": 860, "appearance": "light",
        "steps": [
            {"op": "click", "match": {"identifier": "sidebar-reviewed-prs"}},
            {"op": "click", "match": {"value": "Open reviewed pull request #1"}},
            {"op": "click", "match": {"identifier": "open-diff-window"}},
            {"op": "wait-for", "window": "diff", "match": {"identifier": "review-diff-scroll"}},
        ],
    },
    {
        "caseID": "review-verification-history-1280-light",
        "flow": "investigation-and-resume",
        "test": "capture:review-verification-history",
        "window": "diff",
        "width": 1280, "height": 860, "appearance": "light",
        "steps": [
            {"op": "click", "match": {"identifier": "sidebar-reviewed-prs"}},
            {"op": "click", "match": {"value": "Open reviewed pull request #1"}},
            {"op": "click", "match": {"identifier": "open-diff-window"}},
            {"op": "click", "window": "diff", "match": {"identifier": "verification-history"}},
            {"op": "wait-for", "window": "diff", "match": {"value": "Verification history"}},
        ],
    },
    {
        "caseID": "review-discussion-1280-light",
        "flow": "review-reading",
        "test": "capture:review-discussion",
        "window": "diff",
        "width": 1280, "height": 860, "appearance": "light",
        "steps": [
            {"op": "click", "match": {"identifier": "sidebar-reviewed-prs"}},
            {"op": "click", "match": {"value": "Open reviewed pull request #1"}},
            {"op": "click", "match": {"identifier": "open-diff-window"}},
            {"op": "click", "window": "diff", "match": {"role": "AXRadioButton", "label": "Discussion"}},
            {"op": "wait-for", "window": "diff", "match": {"value": "Conversation at review time"}},
        ],
    },
    {
        "caseID": "detail-stepping-1280-light",
        "flow": "detail-stepping",
        "test": "capture:detail-stepping",
        "window": "main",
        "width": 1280, "height": 900, "appearance": "light",
        "steps": [
            {"op": "click", "match": {"identifier": "sidebar-reviewed-prs"}},
            {"op": "click", "match": {"value": "Open reviewed pull request #1"}},
            {"op": "click", "match": {"identifier": "detail-next"}},
            {"op": "wait-for", "match": {"value": "2 of 6"}},
        ],
    },
    {
        "caseID": "review-post-confirmation-1280-light",
        "flow": "posting-and-fallback",
        "test": "capture:review-post-confirmation",
        "window": "main",
        "width": 1280, "height": 900, "appearance": "light",
        "steps": [
            {"op": "click", "match": {"identifier": "sidebar-reviewed-prs"}},
            {"op": "click", "match": {"value": "Open reviewed pull request #1"}},
            {"op": "click", "match": {"value": "Select recommendation: Potential null dereference"}},
            {"op": "click", "match": {"value": "Post Selected (1)"}},
            {"op": "wait-for", "match": {"identifier": "post-confirmation-sheet"}},
        ],
    },
    # --- Execution --------------------------------------------------------------
    {
        "caseID": "execution-progress-1280-light",
        "flow": "batch-and-progress",
        "test": "capture:in-progress",
        "window": "main",
        "width": 1280, "height": 900, "appearance": "light",
        "steps": [
            {"op": "click", "match": {"identifier": "sidebar-reviews-in-progress"}},
            {"op": "wait-for", "match": {"value": "Fixture review with enough activity to exercise the detail layout"}},
            {"op": "click", "match": {"value": "Fixture review with enough activity to exercise the detail layout"}},
            {"op": "wait-for", "match": {"identifier": "review-progress-header"}},
        ],
    },
    # --- Settings ---------------------------------------------------------------
    {
        "caseID": "settings-watch-friday-1000-light",
        "flow": "watcher-duty",
        "test": "capture:settings-watch-friday",
        "window": "settings",
        "width": 1000, "height": 800, "appearance": "light",
        "steps": [
            {"op": "open-settings"},
            {"op": "click", "match": {"identifier": "settings-pane-watch"}},
            {"op": "press-key", "match": {"identifier": "watcher-duty-day-6"}},
        ],
    },
    {
        "caseID": "settings-review-1000-light",
        "flow": "preset-lifecycle",
        "test": "capture:settings-review",
        "window": "settings",
        "width": 1000, "height": 800, "appearance": "light",
        "steps": [
            {"op": "open-settings"},
            {"op": "click", "match": {"identifier": "settings-pane-review"}},
        ],
    },
    {
        "caseID": "settings-search-body-1000-light",
        "flow": "settings-and-about",
        "test": "capture:settings-search-body",
        "window": "settings",
        "width": 1000, "height": 800, "appearance": "light",
        "steps": [
            {"op": "open-settings"},
            {"op": "enter-text", "match": {"identifier": "settings-search"}, "text": "source of truth"},
            {"op": "click", "match": {"identifier": "settings-result-notes.sync"}},
            {"op": "wait-for", "match": {"value": "Sync"}},
        ],
    },
    {
        "caseID": "settings-revalidation-1000-light",
        "flow": "investigation-and-resume",
        "test": "capture:settings-revalidation",
        "window": "settings",
        "width": 1000, "height": 800, "appearance": "light",
        "steps": [
            {"op": "open-settings"},
            {"op": "click", "match": {"identifier": "settings-pane-review"}},
            {"op": "click", "match": {"role": "AXRadioButton", "label": "Revalidation"}},
        ],
    },
    {
        "caseID": "settings-repository-revalidation-1000-light",
        "flow": "repositories",
        "test": "capture:settings-repository-revalidation",
        "window": "settings",
        "width": 1000, "height": 800, "appearance": "light",
        "steps": [
            {"op": "open-settings"},
            {"op": "click", "match": {"identifier": "settings-pane-repositories"}},
            {"op": "click", "match": {"identifier": "repository-edit-60000000-0000-0000-0000-000000000001"}},
            {"op": "click", "match": {"role": "AXRadioButton", "label": "Revalidation"}},
        ],
    },
    {
        "caseID": "settings-repositories-1000-light",
        "flow": "repositories",
        "test": "capture:settings-repositories",
        "window": "settings",
        "width": 1000, "height": 800, "appearance": "light",
        "steps": [
            {"op": "open-settings"},
            {"op": "click", "match": {"identifier": "settings-pane-repositories"}},
        ],
    },
    {
        "caseID": "settings-debug-1000-light",
        "flow": "session-and-debug",
        "test": "capture:settings-debug",
        "window": "settings",
        "width": 1000, "height": 800, "appearance": "light",
        "steps": [
            {"op": "open-settings"},
            {"op": "click", "match": {"identifier": "settings-pane-debug"}},
        ],
    },
    {
        "caseID": "settings-notes-1000-light",
        "flow": "settings-and-about",
        "test": "capture:settings-notes",
        "window": "settings",
        "width": 1000, "height": 800, "appearance": "light",
        "steps": [
            {"op": "open-settings"},
            {"op": "click", "match": {"identifier": "settings-pane-notes"}},
        ],
    },
    {
        "caseID": "settings-health-1000-light",
        "flow": "health",
        "test": "capture:settings-health",
        "window": "settings",
        "width": 1000, "height": 800, "appearance": "light",
        "steps": [
            {"op": "open-settings"},
            {"op": "click", "match": {"identifier": "settings-pane-health"}},
        ],
    },
    {
        "caseID": "settings-insights-1000-light",
        "flow": "insights",
        "test": "capture:settings-insights",
        "window": "settings",
        "width": 1000, "height": 800, "appearance": "light",
        "steps": [
            {"op": "open-settings"},
            {"op": "click", "match": {"identifier": "settings-pane-insights"}},
        ],
    },
    # --- Execution: the watcher digest sheet ------------------------------------
    {
        "caseID": "execution-watcher-digest",
        "flow": "activity-and-digest",
        "test": "capture:watcher-digest",
        "window": "main",
        "width": 1280, "height": 900, "appearance": "light",
        "steps": [
            {"op": "open-settings"},
            {"op": "click", "match": {"identifier": "settings-pane-watch"}},
            {"op": "click", "match": {"identifier": "watcher-recent-digest"}},
            {"op": "wait-for", "match": {"value": "Since your last visit"}},
        ],
    },
    # A review diff case is deferred: like the selected-findings view, the reviewed list scrolls
    # differently between runs, so its capture is not reproducible within the comparison tolerance.
]

# Five palettes, each in both appearances, over the dense browsing list and the stored review's
# recommendations. `high-contrast` is the catalog's file-friendly name for the `highContrast` raw
# palette value.
APPEARANCE_PALETTES = ("original", "nord", "catppuccin", "dracula", "high-contrast")
CASES += [
    {
        "caseID": f"appearance-{palette}-{mode}",
        "flow": "appearance",
        "test": f"capture:all-prs-{palette}-{mode}",
        "window": "main",
        "width": 1280, "height": 900, "appearance": mode,
        "steps": [
            {"op": "click", "match": {"identifier": "sidebar-all-prs"}},
            {"op": "wait-for", "match": {"identifier": "all-prs-search"}},
            {"op": "wait-for", "match": {"value": "5 of 5"}, "timeout": 10},
        ],
    }
    for palette in APPEARANCE_PALETTES
    for mode in ("light", "dark")
] + [
    {
        "caseID": f"appearance-review-{palette}-{mode}",
        "flow": "appearance",
        "test": f"capture:review-findings-{palette}-{mode}",
        "window": "main",
        "width": 1280, "height": 900, "appearance": mode,
        "steps": [
            {"op": "click", "match": {"identifier": "sidebar-reviewed-prs"}},
            {"op": "wait-for", "match": {"value": "Open reviewed pull request #1"}},
            {"op": "click", "match": {"value": "Open reviewed pull request #1"}},
            {"op": "wait-for", "match": {"identifier": "recommendations-scroll"}},
        ],
    }
    for palette in APPEARANCE_PALETTES
    for mode in ("light", "dark")
]
# The largest text size at the constrained width.
CASES.append(
    {
        "caseID": "appearance-text-extralarge-narrow",
        "flow": "appearance",
        "test": "capture:text-extralarge-narrow",
        "window": "main",
        "width": 1200, "height": 760, "appearance": "light",
        "steps": [
            {"op": "click", "match": {"identifier": "sidebar-all-prs"}},
            {"op": "wait-for", "match": {"identifier": "all-prs-search"}},
            {"op": "wait-for", "match": {"value": "5 of 5"}, "timeout": 10},
        ],
    }
)

# First-run onboarding in its missing, needs-configuration and ready offline states.
FIRST_RUN_CASES = [
    {
        "caseID": "onboarding-missing",
        "flow": "first-run-onboarding",
        "test": "capture:onboarding-missing",
        "window": "onboarding",
        "width": 860, "height": 720, "appearance": "light",
        "steps": [{"op": "wait-for", "match": {"value": "Skip"}}],
    },
    {
        "caseID": "onboarding-provider-needs-configuration",
        "flow": "first-run-onboarding",
        "test": "capture:onboarding-provider-needs-configuration",
        "window": "onboarding",
        "width": 860, "height": 720, "appearance": "light",
        "steps": [{"op": "wait-for", "match": {"identifier": "first-run-provider-sign-in-command"}}],
    },
    {
        "caseID": "onboarding-ready",
        "flow": "first-run-onboarding",
        "test": "capture:onboarding-ready",
        "window": "onboarding",
        "width": 860, "height": 720, "appearance": "light",
        "steps": [{"op": "wait-for", "match": {"value": "Add"}}],
    },
    {
        "caseID": "onboarding-repo-verified",
        "flow": "first-run-onboarding",
        "test": "capture:onboarding-repo-verified",
        "window": "onboarding",
        "width": 860, "height": 720, "appearance": "light",
        "steps": [
            {"op": "enter-text", "match": {"identifier": "onboarding-repository"}, "text": "fixture/repo-a"},
            {"op": "click", "match": {"value": "Add"}},
            {"op": "wait-for", "match": {"identifier": "setup-repo-status-fixture-repo-a"}},
        ],
    },
    {
        "caseID": "onboarding-repo-failed",
        "flow": "first-run-onboarding",
        "test": "capture:onboarding-repo-failed",
        "window": "onboarding",
        "width": 860, "height": 720, "appearance": "light",
        "steps": [
            {"op": "enter-text", "match": {"identifier": "onboarding-repository"}, "text": "fixture/missing-repo"},
            {"op": "click", "match": {"value": "Add"}},
            {"op": "wait-for", "match": {"identifier": "setup-repo-verify-error"}},
        ],
    },
    {
        "caseID": "onboarding-clone-progress",
        "flow": "first-run-onboarding",
        "test": "capture:onboarding-clone-progress",
        "window": "onboarding",
        "width": 860, "height": 720, "appearance": "light",
        "steps": [
            {"op": "enter-text", "match": {"identifier": "onboarding-repository"}, "text": "fixture/repo-a"},
            {"op": "click", "match": {"value": "Add"}},
            {"op": "wait-for", "match": {"value": "Verified"}},
            {"op": "click", "match": {"identifier": "setup-repo-clone"}},
            {"op": "wait-for", "match": {"identifier": "setup-clone-progress"}},
        ],
    },
    {
        "caseID": "onboarding-clone-complete",
        "flow": "first-run-onboarding",
        "test": "capture:onboarding-clone-complete",
        "window": "onboarding",
        "width": 860, "height": 720, "appearance": "light",
        "steps": [
            {"op": "enter-text", "match": {"identifier": "onboarding-repository"}, "text": "fixture/repo-a"},
            {"op": "click", "match": {"value": "Add"}},
            {"op": "wait-for", "match": {"value": "Verified"}},
            {"op": "click", "match": {"identifier": "setup-repo-clone"}},
            {"op": "wait-for", "match": {"identifier": "setup-clone-complete"}, "timeout": 10},
        ],
    },
    {
        "caseID": "browsing-no-repositories",
        "flow": "first-run-onboarding",
        "test": "capture:browsing-no-repositories",
        "window": "main",
        "width": 1280, "height": 900, "appearance": "light",
        "steps": [{"op": "wait-for", "match": {"identifier": "browser-no-repositories"}}],
    },
    {
        "caseID": "browsing-first-review-hint",
        "flow": "first-run-onboarding",
        "test": "capture:browsing-first-review-hint",
        "window": "main",
        "width": 1280, "height": 900, "appearance": "light",
        "steps": [{"op": "wait-for", "match": {"identifier": "browser-first-review-hint"}}],
    },
    {
        "caseID": "onboarding-advanced-model",
        "flow": "first-run-onboarding",
        "test": "capture:onboarding-advanced-model",
        "window": "onboarding",
        "width": 860, "height": 720, "appearance": "light",
        "steps": [{"op": "wait-for", "match": {"identifier": "first-run-model-picker"}}],
    },
]

# Keep both system appearances for every first-run state. The light case IDs remain stable so
# existing references continue to point at the light baselines; dark cases use an explicit suffix.
CASES += FIRST_RUN_CASES
CASES += [
    {
        **case,
        "caseID": f"{case['caseID']}-dark",
        "test": f"capture:{case['caseID']}-dark",
        "appearance": "dark",
    }
    for case in FIRST_RUN_CASES
]


def validate_cases(cases=None, flows=None):
    """Return a list of problems; empty means the catalog is well-formed."""
    cases = CASES if cases is None else cases
    flows = known_flows() if flows is None else flows
    problems = []
    seen = set()
    for case in cases:
        cid = case.get("caseID", "<missing>")
        if not cid or cid in seen:
            problems.append(f"duplicate or missing caseID: {cid}")
        seen.add(cid)
        for key in ("caseID", "flow", "test", "window", "width", "height", "appearance", "steps"):
            if key not in case:
                problems.append(f"{cid}: missing {key}")
        if case.get("flow") not in flows:
            problems.append(f"{cid}: unknown flow {case.get('flow')}")
        if case.get("window") not in WINDOWS:
            problems.append(f"{cid}: unknown window {case.get('window')}")
        if not isinstance(case.get("width"), int) or not isinstance(case.get("height"), int):
            problems.append(f"{cid}: width/height must be integers")
        if case.get("appearance") not in ("light", "dark"):
            problems.append(f"{cid}: appearance must be light or dark")
        steps = case.get("steps") or []
        if not steps:
            problems.append(f"{cid}: needs at least one step")
        for index, step in enumerate(steps):
            if step.get("op") not in OPS:
                problems.append(f"{cid}: step {index} has unknown op {step.get('op')}")
            if step.get("op") in ("click", "select", "wait-for", "wait-until-absent") and not step.get("match"):
                problems.append(f"{cid}: step {index} needs a match")
            if step.get("op") in ("enter-text", "type") and "text" not in step:
                problems.append(f"{cid}: step {index} needs text")
    return problems


if __name__ == "__main__":
    import sys
    issues = validate_cases() + validate_checkpoints()
    for issue in issues:
        print(f"FAIL: {issue}")
    print(f"{len(CASES)} golden cases, {len(issues)} problems")
    sys.exit(1 if issues else 0)
