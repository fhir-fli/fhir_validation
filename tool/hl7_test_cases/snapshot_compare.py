"""Helpers for snapshot_crosscheck.sh.

    python3 -I snapshot_compare.py extract <validator dir> <url> <files> <out>
        Writes the StructureDefinition at <url>, found in the test's files
        (comma-separated, relative to <validator dir>; contained resources
        and Bundle entries searched too), without its snapshot and text.
        Exits 1 when it is not found.

    python3 -I snapshot_compare.py compare <ours.json> <hl7.json>
        Prints one line: "same", or what differs. What is compared is what
        validation reads from each snapshot element (VALIDATION_KEYS, and
        the binding's strength and value set, and the constraint keys);
        the other keys (text, mappings, extensions) are counted apart.
"""
import json
import sys

VALIDATION_KEYS = (
    'id', 'path', 'sliceName', 'slicing', 'min', 'max', 'type',
    'contentReference', 'mustSupport', 'isModifier', 'maxLength',
)
VALIDATION_PREFIXES = ('fixed', 'pattern', 'minValue', 'maxValue')


def canonicals(resource):
    if isinstance(resource, dict):
        if 'resourceType' in resource and 'url' in resource:
            yield resource
        for c in resource.get('contained', []) or []:
            yield from canonicals(c)
        for e in resource.get('entry', []) or []:
            if isinstance(e, dict):
                yield from canonicals(e.get('resource'))


def extract(vdir, url, files, out):
    for f in files.split(','):
        if not f.endswith('.json'):
            continue
        try:
            with open(f'{vdir}/{f}', encoding='utf-8-sig') as h:
                j = json.load(h)
        except (OSError, ValueError):
            continue
        for c in canonicals(j):
            if c.get('url') == url and c.get('resourceType') == \
                    'StructureDefinition':
                c = dict(c)
                c.pop('snapshot', None)
                c.pop('text', None)
                with open(out, 'w') as h:
                    json.dump(c, h)
                return 0
    return 1


def shape(e):
    s = {k: e[k] for k in sorted(e)
         if k in VALIDATION_KEYS or k.startswith(VALIDATION_PREFIXES)}
    b = e.get('binding')
    if isinstance(b, dict):
        s['binding'] = [b.get('strength'), b.get('valueSet')]
    s['constraint'] = sorted(c.get('key', '') for c in e.get('constraint', []))
    return s


def elements(path):
    try:
        with open(path) as h:
            j = json.load(h)
    except (OSError, ValueError):
        return None
    if not isinstance(j, dict):
        return None
    return (j.get('snapshot') or {}).get('element')


def compare(ours, hl7):
    a, b = elements(ours), elements(hl7)
    if b is None and a is None:
        return 'neither made a snapshot'
    if b is None:
        return 'HL7 made none'
    if a is None:
        return 'we made none'
    if len(a) != len(b):
        ids_a = [e.get('id') for e in a]
        ids_b = [e.get('id') for e in b]
        only_b = [i for i in ids_b if i not in ids_a][:3]
        only_a = [i for i in ids_a if i not in ids_b][:3]
        return (f'differ: {len(a)} elements, HL7 {len(b)}; '
                f'HL7 only {only_b}; ours only {only_a}')
    diffs = []
    other = 0
    for x, y in zip(a, b):
        sx, sy = shape(x), shape(y)
        for k in sorted(set(sx) | set(sy)):
            if sx.get(k) != sy.get(k):
                diffs.append(f"{y.get('id')} {k}: ours "
                             f"{json.dumps(sx.get(k))[:120]} HL7 "
                             f"{json.dumps(sy.get(k))[:120]}")
        for k in set(x) | set(y):
            if k not in sx and k not in sy and x.get(k) != y.get(k):
                other += 1
    if not diffs:
        return f'same (other keys differing: {other})'
    return f'differ: {len(diffs)}; ' + ' | '.join(diffs[:4])


def main():
    if sys.argv[1] == 'extract':
        sys.exit(extract(*sys.argv[2:6]))
    print(compare(sys.argv[2], sys.argv[3]).replace('\t', ' '))


if __name__ == '__main__':
    main()
