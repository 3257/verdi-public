# Contributing to Verdi

Thanks for helping improve Verdi. Bug reports, documentation fixes, and pull requests are welcome. All participation is governed by the [Code of Conduct](CODE_OF_CONDUCT.md).

## Before you start

- Check existing [issues](https://github.com/3257/verdi-public/issues) and pull requests to avoid duplicate work.
- For a substantial change, open an issue first to discuss the user problem and approach.
- Do not include credentials, private repositories, real pull request content, or personal app data in an issue, screenshot, or test fixture.
- For a suspected security vulnerability, follow [SECURITY.md](SECURITY.md) instead of disclosing details in a public issue.

## Make a change

1. Fork the repository and branch from `main`.
2. Follow the architecture and fixture isolation guidance in [AGENTS.md](AGENTS.md) and [Verdi/CLAUDE.md](Verdi/CLAUDE.md).
3. Keep the change focused. Update [FEATURES.md](FEATURES.md) and the relevant README or user guide when behavior changes.
4. Use [docs/development.md](docs/development.md) for build and validation commands. The Xcode project is generated from `Verdi/project.yml`.
5. Open a pull request describing the change, the checks you ran, and any known limitations.

Contributions intentionally submitted for inclusion are licensed under the project's [Apache License 2.0](LICENSE), as described in section 5. You retain the copyright to your own contributions. Only submit work you have the right to license, and preserve relevant notices and third-party license terms.
