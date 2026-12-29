#!/usr/bin/env python3
"""Generate fixture JSON files for the fake GitHub service.

Usage:
    python3 scripts/generate_fixtures.py --output-dir <path> --scenario main-smoke

Creates:
    <output-dir>/github/<owner>__<repo>/pr-list.json
    <output-dir>/github/<owner>__<repo>/pr-<number>.json
    <output-dir>/credentials.json
    <output-dir>/store/Verdi/repositories.json (v1 envelope)
    <output-dir>/store/Verdi/savedQueries.json (v1 envelope)
    <output-dir>/store/Verdi/acceptedRecommendations.json (v1 envelope)
    <output-dir>/store/Verdi/reviewedPRs.json (v1 envelope)
    <output-dir>/store/Verdi/reviews/ (markdown + context.json)
"""
import argparse
import json
import os
import pathlib
import uuid
from datetime import datetime, timezone

# The `showcase` scenario swaps the synthetic content for an invented, realistic team
# (see showcase_fixtures.py). None for every regression scenario, which keeps their data
# byte-identical.
SHOWCASE = None
REPOS = ["fixture/repo-a", "fixture/repo-b"]


def generate_pr_list(repo, count=5):
    """Generate a PR listing for one repository."""
    prs = []
    for i in range(1, count + 1):
        prs.append({
            "number": i,
            "title": f"PR #{i}: {sample_title(i)}",
            "author": f"user{i}",
            "createdAt": f"2024-01-{i:02d}T10:00:00Z",
            "state": "open",
            "isDraft": i == count,  # last one is draft
            "headRefOid": f"abc{i:04d}",
            "url": f"https://github.com/{repo}/pull/{i}",
            # Phase 1: extra fields for involvement filtering
            "reviewRequests": [{"login": f"reviewer{i}"}] if i % 2 == 0 else [],
            "assignees": [{"login": f"assignee{i}"}] if i % 3 == 0 else [],
            # Phase 3: PRs 1-3 share one file so the overlap flow has real input
            # (the app feeds overlap from `pr list --json files`).
            "files": ([{"filename": "src/shared.swift"}, {"filename": f"src/file{i}a.swift"}]
                      if i <= 3 else
                      [{"filename": f"src/file{i}a.swift"}, {"filename": f"src/file{i}b.swift"}]),
        })
        if SHOWCASE:
            prs[-1].update(SHOWCASE.pr_list_entry(repo, i, count))
    return prs

def sample_title(i):
    titles = [
        "Add user authentication flow",
        "Fix memory leak in cache layer",
        "Refactor networking layer for async/await",
        "Update dependencies to latest versions",
        "Add unit tests for parser",
    ]
    return titles[i % len(titles)]

def generate_pr_detail(repo, number):
    """Generate a PR detail (view) response with Phase 1 fields."""
    safe_repo = repo.replace("/", "__")
    shared_files = [f"src/shared{number}.swift"] if number <= 3 else []
    unique_files = [f"src/unique{number}a.swift", f"src/unique{number}b.swift"]

    detail = {
        "number": number,
        "title": f"PR #{number}: {sample_title(number)}",
        "body": f"This is the body of PR #{number}.\n\n## Changes\n- Added feature X\n- Fixed bug Y",
        "comments": [
            {"id": str(uuid.uuid4()), "author": f"reviewer{number}", "body": "Looks good!", "createdAt": f"2024-01-{number:02d}T12:00:00Z"}
        ],
        # Phase 3: review summaries for the conversation flow
        "reviews": generate_pr_reviews(repo, number),
        "commits": [
            {"sha": f"def{number:04d}", "messageHeadline": f"Commit message for PR #{number}", "committedDate": f"2024-01-{number:02d}T09:00:00Z", "author": f"user{number}"}
        ],
        # Phase 1: fields needed by FakeGitHostingService / WorkItem
        "changedFiles": shared_files + unique_files,
        "reviewRequests": [{"login": f"reviewer{number}"}] if number % 2 == 0 else [],
        "assignees": [{"login": f"assignee{number}"}] if number % 3 == 0 else [],
        "isDraft": number == 5,
        "headRefOid": f"abc{number:04d}",
        "state": "OPEN",
        "mergedAt": None,
        "closedAt": None,
        "url": f"https://github.com/{repo}/pull/{number}",
        "author": {"login": f"user{number}"},
        "createdAt": f"2024-01-{number:02d}T10:00:00Z",
        "updatedAt": f"2024-01-{number:02d}T10:00:00Z",
        "baseRefName": "main",
        "headRefName": f"feature/pr-{number}",
    }
    if SHOWCASE:
        real = SHOWCASE.pr_detail(repo, number)
        detail.update({key: real[key] for key in ("title", "body", "changedFiles", "headRefName")})
        detail["author"] = {"login": real["author"]}
        detail["comments"][0].update(real["comments"][0])
        detail["commits"][0].update({"messageHeadline": real["commitHeadline"], "author": real["author"]})
        detail["reviewRequests"] = SHOWCASE.pr_list_entry(repo, number, 5)["reviewRequests"]
        detail["assignees"] = SHOWCASE.pr_list_entry(repo, number, 5)["assignees"]
    return detail

