# Settings and troubleshooting

[← Overview](../../README.md) · [Get started](getting-started.md)

**Settings** has panes for General, Layout, Repositories, Review, Watch, Notes & Findings, Health, Insights, Debug, and About.
Use **Search Settings** to find controls inside those panes. Results appear under the matching pane
with a page path; click a result to open its section. For example, **Privacy and diagnostics** goes
to General, while **Review Worktrees** opens Review → Advanced. The right pane filters to matching
sections while you search. Search also covers explanatory sentences, control labels and loaded content such as Health
results, repository names and notes, with matching words highlighted throughout. Built-in copy is
searchable before its pane has been opened. Clear the search to restore the full pane.

| If you want to… | Go to… |
|---|---|
| Reopen first-run setup or choose GitHub connection mode | **General** |
| Try another layout for the window, review screen or diff | **Layout** |
| Add or test a repository, account, or local clone | **Repositories** |
| Select the active provider and CLI account | **Review → Provider** |
| Choose a review plan, posting behavior or concurrency | **Review → Review** |
| Configure automatic checks, verification model and effort | **Review → Revalidation** |
| Configure worktrees and agent instructions | **Review → Advanced** |
| Choose watched repositories, duty days, and notifications | **Watch** |
| Save and mirror notes or findings | **Notes & Findings** |
| Check GitHub, provider, clones, or review slots | **Health** |
| Inspect sanitized command metadata or copy a bug report | **Debug** |

![Health checks for app integrations](../testing/golden-snapshots/settings-health-1000-light.png)

## Changing review settings

Effort sliders snap to **Low, Medium, High, Extra high and Max**; the current level remains visible. Choose **CLI default** to let the CLI decide, or **Use configuration / Use global** to inherit. Higher effort can cost more, and supported levels depend on the model. Tool budgets retain numeric entry; size thresholds keep precise fields and steppers.

Under **Review → Review → Advanced configuration**, **Custom Model IDs** adds model IDs your CLI accepts but Verdi's list lacks, such as Amazon Bedrock IDs (`global.openai.gpt-6.3-astra`), to every model picker of the selected provider. Below them, map rows make Verdi send the right-hand ID whenever it would send the left-hand one, for every review, check, resume and fallback; the CLI default is never replaced. Each provider keeps its own lists.

For Codex, the same section has **cost rates** in USD per million tokens. Codex reports tokens, not a price, so Verdi estimates the cost from its own rate table. Add a rate (input, cached input, output) for a model ID that the table lacks, or to replace the table's price for that ID. Leave the model ID empty to set the rate of the Codex default; Verdi does not read your Codex configuration, so it cannot name that model. A rate applies to runs that start after you add it. Without a rate, such a run shows **Cost unavailable**.

To use a model ID without adding it first, choose **Type a model ID…** at the end of any model picker in Settings and type the ID. Verdi selects it and adds it to **Custom Model IDs**. A model chosen in the configuration's own pickers wins over **App Default Models**; an App Default row that the selected configuration overrides says so.

**Defaults for provider** on the Revalidation page chooses which provider's settings you edit. It does not switch the active review provider. A repository using Claude Code inherits Claude Code defaults even if the app's active provider is Codex.

Editing a repository opens **Repository**, **Review**, **Revalidation** and **Guidance** pages. The summary shows its effective provider and automatic revalidation status/source. Changing pages keeps your drafts; **Save** applies every page, while **Cancel** discards the draft. Global settings apply automatically.

Local clone discovery and validation run in the background; you can keep editing or change pages while the check finishes.

## Layout options

**Layout** shows each alternative as a rough picture beside the classic one. Click a picture to
switch; the change applies at once. Classic stays the default, and every layout keeps every action.

| Setting | Classic | Alternative |
|---|---|---|
| **Main window** | Sidebar, list and review | **Two columns**: the sidebar is hidden and a menu at the top of the list reaches every saved query, Reviewed PRs, In progress and Activity, and New PR Query. The review gets the width. Showing the sidebar with the toolbar button still works. |
| **Review screen** | Severity and posted chips; every finding shows its whole comment and nearby discussion | **Tidy**: a To post / Posted / All control and a Severity menu. A finding takes two lines until you move to it with the mouse or J and K; then it shows its comment, nearby discussion and actions. Open Diff is a labelled button. |
| **Review header** | Icon buttons for Open PR, Continue in Terminal, Review changes and Re-review | **Grouped**: the same buttons in groups (go somewhere, hand off, spend money) with Review changes and Re-review named. **Review again**: Terminal, one **Review again** button and Open Diff; a click reviews only the commits since the review, and a right-click offers a full re-review and the presets. **Actions menu**: one **Actions** menu beside Open Diff. Outside Classic, the PR number opens the PR on GitHub. |
| **Findings** | Every finding in one list | **Triage deck**: one finding at a time. **Space** keeps it for posting, **X** skips it, **E** edits, **I** investigates, **Return** opens it in the diff, and **←** and **→** move. **Show List** returns to the list. |
| **Finding actions** | Icons on the finding in the list, key buttons under the deck card, labelled Edit and Delete in the diff | **One bar**: the same labelled bar under the finding in the list (on the finding you move to), the deck and the diff: Investigate, Ask, Edit, Delete, and Open in Diff; the deck adds Skip and Keep. **Card strip**: one row of icons on the finding's title line everywhere, each showing its name on hover; the deck's bar keeps only Skip, Open in Diff, Keep and the arrows. **Agent menu**: Investigate, Resume reviewer and Ask in one **Agent** menu that says what each costs, with Edit and Delete as icons. Every choice keeps the keys: **I**, **R** (resume the reviewer), **A**, **E** and **⌫**. |
| **Diff toolbar** | Split/Unified and Diff/Since review as two segmented controls; a GitHub comments menu; tall inline finding cards | **Compact**: one View menu holds both choices, the inline comments switch and a jump list of GitHub comments. Inline findings put Investigate, Edit and Delete on the title line. |
| **Quick actions (⌘K)** | Off | **On**: ⌘K or **View → Quick Actions…** opens a search box. Type to run an action on the open review, go to a list or saved query, or open a reviewed PR. Paste a PR link (or `owner/repo#123`) to review it with the repository's provider; when the PR already has a review, Verdi asks whether to open it or review again. **↑ ↓** pick and **Return** runs. |

## Common fixes

- **No PRs or “repository not found”:** Verify `gh auth status`, then use **Test access** with the repository's selected GitHub identity. If the repository moved or was renamed, check **Health** and update its configured path.
- **No team repositories:** Refresh your `gh` authorization with `gh auth refresh -s read:org`, or add the repository by `owner/repo`.
- **Provider unavailable:** Open **Health**, check that its CLI is installed and signed in, and confirm the selected provider and model in **Review**. Finder launches may have a different PATH from your shell.
- **Local clone unavailable:** Put it under a configured clone search folder or set **Local clone** on the repository. The clone's origin must identify the GitHub repository.
- **A review is taking too long:** Open **Reviews → In progress** to inspect it. Use **Stop** to cancel the review.
- **A post fails:** Read the GitHub response in the posting sheet. Use **Copy details**, **Health**, and **Debug → Recent Commands** to check the selected identity and command outcome.
- **Notes show unsaved changes:** Use **Retry saving notes** in **Notes & Findings**. Existing unreadable files are preserved.

Verdi stores its app data under `~/Library/Application Support/Verdi/` and credentials in macOS Keychain. [Privacy](../PRIVACY.md) explains what it stores and what external services receive.
