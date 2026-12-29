#!/usr/bin/env python3
"""Report the remaining validation gaps per flow.

Joins the flow recipes (id + mode), the coverage mapping in
`fixture_coverage_table.py` (status + covered-by), the golden manifest and the
visual checkpoint accounting in `golden_cases.py`, then prints each flow's mode,
status, visual checkpoint (baseline / shared / not applicable) and committed
golden baselines, sorted so the least-covered flows come first. This is a
planning aid: the status comes from the curated coverage mapping, not from
parsing prose. Exit code is non-zero when a flow's visual checkpoint is
unaccounted.

Usage:
    python3 scripts/report_gaps.py [--status partial,unit,open]
"""

import argparse
import json
import pathlib
import sys
from collections import Counter

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import fixture_coverage_table  # noqa: E402
import golden_cases  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[1]
MANIFEST = ROOT / "docs" / "testing" / "golden-snapshots" / "manifest.json"

# Least covered first.
PRIORITY = {"open": 0, "unit": 1, "partial": 2, "manual": 2, "integration": 3, "asserted": 4}


def collect():
    recipes = json.loads(fixture_coverage_table.RECIPES.read_text())["flows"]
    goldens: dict[str, list[str]] = {}
    for case in json.loads(MANIFEST.read_text())["cases"]:
        goldens.setdefault(case["flow"], []).append(case["caseID"])
    rows = []
    for flow in recipes:
        fid = flow["id"]
        status, _by = fixture_coverage_table.COVERAGE[fid]
        if goldens.get(fid):
            checkpoint = "baseline"
        elif fid in golden_cases.SHARED_CHECKPOINTS:
            checkpoint = "shared"
        elif fid in golden_cases.NOT_APPLICABLE_CHECKPOINTS:
            checkpoint = "not applicable"
        else:
            checkpoint = "missing"
        rows.append({
            "flow": fid,
            "mode": flow.get("mode", ""),
            "status": status,
            "checkpoint": checkpoint,
            "goldens": sorted(goldens.get(fid, [])),
        })
    rows.sort(key=lambda row: (PRIORITY.get(row["status"], 9), row["flow"]))
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--status", help="Only these statuses (comma-separated)")
    args = parser.parse_args()
    wanted = set(args.status.split(",")) if args.status else None

    rows = collect()
    shown = [row for row in rows if not wanted or row["status"] in wanted]

    problems = golden_cases.validate_checkpoints()
    catalog_committed = {case["flow"] for case in golden_cases.CASES}
    promoted = {row["flow"] for row in rows if row["goldens"]}
    unpromoted = sorted(catalog_committed - promoted)

    print(f"{'flow':34} {'mode':12} {'status':11} {'visual':13} {'goldens'}")
    for row in shown:
        print(f"{row['flow']:34} {row['mode']:12} {row['status']:11} {row['checkpoint']:13} "
              f"{len(row['goldens'])}")

    counts = Counter(row["status"] for row in rows)
    print("\nstatus:", ", ".join(f"{key}: {counts[key]}" for key in sorted(counts)))
    visuals = Counter(row["checkpoint"] for row in rows)
    print(f"visual checkpoints: {sum(visuals.values())} flows — " +
          ", ".join(f"{key}: {visuals[key]}" for key in sorted(visuals)))
    print(f"golden baselines: {sum(len(row['goldens']) for row in rows)} across "
          f"{sum(1 for row in rows if row['goldens'])} flows")
    if unpromoted:
        print(f"\ncatalog flows without a promoted baseline ({len(unpromoted)}): "
              + ", ".join(unpromoted))

    if problems:
        print("\nFAIL: unaccounted visual checkpoints:")
        for problem in problems:
            print("  -", problem)

    weakest = [row["flow"] for row in rows if row["status"] in ("open", "unit")]
    print(f"\nstill unit-only or open ({len(weakest)}):")
    for flow in weakest:
        print("  -", flow)
    return 1 if problems else 0


if __name__ == "__main__":
    raise SystemExit(main())
