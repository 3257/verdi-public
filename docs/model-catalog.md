# Provider model catalog maintenance

Verdi keeps a small, release-maintained model catalog for its built-in CLI providers. It does not
discover models at app launch. Availability can depend on the installed CLI, account, plan, or
gateway, so every picker also keeps an existing saved model visible when it is absent from the
current catalog. That entry is labeled as outside the catalog and remains selected until changed.

## Claude Code

Use the stable family aliases documented by Claude Code: `best`, `fable`, `opus`, `opus[1m]`,
`opusplan`, `sonnet`, `sonnet[1m]`, and `haiku`, plus the CLI default. The CLI resolves aliases
according to current availability. Do not pin the catalog to exact dated model IDs. Check the
[Claude Code model configuration guide](https://code.claude.com/docs/en/model-config) and its
[CLI reference](https://docs.anthropic.com/en/docs/claude-code/cli-usage) when updating.

## Codex CLI

The Codex catalog is a curated snapshot of model IDs shown to users by the supported Codex CLI
release. The `codex debug models` command is experimental, so Verdi does not invoke it at runtime
or treat its output as a stable discovery API. Current entries are GPT-6 Astra, Sol and Luna;
GPT-5.6 Sol, Terra and Luna; and GPT-5.5, alongside the CLI default. Check the official
[Codex CLI reference](https://learn.chatgpt.com/docs/developer-commands?surface=cli) and
[OpenAI model pricing](https://developers.openai.com/api/docs/pricing?tab=suite) before changing
the list or its estimated-cost rates. Only models with a known rate should show an estimate.

## Custom model IDs

Gateways such as Amazon Bedrock need IDs the catalog cannot list (`global.openai.gpt-6.3-astra`).
Settings → Review → Advanced → Custom Model IDs stores extra IDs per provider
(`review.models.custom.<provider>`) and `from → to` rewrites (`review.models.map.<provider>`).
The rewrite runs once, in `CLIReviewProvider.makeInvocation`, so every request and fallback
candidate is mapped. The catalog stays unchanged. Every Settings model picker ends with
**Type a model ID…** (`ReviewModelIDEntry`): it selects the typed ID and adds it to the custom IDs.

## Release checklist

1. Review each provider's official release notes and model configuration docs.
2. Update the provider catalog in `PRReviewProvider.swift`; preserve provider-scoped storage and
   leave CLI-default selection available.
3. Add or update pricing only when an official rate is available; keep unknown models unpriced.
4. Keep saved IDs outside the catalog visible and covered by `PRReviewProviderTests`.
5. Update README, FEATURES and the model picker flow recipe when user-visible choices change.
6. Run the feature-flow check and the full macOS test script.

Last reviewed: 2026-09-26.
