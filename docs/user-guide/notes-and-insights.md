# Notes, exports, and Insights

[← Overview](../../README.md) · [Settings and troubleshooting](settings-and-troubleshooting.md)

## Keep review knowledge

**Settings → Notes & Findings** stores notes about a repository's review conventions. A note can apply to the whole repository or to path patterns. You can disable a note without deleting it. Accepted and rejected findings can also be retained as review memory. Local app data remains the source of truth.

![Notes and findings settings](../testing/golden-snapshots/settings-notes-1000-light.png)

## Mirror selected records

The Notes pane can copy notes and selected review data either into a separate notes repository or into each clone's `.review` folder. Notes, accepted/rejected feedback, compact review ledgers, and full review documents have separate switches. The ledger holds metadata such as PR, commit, model, cost, and counts; full documents can contain code and review text and stay off by default. **Write now** and **Read back** are manual options. Automatic writes, Git commits, and pushes are separate choices; the default writes files only.

### Encrypted exports

For a new archive, enable **Encrypt exported files**, choose an empty destination, and unlock it with a strong passphrase. **Remember in Keychain** is optional. Keep a recovery copy of the password outside Verdi: losing both the password and Keychain entry loses access to encrypted copies. Existing local notes and reviews remain readable.

Verdi blocks encrypted writes into an existing plaintext destination or history. Encryption does not secure past plaintext commits or automatically migrate them. A wrong password or tampered archive cannot overwrite local records during **Read back**. Before using a real mirror, try **Write files only** with a disposable folder and confirm the destination contains opaque `.enc` files and a `.verdi-archive.json` manifest.

Use **Read archive files** to inspect an unlocked archive in Verdi. **Save readable copy** exports one selected JSON or Markdown file to a location outside the encrypted archive and its Git repository, so you can open it in another editor. That plaintext copy is an explicit export and is not synchronized automatically.

## See what reviews accomplish

**Settings → Insights** summarizes local reviews and available mirrored ledgers. Filter by period and provider to see cost, findings, posted findings, follow-up outcomes, review sizes, and model mix. Empty states stay empty until review records exist.

![Insights settings with an empty demo period](../testing/golden-snapshots/settings-insights-1000-light.png)
