"""Generate laravel/mimetype/tree.v from gabriel-vasile/mimetype's tree.go.

Usage: python3 tools/mimetype/tree.py <mimetype checkout> <laravel/mimetype dir>
"""
import re
import subprocess
import sys
from collections import Counter

ref, out_dir = sys.argv[1], sys.argv[2]
src = open(ref + '/tree.go').read()
real = subprocess.check_output(
    "grep -ho '^fn [a-z0-9_]*([a-z_]* \\[\\]u8, [a-z_]* u32) bool' " + out_dir + "/*.v"
    " | sed 's/^fn \\([a-z0-9_]*\\).*/\\1/'", shell=True, text=True).split()
by_key = {r.replace('_', ''): r for r in real}
# Detectors whose V names say more than Go's.
special = {'msg': 'outlook_msg', 'one': 'one_note', 'pub': 'publisher'}


def detector(go):
    k = go.lower()
    return special.get(k) or by_key[k]


def snake(n):
    return re.sub(r'(?<=[a-z0-9])([A-Z])', r'_\1', n).lower()


src = re.sub(r'//[^\n]*', '', src)
body = src[src.index('var (') + 5:]
body = body[:body.rindex(')')]
nodes, order = {}, []
for st in re.split(r'\n\s*(?=[a-zA-Z0-9]+\s*=\s*newMIME)', body):
    st = ' '.join(st.split())
    if not st:
        continue
    m = re.match(r'(\w+) = newMIME\((.*?)\)(?:\s*\.\s*alias\((.*)\))?$', st)
    assert m, st
    name, args, al = m.groups()
    parts = [p.strip() for p in args.split(',')]
    nodes[name] = (parts[0].strip('"'), parts[1].strip('"'), detector(parts[2].replace('magic.', '')),
                   [p for p in parts[3:] if p], re.findall(r'"([^"]*)"', al or ''))
    order.append(name)
rm = re.search(r'var root = newMIME\("application/octet-stream", "",\s*func\(\[\]byte, uint32\) bool \{ return true \},(.*?)\)\n', src, re.S)
root_kids = [p.strip() for p in rm.group(1).replace('\n', ' ').split(',') if p.strip()]
uses = Counter(root_kids + [k for n in nodes.values() for k in n[3]])
assert all(v == 1 for v in uses.values()) and all(n in uses for n in nodes), 'not a tree'

out = ['module mimetype', '',
       '// The detection tree of gabriel-vasile/mimetype v1.4.16 (tree.go): a node is',
       '// tried only when its parent matched, children in order, the first match wins.',
       '// Generated from tree.go by tools/mimetype/tree.py; edit that instead.', '',
       'fn t_root() &Mime {', "\treturn node('application/octet-stream', '', any_input, ["]
out += ['\t\tt_%s(),' % snake(k) for k in root_kids]
out += ['\t], [])', '}', '']
for n in order:
    mime, ext, d, kids, al = nodes[n]
    kl = '[]&Mime{}' if not kids else '[' + ', '.join('t_%s()' % snake(k) for k in kids) + ']'
    alv = '[]string{}' if not al else '[' + ', '.join("'%s'" % a for a in al) + ']'
    out += ['fn t_%s() &Mime {' % snake(n), "\treturn node('%s', '%s', %s, %s, %s)" % (mime, ext, d, kl, alv), '}', '']
open(out_dir + '/tree.v', 'w').write('\n'.join(out))