def generate_context_pack(repo, number):
    """Generate a review context pack for a PR."""
    return {
        "schemaVersion": 1,
        "payload": {
            "prNumber": number,
            "repoPath": repo,
            "headSha": f"abc{number:04d}",
            "baseSha": "base0000",
            "mergeBaseSha": "base0000",
            "tier": "standard",
            "planSummary": "2 groups: deep (bugs, security), light (style, docs)",
            "changedFiles": (SHOWCASE.changed_files(repo, number) if SHOWCASE
                             else [f"src/shared{number}.swift", f"src/unique{number}a.swift"]),
            "agentContexts": [
                {"label": "Deep", "leadArea": "bugs", "model": "fable", "sessionId": f"sess-deep-{number}", "summary": "Found 2 bugs, 1 security issue"},
                {"label": "Light", "leadArea": "style", "model": "sonnet", "sessionId": f"sess-light-{number}", "summary": "Style nits only"}
            ]
        }
    }

def generate_review_markdown(repo, number):
    """Generate a review markdown file."""
    if SHOWCASE:
        return SHOWCASE.review_markdown(repo, number)
    return f"""# Review: PR #{number}

## Summary
This PR {sample_title(number).lower()}. The changes are well-structured.

## Recommendations

### Bugs
- **BUG-1** [critical] `src/shared{number}.swift:42` — Potential null dereference
- **BUG-2** [warning] `src/unique{number}a.swift:15` — Off-by-one in loop

### Security
- **SEC-1** [critical] `src/shared{number}.swift:10` — Unvalidated input

### Style
- **STYLE-1** [nitpick] `src/unique{number}b.swift:5` — Trailing whitespace

<context_summary>
PR intent: fixture change number {number}.
Key symbols: handle() at src/shared{number}.swift:40.
Files read outside the diff: none.
Open questions: none.
</context_summary>

<recommendations>
[
  {{"file": "src/shared{number}.swift", "line": 42, "type": "bug", "severity": "critical", "confidence": "high", "title": "Potential null dereference", "comment": "Guard the optional before use."}},
  {{"file": "src/unique{number}a.swift", "line": 15, "type": "bug", "severity": "warning", "confidence": "medium", "title": "Off-by-one in loop", "comment": "Check the upper bound."}},
  {{"file": "src/shared{number}.swift", "line": 10, "type": "security", "severity": "critical", "confidence": "high", "title": "Unvalidated input", "comment": "Validate before use."}},
  {{"file": "src/unique{number}b.swift", "line": 5, "type": "style", "severity": "nitpick", "confidence": "medium", "title": "Trailing whitespace", "comment": "Trim trailing whitespace."}}
]
</recommendations>
"""

