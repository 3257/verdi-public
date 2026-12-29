#!/usr/bin/env python3
"""Check a fresh golden capture extraction against the committed baselines.

`golden_ui.sh verify` proves two captures agree with each other; this proves they agree with the
committed standard in docs/testing/golden-snapshots/. Every manifest case found in the extraction
is compared with the standard tolerance (channel 12, max 0.5% changed pixels); an environment
mismatch (OS/Xcode build, scale, appearance, locale, timezone) reports `unavailable` and fails.

Usage:
    python3 scripts/check_golden_vs_committed.py --captured DIR [--case ID]...
"""

import argparse
import json
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import compare_golden_snapshots  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[1]
BASELINE_DIR = ROOT / "docs" / "testing" / "golden-snapshots"
MANIFEST = BASELINE_DIR / "manifest.json"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--captured", required=True, help="Directory of fresh caseID.png/.json pairs")
    parser.add_argument("--case", action="append", dest="cases", help="Only check these case IDs")
    parser.add_argument("--difference", default=str(ROOT / "artifacts/golden/vs-committed-diffs"))
    parser.add_argument("--channel-tolerance", type=int, default=12)
    parser.add_argument("--max-changed-percent", type=float, default=0.5)
    args = parser.parse_args()

    captured = pathlib.Path(args.captured)
    diff_dir = pathlib.Path(args.difference)
    wanted = set(args.cases) if args.cases else None

    results = []
    failures = []
    for case in json.loads(MANIFEST.read_text())["cases"]:
        case_id = case["caseID"]
        if wanted and case_id not in wanted:
            continue
        fresh_png = captured / f"{case_id}.png"
        fresh_meta = captured / f"{case_id}.json"
        if not (fresh_png.exists() and fresh_meta.exists()):
            print(f"{'missing':9} {'-':>8}  {case_id}")
            failures.append(case_id)
            continue
        result = compare_golden_snapshots.compare(
            BASELINE_DIR / case["baseline"], fresh_png,
            {key: value for key, value in case.items() if key not in ("baseline", "caseID", "flow", "test", "sha256", "fixtureRevision")},
            json.loads(fresh_meta.read_text()),
            diff_dir / f"{case_id}-diff.png",
            args.channel_tolerance, args.max_changed_percent,
        )
        status = result["status"]
        percent = result.get("changedPercent")
        percent_text = f"{percent:.4f}" if percent is not None else "-"
        print(f"{status:9} {percent_text:>8}  {case_id}")
        if status != "passed":
            failures.append(case_id)
            if result.get("reason"):
                print(f"{'':9} {'':>8}  {result['reason']}")
        results.append(case_id)

    print(f"{len(results) - len(failures)}/{len(results)} match the committed baselines")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
