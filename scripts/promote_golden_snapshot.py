#!/usr/bin/env python3
"""Promote one reviewed screenshot and its capture metadata into the golden manifest."""

import argparse
import hashlib
import json
import pathlib
import sys


REQUIRED_METADATA = {
    "caseID", "flow", "test", "width", "height", "scale", "appearance",
    "locale", "timezone", "osBuild", "xcodeVersion", "fixtureRevision",
}


def promote(manifest_path, case_id, image_path, metadata_path, baseline_dir, replace=False):
    manifest_path = pathlib.Path(manifest_path)
    image_path = pathlib.Path(image_path)
    metadata_path = pathlib.Path(metadata_path)
    baseline_dir = pathlib.Path(baseline_dir)

    metadata = json.loads(metadata_path.read_text())
    missing = sorted(REQUIRED_METADATA - metadata.keys())
    if missing:
        raise ValueError(f"capture metadata is missing: {', '.join(missing)}")
    if metadata["caseID"] != case_id:
        raise ValueError("case ID does not match capture metadata")
    if not image_path.is_file() or image_path.stat().st_size == 0:
        raise ValueError("screenshot is missing or empty")
    if any(not isinstance(metadata[key], int) or metadata[key] <= 0 for key in ("width", "height", "scale")):
        raise ValueError("width, height, and scale must be positive integers")

    manifest = json.loads(manifest_path.read_text()) if manifest_path.exists() else {"version": 1, "cases": []}
    cases = manifest.get("cases")
    if not isinstance(cases, list):
        raise ValueError("manifest cases must be a list")
    existing = next((case for case in cases if case.get("caseID") == case_id), None)
    if existing and not replace:
        raise ValueError(f"case already exists: {case_id}; pass --replace after review")

    safe_name = "".join(char if char.isalnum() or char in "-_." else "-" for char in case_id)
    if safe_name in ("", ".", ".."):
        raise ValueError("case ID cannot produce a safe filename")
    baseline_dir.mkdir(parents=True, exist_ok=True)
    target = baseline_dir / f"{safe_name}.png"
    if target.exists() and not replace and not (existing and existing.get("baseline") == target.name):
        raise ValueError(f"baseline file already exists: {target}")

    image_bytes = image_path.read_bytes()
    digest = hashlib.sha256(image_bytes).hexdigest()
    temporary = target.with_suffix(".png.tmp")
    temporary.write_bytes(image_bytes)
    temporary.replace(target)
    record = {**metadata, "baseline": target.name, "sha256": digest}
    if existing:
        cases[cases.index(existing)] = record
    else:
        cases.append(record)
    manifest_path.parent.mkdir(parents=True, exist_ok=True)
    temporary_manifest = manifest_path.with_suffix(manifest_path.suffix + ".tmp")
    temporary_manifest.write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
    temporary_manifest.replace(manifest_path)
    return record


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--case-id", required=True)
    parser.add_argument("--image", required=True)
    parser.add_argument("--metadata", required=True)
    parser.add_argument("--baseline-dir", required=True)
    parser.add_argument("--replace", action="store_true", help="Replace an existing reviewed case")
    args = parser.parse_args()
    try:
        record = promote(args.manifest, args.case_id, args.image, args.metadata, args.baseline_dir, args.replace)
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1
    print(json.dumps(record, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
