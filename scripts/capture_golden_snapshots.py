#!/usr/bin/env python3
"""Capture golden baseline PNGs and metadata from the fixture app.

Drives the held fixture app through the accessibility driver using each case's recipe from
`golden_cases.py`, captures the app window, and writes a PNG plus environment metadata next to
it. Promotion into `docs/testing/golden-snapshots/` stays a separate, reviewed step.

Needs an unlocked Mac with a display and Accessibility permission for the driver. This never runs
headless: it exits 2 (blocked) when no window can be driven, instead of failing.

Usage:
    python3 scripts/capture_golden_snapshots.py [--out artifacts/golden] [--only case_id ...]
"""

import argparse
import json
import pathlib
import plistlib
import subprocess
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import golden_cases  # noqa: E402
from compare_golden_snapshots import read_png  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[1]
BUNDLE_ID = "com.verdi.fixture"
FIXED_DATE = "2024-01-10T00:00:00Z"


def find_fixture_app():
    # Prefer the newest Xcode DerivedData build (the UI scheme builds there), then the local paths.
    default = pathlib.Path.home() / "Library" / "Developer" / "Xcode" / "DerivedData"
    candidates = sorted(
        default.glob("Verdi-*/Build/Products/Debug/VerdiFixture.app"),
        key=lambda path: path.stat().st_mtime, reverse=True,
    )
    candidates += [
        ROOT / "Verdi" / "build" / "Build" / "Products" / "Debug" / "VerdiFixture.app",
        ROOT / "Verdi" / ".derivedData" / "Build" / "Products" / "Debug" / "VerdiFixture.app",
    ]
    for candidate in candidates:
        if candidate.exists():
            return candidate
    return None


def fixture_executable(app):
    with (app / "Contents" / "Info.plist").open("rb") as handle:
        executable = plistlib.load(handle).get("CFBundleExecutable")
    return app / "Contents" / "MacOS" / executable


def build_driver(out):
    result = subprocess.run(
        ["swiftc", "-o", str(out), str(ROOT / "scripts" / "ui-tour" / "AXDriver.swift")],
        capture_output=True, text=True, timeout=300,
    )
    return result.returncode == 0, (result.stderr or "")[-2000:]


def generate_fixture(scenario, root):
    if (root / scenario / "github").exists():
        return
    subprocess.run(
        [sys.executable, str(ROOT / "scripts" / "generate_fixtures.py"),
         "--output-dir", str(root / scenario), "--scenario", scenario],
        check=True,
    )


def environment():
    def run(args):
        try:
            return subprocess.run(args, capture_output=True, text=True, timeout=60).stdout.strip()
        except (OSError, subprocess.SubprocessError):
            return ""

    xcode_lines = run(["xcodebuild", "-version"]).splitlines()
    # The UI tests launch the app with `-AppleLocale en_GB`, but fixture times still render in the
    # Mac's own time zone, so record the zone that was really in effect, e.g. "Europe/Sofia".
    zone = run(["readlink", "/etc/localtime"]).partition("zoneinfo/")[2]
    return {
        "osBuild": run(["sw_vers", "-buildVersion"]) or "unknown",
        "xcodeVersion": xcode_lines[0] if xcode_lines else "unknown",
        "locale": "en_GB",
        "timezone": zone or "unknown",
        "fixtureRevision": run(["git", "-C", str(ROOT), "rev-parse", "HEAD"]) or "unknown",
    }


