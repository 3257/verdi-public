#!/usr/bin/env python3
"""Exercise the encrypted Notes archive sheet and native save panel with disposable fixture data.

This uses the AX driver rather than XCUITest because macOS does not expose the SwiftUI Settings
sheet through XCTest's application query on the supported runner. It never attaches to the
production app, reads user stores, accesses Keychain, or writes outside a temporary fixture root.

Usage:
    python3 scripts/ui-tour/notes_archive.py --scenario all
    python3 scripts/ui-tour/notes_archive.py --scenario valid
"""
import argparse
import importlib.util
import json
import os
import pathlib
import signal
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parents[2]
DRIVER_PATH = ROOT / "scripts" / "ui-tour" / "run.py"
DEFAULT_APP = ROOT / "Verdi" / ".derivedData" / "Build" / "Products" / "Debug" / "VerdiFixture.app"
FIRST_RECORD = "documents/demo-repo/pr-3.md"
WRONG_PASSWORD_MESSAGE = "The export password is incorrect or the archive is damaged. No local records were imported."


def load_driver_module():
    spec = importlib.util.spec_from_file_location("verdi_ui_tour_driver", DRIVER_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError("could not load the existing AX driver")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def find(matches, **expected):
    return [item for item in matches if all(item.get(key) == value for key, value in expected.items())]


def launch_fixture(driver_type, app: pathlib.Path, scenario: str):
    if subprocess.run(["pgrep", "-x", "VerdiFixture"], capture_output=True, text=True).returncode == 0:
        raise RuntimeError("VerdiFixture is already running; close the fixture app and retry")

    with tempfile.TemporaryDirectory(prefix="verdi-notes-archive-") as temporary:
        fixture_root = pathlib.Path(temporary)
        subprocess.run([
            sys.executable, str(ROOT / "scripts" / "generate_fixtures.py"),
            "--output-dir", str(fixture_root / "ui-smoke"), "--scenario", "ui-smoke",
        ], check=True, stdout=subprocess.DEVNULL)

        arguments = [
            "--ui-fixture", "ui-smoke", "--ui-fixture-root", str(fixture_root),
            "--ui-fixture-hold", "--ui-fixed-date", "2024-01-10T00:00:00Z",
            "--ui-fixture-encrypted-archive",
            "-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO",
        ]
        if scenario == "wrong-password":
            arguments.append("--ui-fixture-wrong-archive-password")

        driver = driver_type(app, background=False, launch_arguments=arguments)
        archive_directory = fixture_root / "ui-smoke" / "encrypted-notes-archive"
        pid = None
        owned = False
        checks = []
        try:
            session = driver.call("session")["matches"][0]
            pid = int(session["pid"])
            owned = session["owned"] == "true"
            if not owned:
                raise RuntimeError("AX driver attached to an existing app instead of launching the fixture")

            driver.call("open-settings")
            driver.call("wait-for", match={"identifier": "settings-pane-general"}, window="settings", timeout=10)
            driver.call("select", match={"identifier": "settings-pane-notes"}, window="settings")
            driver.call("wait-for", match={"identifier": "read-encrypted-archive-files"}, window="settings", timeout=10)
            driver.call("click", match={"identifier": "read-encrypted-archive-files"}, window="settings")
            driver.call("wait-for", match={"role": "AXHeading", "label": "Read archive files"}, window="app", timeout=10)
            checks.append("archive sheet opened")

            tree = driver.call("tree", window="app")["matches"]
            if scenario == "wrong-password":
                if not find(tree, role="AXStaticText", value=WRONG_PASSWORD_MESSAGE):
                    raise AssertionError("archive sheet did not show the wrong-password message")
                if find(tree, role="AXStaticText", value=FIRST_RECORD):
                    raise AssertionError("wrong-password archive exposed a record")
                if not find(tree, role="AXStaticText", value="No archive files"):
                    raise AssertionError("wrong-password archive did not show the empty state")
                checks.extend(["wrong password reported", "archive records stayed hidden"])
            else:
                for path in (FIRST_RECORD, "documents/demo-repo/pr-4.md"):
                    driver.call("wait-for", match={"role": "AXStaticText", "value": path}, window="app", timeout=10)
                checks.append("authenticated archive records listed")
                archive_before = {item.name: item.read_bytes() for item in archive_directory.iterdir()}
                driver.call("select", match={"value": FIRST_RECORD}, window="app")
                driver.call("click", match={"role": "AXButton", "label": "Save readable copy…"}, window="app")
                driver.call("wait-for", match={"role": "AXSheet", "identifier": "save-panel"}, window="app", timeout=10)
                panel = driver.call("tree", window="app")["matches"]
                if not find(panel, role="AXTextField", identifier="saveAsNameTextField", value="pr-3"):
                    raise AssertionError("native save panel did not use the selected record's filename")
                if not find(panel, role="AXStaticText", identifier="_messageTextField"):
                    raise AssertionError("native save panel did not show its outside-Git warning")
                checks.append("native save panel opened for the selected record")
                driver.call("click", match={"role": "AXButton", "identifier": "CancelButton"}, window="app")
                driver.call("wait-until-absent", match={"role": "AXSheet", "identifier": "save-panel"}, window="app", timeout=5)
                archive_after = {item.name: item.read_bytes() for item in archive_directory.iterdir()}
                if archive_after != archive_before:
                    raise AssertionError("cancelling the save panel changed the encrypted archive")
                checks.append("save panel cancellation leaves the archive unchanged")

            driver.call("click", match={"role": "AXButton", "label": "Done"}, window="app")
            return {"scenario": scenario, "status": "passed", "checks": checks}
        finally:
            driver.close()
            # AXDriver's polite terminate can be deferred while the fixture hold flag is set. Only
            # signal the exact process this invocation launched; never kill an attached app.
            if owned and pid:
                try:
                    os.kill(pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                deadline = time.monotonic() + 3
                while time.monotonic() < deadline:
                    try:
                        os.kill(pid, 0)
                    except ProcessLookupError:
                        break
                    time.sleep(0.05)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=pathlib.Path, default=DEFAULT_APP)
    parser.add_argument("--scenario", choices=("valid", "wrong-password", "all"), default="all")
    args = parser.parse_args()

    if not args.app.exists():
        parser.error(f"fixture app missing: {args.app}")
    module = load_driver_module()
    if module.application_bundle_id(args.app) != "com.verdi.fixture":
        parser.error("this check requires VerdiFixture.app; it never launches or attaches to production Verdi")

    scenarios = ("valid", "wrong-password") if args.scenario == "all" else (args.scenario,)
    try:
        results = [launch_fixture(module.Driver, args.app, scenario) for scenario in scenarios]
    except Exception as error:
        print(json.dumps({"status": "failed", "error": str(error)}, indent=2))
        return 1
    print(json.dumps({"status": "passed", "results": results}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
