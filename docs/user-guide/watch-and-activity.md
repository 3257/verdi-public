# Watch and Activity

[← Overview](../../README.md) · [Review a PR](review-a-pr.md)

Verdi can check selected repositories for PRs that need your review while the app is open.

## Set it up

In **Settings → Watch**, turn on **Watch my repositories for PRs that need me**. Select the repositories to watch; this list starts empty and is separate from the repositories enabled for browsing. For each repository, choose any teams whose review requests should count. Choose PR duty days, interval, and whether automatic reviews are enabled.

![Watch settings with selected PR duty days](../testing/golden-snapshots/settings-watch-friday-1000-light.png)

Verdi considers PRs requested from you by name or selected team, and PRs assigned to you. A ready PR can be reviewed automatically, with each repository's default configuration or the one you choose under **Review with**; each watched repository shows what that will run. An unready PR is recorded with its blockers and a note you can copy to the author. Oversized PRs wait for your decision. You can disable automatic reviews and keep notifications only. **Check now** runs an explicit check even outside your selected duty days.

A push does not always change the PR. With **Keep the review when a push does not change the PR's own lines** on (the default), Verdi first compares the PR's added and removed lines with those of your last review. This comparison uses GitHub only and has no model cost. When the lines are the same, as after a merge of the base branch or a rebase, Verdi does not review again and Activity shows "not reviewed again". A merge that changes the PR's own lines, such as a conflict fix, gets a review. If GitHub removed your approval for that push, your last review was approved, and automatic approval is on for a watched author, Verdi approves the new commit again. Turn the setting off to review every push.

Settings → Watch has five pages: **Schedule** (when the watcher checks), **Which PRs** (authors, repositories and teams), **Review** (how a PR is reviewed and what holds it back), **Posting** (automatic posts to GitHub) and **Display** (menu bar and Dock). A search in Settings shows all pages at once.

### Watch specific authors

To review every PR that a person or a bot opens, type their GitHub logins in **PRs by these authors**. Separate logins with commas or spaces. A bot matches by its name, with or without `[bot]`.

With logins there, the watcher changes its rule:

- It takes every open PR by those authors in the watched repositories, also when nobody asked for your review.
- It reviews them at once. It does not check readiness, and the size limit does not apply.
- It leaves drafts alone, so an author can move a PR to draft to hold it back.
- It does not take PRs by other authors, also when they ask for your review.

Three switches appear under the field. Combine them as you need:

| Switch | Default | What it does |
|---|---|---|
| **Also take the PRs that need me** | Off | On: the watcher takes the authors' PRs and the PRs that ask for your review. |
| **Review their PRs before they are ready** | On | Off: an author's PR waits for the readiness check, like every other PR. It has an effect only while **Only review PRs that are ready** is on. |
| **Review their PRs whatever the size** | On | Off: an author's PR above the size limit is not reviewed automatically. |

The limit of reviews per check, the PR duty days and **Review with** still apply. A new push to a reviewed PR starts a review of the new commits. Verdi posts nothing to GitHub unless you turn on automatic posting (below). Empty the field to return to the usual rule.

### Post without your check

**Post their reviews without my check** is for the watched authors only, and it is off until you turn it on. It writes to GitHub with your account.

After each review of a watched author's PR, Verdi does this:

1. It checks every finding that is not on GitHub yet a second time (revalidation).
2. It posts the confirmed findings as one review with **Request changes**. It drops refuted findings.
3. When no finding is confirmed and one could not be decided, it posts nothing and the PR waits for you. **A finding that needs a human** changes this for a finding whose second check answers "Needs a human".
4. When the review has no finding left and **Approve the PR when no finding is left** is on, it approves the PR.
5. After a new push it reviews the new commits and does the steps again.

| Option | Default | What it does |
|---|---|---|
| **Dry run** | On | Verdi posts nothing and records what it would post. Read a few results in Activity, then turn it off. |
| **Approve the PR when no finding is left** | Off | On: Verdi approves when no blocking finding is open or undecided. Off: Verdi never approves; the approval is yours. |
| **Wait for the open threads of other reviewers** | On | Verdi does not approve while a review thread by another person or bot is open. The author resolves it, or answers why it does not apply and resolves it. Verdi then approves on the next check; it does not need a new push. |
| **Comment on their PR when it is not ready** | Off | When the readiness check holds back a watched author's PR, Verdi writes one comment with the reasons: failing checks, conflicts, changes requested, or open threads by others. One comment per push and set of reasons. It needs the readiness check on and **Review their PRs before they are ready** off. The dry run applies. |
| **Request changes for** | Warnings and above | The lowest severity that blocks. Confirmed findings below it are posted as comments: they do not block the PR and do not hold back the approval. Select **Every finding** to block for all of them. |
| **A finding that needs a human** | Hold for me | For a finding at a blocking severity whose second check answers "Needs a human". **Hold for me**: the PR waits for you. **Check again, then hold for me**: Verdi checks that finding one more time, which costs one more agent run, and the PR waits for you when the answer is the same. **Treat as a low finding**: Verdi does not post the finding and it does not hold back the approval. A finding whose check gave no answer always waits for you. |
| **Open each review with** | Automated review by Verdi | The first words of each automatic review on GitHub. |
| **Stop after N requests for changes per PR** | 5 | After the limit, the PR waits for you. This stops two bots that answer each other. |

Each automatic post, dry run and stop is in the watcher's notification and in **Reviews → Activity**. An earlier finding that the new review still reports blocks the approval.

## Follow the queue

**Reviews → In progress** shows active and queued reviews. **Reviews → Activity** groups the watcher's journal by day and marks entries since your last visit. Open a review or PR from an entry, copy a note to the author, or start a manual review.

The watcher makes one summary notification per check. Its menu bar item can show queue status and provide Pause, Resume, and Check now; the Dock badge can show queued reviews. Both are controlled in Watch settings. A **Since your last visit** digest catches you up after launch. The watcher runs only while Verdi is open.

![A digest of watcher activity](../testing/golden-snapshots/execution-watcher-digest.png)

*The gallery image uses fixture data, including a deliberately failed review entry.*