def generate_recommendation_dict(repo, number, kind):
    """Full PRRecommendation dict; Accepted/Rejected wrappers embed it whole."""
    if kind == "bug":
        return {
            "id": f"10000000-0000-0000-0000-0000000000{number:02d}",
            "file": f"src/shared{number}.swift", "line": 42,
            "type": "bug", "severity": "critical", "confidence": "high",
            "title": "Null dereference", "comment": "Guard the optional before use.",
            "isApproved": True, "isApplied": False,
        }
    return {
        "id": f"20000000-0000-0000-0000-0000000000{number:02d}",
        "file": f"src/unique{number}b.swift", "line": 5,
        "type": "style", "severity": "nitpick", "confidence": "medium",
        "title": "Trailing whitespace", "comment": "Trim trailing whitespace.",
        "isApproved": True, "isApplied": False,
    }

def generate_recommendations_json(repo, number):
    """Accepted recommendations for review memory (AcceptedRecommendation shape)."""
    return [
        {"id": f"30000000-0000-0000-0000-0000000000{number:02d}",
         "recommendation": generate_recommendation_dict(repo, number, "bug"),
         "repoPath": repo, "prURL": f"https://github.com/{repo}/pull/{number}",
         "acceptedAt": ref_timestamp(2024, 1, 15), "deletedAt": None},
        {"id": f"40000000-0000-0000-0000-0000000000{number:02d}",
         "recommendation": generate_recommendation_dict(repo, number, "style"),
         "repoPath": repo, "prURL": f"https://github.com/{repo}/pull/{number}",
         "acceptedAt": ref_timestamp(2024, 1, 15, 10, 5), "deletedAt": None},
    ]

def generate_review_output(repo, number):
    """Canned single-pass review output for FakeProvider (Phase 2)."""
    output = {
        "markdown": (
            f"# Review: PR #{number}\n\n"
            "## Summary\nFake single-pass review of the fixture change.\n\n"
            "## Recommendations\n\n"
            "### Bugs\n"
            f"- **FAKE-BUG-1** [warning] `src/shared{number}.swift:42` -- Fake null dereference\n\n"
            "### Style\n"
            f"- **FAKE-STYLE-1** [nitpick] `src/unique{number}b.swift:5` -- Fake trailing whitespace\n"
        ),
        "toolCalls": [
            {"name": "Read", "summary": f"Read src/shared{number}.swift"},
            {"name": "Grep", "summary": "Grep TODO markers"},
            {"name": "Read", "summary": f"Read src/unique{number}a.swift"},
        ],
        "usage": {
            "costUSD": 0.012,
            "costIsEstimated": False,
            "inputTokens": 3200,
            "outputTokens": 800,
            "durationMs": 4500,
            "turns": 2,
            "models": ["fake-fable-1"]
        },
        "sessionId": f"fake-sess-{number}",
        "model": "fable",
    }
    if SHOWCASE:
        output.update(SHOWCASE.review_output(repo, number))
    return output

def generate_readiness(repo, number):
    """Canned readiness report. PR 3 is not ready, PR 4 oversized, rest ready."""
    if number == 3:
        issues = [
            {"kind": "failingChecks", "detail": "2 checks failing: build, lint"},
            {"kind": "unresolvedThreads", "detail": "1 unresolved thread"},
        ]
    elif number == 4:
        issues = [{"kind": "pendingChecks", "detail": "3 checks pending: test, coverage"}]
    else:
        issues = []
    return {"issues": issues}

def generate_delta(repo, number):
    """Canned incremental delta diff for FakeDeltaDiff (Phase 2)."""
    diff = (
        f"diff --git a/src/shared{number}.swift b/src/shared{number}.swift\n"
        f"--- a/src/shared{number}.swift\n"
        f"+++ b/src/shared{number}.swift\n"
        "@@ -40,3 +40,4 @@ func handle() {\n"
        "     guard let value = optional else { return }\n"
        "+    assert(value.isValid)\n"
        "     process(value)\n"
    )
    return {"diff": diff, "commitCount": 1, "previousSha": f"abc{number:04d}", "headSha": f"def{number:04d}"}

