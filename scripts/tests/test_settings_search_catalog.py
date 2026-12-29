import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import settings_search_catalog


class SettingsSearchCatalogTests(unittest.TestCase):
    def test_interpolation_retains_searchable_surrounding_copy(self):
        source = r'"Files over \(settings.limit(name: "review", nested: limit(1))) KB stay on disk."'
        text, end = settings_search_catalog.string_at(source, 0)
        self.assertEqual(text, "Files over   KB stay on disk.")
        self.assertEqual(end, len(source))

    def test_escaped_quotes_are_ui_copy(self):
        source = r'"The \"acts on / ignores\" section."'
        text, end = settings_search_catalog.string_at(source, 0)
        self.assertEqual(text, 'The "acts on / ignores" section.')
        self.assertEqual(end, len(source))

    def test_copy_wrapped_with_plus_is_one_string(self):
        source = '"Read once it is merged or " +\n        "closed." + note'
        text, _ = settings_search_catalog.joined_string_at(source, 0)
        self.assertEqual(text, "Read once it is merged or closed.")

    def test_body_copy_keeps_real_section_destinations(self):
        copy = settings_search_catalog.catalog()
        self.assertTrue(any("source of truth" in text for text in copy["notes.sync"]))
        self.assertTrue(any("five most recent rejections" in text for text in copy["insights.memory"]))
        self.assertFalse(any("five most recent rejections" in text for text in copy["insights.top"]))

    def test_generated_copy_matches_settings_sources(self):
        self.assertEqual(settings_search_catalog.OUTPUT.read_text(), settings_search_catalog.render())
