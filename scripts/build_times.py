#!/usr/bin/env python3
"""Record build/test phase durations and compare them to a committed baseline.

Wall-clock durations drift with machine, OS, Xcode and source revision, so a
baseline is stored with the environment it was measured on. This is a planning
and regression aid, not a correctness gate: `check` only fails when a measured
phase is dramatically slower than the committed baseline.

Usage:
    # Time one phase (used by test_all.sh). Streams output and exits with the
    # wrapped command's status; appends a record to the local ledger.
    python3 scripts/build_times.py run --label unit-tests -- xcodebuild ... test

    # Promote a recorded run into the committed baseline.
    python3 scripts/build_times.py promote --run-id 20261007T120000Z

    # Show the committed baseline next to the most recent recorded run.
    python3 scripts/build_times.py report [--run-id ID]

    # Structural validation of the committed baseline (used by verify_all.py).
    python3 scripts/build_times.py check
"""

from __future__ import annotations

import argparse
import datetime
import json
import os
import pathlib
import platform
import statistics
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
DEFAULT_BASELINE = ROOT / "docs" / "testing" / "build-times.json"
DEFAULT_LEDGER = ROOT / "artifacts" / "build-times" / "ledger.jsonl"

# A phase must exceed the committed baseline by this factor before `check`
# reports it as a regression. Generous: shared CI/dev machines are noisy.
DEFAULT_TOLERANCE = 1.5

ENV_OVERRIDE_KEYS = ("osBuild", "xcodeVersion", "arch", "machine")


def ledger_path() -> pathlib.Path:
    return pathlib.Path(os.environ.get("BUILD_TIMES_LEDGER", DEFAULT_LEDGER))


def baseline_path() -> pathlib.Path:
    return pathlib.Path(os.environ.get("BUILD_TIMES_BASELINE", DEFAULT_BASELINE))


def utc_now() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def detect_environment() -> dict:
    def run(command):
        try:
            result = subprocess.run(command, capture_output=True, text=True, timeout=30)
        except (OSError, subprocess.SubprocessError):
            return ""
        return result.stdout.strip() if result.returncode == 0 else ""

    xcode = run(["xcodebuild", "-version"]).splitlines()
    return {
        "osBuild": run(["sw_vers", "-buildVersion"]) or platform.version(),
        "xcodeVersion": xcode[0] if xcode else "unknown",
        "arch": platform.machine(),
        "machine": platform.node(),
    }


def current_revision() -> str:
    try:
        result = subprocess.run(["git", "rev-parse", "HEAD"], cwd=ROOT,
                                capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.SubprocessError):
        return ""
    return result.stdout.strip() if result.returncode == 0 else ""


def append_record(record: dict) -> None:
    path = ledger_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a") as handle:
        handle.write(json.dumps(record, sort_keys=True) + "\n")


def read_ledger() -> list[dict]:
    path = ledger_path()
    if not path.exists():
        return []
    records = []
    for line in path.read_text().splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            records.append(json.loads(line))
        except json.JSONDecodeError:
            continue
    return records


def records_for_run(records: list[dict], run_id: str) -> list[dict]:
    return [record for record in records if record.get("runID") == run_id]


def latest_run_id(records: list[dict]) -> str | None:
    seen: list[str] = []
    for record in records:
        run_id = record.get("runID")
        if run_id and run_id not in seen:
            seen.append(run_id)
    return seen[-1] if seen else None


def phases_for(records: list[dict]) -> dict[str, dict]:
    """Collapse a run's records into one entry per label (median of samples)."""
    grouped: dict[str, list[float]] = {}
    statuses: dict[str, str] = {}
    for record in records:
        label = record.get("label")
        if not label:
            continue
        grouped.setdefault(label, []).append(float(record.get("seconds", 0.0)))
        statuses[label] = record.get("status", statuses.get(label, "passed"))
    return {
        label: {
            "baselineSeconds": round(statistics.median(samples), 3),
            "samples": [round(value, 3) for value in samples],
            "status": statuses.get(label, "passed"),
        }
        for label, samples in grouped.items()
    }


def load_baseline() -> dict:
    path = baseline_path()
    if not path.exists():
        return {"environment": {}, "tolerance": DEFAULT_TOLERANCE, "phases": {}}
    return json.loads(path.read_text())


def promote(run_id: str) -> dict:
    records = records_for_run(read_ledger(), run_id)
    if not records:
        raise SystemExit(f"no ledger records for run {run_id!r}")
    baseline = load_baseline()
    environment = dict(baseline.get("environment", {}))
    environment.update(detect_environment())
    phases = dict(baseline.get("phases", {}))
    for label, entry in phases_for(records).items():
        entry["sourceRevision"] = records[0].get("sourceRevision", "")
        entry["updatedAt"] = utc_now()
        phases[label] = entry
    baseline.update({
        "environment": environment,
        "tolerance": baseline.get("tolerance", DEFAULT_TOLERANCE),
        "sourceRevision": current_revision(),
        "updatedAt": utc_now(),
        "phases": phases,
    })
    path = baseline_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(baseline, indent=2, sort_keys=True) + "\n")
    return baseline


