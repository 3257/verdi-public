# Security policy

Security fixes are considered for the current `main` branch. Older builds may need to update to receive a fix.

## Report a vulnerability

Do not report a vulnerability in a public issue, pull request or discussion. Do not post exploit details, credentials, private repository content, or personal data there.

Use GitHub private vulnerability reporting: open the [Security page](https://github.com/3257/verdi-public/security/advisories) and select **Report a vulnerability**. Only the maintainer can read the report.

If that form is not available, contact the maintainer through their [GitHub profile](https://github.com/3257) and ask for a private channel. Do not include vulnerability details in that first message.

Include the affected version or commit, steps to reproduce, and potential impact in the private report. Please allow time to investigate and coordinate a fix before public disclosure.

## Security model

Verdi gives the content of a pull request to an AI agent that runs on your Mac with your user account. Treat that content as hostile. The code, the PR description, comments, CI output and file names can contain text that tries to instruct the agent (prompt injection). Verdi limits what such text can do. It cannot remove the risk.

### What Verdi does

- **Review text is labelled.** Prompts mark the PR description, comments, CI output and earlier review history as untrusted text that is not an instruction.
- **Built-in agents get no GitHub token.** Verdi removes the repository's GitHub token from the environment of Claude Code and Codex review processes. A custom command provider does receive it.
- **Built-in agents get a reduced environment.** Claude Code and Codex review processes inherit only basic variables from the environment that Verdi was started in: path, home, locale, proxy and certificate settings, and the Codex API key variables. Other exported tokens and keys are not passed on. Claude Code does not inherit `ANTHROPIC_*`, `AWS_*` or `CLAUDE_CODE_USE_*` variables; to use an API key or Amazon Bedrock, set them in the `env` block of the `settings.json` of the Claude configuration that you select in Verdi.
- **A review agent cannot post or change settings through the `verdi` tool.** The app refuses `post`, `approve` and `comment` from a process that the app started. It also refuses the commands that add, remove or change a repository, that skip findings, and that pause, resume or trigger the watcher. Such a process can still read state, queue a review and stop a review. No `verdi` command changes the posting switch, automatic posting, automatic approval or dry run. Claude Code is also denied the `verdi` command; that rule covers the name `verdi` only, not a link that you created under another name.
- **Claude Code runs with a short tool list.** By default a review can use only Bash, Read, Grep and Glob. `gh`, `git push`, `git config` and `git -c` are denied. Settings files inside the checkout are never loaded. Your hooks and auto memory are off. Your MCP servers are off unless you turn them on.
- **Codex runs in its read-only sandbox.** Approval prompts are off. By default, MCP servers and web search are off.
- **A PR cannot rewrite its own review rules.** Verdi reads guidance files at the merge base. When a PR changes `CLAUDE.md`, `AGENTS.md` or a file under `.claude/`, a Claude Code review does not load the repository's instruction files. The same applies when the PR changes a file that an instruction file imports with `@path`.
- **Git hooks do not run.** Verdi checks out PR code with git hooks disabled.
- **Files outside the checkout are not inlined.** When Verdi adds changed files to a prompt, it refuses symbolic links and paths that leave the worktree.
- **You decide what is posted.** In the app, a review goes to GitHub only after you confirm it. The `verdi` command line tool cannot post until you turn on its switch in Settings, and then only with `--confirm`. Verdi masks token-shaped strings and shortens your home folder path in the text that it posts.
- **Automatic posting is off by default.** The watcher can post reviews of pull requests from the authors you name. Dry run is on by default, so the watcher writes nothing until you turn dry run off. Automatic approval is a separate switch and is off by default.

### What remains

- **An agent can read your files.** The Codex sandbox blocks writes, not reads. Injected text can make an agent read a local file and quote it in the review. Claude Code limits file reads to the working folder; Verdi depends on the CLI to enforce that. Read a review before you post it.
- **A custom command provider inherits the environment of the app.** If you start Verdi from a shell that exports secrets, your custom command receives them. Built-in agents do not.
- **The `verdi` caller check has a limit.** The app identifies an agent by its parent processes. A process that detaches from its parent is not recognized. For posting, the switch in Settings and `--confirm` still apply. Keep the posting switch off unless you use it. The repository and watcher commands have no second check.
- **Turning off "restrict tools" opens an outbound channel.** With the restriction off, Claude Code may use WebFetch and Task without asking, and Verdi no longer turns off web search for Codex. Injected text can then send data to another server.
- **"Repository + personal" scope applies your own settings to PR code.** Your personal allow rules and, when MCP is on, your MCP servers then act on a checkout that the PR author controls.
- **Codex always loads `AGENTS.md` from the checkout.** When a PR changes that file, Verdi writes a warning to the review log and the watcher does not post that review automatically. The review screen and `verdi results` show the warning, and so does a `verdi post` or `verdi approve` dry run. The warning does not stop a post that you confirm. Before a terminal session, Verdi asks first. It cannot stop Codex from reading the file.
- **Instruction files can point to other files in prose.** Verdi follows `@path` imports. It does not follow a sentence such as "read docs/rules.md" to a file that the PR changes.
- **A custom command provider has no limits from Verdi.** Verdi runs the command that you configured and gives it the GitHub token. What the command can do depends on the command.
- **A verdict is the output of a language model.** A PR can be written to persuade the reviewer that it has no problem. If you turn on automatic approval, such a PR can receive an approval from your account, and that approval can satisfy branch protection. Keep automatic approval off for a repository where an approval allows a merge.
- **"Continue in Terminal" starts an interactive session in the checkout.** It uses your own provider settings and permission prompts. The review limits above do not apply to it. When the PR changes an instruction file, Verdi asks before it opens the session. Claude Code can then start without the repository's instruction files. Codex cannot: it reads the changed `AGENTS.md` if you continue. Verdi depends on the Claude Code CLI to leave the files out, and you can still open them yourself in the session.

Verdi does not use the App Sandbox. A build from source is ad-hoc signed and is not notarized.
