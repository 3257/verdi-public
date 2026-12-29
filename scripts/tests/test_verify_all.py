import tempfile
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify_all  # noqa: E402


class CoverageSyncTests(unittest.TestCase):
    def test_exact_table_passes_but_duplicate_or_stale_rows_fail(self):
        class Generated:
            returncode = 0
            stdout = "| Flow | Mode | Coverage | By |\n| `fixture` | smoke | partial | test |\n"

        with tempfile.TemporaryDirectory() as root:
            document = Path(root) / "coverage.md"
            with patch.object(verify_all, "COVERAGE_DOC", document), patch.object(
                verify_all.subprocess, "run", return_value=Generated()
            ):
                document.write_text("# Coverage\n\n" + Generated.stdout + "\n## Scenarios\n\n| Scenario | Evidence |\n| sample | manifest |\n")
                self.assertTrue(verify_all.coverage_table_in_sync()[0])
                for extra in (Generated.stdout, "| `fixture` | smoke | open | stale |\n"):
                    document.write_text(Generated.stdout + extra)
                    self.assertFalse(verify_all.coverage_table_in_sync()[0])
