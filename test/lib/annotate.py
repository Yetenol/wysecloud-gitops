#!/usr/bin/env python3
"""Turn a bats JUnit report into GitHub Actions annotations.

Prints ::error:: workflow commands for failed tests and ::notice:: for
skipped ones to stdout; the Actions runner converts them into annotations
on the check run, visible on the PR's Checks tab. Needs no token scopes.

Best effort by design: unparseable input produces a ::warning:: and the
script still exits 0, so it can never mask or fake the suite's exit code,
which the calling step preserves separately.

Usage: annotate.py <report.xml>...
"""

import os
import re
import sys
import xml.etree.ElementTree as ET

FILE_LINE = re.compile(r'^\(in test file (.+?), line (\d+)\)')

def esc(data):
    """Escape workflow-command data (GitHub docs: % first, then CR/LF)."""
    return data.replace('%', '%25').replace('\r', '%0D').replace('\n', '%0A')

def esc_prop(value):
    """Properties additionally escape ':' and ','."""
    return esc(value).replace(':', '%3A').replace(',', '%2C')

def annotate(kind, message, file=None, line=None):
    props = ''
    if file:
        # Repo-relative paths make the annotation clickable on the PR diff.
        if os.path.isabs(file):
            rel = os.path.relpath(file, os.getcwd())
            if not rel.startswith('..'):
                file = rel
        props = f' file={esc_prop(file)}'
        if line:
            props += f',line={esc_prop(line)}'
    print(f'::{kind}{props}::{esc(message)}')

def main(paths):
    total = failed = skipped = 0
    for path in paths:
        try:
            root = ET.parse(path).getroot()
        except (OSError, ET.ParseError) as e:
            annotate('warning', f'cannot parse {path}: {e}')
            continue
        for case in root.iter('testcase'):
            total += 1
            name = case.get('name', '(unnamed test)')
            failure = case.find('failure')
            if failure is None:
                failure = case.find('error')
            skip = case.find('skipped')
            if failure is not None:
                failed += 1
                text = (failure.text or '').strip()
                file = line = None
                m = FILE_LINE.match(text)
                if m:
                    file, line = m.group(1), m.group(2)
                    text = text[m.end():].strip()
                annotate('error', f'{name}: {text}'[:1000], file, line)
            elif skip is not None:
                skipped += 1
                annotate('notice', f'{name}: skipped: {(skip.text or "").strip()}')
    annotate('notice', f'{total} tests, {failed} failed, {skipped} skipped')
    return 0

if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
