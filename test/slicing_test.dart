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
      const element =
          'Observation.category: Observation.category: minimum required = '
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
}

/// Any message about slices or slicing ("Slicing cannot be evaluated", "a
/// matching slice is required", ...).
final Matcher _aboutSlicing = matches(RegExp('slic', caseSensitive: false));
