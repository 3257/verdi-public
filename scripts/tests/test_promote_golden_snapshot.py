import importlib.util
import json
import pathlib
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / "promote_golden_snapshot.py"
SPEC = importlib.util.spec_from_file_location("promote_golden_snapshot", SCRIPT)
promoter = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(promoter)


METADATA = {
    "caseID": "settings-dark",
    "flow": "settings-and-about",
    "test": "testSettingsSnapshot",
    "width": 1000,
    "height": 800,
    "scale": 2,
    "appearance": "dark",
    "locale": "en_US",
    "timezone": "UTC",
    "osBuild": "25F80",
    "xcodeVersion": "17F42",
    "fixtureRevision": "fixture-abc123",
}


class GoldenPromotionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temp.name)
        self.image = self.root / "current.png"
        self.image.write_bytes(b"reviewed PNG fixture")
        self.metadata = self.root / "metadata.json"
        self.metadata.write_text(json.dumps(METADATA))
        self.manifest = self.root / "goldens" / "manifest.json"
        self.manifest.parent.mkdir()
        self.manifest.write_text(json.dumps({"version": 1, "cases": []}))
        self.baseline_dir = self.root / "goldens"

    def tearDown(self):
        self.temp.cleanup()

    def promote(self, **kwargs):
        options = dict(
            manifest_path=self.manifest,
            case_id="settings-dark",
            image_path=self.image,
            metadata_path=self.metadata,
            baseline_dir=self.baseline_dir,
        )
        options.update(kwargs)
        return promoter.promote(**options)

    def test_promotion_copies_bytes_and_records_hash(self):
        record = self.promote()
        self.assertEqual((self.baseline_dir / "settings-dark.png").read_bytes(), self.image.read_bytes())
        manifest = json.loads(self.manifest.read_text())
        self.assertEqual(manifest["cases"], [record])
        self.assertEqual(len(record["sha256"]), 64)

    def test_existing_case_requires_explicit_replace(self):
        self.promote()
        with self.assertRaisesRegex(ValueError, "pass --replace"):
            self.promote()

    def test_case_id_must_match_metadata(self):
        with self.assertRaisesRegex(ValueError, "does not match"):
            self.promote(case_id="other-case")

    def test_missing_environment_metadata_is_rejected(self):
        self.metadata.write_text(json.dumps({"caseID": "settings-dark"}))
        with self.assertRaisesRegex(ValueError, "capture metadata is missing"):
            self.promote()

    def test_empty_image_is_rejected(self):
        self.image.write_bytes(b"")
        with self.assertRaisesRegex(ValueError, "missing or empty"):
            self.promote()


if __name__ == "__main__":
    unittest.main()
