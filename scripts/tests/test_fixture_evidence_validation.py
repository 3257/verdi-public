import importlib.util
import pathlib
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / "validate_fixture_evidence.py"
SPEC = importlib.util.spec_from_file_location("validate_fixture_evidence", SCRIPT)
evidence = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(evidence)


class FixtureEvidenceValidationTests(unittest.TestCase):
    def valid_scenario(self):
        return [
            {"op": "scenario.start", "scenario": "main-smoke"},
            {"op": "assertion.pass", "message": "fixture check"},
            {"op": "notification.fixture.reused", "sameInstance": "true"},
            {"op": "screenshot"},
            {"op": "scenario.assertions", "scenario": "main-smoke", "passed": "1", "failed": "0"},
            {"op": "scenario.complete", "scenario": "main-smoke", "status": "passed"},
        ]

    def test_empty_evidence_fails(self):
        self.assertFalse(evidence.validate([]))
        self.assertFalse(evidence.validate_scenario([]))

    def test_unknown_scenario_fails_instead_of_using_main_smoke_contract(self):
        ops = self.valid_scenario()
        ops[0]["scenario"] = "not-a-real-scenario"
        ops[-1]["scenario"] = "not-a-real-scenario"
        self.assertFalse(evidence.validate_scenario(ops))

    def test_scenario_without_successful_completion_fails(self):
        ops = self.valid_scenario()
        ops.pop()
        self.assertFalse(evidence.validate_scenario(ops))

    def test_marker_only_scenario_is_not_coverage(self):
        ops = self.valid_scenario()
        ops.remove(next(op for op in ops if op["op"] == "assertion.pass"))
        next(op for op in ops if op["op"] == "scenario.assertions")["passed"] = "0"
        self.assertFalse(evidence.validate_scenario(ops))

    def test_expected_operation_marker_is_rejected(self):
        ops = self.valid_scenario()
        ops.insert(2, {"op": "assertion.expectEvidence", "expected_op": "notification.fixture.reused"})
        self.assertFalse(evidence.validate(ops))

    def test_assertion_summary_must_match_assertion_events(self):
        ops = self.valid_scenario()
        next(op for op in ops if op["op"] == "scenario.assertions")["passed"] = "2"
        self.assertFalse(evidence.validate_scenario(ops))

    def test_expected_api_error_can_be_asserted_without_blanket_failure(self):
        ops = self.valid_scenario()
        ops.insert(2, {"op": "gh.postInlineComment.fail", "status": "422", "expected": "true"})
        self.assertTrue(evidence.validate(ops))
        self.assertTrue(evidence.validate_scenario(ops))

    def test_screenshot_event_requires_a_saved_png_inside_scenario_root(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            screenshots = root / "screenshots"
            screenshots.mkdir()
            (screenshots / "capture.png").write_bytes(b"\x89PNG\r\n\x1a\nfixture")
            ops = [{"op": "screenshot", "path": "screenshots/capture.png", "name": "capture"}]
            self.assertTrue(evidence.validate_screenshots(ops, root))

    def test_missing_screenshot_or_path_escape_fails(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            missing = [{"op": "screenshot", "path": "screenshots/missing.png"}]
            escape = [{"op": "screenshot", "path": "../outside.png"}]
            self.assertFalse(evidence.validate_screenshots(missing, root))
            self.assertFalse(evidence.validate_screenshots(escape, root))


if __name__ == "__main__":
    unittest.main()
