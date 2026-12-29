import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location("architecture", Path(__file__).parents[1] / "check_architecture.py")
architecture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(architecture)


class ArchitectureCheckTests(unittest.TestCase):
    def test_supported_background_compatibility_boundary(self):
        self.assertEqual(architecture.inspect_sources(
            "AsyncProcessRunner.run()\nenum ExecutableFinder { waitUntilExit() }",
            "ReviewEventDelivery()", "protocol PRReviewProvider {}", "AppSheetHeader(" * 4), [])

    def test_regressions_are_reported(self):
        issues = architecture.inspect_sources(
            "waitUntilExit()", "waitUntilExit()\nTask { @MainActor in store.applyProgress",
            "struct CodexProvider {}", "CodexProvider()")
        self.assertEqual(len(issues), 6)
