#!/usr/bin/env python3
"""Local-only AX check: drive the held fixture app through AXDriver.

Needs an unlocked Mac with a display and Accessibility permission for the
terminal (or the built driver). CI never runs this: headless runners have no
window to drive, and the script exits 2 (blocked) there instead of failing.

Usage:
    python3 scripts/ui-tour/fixture_ax_check.py [--scenario main-smoke] [--timeout 30]

Exit codes: 0 pass, 1 fail, 2 blocked (no display / no permission / no window).
Results go to artifacts/ui-tour/ax-check-<scenario>.json.
"""
import argparse
import json
import pathlib
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parents[2]
FIXTURE_APP = (
    ROOT / "Verdi" / "build" / "Build" / "Products" / "Debug"
    / "VerdiFixture.app" / "Contents" / "MacOS" / "VerdiFixture"
)
DERIVED_APP = (
    ROOT / "Verdi" / ".derivedData" / "Build" / "Products" / "Debug"
    / "VerdiFixture.app" / "Contents" / "MacOS" / "VerdiFixture"
)
BUNDLE_ID = "com.verdi.fixture"


def find_app():
    for candidate in (FIXTURE_APP, DERIVED_APP):
        if candidate.exists():
            return candidate
    return None


def build_driver(out):
    r = subprocess.run(
        ["swiftc", "-o", str(out), str(ROOT / "scripts" / "ui-tour" / "AXDriver.swift")],
        capture_output=True, text=True, timeout=300,
    )
    return r.returncode == 0, (r.stderr or "")[-2000:]


class Driver:
    """One AXDriver process spoken to over JSON lines."""

    def __init__(self, path):
        self.proc = subprocess.Popen(
            [str(path), "--bundle", BUNDLE_ID, "--no-activate"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True, bufsize=1,
        )
        self.next_id = 1

    def call(self, op, timeout=20, **fields):
        rid = self.next_id
        self.next_id += 1
        request = {"op": op, "id": rid, **fields}
        assert self.proc.stdin and self.proc.stdout
        self.proc.stdin.write(json.dumps(request) + "\n")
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
            if reply.get("id") == rid:
                return reply
        return {"ok": False, "error": "no reply"}

    def close(self):
        try:
            self.proc.terminate()
        except OSError:
            pass


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--scenario", default="main-smoke")
    parser.add_argument("--timeout", type=int, default=30)
    args = parser.parse_args()

    out_dir = ROOT / "artifacts" / "ui-tour"
    out_dir.mkdir(parents=True, exist_ok=True)
    result = {"scenario": args.scenario, "checks": {}, "status": "fail"}

    def record(name, ok, detail=""):
        result["checks"][name] = {"ok": ok, "detail": detail}
        print(("PASS" if ok else "FAIL") + f": {name} {detail}")

    app = find_app()
    if app is None:
        record("fixture-app-present", False, "build the fixture scheme first")
        return finish(result, out_dir, args, code=1)

    driver_bin = pathlib.Path("/tmp/fixture-axdriver")
    built, build_err = build_driver(driver_bin)
    record("driver-builds", built, build_err if not built else "")
    if not built:
        return finish(result, out_dir, args, code=1)

    fixture_root = ROOT / "artifacts" / "fixtures" / args.scenario
    if not (fixture_root / "github").exists():
        subprocess.run(
            [sys.executable, str(ROOT / "scripts" / "generate_fixtures.py"),
             "--output-dir", str(fixture_root), "--scenario", args.scenario],
            check=False,
        )
    (fixture_root / "screenshots").mkdir(parents=True, exist_ok=True)

    evidence = out_dir / f"operations-ax-{args.scenario}.jsonl"
    launch = subprocess.Popen(
        [str(app), "--ui-fixture", args.scenario, "--ui-fixture-hold",
         "--ui-fixture-root", str(ROOT / "artifacts" / "fixtures"),
         "--ui-evidence", str(evidence)],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    try:
        driver = Driver(driver_bin)
        session = driver.call("session", timeout=args.timeout)
        if "AXWindows status" in (session.get("error") or "") or not session.get("ok"):
            # No window: locked screen, no display, or missing permission.
            record("driver-attaches", False, (session.get("error") or "")[:300])
            result["status"] = "blocked"
            result["reason"] = "no app window (locked screen, headless session or missing Accessibility permission)"
            driver.close()
            return finish(result, out_dir, args, code=2)
        record("driver-attaches", True, f"pid={session.get('value')}")

        geo = driver.call("window-geometry", timeout=args.timeout)
        record("main-window-visible", bool(geo.get("ok")), (geo.get("error") or "")[:200])
        if not geo.get("ok"):
            result["status"] = "blocked"
            result["reason"] = "window geometry unavailable"
            driver.close()
            return finish(result, out_dir, args, code=2)

        tree = driver.call("tree", timeout=args.timeout)
        elements = tree.get("matches") or []
        record("ax-tree-nonempty", len(elements) > 50, f"elements={len(elements)}")
        texts = [e for e in elements if e.get("role") == "AXStaticText" and e.get("label")]
        record("static-text-present", len(texts) > 0, f"texts={len(texts)}")
        pr_rows = [e for e in elements if "PR #" in (e.get("label") or "")]
        record("pr-rows-exposed", len(pr_rows) > 0, f"rows={len(pr_rows)}")
        driver.close()
    finally:
        launch.terminate()

    failed = [n for n, c in result["checks"].items() if not c["ok"]]
    result["status"] = "pass" if not failed else "fail"
    return finish(result, out_dir, args, code=0 if not failed else 1)


def finish(result, out_dir, args, code):
    path = out_dir / f"ax-check-{args.scenario}.json"
    path.write_text(json.dumps(result, indent=2) + "\n")
    print(f"wrote {path}")
    return code


if __name__ == "__main__":
    sys.exit(main())
