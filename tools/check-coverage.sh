#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
#
# Guard against an export no test ever calls.
#
# check-overlays.sh proves every module has a co-located overlay, which is what
# jvc demands - but an overlay can exist and still not touch a new export. This
# checks that every exported function is called from at least one overlay:
# unqualified (`open(`) from the overlay of its own module or a file that
# overlay includes, or qualified (`fastq.open(`) from any. It is a floor, not a
# coverage measure: one call counts, whatever it asserts.
#
# Known gaps go in tools/.coverage-todo, one name per line, written the way the
# cheatsheet would (`open` in a topics deck, `fastq.open` in a modules deck).
# They are reported as a backlog instead of failing; shrink the file, do not
# grow it. `--todo` prints every current gap, to seed it:
#
#   tools/check-coverage.sh --todo > tools/.coverage-todo
#
# Usage: tools/check-coverage.sh [--todo]
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=tools/deck-lib.sh
source tools/deck-lib.sh
deck_load

mode="${1:-check}"
[[ "$mode" == check || "$mode" == --todo ]] || deck_die "usage: tools/check-coverage.sh [--todo]"

python3 - "$mode" <<'PYCOVER'
import re, glob, os, sys

SLUG, SHAPE = os.environ['DECK_SLUG'], os.environ['DECK_SHAPE']
LIST_GAPS = sys.argv[1] == '--todo'
TODO = 'tools/.coverage-todo'

todo = set()
if os.path.exists(TODO):
    todo = {l.strip() for l in open(TODO, encoding='utf-8')
            if l.strip() and not l.lstrip().startswith('#')}

exports = {}
for f in sorted(glob.glob('src/**/*.j', recursive=True)):
    if f.endswith('_test.j'):
        continue
    ns = SLUG if SHAPE == 'topics' else os.path.splitext(os.path.basename(f))[0]
    for m in re.finditer(r'^export func ([A-Za-z][A-Za-z0-9]*)(?:\[[^\]]*\])?\(',
                         open(f, encoding='utf-8').read(), re.M):
        name = m.group(1)
        exports[name if SHAPE == 'topics' else f"{ns}.{name}"] = (f, ns, name)

def code_of(path):
    """A source file without comments and without strings, except a string
    with a `{`, whose interpolation may hold a call."""
    def keep(m):
        token = m.group(0)
        return token if token[0] == '"' and '{' in token else ' '
    return re.sub(r"""'[^']*'|"(?:\\.|[^"\\])*"|#[^\n]*|/\*.*?\*/""", keep,
                  open(path, encoding='utf-8').read(), flags=re.S)

def spliced(path, seen):
    """The code of an overlay and of every file it includes."""
    path = os.path.normpath(path)
    if path in seen or not os.path.exists(path):
        return ''
    seen.add(path)
    includes = re.findall(r'^\s*include\s+"([^"]+)"', open(path, encoding='utf-8').read(), re.M)
    return code_of(path) + ''.join(
        spliced(os.path.join(os.path.dirname(path), inc), seen) for inc in includes)

every = {f: code_of(f) for f in sorted(glob.glob('src/**/*_test.j', recursive=True))}
if SHAPE == 'topics':      # one namespace, so every overlay is its own
    own = {SLUG: ''.join(every.values())}
else:
    own = {ns: spliced(f[:-2] + '_test.j', set()) for f, ns, _ in exports.values()}

def called(ns, name):
    call = name + r'\s*(?:\[[A-Za-z][\w., ]*\]\s*)?\('
    return (re.search(r'(?<![.\w])' + call, own[ns]) or
            any(re.search(r'\b' + re.escape(ns) + r'\.' + call, text) for text in every.values()))

gaps = sorted(label for label, (_, ns, name) in exports.items() if not called(ns, name))

if LIST_GAPS:
    print('\n'.join(gaps))
    sys.exit(0)

failing = [g for g in gaps if g not in todo]
if failing:
    print("", file=sys.stderr)
    for g in failing:
        print(f"  {exports[g][0]}: {g}() is exported but never called from an overlay",
              file=sys.stderr)
    print(f"\n{len(failing)} of {len(exports)} exported function(s) are untested.",
          file=sys.stderr)
    sys.exit(1)

print(f"all {len(exports)} exported functions are called from an overlay")
backlog = len(gaps) - len(failing)
if backlog:
    print(f"  except {backlog} carried in {TODO} - shrink that file")
PYCOVER
