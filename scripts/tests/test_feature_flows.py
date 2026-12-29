"""Tests for inventory completeness, recursive parsing and honest result states."""
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "feature_flows.py"
spec = importlib.util.spec_from_file_location("feature_flows", SCRIPT)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class FeatureFlowsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def write(self, name, content):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        return path

    def recipes(self, names):
        return self.write("recipes.json", json.dumps({"schema_version": 1, "flows": [{
            "id": "example", "title": "Example", "mode": "smoke", "features": names,
            "preconditions": "App open", "steps": [{"action": "Click", "expected": "Panel opens"}],
            "evidence": "Panel identity", "cleanup": "Return home"}]}))

    def test_recursive_headings_nested_bullets_and_continuations(self):
        source = self.write("FEATURES.md", "# App\n## Browse\n- **Parent** -- first\n  continued\n  - **Child**: second\n### Settings\n- **Other** — third\n")
        tree = module.parse_catalog(source, self.root)
        features = list(module.walk_features(tree, tree["source"]))
        self.assertEqual([f["name"] for f in features], ["Parent", "Child", "Other"])
        self.assertEqual(features[0]["description"], "first continued")
        self.assertEqual(features[1]["hierarchy"], ["App", "Browse", "Parent"])
        self.assertEqual(features[2]["hierarchy"], ["App", "Browse", "Settings"])
        self.assertEqual(features[1]["line"], 5)

    def test_code_fences_do_not_invent_features(self):
        source = self.write("FEATURES.md", "# App\n```md\n- **Fake** -- sample\n```\n~~~\n- **Also fake** -- sample\n~~~\n- **Real** -- yes\n")
        tree = module.parse_catalog(source)
        self.assertEqual([f["name"] for f in module.walk_features(tree, tree["source"])], ["Real"])

    def test_directory_discovery_is_recursive_and_deduplicated(self):
        a = self.write("FEATURES.md", "# App")
        b = self.write("nested/FEATURES-more.md", "# Other")
        self.write("nested/README.md", "# Not a catalog")
        self.assertEqual(module.discover([self.root, a]), sorted([a.resolve(), b.resolve()]))

    def test_complete_mapping_is_only_a_plan(self):
        source = self.write("FEATURES.md", "# App\n- **One** -- Behavior\n")
        plan = module.compile_plan([source], self.recipes(["One"]))
        self.assertEqual(plan["summary"]["mapped"], 1)
        self.assertEqual(plan["summary"]["executed"], 0)
        self.assertEqual(plan["flows"][0]["steps"][0]["status"], "not_run")
        self.assertIsNone(plan["flows"][0]["steps"][0]["actual"])

    def test_new_feature_is_explicitly_unmapped(self):
        source = self.write("FEATURES.md", "# App\n- **One** -- Known\n- **New** -- Unplanned\n")
        plan = module.compile_plan([source], self.recipes(["One"]))
        self.assertEqual(plan["summary"]["needs_flow"], 1)
        self.assertEqual(plan["features"][1]["planning_status"], "needs_flow")

    def test_removed_recipe_feature_is_an_error(self):
        source = self.write("FEATURES.md", "# App\n- **One** -- Known\n")
        with self.assertRaisesRegex(ValueError, "missing or ambiguous"):
            module.compile_plan([source], self.recipes(["Removed"]))

    def test_duplicate_or_ambiguous_features_are_errors(self):
        for content in ("# App\n- **One** -- A\n- **One** -- B\n",
                        "# App\n## A\n- **One** -- A\n## B\n- **One** -- B\n"):
            source = self.write("FEATURES.md", content)
            with self.assertRaises(ValueError):
                module.compile_plan([source], self.recipes(["One"]))

    def test_changed_description_requires_recipe_review(self):
        source = self.write("FEATURES.md", "# App\n- **One** -- Changed behavior\n")
        recipe = self.recipes(["One"])
        data = json.loads(recipe.read_text())
        data["reviewed_sources"] = {source.resolve().as_posix(): "old-hash"}
        recipe.write_text(json.dumps(data))
        plan = module.compile_plan([source], recipe)
        self.assertEqual(plan["changed_sources"], [source.resolve().as_posix()])

    def test_stable_ids_do_not_depend_on_line_numbers(self):
        source = self.write("FEATURES.md", "# App\n- **One** -- Behavior\n")
        recipe = self.recipes(["One"])
        before = module.compile_plan([source], recipe)
        source.write_text("# App\n\n\n- **One** -- Behavior\n")
        after = module.compile_plan([source], recipe)
        self.assertEqual(before["features"][0]["id"], after["features"][0]["id"])

    def test_generation_is_deterministic_and_check_writes_nothing(self):
        source = self.write("FEATURES.md", "# App\n- **One** -- Behavior\n")
        recipe = self.recipes(["One"])
        plan = module.compile_plan([source], recipe)
        self.assertEqual(plan, module.compile_plan([source], recipe))
        output = self.root / "out"
        self.assertEqual(module.main([str(source), "--recipes", str(recipe), "--output", str(output), "--check"]), 0)
        self.assertFalse(output.exists())

    def test_actual_catalog_has_no_planning_gaps(self):
        plan = module.compile_plan([module.ROOT / "FEATURES.md"], module.ROOT / "docs/testing/flow-recipes.json")
        self.assertEqual(plan["summary"]["needs_flow"], 0)
        self.assertEqual(plan["changed_sources"], [])
        self.assertTrue(all(f["flows"] for f in plan["features"]))


if __name__ == "__main__":
    unittest.main()