def generate_full_diff(number, repo=None):
    """Offline review UI data, including every file and line referenced by its findings."""
    if SHOWCASE:
        return SHOWCASE.diff(repo, number)
    chunks = []
    for name, count in [(f"shared{number}", 50), (f"unique{number}a", 20), (f"unique{number}b", 10)]:
        path = f"src/{name}.swift"
        chunks.append(f"diff --git a/{path} b/{path}\nnew file mode 100644\n--- /dev/null\n+++ b/{path}\n@@ -0,0 +1,{count} @@\n")
        chunks.append("".join(f"+let fixtureValue{line} = {line}\n" for line in range(1, count + 1)))
    return "".join(chunks)

def generate_conversation(repo, number):
    """Saved discussion for offline provenance, filtering, scrolling and inline-thread checks."""
    if SHOWCASE:
        threads = SHOWCASE.conversation_threads(repo, number)
        for thread in threads:
            thread["comments"][0]["createdAt"] = ref_timestamp(2024, 1, number)
        return {"capturedAt": ref_timestamp(2024, 1, number + 5), "threads": threads,
                "commits": [], "isTruncated": False}
    threads = []
    for index in range(9):
        inline = index < 3
        bot = index in [1, 2, 4]
        identity = f"{repo.replace('/', '-')}-{number}-{index}"
        threads.append({
            "id": f"thread-{identity}", "kind": "inline" if inline else "general",
            "filePath": f"src/shared{number}.swift" if inline else None,
            "line": [10, 42, 20][index] if inline else None,
            "isResolved": index == 2, "isOutdated": False,
            "comments": [{
                "id": f"comment-{identity}", "author": "fixture-review[bot]" if bot else "fixture-reviewer",
                "authorKind": "bot" if bot else "person", "createdAt": ref_timestamp(2024, 1, number),
                "body": f"Fixture discussion {index + 1}: inspect this code path before merging.\n\n"
                        "This saved comment is demo data for checking the review UI and its navigation.",
                "url": f"https://github.com/{repo}/pull/{number}#discussion-{identity}"
            }]
        })
    return {"capturedAt": ref_timestamp(2024, 1, number + 5), "threads": threads,
            "commits": [], "isTruncated": False}

def generate_investigation(repo, number):
    """Canned finding investigation for FakeFindingInvestigator (Phase 2)."""
    result = {
        "verdict": "confirmed",
        "summary": f"Fake investigation confirms FAKE-BUG-1 in src/shared{number}.swift:42.",
        "evidence": f"- src/shared{number}.swift:42 dereferences an optional without a guard\n- No nil-check on any path reaching line 42",
        "fix": (
            f"--- a/src/shared{number}.swift\n"
            f"+++ b/src/shared{number}.swift\n"
            "@@ -40,3 +40,4 @@ func handle() {\n"
            "     guard let value = optional else { return }\n"
            "+    guard value.isValid else { return }\n"
            "     process(value)\n"
        ),
        "usage": {"costUSD": 0.004, "inputTokens": 1200, "outputTokens": 300, "turns": 1, "models": ["fake-haiku-1"]},
        "sessionId": f"fake-invest-sess-{number}",
        "model": "haiku",
        "resumedSession": False,
    }
    if SHOWCASE:
        result.update(SHOWCASE.investigation(repo, number))
        result["fix"] = None
    return result

def ref_timestamp(year, month, day, hour=10, minute=0):
    """Seconds since the 2001-01-01 reference date (Swift's default JSON date codec)."""
    from datetime import datetime, timezone
    dt = datetime(year, month, day, hour, minute, tzinfo=timezone.utc)
    ref = datetime(2001, 1, 1, tzinfo=timezone.utc)
    return (dt - ref).total_seconds()

