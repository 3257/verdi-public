#!/usr/bin/env python3
"""Bounded, single-session accessibility acceptance runner for Verdi."""
import argparse, codecs, fcntl, hashlib, html, json, os, pathlib, plistlib, platform, re, select, subprocess, sys, threading, time, uuid

ROOT = pathlib.Path(__file__).resolve().parents[2]
# Phases in the order they run. `--only` takes any subset.
PHASES = ('settings', 'all-prs', 'reviewed', 'reviewed-conversation', 'reviewed-diff', 'comments', 'in-progress', 'activity', 'saved-query', 'reopen')
OPEN_DIFF = {'identifier': 'open-diff-window'}
# A diff thread row is `diff-external-thread-<id>`; its badges and toggle extend that prefix.
EXTERNAL_THREAD_PARTS = ('diff-external-thread-bot-badge-', 'diff-external-thread-posted-finding-', 'diff-external-thread-toggle-')

def is_external_thread_row(element):
    identifier = element.get('identifier') or ''
    return identifier.startswith('diff-external-thread-') and not identifier.startswith(EXTERNAL_THREAD_PARTS)

# Shown only while a finding is selected, posting or being verified (#139)
SELECTION_BAR = {'identifier': 'findings-selection-bar'}
DEFAULT_APP = str(ROOT / 'Verdi' / '.derivedData' / 'Build' / 'Products' / 'Debug' / 'Verdi.app')
# Include a unique suffix so retries started in the same second keep separate evidence.
OUT = ROOT / 'artifacts' / 'ui-tour' / f"{time.strftime('%Y%m%d-%H%M%S')}-{uuid.uuid4().hex[:8]}"
# The ui-smoke seed is deterministic, so a fixture run may skip only these steps: the ones that
# need the Dock, a status menu, paid work or an AX-exposed control, and the data the seed leaves
# out on purpose. Every other skipped step in a fixture run means expected data went missing.
FIXTURE_EXPECTED_SKIPS = frozenset({
    'Dock badge', 'menu bar Open Verdi', 'investigate by named action', 'enter batch selection mode',
    'custom preset effort and model controls', 'preset focus area models', 'repository team selection isolation',
    'two accounts coverage', 'posting sheet resize', 'activity: search coverage',
    'since-review delta with fixture data',
})
# Skips that depend on how the run drives the app (background, no pointer), not on its data.
ENVIRONMENT_SKIP_REASON = re.compile(r'real keystrokes|need the front|--foreground|--no-pointer')

def unexpected_fixture_skips(steps):
    return [step['name'] for step in steps if step.get('status') == 'skipped'
            and step['name'] not in FIXTURE_EXPECTED_SKIPS
            and not ENVIRONMENT_SKIP_REASON.search(step.get('reason') or '')]

def application_bundle_id(app):
    """Resolve the selected build, including developer bundle-identity overrides."""
    with (pathlib.Path(app) / 'Contents' / 'Info.plist').open('rb') as handle:
        bundle_id = plistlib.load(handle).get('CFBundleIdentifier')
    if not isinstance(bundle_id, str) or not bundle_id:
        raise ValueError('selected app has no CFBundleIdentifier')
    return bundle_id

def application_process_name(app):
    with (pathlib.Path(app) / 'Contents' / 'Info.plist').open('rb') as handle:
        executable = plistlib.load(handle).get('CFBundleExecutable')
    if not isinstance(executable, str) or not executable:
        raise ValueError('selected app has no CFBundleExecutable')
    return executable

def reviewed_row_has_fate(label, fate):
    return re.search(r', ' + re.escape(fate) + r'(?:,|$)', label) is not None

def write_gallery(report, output_dir):
    """Write a local screenshot gallery and step report for bots and human review."""
    output_dir = pathlib.Path(output_dir)
    images = []
    for artifact in report.get('artifacts', []):
        path = pathlib.Path(artifact)
        if path.suffix.lower() == '.png' and path.is_file():
            images.append(path)
    screenshots = ''.join(
        '<figure><a href="{src}"><img loading="lazy" src="{src}" alt="{alt}"></a>'
        '<figcaption>{caption}</figcaption></figure>'.format(
            src=html.escape(path.name, quote=True),
            alt=html.escape(path.stem.replace('-', ' '), quote=True),
            caption=html.escape(path.stem.replace('-', ' ')),
        ) for path in images
    ) or '<p>No screenshots were captured.</p>'
    rows = []
    for step in report.get('steps', []):
        name = html.escape(str(step.get('name', 'Unnamed step')))
        status = html.escape(str(step.get('status', 'not_run')))
        observed = html.escape(json.dumps(step.get('observed', {}), ensure_ascii=False, sort_keys=True))
        detail = html.escape(str(step.get('error') or step.get('reason') or ''))
        rows.append(f'<tr><td>{name}</td><td class="{status}">{status}</td><td><code>{observed}</code>{detail}</td></tr>')
    skipped = ''.join(f'<li>{html.escape(str(item))}</li>' for item in report.get('skipped', []))
    document = '''<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Verdi UI tour</title>
<style>
body{{font:15px -apple-system,BlinkMacSystemFont,sans-serif;margin:24px;background:#1c1c1e;color:#f5f5f7}}
a{{color:#64b5ff}}.summary{{display:flex;gap:16px;align-items:baseline}}.passed{{color:#30d158}}.failed{{color:#ff453a}}.skipped{{color:#ffd60a}}
.screenshots{{display:grid;grid-template-columns:repeat(auto-fill,minmax(360px,1fr));gap:16px;margin:20px 0}}
figure{{margin:0;background:#2c2c2e;border-radius:10px;overflow:hidden}}img{{display:block;width:100%;height:auto}}figcaption{{padding:10px}}
table{{border-collapse:collapse;width:100%}}th,td{{text-align:left;vertical-align:top;border-bottom:1px solid #48484a;padding:8px}}code{{word-break:break-word;color:#b8b8bd}}
</style>
<h1>Verdi UI tour</h1><div class="summary"><strong class="{status}">{status}</strong><span>{passed} passed</span><span>{failed} failed</span><span>{skipped_count} skipped</span><a href="results.json">Run manifest</a></div>
<h2>Screenshots ({image_count})</h2><div class="screenshots">{screenshots}</div>
<h2>Skipped checks</h2><ul>{skipped}</ul><h2>Steps</h2><table><thead><tr><th>Step</th><th>Status</th><th>Observed / details</th></tr></thead><tbody>{rows}</tbody></table>
</html>'''.format(
        status=html.escape(str(report.get('status', 'not_run'))),
        passed=sum(step.get('status') == 'passed' for step in report.get('steps', [])),
        failed=sum(step.get('status') == 'failed' for step in report.get('steps', [])),
        skipped_count=len(report.get('skipped', [])), image_count=len(images),
        screenshots=screenshots, skipped=skipped or '<li>None</li>', rows=''.join(rows),
    )
    (output_dir / 'index.html').write_text(document, encoding='utf-8')

def conflict():
    """Builds and test runs of this app that would fight with a tour.

    Matches the executable, not the argument text: matching anywhere in the command line made
    the runner refuse because the shell that launched it happened to mention xcodebuild.
    """
    own = {os.getpid(), os.getppid()}
    listing = subprocess.run(['ps', '-axo', 'pid=,comm='], capture_output=True, text=True).stdout
    hits = []
    for line in listing.splitlines():
        pid, _, command = line.strip().partition(' ')
        if not pid.isdigit() or int(pid) in own:
            continue
        name = command.lower()
        if name.endswith('/xcodebuild') or name == 'xcodebuild' or 'xctest' in name:
            hits.append(line.strip())
    return hits

def screen_is_locked():
    """Whether the login screen is up.

    The app is its own test host and every check drives real UI, so a locked screen makes the
    whole run fail for a reason that has nothing to do with the app. A run that stops here is
    reported as blocked, not failed, so nobody reads it as a regression.
    """
    listing = subprocess.run(['ioreg', '-n', 'Root', '-d1'], capture_output=True, text=True).stdout
    return 'CGSSessionScreenIsLocked"=Yes' in listing

def process_profile(pid):
    """One low-cost process sample for the smoke run's CPU, resident memory and thread count."""
    try:
        output = subprocess.run(
            ['ps', '-p', str(pid), '-o', '%cpu=', '-o', 'rss=', '-o', 'state='],
            capture_output=True, text=True, check=True
        ).stdout.split()
        if len(output) < 3:
            return None
        threads = subprocess.run(
            ['ps', '-M', str(pid)], capture_output=True, text=True, check=True
        ).stdout.splitlines()
        return {
            'time': time.time(),
            'cpu_percent': float(output[0]),
            'resident_mb': round(int(output[1]) / 1024, 1),
            'state': output[2],
            'threads': max(0, len(threads) - 1),
        }
    except (OSError, ValueError, subprocess.CalledProcessError):
        return None

def session_lock():
    """Holds the one-runner-per-desktop lock in a directory only this user can write.

    A shared /tmp path let another local account pre-create or hold the lock file.
    """
    directory = pathlib.Path.home() / 'Library' / 'Caches' / 'com.verdi.ui-tour'
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    lock = (directory / 'session.lock').open('w')
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        lock.close()
        raise SystemExit('another ui-tour runner owns the Verdi session')
    return lock

def driver_binary():
    """Builds AXDriver inside this checkout, named by its source hash.

    The binary runs with Accessibility rights, so it must never come from a shared, writable
    path; per-checkout paths also stop worktrees from overwriting each other's build.
    """
    source = ROOT / 'scripts/ui-tour/AXDriver.swift'
    directory = ROOT / 'artifacts' / 'ui-tour' / 'bin'
    helper = directory / f"verdi-ax-driver-{hashlib.sha256(source.read_bytes()).hexdigest()[:16]}"
    if not helper.exists():
        directory.mkdir(parents=True, exist_ok=True)
        partial = directory / f'.{helper.name}.{os.getpid()}'
        subprocess.run(['swiftc', str(source), '-framework', 'ApplicationServices', '-framework', 'AppKit', '-o', str(partial)], check=True)
        os.replace(partial, helper)
    return helper

