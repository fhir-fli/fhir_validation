"""Builds the fixed[x]/pattern[x] cases checked against HL7's validator.

Usage: python3 -I make_cases.py <fixtures dir> <out dir>

Writes <out>/ig (profiles: R4B core definitions with one fixed or pattern
value added) and <out>/in (instances). run.sh validates them with HL7's
validator_cli and with tool/validate_examples.dart; hl7-7.0.2.txt and
ours.tsv beside this script are those two outputs.
"""

import json
import os
import sys

FIXTURES, OUT = sys.argv[1], sys.argv[2]
os.makedirs(f'{OUT}/ig', exist_ok=True)
os.makedirs(f'{OUT}/in', exist_ok=True)

LOINC = 'http://loinc.org'
CHOL = 'Cholesterol [Moles/​volume] in Serum or Plasma'
TRIG = 'Triglyceride [Moles/​volume] in Serum or Plasma'
CHOLESTEROL = 'http://hl7.org/fhir/StructureDefinition/cholesterol'
TRIGLYCERIDE = 'http://hl7.org/fhir/StructureDefinition/triglyceride'
ABSENT = 'http://hl7.org/fhir/StructureDefinition/data-absent-reason'


def profile(base, name, element_id, key, value):
    with open(f'{FIXTURES}/StructureDefinition-{base}.json') as f:
        sd = json.load(f)
    url = f'http://example.org/{name}'
    sd.update(url=url, id=name, name=name.replace('-', ''),
              derivation='constraint',
              baseDefinition=f'http://hl7.org/fhir/StructureDefinition/{base}')
    for e in sd['snapshot']['element']:
        if e['id'] == element_id:
            e[key] = value
    sd['differential'] = {'element': [
        {'id': element_id, 'path': element_id.split(':')[0], key: value}]}
    with open(f'{OUT}/ig/StructureDefinition-{name}.json', 'w') as f:
        json.dump(sd, f, indent=1)
    return url


def write(case, resource, raw=None):
    resource = dict(resource, id=case.replace('.', '-'))
    text = json.dumps(resource, indent=1)
    for a, b in (raw or {}).items():
        text = text.replace(a, b)
    with open(f'{OUT}/in/{case}.json', 'w') as f:
        f.write(text)


def patient(case, url, **parts):
    write(case, {'resourceType': 'Patient', 'meta': {'profile': [url]},
                 **parts})


def observation(case, url, codings, high=None, raw=None, **parts):
    o = {'resourceType': 'Observation', 'meta': {'profile': [url]},
         'status': 'final', 'code': {'coding': codings},
         'subject': {'reference': 'Patient/a'}, **parts}
    if high is not None:
        o['referenceRange'] = [{'high': high}]
    write(case, o, raw)


chol = [{'system': LOINC, 'code': '35200-5', 'display': CHOL}]
absent = {'extension': [{'url': ABSENT, 'valueCode': 'unknown'}]}

name = profile('Patient', 'fixed-name', 'Patient.name', 'fixedHumanName',
               {'family': 'Ng', 'given': ['Ana']})
patient('p1-name-equal', name, name=[{'family': 'Ng', 'given': ['Ana']}])
patient('p2-name-extra-given', name,
        name=[{'family': 'Ng', 'given': ['Ana', 'B']}])
gender = profile('Patient', 'fixed-gender', 'Patient.gender', 'fixedCode',
                 'female')
patient('p3-fixed-code-extension', gender, gender='female', _gender=absent)
pgender = profile('Patient', 'pattern-gender', 'Patient.gender',
                  'patternCode', 'female')
patient('p4-pattern-code-extension', pgender, gender='female',
        _gender=absent)
given = profile('Patient', 'pattern-given', 'Patient.name',
                'patternHumanName', {'given': ['Ana']})
patient('p5-pattern-given-other-first', given,
        name=[{'given': ['B', 'Ana']}])
address = profile('Patient', 'fixed-address', 'Patient.address',
                  'fixedAddress', {'type': 'postal', 'postalCode': '30322'})
patient('p6-address-equal', address,
        address=[{'type': 'postal', 'postalCode': '30322'}])
patient('p7-address-type-differs', address,
        address=[{'type': 'physical', 'postalCode': '30322'}])

high = profile('cholesterol', 'fixed-high', 'Observation.referenceRange.high',
               'fixedQuantity', {'value': 100})
observation('o1-high-100', high, chol, {'value': 100})
observation('o2-high-100.0', high, chol, {'value': 100},
            raw={'"value": 100\n': '"value": 100.0\n'})
observation('o3-cholesterol-exact', CHOLESTEROL, chol, {'value': 4.5})
observation('o4-second-coding', CHOLESTEROL,
            chol + [{'system': 'http://example.org', 'code': 'x'}],
            {'value': 4.5})
observation('o5-unit-not-fixed', CHOLESTEROL, chol,
            {'value': 4.5, 'unit': 'mmol/L'})
observation('o6-value-missing', CHOLESTEROL, chol, {'unit': 'mmol/L'})
observation('o7-pattern-extra-coding', TRIGLYCERIDE,
            [{'system': 'http://example.org', 'code': 'x'},
             {'system': LOINC, 'code': '35217-9', 'display': TRIG}],
            {'value': 4.5})
observation('o8-pattern-coding-missing', TRIGLYCERIDE,
            [{'system': LOINC, 'code': '2571-8'}], {'value': 4.5})
