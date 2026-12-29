import importlib.util
import os
import pathlib
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = pathlib.Path(__file__).resolve().parents[1] / 'ui-tour' / 'run.py'
SPEC = importlib.util.spec_from_file_location('ui_tour_run', SCRIPT)
ui_tour = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ui_tour)


class UITourProfileTests(unittest.TestCase):
    def test_gallery_embeds_run_screenshots_and_escapes_manifest_text(self):
        with tempfile.TemporaryDirectory() as root:
            output = pathlib.Path(root)
            screenshot = output / 'review-state.png'
            screenshot.write_bytes(b'fixture image')
            ui_tour.write_gallery({
                'status': 'passed',
                'steps': [{'name': '<script>bad</script>', 'status': 'passed', 'observed': {'value': '<unsafe>'}}],
                'skipped': ['optional check'],
                'artifacts': [str(screenshot)],
            }, output)

            gallery = (output / 'index.html').read_text()

        self.assertIn('review-state.png', gallery)
        self.assertIn('1 passed', gallery)
        self.assertIn('&lt;script&gt;bad&lt;/script&gt;', gallery)
        self.assertNotIn('<script>bad</script>', gallery)

    def test_review_fate_allows_following_conversation_metadata(self):
        prefix = 'Open reviewed pull request #1 in fixture/repo'
        self.assertTrue(ui_tour.reviewed_row_has_fate(prefix + ', Merged', 'Merged'))
        self.assertTrue(ui_tour.reviewed_row_has_fate(prefix + ', Merged, 9 conversation comments', 'Merged'))
        self.assertFalse(ui_tour.reviewed_row_has_fate(prefix + ', Open, 9 conversation comments', 'Merged'))

    def test_process_identity_comes_from_selected_app(self):
        with tempfile.TemporaryDirectory() as root:
            app = pathlib.Path(root) / 'Fixture.app'
            contents = app / 'Contents'
            contents.mkdir(parents=True)
            for executable in ['Verdi', 'VerdiFixture']:
                (contents / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleExecutable': executable}))
                self.assertEqual(ui_tour.application_process_name(app), executable)
            (contents / 'Info.plist').write_bytes(plistlib.dumps({}))
            with self.assertRaisesRegex(ValueError, 'CFBundleExecutable'):
                ui_tour.application_process_name(app)

    def test_bundle_identity_comes_from_selected_app(self):
        with tempfile.TemporaryDirectory() as root:
            app = pathlib.Path(root) / 'Verdi.app'
            contents = app / 'Contents'
            contents.mkdir(parents=True)
            for identity in ['com.verdi.app', 'com.example.other']:
                (contents / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': identity}))
                self.assertEqual(ui_tour.application_bundle_id(app), identity)
            (contents / 'Info.plist').write_bytes(plistlib.dumps({}))
            with self.assertRaisesRegex(ValueError, 'CFBundleIdentifier'):
                ui_tour.application_bundle_id(app)

    @patch.object(ui_tour.subprocess, 'run')
    def test_process_profile_reports_cpu_memory_state_and_threads(self, run):
        run.side_effect = [
            subprocess.CompletedProcess([], 0, '82.5 512000 S\n', ''),
            subprocess.CompletedProcess([], 0, 'PID TTY TIME CMD\n1 ?? 0:00 Verdi\n1 ?? 0:00 Verdi\n1 ?? 0:00 Verdi\n', ''),
        ]

        profile = ui_tour.process_profile(1)

        self.assertEqual(profile['cpu_percent'], 82.5)
        self.assertEqual(profile['resident_mb'], 500.0)
        self.assertEqual(profile['state'], 'S')
        self.assertEqual(profile['threads'], 3)

    @patch.object(ui_tour.subprocess, 'run', side_effect=OSError('process table unavailable'))
    def test_process_profile_reports_unavailable_process(self, _run):
        self.assertIsNone(ui_tour.process_profile(1))

    def test_fixture_run_fails_only_unexpected_data_skips(self):
        steps = [
            {'name': 'Dock badge', 'status': 'skipped', 'reason': 'no Verdi item in the Dock'},
            {'name': 'finding movement keys', 'status': 'skipped',
             'reason': 'arrow, j and k need real keystrokes, which need the front; run with --foreground'},
            {'name': 'saved query coverage', 'status': 'skipped', 'reason': 'no saved query exists in this app data'},
            {'name': 'open review', 'status': 'passed'},
        ]
        self.assertEqual(ui_tour.unexpected_fixture_skips(steps), ['saved query coverage'])

    def _driver_with_output(self, chunks):
        driver = ui_tour.Driver.__new__(ui_tour.Driver)
        read_end, write_end = os.pipe()
        for chunk in chunks:
            os.write(write_end, chunk)
        os.close(write_end)
        driver.proc = type('Proc', (), {'stdout': open(read_end, 'rb', buffering=0),
                                        'stdin': None, 'poll': lambda self: 0,
                                        'stderr': type('Err', (), {'read': lambda self: ''})()})()
        driver._pending = ''
        driver._decoder = ui_tour.codecs.getincrementaldecoder('utf-8')()
        driver.sequence = 1
        return driver

    def test_driver_reads_a_second_reply_already_in_the_buffer(self):
        driver = self._driver_with_output([b'{"ok": true, "id": 1}\n{"ok": true, "id": 2, "value": "late"}\n'])
        deadline = ui_tour.time.monotonic() + 1
        self.assertEqual(driver._read_line(deadline), '{"ok": true, "id": 1}')
        self.assertEqual(driver._read_line(deadline), '{"ok": true, "id": 2, "value": "late"}')

    def test_truncated_selector_reply_cannot_prove_absence(self):
        driver = self._driver_with_output([b'{"ok": true, "id": 1, "truncated": true}\n'])
        driver.sequence = 0
        driver.proc.stdin = type('In', (), {'write': lambda self, _: None, 'flush': lambda self: None})()
        with self.assertRaisesRegex(RuntimeError, 'cannot prove'):
            driver.call('wait-until-absent', match={'identifier': 'row'}, timeout=1)


if __name__ == '__main__':
    unittest.main()
