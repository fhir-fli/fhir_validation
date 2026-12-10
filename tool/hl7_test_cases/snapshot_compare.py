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
        HL7's CLI (7.0.2) gives the core definitions it loads canonicals
        pinned to the core version (ValueSet/languages|4.0.1 in a
        binding, StructureDefinition/Patient|4.0.1 in a targetProfile);
        a pin is taken off both sides before comparing, and the elements
        that differ only by one are counted apart.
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


def unpin(url):
    return url.split('|')[0] if isinstance(url, str) else url


def unpin_types(types):
    out = []
    for t in types:
        t = dict(t)
        for k in ('profile', 'targetProfile'):
            if k in t:
                t[k] = [unpin(u) for u in t[k]]
        out.append(t)
    return out


def shape(e, pins=True):
    s = {k: e[k] for k in sorted(e)
         if k in VALIDATION_KEYS or k.startswith(VALIDATION_PREFIXES)}
    if not pins and 'type' in s:
        s['type'] = unpin_types(s['type'])
    b = e.get('binding')
    if isinstance(b, dict):
        vs = b.get('valueSet')
        s['binding'] = [b.get('strength'), vs if pins else unpin(vs)]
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
    pinned = 0
    for x, y in zip(a, b):
        if shape(x) != shape(y) and shape(x, False) == shape(y, False):
            pinned += 1
        sx, sy = shape(x, False), shape(y, False)
        for k in sorted(set(sx) | set(sy)):
            if sx.get(k) != sy.get(k):
                diffs.append(f"{y.get('id')} {k}: ours "
                             f"{json.dumps(sx.get(k))[:120]} HL7 "
                             f"{json.dumps(sy.get(k))[:120]}")
        for k in set(x) | set(y):
            if k not in sx and k not in sy and x.get(k) != y.get(k):
                other += 1
    if not diffs:
        return (f'same (pins only: {pinned} elements; '
                f'other keys differing: {other})')
    return f'differ: {len(diffs)}; ' + ' | '.join(diffs[:4])


def main():
    if sys.argv[1] == 'extract':
        sys.exit(extract(*sys.argv[2:6]))
    print(compare(sys.argv[2], sys.argv[3]).replace('\t', ' '))


if __name__ == '__main__':
    main()
