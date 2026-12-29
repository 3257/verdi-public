# Verdi (app target)

The app itself lives here. Its documentation does not, so there is only one copy to keep true:

| Read this | For |
|---|---|
| [../README.md](../README.md) | What the app is, setup, how a review runs, the settings |
| [../docs/development.md](../docs/development.md) | Build, validation, local data storage, testing |
| [../FEATURES.md](../FEATURES.md) | Every feature, grouped. Bundled into the app and shown in Settings → About |
| [CLAUDE.md](CLAUDE.md) | Architecture notes for coding agents: services, data flow, conventions, gotchas |

Regenerate the Xcode project from this folder after you add or remove a file:

```bash
xcodegen generate
```

Build and test from the repository root:

```bash
xcodebuild -project Verdi/Verdi.xcodeproj -scheme Verdi \
  -destination 'platform=macOS' -derivedDataPath Verdi/.derivedData \
  CODE_SIGNING_ALLOWED=NO test
```
