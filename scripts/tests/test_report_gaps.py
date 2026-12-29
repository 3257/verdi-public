import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import fixture_coverage_table  # noqa: E402
import golden_cases  # noqa: E402
import report_gaps  # noqa: E402


class ReportGapsTests(unittest.TestCase):
    def test_one_row_per_flow(self):
        rows = report_gaps.collect()
        self.assertEqual(len(rows), len(fixture_coverage_table.COVERAGE))

    def test_rows_are_sorted_least_covered_first(self):
        rows = report_gaps.collect()
        priorities = [report_gaps.PRIORITY[row["status"]] for row in rows]
        self.assertEqual(priorities, sorted(priorities))

    def test_every_flow_reports_its_status(self):
        for row in report_gaps.collect():
            self.assertIn(row["status"], report_gaps.PRIORITY)
            self.assertTrue(row["mode"])

    def test_every_flow_reports_an_accounted_checkpoint(self):
        rows = report_gaps.collect()
        self.assertEqual(len(rows), 49)
        self.assertEqual({row["checkpoint"] for row in rows},
                         {"baseline", "shared", "not applicable"})
        for row in rows:
            if row["checkpoint"] == "baseline":
                self.assertTrue(row["goldens"], row["flow"])
            else:
                self.assertFalse(row["goldens"], row["flow"])

    def test_checkpoint_accounting_is_clean(self):
        self.assertEqual(golden_cases.validate_checkpoints(), [])


if __name__ == "__main__":
    unittest.main()
