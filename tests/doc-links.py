# SPDX-FileCopyrightText: 2026 Peter Bolin
# SPDX-License-Identifier: GPL-3.0-only
"""Check that links between the Markdown files reach a real file and heading."""
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parents[1]
FENCE = re.compile(r'^(```|~~~).*?^\1\s*$', re.M | re.S)
LINK = re.compile(r'\]\(<?([^)\s>]+)>?(?:\s+"[^"]*")?\)|^\[[^\]]+\]:\s*(\S+)|(?:href|src)="([^"]+)"', re.M)


def prose(path):
    # Blank out code without moving the line numbers of what follows.
    text = FENCE.sub(lambda m: '\n' * m[0].count('\n'), path.read_text())
    return re.sub(r'`[^`\n]+`', lambda m: '`' * len(m[0]), text)


def anchors(path):
    # The same names GitHub gives headings, including -1, -2 for repeats.
    names, seen = set(), {}
    for title in re.findall(r'^#{1,6}\s+(.+?)\s*#*$', FENCE.sub('', path.read_text()), re.M):
        title = re.sub(r'!?\[([^\]]*)\]\([^)]*\)', r'\1', title)
        name = re.sub(r'[^\w\- ]', '', title.lower()).replace(' ', '-')
        count = seen.get(name, 0)
        seen[name] = count + 1
        names.add(f'{name}-{count}' if count else name)
    names.update(re.findall(r'<a\s+(?:id|name)="([^"]+)"', path.read_text()))
    return names


tracked = subprocess.run(['git', 'ls-files', '-z', '*.md'], cwd=ROOT, check=True,
                         capture_output=True, text=True).stdout.split('\0')
files = [ROOT / name for name in tracked if name]
checked, broken = 0, []
for source in files:
    text = prose(source)
    for match in LINK.finditer(text):
        link = next(filter(None, match.groups()))
        if re.match(r'[a-z][a-z0-9+.-]*:', link, re.I):
            continue
        checked += 1
        name, _, anchor = unquote(link).partition('#')
        target = (source.parent / name).resolve() if name else source
        where = f'{source.relative_to(ROOT)}:{text.count(chr(10), 0, match.start()) + 1}'
        if not target.is_relative_to(ROOT) or not target.exists():
            broken.append(f'{where}: {link} does not exist')
        elif anchor and target.suffix == '.md' and anchor not in anchors(target):
            broken.append(f'{where}: {link} has no such heading')
print(*broken, f'{checked} links checked in {len(files)} files, {len(broken)} broken', sep='\n')
sys.exit(bool(broken))
