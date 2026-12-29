#!/usr/bin/env python3
"""Compare two golden-capture extractions of the same group for reproducibility.

`scripts/golden_ui.sh verify` runs a group twice (without rebuilding) and points this at the two
directories. Each case's PNG/JSON pair is compared with the standard tolerance; the command exits
non-zero if any case fails (dimensions differ or changed pixels exceed the threshold). A case whose
environment metadata differ reports `unavailable`, which also fails.

Usage:
    python3 scripts/verify_golden_repeats.py --a DIR --b DIR [--difference DIR]
"""

import argparse
import json
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import compare_golden_snapshots  # noqa: E402


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--a", required=True, help="First capture extraction directory")
    parser.add_argument("--b", required=True, help="Second capture extraction directory")
    parser.add_argument("--difference", help="Directory for difference images (default: <a>/diffs)")
    parser.add_argument("--channel-tolerance", type=int, default=12)
    parser.add_argument("--max-changed-percent", type=float, default=0.5)
    args = parser.parse_args()

    a = pathlib.Path(args.a)
    b = pathlib.Path(args.b)
    diff_dir = pathlib.Path(args.difference) if args.difference else a / "diffs"

    cases = sorted(path.stem for path in a.glob("*.png"))
    if not cases:
        print(f"FAIL: no captures found in {a}", file=sys.stderr)
        return 1

    failures = []
    for case in cases:
        png_b = b / f"{case}.png"
        meta_a = a / f"{case}.json"
        meta_b = b / f"{case}.json"
        if not (png_b.exists() and meta_a.exists() and meta_b.exists()):
            print(f"{'missing':9} {'-':>8}  {case}")
            failures.append(case)
            continue
        result = compare_golden_snapshots.compare(
            a / f"{case}.png", png_b,
            json.loads(meta_a.read_text()), json.loads(meta_b.read_text()),
            diff_dir / f"{case}-diff.png",
            args.channel_tolerance, args.max_changed_percent,
        )
        status = result["status"]
        percent = result.get("changedPercent")
        percent_text = f"{percent:.4f}" if percent is not None else "-"
        print(f"{status:9} {percent_text:>8}  {case}")
        if status != "passed":
            failures.append(case)
            if result.get("reason"):
                print(f"{'':9} {'':>8}  {result['reason']}")

    print(f"{len(cases) - len(failures)}/{len(cases)} reproducible")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
