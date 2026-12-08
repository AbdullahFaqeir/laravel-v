#!/usr/bin/env python3
"""Checks the V examples in README.md and docs/ against the framework.

Every `module.name` an example uses must be a public declaration of that
module, every method it calls must be a public method somewhere in the
framework or V's standard library (or a function the example declares),
the fields it gives a framework struct must be fields of that struct, and
the attributes it puts on a field must be ones the framework reads.

    python3 tools/docs/check.py            # from the repository's root
"""
import os
import re
import shutil
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
FRAMEWORK = os.path.join(ROOT, 'laravel')
# VLIB names V's standard library; by default, the vlib beside the `v` on PATH.
VLIB = os.environ.get('VLIB') or os.path.join(
    os.path.dirname(os.path.realpath(shutil.which('v') or 'v')), 'vlib')


def sources(directory, recursive=False):
    for root, dirs, files in os.walk(directory):
        for name in files:
            if name.endswith('.v') and not name.endswith('_test.v'):
                yield os.path.join(root, name)
        if not recursive:
            break


def read(path):
    with open(path, encoding='utf-8', errors='ignore') as f:
        return f.read()


# Modules: laravel itself, and each directory below it, by its import path.
modules = {'laravel': FRAMEWORK}
for root, dirs, files in os.walk(FRAMEWORK):
    if any(f.endswith('.v') for f in files) and root != FRAMEWORK:
        rel = os.path.relpath(root, FRAMEWORK).replace(os.sep, '.')
        if 'testdata' in rel:
            continue
        modules['laravel.' + rel] = root

declared = {}
fields = {}
for path, directory in modules.items():
    names = set()
    for src in sources(directory):
        text = read(src)
        names.update(re.findall(
            r'^pub (?:fn|struct|const|type|enum|interface|union)\s+(\w+)', text, re.M))
        for block in re.findall(r'^pub const \((.*?)^\)', text, re.M | re.S):
            names.update(re.findall(r'^\s*(\w+)\s*=', block, re.M))
        for name, body in re.findall(r'^pub struct (\w+)(?:\[[^\]]*\])? \{(.*?)^\}', text, re.M | re.S):
            own = set(re.findall(r'^\t(\w+)\s+[^\s:=]', body, re.M))
            own.update(re.findall(r'^\t([A-Z]\w*)$', body, re.M))  # embedded structs
            fields.setdefault((path, name), set()).update(own)
    declared[path] = names

methods = set()
attributes = set()
for src in sources(FRAMEWORK, recursive=True):
    text = read(src)
    methods.update(re.findall(r'^pub fn \([^)]*\)\s+(\w+)', text, re.M))
    # Struct fields of any type are reachable as x.field, and fields of a
    # function type are called as methods.
    methods.update(re.findall(r'^\t(\w+)\s+(?:fn|\?fn|[\w.&\[\]?!]+)', text, re.M))
    attributes.update(re.findall(r"'([A-Z]\w*)'", text))
    attributes.update(re.findall(r'\b([A-Z]\w*)\b', text))
# The starter and the sample application are what the guides show.
for app in ('starter', 'sample'):
    for src in sources(os.path.join(ROOT, app), recursive=True):
        methods.update(re.findall(r'^pub fn (?:\([^)]*\)\s+)?(\w+)', read(src), re.M))
for src in sources(VLIB, recursive=True):
    text = read(src)
    methods.update(re.findall(r'^pub fn \([^)]*\)\s+(\w+)', text, re.M))
    methods.update(re.findall(r'^\t(\w+)\s', text, re.M))

V_KEYWORDS = {'str', 'len', 'clone', 'filter', 'map', 'any', 'all', 'sort', 'keys',
              'values', 'contains', 'index', 'first', 'last', 'join', 'wait', 'name',
              'msg', 'code', 'type_name'}


def code_blocks(text):
    for m in re.finditer(r'```v\n(.*?)```', text, re.S):
        yield text[:m.start()].count('\n') + 2, m.group(1)


def strip_strings(code):
    code = re.sub(r'//[^\n]*', '', code)
    code = re.sub(r"'(?:[^'\\\n]|\\.)*'", "''", code)
    code = re.sub(r'"(?:[^"\\\n]|\\.)*"', '""', code)
    code = re.sub(r'`[^`\n]*`', '``', code)
    return code