def generate_custom_preset():
    """One custom preset seed; built-ins are ensured by ReviewPresetStore itself."""
    now = ref_timestamp(2024, 1, 15)
    return {
        "id": "11111111-1111-1111-1111-111111111111",
        "name": "Fixture Focused",
        "description": "Seeded custom preset for the preset-lifecycle flow",
        "isBuiltIn": False,
        "basePromptTemplate": "Review with focus: {areas}.",
        "enabledFocusAreas": ["bugs", "security"],
        "customInstructions": "Fixture instructions: be terse.",
        "reviewStrategy": "auto",
        "effort": "medium",
        "agentModels": {"bugs": "fable"},
        "providerSinglePassModels": {},
        "createdAt": now,
        "updatedAt": now,
    }

def generate_notes():
    """Two live notes plus one tombstone proving deletes survive a sync replay."""
    now = ref_timestamp(2024, 1, 15)
    notes = [
        {
            "id": "22222222-2222-2222-2222-222222222222",
            "repoPath": "fixture/repo-a",
            "covers": ["src/shared*.swift"],
            "text": "Always guard optionals before dereferencing.",
            "origin": {"handWritten": {}},
            "createdAt": now,
            "updatedAt": now,
            "lastUsefulAt": None,
            "isEnabled": True,
            "deletedAt": None,
        },
        {
            "id": "33333333-3333-3333-3333-333333333333",
            "repoPath": None,
            "covers": [],
            "text": "Prefer async/await over completion handlers.",
            "origin": {"handWritten": {}},
            "createdAt": now,
            "updatedAt": now,
            "lastUsefulAt": None,
            "isEnabled": True,
            "deletedAt": None,
        },
        {
            "id": "44444444-4444-4444-4444-444444444444",
            "repoPath": "fixture/repo-b",
            "covers": ["src/old/**"],
            "text": "Superseded rule about callbacks.",
            "origin": {"handWritten": {}},
            "createdAt": ref_timestamp(2024, 1, 10),
            "updatedAt": ref_timestamp(2024, 1, 14),
            "lastUsefulAt": None,
            "isEnabled": False,
            "deletedAt": ref_timestamp(2024, 1, 14, 11),
        },
    ]
    if SHOWCASE:
        for note, (repo, covers, text) in zip(notes, SHOWCASE.NOTES):
            note.update({"repoPath": repo, "covers": covers, "text": text})
    return notes

def generate_pr_reviews(repo, number):
    """Review summaries on the PR discussion: one approval, one change request."""
    return [
        {"id": f"rev-{number}-approve",
         "author": SHOWCASE.reviewer(repo, number) if SHOWCASE else f"reviewer{number}",
         "state": "APPROVED", "body": "LGTM with nits.",
         "submittedAt": f"2024-01-{number:02d}T13:00:00Z"},
        {"id": f"rev-{number}-changes",
         "author": SHOWCASE.reviewer(repo, number + 2) if SHOWCASE else "teammate",
         "state": "CHANGES_REQUESTED", "body": "Please address the null check.",
         "submittedAt": f"2024-01-{number:02d}T14:00:00Z"},
    ]

def generate_credentials():
    return {
        "github_repo": REPOS[0],
        "github_token": "ghp_fixture_token_abcdefghijklmnopqrstuvwxyz123456",
        "account_primary_token": "ghp_fixture_primary_account_token_xyz",
        "account_secondary_token": "ghp_fixture_secondary_account_token_xyz"
    }