class Driver:
    def __init__(self, app, attach=False, background=False, launch_arguments=None):
        command = [str(driver_binary()), '--bundle', application_bundle_id(app)]
        if background:
            command.append('--no-activate')
        if not attach:
            command += ['--app', str(app)]
        if launch_arguments:
            command += ['--launch-arguments', json.dumps(launch_arguments)]
        self.proc = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self._pending = ''
        self._decoder = codecs.getincrementaldecoder('utf-8')()
    def _read_line(self, deadline):
        """The next reply line, or None at the deadline.

        Reads the raw descriptor, because a buffered readline() can hold a second reply that
        select() then never reports as ready.
        """
        descriptor = self.proc.stdout.fileno()
        while '\n' not in self._pending:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return None
            ready, _, _ = select.select([descriptor], [], [], remaining)
            if not ready:
                continue
            chunk = os.read(descriptor, 65536)
            if not chunk:
                raise RuntimeError('accessibility driver exited unexpectedly: ' + self.stderr())
            self._pending += self._decoder.decode(chunk)
        line, self._pending = self._pending.split('\n', 1)
        return line
    def call(self, op, **data):
        self.sequence = getattr(self, 'sequence', 0) + 1
        request_id = self.sequence
        self.proc.stdin.write(json.dumps({'op': op, 'id': request_id, **data}) + '\n'); self.proc.stdin.flush()
        # A tree walk over a loaded diff is slow, so the floor is generous. Replies are matched
        # by id: a late one used to be read as the next step's result, which reported a failure
        # against a step that had not run yet.
        timeout = max(45 if op in ('session', 'tree') else 30, data.get('timeout', 0) + 10)
        deadline = time.monotonic() + timeout
        while True:
            line = self._read_line(deadline)
            if line is None:
                raise RuntimeError(f'accessibility driver did not respond to {op} within {timeout} seconds')
            reply = json.loads(line)
            if reply.get('id') is not None and reply['id'] != request_id:
                continue  # a reply to an earlier call that timed out; drop it
            if not reply['ok']:
                raise RuntimeError(reply['error'])
            # A selector op proves a unique match or an absence only over the whole tree.
            if reply.get('truncated') and 'match' in data:
                raise RuntimeError(f'accessibility tree exceeded the driver walk limit; {op} cannot prove '
                                   f"uniqueness or absence for {data['match']}")
            return reply
    def stderr(self):
        return self.proc.stderr.read().strip() if self.proc.poll() is not None else ''
    def close(self):
        if self.proc.stdin: self.proc.stdin.close()
        try: self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired: self.proc.terminate(); self.proc.wait(timeout=2)
        return self.proc.stderr.read().strip()

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--acceptance', action='store_true')
    parser.add_argument('--attach', action='store_true', help='Test the already running Verdi app')
    parser.add_argument('--app', default=os.environ.get('VERDI_APP', DEFAULT_APP))
    parser.add_argument('--fixture', action='store_true',
                        help='Launch the separate fixture app with disposable demo data and fake credentials; pass its path with --app')
    parser.add_argument(
        '--only', default='', metavar='PHASES',
        help='Comma-separated phases to run instead of all of them: '
             + ', '.join(PHASES) + '. Use it while iterating on one area.'
    )
    parser.add_argument(
        '--no-pointer', action='store_true',
        help='Skip the steps that move the real mouse pointer, so a run does not throw your '
             'cursor across the screen. Tap-to-navigate needs a real click, so it is skipped.'
    )
    # Background is the default: a run has to be able to share the machine with whoever is
    # using it. Foreground is opted into for the checks that need real keys.
    parser.add_argument(
        '--watch-window', action='store_true',
        help='Record the app window count after every step, to find the one that loses it.'
    )
    parser.add_argument(
        '--foreground', action='store_true',
        help='Bring the app to the front and drive it with real keys and a real pointer. Needed '
             'for the search-filter checks, because setting a field through accessibility does '
             'not drive SwiftUI bindings. It takes over the screen while it runs.'
    )
    args = parser.parse_args()
    app = pathlib.Path(args.app)
    launch_arguments = None
    if args.fixture:
        if args.attach or application_bundle_id(app) != 'com.verdi.fixture':
            raise SystemExit('--fixture requires a fresh VerdiFixture.app, never a production app')
        fixture_root = OUT / 'fixture'
        subprocess.run([sys.executable, str(ROOT / 'scripts/generate_fixtures.py'),
                        '--output-dir', str(fixture_root / 'ui-smoke'), '--scenario', 'ui-smoke'],
                       check=True, stdout=subprocess.DEVNULL)
        launch_arguments = ['--ui-fixture', 'ui-smoke', '--ui-fixture-root', str(fixture_root),
                            '--ui-fixture-hold', '--ui-fixed-date', '2024-01-10T00:00:00Z']
    args.background = not args.foreground
    selected = {name.strip() for name in args.only.split(',') if name.strip()}
    unknown = selected - set(PHASES)
    if unknown:
        raise SystemExit('unknown phase(s): ' + ', '.join(sorted(unknown)) + '; known: ' + ', '.join(PHASES))
    def wanted(phase):
        return not selected or phase in selected
    if not args.attach and not app.exists(): raise SystemExit(f'app missing: {app}')
    if screen_is_locked():
        OUT.mkdir(parents=True, exist_ok=True)
        blocked = {
            'status': 'blocked',
            'reason': 'screen is locked; unlock and rerun',
            'started_at': time.time(),
            'steps': [],
            'artifacts': [],
        }
        (OUT / 'results.json').write_text(json.dumps(blocked, indent=2) + '\n')
        write_gallery(blocked, OUT)
        print(json.dumps(blocked, indent=2))
        raise SystemExit('screen is locked; unlock and rerun')
    lock = session_lock()
    existing = subprocess.run(['pgrep', '-x', application_process_name(app)], capture_output=True, text=True).stdout.split()
    if existing and not args.attach: raise SystemExit('refusing to attach to existing Verdi PID(s): ' + ', '.join(existing))
    if args.attach and not existing: raise SystemExit('no running Verdi app to attach to')
    clashes = conflict()
    if clashes: raise SystemExit('refusing conflict with Verdi UI test/build: ' + '; '.join(clashes))
    with (app / 'Contents' / 'Info.plist').open('rb') as handle:
        app_info = plistlib.load(handle)
    revision = subprocess.run(['git', 'rev-parse', '--short=12', 'HEAD'], cwd=ROOT,
                              capture_output=True, text=True).stdout.strip()
    working_diff = subprocess.run(['git', 'diff', '--binary', 'HEAD'], cwd=ROOT,
                                  capture_output=True).stdout
    OUT.mkdir(parents=True, exist_ok=True); started = time.monotonic(); result_path = OUT / 'results.json'
    report = {
        'status': 'failed', 'started_at': time.time(), 'steps': [], 'artifacts': [],
        'run': {
            'source_revision': revision or None,
            'working_tree_has_tracked_changes': subprocess.run(
                ['git', 'diff', '--quiet'], cwd=ROOT, stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL).returncode != 0,
            'tracked_diff_sha256': hashlib.sha256(working_diff).hexdigest(),
            'app_bundle_id': app_info.get('CFBundleIdentifier'),
            'app_version': app_info.get('CFBundleShortVersionString'),
            'fixture_mode': bool(args.fixture),
            'macos_version': platform.mac_ver()[0],
            'phases': list(PHASES) if not selected else [phase for phase in PHASES if phase in selected],
        },
    }
    def save(): result_path.write_text(json.dumps(report, indent=2) + '\n')
    def step(name, op, **kwargs):
        try:
            reply = driver.call(op, **kwargs)
            screenshot = None
            if op == 'screenshot':
                image_path = pathlib.Path(kwargs['path'])
                data = image_path.read_bytes()
                if len(data) < 24 or data[:8] != b'\x89PNG\r\n\x1a\n':
                    raise RuntimeError(f'screenshot is not a valid PNG: {image_path.name}')
                screenshot = {
                    'path': image_path.name,
                    'sha256': hashlib.sha256(data).hexdigest(),
                    'width': int.from_bytes(data[16:20], 'big'),
                    'height': int.from_bytes(data[20:24], 'big'),
                }
        except Exception as error:
            report['steps'].append({'name': name, 'status': 'failed', 'error': str(error)})
            save()
            raise
        entry = {'name': name, 'status': 'passed', 'observed': reply}
        if screenshot:
            entry['screenshot'] = screenshot
        if args.watch_window:
            # Diagnostic: which step loses the app's window
            try:
                entry['windows'] = driver.call('window-count')['matches'][0]
            except Exception as error:
                entry['windows'] = {'error': str(error)[:80]}
        report['steps'].append(entry); save(); return reply
    driver = None
    app_pid = None
    profile_stop = threading.Event()
    profile_thread = None
    profile_samples = []
    accounts_in_play = None
    def check_list_search(name, empty_title, empty_list_title=None):
        # Setting a text field's value through accessibility updates what it shows but does not
        # drive SwiftUI's binding, so the list never filters. Real keystrokes do, and they go to
        # the key window, which means taking the front. That is the one thing a background run
        # will not do, so these checks belong to a foreground run.
        if args.background:
            report['steps'].append({
                'name': f'{name}: search coverage',
                'status': 'skipped',
                'reason': 'filtering needs real keystrokes, which need the front; run with --foreground',
            })
            report.setdefault('skipped', []).append(f'{name}: search coverage')
            save()
            return
        tree = driver.call('tree')['matches']
        fields = [e for e in tree if e['role'] == 'AXTextField']
        if not fields and empty_list_title and any(
            e['role'] == 'AXStaticText' and e['value'] == empty_list_title for e in tree
        ):
            report['steps'].append({
                'name': f'{name}: empty list state', 'status': 'passed',
                'observed': {'title': empty_list_title, 'search_fields': 0},
            })
            report['steps'].append({
                'name': f'{name}: search coverage', 'status': 'skipped',
                'reason': 'the empty list intentionally has no search control; use a populated journal to test filtering',
            })
            report.setdefault('skipped', []).append(f'{name}: search coverage')
            save()
            return
        if len(fields) != 1:
            raise RuntimeError(f'{name}: expected one search field, found {len(fields)}')
        original = fields[0]['value']
        selector = {'role': 'AXTextField'}
        try:
            step(f'{name}: enter unmatched search', 'enter-text', match=selector, text='ui-tour-no-match-9e1a728b')
            step(f'{name}: assert search value', 'assert-value', match=selector, text='ui-tour-no-match-9e1a728b')
            step(f'{name}: assert empty results', 'wait-for', match={'role': 'AXStaticText', 'value': empty_title}, timeout=5)
            path = OUT / f'{name}-no-match.png'
            step(f'{name}: capture empty results', 'screenshot', path=str(path))
            report['artifacts'].append(str(path))
            # SwiftUI's searchable field does not expose the clear affordance consistently in
            # background/foreground modes; clearing the named field is deterministic and tests the
            # same binding.
            step(f'{name}: clear search', 'enter-text', match=selector, text='')
            step(f'{name}: assert cleared search', 'assert-value', match=selector, text='')
            step(f'{name}: assert results restored', 'wait-until-absent', match={'role': 'AXStaticText', 'value': empty_title}, timeout=5)
        finally:
            driver.call('enter-text', match=selector, text=original)

    def press_self_replacing(name, match, window=None):
        """Press a control that removes itself, such as Edit swapping for Save and Cancel.

        AXPress reports a failure when its own element is torn down during the action, so
        these presses are confirmed by the state they produce, which the caller asserts.
        """
        try:
            if window:
                step(name, 'click', match=match, window=window)
            else:
                step(name, 'click', match=match)
        except RuntimeError as error:
            if 'AXPress failed' not in str(error):
                raise
            report['steps'][-1] = {
                'name': name,
                'status': 'passed',
                'observed': {'note': 'the control removed itself during the press'},
            }
            save()

    # The diff, its discussion and its verification history live in their own window since #139.
    # The driver finds it by its "#<number> <title>" title; the main window stays as it was.
    def diff_window_is_open():
        # The driver's tree answers an empty list, not an error, for a window it cannot find,
        # after waiting up to 8 seconds for it. An open diff window always has elements.
        return bool(driver.call('tree', window='diff')['matches'])

    def wait_for_diff_window(name, timeout=10):
        deadline = time.monotonic() + timeout
        while not diff_window_is_open():
            if time.monotonic() > deadline:
                report['steps'].append({'name': name, 'status': 'failed', 'error': 'no diff window opened'})
                save()
                raise RuntimeError(f'{name}: no diff window opened')
            time.sleep(0.25)
        report['steps'].append({'name': name, 'status': 'passed'})
        save()

    def open_diff_window(name='open the diff window'):
        step(name, 'click', match=OPEN_DIFF)
        wait_for_diff_window(f'{name}: the window is there')

    def close_diff_window(name='close the diff window'):
        step(name, 'close-window', window='diff')
        deadline = time.monotonic() + 5
        while diff_window_is_open():
            if time.monotonic() > deadline:
                raise RuntimeError(f'{name}: the diff window stayed open')
            time.sleep(0.25)

    def check_preset_controls():
        """A preset carries the effort and the models its reviews run with.

        Read-only: the pickers are asserted, never changed, so a run cannot retune a preset.
        """
        step('assert the review configuration picker', 'assert-present', match={'identifier': 'review-configuration-level'}, window='settings')
        elements = driver.call('tree', window='settings')['matches']
        advanced = [e for e in elements if e['role'] == 'AXDisclosureTriangle' and e['label'] == 'Advanced configuration']
        if advanced and advanced[0]['value'] == '0':
            step('expand advanced review configuration', 'click', match={'role': 'AXDisclosureTriangle', 'label': 'Advanced configuration'}, window='settings')
        elements = driver.call('tree', window='settings')['matches']
        if any(e['identifier'] == 'preset-effort' for e in elements):
            step('assert the custom preset effort picker', 'assert-present', match={'identifier': 'preset-effort'}, window='settings')
            step('assert the custom single agent model picker', 'assert-present', match={'identifier': 'preset-model-single-pass'}, window='settings')
        else:
            report['steps'].append({'name': 'custom preset effort and model controls', 'status': 'skipped',
                                   'reason': 'the selected built-in configuration manages effort and models; custom controls require a custom preset'})
            report.setdefault('skipped', []).append('custom preset effort and model controls')

        models = [
            e for e in driver.call('tree', window='settings')['matches']
            if e['identifier'].startswith('preset-model-') and e['identifier'] != 'preset-model-single-pass'
        ]
        if not models:
            report['steps'].append({
                'name': 'preset focus area models',
                'status': 'skipped',
                'reason': 'the selected preset has no focus area enabled',
            })
            report.setdefault('skipped', []).append('preset focus area models')
        else:
            report['steps'].append({
                'name': 'preset focus area models',
                'status': 'passed',
                'observed': {'area_pickers': len(models)},
            })
        save()
        preset_shot = OUT / 'settings-preset-effort-and-models.png'
        step('capture the preset effort and models', 'screenshot', path=str(preset_shot), window='settings'); report['artifacts'].append(str(preset_shot))

    def check_about_inventory():
        """About renders FEATURES.md, which is bundled and parsed at runtime.

        A formatting slip in that file makes the pane empty in the shipped app while every unit
        test still passes against the file on disk, so the rendered pane is what is checked here.
        """
        values = [
            e['value'] for e in driver.call('tree', window='settings')['matches']
            if e['role'] == 'AXStaticText' and e['value']
        ]
        # Feature names, not section titles: a Section header is not exposed as static text, so
        # asserting on one failed while the inventory was rendering perfectly well.
        missing = [
            expected for expected in (
                'A GitHub identity per repository',
                'Effort where it matters',
                'Findings from the keyboard',
            )
            if not any(expected in value for value in values)
        ]
        if missing:
            raise RuntimeError('About pane does not render: ' + ', '.join(missing))
        report['steps'].append({
            'name': 'about pane renders the inventory',
            'status': 'passed',
            'observed': {'text_rows': len(values)},
        })
        save()

    def check_health_checks():
        """The Health pane reports something, and every row names its state.

        A pane that silently renders nothing is the failure this catches: the checks run on
        appear, so an empty list means they threw rather than that everything is fine.
        """
        # The checks spawn gh and the provider CLI, so the list fills a second or two after the
        # pane appears. Wait for it rather than reading an empty view.
        rows = []
        for attempt in range(30):
            rows = [
                e for e in driver.call('tree', window='settings')['matches']
                if e['identifier'].startswith('health-check-')
            ]
            if rows:
                break
            time.sleep(0.5)
        if not rows:
            raise RuntimeError('health pane rendered no checks within 15 seconds; they run on appear, so this is a failure not a clean bill')

        if args.fixture and not any(
            row['identifier'] == 'health-check-fixture'
            and 'Keychain and network checks are disabled' in (row['label'] or '')
            for row in rows
        ):
            raise RuntimeError('fixture Health pane did not confirm CLI, Keychain and network checks are disabled')

        # Each label reads "<title> — <state> — <detail>", so the state is the middle part.
        unnamed = [e['identifier'] for e in rows if len((e['label'] or '').split(' — ')) < 2]
        if unnamed:
            raise RuntimeError('health rows without a spoken state: ' + ', '.join(unnamed))

        states = {}
        for row in rows:
            state = (row['label'] or '').split(' — ')[1]
            states[state] = states.get(state, 0) + 1
        report['steps'].append({
            'name': 'health checks report their state',
            'status': 'passed',
            'observed': {'rows': len(rows), 'states': states},
        })
        save()

        # The pane's own capture happens before the checks finish, so it only ever showed the
        # spinner. Capture the settled pane, which is the artifact worth keeping.
        settled = OUT / 'settings-health-settled.png'
        step('capture the settled health checks', 'screenshot', path=str(settled), window='settings'); report['artifacts'].append(str(settled))

    def check_repository_identity():
        """A repository can name the gh account and review provider it uses.

        Opens the first repository's editor, asserts both pickers, and cancels, so a run never
        changes which account a repository fetches with.
        """
        editors = [
            e for e in driver.call('tree', window='settings')['matches']
            if e['role'] == 'AXButton' and e['identifier'].startswith('repository-edit-')
        ]
        if not editors:
            report['steps'].append({
                'name': 'repository identity coverage',
                'status': 'skipped',
                'reason': 'no repository is configured to edit',
            })
            report.setdefault('skipped', []).append('repository identity coverage')
            save()
            return

        edit_button = {'role': 'AXButton', 'identifier': editors[0]['identifier']}
        press_self_replacing('open the repository editor', edit_button, window='settings')
        step('assert the GitHub account picker', 'wait-for', match={'identifier': 'repository-github-account'}, timeout=10, window='settings')
        # The editor shows one page at a time; the review pickers are on the Review page.
        step('open the Review page of the editor', 'click', match={'identifier': 'repository-settings-page-review'}, window='settings')
        step('assert the review provider picker', 'wait-for', match={'identifier': 'repository-review-provider'}, timeout=5, window='settings')
        # The slider appears only for a custom effort; its source picker is always there.
        step('assert the review effort picker', 'assert-present', match={'identifier': 'repository-review-effort-source'}, window='settings')
        step('assert the review preset picker', 'assert-present', match={'identifier': 'repository-review-preset'}, window='settings')
        identity_shot = OUT / 'settings-repository-identity.png'
        step('capture the repository identity pickers', 'screenshot', path=str(identity_shot), window='settings'); report['artifacts'].append(str(identity_shot))
        press_self_replacing('close the repository editor', {'identifier': 'repository-editor-cancel'}, window='settings')
        step('assert the editor closed', 'wait-until-absent', match={'identifier': 'repository-review-provider'}, timeout=5, window='settings')

    def check_watcher_visibility_toggles():
        """The watcher shows itself in the menu bar and on the Dock, and both can be switched off.

        Each toggle is flipped and put back, so a run leaves the settings as it found them. The
        menu bar item is read through the app's own extras bar, never opened: opening a status
        menu runs a nested tracking loop in the app that a background run must not leave behind.
        """
        def value_of(identifier):
            return driver.call('assert-present', match={'identifier': identifier}, window='settings')['matches'][0]['value']

        def extras_count():
            return int(driver.call('menubar-extras')['value'])

        def dock_badge():
            """The badge text on the app's Dock item, or None when the Dock cannot be read."""
            try:
                return driver.call('dock-badge')['value']
            except RuntimeError as error:
                report['steps'].append({'name': 'Dock badge', 'status': 'skipped', 'reason': str(error)})
                report.setdefault('skipped', []).append('Dock badge')
                save()
                return None

        badge_before = dock_badge()
        if badge_before:
            raise RuntimeError(f'Dock badge reads {badge_before!r} before anything is queued')

        # The Watch pane shows one page at a time; these switches are on Display.
        step('open the Watch display page', 'click', match={'identifier': 'watch-settings-page-display'}, window='settings')
        step('wait for the menu bar switch', 'wait-for', match={'identifier': 'watcher-menu-bar-toggle'}, timeout=5, window='settings')
        menu_bar_before = value_of('watcher-menu-bar-toggle')
        for identifier in ('watcher-menu-bar-toggle', 'watcher-dock-badge-toggle'):
            match = {'identifier': identifier}
            step(f'find {identifier}', 'assert-present', match=match, window='settings')
            before = value_of(identifier)
            try:
                press_self_replacing(f'flip {identifier}', match, window='settings')
                flipped = value_of(identifier)
                if flipped == before:
                    raise RuntimeError(f'{identifier} did not change when pressed; it still reads {before}')
                if identifier == 'watcher-menu-bar-toggle':
                    expected = 1 if flipped == '1' else 0
                    deadline = time.monotonic() + 5
                    while (count := extras_count()) != expected and time.monotonic() < deadline:
                        time.sleep(.1)
                    if count != expected:
                        raise RuntimeError(f'menu bar item does not follow its toggle: expected {expected}, got {count}')
                    report['steps'].append({'name': 'menu bar item follows its toggle', 'status': 'passed', 'observed': {'extras': count}})
                    save()
                if identifier == 'watcher-dock-badge-toggle' and badge_before is not None:
                    badge_off = dock_badge()
                    if badge_off:
                        raise RuntimeError(f'Dock badge reads {badge_off!r} with an empty queue')
                    report['steps'].append({'name': 'Dock stays unbadged with an empty queue', 'status': 'passed', 'observed': {'badge': badge_off}})
                    save()
            finally:
                if value_of(identifier) != before:
                    press_self_replacing(f'restore {identifier}', match, window='settings')
            restored = value_of(identifier)
            if restored != before:
                raise RuntimeError(f'{identifier} was left at {restored} instead of {before}')
            report['steps'].append({
                'name': f'{identifier} flips and restores',
                'status': 'passed',
                'observed': {'before': before, 'flipped': flipped},
            })
            save()

        # The item is back; the count is what proves the scene rebuilt it.
        back = extras_count()
        expected = 1 if menu_bar_before == '1' else 0
        deadline = time.monotonic() + 5
        while back != expected and time.monotonic() < deadline:
            time.sleep(.1)
            back = extras_count()
        if back != expected:
            raise RuntimeError('menu bar item did not return to its original visibility')
        titles = [e['label'] or e['identifier'] for e in driver.call('menubar-extras')['matches']]
        report['steps'].append({'name': 'menu bar item is back', 'status': 'passed', 'observed': {'extras': back, 'titles': titles}})
        save()

        if badge_before is not None:
            badge_after = dock_badge()
            if badge_after:
                raise RuntimeError(f'Dock badge reads {badge_after!r} after the toggles were restored')
            report['steps'].append({'name': 'Dock badge unchanged by the toggles', 'status': 'passed', 'observed': {'badge': badge_after}})
            save()

        # Pressing the extra opens its menu, which runs a nested tracking loop in the app; a
        # background run cannot close it again without real keys, so Open Verdi is left out.
        report['steps'].append({
            'name': 'menu bar Open Verdi',
            'status': 'skipped',
            'reason': 'opening a status menu runs a nested tracking loop the background run cannot close',
        })
        report.setdefault('skipped', []).append('menu bar Open Verdi')
        save()

    def check_repository_team_scopes():
        """Prove the same team can be selected for one repository without changing another."""
        # The Watch pane shows one page at a time; the team pickers are on Pull requests.
        step('open the Watch pull requests page', 'click', match={'identifier': 'watch-settings-page-pullRequests'}, window='settings')
        step('find repository team search', 'wait-for', match={
            'identifier': 'watch-team-filter'
        }, timeout=5, window='settings')
        elements = []
        for _ in range(30):
            elements = driver.call('tree', window='settings')['matches']
            if any(e.get('identifier', '').startswith('watch-team|') for e in elements):
                break
            time.sleep(0.5)
        by_team = {}
        for element in elements:
            identifier = element.get('identifier', '')
            if element.get('role') != 'AXCheckBox' or not identifier.startswith('watch-team|'):
                continue
            fields = identifier.split('|', 2)
            if len(fields) == 3:
                by_team.setdefault(fields[2], []).append(element)
        pair = next((items[:2] for items in by_team.values()
                     if len({item['identifier'].split('|', 2)[1] for item in items}) >= 2), None)
        if not pair:
            report['steps'].append({
                'name': 'repository team selection isolation',
                'status': 'skipped',
                'reason': 'the configured repositories do not share an available team in this account',
            })
            report.setdefault('skipped', []).append('repository team selection isolation')
            save()
            return

        first, second = pair
        first_match = {'identifier': first['identifier']}
        second_match = {'identifier': second['identifier']}
        first_before, second_before = first['value'], second['value']
        changed = False
        try:
            step('change one repository team selection', 'click', match=first_match, window='settings')
            values = {e.get('identifier'): e.get('value') for e in driver.call('tree', window='settings')['matches']}
            first_after, second_after = values.get(first['identifier']), values.get(second['identifier'])
            changed = first_after != first_before
            if not changed or second_after != second_before:
                raise RuntimeError('changing one repository changed the wrong team selection')
            report['steps'].append({
                'name': 'repository team selection is isolated',
                'status': 'passed',
                'observed': {'first_repository': first_after, 'second_repository': second_after},
            })
            save()
        finally:
            if changed:
                step('restore repository team selection', 'click', match=first_match, window='settings')
                restored = driver.call('tree', window='settings')['matches']
                values = {e.get('identifier'): e.get('value') for e in restored}
                if values.get(first['identifier']) != first_before or values.get(second['identifier']) != second_before:
                    raise RuntimeError('repository team selection was not restored after the UI check')

    FINDING_ACTIONS = ('Select', 'Open in diff', 'Edit', 'Investigate', 'Delete')

    def check_finding_named_actions():
        """The keyboard actions on a finding, driven through their accessibility names.

        Every key the findings list handles is also a named action on the row, with the same
        name as the button it mirrors. That is what lets a background run exercise them: real
        keystrokes need the front, and a tour has to be able to share the machine.
        """
        rows = [
            e for e in driver.call('tree')['matches']
            if e['role'] == 'AXButton'
            and e['identifier'].startswith('recommendation-selection-')
            and e['value'] == 'Not selected'
        ]
        if not rows:
            report['steps'].append({
                'name': 'finding named actions coverage',
                'status': 'skipped',
                'reason': 'every finding in this review is posted, so none offers the actions',
            })
            report.setdefault('skipped', []).append('finding named actions coverage')
            save()
            return

        finding_id = rows[0]['identifier'][len('recommendation-selection-'):]
        row = {'role': 'AXButton', 'identifier': rows[0]['identifier']}

        # Asking for an action the row does not have is refused with the list of the ones it
        # does, which is how the whole set is read without performing any of it.
        offered = []
        try:
            driver.call('perform-action', match=row, text='ui-tour-no-such-action')
        except RuntimeError as error:
            listed = str(error).split('; has ', 1)[-1]
            offered = [name for name in FINDING_ACTIONS if name in listed]
        missing = [name for name in FINDING_ACTIONS if name not in offered]
        if missing:
            raise RuntimeError('the finding row offers no named action for ' + ', '.join(missing))
        report['steps'].append({
            'name': 'finding row offers every named action',
            'status': 'passed',
            'observed': {'actions': ', '.join(offered)},
        })
        save()

        step('select the finding by named action', 'perform-action', match=row, text='Select')
        step('assert the named action selected it', 'wait-for', match=dict(row, value='Selected'), timeout=5)
        step('deselect the finding by named action', 'perform-action', match=row, text='Select')
        step('assert the named action restored the selection', 'wait-for', match=dict(row, value='Not selected'), timeout=5)

        editor = {'identifier': 'recommendation-editor-' + finding_id}
        step('edit the finding by named action', 'perform-action', match=row, text='Edit')
        step('assert the named action opened the editor', 'wait-for', match=editor, timeout=5)
        press_self_replacing('close the editor the named action opened', {'role': 'AXButton', 'identifier': 'recommendation-cancel-' + finding_id})
        step('assert the named editor closed', 'wait-until-absent', match=editor, timeout=5)

        step('delete the finding by named action', 'perform-action', match=row, text='Delete')
        step('assert the named action asked before deleting', 'wait-for', match={'role': 'AXButton', 'label': 'Cancel'}, timeout=5)
        press_self_replacing('dismiss the named delete confirmation', {'role': 'AXButton', 'label': 'Cancel'})
        # Dismissing the system confirmation recreates the lazy finding row. In a background
        # accessibility run that rebuild can lag one or two run-loop turns behind the alert's
        # disappearance, even though the finding is still present. Give the rebuilt row the
        # same settle budget as the surrounding diff navigation checks.
        step('assert the finding survived the named delete', 'wait-for', match=row, timeout=10)

        # Investigate is proved to be offered above and deliberately never performed: it starts
        # a real agent run against the operator's own account and spends their money.
        report['steps'].append({
            'name': 'investigate by named action',
            'status': 'skipped',
            'reason': 'performing it would start a paid agent run on the operator account',
        })
        report.setdefault('skipped', []).append('investigate by named action')
        save()

    FINDING_MENU_ITEMS = (
        'Next Finding', 'Previous Finding', 'Toggle Selection', 'Open in Diff',
        'Edit Comment', 'Investigate', 'Delete Finding', 'Post Selected',
    )

    def findings_menu_rows():
        """The Findings menu as the menu bar publishes it, without opening it."""
        return [row for row in driver.call('menu-items', text='Findings')['matches'] if row['label']]

    def check_findings_menu_without_review():
        """The Findings menu is there from launch and does nothing until a review is open.

        Read through AXMenuBar rather than by pressing: opening a menu runs a nested tracking
        loop inside the app, and a background run must not leave one behind.
        """
        rows = findings_menu_rows()
        labels = [row['label'] for row in rows]
        missing = [item for item in FINDING_MENU_ITEMS if item not in labels]
        if missing:
            raise RuntimeError('the Findings menu is missing ' + ', '.join(missing) + '; it lists ' + ', '.join(labels))
        enabled = [row['label'] for row in rows if row['enabled'] == '1' and row['label'] in FINDING_MENU_ITEMS]
        if enabled:
            raise RuntimeError('the Findings menu enables ' + ', '.join(enabled) + ' with no review open')
        report['steps'].append({
            'name': 'findings menu is present and inert without a review',
            'status': 'passed',
            'observed': {'items': ', '.join(labels)},
        })
        save()

    def check_findings_menu_with_review():
        """With findings on screen the menu comes alive, which is the whole point of the
        focused value behind it."""
        rows = {row['label']: row for row in findings_menu_rows()}
        missing = [item for item in FINDING_MENU_ITEMS if item not in rows]
        if missing:
            raise RuntimeError('the Findings menu lost ' + ', '.join(missing) + ' while a review is open')
        movement = [item for item in ('Next Finding', 'Previous Finding') if rows[item]['enabled'] != '1']
        if movement:
            raise RuntimeError('the Findings menu leaves ' + ', '.join(movement) + ' disabled with findings on screen')
        report['steps'].append({
            'name': 'findings menu is live while a review is open',
            'status': 'passed',
            'observed': {item: rows[item]['enabled'] for item in FINDING_MENU_ITEMS},
        })
        save()

    def check_finding_key_movement():
        """The movement keys, proved by what they select.

        Real keystrokes go to the key window, so this needs the front and is skipped in a
        background run, like the search-filter checks. The post count is the post-condition:
        moving the ring and pressing Space selects a different finding, and every step is
        undone again, so a run never leaves the review changed.
        """
        if args.background:
            report['steps'].append({
                'name': 'finding movement keys',
                'status': 'skipped',
                'reason': 'arrow, j and k need real keystrokes, which need the front; run with --foreground',
            })
            report.setdefault('skipped', []).append('finding movement keys')
            save()
            return

        free = [
            e for e in driver.call('tree')['matches']
            if e['role'] == 'AXButton'
            and e['identifier'].startswith('recommendation-selection-')
            and e['value'] == 'Not selected'
        ]
        if len(free) < 2:
            report['steps'].append({
                'name': 'finding movement keys',
                'status': 'skipped',
                'reason': 'the keys need two unposted findings to move between; this review has ' + str(len(free)),
            })
            report.setdefault('skipped', []).append('finding movement keys')
            save()
            return

        first = {'role': 'AXButton', 'identifier': free[0]['identifier']}

        def selected(count):
            # The selection bar, and Post Selected in it, shows only while something is selected.
            if count:
                step(f'assert {count} selected after the key', 'wait-for',
                     match={'role': 'AXButton', 'label': f'Post Selected ({count})'}, timeout=5)
            else:
                step('assert nothing selected after the key', 'wait-until-absent', match=SELECTION_BAR, timeout=5)

        # Clicking the first finding both selects it and puts the ring on it, which is the
        # agreement between mouse and keyboard this check relies on.
        step('select and focus the first finding', 'click', match=first)
        selected(1)
        for key, count in (('down', 2), ('up', 1), ('j', 0), ('k', 1)):
            step(f'move the ring with {key}', 'press-key', text=key)
            key_shot = OUT / f'findings-key-{key}.png'
            step(f'capture finding focus after {key}', 'screenshot', path=str(key_shot))
            report['artifacts'].append(str(key_shot))
            step(f'toggle the finding the {key} key reached', 'press-key', text='space')
            selected(count)
        step('restore the selection the keys changed', 'click', match=first)
        selected(0)

    def finding_inline_in_diff(finding_id):
        # Inline findings carry their id in their action controls; a posted one keeps Ask.
        suffix = '-' + finding_id
        for attempt in range(8):
            if any((e.get('identifier') or '').endswith(suffix)
                   for e in driver.call('tree', window='diff')['matches']):
                return True
            time.sleep(0.25)
        return False

    def check_finding_navigation():
        """Tapping a finding's title and file location opens its file in the diff window.

        This is a plain SwiftUI tap gesture with no accessibility action of its own, so it
        needs a real mouse click. It regressed once when the gesture was scoped too tightly.
        """
        # Each finding's own title, taken from its selection control so the text is exact.
        controls = [
            e for e in driver.call('tree')['matches']
            if e['role'] == 'AXButton' and e['identifier'].startswith('recommendation-selection-')
        ]
        titles = [e['label'].replace('Select recommendation: ', '') for e in controls]
        finding_id = controls[0]['identifier'][len('recommendation-selection-'):] if controls else ''
        if not titles:
            report['steps'].append({
                'name': 'finding navigation coverage',
                'status': 'skipped',
                'reason': 'this review lists no finding to tap',
            })
            report.setdefault('skipped', []).append('finding navigation coverage')
            save()
            return

        # Everything the keyboard does to a finding, driven by name, before the navigation
        # check takes the list off screen. The movement keys need the front, so they are a
        # foreground-only step beside them.
        check_finding_named_actions()
        check_finding_key_movement()
        check_findings_menu_with_review()

        # The location is a button now, so its own hit target navigates without text-selection
        # swallowing the click. Exercise its pointer path in the foreground and AX action in
        # background runs, then return before the title tap below.
        location_buttons = [
            e for e in driver.call('tree')['matches']
            if e['role'] == 'AXButton'
            and e['identifier'].startswith('recommendation-location-')
            and e.get('enabled', True)
        ]
        if location_buttons:
            location_button = location_buttons[0]
            path_finding_id = location_button['identifier'][len('recommendation-location-'):]
            path_controls = [
                e for e in controls
                if e['identifier'] == 'recommendation-selection-' + path_finding_id
            ]
            path_title = path_controls[0]['label'].replace('Select recommendation: ', '') if path_controls else ''
            if args.background or args.no_pointer:
                press_self_replacing('open the finding by its file path', {'identifier': location_button['identifier']})
            else:
                step('tap the finding file path', 'click-point', match={'identifier': location_button['identifier']})
            wait_for_diff_window('assert the file path opened the diff window')
            # The inspector lists every title, so only the finding's own inline controls prove
            # that the diff scrolled to its file.
            path_shown = finding_inline_in_diff(path_finding_id)
            if not path_shown:
                raise RuntimeError('the finding file path opened the diff without its finding visible: ' + path_title)
            close_diff_window('close the diff opened by the file path')
        else:
            report.setdefault('skipped', []).append('finding file-path navigation: no enabled location badge')
            report['steps'].append({
                'name': 'finding file-path navigation',
                'status': 'skipped',
                'reason': 'this review has no finding with an enabled file location',
            })
            save()

        # The named action reaches the same navigation without the pointer, so a run neither
        # steals the front nor throws the cursor across the screen. The pointer path stays
        # available for a foreground run, which is the only way to prove the gesture itself.
        selection = {'role': 'AXButton', 'identifier': 'recommendation-selection-' + finding_id}
        if args.background:
            step('open the finding in the diff', 'perform-action', match=selection, text='Open in diff')
        else:
            step('tap a finding title', 'click-point', match={'role': 'AXStaticText', 'value': titles[0]})
        wait_for_diff_window('assert the tap opened the diff window')
        # The finding's inline controls in the diff window mean the diff opened on its file. It is
        # not guaranteed: the diff loads file sections lazily, so a finding deep in a large diff
        # may not be realized yet. Record which happened rather than failing a working tap.
        shown = finding_inline_in_diff(finding_id)
        report['steps'].append({
            'name': 'diff shows the tapped finding',
            'status': 'passed' if shown else 'skipped',
            'observed': {'finding': titles[0][:60]} if shown else None,
            'reason': None if shown else 'the diff had not realized that file section yet',
        })
        if not shown:
            report.setdefault('skipped', []).append('diff shows the tapped finding')
        save()
        navigated = OUT / 'review-finding-tap-to-diff.png'
        step('capture the diff opened by the tap', 'screenshot', path=str(navigated), window='diff'); report['artifacts'].append(str(navigated))
        close_diff_window('close the diff opened by the tap')

    def check_finding_editing():
        """Edit and Delete on a finding in the review's findings list.

        Deliberately non-destructive: the comment is restored and the delete prompt is
        cancelled, so a run never alters the operator's review and never posts anything.
        """
        # A row recycled out of the lazy stack still appears in the tree but reports no label,
        # and pressing it fails. Only take a control that is still live.
        editable = [
            e for e in driver.call('tree')['matches']
            if e['role'] == 'AXButton'
            and e['identifier'].startswith('recommendation-edit-')
            and e['label'] == 'Edit'
        ]
        if not editable:
            report['steps'].append({
                'name': 'finding editing coverage',
                'status': 'skipped',
                'reason': 'every finding in this review is posted, so none can be edited',
            })
            report.setdefault('skipped', []).append('finding editing coverage')
            save()
            return

        finding_id = editable[0]['identifier'][len('recommendation-edit-'):]
        edit_button = {'role': 'AXButton', 'identifier': 'recommendation-edit-' + finding_id}
        editor = {'identifier': 'recommendation-editor-' + finding_id}
        save_button = {'role': 'AXButton', 'identifier': 'recommendation-save-' + finding_id}
        cancel_button = {'role': 'AXButton', 'identifier': 'recommendation-cancel-' + finding_id}
        delete_button = {'role': 'AXButton', 'identifier': 'recommendation-delete-' + finding_id}

        press_self_replacing('open the finding editor', edit_button)
        opened = step('assert the finding editor is present', 'wait-for', match=editor, timeout=5)
        original_comment = opened['matches'][0]['value']

        # While editing, the description must stop navigating: the whole point of scoping the
        # gesture was that a stray tap cannot throw away an unsaved edit.
        editing_title = [
            e['label'].replace('Select recommendation: ', '')
            for e in driver.call('tree')['matches']
            if e['role'] == 'AXButton' and e['identifier'] == 'recommendation-selection-' + finding_id
        ]
        if editing_title:
            step('tap the finding while editing', 'click-point', match={'role': 'AXStaticText', 'value': editing_title[0]})
            step('assert editing survived the tap', 'assert-present', match=editor)
            if diff_window_is_open():
                raise RuntimeError('a tap on a finding being edited opened the diff window')
            report['steps'].append({'name': 'assert the tap did not open the diff', 'status': 'passed'})

        # Real keystrokes. A dead hit-testing wrapper used to swallow these entirely.
        # The editor is a TextEditor, whose value a background run can set: the text it shows is
        # what Save commits, so the checks that follow still mean what they say.
        marker = 'ui-tour-edit-9e1a728b'
        step('type into the finding editor', 'enter-text', match=editor, text=marker)
        # The keystrokes arrive as one synthetic event; the app may still be applying the last
        # characters when the first read happens, which is not a defect in the editor.
        for attempt in range(10):
            current = [e['value'] for e in driver.call('tree')['matches'] if e['identifier'] == editor['identifier']]
            if current and current[0] == marker:
                break
            time.sleep(0.3)
        step('assert the typed text landed', 'assert-value', match=editor, text=marker)
        edit_shot = OUT / 'review-finding-editing.png'
        step('capture the finding editor', 'screenshot', path=str(edit_shot)); report['artifacts'].append(str(edit_shot))

        press_self_replacing('cancel the finding edit', cancel_button)
        step('assert the finding editor closed', 'wait-until-absent', match=editor, timeout=5)

        press_self_replacing('reopen the finding editor', edit_button)
        step('assert cancel restored the comment', 'assert-value', match=editor, text=original_comment)
        press_self_replacing('save the unchanged comment', save_button)
        step('assert the editor closed after save', 'wait-until-absent', match=editor, timeout=5)

        press_self_replacing('open the delete confirmation', delete_button)
        step('assert the delete confirmation', 'wait-for', match={'role': 'AXButton', 'label': 'Cancel'}, timeout=5)
        delete_shot = OUT / 'review-finding-delete-prompt.png'
        step('capture the delete confirmation', 'screenshot', path=str(delete_shot)); report['artifacts'].append(str(delete_shot))
        press_self_replacing('dismiss the delete confirmation', {'role': 'AXButton', 'label': 'Cancel'})
        step('assert the finding survived the prompt', 'wait-for', match=edit_button, timeout=5)

    def assert_diff_window_actions():
        """The diff must offer the same finding actions as the list: edit, delete, investigate."""
        elements = driver.call('tree', window='diff')['matches']
        inline_edit = [e for e in elements if e['role'] == 'AXButton' and e['identifier'].startswith('recommendation-edit-')]
        inline_delete = [e for e in elements if e['role'] == 'AXButton' and e['identifier'].startswith('recommendation-delete-')]
        investigate = [e for e in elements if e['role'] == 'AXButton' and e['label'].startswith('Investigate')]

        if not inline_edit and not investigate:
            report['steps'].append({
                'name': 'diff window finding actions',
                'status': 'skipped',
                'reason': 'no unposted inline finding is visible in the diff for this review',
            })
            report.setdefault('skipped', []).append('diff window finding actions')
            save()
            return

        missing = []
        if not inline_edit: missing.append('Edit')
        if not inline_delete: missing.append('Delete')
        if not investigate: missing.append('Investigate')
        if missing:
            raise RuntimeError('diff tab finding is missing ' + ', '.join(missing) + '; the list and the diff are out of step')

        report['steps'].append({
            'name': 'diff window finding actions',
            'status': 'passed',
            'observed': {'edit': len(inline_edit), 'delete': len(inline_delete), 'investigate': len(investigate)},
        })
        save()

        # Presence is not parity: drive the diff's editor the way the list's is driven.
        finding_id = inline_edit[0]['identifier'][len('recommendation-edit-'):]
        editor = {'identifier': 'recommendation-editor-' + finding_id}
        press_self_replacing('open the diff finding editor', {'role': 'AXButton', 'identifier': 'recommendation-edit-' + finding_id}, window='diff')
        opened = step('assert the diff editor is present', 'wait-for', match=editor, timeout=5, window='diff')
        original = opened['matches'][0]['value']
        step('type into the diff editor', 'enter-text', match=editor, text='ui-tour-diff-edit-9e1a728b', window='diff')
        step('assert the diff editor took the text', 'assert-value', match=editor, text='ui-tour-diff-edit-9e1a728b', window='diff')
        press_self_replacing('cancel the diff edit', {'role': 'AXButton', 'identifier': 'recommendation-cancel-' + finding_id}, window='diff')
        step('assert the diff editor closed', 'wait-until-absent', match=editor, timeout=5, window='diff')
        press_self_replacing('reopen the diff finding editor', {'role': 'AXButton', 'identifier': 'recommendation-edit-' + finding_id}, window='diff')
        step('assert the diff edit was discarded', 'assert-value', match=editor, text=original, window='diff')
        press_self_replacing('leave the diff editor', {'role': 'AXButton', 'identifier': 'recommendation-cancel-' + finding_id}, window='diff')
        step('assert the diff editor closed again', 'wait-until-absent', match=editor, timeout=5, window='diff')

    def check_verdict_actions():
        """Read named actions without invoking a posting action or opening a tracking menu."""
        control = {'role': 'AXButton', 'identifier': 'post-verdict-comment'}
        deadline = time.monotonic() + 8
        approval_value = None
        while time.monotonic() < deadline:
            elements = driver.call('tree')['matches']
            button = next((e for e in elements if e.get('identifier') == control['identifier']), None)
            approval_value = button.get('value') if button else None
            if approval_value in ('Approve available', 'Approve unavailable'):
                break
            time.sleep(0.25)
        if approval_value not in ('Approve available', 'Approve unavailable'):
            raise RuntimeError(f'verdict accessibility state did not settle: {approval_value!r}')

        try:
            driver.call('perform-action', match=control, text='ui-tour-no-such-verdict')
        except RuntimeError as error:
            listed = str(error).split('; has ', 1)[-1]
            offered = {
                name for name in ('Post with Approve', 'Post with Request changes')
                if name in listed
            }
        else:
            raise RuntimeError('verdict action enumeration unexpectedly performed an action')

        expected = {'Post with Request changes'}
        if approval_value == 'Approve available':
            expected.add('Post with Approve')
        if offered != expected:
            raise RuntimeError(
                f'verdict actions for {approval_value}: expected {sorted(expected)}, found {sorted(offered)}'
            )
        report['steps'].append({
            'name': 'post control exposes the allowed verdict actions',
            'status': 'passed',
            'observed': {'approval': approval_value, 'actions': sorted(offered)},
        })
        save()

    def check_two_accounts():
        """Open a review from each gh account and prove both diffs load.

        gh runs everything as one account, so with two accounts one repository is always
        invisible to the active one. This is the check that the app routes by owner instead:
        whichever account is active, both of these must fetch.

        The routing map comes from the Health pane, which names the account each repository will
        use. Skipped when only one account is in play, since then there is nothing to prove.
        """
        # This row arrives last: building the routing map costs a token and an organisation
        # query per account, so it lands well after the first health row appears.
        routing = []
        for attempt in range(40):
            routing = [
                (e['label'] or '').split(' — ', 2)[-1]
                for e in driver.call('tree', window='settings')['matches']
                if e['identifier'] == 'health-check-repositoryRouting' and '→' in (e['label'] or '')
            ]
            if routing:
                break
            time.sleep(0.5)
        if not routing:
            report['steps'].append({
                'name': 'two accounts coverage',
                'status': 'skipped',
                'reason': 'the Health pane reported no repository routing',
            })
            report.setdefault('skipped', []).append('two accounts coverage')
            save()
            return None

        by_account = {}
        for pair in routing[0].split(', '):
            if '→' not in pair:
                continue
            repo, account = (part.strip() for part in pair.split('→', 1))
            account = account.replace(' (pinned)', '')
            by_account.setdefault(account, []).append(repo)

        if len(by_account) < 2:
            report['steps'].append({
                'name': 'two accounts coverage',
                'status': 'skipped',
                'reason': f'only one account is in play: {list(by_account)}',
            })
            report.setdefault('skipped', []).append('two accounts coverage')
            save()
            return None

        report['steps'].append({
            'name': 'two accounts are in play',
            'status': 'passed',
            'observed': {account: repos for account, repos in by_account.items()},
        })
        save()
        return by_account

    def check_review_loads(candidate_repos, account):
        """Open the newest review of one of this account's repositories and require its diff.

        Any of them will do: the point is that a repository only this account can see is
        fetched, not which one.
        """
        # These rows carry their text as the accessibility value, as the rest of this phase does.
        rows, repo_path = [], None
        elements = driver.call('tree')['matches']
        for candidate in candidate_repos:
            rows = [
                e['value'] for e in elements
                if e['role'] == 'AXStaticText' and e['value'].startswith('Open reviewed pull request #')
                and e['value'].endswith(' in ' + candidate)
            ]
            if rows:
                repo_path = candidate
                break
        if not rows:
            report['steps'].append({
                'name': f'review loads for {account}',
                'status': 'skipped',
                'reason': f'no reviewed pull request for any of {candidate_repos}',
            })
            report.setdefault('skipped', []).append(f'review loads for {account}')
            save()
            return

        step(f'open a review owned by {account}', 'select', match={'role': 'AXStaticText', 'value': rows[0]})
        open_diff_window(f'open the diff for {account}')

        loaded = []
        for attempt in range(40):
            elements = driver.call('tree', window='diff')['matches']
            loaded = [e for e in elements if e['role'] == 'AXRadioButton' and e['label'] == 'Unified']
            if loaded:
                break
            unavailable = [e['value'] for e in elements
                           if e['role'] == 'AXStaticText' and 'does not exist for' in (e['value'] or '')]
            if unavailable:
                raise RuntimeError(f'the diff for {repo_path} was fetched by the wrong account: {unavailable[0][:160]}')
            time.sleep(0.5)
        if not loaded:
            raise RuntimeError(f'the diff for {repo_path} never arrived, and the window gave no reason')

        report['steps'].append({
            'name': f'review loads for {account}',
            'status': 'passed',
            'observed': {'repository': repo_path},
        })
        save()
        close_diff_window(f'close the diff for {account}')

    def check_fate_badge():
        """A reviewed PR's fate badge, when GitHub has answered, carries `reviewed-fate-<id>`.

        Background-safe: this only reads the ax tree, no keystrokes or focus needed. The
        refresher fetches asynchronously after the panel appears and only for PRs due a check, so
        a badge may not exist yet (or at all, in an app with no reviewed PRs left open on GitHub);
        skip gracefully rather than fail the tour over data this run does not control.
        """
        badges = []
        for attempt in range(6):
            elements = driver.call('tree')['matches']
            badges = [e for e in elements if (e.get('identifier') or '').startswith('reviewed-fate-')]
            if badges:
                break
            time.sleep(1)
        if not badges:
            report['steps'].append({
                'name': 'reviewed fate badge',
                'status': 'skipped',
                'reason': 'no reviewed PR in this list has a fetched fate yet',
            })
            report.setdefault('skipped', []).append('reviewed fate badge')
            save()
            return
        report['steps'].append({
            'name': 'reviewed fate badge',
            'status': 'passed',
            'observed': {'identifier': badges[0]['identifier'], 'value': badges[0].get('value')},
        })
        save()

    def check_reviewed_fate_filter():
        """The reviewed list has one stable, independently addressable segment per fate."""
        row_prefix = 'Open reviewed pull request #'

        def row_labels():
            return [
                e.get('value') or '' for e in driver.call('tree')['matches']
                if e.get('role') == 'AXStaticText' and (e.get('value') or '').startswith(row_prefix)
            ]

        deadline = time.monotonic() + 12
        baseline = row_labels()
        stable_reads = 0
        previous_count = None
        while time.monotonic() < deadline and stable_reads < 4:
            current = row_labels()
            if current and len(current) == previous_count:
                stable_reads += 1
            else:
                stable_reads = 0
            previous_count = len(current)
            baseline = current
            time.sleep(0.25)
        if not baseline:
            raise RuntimeError('reviewed fate filter: no reviewed rows were available to filter')

        step('show only merged reviewed PRs', 'click', match={
            'identifier': 'reviewed-fate-filter-segment-Merged',
        })
        deadline = time.monotonic() + 6
        merged_rows = []
        empty_state = False
        while time.monotonic() < deadline:
            elements = driver.call('tree')['matches']
            merged_rows = [
                e.get('value') or '' for e in elements
                if e.get('role') == 'AXStaticText' and (e.get('value') or '').startswith(row_prefix)
            ]
            empty_state = any(
                e.get('role') == 'AXStaticText' and (e.get('value') or '') == 'No Matching Reviews'
                for e in elements
            )
            if empty_state or (merged_rows and all(reviewed_row_has_fate(label, 'Merged') for label in merged_rows)):
                break
            time.sleep(0.25)
        if not empty_state and (
            not merged_rows or not all(reviewed_row_has_fate(label, 'Merged') for label in merged_rows)
        ):
            raise RuntimeError('reviewed fate filter: visible rows were not all Merged')
        report['steps'].append({
            'name': 'reviewed fate filter shows only merged PRs',
            'status': 'passed',
            'observed': {'empty_state': empty_state, 'rows': merged_rows},
        })
        save()

        step('show reviewed PRs in every fate', 'click', match={
            'identifier': 'reviewed-fate-filter-segment-All',
        })
        step('assert All fate filter is selected', 'wait-for', match={
            'identifier': 'reviewed-fate-filter-segment-All', 'value': 'Selected'
        }, timeout=5)
        restored = row_labels()
        deadline = time.monotonic() + 6
        while not restored and time.monotonic() < deadline:
            time.sleep(0.25)
            restored = row_labels()
        if not restored:
            raise RuntimeError('reviewed fate filter: All left no visible rows')
        report['steps'].append({
            'name': 'reviewed fate filter returns to All',
            'status': 'passed',
            'observed': {'rows_before': len(baseline), 'rows_after': len(restored)},
        })
        save()

    def check_review_detail(conversation_only=False, diff_only=False, comments_only=False):
        # The list repopulates a beat after the search filter is cleared, so read it a few times
        # before giving up. A single empty read used to end the whole tour.
        review_rows = []
        for attempt in range(10):
            elements = driver.call('tree')['matches']
            review_rows = [e['value'] for e in elements if e['role'] == 'AXStaticText' and e['value'].startswith('Open reviewed pull request #')]
            if review_rows:
                break
            time.sleep(0.5)
        if not review_rows:
            raise RuntimeError('review detail: no reviewed PR row is available after 5 seconds')
        def conversation_weight(label):
            match = re.search(r', (\d+) conversation comments(?:,|$)', label)
            return int(match.group(1)) if match else -1
        review_row = max(review_rows, key=conversation_weight)
        step('open reviewed PR with the largest captured conversation', 'select', match={
            'role': 'AXStaticText', 'value': review_row
        })
        detail_titles = []
        for attempt in range(20):
            elements = driver.call('tree')['matches']
            detail_titles = [e['value'] for e in elements if e['role'] == 'AXStaticText' and (
                e['value'].startswith('#') or e['value'].startswith('Pull request ')
            )]
            if detail_titles:
                break
            time.sleep(0.25)
        if not detail_titles:
            raise RuntimeError('review detail: title was not shown after opening a reviewed PR')
        detail_title = detail_titles[0]
        # Since #139 the findings are the whole review screen; the diff, its discussion and its
        # verification history open in their own window.
        step('assert the review offers its diff window', 'wait-for', match=OPEN_DIFF, timeout=10)
        if diff_window_is_open():
            raise RuntimeError('review detail: a diff window was already open before the tour opened one')

        # The written review is one row above the findings that opens a sheet.
        step('open saved review notes', 'click', match={'identifier': 'review-notes-toggle'})
        step('wait for review notes sheet', 'wait-for', match={'identifier': 'review-notes-content'}, timeout=5)
        note_values = [e.get('value') or e.get('label') or '' for e in driver.call('tree')['matches']]
        if any('reading additional input from stdin' in value.lower() for value in note_values):
            raise RuntimeError('review notes contain provider stdin progress text')
        report['steps'].append({
            'name': 'review notes exclude provider progress',
            'status': 'passed',
            'observed': {'provider_progress_visible': False},
        })
        save()
        step('close review notes sheet', 'click', match={'role': 'AXButton', 'label': 'Done'})
        step('assert the review notes sheet closed', 'wait-until-absent', match={'identifier': 'review-notes-content'}, timeout=5)

        # The discussion is the diff window's second inspector tab. Inline threads stay beside
        # findings in the diff; this tab keeps general discussion, review summaries and the
        # newer-activity lane.
        open_diff_window('open the review diff window')
        step('wait for the diff inspector', 'wait-for', match={'identifier': 'diff-inspector-tabs'}, timeout=10, window='diff')
        step('open review discussion', 'click', match={'role': 'AXRadioButton', 'label': 'Discussion'}, window='diff')
        conversation_state = None
        accepted_states = ('Conversation at review time', 'Current GitHub conversation', 'Conversation Unavailable', 'No Conversation')
        for attempt in range(40):
            elements = driver.call('tree', window='diff')['matches']
            values = {e.get('value') or e.get('label') or '' for e in elements}
            conversation_state = next((state for state in accepted_states if state in values), None)
            if conversation_state:
                break
            time.sleep(0.5)
        if not conversation_state:
            raise RuntimeError('review conversation never reached a named loaded, empty or failure state')
        thread_ids = set()
        if comments_only:
            elements = driver.call('tree', window='diff')['matches']
            # Resolved threads sit in a collapsed group; its disclosure triangle opens it, as
            # pressing the group itself does not.
            archive = next((
                e for e in elements
                if e['role'] == 'AXDisclosureTriangle' and (e.get('label') or '').startswith('Resolved & outdated')
            ), None)
            if archive:
                if archive.get('value') != '1':
                    step('expand resolved and outdated conversation archive', 'click', match={
                        'role': 'AXDisclosureTriangle', 'label': archive['label']
                    }, window='diff')
                step('resolved and outdated archive expanded', 'wait-for', match={
                    'role': 'AXDisclosureTriangle', 'label': archive['label'], 'value': '1'
                }, timeout=5, window='diff')
                elements = driver.call('tree', window='diff')['matches']
            comment_rows = [e for e in elements if (e.get('identifier') or '').startswith('comment-')]
            thread_rows = [e for e in elements if (e.get('identifier') or '').startswith('conversation-thread-')]
            if not thread_rows or not comment_rows:
                raise RuntimeError('comments phase requires a reviewed PR with captured discussion threads')
            bot_rows = [e for e in comment_rows if 'bot ' in (e.get('label') or '').lower()]
            human_rows = [e for e in comment_rows if 'bot ' not in (e.get('label') or '').lower()]
            if not bot_rows or not human_rows:
                raise RuntimeError('comments phase requires both bot and human comments in the captured fixture')
            bots_filter = {'role': 'AXButton', 'label': 'Bots'}
            step('hide bot comments from the conversation', 'click', match=bots_filter, window='diff')
            step('assert bot comments are filtered out', 'wait-until-absent', match={
                'identifier': bot_rows[0]['identifier']
            }, timeout=5, window='diff')
            step('assert human comments remain visible', 'assert-present', match={
                'identifier': human_rows[0]['identifier']
            }, window='diff')
            step('restore bot comments in the conversation', 'click', match=bots_filter, window='diff')
            step('assert bot comments return', 'wait-for', match={
                'identifier': bot_rows[0]['identifier']
            }, timeout=5, window='diff')
            # A thread card exposes no state of its own; each comment's label names it.
            resolved_rows = [e for e in comment_rows if ', resolved, ' in (e.get('label') or '').lower()]
            if resolved_rows:
                report['steps'].append({'name': 'resolved conversation thread is available', 'status': 'passed'})
            else:
                report['steps'].append({
                    'name': 'resolved conversation thread coverage', 'status': 'skipped',
                    'reason': 'the current captured conversation has no resolved thread',
                })
                report.setdefault('skipped', []).append('resolved conversation thread coverage')
                save()
            thread_ids = {e['identifier'].removeprefix('conversation-thread-') for e in thread_rows}
            discussion_counts = [
                int(match.group(1)) for e in elements
                if (match := re.search(r'Discussion \((\d+)\)', e.get('label') or ''))
            ]
            if discussion_counts and max(discussion_counts) < len(thread_ids):
                raise RuntimeError('conversation surface reports fewer comments than the captured thread count')
        report['steps'].append({
            'name': 'review conversation has explicit provenance',
            'status': 'passed',
            'observed': {'state': conversation_state},
        })
        save()
        conversation_shot = OUT / 'review-conversation.png'
        step('capture review conversation', 'screenshot', path=str(conversation_shot), window='diff'); report['artifacts'].append(str(conversation_shot))
        try:
            step('scroll the loaded review conversation', 'scroll', match={'identifier': 'review-conversation-scroll'}, window='diff')
        except RuntimeError as error:
            if 'scroll area has no scrollbar' not in str(error):
                raise
            # A small captured conversation can fit at large window sizes. Rendering and the CPU
            # assertion still cover the regression; absence of overflow is not an app failure.
            report['steps'][-1] = {
                'name': 'scroll the loaded review conversation',
                'status': 'skipped',
                'reason': 'the largest available conversation fits without scrolling',
            }
            report.setdefault('skipped', []).append('review conversation scroll')
            save()
        step('discussion remains responsive after layout', 'assert-present', match={
            'identifier': 'diff-inspector-tabs'
        }, window='diff')

        # A SwiftUI layout cycle can keep answering one accessibility request while spinning a
        # core immediately afterwards. Sample several settled readings so a transient render is
        # allowed but the sustained 99% CPU regression that motivated this check fails loudly.
        time.sleep(1)
        cpu_samples = []
        for _ in range(3):
            output = subprocess.run(
                ['ps', '-p', str(app_pid), '-o', '%cpu='], capture_output=True, text=True, check=True
            ).stdout.strip()
            cpu_samples.append(float(output or 0))
            time.sleep(0.75)
        if all(value >= 85 for value in cpu_samples):
            raise RuntimeError(f'review conversation left Verdi in a sustained layout spin: CPU samples {cpu_samples}')
        report['steps'].append({
            'name': 'review conversation settles after layout',
            'status': 'passed',
            'observed': {'cpu_percent': cpu_samples},
        })
        save()
        if comments_only:
            step('wait for the reviewed diff', 'wait-for', match={'identifier': 'review-diff-scroll'}, timeout=25, window='diff')
            requested_external = False
            external_rows = []
            for attempt in range(40):
                elements = driver.call('tree', window='diff')['matches']
                external_rows = [e for e in elements if is_external_thread_row(e)]
                if external_rows:
                    break
                menu = next((e for e in elements if e.get('identifier') == 'review.diff.external-comments-menu'), None)
                if menu and not requested_external:
                    requested_external = True
                    step('open external thread controls', 'click', match={'identifier': 'review.diff.external-comments-menu'}, window='diff')
                    step('show external review comments', 'click', match={'identifier': 'review.diff.external-comments-toggle'}, window='diff')
                    elements = driver.call('tree', window='diff')['matches']
                    external_rows = [e for e in elements if is_external_thread_row(e)]
                    if external_rows:
                        break
                time.sleep(0.5)
            if not external_rows:
                report['steps'].append({
                    'name': 'line-addressable external thread coverage', 'status': 'skipped',
                    'reason': 'the current captured review has no line-addressable external threads',
                })
                report.setdefault('skipped', []).append('line-addressable external thread coverage')
                save()
                close_diff_window()
                return
            diff_thread_ids = {
                e['identifier'].removeprefix('diff-external-thread-') for e in external_rows
            }
            if not diff_thread_ids.issubset(thread_ids):
                missing = sorted(diff_thread_ids - thread_ids)
                raise RuntimeError(f'a line-addressable diff thread is missing from the conversation list: {missing[:4]} not in {sorted(thread_ids)[:6]}')
            bot_diff_rows = [e for e in external_rows if 'bot' in (e.get('label') or '').lower()]
            if not bot_diff_rows:
                raise RuntimeError('no bot thread appears on its own line in the diff')
            resolved_controls = [
                e for e in elements
                if (e.get('identifier') or '').startswith('diff-external-thread-toggle-')
                and e.get('value') == 'Resolved, Collapsed'
            ]
            if resolved_controls:
                resolved_control = {'identifier': resolved_controls[0]['identifier']}
                step('expand resolved thread in the diff', 'click', match=resolved_control, window='diff')
                step('assert resolved thread content expands', 'wait-for', match={
                    **resolved_control, 'value': 'Resolved, Expanded'
                }, timeout=5, window='diff')
                expanded_comment = next((
                    e for e in driver.call('tree', window='diff')['matches']
                    if (e.get('identifier') or '').startswith('diff-external-comment-')
                ), None)
                if not expanded_comment:
                    raise RuntimeError('expanded resolved thread did not expose any comment content')
            else:
                report['steps'].append({
                    'name': 'resolved diff thread coverage', 'status': 'skipped',
                    'reason': 'the current captured diff has no resolved external thread',
                })
                report.setdefault('skipped', []).append('resolved diff thread coverage')
                save()
            bot_thread = next((e for e in thread_rows if 'bot' in (e.get('label') or '').lower()), None)
            if not bot_thread:
                raise RuntimeError('bot comment is not associated with a conversation thread card')
            conversation_thread_id = bot_thread['identifier'].removeprefix('conversation-thread-')
            # The badge is inside the thread's toggle button, which reads its text but hides
            # the badge's own identifier from accessibility.
            toggle = next((
                e for e in driver.call('tree', window='diff')['matches']
                if e.get('identifier') == f'diff-external-thread-toggle-{conversation_thread_id}'
            ), None)
            if not toggle or ', Bot,' not in (toggle.get('label') or ''):
                raise RuntimeError('bot thread in the diff does not carry its Bot source badge: ' + str(toggle and toggle.get('label')))
            report['steps'].append({'name': 'assert bot thread has its Bot source badge', 'status': 'passed',
                                    'observed': {'label': toggle['label'][:80]}})
            save()
            target_external_row = next((
                e for e in external_rows
                if e.get('identifier') == f'diff-external-thread-{conversation_thread_id}'
            ), None)
            if not target_external_row:
                raise RuntimeError('bot thread is not anchored to a row in the diff')
            location = re.search(r'at (.+?):(\d+) by ', bot_thread.get('label') or '')
            if not location or f'in {location.group(1)}' not in (target_external_row.get('label') or '') \
                    or f'at line {location.group(2)}' not in (target_external_row.get('label') or ''):
                raise RuntimeError('diff bot comment is not exposed at the captured file and line')
            step('open a captured review thread in the diff by named action', 'perform-action', match={
                'identifier': f'conversation-thread-{conversation_thread_id}'
            }, text='Open in diff', window='diff')
            step('assert the external thread landed on its file line', 'wait-for', match={
                'identifier': f'diff-external-thread-{conversation_thread_id}',
                'label': target_external_row['label'],
            }, timeout=10, window='diff')
            close_diff_window()
            return
        step('return to the findings inspector', 'click', match={'role': 'AXRadioButton', 'label': 'Findings'}, window='diff')
        if conversation_only:
            close_diff_window()
            return
        if diff_only:
            step('wait for diff layout controls', 'wait-for', match={
                'role': 'AXRadioButton', 'label': 'Unified'
            }, timeout=25, window='diff')
            current_elements = driver.call('tree', window='diff')['matches']
            if any(e.get('identifier') == 'review-diff-range' for e in current_elements):
                step('select Since review', 'click', match={
                    'role': 'AXRadioButton', 'identifier': 'review-diff-range-since-review'
                }, window='diff')
                summary = None
                for _ in range(30):
                    values = [e.get('value') or e.get('label') or '' for e in driver.call('tree', window='diff')['matches']]
                    summary = next((value for value in values if value.startswith('Changes from reviewed commit ')), None)
                    if summary and 'current PR head loading' not in summary:
                        break
                    time.sleep(0.25)
                unavailable = next((value for value in values if value.startswith('GitHub couldn’t provide the since-review comparison')), None)
                if args.fixture and unavailable and summary and summary.startswith('Changes from reviewed commit '):
                    # The offline seed has no GitHub comparison, so the delta itself cannot load.
                    # The app must still name the saved commit and say why there is no delta.
                    report['steps'].append({
                        'name': 'since-review delta with fixture data',
                        'status': 'skipped',
                        'reason': 'the offline seed has no GitHub comparison; the app named the saved commit and explained: ' + unavailable[:80],
                    })
                    report.setdefault('skipped', []).append('since-review delta with fixture data')
                elif not summary or ' to current PR head ' not in summary or 'loading…' in summary:
                    seen = [value[:120] for value in values if 'review' in value.lower() or 'commit' in value.lower()][:6]
                    raise RuntimeError(f'Since review did not identify both the saved commit and current PR head; saw {seen}')
                else:
                    report['steps'].append({
                        'name': 'Since review identifies the compared commits',
                        'status': 'passed',
                        'observed': {'summary': summary},
                    })
                save()
                step('return to the full PR diff', 'click', match={
                    'role': 'AXRadioButton', 'identifier': 'review-diff-range-full'
                }, window='diff')
                step('assert the full diff layout remains available', 'wait-for', match={
                    'role': 'AXRadioButton', 'label': 'Unified'
                }, timeout=10, window='diff')
            else:
                step('explain review without a saved commit', 'assert-present', match={
                    'identifier': 'review-diff-no-saved-commit'
                }, window='diff')
            step('scroll the loaded review diff', 'scroll', match={'identifier': 'review-diff-scroll'}, window='diff')
            step('diff remains responsive after scrolling', 'assert-present', match={
                'role': 'AXRadioButton', 'label': 'Unified'
            }, window='diff')
            time.sleep(1)
            diff_cpu_samples = []
            for _ in range(3):
                output = subprocess.run(
                    ['ps', '-p', str(app_pid), '-o', '%cpu='], capture_output=True, text=True, check=True
                ).stdout.strip()
                diff_cpu_samples.append(float(output or 0))
                time.sleep(0.75)
            if all(value >= 85 for value in diff_cpu_samples):
                raise RuntimeError(f'review diff left Verdi in a sustained layout spin: CPU samples {diff_cpu_samples}')
            report['steps'].append({
                'name': 'review diff settles after scrolling',
                'status': 'passed',
                'observed': {'cpu_percent': diff_cpu_samples},
            })
            save()
            close_diff_window()
            return

        if args.fixture:
            step('open recorded verification history', 'click', match={'identifier': 'verification-history'}, window='diff')
            step('latest recorded verification is available', 'wait-for', match={
                'role': 'AXStaticText', 'value': 'Fixture verifier 7'
            }, timeout=5, window='diff')
            elements = driver.call('tree', window='diff')['matches']
            details = next(e for e in elements if (e.get('identifier') or '').startswith('verification-run-details-'))
            step('open recorded bundle details', 'click', match={'identifier': details['identifier']}, window='diff')
            step('expand saved verification verdicts', 'click', match={
                'role': 'AXDisclosureTriangle', 'label': 'Saved verdicts (3)'
            }, window='diff')
            step('saved verification verdicts expanded', 'wait-for', match={
                'role': 'AXDisclosureTriangle', 'label': 'Saved verdicts (3)', 'value': '1'
            }, timeout=5, window='diff')
            step('scroll long recorded verification evidence', 'scroll', match={
                'role': 'AXScrollArea', 'identifier': 'sheet-scroll-content'
            }, window='diff')
            shot = OUT / 'verification-evidence-scrolled.png'
            step('capture recorded verification evidence', 'screenshot', path=str(shot), window='diff')
            report['artifacts'].append(str(shot))
            step('close recorded bundle details', 'click', match={
                'role': 'AXButton', 'identifier': 'verification-details-done'
            }, window='diff')
            step('scroll recorded verification history', 'scroll', match={
                'role': 'AXScrollArea', 'identifier': 'verification-history-scroll'
            }, window='diff')
            shot = OUT / 'verification-history-scrolled.png'
            step('capture recorded verification history', 'screenshot', path=str(shot), window='diff')
            report['artifacts'].append(str(shot))
            step('close recorded verification history', 'click', match={
                'role': 'AXButton', 'identifier': 'verification-history-done'
            }, window='diff')
        close_diff_window('close the diff before the findings checks')

        check_finding_navigation()
        check_finding_editing()

        step('scroll reviewed PR recommendations', 'scroll', match={'identifier': 'recommendations-scroll'})
        scrolled_shot = OUT / 'review-recommendations-scrolled.png'
        step('capture scrolled recommendations', 'screenshot', path=str(scrolled_shot)); report['artifacts'].append(str(scrolled_shot))

        for severity in ('High', 'Medium', 'Low'):
            matched = [e['label'] for e in driver.call('tree')['matches'] if e['role'] == 'AXButton' and e['label'].startswith(f'{severity} (')]
            if matched:
                step(f'filter recommendations: {severity}', 'click', match={'role': 'AXButton', 'label': matched[0]})
                step(f'assert recommendations filter: {severity}', 'wait-for', match={'role': 'AXButton', 'label': matched[0]}, timeout=5)
                break
        # The Reviewed PRs fate filter also has an "All" button. The recommendation filter is
        # the unlabeled segmented control; include its empty identifier so the two cannot collide.
        step('clear recommendations severity filter', 'click', match={
            'role': 'AXButton', 'label': 'All', 'identifier': ''
        })

        # The selection bar shows only while something is selected, so Clear is there only then.
        if any(e.get('identifier') == SELECTION_BAR['identifier'] for e in driver.call('tree')['matches']):
            step('clear the recommendation selection', 'click', match={'identifier': 'findings-clear-selection'})
        step('assert empty recommendation selection', 'wait-until-absent', match=SELECTION_BAR, timeout=5)

        selection_controls = [
            e for e in driver.call('tree')['matches']
            if e['role'] == 'AXButton'
            and e['identifier'].startswith('recommendation-selection-')
            and e['value'] == 'Not selected'
        ]
        if not selection_controls:
            raise RuntimeError('review detail: no unposted recommendation is available for selection')
        selection_control = selection_controls[0]
        selection_match = {'role': 'AXButton', 'identifier': selection_control['identifier']}
        step('select one recommendation', 'click', match=selection_match)
        step('assert one selected recommendation', 'wait-for', match={'role': 'AXButton', 'label': 'Post Selected (1)'}, timeout=5)
        check_verdict_actions()
        selected_shot = OUT / 'review-one-recommendation-selected.png'
        step('capture one selected recommendation', 'screenshot', path=str(selected_shot)); report['artifacts'].append(str(selected_shot))
        step('deselect the recommendation without posting', 'click', match=selection_match)
        step('assert recommendation selection restored', 'wait-until-absent', match=SELECTION_BAR, timeout=5)

        # Select all lives in the selection bar, so one selection opens the bar first.
        step('select one recommendation for select all', 'click', match=selection_match)
        step('assert the selection bar for select all', 'wait-for', match={'identifier': 'findings-select-all'}, timeout=5)
        step('select all recommendations', 'click', match={'identifier': 'findings-select-all'})
        selected_actions = []
        for attempt in range(10):
            selected_actions = [e['label'] for e in driver.call('tree')['matches'] if e['role'] == 'AXButton' and e['label'].startswith('Post Selected (')]
            if selected_actions and selected_actions != ['Post Selected (1)']:
                break
            time.sleep(0.25)
        if len(selection_controls) > 1 and (not selected_actions or selected_actions == ['Post Selected (1)']):
            raise RuntimeError(f'select all recommendations did not update the post count: {selected_actions}')
        report['steps'].append({'name': 'assert nonempty recommendation selection', 'status': 'passed', 'observed': {'label': selected_actions[0] if selected_actions else None}}); save()
        step('restore empty recommendation selection', 'click', match={'identifier': 'findings-clear-selection'})
        step('assert restored empty recommendation selection', 'wait-until-absent', match=SELECTION_BAR, timeout=5)

        # The diff used to render behind the list and stall scrolling elsewhere. It now lives only
        # in its own window, so nothing of it may be in the main window.
        step('assert the diff is not mounted behind the list', 'wait-until-absent', match={'role': 'AXRadioButton', 'label': 'Unified'}, timeout=5)

        diff_shot = OUT / 'review-diff.png'
        open_diff_window('open review diff')
        # The view-mode control exists only once a diff has loaded, so a fetch failure is not a
        # regression in the window: it means this review's repository answered 404, which is what
        # a repository fetched with the wrong gh account looks like. Distinguish the two.
        mounted = []
        for attempt in range(40):
            mounted = [
                e for e in driver.call('tree', window='diff')['matches']
                if e['role'] == 'AXRadioButton' and e['label'] == 'Unified'
            ]
            if mounted:
                break
            time.sleep(0.5)
        step('capture review diff', 'screenshot', path=str(diff_shot), window='diff'); report['artifacts'].append(str(diff_shot))
        if mounted:
            report['steps'].append({'name': 'the diff mounted its own controls', 'status': 'passed'})

            # Open the post confirmation for one fixture finding, resize it between its native
            # detents, then cancel. This proves the sheet responds without posting anything.
            elements = driver.call('tree', window='diff')['matches']
            postable = next((
                e for e in elements if e['role'] == 'AXButton' and e.get('label') == 'Select finding'
            ), None)
            if postable and any(e.get('identifier') == 'diff-post-selected' for e in elements):
                step('select finding for the posting sheet', 'click', match={'role': 'AXButton', 'label': 'Select finding'}, window='diff')
                step('open the posting confirmation', 'click', match={'identifier': 'diff-post-selected'}, window='diff')
                sheet_match = {'identifier': 'post-confirmation-sheet'}
                step('posting sheet opens at a useful size', 'wait-for', match=sheet_match, timeout=5, window='diff')
                before = driver.call('frame', match=sheet_match, window='diff')['value']
                before_height = float(before.split(',')[3])
                step('resize posting sheet with its drag indicator', 'drag-sheet', match=sheet_match, text='180', window='diff')
                after = driver.call('frame', match=sheet_match, window='diff')['value']
                after_height = float(after.split(',')[3])
                if after_height >= before_height - 20:
                    raise RuntimeError(f'post confirmation did not resize: {before} -> {after}')
                step('cancel the resized posting sheet', 'click', match={'identifier': 'cancel-post-selected'}, window='diff')
                step('assert the posting sheet closed', 'wait-until-absent', match=sheet_match, timeout=5, window='diff')
                step('deselect fixture finding after sheet test', 'click', match={'role': 'AXButton', 'label': 'Deselect finding'}, window='diff')
            else:
                report['steps'].append({
                    'name': 'posting sheet resize', 'status': 'skipped',
                    'reason': 'the selected review has no visible, unposted diff finding',
                })
                report.setdefault('skipped', []).append('posting sheet resize')
                save()

            # A saved review with line-addressable GitHub discussion exposes a separate persisted
            # layer. Data is intentionally not fabricated in the general tour, so reviews without
            # inline threads skip; when present, verify the layer can disappear and return without
            # touching Verdi findings.
            elements = driver.call('tree', window='diff')['matches']
            external_menu = next((
                e for e in elements
                if e.get('identifier') == 'review.diff.external-comments-menu'
            ), None)
            if external_menu:
                external_cards = [
                    e for e in elements
                    if is_external_thread_row(e)
                ]
                if not external_cards:
                    step('open external comment jump menu', 'click', match={
                        'identifier': 'review.diff.external-comments-menu'
                    }, window='diff')
                    step('show external diff comments', 'click', match={
                        'identifier': 'review.diff.external-comments-toggle'
                    }, window='diff')
                    for attempt in range(10):
                        external_cards = [
                            e for e in driver.call('tree', window='diff')['matches']
                            if is_external_thread_row(e)
                        ]
                        if external_cards:
                            break
                        time.sleep(0.5)
                if not external_cards:
                    report['steps'].append({
                        'name': 'external comments in reviewed diff', 'status': 'skipped',
                        'reason': 'the selected review has no line-addressable external threads',
                    })
                    report.setdefault('skipped', []).append('external comments in reviewed diff')
                    save()
                else:
                    external_card = external_cards[0]
                    external_card_match = {'identifier': external_card['identifier']}
                    if ' by ' not in (external_card.get('label') or ''):
                        raise RuntimeError('external diff comment does not expose its author: ' + str(external_card))
                    report['steps'].append({
                        'name': 'external comment appears in the diff with its author',
                        'status': 'passed',
                        'observed': {'label': external_card.get('label')},
                    })
                    step('open external comment jump menu for hiding', 'click', match={
                        'identifier': 'review.diff.external-comments-menu'
                    }, window='diff')
                    step('hide external diff comments', 'click', match={
                        'identifier': 'review.diff.external-comments-toggle'
                    }, window='diff')
                    step('assert external comments hide independently', 'wait-until-absent', match=external_card_match, timeout=5, window='diff')
                    step('open external comment jump menu for restoring', 'click', match={
                        'identifier': 'review.diff.external-comments-menu'
                    }, window='diff')
                    step('restore external diff comments', 'click', match={
                        'identifier': 'review.diff.external-comments-toggle'
                    }, window='diff')
                    step('assert external comments return', 'wait-for', match=external_card_match, timeout=5, window='diff')
            else:
                report['steps'].append({
                    'name': 'external comments in reviewed diff',
                    'status': 'skipped',
                    'reason': 'selected review has no line-addressable external threads',
                })
                report.setdefault('skipped', []).append('external comments in reviewed diff')
        else:
            failures = [
                e['value'] for e in driver.call('tree', window='diff')['matches']
                if e['role'] == 'AXStaticText' and ('error' in (e['value'] or '') or 'Not Found' in (e['value'] or ''))
            ]
            if not failures:
                raise RuntimeError('the diff window shows neither its view-mode control nor a reason')
            report['steps'].append({
                'name': 'the diff mounted its own controls',
                'status': 'skipped',
                'reason': 'the diff could not be fetched, and says so: ' + failures[0][:120],
            })
            report.setdefault('skipped', []).append('the diff mounted its own controls')
        save()
        assert_diff_window_actions()
        close_diff_window('close the review diff window')

        # The re-review actions carry their preset menus. Presence only: activating one
        # starts a real review and spends money.
        review_actions = [
            e['identifier'] for e in driver.call('tree')['matches']
            if e['identifier'].startswith('review-action-')
        ]
        if 'review-action-re-review' not in review_actions:
            raise RuntimeError('review detail has no re-review action menu; found ' + (', '.join(review_actions) or 'none'))
        report['steps'].append({
            'name': 'review actions offer their menus',
            'status': 'passed',
            'observed': {'actions': review_actions},
        })
        save()
        step('navigate back to reviewed list', 'click', match={'role': 'AXButton', 'label': 'Back'})
        step('assert back restored reviewed list', 'wait-for', match={'role': 'AXStaticText', 'value': 'Reviewed PRs'}, timeout=5)
        step('assert back removed review detail', 'wait-until-absent', match={'role': 'AXStaticText', 'value': detail_title}, timeout=5)
        step('navigate forward to reviewed detail', 'click', match={'role': 'AXButton', 'label': 'Forward'})
        step('assert forward restored review detail', 'wait-for', match={'role': 'AXStaticText', 'value': detail_title}, timeout=5)
    try:
        driver = Driver(app, attach=args.attach, background=args.background, launch_arguments=launch_arguments)
        report['session'] = step('session identity', 'session')['matches'][0]
        app_pid = int(report['session']['pid'])
        def sample_profile():
            while not profile_stop.is_set():
                sample = process_profile(app_pid)
                if sample:
                    profile_samples.append(sample)
                profile_stop.wait(1)
        profile_thread = threading.Thread(target=sample_profile, name='verdi-smoke-profile', daemon=True)
        profile_thread.start()
        report['mode'] = {
            'background': args.background,
            'pointer': not args.no_pointer,
            'phases': sorted(selected) or list(PHASES),
            # In the background the app is never fronted, so text is set on the field rather
            # than typed and navigation uses the named action rather than a mouse click. Every
            # check still runs; only how the input arrives differs.
            'input': 'accessibility only' if args.background else 'real keys and pointer',
        }
        save()
        # Before anything is opened: the menu has to exist from launch and do nothing until a
        # review's findings are on screen.
        if not selected:
            check_findings_menu_without_review()
        if wanted('settings'):
            step('open Settings', 'open-settings')
            step('wait Settings title', 'wait-for', match={'identifier': 'settings-pane-title'}, window='settings', timeout=5)
            step('assert General pane', 'assert-present', match={'identifier': 'settings-pane-general'}, window='settings')
            step('select General pane', 'select', match={'identifier': 'settings-pane-general'}, window='settings')
            step('assert General title', 'assert-value', match={'identifier': 'settings-pane-title'}, text='General', window='settings')
            if args.fixture:
                account_deadline = time.monotonic() + 5
                account_values = []
                while time.monotonic() < account_deadline:
                    account_values = [
                        str(value) for element in driver.call('tree', window='settings')['matches']
                        for value in (element.get('value'), element.get('label')) if value
                    ]
                    if any('fixture-account' in value for value in account_values):
                        break
                    time.sleep(0.1)
                if not any('fixture-account' in value for value in account_values):
                    raise RuntimeError('fixture General pane did not show its synthetic GitHub account')
                report['steps'].append({
                    'name': 'fixture Settings use synthetic GitHub identity',
                    'status': 'passed',
                    'observed': {'account_label': 'fixture-account'},
                })
                save()
            step('search Settings for palette', 'enter-text', match={'identifier': 'settings-search'}, text='palette', window='settings')
            step('assert Settings search keeps General result', 'assert-present', match={'identifier': 'settings-pane-general'}, window='settings')
            step('search Settings for effort', 'enter-text', match={'identifier': 'settings-search'}, text='effort', window='settings')
            step('assert Settings search keeps the Review pane', 'assert-present', match={'identifier': 'settings-pane-review'}, window='settings')
            step('search Settings for menu bar', 'enter-text', match={'identifier': 'settings-search'}, text='menu bar', window='settings')
            step('assert Settings search keeps the Watch pane', 'assert-present', match={'identifier': 'settings-pane-watch'}, window='settings')
            step('search Settings for dock badge', 'enter-text', match={'identifier': 'settings-search'}, text='dock badge', window='settings')
            step('assert Settings search keeps Watch for the Dock badge', 'assert-present', match={'identifier': 'settings-pane-watch'}, window='settings')
            step('clear Settings search', 'enter-text', match={'identifier': 'settings-search'}, text='', window='settings')
            for pane in ('repositories', 'review', 'watch', 'notes', 'health', 'insights', 'debug', 'about'):
                title = 'Notes & Findings' if pane == 'notes' else pane.title()
                step(f'open Settings {title}', 'select', match={'identifier': f'settings-pane-{pane}'}, window='settings')
                step(f'assert Settings {title}', 'assert-value', match={'identifier': 'settings-pane-title'}, text=title, window='settings')
                pane_shot = OUT / f'settings-{pane}.png'
                step(f'capture Settings {title}', 'screenshot', path=str(pane_shot), window='settings'); report['artifacts'].append(str(pane_shot))
                if pane == 'repositories':
                    check_repository_identity()
                if pane == 'review':
                    check_preset_controls()
                if pane == 'watch':
                    check_repository_team_scopes()
                    check_watcher_visibility_toggles()
                if pane == 'health':
                    check_health_checks()
                    accounts_in_play = check_two_accounts()
                if pane == 'about':
                    check_about_inventory()
            step('return Settings General', 'select', match={'identifier': 'settings-pane-general'}, window='settings')
            step('assert returned General', 'assert-value', match={'identifier': 'settings-pane-title'}, text='General', window='settings')
            step('close Settings', 'close-settings')
        if wanted('all-prs'):
            step('wait All PRs', 'wait-for', match={'identifier': 'sidebar-all-prs'}, timeout=5)
            # The toolbar is drawn over the columns; the first row must still start below it, or the
            # window cuts its own content whenever it is not full screen.
            toolbar = [int(v) for v in step('read toolbar frame', 'toolbar-frame')['value'].split(',')]
            row = [int(v) for v in step('read All PRs row frame', 'frame', match={'identifier': 'sidebar-all-prs'})['value'].split(',')]
            toolbar_bottom = toolbar[1] + toolbar[3]
            if row[1] < toolbar_bottom:
                raise RuntimeError(f'the All PRs row starts at y={row[1]}, under the toolbar that ends at y={toolbar_bottom}')
            report['steps'].append({'name': 'sidebar starts below the toolbar', 'status': 'passed', 'observed': {'toolbar_bottom': toolbar_bottom, 'row_top': row[1]}})
            save()
            step('select All PRs row', 'select', match={'identifier': 'sidebar-all-prs'})
            step('assert query controls toggle', 'wait-for', match={'identifier': 'query-controls-toggle', 'role': 'AXButton'}, timeout=5)
            step('wait for All PRs fetch to settle', 'wait-until-absent', match={'identifier': 'loading-status'}, timeout=15)
            shot = OUT / 'settings-to-all-prs.png'; step('capture All PRs', 'screenshot', path=str(shot)); report['artifacts'].append(str(shot))
            elements = driver.call('tree')['matches']
            semantic_values = ' '.join(str(e.get('value', '')) for e in elements)
            semantic_statuses = ('Open', 'Closed', 'Merged', 'In progress', 'On hold', 'Done', 'To do')
            observed_statuses = [label for label in semantic_statuses if label in semantic_values]
            if not observed_statuses:
                raise RuntimeError('status semantics: no normalized PR status badge was exposed')
            report['steps'].append({'name': 'assert normalized PR status badge', 'status': 'passed', 'observed': {'statuses': observed_statuses}}); save()
            if 'Needs you' in semantic_values:
                report['steps'].append({'name': 'assert Needs you semantic label', 'status': 'passed', 'observed': {'label': 'Needs you'}}); save()
            number_selectors = {}
            for element in elements:
                if element.get('role') != 'AXStaticText':
                    continue
                candidates = (element.get('value'), element.get('label'))
                for candidate in candidates:
                    match = re.fullmatch(r'(?:Pull request\s+)?#?(\d+)', str(candidate or '').strip())
                    if match:
                        number = f"#{match.group(1)}"
                        selector = {'role': 'AXStaticText'}
                        if element.get('identifier'):
                            selector['identifier'] = element['identifier']
                        elif element.get('label'):
                            selector['label'] = element['label']
                        else:
                            selector['value'] = element['value']
                        number_selectors.setdefault(number, selector)
                        break
            numbers = list(number_selectors)
            if not numbers:
                report['steps'].append({
                    'name': 'pull request filter coverage',
                    'status': 'skipped',
                    'reason': 'the All PRs accessibility tree exposed no PR-number labels',
                })
                report.setdefault('skipped', []).append('pull request filter coverage')
                save()
            number = numbers[0] if numbers else None
            # A filter is driven by SwiftUI's binding, which only real keystrokes reach, and
            # those need the front. Same limit as the list searches.
            if number is None:
                pass
            elif args.background:
                report['steps'].append({
                    'name': 'pull request filter coverage',
                    'status': 'skipped',
                    'reason': 'filtering needs real keystrokes, which need the front; run with --foreground',
                })
                report.setdefault('skipped', []).append('pull request filter coverage')
                save()
            else:
                step('filter by a loaded PR number', 'enter-text', match={'role': 'AXTextField', 'identifier': 'all-prs-search'}, text=number)
                step('assert string filter value', 'assert-value', match={'role': 'AXTextField', 'identifier': 'all-prs-search'}, text=number)
                step('assert matching PR remains', 'wait-for', match=number_selectors[number], timeout=5)
                for other in set(numbers) - {number}:
                    step(f'verify nonmatching PR {other} hidden', 'wait-until-absent', match=number_selectors[other], timeout=5)
                matching = OUT / 'all-prs-number-match.png'
                step('capture number match', 'screenshot', path=str(matching)); report['artifacts'].append(str(matching))
                step('clear string filter', 'click', match={'role': 'AXButton', 'identifier': 'all-prs-search-clear'})
                step('assert string filter cleared', 'assert-value', match={'role': 'AXTextField', 'identifier': 'all-prs-search'}, text='')
                step('enter unmatched search through keyboard', 'enter-text', match={'role': 'AXTextField', 'identifier': 'all-prs-search'}, text='ui-tour-no-match-9e1a728b')
                step('verify unmatched results state', 'wait-for', match={'role': 'AXStaticText', 'value': 'No Matching Results'}, timeout=5)
                unmatched = OUT / 'all-prs-no-match.png'
                step('capture unmatched results', 'screenshot', path=str(unmatched)); report['artifacts'].append(str(unmatched))
                step('click clear filter button', 'click', match={'role': 'AXButton', 'identifier': 'all-prs-search-clear'})
                step('verify unmatched state disappears', 'wait-until-absent', match={'role': 'AXStaticText', 'value': 'No Matching Results'}, timeout=5)
            step('collapse query controls', 'click', match={'identifier': 'query-controls-toggle'})
            step('verify collapsed controls', 'wait-for', match={'identifier': 'query-controls-toggle', 'label': 'Expand query controls'}, timeout=5)
            collapsed = OUT / 'all-prs-collapsed.png'
            step('capture collapsed controls', 'screenshot', path=str(collapsed)); report['artifacts'].append(str(collapsed))
            step('expand query controls', 'click', match={'identifier': 'query-controls-toggle'})
            step('verify expanded controls', 'wait-for', match={'identifier': 'query-controls-toggle', 'label': 'Collapse query controls'}, timeout=5)
            # The involvement control is a custom segmented control, so each segment is an AXButton
            # addressed by identifier. Assert on the section header rather than the team popover
            # button: that button only renders once GitHub teams have loaded.
            team_segment = {'role': 'AXButton', 'identifier': 'involvement-segment-Team'}
            needs_me_segment = {'role': 'AXButton', 'identifier': 'involvement-segment-Needs me'}
            step('select Team involvement', 'click', match=team_segment)
            step('assert Team involvement selected', 'wait-for', match={**team_segment, 'value': 'Selected'}, timeout=5)
            step('show team selector for Team involvement', 'wait-for', match={'role': 'AXStaticText', 'value': 'Team Review Request'}, timeout=5)
            step('restore Needs me involvement', 'click', match=needs_me_segment)
            step('assert Needs me involvement selected', 'wait-for', match={**needs_me_segment, 'value': 'Selected'}, timeout=5)
            step('hide team selector outside Team involvement', 'wait-until-absent', match={'role': 'AXStaticText', 'value': 'Team Review Request'}, timeout=5)
            if numbers:
                selection_toggle = {'role': 'AXButton', 'identifier': 'all-prs-selection-mode-toggle'}
                try:
                    step('enter batch selection mode', 'click', match=selection_toggle)
                except RuntimeError as error:
                    if 'selector matched 0 elements' not in str(error):
                        raise
                    reason = 'AXUIElement does not expose the custom selection button in this layout; the XCUITest suite covers entering, selecting all and exiting batch mode.'
                    failed_step = report['steps'][-1]
                    failed_step['status'] = 'skipped'
                    failed_step.pop('error', None)
                    failed_step['reason'] = reason
                    report.setdefault('skipped', []).append(f'batch selection mode: {reason}')
                    save()
                else:
                    selection_toggle_done = {'role': 'AXButton', 'label': 'Done'}
                    step('verify batch mode active', 'wait-for', match=selection_toggle_done, timeout=3)
                    selection_shot = OUT / 'all-prs-selection-mode.png'
                    step('capture batch selection mode', 'screenshot', path=str(selection_shot)); report['artifacts'].append(str(selection_shot))
                    step('leave batch selection mode', 'click', match=selection_toggle_done)
                    step('verify batch mode inactive', 'wait-for', match=selection_toggle, timeout=3)
            else:
                report['steps'].append({
                    'name': 'batch selection mode',
                    'status': 'skipped',
                    'reason': 'the All PRs query has no selectable PR rows',
                })
                report.setdefault('skipped', []).append('batch selection mode')
                save()
        if wanted('reviewed') or wanted('reviewed-conversation') or wanted('reviewed-diff') or wanted('comments'):
            step('open Reviewed PRs', 'select', match={'identifier': 'sidebar-reviewed-prs'})
            step('assert Reviewed PRs heading', 'wait-for', match={'role': 'AXStaticText', 'value': 'Reviewed PRs'}, timeout=5)
            step('show reviewed PRs in every fate', 'click', match={'identifier': 'reviewed-fate-filter-segment-All'})
            check_reviewed_fate_filter()
            reviewed_shot = OUT / 'reviewed-prs.png'; step('capture Reviewed PRs', 'screenshot', path=str(reviewed_shot)); report['artifacts'].append(str(reviewed_shot))
            if wanted('reviewed'):
                check_list_search('reviewed-prs', 'No Matching Reviews')
                check_fate_badge()
            check_review_detail(
                conversation_only=wanted('reviewed-conversation') and not wanted('reviewed') and not wanted('reviewed-diff'),
                diff_only=wanted('reviewed-diff') and not wanted('reviewed'),
                comments_only=wanted('comments') and not wanted('reviewed'),
            )

            # One review per account, so the routing is proved with two repositories that only
            # different accounts can see.
            if wanted('reviewed') and accounts_in_play:
                step('return to the reviewed list', 'select', match={'identifier': 'sidebar-reviewed-prs'})
                for account, repos in list(accounts_in_play.items())[:2]:
                    check_review_loads(repos, account)
                    step(f'back to the reviewed list after {account}', 'select', match={'identifier': 'sidebar-reviewed-prs'})
        if wanted('in-progress'):
            step('open In progress', 'select', match={'identifier': 'sidebar-reviews-in-progress'})
            step('assert In progress heading', 'wait-for', match={'identifier': 'in-progress-heading'}, timeout=10)
            progress_shot = OUT / 'in-progress.png'; step('capture In progress', 'screenshot', path=str(progress_shot)); report['artifacts'].append(str(progress_shot))
        if wanted('activity'):
            step('open Activity', 'select', match={'identifier': 'sidebar-activity'})
            step('assert Activity heading', 'wait-for', match={'identifier': 'activity-heading'}, timeout=10)
            activity_shot = OUT / 'activity.png'; step('capture Activity', 'screenshot', path=str(activity_shot)); report['artifacts'].append(str(activity_shot))
            check_list_search('activity', 'No Results for “ui-tour-no-match-9e1a728b”', empty_list_title='No activity yet')
            # Saved queries are the operator's own data, so this phase is optional: cover it when the
            # query is present and record it as skipped otherwise, rather than failing the whole tour.
        if wanted('saved-query'):
            saved_queries = [
                e for e in driver.call('tree')['matches']
                if e['role'] == 'AXStaticText' and e['identifier'].startswith('sidebar-query-')
            ]
            saved_query_present = bool(saved_queries)
            if saved_query_present:
                step('open saved query', 'select', match={'identifier': saved_queries[0]['identifier']})
                step('assert saved query controls', 'wait-for', match={'identifier': 'query-controls-toggle'}, timeout=10)
                step('wait saved query fetch to settle', 'wait-until-absent', match={'identifier': 'loading-status'}, timeout=15)
                saved_shot = OUT / 'saved-query.png'
                step('capture saved query', 'screenshot', path=str(saved_shot)); report['artifacts'].append(str(saved_shot))
            else:
                report['steps'].append({
                    'name': 'saved query coverage',
                    'status': 'skipped',
                    'reason': 'no saved query exists in this app data',
                })
                report.setdefault('skipped', []).append('saved query coverage')
                save()
        if wanted('reopen'):
            # Closing the last window must not strand the app behind its menu bar item: a reopen
            # request, which is what a Dock click or the menu bar's Open Verdi sends, has to
            # bring a main window back. Last, because the window it closes is the one every other
            # phase drives.
            step('close main window', 'close-window')
            gone = None
            for _ in range(20):
                gone = driver.call('window-count')['value']
                if gone == '0':
                    break
                time.sleep(0.25)
            if gone != '0':
                raise RuntimeError(f'the main window did not close; {gone} window(s) remain')
            report['steps'].append({'name': 'last window closes', 'status': 'passed', 'observed': {'windows': gone}})
            save()
            back = step('reopen brings a main window back', 'reopen', timeout=8)
            if back.get('value') != '1':
                raise RuntimeError(f"expected 1 window after reopen, got {back.get('value')!r}")
            step('reopened window is usable', 'wait-for', match={'identifier': 'sidebar-all-prs'}, timeout=5)
        if args.fixture:
            unexpected = unexpected_fixture_skips(report['steps'])
            if unexpected:
                raise RuntimeError('the fixture seed is deterministic, but these checks were skipped: ' + '; '.join(unexpected))
        report['status'] = 'passed'
    except Exception as error:
        report['error'] = str(error)
        if driver:
            try:
                failed_shot = OUT / 'failure-window.png'; driver.call('screenshot', path=str(failed_shot)); report['artifacts'].append(str(failed_shot))
            except Exception as screenshot_error: report['failure_screenshot_error'] = str(screenshot_error)
            try:
                dump = OUT / 'accessibility-tree.json'; dump.write_text(json.dumps(driver.call('tree', window='app'), indent=2)); report['artifacts'].append(str(dump))
            except Exception as dump_error: report['tree_error'] = str(dump_error)
    finally:
        # Accessibility tree walks and rapid navigation can keep a debug build busy for an
        # entire short phase. A hang is different: it stays busy after the driver stops.
        # Keep the workload samples and require measured recovery instead of interpreting
        # every five-second burst during active validation as a frozen app.
        idle_samples = []
        idle_recovered = False
        if app_pid:
            for _ in range(15):
                time.sleep(1)
                sample = process_profile(app_pid)
                if sample is None:
                    break
                idle_samples.append(sample)
                if len(idle_samples) >= 3 and all(s['cpu_percent'] < 20 for s in idle_samples[-3:]):
                    idle_recovered = True
                    break
        profile_stop.set()
        if profile_thread:
            profile_thread.join(timeout=3)
        if profile_samples:
            sustained_cpu = any(
                all(sample['cpu_percent'] >= 80 for sample in profile_samples[index:index + 6])
                for index in range(max(0, len(profile_samples) - 5))
            )
            profile = {
                'samples': profile_samples,
                'max_cpu_percent': max(sample['cpu_percent'] for sample in profile_samples),
                'max_resident_mb': max(sample['resident_mb'] for sample in profile_samples),
                'max_threads': max(sample['threads'] for sample in profile_samples),
                'sustained_cpu_over_80_percent': sustained_cpu,
                'idle_samples': idle_samples,
                'idle_recovered': idle_recovered,
            }
            report['profile'] = profile
            if (sustained_cpu and not idle_recovered) or profile['max_resident_mb'] > 500 or profile['max_threads'] > 50:
                report['profile_warning'] = (
                    'Review Verdi profiling thresholds: sustained CPU over 80% for 5 seconds without idle recovery, '
                    'resident memory over 500 MB, or more than 50 threads.'
                )
                report['status'] = 'failed'
        else:
            report['profile'] = {
                'status': 'unavailable',
                'reason': 'CPU, memory and thread metrics could not be read for the Verdi process.',
            }
            report['profile_warning'] = report['profile']['reason']
            report['status'] = 'failed'
        if driver:
            # Give the front back to whatever was being used before the run
            try:
                driver.call('release-focus')
            except Exception:
                pass
            try:
                stderr = driver.close()
                if stderr: report['stderr'] = stderr
            except Exception as close_error: report['cleanup_error'] = str(close_error)
        if report.get('cleanup_error'): report['status'] = 'failed'
        report['elapsed_seconds'] = round(time.monotonic() - started, 3)
        save()
        write_gallery(report, OUT)
        print(json.dumps(report, indent=2))
    return 0 if report['status'] == 'passed' else 1
if __name__ == '__main__': sys.exit(main())
