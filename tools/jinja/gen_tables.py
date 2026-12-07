# Regenerates laravel/jinja/xid_tables.v and casefold_tables.v from the
# sources of unicode-ident 1.0.18 and unicase 2.8.1, the crates MiniJinja's
# unicode feature uses:
#
#   git clone --depth 1 --branch 1.0.18 https://github.com/dtolnay/unicode-ident.git
#   git clone --depth 1 --branch v2.8.1 https://github.com/seanmonstar/unicase.git
#   python3 tools/jinja/gen_tables.py unicode-ident unicase laravel/jinja
import os
import re
import sys

ident, unicase, out_dir = sys.argv[1:4]

src = open(os.path.join(ident, 'src', 'tables.rs')).read()


def arr(name):
    m = re.search(r'static ' + name + r': Align\d+<\[u8; (\d+)\]> = Align\d+\(\[(.*?)\]\);', src, re.S)
    n = int(m.group(1))
    vals = [v.strip() for v in m.group(2).replace('\n', ' ').split(',') if v.strip()]
    assert len(vals) == n, (name, len(vals), n)
    return vals


def fmt(vals):
    return '\n'.join('\t' + ', '.join(vals[i:i + 16]) + ',' for i in range(0, len(vals), 16))


out = ['// Generated from unicode-ident 1.0.18 (Unicode 16.0.0), the crate MiniJinja',
       '// uses for identifiers with its unicode feature: tables.rs, as data. Its',
       '// lookup is ported in xid.v. Do not edit.', 'module jinja', '']
for name, v in [('xid_trie_start', 'TRIE_START'), ('xid_trie_continue', 'TRIE_CONTINUE'), ('xid_leaf', 'LEAF')]:
    vals = arr(v)
    out.append('const %s = [u8(%s),\n%s\n]\n' % (name, vals[0], fmt(vals[1:])))
open(os.path.join(out_dir, 'xid_tables.v'), 'w').write('\n'.join(out))

m = open(os.path.join(unicase, 'src', 'unicode', 'map.rs')).read()
naive = m[m.index('fn lookup_naive'):]
seen = {}
for line in naive.split('\n'):
    line = line.strip()
    mm = re.match(r'0x([0-9a-f]+) => 0x([0-9a-f]+),', line)
    if mm:
        k, v = int(mm.group(1), 16), [int(mm.group(2), 16)]
    else:
        mm = re.match(r"0x([0-9a-f]+) => return Fold::(Two|Three)\((.*)\),", line)
        if not mm:
            continue
        k, v = int(mm.group(1), 16), [int(x, 16) for x in re.findall(r"\\u\{([0-9a-f]+)\}", mm.group(3))]
    assert k not in seen, hex(k)
    seen[k] = v
lines = ['// Generated from unicase 2.8.1, the crate MiniJinja compares strings',
         '// with case ignored under its unicode feature: the full case folding of',
         '// its lookup_naive table, as data. Do not edit.', 'module jinja', '', 'const case_folds = {']
for k, v in sorted(seen.items()):
    lines.append('\trune(0x%x): [%s]' % (k, ', '.join('rune(0x%x)' % c for c in v)))
lines.append('}\n')
open(os.path.join(out_dir, 'casefold_tables.v'), 'w').write('\n'.join(lines))