def comparison(run_id: str | None) -> list[dict]:
    baseline = load_baseline()
    phases = baseline.get("phases", {})
    records = read_ledger()
    if run_id is None:
        run_id = latest_run_id(records)
    measured = phases_for(records_for_run(records, run_id)) if run_id else {}
    rows = []
    for label in sorted(set(phases) | set(measured)):
        base = phases.get(label, {}).get("baselineSeconds")
        current = measured.get(label, {}).get("baselineSeconds")
        ratio = (current / base) if (base and current) else None
        rows.append({"label": label, "baseline": base, "current": current, "ratio": ratio})
    return rows


def check(strict: bool = False, run_id: str | None = None) -> tuple[bool, list[str]]:
    problems: list[str] = []
    path = baseline_path()
    if not path.exists():
        return False, [f"missing baseline {path}"]
    baseline = load_baseline()
    if not baseline.get("phases"):
        problems.append("baseline has no phases")
    for label, entry in baseline.get("phases", {}).items():
        if not isinstance(entry.get("baselineSeconds"), (int, float)) or entry["baselineSeconds"] <= 0:
            problems.append(f"phase {label} has no positive baselineSeconds")
        if not isinstance(entry.get("samples"), list) or not entry["samples"]:
            problems.append(f"phase {label} has no samples")
    if strict and run_id:
        tolerance = baseline.get("tolerance", DEFAULT_TOLERANCE)
        for row in comparison(run_id):
            if row["ratio"] and row["ratio"] > tolerance:
                problems.append(
                    f"phase {row['label']} {row['current']:.1f}s is "
                    f"{row['ratio']:.2f}x the {row['baseline']:.1f}s baseline")
    return (not problems), problems


def command_run(args) -> int:
    run_id = os.environ.get("BUILD_TIMES_RUN_ID") or utc_now().replace(":", "").replace("-", "")
    command = args.command
    if command and command[0] == "--":
        command = command[1:]
    if not command:
        raise SystemExit("run needs a command after --")
    environment = detect_environment()
    started = time.monotonic()
    result = subprocess.run(command, cwd=ROOT)
    seconds = time.monotonic() - started
    append_record({
        "runID": run_id,
        "label": args.label,
        "seconds": round(seconds, 3),
        "status": "passed" if result.returncode == 0 else "failed",
        "returnCode": result.returncode,
        "at": utc_now(),
        "sourceRevision": current_revision(),
        **environment,
    })
    print(f"[timing] {args.label}: {seconds:.1f}s (run {run_id})", file=sys.stderr)
    return result.returncode


def command_report(args) -> int:
    rows = comparison(args.run_id)
    if not rows:
        print("no baseline or ledger records yet")
        return 0
    print(f"{'phase':22} {'baseline':>10} {'latest':>10} {'ratio':>7}")
    for row in rows:
        base = f"{row['baseline']:.1f}s" if row["baseline"] else "-"
        current = f"{row['current']:.1f}s" if row["current"] else "-"
        ratio = f"{row['ratio']:.2f}x" if row["ratio"] else "-"
        print(f"{row['label']:22} {base:>10} {current:>10} {ratio:>7}")
    baseline = load_baseline()
    env = baseline.get("environment", {})
    print(f"\nenvironment: {env.get('xcodeVersion', '?')} on {env.get('osBuild', '?')} "
          f"({env.get('arch', '?')})")
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="cmd", required=True)

    run_parser = sub.add_parser("run", help="time a phase command")
    run_parser.add_argument("--label", required=True)
    run_parser.add_argument("command", nargs=argparse.REMAINDER)

    promote_parser = sub.add_parser("promote", help="promote a run into the baseline")
    promote_parser.add_argument("--run-id", required=True)

    report_parser = sub.add_parser("report", help="baseline vs latest run")
    report_parser.add_argument("--run-id")

    check_parser = sub.add_parser("check", help="validate the baseline (and optionally a run)")
    check_parser.add_argument("--strict", action="store_true")
    check_parser.add_argument("--run-id")

    args = parser.parse_args(argv)
    if args.cmd == "run":
        return command_run(args)
    if args.cmd == "promote":
        promote(args.run_id)
        print(f"promoted run {args.run_id} into {baseline_path()}")
        return 0
    if args.cmd == "report":
        return command_report(args)
    if args.cmd == "check":
        ok, problems = check(strict=args.strict, run_id=args.run_id)
        for problem in problems:
            print(f"FAIL: {problem}")
        print("build-times baseline:", "ok" if ok else "FAILED")
        return 0 if ok else 1
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
