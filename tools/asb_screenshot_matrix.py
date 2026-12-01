#!/usr/bin/env python3
"""Evaluate an owner-filled screenshot A/B matrix (CSV) without trusting a bare "saved".

usage: asb_screenshot_matrix.py <results.csv>      prints a verdict per row and an A/B summary
       asb_screenshot_matrix.py --template          prints the empty matrix to fill in

Columns (header row required):
  sdk           35 | 36 | 37
  arm           stock (no ASB) | asb_off (ASB, app not selected) | asb_on (ASB, app selected)
  content       fixture_clock | fixture_video | app_unrestricted | protected
  state         static | paused | playing
  capture       screenshot | thumbnail
  outcome       saved | denied | black_video_only | black_entire_image | error | unknown
  deny_notice   yes | no      (a "screenshot not allowed" notice was shown)
  frame_logged  frame the fixture logged for this capture (F number), empty if none
  frame_image   frame readable in the captured image, empty if none

Rules. "saved" counts as a current capture only when the image shows the logged frame
(paused/static: equal; playing: at most 2 frames apart); otherwise the row becomes
"stale_or_other_scene", never a success. For app_unrestricted rows, which have no frame
clock, "saved" stays "saved_unverified". "protected" rows are reported as unsupported and are
never counted for or against the fix. A/B: a cell regresses when asb_on is worse than stock,
or shows a deny notice that stock does not. Rows from SDK 37 are required.
Nothing is read from the device; the file holds only these columns.
"""
import csv
import sys

COLUMNS = ['sdk', 'arm', 'content', 'state', 'capture', 'outcome', 'deny_notice', 'frame_logged', 'frame_image']
VALUES = {
    'sdk': {'35', '36', '37'},
    'arm': {'stock', 'asb_off', 'asb_on'},
    'content': {'fixture_clock', 'fixture_video', 'app_unrestricted', 'protected'},
    'state': {'static', 'paused', 'playing'},
    'capture': {'screenshot', 'thumbnail'},
    'outcome': {'saved', 'denied', 'black_video_only', 'black_entire_image', 'error', 'unknown'},
    'deny_notice': {'yes', 'no'},
}
# Higher is better; used only to compare arms of the same cell.
RANK = {'saved_current': 6, 'saved_unverified': 5, 'black_video_only': 3, 'black_entire_image': 2,
        'denied': 1, 'stale_or_other_scene': 0, 'error': 0, 'unknown': 0}


def frame(value):
    v = value.strip().upper().lstrip('F')
    return int(v) if v.isdigit() else None


def verdict(row):
    if row['content'] == 'protected':
        return 'unsupported'
    out = row['outcome']
    if out != 'saved':
        return out
    if row['content'] == 'app_unrestricted':
        return 'saved_unverified'
    logged, seen = frame(row['frame_logged']), frame(row['frame_image'])
    if logged is None or seen is None:
        return 'stale_or_other_scene'
    allowed = 2 if row['state'] == 'playing' else 0
    return 'saved_current' if abs(logged - seen) <= allowed else 'stale_or_other_scene'


def load(path):
    with open(path, newline='', encoding='utf-8') as f:
        reader = csv.DictReader(f)
        if reader.fieldnames is None or [c.strip() for c in reader.fieldnames] != COLUMNS:
            raise ValueError('header must be exactly: ' + ','.join(COLUMNS))
        rows = []
        for n, raw in enumerate(reader, start=2):
            row = {k: (raw.get(k) or '').strip() for k in COLUMNS}
            for key, allowed in VALUES.items():
                if row[key] not in allowed:
                    raise ValueError('line %d: %s=%r is not one of %s' % (n, key, row[key], '/'.join(sorted(allowed))))
            for key in ('frame_logged', 'frame_image'):
                if row[key] and frame(row[key]) is None:
                    raise ValueError('line %d: %s=%r is not a frame number' % (n, key, row[key]))
            row['line'] = n
            rows.append(row)
    return rows


def evaluate(rows):
    lines, problems = [], []
    cells = {}
    for row in rows:
        v = verdict(row)
        row['verdict'] = v
        lines.append('line %d  sdk%s %-7s %-16s %-7s %-10s -> %s%s' % (
            row['line'], row['sdk'], row['arm'], row['content'], row['state'], row['capture'], v,
            ' (deny notice)' if row['deny_notice'] == 'yes' else ''))
        if v != 'unsupported':
            key = (row['sdk'], row['content'], row['state'], row['capture'])
            cells.setdefault(key, {})[row['arm']] = row
    for key, arms in sorted(cells.items()):
        name = 'sdk%s %s %s %s' % key
        if 'stock' not in arms or 'asb_on' not in arms:
            problems.append('incomplete A/B (needs stock and asb_on): ' + name)
            continue
        stock, on = arms['stock'], arms['asb_on']
        if RANK[on['verdict']] < RANK[stock['verdict']]:
            problems.append('REGRESSION %s: stock %s, asb_on %s' % (name, stock['verdict'], on['verdict']))
        if on['deny_notice'] == 'yes' and stock['deny_notice'] == 'no':
            problems.append('REGRESSION %s: deny notice only with ASB' % name)
        off = arms.get('asb_off')
        if off and (RANK[off['verdict']] != RANK[stock['verdict']] or off['deny_notice'] != stock['deny_notice']):
            problems.append('asb_off differs from stock (ASB affects an unselected app?): ' + name)
    if not any(r['sdk'] == '37' for r in rows):
        problems.append('no SDK 37 rows: the Android 17 check is required')
    return lines, problems


def main(argv):
    if argv[1:] == ['--template']:
        print(','.join(COLUMNS))
        for sdk in ('35', '36', '37'):
            for content in ('fixture_clock', 'fixture_video', 'app_unrestricted'):
                for state in ('static', 'paused', 'playing'):
                    for capture in ('screenshot', 'thumbnail'):
                        for arm in ('stock', 'asb_off', 'asb_on'):
                            print(','.join([sdk, arm, content, state, capture, 'unknown', 'no', '', '']))
        return 0
    if len(argv) != 2:
        print(__doc__)
        return 2
    try:
        rows = load(argv[1])
    except (OSError, ValueError) as e:
        print('ERROR ' + str(e))
        return 2
    lines, problems = evaluate(rows)
    print('\n'.join(lines))
    verdicts = [r['verdict'] for r in rows]
    print('\nrows %d: %s' % (len(rows), ', '.join('%s=%d' % (v, verdicts.count(v)) for v in sorted(set(verdicts)))))
    print('\n'.join(problems) if problems else 'A/B: no regression of asb_on against stock')
    return 1 if any(p.startswith(('REGRESSION', 'no SDK 37')) for p in problems) else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
