#!/usr/bin/env python3
"""One-command static gate for the validation suite.

Runs the fast, non-Xcode checks that must pass before a commit:

  * check_architecture.py
  * feature_flows.py --check
  * scripts/tests (unittest discover)
  * golden_cases.py catalog validation (cases and visual checkpoint accounting)
  * the coverage table in docs/testing/FIXTURE_COVERAGE.md matches its generator
  * the checkpoint index in docs/testing/golden-snapshots/CHECKPOINTS.md is in sync
  * the final report in docs/testing/VALIDATION_REPORT.md matches the coverage data and results
  * each golden baseline's SHA-256 matches the manifest
  * the build-time baseline in docs/testing/build-times.json is well formed
  * git diff --check and git diff --cached --check (unstaged and staged changes)

Usage:
    python3 scripts/verify_all.py
"""

import hashlib
import json
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
GOLDEN_DIR = ROOT / "docs" / "testing" / "golden-snapshots"
COVERAGE_DOC = ROOT / "docs" / "testing" / "FIXTURE_COVERAGE.md"


def run(label, command):
    result = subprocess.run(command, cwd=ROOT, capture_output=True, text=True)
    passed = result.returncode == 0
    print(f"[{'ok' if passed else 'FAIL'}] {label}")
    if not passed:
        output = (result.stdout + result.stderr).strip()
        if output:
            print("\n".join("      " + line for line in output.splitlines()[-20:]))
    return passed


def coverage_table_in_sync():
    generator = subprocess.run([sys.executable, "scripts/fixture_coverage_table.py"],
                               cwd=ROOT, capture_output=True, text=True)
    if generator.returncode != 0:
        return False, "fixture_coverage_table.py failed"
    rows = [line for line in generator.stdout.splitlines() if line.startswith("| ")]
    lines = COVERAGE_DOC.read_text().splitlines()
    if not rows or lines.count(rows[0]) != 1:
        return False, "expected exactly one coverage table"
    start = lines.index(rows[0])
    end = start
    while end < len(lines) and lines[end].startswith("| "):
        end += 1
    doc_rows = lines[start:end]
    if doc_rows != rows:
        return False, "coverage rows differ from generator (including duplicates, stale rows or ordering)"
    return True, ""


def manifest_shas_match():
    manifest = json.loads((GOLDEN_DIR / "manifest.json").read_text())
    bad = []
    for case in manifest.get("cases", []):
        path = GOLDEN_DIR / case["baseline"]
        if not path.exists():
            bad.append(f"{case['caseID']} (missing)")
        elif hashlib.sha256(path.read_bytes()).hexdigest() != case["sha256"]:
            bad.append(case["caseID"])
    return (not bad), (", ".join(bad) if bad else "")


def main():
    command_checks = [
        ("architecture boundaries", [sys.executable, "scripts/check_architecture.py"]),
        ("settings search copy", [sys.executable, "scripts/settings_search_catalog.py", "--check"]),
        ("feature flows", [sys.executable, "scripts/feature_flows.py", "--check"]),
        ("script tests", [sys.executable, "-B", "-m", "unittest", "discover", "-s", "scripts/tests", "-q"]),
        ("golden catalog", [sys.executable, "scripts/golden_cases.py"]),
        ("checkpoint index in sync", [sys.executable, "scripts/collect_golden_checkpoints.py", "--check"]),
        ("validation report in sync", [sys.executable, "scripts/validation_report.py", "--check"]),
        ("build-times baseline", [sys.executable, "scripts/build_times.py", "check"]),
        ("git diff --check", ["git", "diff", "--check"]),
        ("git diff --cached --check", ["git", "diff", "--cached", "--check"]),
    ]
    inline_checks = [
        ("coverage table in sync", coverage_table_in_sync),
        ("golden manifest SHA-256", manifest_shas_match),
    ]

    passed = True
    for label, command in command_checks:
        passed &= run(label, command)
    for label, check in inline_checks:
        ok, detail = check()
        passed &= ok
        print(f"[{'ok' if ok else 'FAIL'}] {label}")
        if not ok and detail:
            print(f"      {detail}")

    print("verify_all:", "passed" if passed else "FAILED")
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
