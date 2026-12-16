import 'dart:convert';
import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:test/test.dart';

/// Profiles a resource claims (meta.profile), and the slices they define,
/// checked as HL7's InstanceValidator checks them
/// (hapifhir/org.hl7.fhir.core 89a4df6d: the meta.profile loop in
/// validateResource, assignChildren, matchSlice, sliceMatches,
/// checkCardinalities), in its words (Messages.properties, same commit).
/// The profiles are hl7.fhir.r4b.core#4.3.0's, in test/fixtures/r4b; the
/// example is HL7's observation-example-respiratory-rate.json (CC0-1.0).
void main() {
  final cache = CanonicalResourceCache();
  for (final f in Directory('test/fixtures/r4b').listSync().whereType<File>()) {
    cache.see(
      JsonNode.resource(
        fhirJsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
      ),
    );
  }
  const engine = FhirValidationEngine(r4Validation);
  const vitalsigns = 'http://hl7.org/fhir/StructureDefinition/vitalsigns';
  const resprate = 'http://hl7.org/fhir/StructureDefinition/resprate';
  const deviceMetric =
      'http://hl7.org/fhir/StructureDefinition/devicemetricobservation';

  Map<String, dynamic> example() =>
      jsonDecode(
            File(
              'test/fixtures/r4b-examples/'
              'observation-example-respiratory-rate.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;

  Future<ValidationResults> validate(Map<String, dynamic> resource) =>
      engine.validateFhirMap(
        structureToValidate: resource,
        resourceCache: cache,
      );

  List<String> issues(ValidationResults r, String level) => [
    for (final d in r.toJson()[level] as List<ValidationDiagnostics>)
      '${d.path}: ${d.diagnostics}',
  ];
  List<String> errors(ValidationResults r) => issues(r, 'error');

  Map<String, dynamic> claiming(List<String> profiles) =>
      example()..['meta'] = {'profile': profiles};

  group('meta.profile', () {
    test('a profile that cannot be found is a warning', () async {
      final r = await validate(claiming(['http://example.org/no-such']));
      expect(
        issues(r, 'warning'),
        contains(
          'Observation.meta.profile[0]: Profile reference '
          "'http://example.org/no-such' has not been checked because it "
          'could not be found',
        ),
      );
    });

    test('a profile that is found is checked: its required slice', () async {
      // vitalsigns requires a category with the vital-signs code
      // (Observation.category:VSCat, min 1).
      final observation =
          example()
            ..['category'] = [
              {
                'coding': [
                  {
                    'system':
                        'http://terminology.hl7.org/CodeSystem/'
                        'observation-category',
                    'code': 'laboratory',
                  },
                ],
              },
            ];
      final r = await validate(observation);
      expect(
        errors(r),
        contains(
          "Observation: Slice 'Observation.category:VSCat': a matching "
          'slice is required, but not found (from $vitalsigns|4.3.0). Note '
          'that other slices are allowed in addition to this required slice',
        ),
      );
      // The category that is in no slice, under open slicing.
      expect(
        issues(r, 'information'),
        contains(
          'Observation.category[0]: This element does not match any known '
          'slice defined in the profile $vitalsigns|4.3.0 (this may not be '
          "a problem, but you should check that it's not intended to match "
          'a slice)',
        ),
      );
    });
  });

  group('slices', () {
    test('a required slice of an element that is absent', () async {
      // HL7's checkCardinalities counts every child definition, slices
      // included, whether or not anything matched it: no category at all
      // is both Observation.category's minimum and VSCat's.
      final r = await validate(claiming([vitalsigns])..remove('category'));
      // Both at the parent: HL7's checkCardinalities reports each at
      // stack.getLiteralPath(), the element's id in the text.
      const element =
          'Observation: Observation.category: minimum required = '
          '1, but only found 0 (from $vitalsigns|4.3.0)';
      const slice =
          "Observation: Slice 'Observation.category:VSCat': a matching "
          'slice is required, but not found (from $vitalsigns|4.3.0). '
          'Note that other slices are allowed in addition to this '
          'required slice';
      expect(errors(r), containsAll([element, slice]));
    });

    test('a primitive given only by its _name part is in its slice', () {
      // devicemetricobservation slices effective[x] by type, closed, and
      // requires effectiveDateTime; a dateTime with only an extension is
      // a dateTime (HL7's JsonParser joins name and _name).
      return validate(
        claiming([deviceMetric])
          ..remove('effectiveDateTime')
          ..['_effectiveDateTime'] = {
            'extension': [
              {
                'url':
                    'http://hl7.org/fhir/StructureDefinition/'
                    'data-absent-reason',
                'valueCode': 'unknown',
              },
            ],
          },
      ).then((r) => expect(errors(r), isNot(contains(_aboutSlicing))));
    });

    test("HL7's example is in its profiles' slices", () async {
      final r = await validate(claiming([vitalsigns, resprate]));
      expect(
        [...errors(r), ...issues(r, 'information')],
        isNot(contains(_aboutSlicing)),
      );
    });

    test('a slice holds no more values than its max', () async {
      final observation = claiming([vitalsigns]);
      final category = (observation['category'] as List).first;
      observation['category'] = [category, category];
      final r = await validate(observation);
      expect(
        errors(r),
        contains(
          'Observation: Observation.category:VSCat: max allowed = 1, but '
          'found 2 (from $vitalsigns|4.3.0)',
        ),
      );
    });

    test('the magic LOINC code of a base vital-sign profile', () async {
      final observation = claiming([resprate]);
      observation['code'] = {
        'coding': [
          {'system': 'http://loinc.org', 'code': '8867-4'},
        ],
      };
      final r = await validate(observation);
      expect(
        errors(r),
        contains(
          'Observation.code: RespRateCode: magic LOINC code 9279-1 required, '
          'but not found (from $resprate|4.3.0). Note that other Observation '
          'codes are allowed in addition to this required magic code',
        ),
      );
    });

    test("a value is checked against its slice's own definitions", () async {
      // resprate's Observation.value[x]:valueQuantity fixes code to /min.
      final observation = claiming([resprate]);
      (observation['valueQuantity'] as Map<String, dynamic>)['code'] = 'min';
      final r = await validate(observation);
      expect(
        errors(r),
        contains(
          // HL7's _DT_Fixed_Wrong: "Value is '{0}' but is fixed to '{1}'
          // in the profile {2}".
          contains(
            "Observation.valueQuantity.code: Value is 'min' but is fixed to "
            "'/min' in the profile",
          ),
        ),
      );
    });
  });

  group('closed and ordered slicing', () {
    // No R4B core profile slices a repeating element closed by value
    // without a resolve(): this one is built for the test, on Patient,
    // in the shape HL7's own profiles use (slicing on Observation.category
    // in vitalsigns).
    Map<String, dynamic> element(
      String id,
      int min,
      String max, [
      Map<String, dynamic> extra = const {},
    ]) => {
      'id': id,
      'path': id.replaceAll(RegExp(':[^.]*'), ''),
      if (id.contains(':')) 'sliceName': id.split(':').last.split('.').first,
      'min': min,
      'max': max,
      ...extra,
    };
    final patient =
        fhirJsonDecode(
              File(
                'test/fixtures/r4b/StructureDefinition-Patient.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final base = [
      for (final e in (patient['snapshot'] as Map)['element'] as List)
        e as Map<String, dynamic>,
    ];
    final snapshot = <Map<String, dynamic>>[];
    for (final e in base) {
      if (e['id'] == 'Patient.identifier') {
        snapshot
          ..add({
            ...e,
            'slicing': {
              'discriminator': [
                {'type': 'value', 'path': 'system'},
              ],
              'ordered': true,
              'rules': 'closed',
            },
          })
          ..add({
            ...element('Patient.identifier:mrn', 0, '1'),
            'type': e['type'],
          })
          ..add(
            element('Patient.identifier:mrn.system', 1, '1', {
              'type': [
                {'code': 'uri'},
              ],
              'fixedUri': 'urn:mrn',
            }),
          )
          ..add({
            ...element('Patient.identifier:ssn', 0, '1'),
            'type': e['type'],
          })
          ..add(
            element('Patient.identifier:ssn.system', 1, '1', {
              'type': [
                {'code': 'uri'},
              ],
              'fixedUri': 'urn:ssn',
            }),
          );
      } else {
        snapshot.add(e);
      }
    }
    const url = 'http://example.org/StructureDefinition/two-ids';
    cache.see(
      JsonNode.resource({
        'resourceType': 'StructureDefinition',
        'url': url,
        'name': 'TwoIds',
        'status': 'draft',
        'kind': 'resource',
        'abstract': false,
        'type': 'Patient',
        'baseDefinition': 'http://hl7.org/fhir/StructureDefinition/Patient',
        'derivation': 'constraint',
        'snapshot': {'element': snapshot},
      }),
    );
    Map<String, dynamic> withIds(List<String> systems) => {
      'resourceType': 'Patient',
      'meta': {
        'profile': [url],
      },
      'identifier': [
        for (final s in systems) {'system': s, 'value': '1'},
      ],
    };

    test('values in their slices, in order, are fine', () async {
      final r = await validate(withIds(['urn:mrn', 'urn:ssn']));
      expect(errors(r), isNot(contains(_aboutSlicing)));
    });

    test('a value in no slice is an error when slicing is closed', () async {
      final r = await validate(withIds(['urn:mrn', 'urn:other']));
      expect(
        errors(r),
        contains(
          'Patient.identifier[1]: This element does not match any known '
          'slice defined in the profile $url and slicing is CLOSED: '
          "Patient.identifier[1]: Does not match slice 'mrn' "
          "(discriminator: ('urn:mrn' in system)), Patient.identifier[1]: "
          "Does not match slice 'ssn' (discriminator: ('urn:ssn' in "
          'system))',
        ),
      );
    });

    test('slices out of order are an error when slicing is ordered', () async {
      final r = await validate(withIds(['urn:ssn', 'urn:mrn']));
      expect(
        errors(r),
        contains(
          'Patient.identifier[1]: As specified by profile $url, Element '
          "'identifier' is out of order in ordered slice",
        ),
      );
    });
  });

  group('a discriminator through resolve()', () {
    // lipidprofile slices DiagnosticReport.result by resolve().code,
    // ordered and closed; its LDL slice's code has a required binding, so
    // HL7's sliceMatches adds memberOf for it. No HL7 example claims
    // lipidprofile; this report is built for the test, its codes the
    // profiles' own (cholesterol, triglyceride, hdlcholesterol fixed or
    // pattern codes; LDL from lipid-ldl-codes).
    const lipid = 'http://hl7.org/fhir/StructureDefinition/lipidprofile';
    Map<String, dynamic> observation(String id, String code, [String? d]) => {
      'resourceType': 'Observation',
      'id': id,
      'status': 'final',
      'code': {
        'coding': [
          {
            'system': 'http://loinc.org',
            'code': code,
            if (d != null) 'display': d,
          },
        ],
      },
    };
    Map<String, dynamic> report(List<String> results) => {
      'resourceType': 'DiagnosticReport',
      'meta': {
        'profile': [lipid],
      },
      'contained': [
        observation(
          'chol',
          '35200-5',
          'Cholesterol [Moles/​volume] in Serum or Plasma',
        ),
        observation(
          'trig',
          '35217-9',
          'Triglyceride [Moles/​volume] in Serum or Plasma',
        ),
        observation('hdl', '2085-9', 'HDL Cholesterol'),
        observation('ldl', '18262-6'),
        observation('other', '1234-5'),
      ],
      'status': 'final',
      'code': {
        'coding': [
          {'system': 'http://loinc.org', 'code': '57698-3'},
        ],
      },
      'result': [
        for (final r in results) {'reference': '#$r'},
      ],
    };

    test('results in their slices, in order, the LDL one by memberOf', () {
      return validate(
        report(['chol', 'trig', 'hdl', 'ldl']),
      ).then((r) => expect(errors(r), isNot(contains(_aboutSlicing))));
    });

    test('results out of order', () async {
      final r = await validate(report(['trig', 'chol', 'hdl']));
      expect(
        errors(r),
        contains(
          'DiagnosticReport.result[1]: As specified by profile '
          "$lipid|4.3.0, Element 'result' is out of order in ordered slice",
        ),
      );
    });

    test('a result in no slice, slicing closed', () async {
      final r = await validate(report(['chol', 'trig', 'hdl', 'other']));
      expect(
        errors(r),
        contains(
          startsWith(
            'DiagnosticReport.result[3]: This element does not match any '
            'known slice defined in the profile $lipid|4.3.0 and slicing is '
            'CLOSED: ',
          ),
        ),
      );
    });
  });

  group(
    'a discriminator read through the definitions (evaluateDefinition)',
    () {
      // Profiles given as differentials, their snapshots generated, in the
      // shapes of HL7's validator tests jv-patient-good, bp and medstmt-ips
      // (fhir-test-cases validator/, 876e36e).
      Map<String, dynamic> profile(
        String url,
        String type,
        List<Object> elements,
      ) => {
        'resourceType': 'StructureDefinition',
        'url': url,
        'name': url.split('/').last.replaceAll('-', ''),
        'status': 'draft',
        'kind': type == 'Identifier' ? 'complex-type' : 'resource',
        'abstract': false,
        'type': type,
        'baseDefinition': 'http://hl7.org/fhir/StructureDefinition/$type',
        'derivation': 'constraint',
        'differential': {'element': elements},
      };
      const sor = 'http://example.org/StructureDefinition/sor-identifier';
      const gp = 'http://example.org/StructureDefinition/gp-by-sor';
      const bp = 'http://example.org/StructureDefinition/bp-components';
      const effective = 'http://example.org/StructureDefinition/effective-ext';
      for (final p in [
        profile(sor, 'Identifier', [
          {
            'id': 'Identifier.system',
            'path': 'Identifier.system',
            'min': 1,
            'fixedUri': 'urn:sor',
          },
        ]),
        profile(gp, 'Patient', [
          {
            'id': 'Patient.generalPractitioner',
            'path': 'Patient.generalPractitioner',
            'slicing': {
              'discriminator': [
                {'type': 'value', 'path': 'identifier.system'},
              ],
              'rules': 'closed',
            },
          },
          {
            'id': 'Patient.generalPractitioner:sor',
            'path': 'Patient.generalPractitioner',
            'sliceName': 'sor',
          },
          {
            'id': 'Patient.generalPractitioner:sor.identifier',
            'path': 'Patient.generalPractitioner.identifier',
            'type': [
              {
                'code': 'Identifier',
                'profile': [sor],
              },
            ],
          },
        ]),
        profile(bp, 'Observation', [
          {
            'id': 'Observation.component',
            'path': 'Observation.component',
            'slicing': {
              'discriminator': [
                {'type': 'value', 'path': 'code.coding.code'},
              ],
              'rules': 'closed',
            },
          },
          {
            'id': 'Observation.component:systolic',
            'path': 'Observation.component',
            'sliceName': 'systolic',
          },
          {
            'id': 'Observation.component:systolic.code.coding',
            'path': 'Observation.component.code.coding',
            'slicing': {
              'discriminator': [
                {'type': 'value', 'path': 'code'},
              ],
              'rules': 'open',
            },
          },
          {
            'id': 'Observation.component:systolic.code.coding:loinc',
            'path': 'Observation.component.code.coding',
            'sliceName': 'loinc',
            'min': 1,
            'max': '1',
          },
          {
            'id': 'Observation.component:systolic.code.coding:loinc.code',
            'path': 'Observation.component.code.coding.code',
            'min': 1,
            'fixedCode': '8480-6',
          },
        ]),
        profile(effective, 'Observation', [
          {
            'id': 'Observation.effective[x].extension',
            'path': 'Observation.effective[x].extension',
            'max': '1',
          },
        ]),
      ]) {
        cache.see(JsonNode.resource(p));
      }

      test("through a type's profile (fetchStructureByType)", () async {
        Map<String, dynamic> patient(String system) => {
          'resourceType': 'Patient',
          'meta': {
            'profile': [gp],
          },
          'generalPractitioner': [
            {
              'identifier': {'system': system, 'value': '1'},
            },
          ],
        };
        expect(errors(await validate(patient('urn:sor'))), isEmpty);
        expect(
          errors(await validate(patient('urn:other'))),
          contains(contains('does not match any known slice')),
        );
      });

      test('through a sliced element: its mandatory slice', () async {
        // pickMandatorySlice: code.coding is sliced, so the discriminator
        // goes on through code.coding:loinc (min 1) to its fixed code.
        Map<String, dynamic> observation(String code) => {
          'resourceType': 'Observation',
          'meta': {
            'profile': [bp],
          },
          'status': 'final',
          'code': {'text': 'bp'},
          'component': [
            {
              'code': {
                'coding': [
                  {'system': 'http://loinc.org', 'code': code},
                ],
              },
            },
          ],
        };
        expect(errors(await validate(observation('8480-6'))), isEmpty);
        expect(
          errors(await validate(observation('0000-0'))),
          contains(contains('does not match any known slice')),
        );
      });

      test("a choice left open: the value's type adds its children", () async {
        // mergeChildLists: effective[x] spells out only id and extension;
        // a Period's start comes from Period.
        Map<String, dynamic> observation(Map<String, dynamic> period) => {
          'resourceType': 'Observation',
          'meta': {
            'profile': [effective],
          },
          'status': 'final',
          'code': {'text': 'x'},
          'effectivePeriod': period,
        };
        expect(
          errors(await validate(observation({'start': '2014-01-01'}))),
          isEmpty,
        );
        expect(
          errors(await validate(observation({'begin': '2014-01-01'}))),
          contains(contains('Element not found')),
        );
      });

      test(
        'a sliced child in the middle of the path: its first slice',
        () async {
          // evaluateDefinition takes the first child that matches and is not
          // itself sliced, so code.coding gives code.coding:first (min 0,
          // ahead of code.coding:second, min 1).
          const url = 'http://example.org/StructureDefinition/first-slice';
          cache.see(
            JsonNode.resource(
              profile(url, 'Observation', [
                {
                  'id': 'Observation.component',
                  'path': 'Observation.component',
                  'slicing': {
                    'discriminator': [
                      {'type': 'value', 'path': 'code.coding.code'},
                    ],
                    'rules': 'closed',
                  },
                },
                {
                  'id': 'Observation.component:c',
                  'path': 'Observation.component',
                  'sliceName': 'c',
                },
                {
                  'id': 'Observation.component:c.code.coding',
                  'path': 'Observation.component.code.coding',
                  'slicing': {
                    'discriminator': [
                      {'type': 'value', 'path': 'code'},
                    ],
                    'rules': 'open',
                  },
                },
                {
                  'id': 'Observation.component:c.code.coding:first',
                  'path': 'Observation.component.code.coding',
                  'sliceName': 'first',
                },
                {
                  'id': 'Observation.component:c.code.coding:first.code',
                  'path': 'Observation.component.code.coding.code',
                  'fixedCode': 'one',
                },
                {
                  'id': 'Observation.component:c.code.coding:second',
                  'path': 'Observation.component.code.coding',
                  'sliceName': 'second',
                  'min': 1,
                },
                {
                  'id': 'Observation.component:c.code.coding:second.code',
                  'path': 'Observation.component.code.coding.code',
                  'fixedCode': 'two',
                },
              ]),
            ),
          );
          Map<String, dynamic> observation(String code) => {
            'resourceType': 'Observation',
            'meta': {
              'profile': [url],
            },
            'status': 'final',
            'code': {'text': 'x'},
            'component': [
              {
                'code': {
                  'coding': [
                    {'system': 'urn:x', 'code': code},
                    if (code == 'one') {'system': 'urn:x', 'code': 'two'},
                  ],
                },
              },
            ],
          };
          expect(errors(await validate(observation('one'))), isEmpty);
          expect(
            errors(await validate(observation('two'))),
            contains(contains('does not match any known slice')),
          );
        },
      );

      test(
        "a choice's children added from its type: a parser error once",
        () async {
          // validateElement checks the merged list against the profile. A
          // Period's start given twice is a problem HL7's JSON parser
          // reports, once: validator_cli 7.0.2 on this profile and
          // resource gives one error at the start, with no profile's url.
          final r = await validate({
            'resourceType': 'Observation',
            'meta': {
              'profile': [effective],
            },
            'status': 'final',
            'code': {'text': 'x'},
            'effectivePeriod': {
              'start': ['2014-01-01', '2014-01-02'],
            },
          });
          expect(
            errors(r).where((e) => e.contains('effectivePeriod.start')),
            [contains('This property must be a simple value, not an Array')],
          );
        },
      );

      test(
        'ofType() of a type the slice does not have: no criterion',
        () async {
          // evaluateDefinition, okToNotResolve: for the patient slice,
          // resource.ofType(Observation).code reaches nothing, and that is not
          // an error; the type discriminator tells it apart.
          const coded = 'http://example.org/StructureDefinition/coded-obs';
          const bundle = 'http://example.org/StructureDefinition/typed-bundle';
          cache
            ..see(
              JsonNode.resource(
                profile(coded, 'Observation', [
                  {
                    'id': 'Observation.code',
                    'path': 'Observation.code',
                    'patternCodeableConcept': {
                      'coding': [
                        {'system': 'urn:x', 'code': 'c'},
                      ],
                    },
                  },
                ]),
              ),
            )
            ..see(
              JsonNode.resource(
                profile(bundle, 'Bundle', [
                  {
                    'id': 'Bundle.entry',
                    'path': 'Bundle.entry',
                    'slicing': {
                      'discriminator': [
                        {'type': 'type', 'path': 'resource'},
                        {
                          'type': 'value',
                          'path': 'resource.ofType(Observation).code',
                        },
                      ],
                      'rules': 'open',
                    },
                  },
                  {
                    'id': 'Bundle.entry:patient',
                    'path': 'Bundle.entry',
                    'sliceName': 'patient',
                  },
                  {
                    'id': 'Bundle.entry:patient.resource',
                    'path': 'Bundle.entry.resource',
                    'type': [
                      {'code': 'Patient'},
                    ],
                  },
                  {
                    'id': 'Bundle.entry:obs',
                    'path': 'Bundle.entry',
                    'sliceName': 'obs',
                  },
                  {
                    'id': 'Bundle.entry:obs.resource',
                    'path': 'Bundle.entry.resource',
                    'type': [
                      {
                        'code': 'Observation',
                        'profile': [coded],
                      },
                    ],
                  },
                ]),
              ),
            );
          final r = await validate({
            'resourceType': 'Bundle',
            'meta': {
              'profile': [bundle],
            },
            'type': 'collection',
            'entry': [
              {
                'fullUrl': 'urn:uuid:9e1f3a4c-0b6e-4d1a-8c2f-1a2b3c4d5e6f',
                'resource': {'resourceType': 'Patient'},
              },
            ],
          });
          expect(errors(r), isNot(contains(contains('Slicing cannot be'))));
        },
      );

      group('ofType() on a choice, and a sliced starting element', () {
        const ucum = 'http://example.org/StructureDefinition/ucum-quantity';
        const byUnit = 'http://example.org/StructureDefinition/by-unit';
        const byUnitOpen = 'http://example.org/StructureDefinition/by-unit-x';
        const resliced = 'http://example.org/StructureDefinition/resliced';
        const unsure = 'http://example.org/StructureDefinition/unsure';
        Map<String, dynamic> component(String url, String discriminator) =>
            profile(url, 'Observation', [
              {
                'id': 'Observation.component',
                'path': 'Observation.component',
                'slicing': {
                  'discriminator': [
                    {'type': 'value', 'path': discriminator},
                  ],
                  'rules': 'closed',
                },
              },
              {
                'id': 'Observation.component:q',
                'path': 'Observation.component',
                'sliceName': 'q',
              },
              {
                'id': 'Observation.component:q.value[x]',
                'path': 'Observation.component.value[x]',
                'type': [
                  {
                    'code': 'Quantity',
                    'profile': [ucum],
                  },
                  {'code': 'string'},
                ],
              },
            ]);
        // A slice that is itself sliced is kept in a published snapshot
        // only: HL7's generator drops the slicing (validator_cli 7.0.10
        // snapshot, 2026-12-10), as ours does. So this one is a snapshot,
        // the base Patient's with the slices put in after identifier.
        Map<String, dynamic> identifiers(String url, int resliceMin) {
          final patient =
              fhirJsonDecode(
                    File(
                      'test/fixtures/r4b/StructureDefinition-Patient.json',
                    ).readAsStringSync(),
                  )
                  as Map<String, dynamic>;
          final snapshot = <Map<String, dynamic>>[];
          for (final e in (patient['snapshot'] as Map)['element'] as List) {
            final element = e as Map<String, dynamic>;
            if (element['id'] != 'Patient.identifier') {
              snapshot.add(element);
              continue;
            }
            snapshot.addAll([
              {
                ...element,
                'slicing': {
                  'discriminator': [
                    {'type': 'value', 'path': 'system'},
                  ],
                  'rules': 'closed',
                },
              },
              {
                ...element,
                'id': 'Patient.identifier:a',
                'sliceName': 'a',
                'slicing': {
                  'discriminator': [
                    {'type': 'value', 'path': 'value'},
                  ],
                  'rules': 'open',
                },
              },
              {
                ...element,
                'id': 'Patient.identifier:a/r',
                'sliceName': 'a/r',
                'min': resliceMin,
              },
              {
                'id': 'Patient.identifier:a/r.system',
                'path': 'Patient.identifier.system',
                'min': 0,
                'max': '1',
                'type': [
                  {'code': 'uri'},
                ],
                'fixedUri': 'urn:r',
              },
            ]);
          }
          return {
            ...profile(url, 'Patient', const []),
            'snapshot': {'element': snapshot},
          }..remove('differential');
        }

        cache
          ..see(
            JsonNode.resource(
              profile(ucum, 'Quantity', [
                {
                  'id': 'Quantity.system',
                  'path': 'Quantity.system',
                  'fixedUri': 'http://unitsofmeasure.org',
                },
              ]),
            ),
          )
          ..see(
            JsonNode.resource(
              component(byUnit, 'value.ofType(Quantity).system'),
            ),
          )
          ..see(JsonNode.resource(component(byUnitOpen, 'value.system')))
          ..see(JsonNode.resource(identifiers(resliced, 1)))
          ..see(JsonNode.resource(identifiers(unsure, 0)));

        Map<String, dynamic> observation(String url, String system) => {
          'resourceType': 'Observation',
          'meta': {
            'profile': [url],
          },
          'status': 'final',
          'code': {'text': 'x'},
          'component': [
            {
              'code': {'text': 'y'},
              'valueQuantity': {'value': 1, 'system': system, 'code': 'mg'},
            },
          ],
        };
        Map<String, dynamic> patient(String url, String system) => {
          'resourceType': 'Patient',
          'meta': {
            'profile': [url],
          },
          'identifier': [
            {'system': system, 'value': '1'},
          ],
        };

        test('ofType() keeps the type it chose (getTypes)', () async {
          // value[x] keeps two types and no type slice: ofType(Quantity)
          // narrows it to Quantity, whose profile fixes system.
          expect(
            errors(
              await validate(
                observation(byUnit, 'http://unitsofmeasure.org'),
              ),
            ),
            isEmpty,
          );
          expect(
            errors(await validate(observation(byUnit, 'urn:other'))),
            contains(contains('does not match any known slice')),
          );
        });
        test('without ofType(), two types and no children is an error', () {
          return validate(observation(byUnitOpen, 'urn:other')).then(
            (r) => expect(
              errors(r),
              contains(
                contains(
                  'Error in discriminator at '
                  'Observation.component:q.value[x]: no children, 2 types',
                ),
              ),
            ),
          );
        });
        test('a resliced slice goes on from its reslice with min > 0', () {
          // pickMandatorySlice over getSliceList: identifier:a is sliced,
          // so system is read from identifier:a/r (min 1).
          return Future.wait([
            validate(patient(resliced, 'urn:r')),
            validate(patient(resliced, 'urn:other')),
          ]).then((r) {
            expect(errors(r[0]), isNot(contains(contains('Slicing'))));
            expect(
              errors(r[0]),
              isNot(contains(contains('does not match any known slice'))),
            );
            expect(
              errors(r[1]),
              contains(contains('does not match any known slice')),
            );
          });
        });
        test('a sliced slice with no reslice of min > 0 is an error', () {
          return validate(patient(unsure, 'urn:r')).then(
            (r) => expect(
              errors(r),
              contains(
                contains(
                  'Error in discriminator at Patient.identifier:a: found a '
                  'sliced element',
                ),
              ),
            ),
          );
        });
      });
    },
  );

  group('a resource element narrowed to more than one type', () {
    // HL7's type-slicing-multiple (fhir-test-cases validator/, 876e36e),
    // which HL7 passes: Bundle.entry sliced by the type of its resource,
    // one slice allowing Practitioner or PractitionerRole. HL7's
    // checkChildByDefinition (org.hl7.fhir.core 7.0.2) reads a value of an
    // element with more than one type, when it is a resource, as its own
    // type (`ei.getElement().isResource()` → `fhirType()`).
    const url = 'http://example.org/StructureDefinition/type-slicing-multiple';
    cache.see(
      JsonNode.resource({
        'resourceType': 'StructureDefinition',
        'url': url,
        'name': 'TypeSlicingMultiple',
        'status': 'draft',
        'kind': 'resource',
        'abstract': false,
        'type': 'Bundle',
        'baseDefinition': 'http://hl7.org/fhir/StructureDefinition/Bundle',
        'derivation': 'constraint',
        'differential': {
          'element': [
            {
              'id': 'Bundle.entry',
              'path': 'Bundle.entry',
              'slicing': {
                'discriminator': [
                  {'type': 'type', 'path': 'resource'},
                ],
                'rules': 'open',
              },
            },
            {
              'id': 'Bundle.entry:patient',
              'path': 'Bundle.entry',
              'sliceName': 'patient',
              'min': 1,
              'max': '1',
            },
            {
              'id': 'Bundle.entry:patient.resource',
              'path': 'Bundle.entry.resource',
              'type': [
                {'code': 'Patient'},
              ],
            },
            {
              'id': 'Bundle.entry:practitioner',
              'path': 'Bundle.entry',
              'sliceName': 'practitioner',
              'min': 1,
              'max': '2',
            },
            {
              'id': 'Bundle.entry:practitioner.resource',
              'path': 'Bundle.entry.resource',
              'type': [
                {'code': 'Practitioner'},
                {'code': 'PractitionerRole'},
              ],
            },
          ],
        },
      }),
    );
    Map<String, dynamic> bundle(List<Map<String, dynamic>> resources) => {
      'resourceType': 'Bundle',
      'meta': {
        'profile': [url],
      },
      'type': 'collection',
      'entry': [
        for (final r in resources) {'resource': r},
      ],
    };

    test('each is read as its own type', () async {
      final r = await validate(
        bundle([
          {'resourceType': 'Patient'},
          {'resourceType': 'Practitioner'},
          {'resourceType': 'PractitionerRole'},
        ]),
      );
      expect(errors(r), isEmpty);
    });
    test('and still checked as that type', () async {
      final r = await validate(
        bundle([
          {'resourceType': 'Patient'},
          {'resourceType': 'Practitioner', 'nonsense': 1},
        ]),
      );
      expect(
        errors(r),
        contains(
          contains('Bundle.entry[1].resource.nonsense: Element not found'),
        ),
      );
    });
  });

  group('a resource held where a profile names its types', () {
    // HL7's checkChildByDefinition and validateContains
    // (InstanceValidator.java, org.hl7.fhir.core 7.0.2), each message as
    // validator_cli 7.0.2 gives it for the same profile and Bundle.
    const one = 'http://example.org/StructureDefinition/entry-practitioner';
    const two = 'http://example.org/StructureDefinition/entry-two';
    const profiled = 'http://example.org/StructureDefinition/entry-profiled';
    const practA = 'http://example.org/StructureDefinition/practitioner-a';
    const practB = 'http://example.org/StructureDefinition/practitioner-b';
    const either = 'http://example.org/StructureDefinition/entry-either';
    const missing = 'http://example.org/StructureDefinition/missing';
    const lost = 'http://example.org/StructureDefinition/entry-lost';
    const outcome = 'http://example.org/StructureDefinition/outcome-lost';
    Map<String, dynamic> narrowing(String url, List<Object> types) => {
      'resourceType': 'StructureDefinition',
      'url': url,
      'name': url.split('/').last.replaceAll('-', ''),
      'status': 'draft',
      'kind': 'resource',
      'abstract': false,
      'type': 'Bundle',
      'baseDefinition': 'http://hl7.org/fhir/StructureDefinition/Bundle',
      'derivation': 'constraint',
      'differential': {
        'element': [
          {
            'id': 'Bundle.entry.resource',
            'path': 'Bundle.entry.resource',
            'type': types,
          },
        ],
      },
    };
    for (final sd in [
      narrowing(one, [
        {'code': 'Practitioner'},
      ]),
      narrowing(two, [
        {'code': 'Practitioner'},
        {'code': 'PractitionerRole'},
      ]),
      narrowing(profiled, [
        {
          'code': 'Practitioner',
          'profile': [practA],
        },
        {'code': 'PractitionerRole'},
      ]),
      narrowing(either, [
        {
          'code': 'Resource',
          'profile': [practA, practB],
        },
      ]),
      narrowing(lost, [
        {
          'code': 'Practitioner',
          'profile': [missing],
        },
      ]),
      {
        ...narrowing(outcome, []),
        'differential': {
          'element': [
            {
              'id': 'Bundle.entry.response.outcome',
              'path': 'Bundle.entry.response.outcome',
              'type': [
                {
                  'code': 'OperationOutcome',
                  'profile': [missing],
                },
              ],
            },
          ],
        },
      },
      {
        'resourceType': 'StructureDefinition',
        'url': practB,
        'name': 'PractitionerB',
        'status': 'draft',
        'kind': 'resource',
        'abstract': false,
        'type': 'Practitioner',
        'baseDefinition':
            'http://hl7.org/fhir/StructureDefinition/Practitioner',
        'derivation': 'constraint',
        'differential': {
          'element': [
            {
              'id': 'Practitioner.active',
              'path': 'Practitioner.active',
              'min': 1,
            },
          ],
        },
      },
      {
        'resourceType': 'StructureDefinition',
        'url': practA,
        'name': 'PractitionerA',
        'status': 'draft',
        'kind': 'resource',
        'abstract': false,
        'type': 'Practitioner',
        'baseDefinition':
            'http://hl7.org/fhir/StructureDefinition/Practitioner',
        'derivation': 'constraint',
        'differential': {
          'element': [
            {
              'id': 'Practitioner.gender',
              'path': 'Practitioner.gender',
              'min': 1,
            },
          ],
        },
      },
    ]) {
      cache.see(JsonNode.resource(sd));
    }
    Map<String, dynamic> holding(String url, Map<String, dynamic> resource) => {
      'resourceType': 'Bundle',
      'meta': {
        'profile': [url],
      },
      'type': 'collection',
      'entry': [
        {'resource': resource},
      ],
    };
    final observation = {
      'resourceType': 'Observation',
      'status': 'final',
      'code': {'text': 'x'},
    };

    const at = 'Bundle.entry[0].resource';
    String notAllowed(String allowed) =>
        "$at: The type 'Observation' is not valid - no resources allowed "
        'here (allowed = $allowed)';

    const wrongType =
        "$at: The Profile '$one' definition allows for the type Practitioner "
        'but found type Observation';
    const noGender =
        '$at: Practitioner.gender: minimum required = 1, but only found 0 '
        '(from $practA)';

    test('a type none of several allows', () async {
      final r = await validate(holding(two, observation));
      expect(errors(r), [
        notAllowed('Practitioner, PractitionerRole'),
        '$at: Unknown type Observation',
      ]);
    });
    test('a type the one type is not', () async {
      final r = await validate(holding(one, observation));
      expect(errors(r), [
        wrongType,
        notAllowed('Practitioner'),
      ]);
    });
    test('the profile an allowed type names', () async {
      final r = await validate(
        holding(profiled, {'resourceType': 'Practitioner'}),
      );
      expect(errors(r), [
        noGender,
      ]);
      expect(
        errors(
          await validate(
            holding(profiled, {
              'resourceType': 'Practitioner',
              'gender': 'male',
            }),
          ),
        ),
        isEmpty,
      );
    });

    // Each against validator_cli 7.0.2, all severities but warnings.
    List<String> told(ValidationResults r) => [
      ...errors(r),
      ...issues(r, 'information'),
    ];
    const gender =
        'Practitioner.gender: minimum required = 1, but only found 0 '
        '(from $practA)';
    const active =
        'Practitioner.active: minimum required = 1, but only found 0 '
        '(from $practB)';
    String marked(String message, String url, String name) =>
        '$at: $message (validating against $url [$name])';

    test('one of several profiles, when none holds', () async {
      final r = await validate(
        holding(either, {'resourceType': 'Practitioner'}),
      );
      const none =
          '$at: The entry resource did not match any of the allowed '
          'profiles (Type Resource: $practA, $practB)';
      const noMatch =
          '$at: Unable to find a match for the specified profile among '
          'choices: $practA, $practB';
      String because(String url, String message) =>
          '$at: The entry resource did not match the profile $url '
          'because: $message';
      expect(
        told(r),
        unorderedEquals([
          none,
          noMatch,
          marked(gender, practA, 'PractitionerA'),
          marked(active, practB, 'PractitionerB'),
          because(practA, gender),
          because(practB, active),
        ]),
      );
    });
    test('one of several profiles, when both hold', () async {
      final r = await validate(
        holding(either, {
          'resourceType': 'Practitioner',
          'active': true,
          'gender': 'male',
        }),
      );
      const both =
          '$at: The entry resource matched more than one of the allowed '
          'profiles ($practA, $practB)';
      expect(told(r), [both]);
    });
    test('one of several profiles, when one holds', () async {
      final r = await validate(
        holding(either, {'resourceType': 'Practitioner', 'active': true}),
      );
      expect(told(r), isEmpty);
    });
    test("a type's profile that cannot be found", () async {
      final r = await validate(
        holding(lost, {'resourceType': 'Practitioner'}),
      );
      const notFound =
          '$at: Specified profile $missing not found for entry resource of '
          "type 'entry'";
      expect(errors(r), [notFound, '$at: Unknown profile $missing']);
    });
    test('an outcome, named as HL7 names it', () async {
      final r = await validate({
        'resourceType': 'Bundle',
        'meta': {
          'profile': [outcome],
        },
        'type': 'batch-response',
        'entry': [
          {
            'response': {
              'status': '200',
              'outcome': {
                'resourceType': 'OperationOutcome',
                'issue': [
                  {'severity': 'information', 'code': 'informational'},
                ],
              },
            },
          },
        ],
      });
      const here = 'Bundle.entry[0].response.outcome';
      const notFound =
          '$here: Specified profile $missing not found for outcome resource '
          "of type 'outcome'";
      expect(errors(r), [notFound, '$here: Unknown profile $missing']);
    });
    test('a type a profile of Resource does not allow', () async {
      final r = await validate(holding(either, observation));
      expect(
        errors(r),
        contains(
          "$at: The type 'Observation' is not valid - must be Practitioner "
          '(allowed = {2})',
        ),
      );
    });
  });

  group('a slice picked by the profile its resource conforms to', () {
    // HL7's profile-slicing-multiple and profile-slicing-multipleb
    // (fhir-test-cases validator/, 876e36e; outcomes/java): Bundle.entry
    // sliced by the profile of its resource. HL7's sliceMatches builds
    // `resource.conformsTo(...)` for a profile discriminator, and
    // conformsToProfile (InstanceValidator 7.0.2, line 431) validates the
    // resource with validateResource, which fails a resource of another
    // type than the profile's (VALIDATION_VAL_PROFILE_WRONGTYPE, line
    // 9025). HL7 reports nothing for the first case and, for the second,
    // only "Bundle.entry:myslicename2: max allowed = 1, but found 2".
    const base = 'http://example.org/StructureDefinition/profile-slicing';
    Map<String, dynamic> activeRequired(String type) => {
      'resourceType': 'StructureDefinition',
      'url': '$base-$type',
      'name': 'Active$type',
      'status': 'draft',
      'kind': 'resource',
      'abstract': false,
      'type': type,
      'baseDefinition': 'http://hl7.org/fhir/StructureDefinition/$type',
      'derivation': 'constraint',
      'differential': {
        'element': [
          {'id': '$type.active', 'path': '$type.active', 'min': 1},
        ],
      },
    };
    for (final type in ['Patient', 'Practitioner', 'PractitionerRole']) {
      cache.see(JsonNode.resource(activeRequired(type)));
    }
    String bundleProfile(String max) {
      final url = '$base-bundle-$max';
      cache.see(
        JsonNode.resource({
          'resourceType': 'StructureDefinition',
          'url': url,
          'name': 'ProfileSlicing$max',
          'status': 'draft',
          'kind': 'resource',
          'abstract': false,
          'type': 'Bundle',
          'baseDefinition': 'http://hl7.org/fhir/StructureDefinition/Bundle',
          'derivation': 'constraint',
          'differential': {
            'element': [
              {
                'id': 'Bundle.entry',
                'path': 'Bundle.entry',
                'slicing': {
                  'discriminator': [
                    {'type': 'profile', 'path': 'resource'},
                  ],
                  'rules': 'open',
                },
              },
              {
                'id': 'Bundle.entry:patient',
                'path': 'Bundle.entry',
                'sliceName': 'patient',
                'min': 1,
                'max': '1',
              },
              {
                'id': 'Bundle.entry:patient.resource',
                'path': 'Bundle.entry.resource',
                'type': [
                  {
                    'code': 'Patient',
                    'profile': ['$base-Patient'],
                  },
                ],
              },
              {
                'id': 'Bundle.entry:practitioner',
                'path': 'Bundle.entry',
                'sliceName': 'practitioner',
                'min': 1,
                'max': max,
              },
              {
                'id': 'Bundle.entry:practitioner.resource',
                'path': 'Bundle.entry.resource',
                'type': [
                  {
                    'code': 'Practitioner',
                    'profile': ['$base-Practitioner'],
                  },
                  {
                    'code': 'PractitionerRole',
                    'profile': ['$base-PractitionerRole'],
                  },
                ],
              },
            ],
          },
        }),
      );
      return url;
    }

    final two = bundleProfile('2');
    final one = bundleProfile('1');
    // A Patient profile that also requires gender, claimed by the Patient
    // in the third test.
    const gender = '$base-gender';
    cache.see(
      JsonNode.resource(
        activeRequired('Patient')
          ..['url'] = gender
          ..['name'] = 'GenderPatient'
          ..['differential'] = {
            'element': [
              {'id': 'Patient.gender', 'path': 'Patient.gender', 'min': 1},
            ],
          },
      ),
    );
    Map<String, dynamic> bundle(
      String profile, {
      List<String> patientClaims = const [],
    }) => {
      'resourceType': 'Bundle',
      'meta': {
        'profile': [profile],
      },
      'type': 'collection',
      'entry': <Map<String, dynamic>>[
        for (final type in ['Patient', 'Practitioner', 'PractitionerRole'])
          {
            'resource': {
              'resourceType': type,
              'active': true,
              if (type == 'Patient' && patientClaims.isNotEmpty)
                'meta': {'profile': patientClaims},
            },
          },
      ],
    };

    test('each resource is in the one slice its type allows', () async {
      final r = await validate(bundle(two));
      expect(errors(r), isEmpty);
    });
    test('so a slice can hold too many', () async {
      final r = await validate(bundle(one));
      const max = 'Bundle.entry:practitioner: max allowed = 1, but found 2';
      expect(errors(r), ['Bundle: $max (from $one)']);
    });
    test('a resource whose own profile fails conforms to nothing', () async {
      // conformsToProfile's validateResource also checks the resource's
      // meta.profile (start, InstanceValidator 7.0.2). validator_cli 7.0.2,
      // run on these same profiles with the bundle profile named, gave
      // two errors: the patient slice required but not found, at Bundle,
      // and Patient.gender below its minimum, at Bundle.entry[0].resource.
      final r = await validate(bundle(two, patientClaims: [gender]));
      expect(errors(r), hasLength(2));
      expect(
        errors(r),
        contains(
          allOf(
            startsWith('Bundle: '),
            contains("Slice 'Bundle.entry:patient': a matching slice is"),
          ),
        ),
      );
      expect(
        errors(r),
        contains(
          allOf(
            startsWith('Bundle.entry[0].resource'),
            contains('minimum required = 1, but only found 0'),
          ),
        ),
      );
    });
    // conformsToProfile collects only what validateResource reports; what
    // HL7's JSON parser reports (an unrecognized property) is not among it.
    // validator_cli 7.0.2 on these profiles: a Patient entry with an
    // unknown property still fills the patient slice (its one error is the
    // property), and so does a Bundle entry whose first entry is a Patient
    // (validateResource tries the first entry of a Bundle), whether or not
    // a later entry in it has an unknown property.
    Map<String, dynamic> withPatient(Map<String, dynamic> patient) {
      final b = bundle(two);
      (b['entry'] as List<Map<String, dynamic>>)[0] = {'resource': patient};
      return b;
    }

    final patientSlice = contains("Slice 'Bundle.entry:patient'");
    test('a parser error does not stop a resource conforming', () async {
      final r = await validate(
        withPatient({'resourceType': 'Patient', 'active': true, 'bogus': 1}),
      );
      // HL7's parser reports the property once.
      expect(errors(r), [contains('bogus')]);
    });
    test('a parser error at a primitive is reported once', () async {
      // validator_cli 7.0.2, a Patient claiming a profile with an object
      // for birthDate: one error, at Patient.birthDate.
      final r = await validate(
        withPatient({
          'resourceType': 'Patient',
          'active': true,
          'birthDate': {'x': 1},
        }),
      );
      expect(errors(r), [
        startsWith(
          'Bundle.entry[0].resource.birthDate: This property must be a '
          'simple value, not an Object',
        ),
      ]);
    });
    test("a Bundle conforms by its first entry, as HL7's does", () async {
      for (final later in [
        {'resourceType': 'Patient', 'active': true},
        {'resourceType': 'Patient', 'active': true, 'bogus': 1},
      ]) {
        final r = await validate(
          withPatient({
            'resourceType': 'Bundle',
            'type': 'collection',
            'entry': [
              {
                'resource': {'resourceType': 'Patient', 'active': true},
              },
              {'resource': later},
            ],
          }),
        );
        expect(errors(r), isNot(contains(patientSlice)));
      }
    });
  });
  group("a slice's children where the snapshot's ids are wrong", () {
    // colonoscopyreport.no#0.7.4's GastronetBundle snapshot gives each
    // Bundle.entry slice's children the unsliced element's ids
    // (`Bundle.entry.fullUrl` after `Bundle.entry:Colonoscopy`). HL7's
    // ProfileUtilities.getChildMap (org.hl7.fhir.core 7.0.2) finds a
    // snapshot element's children by place, the elements after it one
    // step inside its path, so HL7's validator reads them as the slice's
    // and reports nothing of the entry's fullUrl (fhir-test-cases
    // no.gastronet, outcomes/java).
    const url = 'http://example.org/StructureDefinition/wrong-slice-ids';
    final base =
        jsonDecode(
              File(
                'test/fixtures/r4b/StructureDefinition-Bundle.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final elements = [
      for (final e in (base['snapshot'] as Map)['element'] as List)
        Map<String, dynamic>.of(e as Map<String, dynamic>),
    ];
    final entryAt = elements.indexWhere((e) => e['id'] == 'Bundle.entry');
    final entryEnd = elements.indexWhere(
      (e) => !(e['path'] as String).startsWith('Bundle.entry'),
      entryAt + 1,
    );
    final entry = elements[entryAt];
    final inside = elements.sublist(entryAt + 1, entryEnd);
    entry['slicing'] = {
      'discriminator': [
        {'type': 'exists', 'path': 'resource'},
      ],
      'rules': 'open',
    };
    final slice = [
      {...entry, 'id': 'Bundle.entry:held', 'sliceName': 'held'}
        ..remove('slicing'),
      for (final e in inside)
        if (e['id'] == 'Bundle.entry.resource')
          {...e, 'id': 'Bundle.entry:held.resource', 'min': 1}
        else
          // The unsliced element's id, as in GastronetBundle.
          {...e},
    ];
    elements.insertAll(entryEnd, slice);
    cache.see(
      JsonNode.resource(
        {
          ...base,
          'id': 'wrong-slice-ids',
          'url': url,
          'name': 'WrongSliceIds',
          'derivation': 'constraint',
          'baseDefinition': 'http://hl7.org/fhir/StructureDefinition/Bundle',
          'snapshot': {'element': elements},
        }..remove('differential'),
      ),
    );

    test("an entry in the slice keeps the entry's elements", () async {
      final r = await validate({
        'resourceType': 'Bundle',
        'meta': {
          'profile': [url],
        },
        'type': 'collection',
        'entry': [
          {
            'fullUrl': 'urn:uuid:b7b795c0-9343-41b4-910b-361c93d5497c',
            'resource': {'resourceType': 'Patient', 'active': true},
          },
        ],
      });
      expect(errors(r), isEmpty);
    });
  });
  group("a snapshot element's children, found by place", () {
    // ProfileUtilities.getChildMap (org.hl7.fhir.core 7.0.2): the elements
    // after an element one step inside its path, up to the first that is
    // not inside it; cached by id, an element with none included.
    Map<String, dynamic> e(String id, String path) => {
      'id': id,
      'path': path,
    };
    final definitions = Definitions.of(
      JsonNode.resource({
        'resourceType': 'StructureDefinition',
        'url': 'http://example.org/StructureDefinition/places',
        'snapshot': {
          'element': [
            e('A', 'A'),
            e('A.b', 'A.b'),
            e('A:s', 'A'),
            // A slice child given the unsliced element's id.
            e('A.b', 'A.b'),
            e('A:s.b.x', 'A.b.x'),
            e('A:s.c', 'A.c'),
          ],
        },
      }),
    );
    List<String> childrenOf(String id) => [
      for (final c in definitions.childrenOfId(id)) idOf(c),
    ];

    test('up to the first element not inside', () {
      expect(childrenOf('A'), ['A.b']);
      expect(childrenOf('A:s'), ['A.b', 'A:s.c']);
    });
    test('the first element with a repeated id decides, none included', () {
      expect(childrenOf('A.b'), isEmpty);
    });
    test('an id names the first element with it', () {
      expect(
        definitions.byId['A.b']?.node,
        same(definitions.ordered[1].node),
      );
      // In the definition's order (ofType's choice lookup takes the
      // first match from it).
      expect(definitions.byId.keys, [
        'A',
        'A.b',
        'A:s',
        'A:s.b.x',
        'A:s.c',
      ]);
    });
  });
  group('slices whose code elements repeat one id', () {
    // As colonoscopyreport.no#0.7.4 KRGLesion: each component slice's code
    // carries the unsliced Observation.component.code id. Built the same
    // way on R4's Observation and run with validator_cli 7.0.2 in both
    // orders of the two components: the component in slice A gets slice
    // A's code.text (min 1) checked, the one in slice B nothing of it.
    const url = 'http://example.org/StructureDefinition/repeated-code-id';
    const system = 'http://example.org/cs';
    final base =
        jsonDecode(
              File(
                'test/fixtures/r4b/StructureDefinition-Observation.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final elements = [
      for (final e in (base['snapshot'] as Map)['element'] as List)
        Map<String, dynamic>.of(e as Map<String, dynamic>),
    ];
    final at = elements.indexWhere((e) => e['id'] == 'Observation.component');
    var end = elements.indexWhere(
      (e) => !(e['path'] as String).startsWith('Observation.component'),
      at + 1,
    );
    if (end < 0) end = elements.length;
    final component = elements.sublist(at, end);
    elements[at] = {
      ...elements[at],
      'slicing': {
        'discriminator': [
          {'type': 'pattern', 'path': 'code'},
        ],
        'rules': 'open',
      },
    };
    List<Map<String, dynamic>> slice(String name, String code, bool text) => [
      for (final e in component)
        if (e['id'] == 'Observation.component')
          {...e, 'id': 'Observation.component:$name', 'sliceName': name}
        else if (e['id'] == 'Observation.component.code') ...[
          {
            ...e,
            'patternCodeableConcept': {
              'coding': [
                {'system': system, 'code': code},
              ],
            },
          },
          if (text)
            {
              'id': 'Observation.component:$name.code.text',
              'path': 'Observation.component.code.text',
              'short': 'text',
              'definition': 'text',
              'min': 1,
              'max': '1',
              'base': {'path': 'CodeableConcept.text', 'min': 0, 'max': '1'},
              'type': [
                {'code': 'string'},
              ],
            },
        ] else
          {
            ...e,
            'id': (e['id'] as String).replaceFirst(
              'Observation.component',
              'Observation.component:$name',
            ),
          },
    ];
    elements.insertAll(end, [
      ...slice('A', 'a', true),
      ...slice('B', 'b', false),
    ]);
    cache.see(
      JsonNode.resource(
        {
          ...base,
          'id': 'repeated-code-id',
          'url': url,
          'name': 'RepeatedCodeId',
          'derivation': 'constraint',
          'baseDefinition':
              'http://hl7.org/fhir/StructureDefinition/Observation',
          'snapshot': {'element': elements},
        }..remove('differential'),
      ),
    );
    Map<String, dynamic> observation(List<String> codes) => {
      'resourceType': 'Observation',
      'meta': {
        'profile': [url],
      },
      'status': 'final',
      'code': {'text': 'x'},
      'component': [
        for (final c in codes)
          {
            'code': {
              'coding': [
                {'system': system, 'code': c},
              ],
            },
            'valueString': 'v',
          },
      ],
    };
    final textMissing = contains(
      'Observation.component:A.code.text: minimum required = 1',
    );

    for (final (codes, a, b) in [
      (['a', 'b'], 0, 1),
      (['b', 'a'], 1, 0),
    ]) {
      test('components ${codes.join(', ')}', () async {
        final r = errors(await validate(observation(codes)));
        // HL7's two: the A.code.text minimum, and coding not allowed
        // by the profile (Validation_VAL_Profile_NotAllowed), which this
        // validator words as "Element not found in StructureDefinition".
        final atA = r.where((e) => e.startsWith('Observation.component[$a]'));
        expect(atA, hasLength(2));
        expect(
          atA,
          contains(
            allOf(startsWith('Observation.component[$a].code:'), textMissing),
          ),
        );
        expect(
          atA,
          contains(startsWith('Observation.component[$a].code.coding:')),
        );
        expect(
          r.where((e) => e.startsWith('Observation.component[$b]')),
          isEmpty,
        );
      });
    }
  });

  group('a discriminator read through elements that repeat one id', () {
    // As colonoscopyreport.no#0.7.4 KRGLesion: component sliced by value at
    // code.coding; each slice's code carries the unsliced
    // Observation.component.code id, and has its own coding slice with a
    // patternCoding. HL7's getChildMap (org.hl7.fhir.core 7.0.2
    // ProfileUtilities lines 515-600) keeps an element's children by id
    // for the run, so slice B reads slice A's coding pattern. Built the
    // same way on R4's Observation and run with validator_cli 7.0.2, whose
    // output was: for a component coded as A, one error, Element matches
    // more than one slice - A, B; for one coded as B, no error and the
    // information that it matches no known slice.
    const url =
        'http://example.org/StructureDefinition/repeated-code-id-discriminator';
    // Not an example.org system: HL7 reports an example URL in
    // Coding.system as an error, which this validator does not check.
    const system = 'urn:oid:1.2.3.4.5';
    final base =
        jsonDecode(
              File(
                'test/fixtures/r4b/StructureDefinition-Observation.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final elements = [
      for (final e in (base['snapshot'] as Map)['element'] as List)
        Map<String, dynamic>.of(e as Map<String, dynamic>),
    ];
    final at = elements.indexWhere((e) => e['id'] == 'Observation.component');
    var end = elements.indexWhere(
      (e) => !(e['path'] as String).startsWith('Observation.component'),
      at + 1,
    );
    if (end < 0) end = elements.length;
    final component = elements.sublist(at, end);
    elements[at] = {
      ...elements[at],
      'slicing': {
        'discriminator': [
          {'type': 'value', 'path': 'code.coding'},
        ],
        'rules': 'open',
      },
    };
    Map<String, dynamic> coding(String name, String? slice) => {
      'id':
          'Observation.component:$name.code.coding'
          '${slice == null ? '' : ':$slice'}',
      'path': 'Observation.component.code.coding',
      if (slice != null) 'sliceName': slice,
      'short': 'coding',
      'definition': 'coding',
      'min': 1,
      'max': slice == null ? '*' : '1',
      'base': {'path': 'CodeableConcept.coding', 'min': 0, 'max': '*'},
      'type': [
        {'code': 'Coding'},
      ],
    };
    List<Map<String, dynamic>> slice(String name, String code) => [
      for (final e in component)
        if (e['id'] == 'Observation.component')
          {...e, 'id': 'Observation.component:$name', 'sliceName': name}
        else if (e['id'] == 'Observation.component.code') ...[
          e,
          {
            ...coding(name, null),
            'slicing': {
              'discriminator': [
                {'type': 'value', 'path': r'$this'},
              ],
              'rules': 'open',
            },
          },
          {
            ...coding(name, 's'),
            'patternCoding': {'system': system, 'code': code},
          },
        ] else
          {
            ...e,
            'id': (e['id'] as String).replaceFirst(
              'Observation.component',
              'Observation.component:$name',
            ),
          },
    ];
    elements.insertAll(end, [...slice('A', 'a'), ...slice('B', 'b')]);
    cache.see(
      JsonNode.resource(
        {
            ...base,
            'id': 'repeated-code-id-discriminator',
            'url': url,
            'name': 'RepeatedCodeIdDiscriminator',
            'derivation': 'constraint',
            'baseDefinition':
                'http://hl7.org/fhir/StructureDefinition/Observation',
            'snapshot': {'element': elements},
          }
          ..remove('differential')
          ..remove('version'),
      ),
    );
    Map<String, dynamic> observation(String code) => {
      'resourceType': 'Observation',
      'meta': {
        'profile': [url],
      },
      'status': 'final',
      'code': {'text': 'x'},
      'component': [
        {
          'code': {
            'coding': [
              {'system': system, 'code': code},
            ],
          },
          'valueString': 'v',
        },
      ],
    };

    test("coded as A: B reads A's pattern, so both match", () async {
      final r = await validate(observation('a'));
      const both =
          'Observation.component[0]: Profile $url, Element matches more '
          'than one slice - A, B';
      expect(errors(r), [both]);
    });

    test("coded as B: B reads A's pattern, so none matches", () async {
      final r = await validate(observation('b'));
      expect(errors(r), isEmpty);
      expect(
        issues(r, 'information'),
        contains(
          startsWith(
            'Observation.component[0]: This element does not match any known '
            'slice defined in the profile $url',
          ),
        ),
      );
    });
  });

  group('an extension discriminator read through elements that repeat '
      'one id', () {
    // As the group before, with component sliced by value at
    // code.extension('url').value: each slice's code (the id repeated)
    // holds its own slice of that extension, its value fixed. HL7 finds
    // the extension slice among the code's children with types chased
    // (getChildMap with chaseTypes, org.hl7.fhir.core 7.0.2
    // FHIRPathEngine lines 7586-7604), kept by id like the others. Built
    // the same way on R4's Observation and run with validator_cli 7.0.2,
    // whose output was: for a component whose extension holds a, one
    // error, Element matches more than one slice - A, B; for one holding
    // b, no error and the information that it matches no known slice.
    const url =
        'http://example.org/StructureDefinition/repeated-code-id-extension';
    const ext = 'http://example.org/StructureDefinition/code-marker';
    Map<String, dynamic> fixture(String type) =>
        jsonDecode(
              File(
                'test/fixtures/r4b/StructureDefinition-$type.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final extension = fixture('Extension');
    cache.see(
      JsonNode.resource(
        {
            ...extension,
            'id': 'code-marker',
            'url': ext,
            'name': 'CodeMarker',
            'derivation': 'constraint',
            'baseDefinition':
                'http://hl7.org/fhir/StructureDefinition/Extension',
            'context': [
              {'type': 'element', 'expression': 'Element'},
            ],
            'snapshot': {
              'element': [
                for (final e
                    in (extension['snapshot'] as Map)['element'] as List)
                  switch ((e as Map<String, dynamic>)['id']) {
                    'Extension.url' => {...e, 'fixedUri': ext},
                    'Extension.value[x]' => {
                      ...e,
                      'type': [
                        {'code': 'string'},
                      ],
                    },
                    'Extension.extension' => {...e, 'max': '0'},
                    _ => e,
                  },
              ],
            },
          }
          ..remove('differential')
          ..remove('version'),
      ),
    );
    final base = fixture('Observation');
    final elements = [
      for (final e in (base['snapshot'] as Map)['element'] as List)
        Map<String, dynamic>.of(e as Map<String, dynamic>),
    ];
    final at = elements.indexWhere((e) => e['id'] == 'Observation.component');
    var end = elements.indexWhere(
      (e) => !(e['path'] as String).startsWith('Observation.component'),
      at + 1,
    );
    if (end < 0) end = elements.length;
    final component = elements.sublist(at, end);
    elements[at] = {
      ...elements[at],
      'slicing': {
        'discriminator': [
          {'type': 'value', 'path': "code.extension('$ext').value"},
        ],
        'rules': 'open',
      },
    };
    Map<String, dynamic> element(
      String id,
      String path,
      String basePath, {
      int min = 0,
      String max = '*',
    }) => {
      'id': id,
      'path': path,
      'short': 'x',
      'definition': 'x',
      'min': min,
      'max': max,
      'base': {
        'path': basePath,
        'min': basePath == 'Extension.url' ? 1 : 0,
        'max': basePath == 'Element.extension' ? '*' : '1',
      },
    };
    List<Map<String, dynamic>> slice(String name, String value) {
      final id = 'Observation.component:$name.code.extension';
      const path = 'Observation.component.code.extension';
      return [
        for (final e in component)
          if (e['id'] == 'Observation.component')
            {...e, 'id': 'Observation.component:$name', 'sliceName': name}
          else if (e['id'] == 'Observation.component.code') ...[
            e,
            {
              ...element(id, path, 'Element.extension'),
              'type': [
                {'code': 'Extension'},
              ],
              'slicing': {
                'discriminator': [
                  {'type': 'value', 'path': 'url'},
                ],
                'rules': 'open',
              },
            },
            {
              ...element(
                '$id:e',
                path,
                'Element.extension',
                min: 1,
                max: '1',
              ),
              'sliceName': 'e',
              'type': [
                {
                  'code': 'Extension',
                  'profile': [ext],
                },
              ],
            },
            {
              ...element(
                '$id:e.url',
                '$path.url',
                'Extension.url',
                min: 1,
                max: '1',
              ),
              'type': [
                {'code': 'uri'},
              ],
              'fixedUri': ext,
            },
            {
              ...element(
                '$id:e.value[x]',
                '$path.value[x]',
                'Extension.value[x]',
                min: 1,
                max: '1',
              ),
              'type': [
                {'code': 'string'},
              ],
              'fixedString': value,
            },
          ] else
            {
              ...e,
              'id': (e['id'] as String).replaceFirst(
                'Observation.component',
                'Observation.component:$name',
              ),
            },
      ];
    }

    elements.insertAll(end, [...slice('A', 'a'), ...slice('B', 'b')]);
    cache.see(
      JsonNode.resource(
        {
            ...base,
            'id': 'repeated-code-id-extension',
            'url': url,
            'name': 'RepeatedCodeIdExtension',
            'derivation': 'constraint',
            'baseDefinition':
                'http://hl7.org/fhir/StructureDefinition/Observation',
            'snapshot': {'element': elements},
          }
          ..remove('differential')
          ..remove('version'),
      ),
    );
    Map<String, dynamic> observation(String value) => {
      'resourceType': 'Observation',
      'meta': {
        'profile': [url],
      },
      'status': 'final',
      'code': {'text': 'x'},
      'component': [
        {
          'code': {
            'extension': [
              {'url': ext, 'valueString': value},
            ],
          },
          'valueString': 'x',
        },
      ],
    };

    test("holding a: B reads A's value, so both match", () async {
      final r = await validate(observation('a'));
      const both =
          'Observation.component[0]: Profile $url, Element matches more '
          'than one slice - A, B';
      expect(errors(r), [both]);
    });

    test("holding b: B reads A's value, so none matches", () async {
      final r = await validate(observation('b'));
      expect(errors(r), isEmpty);
      expect(
        issues(r, 'information'),
        contains(
          startsWith(
            'Observation.component[0]: This element does not match any known '
            'slice defined in the profile $url',
          ),
        ),
      );
    });
  });

  group('a discriminator read through a contentReference that repeats an '
      'id', () {
    // Questionnaire.item sliced by value at item.linkId, slices A then B;
    // each slice's item.item keeps the id Questionnaire.item.item. A's has
    // only its contentReference; B's adds its own children, linkId fixed
    // to b. getChildMap keeps nothing where it follows a contentReference
    // (org.hl7.fhir.core 7.0.2 ProfileUtilities lines 524-550 return
    // before the put at line 600), so B reads its own linkId. Built the
    // same way on R4's Questionnaire and run with validator_cli 7.0.2,
    // whose output for an item holding an item with linkId b was one
    // error, for slice A alone (in Messages.properties wording
    // Could_not_match_discriminator_for_slice_in_profile_one, its last
    // argument the set of discriminators).
    const url = 'http://example.org/StructureDefinition/repeated-item-id';
    final base =
        jsonDecode(
              File(
                'test/fixtures/r4b/StructureDefinition-Questionnaire.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final elements = [
      for (final e in (base['snapshot'] as Map)['element'] as List)
        Map<String, dynamic>.of(e as Map<String, dynamic>),
    ];
    final at = elements.indexWhere((e) => e['id'] == 'Questionnaire.item');
    var end = elements.indexWhere(
      (e) => !(e['path'] as String).startsWith('Questionnaire.item'),
      at + 1,
    );
    if (end < 0) end = elements.length;
    final item = elements.sublist(at, end);
    Map<String, dynamic> byId(String id) =>
        item.firstWhere((e) => e['id'] == id);
    elements[at] = {
      ...elements[at],
      'slicing': {
        'discriminator': [
          {'type': 'value', 'path': 'item.linkId'},
        ],
        'rules': 'open',
      },
    };
    List<Map<String, dynamic>> slice(String name, {String? linkId}) => [
      for (final e in item)
        if (e['id'] == 'Questionnaire.item')
          {...e, 'id': 'Questionnaire.item:$name', 'sliceName': name}
        else if (e['id'] == 'Questionnaire.item.item') ...[
          e,
          if (linkId != null)
            for (final child in ['linkId', 'type'])
              {
                ...byId('Questionnaire.item.$child'),
                'id': 'Questionnaire.item:$name.item.$child',
                'path': 'Questionnaire.item.item.$child',
                if (child == 'linkId') 'fixedString': linkId,
              },
        ] else if (!(e['path'] as String).startsWith(
          'Questionnaire.item.item.',
        ))
          {
            ...e,
            'id': (e['id'] as String).replaceFirst(
              'Questionnaire.item',
              'Questionnaire.item:$name',
            ),
          },
    ];
    elements.insertAll(end, [...slice('A'), ...slice('B', linkId: 'b')]);
    cache.see(
      JsonNode.resource(
        {
            ...base,
            'id': 'repeated-item-id',
            'url': url,
            'name': 'RepeatedItemId',
            'derivation': 'constraint',
            'baseDefinition':
                'http://hl7.org/fhir/StructureDefinition/Questionnaire',
            'snapshot': {'element': elements},
          }
          ..remove('differential')
          ..remove('version'),
      ),
    );

    test('slice B reads its own linkId; slice A cannot be read', () async {
      final r = await validate({
        'resourceType': 'Questionnaire',
        'meta': {
          'profile': [url],
        },
        'status': 'draft',
        'item': [
          {
            'linkId': 'x',
            'type': 'group',
            'item': [
              {'linkId': 'b', 'type': 'display'},
            ],
          },
        ],
      });
      const onlyA =
          'Questionnaire.item[0]: Slicing cannot be evaluated: Could not '
          'match discriminator (item.linkId) for slice Questionnaire.item:A '
          'in profile $url - the discriminator [item.linkId] does not have '
          'fixed value, binding or existence assertions';
      expect(errors(r), [onlyA]);
    });
  });

  group('an extension discriminator read through a contentReference that '
      'repeats an id', () {
    // As the group before, with Questionnaire.item sliced by value at
    // item.extension('url').value: B's item.item (the id shared, its
    // contentReference kept) holds its own slice of that extension, value
    // fixed to b; A's has only its contentReference. The extension() step
    // looks among the children with types chased (getChildMap with
    // chaseTypes, org.hl7.fhir.core 7.0.2 FHIRPathEngine lines 7586-7604),
    // which keeps nothing where it follows a contentReference. Built the
    // same way on R4's Questionnaire and run with validator_cli 7.0.2,
    // whose output for an item holding an item with that extension was
    // one error, slicing that cannot be evaluated, for slice A alone:
    // slice B read its own extension. HL7 words A's error as an extension
    // not found in the profile (FHIRPATH_DISCRIMINATOR_CANT_FIND_EXTENSION);
    // this validator does not yet, so the test checks that there is one
    // such error and that slice B has none.
    const url =
        'http://example.org/StructureDefinition/repeated-item-id-extension';
    const ext = 'http://example.org/StructureDefinition/item-marker';
    Map<String, dynamic> fixture(String type) =>
        jsonDecode(
              File(
                'test/fixtures/r4b/StructureDefinition-$type.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final extension = fixture('Extension');
    cache.see(
      JsonNode.resource(
        {
            ...extension,
            'id': 'item-marker',
            'url': ext,
            'name': 'ItemMarker',
            'derivation': 'constraint',
            'baseDefinition':
                'http://hl7.org/fhir/StructureDefinition/Extension',
            'context': [
              {'type': 'element', 'expression': 'Element'},
            ],
            'snapshot': {
              'element': [
                for (final e
                    in (extension['snapshot'] as Map)['element'] as List)
                  switch ((e as Map<String, dynamic>)['id']) {
                    'Extension.url' => {...e, 'fixedUri': ext},
                    'Extension.value[x]' => {
                      ...e,
                      'type': [
                        {'code': 'string'},
                      ],
                    },
                    'Extension.extension' => {...e, 'max': '0'},
                    _ => e,
                  },
              ],
            },
          }
          ..remove('differential')
          ..remove('version'),
      ),
    );
    final base = fixture('Questionnaire');
    final elements = [
      for (final e in (base['snapshot'] as Map)['element'] as List)
        Map<String, dynamic>.of(e as Map<String, dynamic>),
    ];
    final at = elements.indexWhere((e) => e['id'] == 'Questionnaire.item');
    var end = elements.indexWhere(
      (e) => !(e['path'] as String).startsWith('Questionnaire.item'),
      at + 1,
    );
    if (end < 0) end = elements.length;
    final item = elements.sublist(at, end);
    Map<String, dynamic> byId(String id) =>
        item.firstWhere((e) => e['id'] == id);
    elements[at] = {
      ...elements[at],
      'slicing': {
        'discriminator': [
          {'type': 'value', 'path': "item.extension('$ext').value"},
        ],
        'rules': 'open',
      },
    };
    Map<String, dynamic> element(
      String id,
      String path,
      String basePath, {
      int min = 0,
      String max = '*',
    }) => {
      'id': id,
      'path': path,
      'short': 'x',
      'definition': 'x',
      'min': min,
      'max': max,
      'base': {
        'path': basePath,
        'min': basePath == 'Extension.url' ? 1 : 0,
        'max': basePath == 'Element.extension' ? '*' : '1',
      },
    };
    List<Map<String, dynamic>> own(String name, String value) {
      final id = 'Questionnaire.item:$name.item.extension';
      const path = 'Questionnaire.item.item.extension';
      return [
        {
          ...element(id, path, 'Element.extension'),
          'type': [
            {'code': 'Extension'},
          ],
          'slicing': {
            'discriminator': [
              {'type': 'value', 'path': 'url'},
            ],
            'rules': 'open',
          },
        },
        {
          ...element('$id:e', path, 'Element.extension', min: 1, max: '1'),
          'sliceName': 'e',
          'type': [
            {
              'code': 'Extension',
              'profile': [ext],
            },
          ],
        },
        {
          ...element(
            '$id:e.url',
            '$path.url',
            'Extension.url',
            min: 1,
            max: '1',
          ),
          'type': [
            {'code': 'uri'},
          ],
          'fixedUri': ext,
        },
        {
          ...element(
            '$id:e.value[x]',
            '$path.value[x]',
            'Extension.value[x]',
            min: 1,
            max: '1',
          ),
          'type': [
            {'code': 'string'},
          ],
          'fixedString': value,
        },
        for (final child in ['linkId', 'type'])
          {
            ...byId('Questionnaire.item.$child'),
            'id': 'Questionnaire.item:$name.item.$child',
            'path': 'Questionnaire.item.item.$child',
          },
      ];
    }

    List<Map<String, dynamic>> slice(String name, {String? value}) => [
      for (final e in item)
        if (e['id'] == 'Questionnaire.item')
          {...e, 'id': 'Questionnaire.item:$name', 'sliceName': name}
        else if (e['id'] == 'Questionnaire.item.item') ...[
          e,
          if (value != null) ...own(name, value),
        ] else if (!(e['path'] as String).startsWith(
          'Questionnaire.item.item.',
        ))
          {
            ...e,
            'id': (e['id'] as String).replaceFirst(
              'Questionnaire.item',
              'Questionnaire.item:$name',
            ),
          },
    ];
    elements.insertAll(end, [...slice('A'), ...slice('B', value: 'b')]);
    cache.see(
      JsonNode.resource(
        {
            ...base,
            'id': 'repeated-item-id-extension',
            'url': url,
            'name': 'RepeatedItemIdExtension',
            'derivation': 'constraint',
            'baseDefinition':
                'http://hl7.org/fhir/StructureDefinition/Questionnaire',
            'snapshot': {'element': elements},
          }
          ..remove('differential')
          ..remove('version'),
      ),
    );

    test('slice B reads its own extension; slice A cannot be read', () async {
      final r = errors(
        await validate({
          'resourceType': 'Questionnaire',
          'meta': {
            'profile': [url],
          },
          'status': 'draft',
          'item': [
            {
              'linkId': 'x',
              'type': 'group',
              'item': [
                {
                  'extension': [
                    {'url': ext, 'valueString': 'b'},
                  ],
                  'linkId': 'b',
                  'type': 'display',
                },
              ],
            },
          ],
        }),
      );
      expect(r, [
        startsWith('Questionnaire.item[0]: Slicing cannot be evaluated: '),
      ]);
      expect(r.single, isNot(contains('Questionnaire.item:B')));
    });
  });

  group('a contentReference slice followed by another slice', () {
    // Questionnaire.item sliced by value at item.linkId, one slice A, whose
    // item.item (a contentReference) is itself sliced into z1 and z2, both
    // with their contentReference alone. getChildMap follows a
    // contentReference only when the next element's path does not start
    // with the element's (org.hl7.fhir.core 7.0.2 ProfileUtilities lines
    // 523-526); z1 is followed by z2, so z1 has no children and no type.
    // Built on R4's Questionnaire and run with validator_cli 7.0.2, whose
    // output was one error: Slicing cannot be evaluated: Error in
    // discriminator at Questionnaire.item:A.item:z1: no children, no type
    // (@char 6), the place in item.linkId where linkId starts.
    const url = 'http://example.org/StructureDefinition/sliced-cref';
    final base =
        jsonDecode(
              File(
                'test/fixtures/r4b/StructureDefinition-Questionnaire.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final elements = [
      for (final e in (base['snapshot'] as Map)['element'] as List)
        Map<String, dynamic>.of(e as Map<String, dynamic>),
    ];
    final at = elements.indexWhere((e) => e['id'] == 'Questionnaire.item');
    var end = elements.indexWhere(
      (e) => !(e['path'] as String).startsWith('Questionnaire.item'),
      at + 1,
    );
    if (end < 0) end = elements.length;
    final item = elements.sublist(at, end);
    elements[at] = {
      ...elements[at],
      'slicing': {
        'discriminator': [
          {'type': 'value', 'path': 'item.linkId'},
        ],
        'rules': 'open',
      },
    };
    elements.insertAll(end, [
      for (final e in item)
        if (e['id'] == 'Questionnaire.item')
          {...e, 'id': 'Questionnaire.item:A', 'sliceName': 'A'}
        else if (e['id'] == 'Questionnaire.item.item') ...[
          {
            ...e,
            'id': 'Questionnaire.item:A.item',
            'slicing': {
              'discriminator': [
                {'type': 'value', 'path': 'linkId'},
              ],
              'rules': 'open',
            },
          },
          for (final z in ['z1', 'z2'])
            {...e, 'id': 'Questionnaire.item:A.item:$z', 'sliceName': z},
        ] else if (!(e['path'] as String).startsWith(
          'Questionnaire.item.item.',
        ))
          {
            ...e,
            'id': (e['id'] as String).replaceFirst(
              'Questionnaire.item',
              'Questionnaire.item:A',
            ),
          },
    ]);
    cache.see(
      JsonNode.resource(
        {
            ...base,
            'id': 'sliced-cref',
            'url': url,
            'name': 'SlicedCref',
            'derivation': 'constraint',
            'baseDefinition':
                'http://hl7.org/fhir/StructureDefinition/Questionnaire',
            'snapshot': {'element': elements},
          }
          ..remove('differential')
          ..remove('version'),
      ),
    );

    test('the first slice is not followed into its reference', () async {
      final r = errors(
        await validate({
          'resourceType': 'Questionnaire',
          'meta': {
            'profile': [url],
          },
          'status': 'draft',
          'item': [
            {
              'linkId': 'x',
              'type': 'group',
              'item': [
                {'linkId': 'b', 'type': 'display'},
              ],
            },
          ],
        }),
      );
      const noType =
          'Questionnaire.item[0]: Slicing cannot be evaluated: Error in '
          'discriminator at Questionnaire.item:A.item:z1: no children, no '
          'type (@char 6)';
      expect(r, [noType]);
    });
  });

  group('an empty list kept under an id a contentReference shares', () {
    // Questionnaire.item sliced by value at item.linkId into A and B. A's
    // item.item is sliced into z1 and z2, both with their contentReference
    // alone; z1 carries the id Questionnaire.item.item and is followed by
    // z2, so it has no children, and that empty list is kept under the
    // id. B's item.item has the same id and is last: alone it would be
    // followed into its reference, but getChildMap returns what it keeps
    // before it looks at a contentReference (org.hl7.fhir.core 7.0.2
    // ProfileUtilities lines 516-526). Built on R4's Questionnaire and run
    // with validator_cli 7.0.2, whose output was one error, Slicing cannot
    // be evaluated: Error in discriminator at Questionnaire.item.item: no
    // children, no type (@char 6). Read by the Java, slice B reaches that
    // same message, and the two print as one. With z1 given an id of its
    // own, HL7 instead reported B's discriminator as not matched.
    const url = 'http://example.org/StructureDefinition/empty-cache-cref';
    final base =
        jsonDecode(
              File(
                'test/fixtures/r4b/StructureDefinition-Questionnaire.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final elements = [
      for (final e in (base['snapshot'] as Map)['element'] as List)
        Map<String, dynamic>.of(e as Map<String, dynamic>),
    ];
    final at = elements.indexWhere((e) => e['id'] == 'Questionnaire.item');
    var end = elements.indexWhere(
      (e) => !(e['path'] as String).startsWith('Questionnaire.item'),
      at + 1,
    );
    if (end < 0) end = elements.length;
    final item = elements.sublist(at, end);
    elements[at] = {
      ...elements[at],
      'slicing': {
        'discriminator': [
          {'type': 'value', 'path': 'item.linkId'},
        ],
        'rules': 'open',
      },
    };
    List<Map<String, dynamic>> slice(String name) => [
      for (final e in item)
        if (e['id'] == 'Questionnaire.item')
          {...e, 'id': 'Questionnaire.item:$name', 'sliceName': name}
        else if (e['id'] == 'Questionnaire.item.item')
          if (name == 'A') ...[
            {
              ...e,
              'id': 'Questionnaire.item:A.item',
              'slicing': {
                'discriminator': [
                  {'type': 'value', 'path': 'linkId'},
                ],
                'rules': 'open',
              },
            },
            {...e, 'id': 'Questionnaire.item.item', 'sliceName': 'z1'},
            {...e, 'id': 'Questionnaire.item:A.item:z2', 'sliceName': 'z2'},
          ] else
            e
        else if (!(e['path'] as String).startsWith(
          'Questionnaire.item.item.',
        ))
          {
            ...e,
            'id': (e['id'] as String).replaceFirst(
              'Questionnaire.item',
              'Questionnaire.item:$name',
            ),
          },
    ];
    elements.insertAll(end, [...slice('A'), ...slice('B')]);
    cache.see(
      JsonNode.resource(
        {
            ...base,
            'id': 'empty-cache-cref',
            'url': url,
            'name': 'EmptyCacheCref',
            'derivation': 'constraint',
            'baseDefinition':
                'http://hl7.org/fhir/StructureDefinition/Questionnaire',
            'snapshot': {'element': elements},
          }
          ..remove('differential')
          ..remove('version'),
      ),
    );

    test("slice B gets the kept empty list, not its reference's", () async {
      final r = errors(
        await validate({
          'resourceType': 'Questionnaire',
          'meta': {
            'profile': [url],
          },
          'status': 'draft',
          'item': [
            {
              'linkId': 'x',
              'type': 'group',
              'item': [
                {'linkId': 'b', 'type': 'display'},
              ],
            },
          ],
        }),
      );
      const noType =
          'Questionnaire.item[0]: Slicing cannot be evaluated: Error in '
          'discriminator at Questionnaire.item.item: no children, no type '
          '(@char 6)';
      expect(r, [noType]);
    });
  });

  group("a followed contentReference's target", () {
    // Questionnaire.item sliced by value at a discriminator, one slice A,
    // whose item.item is its last element, so getChildMap follows its
    // contentReference, and returns the target's children with types
    // chased, or throws when no element has the target's id
    // (org.hl7.fhir.core 7.0.2 ProfileUtilities lines 523-551). Built on
    // R4's Questionnaire and run with validator_cli 7.0.2 (que-1 aside,
    // which this item breaks): with the reference retargeted to
    // #Questionnaire.item.code (a Coding, no children of its own) and
    // discriminator item.system, HL7 read Coding.system and reported it
    // has no fixed value; with #Questionnaire.nope, that the name
    // reference cannot be resolved, for a name step and for an extension()
    // step alike. With the target's type made Timing and discriminator
    // item.repeat.count, HL7 found Timing.repeat among Timing's children
    // but looked for count in the profile, where Timing.repeat is not
    // (evaluateDefinition passes the profile on), and found nothing; with
    // the target's type a Coding whose profile is unknown, getChildMap
    // threw.
    const url = 'http://example.org/StructureDefinition/cref-target';
    final base =
        jsonDecode(
              File(
                'test/fixtures/r4b/StructureDefinition-Questionnaire.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    void profile(
      String name,
      String reference,
      String discriminator, {
      Map<String, dynamic>? codeType,
    }) {
      final elements = [
        for (final e in (base['snapshot'] as Map)['element'] as List)
          Map<String, dynamic>.of(e as Map<String, dynamic>),
      ];
      final at = elements.indexWhere((e) => e['id'] == 'Questionnaire.item');
      var end = elements.indexWhere(
        (e) => !(e['path'] as String).startsWith('Questionnaire.item'),
        at + 1,
      );
      if (end < 0) end = elements.length;
      final item = elements.sublist(at, end);
      elements[at] = {
        ...elements[at],
        'slicing': {
          'discriminator': [
            {'type': 'value', 'path': discriminator},
          ],
          'rules': 'open',
        },
      };
      if (codeType != null) {
        final code = elements.indexWhere(
          (e) => e['id'] == 'Questionnaire.item.code',
        );
        elements[code] = {
          ...elements[code],
          'type': [codeType],
        };
      }
      elements.insertAll(end, [
        for (final e in item)
          if (e['id'] == 'Questionnaire.item')
            {...e, 'id': 'Questionnaire.item:A', 'sliceName': 'A'}
          else if (e['id'] == 'Questionnaire.item.item')
            {
              ...e,
              'id': 'Questionnaire.item:A.item',
              'contentReference': reference,
            }
          else if (!(e['path'] as String).startsWith(
            'Questionnaire.item.item.',
          ))
            {
              ...e,
              'id': (e['id'] as String).replaceFirst(
                'Questionnaire.item',
                'Questionnaire.item:A',
              ),
            },
      ]);
      cache.see(
        JsonNode.resource(
          {
              ...base,
              'id': name,
              'url': '$url-$name',
              'name': name,
              'derivation': 'constraint',
              'baseDefinition':
                  'http://hl7.org/fhir/StructureDefinition/Questionnaire',
              'snapshot': {'element': elements},
            }
            ..remove('differential')
            ..remove('version'),
        ),
      );
    }

    profile('coding', '#Questionnaire.item.code', 'item.system');
    profile('missing', '#Questionnaire.nope', 'item.linkId');
    profile(
      'missing-extension',
      '#Questionnaire.nope',
      "item.extension('http://hl7.org/fhir/StructureDefinition/"
          "questionnaire-hidden').value",
    );
    profile('cycle', '#Questionnaire.item:A.item', 'item.linkId');
    profile(
      'timing',
      '#Questionnaire.item.code',
      'item.repeat.count',
      codeType: {'code': 'Timing'},
    );
    profile(
      'unknown',
      '#Questionnaire.item.code',
      'item.system',
      codeType: {
        'code': 'Coding',
        'profile': ['http://example.org/StructureDefinition/nosuch'],
      },
    );
    Future<List<String>> slicing(String name) async => [
      for (final e in errors(
        await validate({
          'resourceType': 'Questionnaire',
          'meta': {
            'profile': ['$url-$name'],
          },
          'status': 'draft',
          'item': [
            {'linkId': 'x', 'type': 'group'},
          ],
        }),
      ))
        if (e.contains('Slicing')) e,
    ];

    test('its type is chased for its children', () async {
      const noFixed =
          'Questionnaire.item[0]: Slicing cannot be evaluated: Could not '
          'match discriminator (item.system) for slice Questionnaire.item:A '
          'in profile $url-coding - the discriminator [item.system] does not '
          'have fixed value, binding or existence assertions';
      expect(await slicing('coding'), [noFixed]);
    });

    test('a target that is not there cannot be resolved', () async {
      const unresolved =
          'Questionnaire.item[0]: Slicing cannot be evaluated: Unable to '
          'resolve name reference #Questionnaire.nope at path '
          'Questionnaire.item.item';
      expect(await slicing('missing'), [unresolved]);
      expect(await slicing('missing-extension'), [unresolved]);
    });

    test(
      "the step after goes on in the profile, not the target's type",
      () async {
        const notFound =
            'Questionnaire.item[0]: Slicing cannot be evaluated: Unable to '
            "resolve discriminator in definitions: 'count' in profile "
            "'$url-timing' on element 'Timing.repeat', looking in profile "
            "'$url-timing' (@char 13)";
        expect(await slicing('timing'), [notFound]);
      },
    );

    test('a reference to itself ends in an error', () async {
      // HL7 follows it until its stack overflows: validator_cli 7.0.2
      // died with StackOverflowError and wrote no output. This validator
      // stops and says why, its own words.
      expect(await slicing('cycle'), [
        contains('leads back to itself'),
      ]);
    });

    test("a target's type profile that cannot be found", () async {
      const unknown =
          'Questionnaire.item[0]: Slicing cannot be evaluated: No defined '
          "children and unknown type profile 'Coding' on element "
          "'Questionnaire.item.code'";
      expect(await slicing('unknown'), [unknown]);
    });
  });

  group('a discriminator read step by step, as evaluateDefinition reads '
      'it', () {
    // Observation profiles built on R4's Observation, each run with
    // validator_cli 7.0.2, whose jar is built on org.hl7.fhir.core 7.0.10
    // (FHIRPathEngine.evaluateDefinition, the same in core 7.0.2 at lines
    // 7532-7690); the expected errors are its output, with this test's
    // profile urls. Each error names the profile the step before was in
    // and the one the step is in, and ends with where the step starts.
    const base = 'http://example.org/StructureDefinition';
    Map<String, dynamic> fixture(String type) =>
        jsonDecode(
              File(
                'test/fixtures/r4b/StructureDefinition-$type.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final observation = fixture('Observation');
    Map<String, dynamic> elementOf(String id) => Map<String, dynamic>.of(
      ((observation['snapshot'] as Map)['element'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((e) => e['id'] == id),
    );
    void see(Map<String, dynamic> definition) => cache.see(
      JsonNode.resource(
        definition
          ..remove('differential')
          ..remove('version'),
      ),
    );
    // A profile slicing [sliced] by [discriminator], with one slice A
    // (changed by [slice]), and [extra] elements after it.
    void profile(
      String name,
      String sliced,
      String discriminator, {
      List<Map<String, dynamic>> extra = const [],
      Map<String, dynamic> slice = const {},
    }) {
      final elements = [
        for (final e
            in (observation['snapshot'] as Map)['element'] as List) ...[
          if ((e as Map<String, dynamic>)['id'] == sliced) ...[
            {
              ...e,
              'slicing': {
                'discriminator': [
                  {'type': 'value', 'path': discriminator},
                ],
                'rules': 'open',
              },
            },
            {...e, 'id': '$sliced:A', 'sliceName': 'A', 'min': 0, ...slice},
            ...extra,
          ] else
            e,
        ],
      ];
      see({
        ...observation,
        'id': name,
        'url': '$base/$name',
        'name': name,
        'derivation': 'constraint',
        'baseDefinition': 'http://hl7.org/fhir/StructureDefinition/Observation',
        'snapshot': {'element': elements},
      });
    }

    Map<String, dynamic> componentCode(Map<String, dynamic> change) => {
      ...elementOf('Observation.component.code'),
      'id': 'Observation.component:A.code',
      ...change,
    };
    profile(
      'src-probe',
      'Observation.component',
      'code.coding.system.nonexistent',
      extra: [
        componentCode({
          'patternCodeableConcept': {
            'coding': [
              {'system': 'urn:oid:1.2.3.4.5', 'code': 'a'},
            ],
          },
        }),
      ],
    );
    profile(
      'res-probe',
      'Observation.component',
      'code.coding',
      extra: [
        componentCode({
          'type': [
            {
              'code': 'CodeableConcept',
              'profile': ['$base/nosuch'],
            },
          ],
        }),
      ],
    );
    for (final (name, discriminator) in [
      ('resolve-probe', 'resolve().status'),
      ('first-probe', 'first().reference'),
      ('as-probe', 'as(Reference).reference'),
    ]) {
      profile(name, 'Observation.hasMember', discriminator);
    }
    // An extension whose value is a string; a CodeableConcept profile
    // with a slice of it whose value has a pattern; component A's code
    // typed by that profile.
    const ext = '$base/ext-probe';
    final extension = fixture('Extension');
    final extensionElements = [
      for (final e in (extension['snapshot'] as Map)['element'] as List)
        switch ((e as Map<String, dynamic>)['id']) {
          'Extension.url' => {...e, 'fixedUri': ext},
          'Extension.value[x]' => {
            ...e,
            'type': [
              {'code': 'string'},
            ],
          },
          _ => e,
        },
    ];
    see({
      ...extension,
      'id': 'ext-probe',
      'url': ext,
      'name': 'ExtProbe',
      'derivation': 'constraint',
      'baseDefinition': 'http://hl7.org/fhir/StructureDefinition/Extension',
      'context': [
        {'type': 'element', 'expression': 'Element'},
      ],
      'snapshot': {'element': extensionElements},
    });
    final concept = fixture('CodeableConcept');
    see({
      ...concept,
      'id': 'cc-probe',
      'url': '$base/cc-probe',
      'name': 'CcProbe',
      'derivation': 'constraint',
      'baseDefinition':
          'http://hl7.org/fhir/StructureDefinition/CodeableConcept',
      'snapshot': {
        'element': [
          for (final e in (concept['snapshot'] as Map)['element'] as List)
            if ((e as Map<String, dynamic>)['id'] ==
                'CodeableConcept.extension') ...[
              {
                ...e,
                'slicing': {
                  'discriminator': [
                    {'type': 'value', 'path': 'url'},
                  ],
                  'rules': 'open',
                },
              },
              {
                ...e,
                'id': 'CodeableConcept.extension:foo',
                'sliceName': 'foo',
                'type': [
                  {
                    'code': 'Extension',
                    'profile': [ext],
                  },
                ],
              }..remove('slicing'),
              for (final x in extensionElements.skip(1))
                if ((x['path'] as String).split('.').length == 2)
                  {
                    ...x,
                    'id':
                        'CodeableConcept.extension:foo.'
                        '${(x['id'] as String).substring(10)}',
                    'path':
                        'CodeableConcept.extension.'
                        '${(x['path'] as String).substring(10)}',
                    if (x['id'] == 'Extension.value[x]') 'patternString': 'x',
                  },
            ] else
              e,
        ],
      },
    });
    profile(
      'obs-probe',
      'Observation.component',
      "code.extension('$ext').value",
      extra: [
        componentCode({
          'type': [
            {
              'code': 'CodeableConcept',
              'profile': ['$base/cc-probe'],
            },
          ],
        }),
      ],
    );

    Future<List<String>> slicing(
      String name,
      Map<String, dynamic> body,
    ) async => [
      for (final e in errors(
        await validate({
          'resourceType': 'Observation',
          'meta': {
            'profile': ['$base/$name'],
          },
          'status': 'final',
          'code': {'text': 'x'},
          ...body,
        }),
      ))
        if (e.contains('Slicing')) e,
    ];
    final component = {
      'component': [
        {
          'code': {
            'coding': [
              {'system': 'urn:oid:1.2.3.4.5', 'code': 'a'},
            ],
          },
        },
      ],
    };
    final member = {
      'hasMember': [
        {'reference': 'Observation/1'},
      ],
    };

    test('each step names the profile the step before was in', () async {
      const notFound =
          'Observation.component[0]: Slicing cannot be evaluated: Unable to '
          "resolve discriminator in definitions: 'nonexistent' in profile "
          "'http://hl7.org/fhir/StructureDefinition/CodeableConcept' on "
          "element 'Coding.system', looking in profile "
          "'http://hl7.org/fhir/StructureDefinition/Coding' (@char 20)";
      expect(await slicing('src-probe', component), [notFound]);
    });

    test('a type profile not found is listed as Java lists it', () async {
      const unresolved =
          'Observation.component[0]: Slicing cannot be evaluated: Problem '
          'with use of resolve() - profile [CanonicalType[$base/nosuch]] on '
          'Observation.component:A.code could not be resolved (@char 6)';
      expect(await slicing('res-probe', component), [unresolved]);
    });

    test('resolve() with three target profiles', () async {
      const three =
          'Observation.hasMember[0]: Slicing cannot be evaluated: Invalid '
          'use of resolve() in discriminator - 3 possible target type '
          'profiles on Observation.hasMember:A (can only be one) (@char 1)';
      expect(await slicing('resolve-probe', member), [three]);
    });

    test('a function evaluateDefinition does not know', () async {
      String invalid(String name) =>
          'Observation.hasMember[0]: Slicing cannot be evaluated: Invalid '
          'function name $name() in discriminator (@char 1)';
      expect(await slicing('first-probe', member), [invalid('first')]);
      expect(await slicing('as-probe', member), [invalid('as')]);
    });

    test(
      "an extension slice with children is read in the step's profile",
      () async {
        // HL7 moves to the extension's own definition only when the slice
        // has no children of its own; here it has, and the value's pattern
        // is not where HL7 looks: no criterion, so the slice cannot be
        // evaluated.
        final r = await slicing('obs-probe', {
          'component': [
            {
              'code': {
                'extension': [
                  {'url': ext, 'valueString': 'x'},
                ],
              },
            },
          ],
        });
        expect(r, [
          startsWith(
            'Observation.component[0]: Slicing cannot be evaluated: Could not '
            "match discriminator (code.extension('$ext').value) for slice "
            'Observation.component:A in profile $base/obs-probe',
          ),
        ]);
      },
    );

    // One profile per discriminator, slicing hasMember or component; the
    // expected text is validator_cli's for the same profile.
    Map<String, dynamic> componentValue(Map<String, dynamic> change) => {
      ...elementOf('Observation.component.value[x]'),
      'id': 'Observation.component:A.value[x]',
      ...change,
    };
    const none = 'http://example.org/none';
    final cases = <
      (
        String,
        String,
        String,
        Map<String, dynamic>,
        List<Map<String, dynamic>>,
        String,
      )
    >[
      (
        'resolve() on an element with no type',
        'Observation.hasMember',
        'resolve().status',
        {'type': <Object>[]},
        [],
        'Invalid use of resolve() in discriminator - no type on element '
            'Observation.hasMember:A (@char 1)',
      ),
      (
        'resolve() on an element of eleven types',
        'Observation.component',
        'value.resolve()',
        {},
        [],
        'Invalid use of resolve() in discriminator - 11 possible types on '
            'Observation.component.value[x] (can only be one) (@char 7)',
      ),
      (
        'resolve() on a CodeableConcept',
        'Observation.component',
        'code.resolve()',
        {},
        [],
        'Invalid use of resolve() in discriminator - type on '
            'Observation.component.code is not Reference CodeableConcept) '
            '(@char 6)',
      ),
      (
        "resolve() whose target profile isn't found",
        'Observation.hasMember',
        'resolve().status',
        {
          'type': [
            {
              'code': 'Reference',
              'targetProfile': ['$base/nosuch'],
            },
          ],
        },
        [],
        'Problem with use of resolve() - profile '
            '[CanonicalType[$base/nosuch]] on Observation.hasMember:A could '
            'not be resolved (@char 1)',
      ),
      (
        'resolve() after ofType() names the first type declared',
        'Observation.component',
        'value.ofType(string).resolve()',
        {},
        [componentValue({})],
        'Invalid use of resolve() in discriminator - type on '
            'Observation.component:A.value[x] is not Reference Quantity) '
            '(@char 22)',
      ),
      (
        'ofType() on an element with no type',
        'Observation.component',
        'value.ofType(string)',
        {},
        [
          componentValue({'type': <Object>[]}),
        ],
        'Invalid use of ofType() in discriminator - no type on element '
            'Observation.component:A.value[x] (@char 7)',
      ),
      (
        'ofType() on a type with no code',
        'Observation.component',
        'value.ofType(string)',
        {},
        [
          componentValue({
            'type': [
              {
                'profile': ['$base/x'],
              },
            ],
          }),
        ],
        'Invalid use of ofType() in discriminator - Type has no code on '
            'Observation.component:A.value[x] (@char 7)',
      ),
      (
        'extension() with no slice of that url',
        'Observation.component',
        "extension('http://example.org/none').value",
        {},
        [],
        "Unable to resolve discriminator 'extension('$none').value' on "
            "'Observation.component:A' found in the definitions because the "
            "extension '$none' "
            "wasn't found in the profile '$base/c-no-extension' (@char 1)",
      ),
      for (final (name, constant) in [
        ('string', "'abc'"),
        ('true', 'true'),
        ('date', '@2020'),
        ('empty', '{}'),
        ('number', '1.display'),
        ('variable', '%resource.status'),
      ])
        (
          'a constant: $name',
          'Observation.hasMember',
          constant,
          <String, dynamic>{},
          <Map<String, dynamic>>[],
          'Invalid expression syntax in discriminator (const) (@char 1)',
        ),
      (
        'a signed number reaches nothing',
        'Observation.hasMember',
        '-1',
        {},
        [],
        "Unable to resolve discriminator in definitions: '-1' in profile "
            "'$base/c-signed' on element 'Observation.hasMember:A', looking "
            "in profile '$base/c-signed' (@char 3)",
      ),
      (
        'a group',
        'Observation.hasMember',
        '(reference).display',
        {},
        [],
        'Invalid expression syntax in discriminator (group '
            "'(reference).display') (@char 1)",
      ),
      (
        'where()',
        'Observation.hasMember',
        "where(display = 'x').reference",
        {},
        [],
        'Invalid function name where() in discriminator (@char 1)',
      ),
      (
        'an indexer',
        'Observation.hasMember',
        'identifier[0].value',
        {},
        [],
        'Invalid function name null() in discriminator (@char 11)',
      ),
      (
        'a discriminator that does not parse',
        'Observation.hasMember',
        'reference.',
        {},
        [],
        'Error processing path expression for discriminator: Error @1, 11: '
            "Expression terminated unexpectedly (src = 'reference.')",
      ),
      (
        'an unknown function',
        'Observation.hasMember',
        'nosuch()',
        {},
        [],
        'Error processing path expression for discriminator: Error @1, 8: '
            "The name nosuch is not a known function name (src = 'nosuch()')",
      ),
      (
        'an unknown function after a name',
        'Observation.hasMember',
        'reference.nosuch()',
        {},
        [],
        'Error processing path expression for discriminator: Error @1, 18: '
            'The name nosuch is not a known function name (src = '
            "'reference.nosuch()')",
      ),
      // fhir_path 0.15.16 parses as org.hl7.fhir.core 7.0.10 does; each
      // expected text is validator_cli's for the same profile.
      (
        'a group of two comparisons prints with no place',
        'Observation.hasMember',
        "nosuch = 'a' and display = 'b'",
        {},
        [],
        'Invalid expression syntax in discriminator (group '
            "'(nosuch = 'a') and (display = 'b')')",
      ),
      (
        'a step on a second line is placed by line and char',
        'Observation.component',
        'code\n.nonexistent',
        {},
        [],
        "Unable to resolve discriminator in definitions: 'nonexistent' in "
            "profile '$base/c-newline' on element "
            "'Observation.component.code', looking in profile "
            "'$base/c-newline' (@line 2 char 2)",
      ),
      (
        'a sign is grouped with its number before the operator',
        'Observation.hasMember',
        '-1 + 2',
        {},
        [],
        "Invalid expression syntax in discriminator (group '(-1) + 2') "
            '(@char 3)',
      ),
      (
        'a signed number after an operator stays with it',
        'Observation.hasMember',
        'nosuch = -1',
        {},
        [],
        "Unable to resolve discriminator in definitions: 'nosuch = (-1)' "
            "in profile '$base/c-neg-operand' on element "
            "'Observation.hasMember:A', looking in profile "
            "'$base/c-neg-operand' (@char 1)",
      ),
      (
        'a wrong parameter count is placed where the function starts',
        'Observation.hasMember',
        'reference.substring()',
        {},
        [],
        'Error processing path expression for discriminator: Error @1, 11: '
            'The function "substring" requires between 1 and 2 parameters '
            "(src = 'reference.substring()')",
      ),
    ];
    for (final (i, (what, sliced, discriminator, slice, extra, _))
        in cases.indexed) {
      final name = switch (what) {
        'extension() with no slice of that url' => 'c-no-extension',
        'a signed number reaches nothing' => 'c-signed',
        'a step on a second line is placed by line and char' => 'c-newline',
        'a signed number after an operator stays with it' => 'c-neg-operand',
        _ => 'c$i',
      };
      profile(name, sliced, discriminator, slice: slice, extra: extra);
    }
    for (final (i, (what, sliced, _, _, _, expected)) in cases.indexed) {
      test(what, () async {
        final name = switch (what) {
          'extension() with no slice of that url' => 'c-no-extension',
          'a signed number reaches nothing' => 'c-signed',
          'a step on a second line is placed by line and char' => 'c-newline',
          'a signed number after an operator stays with it' => 'c-neg-operand',
          _ => 'c$i',
        };
        final body =
            sliced == 'Observation.hasMember'
                ? member
                : {
                  'component': [
                    {
                      'code': {'text': 'c'},
                      'valueString': 's',
                    },
                  ],
                };
        final at =
            sliced == 'Observation.hasMember'
                ? 'Observation.hasMember[0]'
                : 'Observation.component[0]';
        expect(await slicing(name, body), [
          '$at: Slicing cannot be evaluated: $expected',
        ]);
      });
    }

    test('resolve() on a Reference with no target profile', () async {
      // HL7 7.0.2 reads the first of the empty list and the whole run
      // stops (Validation Infrastructure fail, IndexOutOfBoundsException:
      // scratchpad rvrev/p1-noTarget/hl7.log); this reports the count in
      // the words HL7 uses for more than one.
      profile(
        'no-target',
        'Observation.hasMember',
        'resolve().status',
        slice: {
          'type': [
            {'code': 'Reference'},
          ],
        },
      );
      const none =
          'Observation.hasMember[0]: Slicing cannot be evaluated: Invalid use '
          'of resolve() in discriminator - 0 possible target type profiles '
          'on Observation.hasMember:A (can only be one) (@char 1)';
      expect(await slicing('no-target', member), [none]);
    });

    // An extension slice typed by ext-probe, its profile naming the
    // element to start from (elementdefinition-profile-element).
    void profileElement(String name, String element) => profile(
      name,
      'Observation.extension',
      'url',
      slice: {
        'type': [
          {
            'code': 'Extension',
            'profile': [ext],
            '_profile': [
              {
                'extension': [
                  {
                    'url':
                        'http://hl7.org/fhir/StructureDefinition/'
                        'elementdefinition-profile-element',
                    'valueString': element,
                  },
                ],
              },
            ],
          },
        ],
      },
    );
    final extended = {
      'extension': [
        {'url': ext, 'valueString': 'x'},
      ],
    };

    test('a profile-element that is not in the profile', () async {
      profileElement('pe-missing', 'Extension.nosuch');
      const missing =
          'Observation.extension[0]: Slicing cannot be evaluated: Unable to '
          'resolve element Extension.nosuch in profile CanonicalType[$ext]';
      expect(await slicing('pe-missing', extended), [missing]);
    });

    test('a profile-element is where the discriminator starts', () async {
      profileElement('pe-found', 'Extension.value[x]');
      const found =
          'Observation.extension[0]: Slicing cannot be evaluated: Unable to '
          "resolve discriminator in definitions: 'url' in profile "
          "'$base/pe-found' on element 'Extension.value[x]', looking in "
          "profile '$ext' (@char 1)";
      expect(await slicing('pe-found', extended), [found]);
    });
  });
}

/// Any message about slices or slicing ("Slicing cannot be evaluated", "a
/// matching slice is required", ...).
final Matcher _aboutSlicing = matches(RegExp('slic', caseSensitive: false));
