# Get started with Verdi

[← Overview](../../README.md) · [Review a PR →](review-a-pr.md)

Verdi runs on macOS 14 or later. Building it from source requires a current Xcode; the project is verified with Xcode 26.3 and 27.2. Reviews require [GitHub CLI](https://cli.github.com/) and at least one supported AI CLI provider.

## 1. Build and open

Copy this repository's HTTPS URL from GitHub's **Code** button, then:

```bash
git clone "$(pbpaste)" Verdi
cd Verdi
open Verdi/Verdi.xcodeproj
```

Run the **Verdi** scheme for macOS. If you want to sign the app with your own team, copy `Verdi/Config/Local.xcconfig.example` to `Verdi/Config/Local.xcconfig` and remove the `//` from the three signing lines: your team, `CODE_SIGNING_ALLOWED = YES` and `CODE_SIGNING_REQUIRED = YES`. Without that file the build is ad-hoc signed.

## 2. Connect GitHub

Install and authenticate `gh`:

```bash
brew install gh
gh auth login
gh auth status
```

The default connection uses your `gh` session. In **Settings → General → Integrations**, you can instead save a personal access token and choose **gh CLI with token** or **REST API with token**. The `gh` executable is still needed. Verdi ignores inherited `GH_TOKEN` and `GITHUB_TOKEN` so they cannot silently switch the account it uses.

If you use several GitHub accounts, set a repository's identity in **Settings → Repositories → GitHub Authentication**. Select a named `gh` account or a saved token profile, then use **Test access** before saving. This checks visibility; it does not post a comment.

## 3. Choose a review provider

Install Claude Code or Codex CLI using the provider's instructions, sign in through its CLI, then choose it in **Settings → Review**. Verdi also supports a custom CLI command with `{url}` and `{prompt}` placeholders. The first-run window detects installed providers and lets you select a provider-specific model. **Settings → Health** checks readiness without showing credentials.

Claude Code is the initial provider. Codex runs through `codex exec --json` in a read-only sandbox. Models and authentication depend on your provider account and CLI version; a successful readiness check does not guarantee that a particular model request will succeed.

## 4. Add a repository

In the first-run window, add an `owner/repo`, or discover repositories available through your teams. Verdi checks each repository's access. You can skip setup and return to it from **Settings → General → Setup**. Existing configured installations open straight into the app.

For later changes, use **Settings → Repositories**. **From my teams…** needs the `read:org` scope on your GitHub authorization. If team discovery is unavailable, enter the repository directly.

![A ready first-run setup window](../testing/golden-snapshots/onboarding-ready.png)

*The first-run window is a guide, not a gate: Skip and close remain available.*

## 5. Give reviews local code context

A local clone lets Verdi stage the PR in a pooled worktree and give the reviewer access to changed code. Put clones under the clone search folders in **Settings → Review → Review Worktrees** (the defaults are `~/Developer`, `~/Projects`, `~/Code`, `~/src` and `~/WorkProjects`), or set **Local clone** on the repository. The first-run window can also create a clone. Without one, Verdi can still review using the fetched diff and changed files.

When the setup window closes, **All PRs** is ready for the repositories you added. [Start a review →](review-a-pr.md)
