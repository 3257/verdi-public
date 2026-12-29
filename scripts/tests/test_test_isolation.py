import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location(
    "architecture", Path(__file__).resolve().parents[1] / "check_architecture.py")
architecture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(architecture)


class TestIsolationChecks(unittest.TestCase):
    project = '''targets:
  VerdiTests:
    dependencies:
      - target: VerdiCore
    TEST_HOST: ""
    BUNDLE_LOADER: ""
  VerdiIntegrationTests:
    dependencies:
      - target: VerdiCore
    TEST_HOST: ""
    BUNDLE_LOADER: ""
'''

    def test_framework_tests_need_no_app_detection(self):
        self.assertEqual(architecture.inspect_test_isolation("ContentView()", self.project), [])

    def test_runtime_test_detection_is_rejected(self):
        self.assertTrue(architecture.inspect_test_isolation("isRunningTests", self.project))
        self.assertTrue(architecture.inspect_test_isolation("XCTestConfigurationFilePath", self.project))

    def test_production_host_is_rejected(self):
        self.assertTrue(architecture.inspect_test_isolation(
            "", self.project.replace('TEST_HOST: ""', 'TEST_HOST: Verdi.app')))

    def test_app_dependency_is_rejected(self):
        self.assertTrue(architecture.inspect_test_isolation(
            "", self.project.replace("target: VerdiCore", "target: Verdi")))

    def test_ui_smoke_requires_the_fixture_app(self):
        ui = '''  VerdiUITests:
    dependencies:
      - target: VerdiFixtureApp
    TEST_TARGET_NAME: VerdiFixtureApp
'''
        self.assertEqual(architecture.inspect_test_isolation("", self.project + ui), [])
        self.assertTrue(architecture.inspect_test_isolation(
            "", self.project + ui.replace("VerdiFixtureApp", "Verdi")))

    def test_views_cannot_bypass_the_credential_store(self):
        self.assertEqual(architecture.inspect_view_credentials("CredentialStoreProvider.shared"), [])
        self.assertTrue(architecture.inspect_view_credentials("@State var source = CredentialStore().githubTokenSource()"))
