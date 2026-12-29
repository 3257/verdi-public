import importlib.util
import json
import pathlib
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import patch


ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "ui-tour" / "export-gallery.py"
SPEC = importlib.util.spec_from_file_location("export_ui_gallery", SCRIPT)
gallery = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(gallery)


class ExportUIGalleryTests(unittest.TestCase):
    def test_exports_named_screenshots_and_run_metadata(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            result = root / "run.xcresult"
            result.mkdir()
            output = root / "gallery"

            def fake_run(command, **_kwargs):
                if command[1:3] == ["xcresulttool", "export"]:
                    target = pathlib.Path(command[command.index("--output-path") + 1])
                    target.mkdir(parents=True, exist_ok=True)
                    (target / "screen.png").write_bytes(b"png")
                    (target / "manifest.json").write_text(json.dumps([
                        {"testIdentifier": "Suite/testSettings", "attachments": [{
                            "exportedFileName": "screen.png",
                            "suggestedHumanReadableName": "settings-review.png",
                            "timestamp": 1_700_000_000,
                            "deviceName": "My Mac",
                            "configurationName": "Debug",
                        }]}
                    ]))
                    return SimpleNamespace(stdout="", returncode=0)
                if command[1:4] == ["xcresulttool", "get", "test-results"]:
                    return SimpleNamespace(stdout=json.dumps({
                        "title": "UI tests", "result": "Passed", "totalTestCount": 1,
                        "passedTests": 1, "failedTests": 0, "skippedTests": 0,
                    }), returncode=0)
                if command[:2] == ["git", "diff"]:
                    return SimpleNamespace(stdout=b"diff --git a/file b/file\n", returncode=0)
                if command[:2] == ["git", "status"]:
                    return SimpleNamespace(stdout=" M file\n", returncode=0)
                return SimpleNamespace(stdout="deadbeef\n", returncode=0)

            with patch.object(gallery.subprocess, "run", side_effect=fake_run):
                self.assertEqual(gallery.export(result, output), 1)

            page = (output / "index.html").read_text()
            metadata = json.loads((output / "gallery-manifest.json").read_text())
            self.assertIn("settings-review.png", page)
            self.assertIn("attachments/screen.png", page)
            self.assertEqual(metadata["source_revision"], "deadbeef")
            self.assertTrue(metadata["source_worktree_dirty"])
            self.assertEqual(len(metadata["source_diff_sha256"]), 64)
            self.assertEqual(metadata["test_summary"]["passedTests"], 1)
            self.assertEqual(metadata["tests"][0]["screenshots"][0]["device"], "My Mac")


if __name__ == "__main__":
    unittest.main()
