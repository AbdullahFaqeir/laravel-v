"""Write the slog cases that tools/slog/slogvec.go runs and laravel/log
checks: handlers, options, attributes, groups and records, random and by
hand. Usage: python3 cases.py > laravel/log/testdata/cases.json"""
import json, random, struct

rng = random.Random(20261205)

def hx(b):
    if isinstance(b, str):
        b = b.encode()
    return b.hex()

STRS = ['', 'a', 'hello world', 'a=b', 'quote"d', 'back\\slash', 'tab\there', 'new\nline',
        '\r', 'ctl\x01', 'del\x7f', 'ünïcödé', '日本語', 'emoji 😀', '\u00a0nbsp', '\u2028sep',
        '\u2029', '\u200bzw', 'x\u0085', '<html>', 'a,b', '{}', '[1]', 'é=', ' lead', 'trail ',
        '\ufeffbom', '\u0300comb', 'key.dot', 'κλειδί']
BYTES = [b'\xff', b'a\xc3', b'\xe2\x82', b'\xed\xa0\x80', b'\xf4\x90\x80\x80', b'ok\xc0\xafok']

def rstr():
    r = rng.random()
    if r < 0.55:
        return hx(rng.choice(STRS))
    if r < 0.7:
        return hx(rng.choice(BYTES))
    n = rng.randint(0, 8)
    pool = 'ab =\\"\n\t\x00\x1f~éÿ€😀 \u2028'
    return hx(''.join(rng.choice(pool) for _ in range(n)))

FLOATS = [0.0, -0.0, 1.0, 0.25, 1e21, 1e20, 1e-7, 1e-6, 123456789.0, 1234567.0, 123456.0,
          0.0001, 0.00001, 3.141592653589793, -2.5, 1.7976931348623157e308, 5e-324,
          float('nan'), float('inf'), float('-inf'), 100.0, 1e6, 999999.0]

def fbits(f):
    return '%016x' % struct.unpack('<Q', struct.pack('<d', f))[0]

def rattr(depth=0):
    t = rng.choice('ssssiiuffbdtenxg' if depth < 2 else 'ssiiufbdtenx')
    a = {'k': rstr() if rng.random() < 0.3 else hx(rng.choice(['k', 'n', 'msg', 'level', 'time', 'drop', 'g', 'a b', 'x'])), 't': t}
    if t in 'sex':
        a['v'] = rstr() if t != 'x' else hx(rng.choice(BYTES + [b'abc', b'']))
    elif t == 'i':
        a['v'] = str(rng.choice([0, 1, -1, 42, 2**63 - 1, -2**63, 1000000]))
    elif t == 'u':
        a['v'] = str(rng.choice([0, 1, 2**64 - 1, 2**63]))
    elif t == 'f':
        a['v'] = fbits(rng.choice(FLOATS))
    elif t == 'b':
        a['v'] = rng.random() < 0.5
    elif t == 'd':
        a['v'] = str(rng.choice([0, 1, 999, 1000, 1500000, 1000000000, 90 * 10**9, 3600 * 10**9 + 1, -2500000000, 2**63 - 1]))
    elif t == 't':
        a['v'] = str(rng.choice([0, 1, 1500000, 1796484693123456789, 1796484693000000000, -1, 253402300799999999999 // 1000]))
    elif t == 'n':
        pass
    elif t == 'g':
        a['v'] = [rattr(depth + 1) for _ in range(rng.choice([0, 0, 1, 2, 3]))]
    return a

def rcase():
    ops = []
    for _ in range(rng.choice([0, 0, 1, 2, 3])):
        if rng.random() < 0.5:
            ops.append({'op': 'attrs', 'attrs': [rattr() for _ in range(rng.choice([0, 1, 2]))]})
        else:
            ops.append({'op': 'group', 'name': hx(rng.choice(['g', 'h', '', 'a b', 'q"']))})
    for _ in range(rng.choice([1, 1, 2])):
        ops.append({'op': 'log', 'level': rng.choice([-8, -4, -3, -1, 0, 2, 4, 5, 8, 9, 12]),
                    'msg': rstr(), 'time': rng.choice([None, '1796484693123456789', '0', '1796484693000000000', '1500']),
                    'attrs': [rattr() for _ in range(rng.choice([0, 1, 2, 3, 4]))]})
    return {'json': rng.random() < 0.5, 'level': rng.choice([None, -4, 0, 4]),
            'replace': rng.choice(['none', 'none', 'laravel', 'upper', 'drop']), 'ops': ops}

cases = [rcase() for _ in range(3000)]
print(json.dumps(cases))