observation('o9-cholesterol-4.50', CHOLESTEROL, chol, {'value': 4.5},
            raw={'"value": 4.5\n': '"value": 4.50\n'})
timing = profile('Observation', 'fixed-timing', 'Observation.effective[x]',
                 'fixedTiming',
                 {'repeat': {'frequency': 2, 'period': 1, 'periodUnit': 'd'}})
observation('o10-timing-equal', timing, chol, effectiveTiming={
    'repeat': {'frequency': 2, 'period': 1, 'periodUnit': 'd'}})
observation('o11-timing-frequency-differs', timing, chol, effectiveTiming={
    'repeat': {'frequency': 3, 'period': 1, 'periodUnit': 'd'}})
ptiming = profile('Observation', 'pattern-timing', 'Observation.effective[x]',
                  'patternTiming',
                  {'extension': absent['extension'], 'event': ['2020-01-01']})
observation('o12-pattern-timing-extras', ptiming, chol, effectiveTiming={
    'extension': absent['extension'] + [
        {'url': 'http://example.org/other', 'valueString': 'y'}],
    'event': ['2019-01-01', '2020-01-01']})
vq = profile('Observation', 'fixed-value-quantity', 'Observation.value[x]',
             'fixedQuantity', {'value': 4.5, 'unit': 'mg'})
observation('o13-fixed-quantity-given-string', vq, chol,
            valueString='hello')
four = profile('cholesterol', 'fixed-high-4.0',
               'Observation.referenceRange.high', 'fixedQuantity',
               {'value': 'FOUR'})
with open(f'{OUT}/ig/StructureDefinition-fixed-high-4.0.json') as f:
    text = f.read().replace('"FOUR"', '4.0')
with open(f'{OUT}/ig/StructureDefinition-fixed-high-4.0.json', 'w') as f:
    f.write(text)
observation('o14-high-4-against-4.0', four, chol, {'value': 4})

# Type profiles (ElementDefinition.type.profile), HL7's
# checkChildByDefinition: R4B Observation.referenceRange.low is a
# SimpleQuantity.
plain = {'resourceType': 'Observation', 'status': 'final',
         'code': {'text': 'x'}, 'valueQuantity': {'value': 6.3}}
write('t1-simplequantity-comparator',
      dict(plain, referenceRange=[{'low': {'value': 1, 'comparator': '>'}}]))
write('t2-simplequantity-plain',
      dict(plain, referenceRange=[{'low': {'value': 1, 'unit': 'mg'}}]))
with_unit = profile('SimpleQuantity', 'quantity-with-unit', 'Quantity.unit',
                    'min', 1)


def low_profiles(name, profiles):
    with open(f'{FIXTURES}/StructureDefinition-Observation.json') as f:
        sd = json.load(f)
    url = f'http://example.org/{name}'
    sd.update(url=url, id=name, name=name.replace('-', ''),
              derivation='constraint',
              baseDefinition='http://hl7.org/fhir/StructureDefinition/'
              'Observation')
    low = [{'code': 'Quantity', 'profile': profiles}]
    for e in sd['snapshot']['element']:
        if e['id'] == 'Observation.referenceRange.low':
            e['type'] = low
    sd['differential'] = {'element': [
        {'id': 'Observation.referenceRange.low',
         'path': 'Observation.referenceRange.low', 'type': low}]}
    with open(f'{OUT}/ig/StructureDefinition-{name}.json', 'w') as f:
        json.dump(sd, f, indent=1)
    return url


either = low_profiles('low-either', [
    'http://hl7.org/fhir/StructureDefinition/SimpleQuantity', with_unit])
unknown = low_profiles('low-unknown', ['http://example.org/no-such-quantity'])
for case, url, low in [
        ('t3-either-one-holds', either, {'value': 1}),
        ('t4-either-both-hold', either, {'value': 1, 'unit': 'mg'}),
        ('t5-either-none-holds', either, {'value': 1, 'code': 'mg'}),
        ('t6-unknown-profile', unknown, {'value': 1})]:
    write(case, dict(plain, meta={'profile': [url]},
                     referenceRange=[{'low': low}]))

# A type profile where the profile also spells out the value's children.
with open(f'{FIXTURES}/StructureDefinition-Observation.json') as f:
    sd = json.load(f)
inline = 'http://example.org/value-simple-inline'
sd.update(url=inline, id='value-simple-inline', name='valuesimpleinline',
          derivation='constraint',
          baseDefinition='http://hl7.org/fhir/StructureDefinition/Observation')
value_type = [{'code': 'Quantity', 'profile': [
    'http://hl7.org/fhir/StructureDefinition/SimpleQuantity']}]
child = {'id': 'Observation.value[x].value',
         'path': 'Observation.value[x].value', 'min': 1, 'max': '1',
         'base': {'path': 'Quantity.value', 'min': 0, 'max': '1'},
         'type': [{'code': 'decimal'}]}
elements = sd['snapshot']['element']
for i, e in enumerate(elements):
    if e['id'] == 'Observation.value[x]':
        e['type'] = value_type
        elements.insert(i + 1, child)
        break
sd['differential'] = {'element': [
    {'id': 'Observation.value[x]', 'path': 'Observation.value[x]',
     'type': value_type}, child]}
with open(f'{OUT}/ig/StructureDefinition-value-simple-inline.json', 'w') as f:
    json.dump(sd, f, indent=1)
write('t7-inline-children-comparator',
      dict(plain, meta={'profile': [inline]},
           valueQuantity={'value': 1, 'comparator': '<'}))
