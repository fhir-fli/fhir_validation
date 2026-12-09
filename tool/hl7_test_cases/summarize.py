"""Summarizes a run of tool/hl7_test_cases/run_suite.dart.

    python3 -I tool/hl7_test_cases/summarize.py <run.tsv> <summary.txt>

Counts, per FHIR version and per suite: steps run and not run (with the
reasons), verdict agreement with HL7's expected outcome, and the two ways
a verdict can differ: HL7 finds an error we miss (missed), or we report an
error on what HL7 calls valid (false flag). Written line by line.
"""
import collections
import csv
import sys


def main() -> None:
    src, dst = sys.argv[1], sys.argv[2]
    rows = list(csv.DictReader(open(src), delimiter='\t',
                               quoting=csv.QUOTE_NONE))
    with open(dst, 'w') as out:
        def say(s: str = '') -> None:
            out.write(s + '\n')
            out.flush()

        say(f'steps in the run: {len(rows)}')
        not_run = collections.Counter(
            r['status'].split(' (')[0] if r['status'].startswith('not run')
            else None for r in rows)
        threw = [r for r in rows if r['status'].startswith('threw')]
        ran = [r for r in rows if r['status'] == 'run']
        say(f'run: {len(ran)}; threw: {len(threw)}')
        for why, n in sorted(((k, v) for k, v in not_run.items() if k),
                             key=lambda kv: -kv[1]):
            say(f'  {why}: {n}')

        def table(key: str) -> None:
            groups = collections.defaultdict(list)
            for r in ran:
                groups[r[key]].append(r)
            say(f'{key:>12} {"run":>5} {"agree":>6} {"missed":>7} '
                f'{"falseflag":>9} {"agree%":>7}')
            for k in sorted(groups):
                g = groups[k]
                agree = sum(r['hl7_valid'] == r['our_valid'] for r in g)
                missed = sum(r['hl7_valid'] == 'false' and
                             r['our_valid'] == 'true' for r in g)
                false_flag = sum(r['hl7_valid'] == 'true' and
                                 r['our_valid'] == 'false' for r in g)
                say(f'{k:>12} {len(g):>5} {agree:>6} {missed:>7} '
                    f'{false_flag:>9} {100 * agree / len(g):>6.1f}%')

        say()
        table('version')
        say()
        table('suite')
        say()
        invalid = [r for r in ran if r['hl7_valid'] == 'false']
        caught = sum(r['our_valid'] == 'false' for r in invalid)
        say(f'HL7 invalid: {len(invalid)}; we also call invalid: {caught}')
        tx_only = [r for r in invalid if r['our_valid'] == 'true' and
                   r['hl7_tx_errors'] == r['hl7_errors']]
        say(f'  missed where every HL7 error came from a terminology '
            f'server: {len(tx_only)}')
        valid = [r for r in ran if r['hl7_valid'] == 'true']
        say(f'HL7 valid: {len(valid)}; we also call valid: '
            f'{sum(r["our_valid"] == "true" for r in valid)}')


if __name__ == '__main__':
    main()
