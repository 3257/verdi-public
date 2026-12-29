#!/usr/bin/env python3
"""Validate fixture evidence log against expected operations."""
import argparse
import json
import pathlib
import sys

def load_evidence(path):
    ops = []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line:
                ops.append(json.loads(line))
    return ops

def validate(ops):
    """Reject expected-operation markers; assertions and required ops validate behavior."""
    if not ops:
        print("FAIL: evidence file is empty")
        return False
    markers = [op for op in ops if op.get("op") == "assertion.expectEvidence"]
    if markers:
        print(f"FAIL: expected-operation markers are not behavioral assertions ({len(markers)} found)")
        return False
    print("PASS: no expected-operation markers; scenario assertions and required ops are checked separately")
    return True

REQUIRED_OPS = {
    "main-smoke": ["scenario.start", "notification.fixture.reused", "screenshot", "scenario.assertions"],
    "provider-smoke": ["scenario.start", "provider.start", "provider.toolCall",
                            "provider.usage", "review.output", "readiness.check",
                       "delta.compute", "provider.smoke.done", "scenario.assertions"],
    "saved-query-lifecycle": ["scenario.start", "screenshot", "query.store.loaded",
                              "query.store.added", "query.store.persisted",
                              "query.store.reverted", "query.store.deleted",
                              "query.lifecycle.done", "scenario.assertions"],
    "involvement-and-drafts": ["scenario.start", "screenshot", "involvement.assert",
                               "involvement.team.assert", "gh.listPRs",
                               "involvement.fixture.assert", "watcher.decide.assert",
                               "involvement.done", "scenario.assertions"],
    "finding-editing": ["scenario.start", "screenshot", "finding.parsed",
                        "finding.feedback.assert", "finding.reopen.assert",
                        "gh.postInlineComment", "finding.post.captured",
                        "finding.editing.done", "scenario.assertions"],
    "notes-lifecycle": ["scenario.start", "screenshot", "notes.store.loaded",
                        "notes.applicable.assert", "notes.toggle.assert",
                        "notes.tombstone.assert", "notes.lifecycle.done",
                        "scenario.assertions"],
    "review-presets": ["scenario.start", "screenshot", "preset.store.loaded",
                       "preset.update.assert", "preset.delete.assert",
                       "preset.lifecycle.done", "scenario.assertions"],
    "investigation-smoke": ["scenario.start", "screenshot", "investigation.run",
                            "investigation.saved", "delta.parsed",
                            "review.reading.assert", "overlap.assert",
                            "pr.reviews.assert", "investigation.smoke.done",
                            "scenario.assertions"],
}

for required_operations in REQUIRED_OPS.values():
    required_operations.append("scenario.complete")

