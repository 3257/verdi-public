# Golden screenshots

This folder contains only reviewed baseline PNGs and their capture metadata. Full XCUITest and
fixture galleries belong in temporary or ignored run artifacts; they are evidence, not baselines.

## Capture requirements

- Capture the app window at 1280×900 and 960×760, and Settings at 1000×800.
- Fix the fixture revision, locale (`en_GB`, set by the UI tests' launch arguments), the fixture
  clock (`--ui-fixed-date`, which relative ages such as "6 days, 14 hrs" follow), scale,
  appearance, and settled animation state. Record the OS build, Xcode version and the Mac's time
  zone for each capture: fixture times render in that zone, so a capture from another zone
  compares as unavailable.
- Save the exact displayed window content. Do not crop, resize, mask, or normalize visible UI.
- A baseline is added only after its behavioral test passes and a reviewer inspects repeated
  captures. Tests must never update baseline files.

Each case in `manifest.json` identifies its flow and test, baseline path and SHA-256, dimensions,
scale, appearance, locale, timezone, OS build, Xcode version, and fixture/source revision. The
comparer checks OS build, Xcode version, scale, appearance, locale, and timezone. Missing or
mismatched environment metadata returns `unavailable`, which is not a visual pass.

## Comparison

```sh
python3 scripts/compare_golden_snapshots.py \
  --baseline docs/testing/golden-snapshots/<case>.png \
  --current artifacts/ui-tests/<run>/<case>.png \
  --baseline-metadata docs/testing/golden-snapshots/<case>.json \
  --current-metadata artifacts/ui-tests/<run>/<case>.json \
  --difference artifacts/ui-tests/<run>/<case>-difference.png \
  --report artifacts/ui-tests/<run>/<case>-comparison.json
```

Images are decoded as RGB without resizing. A pixel changes if any channel differs by more than
12/255; comparison passes only when at most 0.5% of pixels change and dimensions match. The
difference image marks changed pixels red and shows tolerated channel noise in gray.

## Promotion

Baseline promotion is deliberately separate from comparison. First review the behavior result,
current image, difference image, and metadata. Then update the PNG, metadata, SHA-256, and manifest
case together with the explicit promotion command below. The metadata JSON must include `caseID`,
`flow`, `test`, `width`, `height`, `scale`, `appearance`, `locale`, `timezone`, `osBuild`,
`xcodeVersion`, and `fixtureRevision`.

```sh
python3 scripts/promote_golden_snapshot.py \
  --manifest docs/testing/golden-snapshots/manifest.json \
  --case-id settings-dark \
  --image artifacts/ui-tests/<run>/settings-dark.png \
  --metadata artifacts/ui-tests/<run>/settings-dark.json \
  --baseline-dir docs/testing/golden-snapshots
```

The command refuses to replace an existing case unless `--replace` is supplied. Never promote
from an environment-mismatch result or a failed behavior test. Capture the same case repeatedly
and inspect the images before promotion; the command records the selected image but cannot approve
its visual correctness.
