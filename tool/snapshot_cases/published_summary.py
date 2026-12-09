"""Summarises a published.dart run by package and by the IG Publisher tool
version each package was built with (spec.internals `tool-version`).

    python3 tool/snapshot_cases/published_summary.py <out.tsv>

Writes <out.tsv>.summary.tsv: package, tool-version, date, same, differ,
error, messages; one line per package, flushed as it goes.
"""
import collections
import json
import os
import sys

out = sys.argv[1]
pk = os.path.expanduser('~/.fhir/packages')
rows = collections.defaultdict(collections.Counter)
for line in open(out, encoding='utf-8'):
    if line.startswith('#'):
        continue
    f = line.rstrip('\n').split('\t')
    if len(f) >= 3:
        rows[f[0]][f[2]] += 1


def internals(pid):
    p = f'{pk}/{pid}/package/other/spec.internals'
    if not os.path.exists(p):
        return {}
    try:
        return json.load(open(p, encoding='utf-8-sig'))
    except ValueError:
        return {}


with open(out + '.summary.tsv', 'w', encoding='utf-8') as w:
    w.write('package\ttool-version\tdate\tsame\tdiffer\terror\tmessages\n')
    for pid in sorted(rows):
        si = internals(pid)
        c = rows[pid]
        w.write(f"{pid}\t{si.get('tool-version', '')}\t{si.get('date', '')}\t"
                f"{c['same']}\t{c['differ']}\t{c['error']}\t{c['messages']}\n")
        w.flush()
print('wrote', out + '.summary.tsv', flush=True)
