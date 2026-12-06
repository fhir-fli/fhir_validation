"""Compares two runs of tool/validate_examples.dart, before and after a change.

  python3 -I tool/compare_examples.py before.tsv after.tsv

Prints, as counts: examples clean, with errors, and that threw, in each run;
every example clean before and not after (a regression, listed by name); and,
for examples that did not throw before, each error message the change added
or removed, counted over examples (indexes and paths stripped, so one message
counts once per example).
"""
import collections
import re
import sys


def load(path):
    rows = {}
    for line in open(path):
        f = line.rstrip('\n').split('\t', 2)
        if len(f) == 3:
            rows[f[0]] = f
    return rows


def kind(row):
    if row[1] == 'THROW':
        return 'threw'
    return 'clean' if row[1] == '0' else 'errors'


def messages(row):
    if row[1] == 'THROW':
        return set()
    out = set()
    for e in row[2].split(' | '):
        if not e:
            continue
        m = e.split(': ', 1)[1] if ': ' in e else e
        out.add(re.sub(r'\[\d+\]', '[]', m))
    return out


before, after = load(sys.argv[1]), load(sys.argv[2])
names = sorted(set(before) & set(after))
print(f'{len(names)} examples in both runs', flush=True)
for label, run in (('before', before), ('after', after)):
    c = collections.Counter(kind(run[n]) for n in names)
    print(f"{label}: clean {c['clean']}, errors {c['errors']}, threw {c['threw']}")

regressed = [n for n in names if kind(before[n]) == 'clean' and kind(after[n]) != 'clean']
print(f'clean before, not after: {len(regressed)}')
for n in regressed:
    print(f'  {n}: {after[n][2][:300]}')

added, removed = collections.Counter(), collections.Counter()
for n in names:
    if kind(before[n]) == 'threw':
        continue
    b, a = messages(before[n]), messages(after[n])
    added.update(a - b)
    removed.update(b - a)
print(f'messages added (examples that did not throw before): {sum(added.values())}')
for m, k in added.most_common():
    print(f'  +{k} {m[:220]}')
print(f'messages removed: {sum(removed.values())}')
for m, k in removed.most_common(40):
    print(f'  -{k} {m[:220]}')