def generate_watcher_events(store_root):
    """Generate a complete journal through the same schema the app reads.

    Dates stay inside the 24 hours before the UI fixture clock (2024-01-10T00:00Z),
    so the recent digest is deterministic and contains every event kind.
    """
    entries = [
        ("70000000-0000-0000-0000-000000000001", "2024-01-09T10:00:00Z", "reviewed", "1", "fixture/repo-a", "Review completed", "50000000-0000-0000-0000-000000000001", None),
        ("70000000-0000-0000-0000-000000000002", "2024-01-09T11:00:00Z", "needsYou", "2", "fixture/repo-a", "Waiting for your review", None, None),
        ("70000000-0000-0000-0000-000000000003", "2024-01-09T12:00:00Z", "notReady", "3", "fixture/repo-b", "Checks and merge state need attention", None, ["CI failed", "Merge conflict"]),
        ("70000000-0000-0000-0000-000000000004", "2024-01-09T13:00:00Z", "oversized", "4", "fixture/repo-a", "Above the configured size limit", None, None),
        ("70000000-0000-0000-0000-000000000005", "2024-01-09T14:00:00Z", "reviewed", "2", "fixture/repo-b", "Review completed", "50000000-0000-0000-0000-000000000012", None),
        ("70000000-0000-0000-0000-000000000006", "2024-01-09T15:00:00Z", "failed", "5", "fixture/repo-a", "Provider stopped before producing a review", None, None),
    ]
    events = []
    for event_id, date, kind, number, repo, note, review_id, details in entries:
        repo = REPOS[0] if repo == "fixture/repo-a" else REPOS[1]
        event = {
            "id": event_id,
            "date": date,
            "kind": kind,
            "prNumber": number,
            "prTitle": (SHOWCASE.title(repo, int(number)) if SHOWCASE
                        else f"PR #{number}: {sample_title(int(number))}"),
            "repoPath": repo,
            "prURL": f"https://github.com/{repo}/pull/{number}",
            "reviewId": review_id,
            "note": note,
            "author": SHOWCASE.author(repo, int(number)) if SHOWCASE else f"user{number}",
            "details": details,
        }
        events.append(event)
    write_envelope(store_root / "watcherEvents.json", events)

def envelope(payload, version=1):
    """Wrap payload in schema envelope."""
    return {"schemaVersion": version, "payload": payload}

def write_envelope(path, payload, version=1):
    path.write_text(json.dumps(envelope(payload, version), indent=2))

def generate_v0_repositories(root):
    """Generate v0 (pre-envelope) repositories.json for storage migration test."""
    v0_data = [
        {"repoPath": "fixture/repo-a", "localPath": "/tmp/fixture/repo-a", "serviceType": "github"},
        {"repoPath": "fixture/repo-b", "localPath": None, "serviceType": "github"}
    ]
    (root / "store" / "Verdi" / "repositories_v0.json").write_text(json.dumps(v0_data, indent=2))

