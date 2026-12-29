import pathlib
import re
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import golden_cases  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[2]


class GoldenCaseCatalogTests(unittest.TestCase):
    def test_catalog_is_well_formed(self):
        self.assertEqual(golden_cases.validate_cases(), [])

    def test_known_flows_covers_every_documented_flow(self):
        self.assertEqual(len(golden_cases.known_flows()), 49)

    def test_duplicate_case_id_is_rejected(self):
        cases = [
            {"caseID": "dup", "flow": "appearance", "test": "t", "window": "main",
             "width": 1280, "height": 900, "appearance": "light", "steps": [{"op": "click", "match": {"identifier": "x"}}]},
            {"caseID": "dup", "flow": "appearance", "test": "t", "window": "main",
             "width": 1280, "height": 900, "appearance": "light", "steps": [{"op": "click", "match": {"identifier": "x"}}]},
        ]
        problems = golden_cases.validate_cases(cases, flows={"appearance"})
        self.assertTrue(any("duplicate" in problem for problem in problems))

    def test_unknown_flow_and_bad_appearance_are_rejected(self):
        cases = [
            {"caseID": "a", "flow": "not-a-flow", "test": "t", "window": "main",
             "width": 1280, "height": 900, "appearance": "sepia", "steps": [{"op": "click", "match": {"identifier": "x"}}]},
        ]
        problems = golden_cases.validate_cases(cases, flows={"appearance"})
        self.assertTrue(any("unknown flow" in problem for problem in problems))
        self.assertTrue(any("appearance" in problem for problem in problems))

    def test_steps_require_a_match_and_a_known_op(self):
        cases = [
            {"caseID": "a", "flow": "appearance", "test": "t", "window": "main",
             "width": 1280, "height": 900, "appearance": "light", "steps": [{"op": "click"}, {"op": "fly"}]},
        ]
        problems = golden_cases.validate_cases(cases, flows={"appearance"})
        self.assertTrue(any("needs a match" in problem for problem in problems))
        self.assertTrue(any("unknown op" in problem for problem in problems))

    def test_every_case_targets_a_known_window_and_positive_size(self):
        problems = golden_cases.validate_cases()
        self.assertFalse(any("window" in problem for problem in problems))
        self.assertFalse(any("width" in problem for problem in problems))

    GOLDEN_GROUPS = ("testGoldenBrowsing", "testGoldenReview", "testGoldenActions",
                     "testGoldenAppearance", "testGoldenNarrow", "testGoldenOnboarding")

    def test_ui_golden_captures_match_the_catalog(self):
        source = (ROOT / "Verdi" / "VerdiUITests" / "VerdiUITests.swift").read_text()
        captured = set()
        for group in self.GOLDEN_GROUPS:
            self.assertIn(f"func {group}()", source, f"missing golden group {group}")
            body = source.split(f"func {group}()", 1)[1].split("\n    func ", 1)[0]
            captured |= set(re.findall(r'capture\("([a-z0-9-]+)"\)', body))
        catalog = {case["caseID"] for case in golden_cases.CASES}
        unknown = sorted(captured - catalog)
        self.assertEqual(unknown, [], f"UI captures with no catalog metadata: {unknown}")


class VisualCheckpointAccountingTests(unittest.TestCase):
    def test_every_flow_has_exactly_one_checkpoint(self):
        self.assertEqual(golden_cases.validate_checkpoints(), [])

    def test_checkpoint_kinds_cover_all_flows(self):
        committed = {case["flow"] for case in golden_cases.CASES}
        flows = golden_cases.known_flows()
        accounted = committed | set(golden_cases.SHARED_CHECKPOINTS) | set(
            golden_cases.NOT_APPLICABLE_CHECKPOINTS)
        self.assertEqual(accounted, flows)

    def test_shared_checkpoints_are_disjoint_from_committed_and_na(self):
        committed = {case["flow"] for case in golden_cases.CASES}
        self.assertFalse(committed & set(golden_cases.SHARED_CHECKPOINTS))
        self.assertFalse(committed & set(golden_cases.NOT_APPLICABLE_CHECKPOINTS))
        self.assertFalse(set(golden_cases.SHARED_CHECKPOINTS) & set(
            golden_cases.NOT_APPLICABLE_CHECKPOINTS))

    def test_shared_refs_point_at_catalog_cases_and_reasons_are_given(self):
        case_ids = {case["caseID"] for case in golden_cases.CASES}
        for flow, (ref, why) in golden_cases.SHARED_CHECKPOINTS.items():
            self.assertIn(ref, case_ids)
            self.assertTrue(why.strip(), flow)
        for flow, reason in golden_cases.NOT_APPLICABLE_CHECKPOINTS.items():
            self.assertTrue(reason.strip(), flow)

    def test_checkpoint_classification_rejects_unaccounted_flow(self):
        # A flow with no committed case, shared ref or n/a reason must fail the gate.
        problems = golden_cases.validate_checkpoints(cases=[], flows={"appearance"}, manifest_cases=[])
        self.assertTrue(any(problem.startswith("appearance: no visual checkpoint")
                            for problem in problems), problems)

    def test_catalog_case_without_promoted_baseline_is_unaccounted(self):
        catalog = [{"caseID": "appearance-nord-light", "flow": "appearance"}]
        problems = golden_cases.validate_checkpoints(cases=catalog, flows={"appearance"}, manifest_cases=[])
        self.assertTrue(any(problem.startswith("appearance: no visual checkpoint")
                            for problem in problems), problems)
        promoted = golden_cases.validate_checkpoints(
            cases=catalog, flows={"appearance"},
            manifest_cases=[{"caseID": "appearance-nord-light", "flow": "appearance"}])
        self.assertFalse([problem for problem in promoted if problem.startswith("appearance:")], promoted)


class CheckpointIndexTests(unittest.TestCase):
    def test_collector_rows_account_every_flow(self):
        import collect_golden_checkpoints

        rows = collect_golden_checkpoints.rows()
        self.assertEqual(len(rows), 49)
        self.assertEqual({row[0] for row in rows}, golden_cases.known_flows())
        self.assertEqual({row[2] for row in rows}, {"baseline", "shared", "not applicable"})

    def test_rendered_index_is_deterministic(self):
        import collect_golden_checkpoints

        self.assertEqual(collect_golden_checkpoints.render(),
                         collect_golden_checkpoints.render())


if __name__ == "__main__":
    unittest.main()
