import json
import os
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import build_times  # noqa: E402


class BuildTimesTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.ledger = pathlib.Path(self.tmp.name) / "ledger.jsonl"
        self.baseline = pathlib.Path(self.tmp.name) / "build-times.json"
        self._old = {key: os.environ.get(key) for key in ("BUILD_TIMES_LEDGER", "BUILD_TIMES_BASELINE")}
        os.environ["BUILD_TIMES_LEDGER"] = str(self.ledger)
        os.environ["BUILD_TIMES_BASELINE"] = str(self.baseline)
        self.addCleanup(self._restore_env)

    def _restore_env(self):
        for key, value in self._old.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value

    def _record(self, run_id, label, seconds, status="passed"):
        build_times.append_record({
            "runID": run_id, "label": label, "seconds": seconds, "status": status,
            "at": build_times.utc_now(), "sourceRevision": "abc123",
        })

    def test_run_times_and_records_without_raising(self):
        code = build_times.main(["run", "--label", "noop", "--", sys.executable, "-c", "pass"])
        self.assertEqual(code, 0)
        records = build_times.read_ledger()
        self.assertEqual(len(records), 1)
        self.assertEqual(records[0]["label"], "noop")
        self.assertGreater(records[0]["seconds"], 0)

    def test_run_propagates_failure_status(self):
        code = build_times.main(["run", "--label", "fails", "--", sys.executable, "-c", "raise SystemExit(3)"])
        self.assertEqual(code, 3)
        self.assertEqual(build_times.read_ledger()[0]["status"], "failed")

    def test_phases_use_the_median_of_samples(self):
        self._record("r1", "unit-tests", 10.0)
        self._record("r1", "unit-tests", 30.0)
        self._record("r1", "unit-tests", 20.0)
        phases = build_times.phases_for(build_times.records_for_run(build_times.read_ledger(), "r1"))
        self.assertEqual(phases["unit-tests"]["baselineSeconds"], 20.0)
        self.assertEqual(phases["unit-tests"]["samples"], [10.0, 30.0, 20.0])

    def test_promote_writes_a_readable_baseline_and_keeps_other_phases(self):
        self._record("r1", "static-gates", 4.0)
        build_times.promote("r1")
        self._record("r2", "unit-tests", 50.0)
        build_times.promote("r2")
        baseline = build_times.load_baseline()
        self.assertEqual(set(baseline["phases"]), {"static-gates", "unit-tests"})
        self.assertEqual(baseline["phases"]["static-gates"]["baselineSeconds"], 4.0)
        self.assertEqual(baseline["phases"]["unit-tests"]["baselineSeconds"], 50.0)
        self.assertEqual(baseline["tolerance"], build_times.DEFAULT_TOLERANCE)

    def test_promote_unknown_run_is_an_error(self):
        with self.assertRaises(SystemExit):
            build_times.promote("missing")

    def test_comparison_reports_ratios(self):
        self._record("r1", "unit-tests", 100.0)
        build_times.promote("r1")
        self._record("r2", "unit-tests", 150.0)
        rows = build_times.comparison("r2")
        self.assertEqual(rows[0]["label"], "unit-tests")
        self.assertAlmostEqual(rows[0]["ratio"], 1.5)

    def test_check_passes_on_a_healthy_baseline(self):
        self._record("r1", "unit-tests", 100.0)
        build_times.promote("r1")
        ok, problems = build_times.check()
        self.assertTrue(ok, problems)

    def test_strict_check_flags_a_large_regression(self):
        self._record("r1", "unit-tests", 100.0)
        build_times.promote("r1")
        self._record("r2", "unit-tests", 400.0)
        ok, problems = build_times.check(strict=True, run_id="r2")
        self.assertFalse(ok)
        self.assertTrue(any("regression" in problem or "4.00x" in problem for problem in problems))

    def test_check_flags_a_missing_baseline(self):
        self.baseline.unlink(missing_ok=True)
        ok, problems = build_times.check()
        self.assertFalse(ok)
        self.assertTrue(any("missing baseline" in problem for problem in problems))

    def test_committed_baseline_is_well_formed(self):
        # The committed baseline is exercised through the default path.
        os.environ.pop("BUILD_TIMES_BASELINE", None)
        ok, problems = build_times.check()
        self.assertTrue(ok, problems)
        baseline = build_times.load_baseline()
        self.assertTrue(baseline["environment"].get("xcodeVersion"))
        self.assertTrue(baseline["phases"])


if __name__ == "__main__":
    unittest.main()