class Driver:
    """One AXDriver process spoken to over JSON lines."""

    def __init__(self, path):
        self.proc = subprocess.Popen(
            [str(path), "--bundle", BUNDLE_ID, "--no-activate"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1,
        )
        self.next_id = 1

    def call(self, op, timeout=30, **fields):
        request_id = self.next_id
        self.next_id += 1
        assert self.proc.stdin and self.proc.stdout
        self.proc.stdin.write(json.dumps({"op": op, "id": request_id, **fields}) + "\n")
        self.proc.stdin.flush()
        deadline = time.time() + timeout
        while time.time() < deadline:
            if self.proc.poll() is not None:
                _, stderr = self.proc.communicate()
                return {"ok": False, "error": f"driver exited: {(stderr or '')[-500:]}"}
            line = self.proc.stdout.readline()
            if not line:
                _, stderr = self.proc.communicate()
                return {"ok": False, "error": f"driver EOF: {(stderr or '')[-500:]}"}
            try:
                reply = json.loads(line)
            except json.JSONDecodeError:
                continue
            if reply.get("id") == request_id:
                return reply
        return {"ok": False, "error": "no reply"}

    def close(self):
        try:
            self.proc.terminate()
        except OSError:
            pass


def launch_arguments(case, fixture_root, evidence):
    scenario = case.get("scenario", golden_cases.DEFAULT_SCENARIO)
    return [
        "--ui-fixture", scenario, "--ui-fixture-hold",
        "--ui-fixture-root", str(fixture_root), "--ui-evidence", str(evidence),
        "--ui-fixed-date", FIXED_DATE,
        "--ui-window-size", f"{case['width']}x{case['height']}",
        "--ui-appearance", case["appearance"],
    ]


def run_steps(driver, case):
    for step in case["steps"]:
        payload = {key: value for key, value in step.items() if key != "op"}
        reply = driver.call(step["op"], **payload)
        if not reply.get("ok"):
            return f"{step['op']} {step.get('match', '')}: {reply.get('error')}"
    return None


def attach(driver_bin, process, timeout=25):
    """Attach to the launched app. The driver looks it up by bundle id, which lags the launch."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        driver = Driver(driver_bin)
        session = driver.call("session", timeout=10)
        if session.get("ok"):
            return driver, session
        driver.close()
        if process.poll() is not None:
            return None, "the fixture app exited before it could be driven"
        if "app not running" not in (session.get("error") or ""):
            return None, session.get("error", "driver could not attach")
        time.sleep(0.5)
    return None, "the fixture app did not register in time"


def capture(case, app, driver_bin, fixture_root, out_dir):
    """Run one case end to end. Returns (ok, detail)."""
    evidence = out_dir / f"{case['caseID']}.jsonl"
    png = out_dir / f"{case['caseID']}.png"
    process = subprocess.Popen(
        [str(fixture_executable(app))] + launch_arguments(case, fixture_root, evidence),
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    driver = None
    try:
        driver, session = attach(driver_bin, process)
        if driver is None:
            blocked = "AXWindows status" in (session or "")
            return ("blocked" if blocked else False), session
        problem = run_steps(driver, case)
        if problem:
            return False, problem
        reply = driver.call("screenshot", window=case["window"], path=str(png), timeout=20)
        if not reply.get("ok"):
            return False, reply.get("error", "screenshot failed")
    finally:
        if driver is not None:
            driver.close()
        process.terminate()
        try:
            process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            process.kill()

    if not png.is_file() or png.stat().st_size == 0:
        return False, "no PNG was written"
    width, height, _ = read_png(png)
    scale = round(width / case["width"]) if case["width"] else 0
    if scale < 1:
        return False, f"captured width {width} is smaller than the requested {case['width']}"
    metadata = {
        "caseID": case["caseID"],
        "flow": case["flow"],
        "test": case["test"],
        "width": case["width"],
        "height": case["height"],
        "scale": scale,
        "appearance": case["appearance"],
        **environment(),
    }
    (out_dir / f"{case['caseID']}.json").write_text(json.dumps(metadata, indent=2, sort_keys=True) + "\n")
    return True, f"{width}x{height} scale={scale}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", default=str(ROOT / "artifacts" / "golden"))
    parser.add_argument("--only", nargs="*", help="Capture only these case IDs")
    parser.add_argument("--app", help="Explicit VerdiFixture.app path")
    args = parser.parse_args()

    problems = golden_cases.validate_cases()
    if problems:
        for problem in problems:
            print(f"FAIL: {problem}", file=sys.stderr)
        return 1

    cases = [c for c in golden_cases.CASES if not args.only or c["caseID"] in args.only]
    if not cases:
        print("no cases selected", file=sys.stderr)
        return 1

    app = pathlib.Path(args.app) if args.app else find_fixture_app()
    if app is None:
        print("FAIL: build the fixture scheme first, or pass --app", file=sys.stderr)
        return 1

    driver_bin = pathlib.Path("/tmp/fixture-axdriver")
    built, build_error = build_driver(driver_bin)
    if not built:
        print(f"FAIL: driver did not build: {build_error}", file=sys.stderr)
        return 1

    out_dir = pathlib.Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    fixture_root = ROOT / "artifacts" / "fixtures"

    failures = 0
    for case in cases:
        generate_fixture(case.get("scenario", golden_cases.DEFAULT_SCENARIO), fixture_root)
        ok, detail = capture(case, app, driver_bin, fixture_root, out_dir)
        if ok == "blocked":
            print(f"BLOCKED: {case['caseID']}: {detail}")
            return 2
        if ok:
            print(f"PASS: {case['caseID']} {detail}")
        else:
            failures += 1
            print(f"FAIL: {case['caseID']}: {detail}")

    print(f"{len(cases) - failures}/{len(cases)} captured into {out_dir}")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