def generate_v0_saved_queries(root):
    """Generate v0 savedQueries.json for storage migration test."""
    v0_data = [
        {"id": "00000000-0000-0000-0000-000000000001", "name": "All PRs", "github": {"repoPath": "", "states": ["open"], "timeValue": 1, "timeUnit": "years", "ticketPrefix": None, "involvement": "needsMe", "requestedTeamPaths": [], "reminderEnabled": False}}
    ]
    (root / "store" / "Verdi" / "savedQueries_v0.json").write_text(json.dumps(v0_data, indent=2))

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output-dir", required=True)
    parser.add_argument("--scenario", default="main-smoke")
    args = parser.parse_args()

    # The showcase keeps the ui-smoke layout (second page, watcher journal) with realistic content.
    showcase = args.scenario == "showcase"
    if showcase:
        global SHOWCASE, REPOS
        import showcase_fixtures
        SHOWCASE = showcase_fixtures
        REPOS = list(showcase_fixtures.REPOS)
        args.scenario = "ui-smoke"

    root = pathlib.Path(args.output_dir)
    root.mkdir(parents=True, exist_ok=True)

    # Two fixture repositories
    repos = REPOS
    for repo in repos:
        safe_repo = repo.replace("/", "__")
        github_dir = root / "github" / safe_repo
        github_dir.mkdir(parents=True, exist_ok=True)

        # PR list (with extra fields for FakeGitHostingService)
        prs = generate_pr_list(repo, count=5)
        (github_dir / "pr-list.json").write_text(json.dumps({"prs": prs}, indent=2))

        # PR details
        for pr in prs:
            detail = generate_pr_detail(repo, pr["number"])
            (github_dir / f"pr-{pr['number']}.json").write_text(json.dumps(detail, indent=2))
            (github_dir / f"diff-{pr['number']}.patch").write_text(generate_full_diff(pr["number"], repo))

            # Context pack + review markdown (for review-reading flow)
            context = generate_context_pack(repo, pr["number"])
            (github_dir / f"context-{pr['number']}.json").write_text(json.dumps(context, indent=2))

            markdown = generate_review_markdown(repo, pr["number"])
            (github_dir / f"review-{pr['number']}.md").write_text(markdown)

            # Phase 2: canned review output, readiness, delta, investigation
            (github_dir / f"review-output-{pr['number']}.json").write_text(
                json.dumps(generate_review_output(repo, pr["number"]), indent=2))
            (github_dir / f"readiness-{pr['number']}.json").write_text(
                json.dumps(generate_readiness(repo, pr["number"]), indent=2))
            (github_dir / f"delta-{pr['number']}.json").write_text(
                json.dumps(generate_delta(repo, pr["number"]), indent=2))
            (github_dir / f"investigation-{pr['number']}.json").write_text(
                json.dumps(generate_investigation(repo, pr["number"]), indent=2))

    # A second page for the browser's Load More path. Only ui-smoke seeds it, so the scenarios that
    # assert exact first-page counts (main-smoke) keep a single page.
    if args.scenario == "ui-smoke":
        github_dir = root / "github" / repos[0].replace("/", "__")
        page_two = generate_pr_list(repos[0], count=8)[5:]
        (github_dir / "pr-list-page-2.json").write_text(json.dumps({"prs": page_two}, indent=2))
        for pr in page_two:
            (github_dir / f"pr-{pr['number']}.json").write_text(
                json.dumps(generate_pr_detail(repos[0], pr["number"]), indent=2))

    # Credentials
    (root / "credentials.json").write_text(json.dumps(generate_credentials(), indent=2))

    # Store files (v1 envelopes) for fixture storage
    store_root = root / "store" / "Verdi"
    store_root.mkdir(parents=True, exist_ok=True)

    # repositories.json with severityScheme
    repositories = [
        {"id": "60000000-0000-0000-0000-000000000001",
         "displayName": SHOWCASE.DISPLAY_NAMES[repos[0]] if SHOWCASE else "Demo A",
         "owner": repos[0].split("/")[0], "repoName": repos[0].split("/")[1], "localPath": None,
         "serviceType": "github", "severityScheme": {"kind": "standard", "words": {
             "critical": "critical", "warning": "warning", "suggestion": "suggestion", "nitpick": "nitpick"}}},
        {"id": "60000000-0000-0000-0000-000000000002",
         "displayName": SHOWCASE.DISPLAY_NAMES[repos[1]] if SHOWCASE else "Demo B",
         "owner": repos[1].split("/")[0], "repoName": repos[1].split("/")[1], "localPath": None,
         "serviceType": "github", "severityScheme": {"kind": "copilot", "words": {
             "critical": "high", "warning": "medium", "suggestion": "low", "nitpick": ""}}},
    ]
    if SHOWCASE:
        for repository, repo in zip(repositories, repos):
            repository["reviewGuidance"] = SHOWCASE.GUIDANCE[repo]
            repository["isWatched"] = True
    write_envelope(store_root / "repositories.json", repositories)

    # savedQueries.json with reminder. Enum cases use the app's raw values
    # (QueryState "Open", QueryInvolvement "Needs me"); dates are seconds since
    # 2001-01-01, matching Swift's default JSON date codec.
    now_ts = ref_timestamp(2024, 1, 15)
    saved_queries = [
        {
            "github": {
                "createdAt": now_ts,
                "icon": "arrow.triangle.pull",
                "id": "00000000-0000-0000-0000-000000000001",
                "involvement": "Any" if args.scenario == "ui-smoke" else "Needs me",
                "name": "All PRs",
                "reminderEnabled": False,
                "repoPath": "",
                "requestedTeamPaths": [],
                "states": ["Open"],
                "timeUnit": "years",
                "timeValue": 25,
                "updatedAt": now_ts
            }
        },
        {
            "github": {
                "createdAt": now_ts + 1,
                "icon": "bell",
                "id": "00000000-0000-0000-0000-000000000002",
                "involvement": "Needs me",
                "name": "My Daily Reminder",
                "reminderEnabled": True,
                "repoPath": repos[0],
                "requestedTeamPaths": [],
                "states": ["Open"],
                "timeUnit": "days",
                "timeValue": 1,
                "updatedAt": now_ts + 1
            }
        }
    ]
    # SavedQuery is a single-case enum; Swift's synthesized codec wraps the payload
    # in {"github": {"_0": ...}}. Seeds must use that exact shape to decode.
    write_envelope(store_root / "savedQueries.json",
                   [{"github": {"_0": q["github"]}} for q in saved_queries])

    # acceptedRecommendations.json for review-memory flow
    accepted = []
    for repo in repos:
        for num in [1, 2]:
            accepted.extend(generate_recommendations_json(repo, num))
    write_envelope(store_root / "acceptedRecommendations.json", accepted)

    # rejectedRecommendations.json (empty for now)
    write_envelope(store_root / "rejectedRecommendations.json", [])

    # Phase 3: review presets (one custom seed; built-ins ensured by the store)
    write_envelope(store_root / "reviewPresets.json", [generate_custom_preset()])

    # Phase 3: review notes (two live, one tombstone)
    write_envelope(store_root / "reviewNotes.json", generate_notes())

    # reviewedPRs.json with fate badges. Keys match ReviewedPR's synthesized Codable:
    # prNumber/prURL are strings, dates are reference-timestamp numbers.
    reviewed = []
    for repo_index, repo in enumerate(repos):
        for num in [1, 2, 3]:
            merged = num <= 2
            # A globally distinct reviewedAt keeps the reviewed list order deterministic: the panel
            # regroups reviews through a Dictionary, so equal timestamps reshuffle between launches.
            reviewed_at = ref_timestamp(2024, 1, 5 + repo_index * 3 + num)
            reviewed.append({
                "id": f"50000000-0000-0000-0000-0000000000{num + (0 if repo == repos[0] else 10):02d}",
                "prNumber": str(num),
                "prTitle": SHOWCASE.title(repo, num) if SHOWCASE else f"PR #{num}: {sample_title(num)}",
                "prURL": f"https://github.com/{repo}/pull/{num}",
                "repoPath": repo,
                "author": SHOWCASE.author(repo, num) if SHOWCASE else f"user{num}",
                "reviewedAt": reviewed_at,
                "reviewFilePath": f"pr-{num}-{repo.split('/')[-1]}-20240115.md",
                "commitSha": f"abc{num:04d}",
                "conversation": generate_conversation(repo, num),
                "postedRecommendationIds": [],
                "fate": {"state": "merged" if merged else "open",
                         "mergedAt": reviewed_at if merged else None,
                         "closedAt": None, "checkedAt": ref_timestamp(2024, 1, 20)},
                "usage": {"costUSD": 0.02, "inputTokens": 4000, "outputTokens": 1000,
                          "turns": 3, "models": ["fake-fable-1"]},
            })
    write_envelope(store_root / "reviewedPRs.json", reviewed)
    # Review screens use the same isolated directory as the fixture store. Never borrow
    # a developer's saved markdown to make an offline walkthrough appear complete.
    reviews_dir = root / "reviews"
    reviews_dir.mkdir(parents=True, exist_ok=True)
    for review in reviewed:
        (reviews_dir / review["reviewFilePath"]).write_text(
            generate_review_markdown(review["repoPath"], int(review["prNumber"]))
        )
        # A saved Ask conversation sits beside its review, as `<review>.chats.json`
        chats = SHOWCASE.chats(review["repoPath"], int(review["prNumber"])) if SHOWCASE else None
        if chats:
            write_envelope((reviews_dir / review["reviewFilePath"]).with_suffix(".chats.json"), chats)

    # v0 files for storage-migrations flow
    generate_v0_repositories(root)
    generate_v0_saved_queries(root)

    if args.scenario in ["ui-smoke", "watcher-digest"]:
        generate_watcher_events(store_root)

    print(f"Fixtures generated at {root}")

if __name__ == "__main__":
    main()
