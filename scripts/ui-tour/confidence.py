#!/usr/bin/env python3
"""Exercise confidence explanations on an already-open review, without posting findings."""
import argparse
import json
from pathlib import Path
import time

from run import Driver, DEFAULT_APP, REVIEW_DIFF_TAB, conflict, process_profile, session_lock


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cycles', type=int, default=20)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    if args.cycles < 1:
        parser.error('--cycles must be positive')
    lock = session_lock()
    if conflict():
        raise SystemExit('Another build or UI test is running; finish it before this check.')
    args.output.parent.mkdir(parents=True, exist_ok=True)
    report = {'status': 'running', 'steps': [], 'profiles': []}
    driver = None

    def save():
        args.output.write_text(json.dumps(report, indent=2) + '\n')

    def tree():
        elements = driver.call('tree', window='app')['matches']
        if not elements:
            raise RuntimeError('The app stopped exposing its accessible UI')
        return elements

    def check_popover(expected):
        deadline = time.monotonic() + 5
        while True:
            elements = tree()
            count = sum(e['role'] == 'AXPopover' for e in elements)
            explanations = [e for e in elements if e.get('identifier') == 'recommendation-confidence-explanation']
            if (bool(explanations) if expected else count == 0):
                if expected and count != 1:
                    raise RuntimeError(f'Expected one popover, observed {count}')
                return
            if time.monotonic() >= deadline:
                raise RuntimeError(f'Confidence explanation presence should be {expected}')
            time.sleep(.1)

    def passed(name):
        report['steps'].append({'name': name, 'status': 'passed'})
        profile = process_profile(int(report['pid']))
        if profile:
            report['profiles'].append(profile)
        save()
        print('PASS:', name, flush=True)

    def visible_buttons():
        x, y, width, height = map(int, driver.call('frame', match={'identifier': 'recommendations-scroll'})['value'].split(','))
        buttons = [e['identifier'] for e in driver.call('tree')['matches']
                   if e['role'] == 'AXButton' and e['identifier'].startswith('recommendation-confidence-')]
        visible = []
        for identifier in buttons:
            bx, by, bw, bh = map(int, driver.call('frame', match={'identifier': identifier})['value'].split(','))
            if x <= bx + bw / 2 <= x + width and y <= by + bh / 2 <= y + height:
                visible.append(identifier)
        if not visible:
            raise RuntimeError('No confidence control is visible in the recommendation viewport')
        return visible

    try:
        driver = Driver(DEFAULT_APP, attach=True, background=False)
        report['pid'] = driver.call('session')['value']
        elements = driver.call('tree')['matches']
        buttons = [e['identifier'] for e in elements
                   if e['role'] == 'AXButton' and e['identifier'].startswith('recommendation-confidence-')]
        tabs = [e['label'] for e in elements
                if e['role'] == 'AXRadioButton' and e['label'].startswith('Recommendations')]
        if not buttons or len(tabs) != 1:
            raise RuntimeError('Open Recommendations on a reviewed PR with findings before running this check')
        primary = [e for e in elements if e['identifier'] == 'post-verdict-comment']
        if len(primary) != 1:
            raise RuntimeError(f'Expected one primary posting control, found {len(primary)}')
        passed('One primary posting control')
        for cycle in range(args.cycles):
            if cycle == args.cycles // 2 and args.cycles > 1:
                driver.call('scroll', match={'identifier': 'recommendations-scroll'})
            buttons = visible_buttons()
            match = {'role': 'AXButton', 'identifier': buttons[cycle % len(buttons)]}
            driver.call('click', match=match)
            check_popover(True)
            if cycle % 2:
                driver.call('press-key', text='escape')
            else:
                driver.call('click', match=match)
            check_popover(False)
            passed(f'Confidence cycle {cycle + 1}: open and dismiss')
        driver.call('click', match={'identifier': buttons[0], 'role': 'AXButton'})
        check_popover(True)
        driver.call('click', match=REVIEW_DIFF_TAB)
        check_popover(False)
        driver.call('wait-for', match={**REVIEW_DIFF_TAB, 'value': '1'}, timeout=5)
        passed('Leaving the finding closes its explanation')
        driver.call('click', match={'role': 'AXRadioButton', 'label': tabs[0]})
        buttons = visible_buttons()
        driver.call('wait-for', match={'identifier': buttons[0], 'role': 'AXButton'}, timeout=5)
        driver.call('click', match={'identifier': buttons[0], 'role': 'AXButton'})
        check_popover(True)
        driver.call('press-key', text='escape')
        check_popover(False)
        passed('Returning to Recommendations can open a fresh explanation')
        report['status'] = 'passed'
    except Exception as error:
        report['status'] = 'failed'
        # Control-flow errors only: do not copy review text or whole accessibility trees.
        report['error'] = str(error).split('matches:')[0][:250]
        print('FAIL:', report['error'], flush=True)
    finally:
        if driver:
            driver.close()
        save()
        lock.close()
    return 0 if report['status'] == 'passed' else 1


if __name__ == '__main__':
    raise SystemExit(main())
