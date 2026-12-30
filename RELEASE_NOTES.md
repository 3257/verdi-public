# Release notes

Verdi has no tagged release yet. These notes describe changes on `main`, one section per change,
newest first. The sections have no version numbers or dates.

## No crash reporting

Verdi no longer includes the Sentry SDK, and it sends no crash reports or diagnostics to any
service. The "Help improve Verdi" choice is gone from setup and from Settings → General, and the
crash test actions are gone from the Debug pane. The app has no third-party package now.

In the Query Filters section, the ticket prefix filter is described as a title prefix filter.

## Settings follow-ups

A repository's review effort now says, under the effort control, when it replaces the effort that
its configuration sets.

With a custom command as the review provider, Settings no longer shows model pickers. The command
chooses its own model, and Verdi passes none.

The "will run" line for a configuration that picks agents by PR size now names the area models as
well as the single-pass model.

An App Default Models row now also names the enabled repositories whose own configuration sets
that model, not only the configuration selected in Settings.

A GitHub thread on a posted warning or critical finding is matched to that finding again when
Verdi has no saved comment id for it. The title match missed the "⚠️" in front of the title.

## Verdi project rename

The Xcode project, Swift module, targets, schemes and source paths are named Verdi.
The app uses `com.verdi.app`, `~/Library/Application Support/Verdi`, and the
`com.verdi.credentials` Keychain service. Preferences, Keychain credentials, review data and
worktrees from earlier versions remain available; the original data is kept. Verdi recognizes
legacy worktree locks while writing new locks with the `Verdi` prefix.

## Custom model IDs and model ID map

Settings → Review → Advanced → Custom Model IDs adds model IDs for Claude Code and Codex that
Verdi's catalog does not list, for example Amazon Bedrock IDs such as
`global.openai.gpt-6.3-astra`. They appear in every model picker for that provider. A model ID
map sends a different ID than the one Verdi would pick, so the built-in configurations keep
working on a gateway that needs prefixed IDs. A Codex "model identifier is invalid" error now
falls back to a lighter model like an unavailable-model error. Existing settings and storage keys
are unchanged; the new ones are `review.models.custom.<provider>` and `review.models.map.<provider>`.

## Which model picker wins

In Settings → Review → Advanced, a model chosen in the configuration's own pickers wins over the
App Default Models below them. An App Default Models row that the selected configuration overrides
now says so and names the model that the configuration sets, for example "Not used by Balanced,
which sets GPT-6 Sol." Change that model in the configuration's pickers.

Every model picker in Settings now ends with **Type a model ID…**. Type any ID the CLI accepts;
Verdi selects it and adds it to Custom Model IDs, so you do not need to add the ID first.

## Review model and settings fixes

- A model fallback skips a lighter model whose mapped ID the CLI has already rejected, so it does
  not send the same rejected ID twice.
- Reviews, chats and investigations again save the model you chose, not the mapped ID. A resume
  maps it once, and a later change to the map takes effect.
- Agent Context warns when the selected provider cannot run the choices: Codex fails every review
  with MCP servers on and tools limited, and always loads repository and personal instructions.
- Changing one Finding Revalidation choice no longer saves the other two, so they keep following
  their defaults.
