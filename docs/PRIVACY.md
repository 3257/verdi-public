# Verdi privacy

Verdi runs on your Mac and connects to GitHub and the review provider you choose. This note
describes the current application behavior; it is not a promise that a provider retains or
processes data in a particular way. Each provider's terms and privacy policy apply to data sent
to that provider.

## Information handled on your Mac

Verdi stores repository configuration, review results, notes, session diagnostics and preferences
in local application storage.

GitHub credentials depend on the connection you choose. In the default mode the GitHub CLI (`gh`)
holds your credentials. Verdi asks `gh` for the token of the account it needs (`gh auth token`)
and keeps that token in memory only. A GitHub token that you enter in Settings is stored in the
macOS Keychain. The Bitrise token, if you save one, is also stored in the Keychain.

When no default repository is saved, Verdi looks for a `GITHUB_REPO` value in its environment and
then in `~/.zshrc`, `~/.bashrc`, `~/.bash_profile` and `~/.zprofile`. It reads those files on your
Mac and uses only that value.

Provider credentials are managed by the configured provider CLI and its configuration; Verdi does
not include their values in review prompts or its bug report. Local session diagnostics can contain
error descriptions and command metadata. Review prompts, credentials and repository file contents
are excluded from command history and bug reports, though local diagnostic content should still be
reviewed before sharing.

## Information sent to services

- **GitHub:** Verdi sends authenticated requests to GitHub to list repositories and pull requests,
  fetch review context, and (when requested) post comments or reviews. Requests include the
  repository and pull request information needed for those actions.
- **Pull request attachments:** When a PR description links images or videos that GitHub hosts
  (`github.com/user-attachments`, `user-images.githubusercontent.com`,
  `private-user-images.githubusercontent.com`), Verdi downloads them for the review. These
  downloads carry no credentials and no cookies.
- **Review provider:** When you start a review, investigation or other provider action, Verdi
  sends the relevant pull request details and code context to the configured provider. The
  provider is a CLI on your Mac (Claude Code, Codex CLI, or a custom command). It processes the
  request under its own account, configuration and terms. Code and diffs therefore may leave
  your Mac as part of an action you start.
- **Bitrise:** Off by default. When you turn on Bitrise and save a Bitrise token, Verdi sends that
  token and the app and build identifiers from a failed check's Bitrise link to `api.bitrise.io`.
  It reads the failed tests, failed steps or the end of the build log. These results go to the
  review provider with the rest of the review context.
- **Sentry:** Crash reports and diagnostic breadcrumbs are sent only when the person has enabled
  **Help improve Verdi** and the build has `SENTRY_DSN` configured. The choice defaults off, and
  disabling it closes the SDK. A build from this repository has no `SENTRY_DSN` unless you add
  one. While sending is on, every line that Verdi writes to its log becomes a breadcrumb. Verdi
  removes home-folder names, email addresses and token-shaped strings from each line first.
  Repository names and pull request numbers stay in these lines. Verdi turns off the
  Sentry SDK's own records of network requests, so request URLs are not sent. Sentry's default PII collection is
  disabled; explicitly assigned user context can be included while consent is enabled. Arbitrary
  error `userInfo` remains in the local session log. Sentry's collection and retention are
  governed by its terms and the configured Sentry project.

Verdi does not operate a Verdi-hosted service that receives your tokens, repository contents,
prompts or diffs. It does not send tokens to the review provider as prompt text; credentials are
used by the selected CLI to authenticate. GitHub and providers may receive the credentials needed
to authenticate requests, according to their own protocols.

## Git exports

Settings → Notes & Findings can mirror notes, finding feedback, review documents and ledgers
to the folder you choose. These copies are plaintext unless **Encrypt exported files** is enabled.
Encryption protects them before writing or committing: record contents and repository/path metadata
are authenticated AES-256-GCM ciphertext with opaque filenames. Cryptographic parameters, file
counts/sizes and Git timing remain visible. The recovery password stays in memory, or optionally
in the separate `com.verdi.export-encryption` Keychain entry, never in preferences or Git.

Application Support remains readable locally. Losing Keychain access pauses encrypted exports
without changing local records. Another Mac needs the same recovery password to read the archive.
Existing plaintext Git history is not encrypted retroactively; Verdi requires a fresh destination
and does not automatically migrate, delete or replace your original archive.

**Read archive files… → Save readable copy…** explicitly creates one unencrypted JSON or Markdown
copy for your editor. Verdi requires a destination outside the archive and Git folders, and does
not automatically sync this copy. The encrypted source and authoritative local records stay intact.

## Before sharing diagnostics

The bug report removes home-folder names and email addresses, and masks common token shapes.
Command records omit prompt bodies and tokens. The masking works on patterns, so a secret in an
unusual format can remain. Repository names, pull request numbers, settings, health results and
session log entries can also remain. Review a bug report before you send it.

## Contact

For a privacy question about Verdi, open an issue in the project repository. For data held by
GitHub, Bitrise, Sentry or a review provider, contact that service under its own privacy policy.
