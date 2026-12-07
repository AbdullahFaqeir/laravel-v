#!/usr/bin/env python3
"""Checks that every relative link in README.md and docs/ reaches a file,
and every #anchor a heading anchor of that file."""
import os, re, sys
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
files = [os.path.join(ROOT, 'README.md')] + [os.path.join(ROOT, 'docs', f) for f in sorted(os.listdir(os.path.join(ROOT, 'docs'))) if f.endswith('.md')]
def anchors(path):
    text = open(path).read()
    found = set(re.findall(r'<a name="([^"]+)"></a>', text))
    for h in re.findall(r'^#+ (.+)$', text, re.M):
        slug = re.sub(r'[^\w\- ]', '', h.lower()).strip().replace(' ', '-')
        found.add(slug)
    return found
problems = []
for f in files:
    text = open(f).read()
    text = re.sub(r'```.*?```', '', text, flags=re.S)
    text = re.sub(r'`[^`\n]*`', '', text)
    for target in re.findall(r'\]\(([^)\s]+)\)', text):
        if re.match(r'[a-z]+://', target) or target.startswith('mailto:'):
            continue
        path, _, anchor = target.partition('#')
        dest = os.path.normpath(os.path.join(os.path.dirname(f), path)) if path else f
        if not os.path.exists(dest):
            problems.append(f'{os.path.relpath(f, ROOT)}: {target}: no such file')
            continue
        if anchor and dest.endswith('.md') and anchor not in anchors(dest):
            problems.append(f'{os.path.relpath(f, ROOT)}: {target}: no such anchor')
for p in problems:
    print(p)
print(f'{len(files)} files, {len(problems)} broken links')
sys.exit(1 if problems else 0)