def check(doc):
    problems = []
    text = read(doc)
    # Functions and types a page declares in one example may be used in
    # another.
    page = strip_strings('\n'.join(b for _, b in code_blocks(text)))
    page_local = set(re.findall(r'\bfn (?:\([^)]*\) )?(\w+)', page))
    page_local.update(re.findall(r'^\t(\w+)\([^)]*\)', page, re.M))
    for line, block in code_blocks(text):
        code = strip_strings(block)
        aliases = {}
        for imp in re.findall(r'^import ([\w.]+)(?: as (\w+))?', code, re.M):
            aliases[imp[1] or imp[0].split('.')[-1]] = imp[0]
        if not any(v.startswith('laravel') for v in aliases.values()):
            # A fragment without imports: read each name as the framework's
            # module of that name, when there is exactly one.
            by_last = {}
            for path in modules:
                by_last.setdefault(path.split('.')[-1], []).append(path)
            for last, paths in by_last.items():
                if len(paths) == 1 and last not in aliases:
                    aliases[last] = paths[0]
            aliases['rule'] = 'laravel.validation.rule'
        variables = set(re.findall(r'(?:^|[\s(,])(?:mut )?(\w+)(?:, (?:mut )?\w+)*\s*:=', code, re.M))
        variables.update(re.findall(r'(?:for|,) (?:mut )?(\w+)(?:, \w+)? in ', code))
        variables.update(re.findall(r'[(,] ?(?:mut |shared )?(\w+) [&\[]?[\w.]+[,)]', code))
        for v in variables:
            aliases.pop(v, None)
        local = set(re.findall(r'\bfn (?:\([^)]*\) )?(\w+)', code))
        local.update(re.findall(r'^\s*(?:pub )?struct (\w+)', code, re.M))
        local.update(re.findall(r'^\t(\w+)\([^)]*\)', code, re.M))  # interface methods
        local_fields = set(re.findall(r'^\s+(\w+)\s+[\w?&\[]', code, re.M))
        for alias, name in re.findall(r'(?<![\w.])(\w+)\.(\w+)', code):
            path = aliases.get(alias)
            if path is None or path not in declared:
                continue
            if name not in declared[path] and not (path + '.' + name) in modules:
                problems.append(f'{doc}:{line}: {alias}.{name} is not a public name of {path}')
        calls = re.sub(r'@\[[^\]]*\]', '', code)
        for name in re.findall(r'\.(\w+)(?:\[[^\]]*\])?\(', calls):
            if name[0].isupper() or name in page_local:
                continue
            if name in methods or name in local or name in V_KEYWORDS or name in local_fields:
                continue
            if any(name in declared[p] for p in declared):
                continue
            problems.append(f'{doc}:{line}: no method {name}() in the framework or V')
        for alias, struct, body in struct_literals(code):
            path = aliases.get(alias)
            if path is None or (path, struct) not in fields:
                continue
            known = fields[(path, struct)]
            for key in re.findall(r'^\s*(\w+):', body, re.M):
                if key not in known:
                    problems.append(f'{doc}:{line}: {alias}.{struct} has no field {key}')
        for attr in re.findall(r'@\[laravel\.[\w.]+\.(\w+)', code):
            if attr not in attributes:
                problems.append(f'{doc}:{line}: the framework reads no attribute {attr}')
    return problems


def struct_literals(code):
    for m in re.finditer(r'(?<![\w.])(\w+)\.([A-Z]\w*)\{', code):
        depth, i = 1, m.end()
        while i < len(code) and depth:
            depth += {'{': 1, '}': -1}.get(code[i], 0)
            i += 1
        body = code[m.end():i - 1]
        # Only the literal's own keys: drop nested braces.
        flat, depth = [], 0
        for ch in body:
            if ch == '{':
                depth += 1
            elif ch == '}':
                depth -= 1
            elif depth == 0:
                flat.append(ch)
        yield m.group(1), m.group(2), ''.join(flat)


def main():
    docs = [os.path.join(ROOT, 'README.md')]
    docs_dir = os.path.join(ROOT, 'docs')
    for root, dirs, files in os.walk(docs_dir):
        docs += [os.path.join(root, f) for f in sorted(files) if f.endswith('.md')]
    problems = []
    blocks = 0
    for doc in docs:
        if os.path.exists(doc):
            blocks += sum(1 for _ in code_blocks(read(doc)))
            problems += check(doc)
    for p in problems:
        print(os.path.relpath(p, ROOT) if p.startswith(ROOT) else p)
    print(f'{len(docs)} files, {blocks} V examples, {len(problems)} problems')
    sys.exit(1 if problems else 0)


main()
