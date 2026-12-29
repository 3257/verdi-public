#!/usr/bin/env python3
"""Validate Settings through Accessibility using an owned, disposable fixture session."""
import importlib.util
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("verdi_ax_tour", ROOT / "scripts/ui-tour/run.py")
tour = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tour)


def main():
    background = True
    app = ROOT / "Verdi/.derivedData/Build/Products/Debug/VerdiFixture.app"
    if tour.application_bundle_id(app) != "com.verdi.fixture":
        raise RuntimeError("requires the isolated fixture app")
    lock = tour.session_lock()
    conflicts = []
    for hit in tour.conflict():
        pid = hit.split()[0]
        command = subprocess.run(["ps", "-p", pid, "-o", "args="], capture_output=True, text=True).stdout
        if "Verdi" in command or "xctest" in hit.lower():
            conflicts.append(pid)
    if tour.screen_is_locked() or conflicts:
        raise RuntimeError("desktop locked or conflicting build/test is running")
    if subprocess.run(["pgrep", "-x", "VerdiFixture"], capture_output=True).returncode == 0:
        raise RuntimeError("fixture already running; refusing to attach")
    output = Path(tempfile.mkdtemp(prefix="verdi-settings-ax-"))
    fixture = output / "fixture"
    subprocess.run([sys.executable, str(ROOT / "scripts/generate_fixtures.py"),
                    "--output-dir", str(fixture / "ui-smoke"), "--scenario", "ui-smoke"],
                   check=True, stdout=subprocess.DEVNULL)
    args = ["--ui-fixture", "ui-smoke", "--ui-fixture-root", str(fixture),
            "--ui-fixture-hold", "--ui-fixed-date", "2024-01-10T00:00:00Z"]
    report = {"status": "running", "steps": [], "artifacts": [], "fixture_root": str(fixture), "background": background}
    driver = None
    owned_pid = None

    def save():
        (output / "results.json").write_text(json.dumps(report, indent=2))
        tour.write_gallery(report, output)

    def call(op, **kwargs):
        if background and op in ("enter-text", "type"):
            raise RuntimeError("text editing is excluded from background Settings validation")
        reply = driver.call(op, window="settings", **kwargs)
        if background and driver.call("is-active")["value"] != "false":
            raise RuntimeError("fixture became active; stopping background run")
        if op in ("click", "select"):
            # AXPress returns before SwiftUI applies the resulting view transaction.
            time.sleep(0.2)
        return reply

    def check(name, action):
        action()
        report["steps"].append({"name": name, "status": "passed"})
        save()
        print("PASS", name, flush=True)

    def click(identifier):
        call("click", match={"identifier": identifier})

    def present(identifier):
        call("wait-for", match={"identifier": identifier}, timeout=5)

    def value(identifier, expected, role=None):
        match = {"identifier": identifier}
        if role:
            match["role"] = role
        call("assert-value", match=match, text=expected)

    def radio(label):
        call("click", match={"role": "AXRadioButton", "label": label})

    def absent(identifier):
        call("wait-until-absent", match={"identifier": identifier}, timeout=5)

    def stop_owned():
        nonlocal driver, owned_pid
        if driver:
            driver.close()
            driver = None
        if owned_pid:
            try:
                os.kill(owned_pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                try:
                    os.kill(owned_pid, 0)
                except ProcessLookupError:
                    owned_pid = None
                    return
                time.sleep(0.1)
            raise RuntimeError("owned fixture did not terminate")

    def shot(name):
        path = output / (name + ".png")
        for attempt in range(3):
            try:
                if not background:
                    try:
                        call("perform-action", match={"role": "AXWindow", "identifier": "com_apple_SwiftUI_Settings_window"}, text="AXRaise")
                    except RuntimeError:
                        pass
                call("screenshot", path=str(path))
                break
            except RuntimeError:
                if attempt == 2:
                    raise
                time.sleep(0.3)
        report["artifacts"].append(str(path))
        save()

    try:
        driver = tour.Driver(app, background=background, launch_arguments=args)
        session = driver.call("session")["matches"][0]
        if session["owned"] != "true":
            raise RuntimeError("refusing an unowned fixture session")
        owned_pid = int(session["pid"])
        if background and driver.call("is-active")["value"] != "false":
            raise RuntimeError("fixture activated at startup; stopping background run")
        driver.call("open-settings")
        check("Settings opens", lambda: present("settings-pane-title"))
        for pane in ("general", "repositories", "review", "watch", "notes", "health", "insights", "debug", "about"):
            def navigate(pane=pane):
                call("select", match={"identifier": "settings-pane-" + pane})
                title = "Notes & Findings" if pane == "notes" else pane.title()
                call("assert-value", match={"identifier": "settings-pane-title"}, text=title)
            check("Navigate: " + pane, navigate)
            shot("settings-" + pane)
        call("select", match={"identifier": "settings-pane-review"})
        for page in ("provider", "review", "revalidation", "advanced"):
            check("Review page: " + page, lambda page=page: click("review-settings-page-" + page))
            shot("review-" + page)
        click("review-settings-page-revalidation")
        (output / "revalidation-tree.json").write_text(json.dumps(call("tree"), indent=2))
        def slider():
            radio("CLI default")
            absent("verification-effort-picker")
            radio("Custom")
            present("verification-effort-picker")
            call("perform-action", match={"identifier": "verification-effort-picker", "role": "AXSlider"}, text="AXIncrement")
            value("verification-effort-picker-value", "High")
        check("Background effort source changes and slider increment", slider)
        shot("revalidation-edited")
        call("select", match={"identifier": "settings-pane-repositories"})
        def repository():
            click("repository-edit-60000000-0000-0000-0000-000000000001")
            click("repository-settings-page-revalidation")
            radio("Custom")
            present("repository-verification-effort")
            click("repository-verification-automatic-inherit")
            click("repository-verification-automatic")
            click("repository-editor-save")
            absent("repository-editor-save")
            click("repository-edit-60000000-0000-0000-0000-000000000001")
            click("repository-settings-page-revalidation")
            present("repository-verification-effort")
            value("repository-verification-automatic", "1")
            radio("Use global")
            click("repository-editor-cancel")
            absent("repository-editor-cancel")
            click("repository-edit-60000000-0000-0000-0000-000000000001")
            click("repository-settings-page-revalidation")
            present("repository-verification-effort")
        check("Background repository Save/reopen and Cancel", repository)
        shot("repository-overrides")
        report["skipped"] = ["Settings search and repository text edits require foreground binding input", "Native model/provider popup selection and relaunch persistence have not passed in background mode"]
        report["status"] = "partial"
    except Exception as error:
        report["status"] = "failed"
        report["steps"].append({"name": "walkthrough", "status": "failed", "error": str(error)})
        if driver:
            try:
                (output / "failure-tree.json").write_text(json.dumps(call("tree"), indent=2))
                shot("failure")
            except Exception:
                pass
        print(str(error), file=sys.stderr)
    finally:
        save()
        stop_owned()
        print("Evidence:", output, flush=True)
    return 2 if report["status"] == "partial" else (0 if report["status"] == "passed" else 1)


if __name__ == "__main__":
    sys.exit(main())