def validate_scenario(ops):
    """Scenario-level checks: no assertion failures, required ops present."""
    op_types = {op.get("op", "") for op in ops}
    passed, failed = 0, 0

    fails = [op for op in ops if op.get("op") in ("assertion.fail", "scenario.failed")]
    if fails:
        failed += len(fails)
        for f in fails:
            print(f"  FAIL: {f}")
    else:
        passed += 1
        print("  PASS: no assertion failures")

    summary = next((op for op in ops if op.get("op") == "scenario.assertions"), None)
    assertion_passes = sum(op.get("op") == "assertion.pass" for op in ops)
    assertion_failures = sum(op.get("op") == "assertion.fail" for op in ops)
    if assertion_passes == 0:
        failed += 1
        print("  FAIL: scenario has no executed assertions; evidence markers alone do not establish coverage")
    if summary is not None:
        n_fail = int(summary.get("failed", "0"))
        n_pass = int(summary.get("passed", "0"))
        if n_fail > 0:
            failed += 1
            print(f"  FAIL: scenario reported {n_fail} failed assertions")
        else:
            passed += 1
            print(f"  PASS: scenario assertions passed={n_pass} failed=0")
        if n_pass != assertion_passes or n_fail != assertion_failures:
            failed += 1
            print(
                "  FAIL: assertion summary does not match emitted assertion events "
                f"(summary {n_pass}/{n_fail}, events {assertion_passes}/{assertion_failures})"
            )
    else:
        # Older evidence without a summary block still validates via required ops
        print("  INFO: no scenario.assertions block; checking required ops only")

    scenario_names = {op.get("scenario", "") for op in ops if op.get("scenario")}
    scenario = next(iter(scenario_names), "")
    if len(scenario_names) != 1 or not scenario:
        failed += 1
        print(f"  FAIL: evidence must identify exactly one scenario (found: {sorted(scenario_names)})")
    elif scenario not in REQUIRED_OPS:
        failed += 1
        print(f"  FAIL: unknown scenario: {scenario}")

    completion = next((op for op in ops if op.get("op") == "scenario.complete"), None)
    if completion is None or completion.get("status") != "passed":
        failed += 1
        print("  FAIL: scenario did not complete successfully")
    else:
        passed += 1
        print("  PASS: scenario completed successfully")

    for required in REQUIRED_OPS.get(scenario, []):
        if required in op_types:
            passed += 1
            print(f"  PASS: required op present: {required}")
        else:
            failed += 1
            print(f"  FAIL: missing required op: {required}")

    print(f"\nScenario result: {passed} passed, {failed} failed")
    return failed == 0

def validate_screenshots(ops, screenshot_root):
    """Ensure screenshot events point to saved PNGs inside this scenario's artifact."""
    root = pathlib.Path(screenshot_root).resolve()
    screenshots = [op for op in ops if op.get("op") == "screenshot"]
    if not screenshots:
        print("FAIL: evidence contains no saved screenshot events")
        return False
    ok = True
    for screenshot in screenshots:
        relative = screenshot.get("path", "")
        if not relative:
            print(f"FAIL: screenshot event has no path: {screenshot.get('name', '<unnamed>')}")
            ok = False
            continue
        path = (root / relative).resolve()
        if not path.is_relative_to(root):
            print(f"FAIL: screenshot path escapes the scenario artifact: {relative}")
            ok = False
        elif not path.is_file() or path.stat().st_size == 0:
            print(f"FAIL: screenshot file is missing or empty: {relative}")
            ok = False
        elif path.read_bytes()[:8] != b"\x89PNG\r\n\x1a\n":
            print(f"FAIL: screenshot file is not a PNG: {relative}")
            ok = False
        else:
            print(f"PASS: saved screenshot {relative}")
    return ok

def load_manifest(path):
    with open(path) as f:
        return json.load(f)

def validate_manifest(ops, manifest):
    """Every op the manifest requires must appear in the evidence."""
    op_types = {op.get("op", "") for op in ops}
    passed, failed = 0, 0
    scenario = manifest.get("scenario", "")
    for required in manifest.get("required_ops", []):
        if required in op_types:
            passed += 1
            print(f"  PASS: manifest op present: {required}")
        else:
            failed += 1
            print(f"  FAIL: manifest op missing: {required} (scenario {scenario})")
    print(f"\nManifest result: {passed} passed, {failed} failed")
    return failed == 0

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--evidence", required=True)
    parser.add_argument("--manifest", help="Manifest JSON with required operations for the scenario")
    parser.add_argument("--screenshot-root", help="Scenario fixture directory containing screenshots/")
    parser.add_argument("--scenario-checks", action="store_true",
                        help="Run scenario-level checks (assertion failures, required ops)")
    args = parser.parse_args()

    ops = load_evidence(args.evidence)
    ok_expected = validate(ops)
    ok_scenario = validate_scenario(ops) if args.scenario_checks else True
    ok_screenshots = validate_screenshots(ops, args.screenshot_root) if args.screenshot_root else True
    ok_manifest = validate_manifest(ops, load_manifest(args.manifest)) if args.manifest else True
    sys.exit(0 if (ok_expected and ok_scenario and ok_screenshots and ok_manifest) else 1)

if __name__ == "__main__":
    main()
