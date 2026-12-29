#!/usr/bin/env python3
"""Promote golden baselines captured by the `testGolden*` UI test groups.

Exports the screenshot attachments from an XCUITest result bundle, matches them to the golden
case catalog by name, and writes a PNG plus environment metadata for each. With `--promote` it
also copies reviewed images into `docs/testing/golden-snapshots/` and updates the manifest.

XCUITest captures the full window through the automation session, so the sidebar and title bar are
included and no Screen Recording permission is needed.

Prefer the `scripts/golden_ui.sh` wrapper, which rebuilds incrementally before each run (skip with `--no-build`):

    scripts/golden_ui.sh build
    scripts/golden_ui.sh run --group browsing --out artifacts/golden/run
    scripts/golden_ui.sh verify --group browsing

Or run a group directly:

    xcodebuild ... -only-testing:.../testGoldenBrowsing -resultBundlePath /tmp/golden.xcresult test
    python3 scripts/promote_ui_golden.py --xcresult /tmp/golden.xcresult --out artifacts/golden
    python3 scripts/promote_ui_golden.py --xcresult /tmp/golden.xcresult --out artifacts/golden --promote
"""

import argparse
import json
import pathlib
import shutil
import subprocess
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import golden_cases  # noqa: E402
import promote_golden_snapshot  # noqa: E402
from capture_golden_snapshots import environment  # noqa: E402
from compare_golden_snapshots import read_png  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[1]
MANIFEST = ROOT / "docs" / "testing" / "golden-snapshots" / "manifest.json"
BASELINE_DIR = ROOT / "docs" / "testing" / "golden-snapshots"


def export_attachments(xcresult, out):
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        ["xcrun", "xcresulttool", "export", "attachments", "--path", str(xcresult), "--output-path", str(out)],
        check=True, capture_output=True,
    )
    return out


def attachment_index(manifest):
    """Map each screenshot name to its exported file, walking whatever shape xcresulttool emits."""
    index = {}

    def walk(node):
        if isinstance(node, dict):
            name = node.get("suggestedHumanReadableName")
            file = node.get("exportedFileName")
            if name and file:
                index[name] = file
            for value in node.values():
                walk(value)
        elif isinstance(node, list):
            for value in node:
                walk(value)

    walk(manifest)
    return index


def find_attachment(index, case_id):
    prefix = f"{case_id}_"
    for name, file in index.items():
        if name.startswith(prefix) and file.lower().endswith(".png"):
            return file
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--xcresult", required=True)
    parser.add_argument("--out", default=str(ROOT / "artifacts" / "golden"))
    parser.add_argument("--only", nargs="*", help="Process only these case IDs")
    parser.add_argument("--promote", action="store_true", help="Copy images and update the manifest")
    parser.add_argument("--replace", action="store_true", help="Replace existing manifest cases")
    args = parser.parse_args()

    xcresult = pathlib.Path(args.xcresult)
    if not xcresult.exists():
        print(f"FAIL: no result bundle at {xcresult}", file=sys.stderr)
        return 1

    out = pathlib.Path(args.out)
    attachments = export_attachments(xcresult, out / "attachments")
    index = attachment_index(json.loads((attachments / "manifest.json").read_text()))
    if not index:
        print("FAIL: the result bundle has no screenshot attachments", file=sys.stderr)
        return 1

    env = environment()
    cases = [c for c in golden_cases.CASES if not args.only or c["caseID"] in args.only]
    captured, missing, failed = [], [], 0
    for case in cases:
        file = find_attachment(index, case["caseID"])
        if file is None:
            missing.append(case["caseID"])
            continue
        source = attachments / file
        png = out / f"{case['caseID']}.png"
        shutil.copyfile(source, png)
        width, height, _ = read_png(png)
        scale = round(width / case["width"]) if case["width"] else 0
        if scale < 1:
            print(f"FAIL: {case['caseID']}: captured width {width} is smaller than {case['width']}")
            failed += 1
            continue
        metadata = {
            "caseID": case["caseID"], "flow": case["flow"], "test": case["test"],
            "width": case["width"], "height": case["height"], "scale": scale,
            "appearance": case["appearance"], **env,
        }
        (out / f"{case['caseID']}.json").write_text(json.dumps(metadata, indent=2, sort_keys=True) + "\n")
        print(f"CAPTURED: {case['caseID']} {width}x{height} scale={scale}")
        captured.append(case["caseID"])
        if args.promote:
            try:
                promote_golden_snapshot.promote(
                    MANIFEST, case["caseID"], png, out / f"{case['caseID']}.json", BASELINE_DIR, replace=args.replace,
                )
                print(f"PROMOTED: {case['caseID']}")
            except (OSError, ValueError, json.JSONDecodeError) as error:
                print(f"FAIL: promote {case['caseID']}: {error}", file=sys.stderr)
                failed += 1

    if missing:
        print(f"NOT CAPTURED in this run ({len(missing)}): {', '.join(missing)}")
    print(f"{len(captured)} captured, {len(missing)} missing, {failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
