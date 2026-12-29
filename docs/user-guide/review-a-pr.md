# Review a pull request

[← Overview](../../README.md) · [Get started](getting-started.md) · [All screenshots](screenshots.md)

## Find the PR

Choose **All PRs** for a configured repository, or open a saved query. Filter by state, time, involvement, team, ticket prefix, or text. Each saved query remembers its own search and repository filters. Select a PR to see its detail.

![Browsing pull requests in the three-column window](../testing/golden-snapshots/browsing-dense-1280-light.png)

## Start a review

Choose a configuration from the review action:

| Configuration | What it does |
|---|---|
| **Quick** | One low-effort agent for a fast first pass |
| **Balanced** | One medium-effort agent, including security |
| **Deep** | Two high-effort agent groups |
| **Exhaustive** | Four high-effort agent groups |
| **Security** | A focused security pass |

Custom configurations can adapt to PR size. The menu shows agent count and effort before you start. For a manual review, Verdi warns if checks, conflicts, review threads, requested changes, or draft status make the PR unready. You can review anyway, copy a note to the author, or cancel. Large PRs above the configured confirmation line also ask before spending.

### Review a list of PRs from the clipboard

Copy a list of PRs from Slack, a browser, a document or an email, with its titles and links, and choose **File → Review PRs from Clipboard…** (⇧⌘V). Pasting the list into Quick Actions (⌘K) offers the same. Verdi reads the links behind the copied text, so a bullet list whose visible text is only `#4101 – title` still works. A sheet lists each PR with its title from GitHub:

- New PRs are ticked.
- PRs you reviewed before are unticked; tick one to review it again from the start.
- PRs already running or waiting in the batch queue are not offered.
- PRs GitHub did not return are marked **Unavailable**.

**Review** puts the ticked PRs in the batch queue. They run as a batch from a PR list does: each with its repository's review configuration, at most the batch concurrency from **Settings → Review** at a time. Every ticked PR is reviewed even when it is not ready, because you chose it; only a PR above the size limit is skipped, with the reason. Follow them in **In progress**.

Verdi reads the PR head and diff, prepares changed-code context, and uses a local worktree when a clone is available. Progress shows agent activity, model, tokens, and cost. **Stop** cancels the review and its provider processes; closing the progress window leaves the review running.

![Live review progress](../testing/golden-snapshots/execution-progress-1280-light.png)

## Decide what to post

The review screen lists the findings. Click **Open Diff** in the header to see them on changed lines in a window of its own, with an inspector for findings and discussion on the right. Buttons at the end of the diff toolbar show the changed-files list, open verification history and hide the inspector. Each review has one diff window; opening it again brings that window forward. Unified and side-by-side diff layouts are available. Click a finding's title or path to jump to its code in that window. External GitHub threads appear at their lines, separately from Verdi findings; replies posted after the review are marked New since review.

A finding shows its title, location and comment. Confidence appears as one to three bars (click them for what the level means) until an investigation's verdict replaces it; the verdict appears as a chip that opens its summary, cost and **Details**. Point at a finding, or move to it with the keyboard, to show **Investigate**, **Edit** and **Delete**; right-click it for the same actions and **Resume Reviewer**. Posted findings fold into a **Posted** group under the open ones.

Select, edit, reject, or add findings before posting. A bar with **Verify Selected** and **Post Selected** appears at the bottom while findings are selected; the diff window shows the same selection. **Investigate** asks an agent to verify one claim against the code; its evidence and verdict are saved with the review. **Verification history**, in the diff window, lets you reopen earlier checks. The posting sheet previews the selected comments and the written review, then posts your chosen verdict to GitHub. Verdi will not silently post every finding.

Choose its model and reasoning effort in **Settings → Review → Revalidation**. Choices are saved separately per provider and default to the built-in Balanced model at Medium effort. Turn on automatic revalidation to immediately start one shared check after each completed review for Medium and High confidence findings; it is off by default and never posts comments. In **Settings → Repositories**, edit a repository to override automatic revalidation, model and effort separately; **Use global settings** inherits each field from Review Settings. Overrides are stored per provider with the repository and are separate from full-review effort. They also apply to resumed checks; already running checks retain their starting settings. Verification starts with complete relevant files within a 24,000-character budget. Other code and the full diff remain available to inspect. **Verify Selected** shares one session and requests at most ten tool calls; individual checks request eight. These are requested limits rather than spending caps. Verification returns evidence and a verdict without generating a patch. Resuming retains earlier session history and may cost more than a fresh check.

### Where a finding posts

GitHub accepts an inline comment only on a line that a diff hunk shows. The reviewer quotes the code each finding flags, and Verdi looks for that quote in the file at the reviewed commit before the review is saved. No model is involved in this check. A badge on the finding tells you the result when it changes where the finding posts:

- **Line corrected**: the quoted code was a few lines away, so the finding moved to it. The tooltip names the line the reviewer reported.
- **Line not found**: the quoted code is not in the file. Verdi does not trust the line, and the finding posts in the review body with the file named.
- **Not on the diff**: the line is correct but outside the diff hunks, or a suggestion covers lines outside them. The finding posts in the review body. In the diff window it is listed under its file, with the reason.
- **Line unchecked**: the reviewer quoted no code, so the line was posted as reported.

A finding drawn on a line in the diff is one that posts on that line.

### Continue in Terminal

To keep discussing a review with full AI context, click **Continue in Terminal** in the review header. Verdi checks out the reviewed commit in the worktree the review used, then opens your default terminal app there. With Claude Code or Codex CLI, a click continues a copy of the reviewer's session, so Verdi's own resumes keep the original. Right-click the button, or a review in the Reviews list, to choose another agent's session or a new session in either CLI.

If the original worktree is busy, Verdi uses another slot and starts a new session from the saved review instead, and says so. The worktree stays locked while the CLI runs, so new reviews use other slots. It unlocks when you quit the CLI or close the window. The terminal session is interactive and asks for permissions like any session you start yourself. It needs a local clone of the repository and local worktrees turned on.

![Findings beside a pull request diff](../testing/golden-snapshots/review-diff-1280-light.png)

### Keyboard while reading findings

| Keys | Action |
|---|---|
| ↓ / J, ↑ / K | Next or previous finding |
| Space | Select or deselect the focused finding |
| Return | Open its location in the diff |
| E, I, Delete | Edit, investigate, or remove it |
| ⌘Return | Open posting for selected findings |

The **Findings** menu exposes window-wide shortcuts and the same actions are available to accessibility tools. Editing a comment keeps typing keys in the editor.

## Follow-up commits

**Review changes** uses the previous review's context and checks only new commits. It brings forward still-open findings and reports which earlier findings were addressed or became obsolete. If the PR was rebased, Verdi falls back to a full review.

For a no-cost look, open the diff window and choose **Since review**. This read-only comparison does not call an AI provider. If the saved commit is no longer the comparison base after a force-push or rebase, Verdi explains why the delta is unavailable while keeping the full diff accessible.

![Verification history for a reviewed PR](../testing/golden-snapshots/review-verification-history-1280-light.png)

## If posting fails

The posting sheet shows GitHub's error and offers **Copy details**. **Settings → Health** checks account and repository access; **Settings → Debug → Recent Commands** shows sanitized command metadata. A repository using the wrong account can be corrected under **Settings → Repositories → GitHub Authentication**.
