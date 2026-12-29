#!/usr/bin/env python3
"""Evidence manifests: the committed expectations each scenario's evidence must meet.

Usage:
    python3 scripts/evidence_manifest.py generate   # rewrite manifests from the validator
    python3 scripts/evidence_manifest.py check      # verify manifests match the validator

Manifests live in docs/testing/evidence-manifests/<scenario>.json and are checked
by CI via `validate_fixture_evidence.py --manifest`. A manifest change is a
reviewable contract change: adding an op means the scenario must emit it.
"""
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import validate_fixture_evidence as validator

MANIFEST_DIR = ROOT / "docs" / "testing" / "evidence-manifests"


def expected_manifests():
    return {
        scenario: {"scenario": scenario, "required_ops": ops}
        for scenario, ops in validator.REQUIRED_OPS.items()
    }


def generate():
    MANIFEST_DIR.mkdir(parents=True, exist_ok=True)
    for scenario, manifest in expected_manifests().items():
        path = MANIFEST_DIR / f"{scenario}.json"
        path.write_text(json.dumps(manifest, indent=2) + "\n")
        print(f"wrote {path.relative_to(ROOT)}")
    # Drop manifests for scenarios that no longer exist
    for path in MANIFEST_DIR.glob("*.json"):
        if path.stem not in validator.REQUIRED_OPS:
            path.unlink()
            print(f"removed stale {path.relative_to(ROOT)}")


def check():
    ok = True
    for scenario, manifest in expected_manifests().items():
        path = MANIFEST_DIR / f"{scenario}.json"
        if not path.exists():
            print(f"FAIL: missing manifest for {scenario}")
            ok = False
            continue
        on_disk = json.loads(path.read_text())
        if on_disk != manifest:
            print(f"FAIL: manifest drift for {scenario} (run generate)")
            ok = False
        else:
            print(f"PASS: {scenario}")
    return ok


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in ("generate", "check"):
        print(__doc__)
        sys.exit(2)
    if sys.argv[1] == "generate":
        generate()
    else:
        sys.exit(0 if check() else 1)


if __name__ == "__main__":
    main()
