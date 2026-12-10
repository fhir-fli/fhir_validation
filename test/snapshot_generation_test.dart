import 'dart:convert';
import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:fhir_validation/src/snapshot/package_hacker.dart';
import 'package:fhir_validation/src/snapshot/snapshot_cache.dart';
import 'package:fhir_validation/src/snapshot/structure_definition_hacker.dart';
import 'package:test/test.dart';

import 'support/test_model.dart';

/// The validator validates against a StructureDefinition's snapshot, and
/// generates one for a definition held without one, as HL7's validator
/// does (SimpleWorkerContext.fetchResource generates the snapshot of a
/// definition that has none). Definitions are the files in
/// test/fixtures/r4b, copied unchanged from hl7.fhir.r4b.core#4.3.0
/// (CC0-1.0); a profile's published snapshot is taken off to make it
/// differential-only, and the published snapshot, with the fixes HL7
/// makes to a definition as it loads it, is what the generated one is
/// compared with.
void main() {
  Map<String, dynamic> fixture(String name) =>
      fhirJsonDecode(
            File(
              'test/fixtures/r4b/StructureDefinition-$name.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;

  /// The fixtures, with [differentialOnly] held without their snapshots.
  CanonicalResourceCache cacheWith(Set<String> differentialOnly) {
    final cache = CanonicalResourceCache();
    for (final f
        in Directory('test/fixtures/r4b').listSync().whereType<File>()) {
      final json = fhirJsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      if (differentialOnly.contains(json['id'])) json.remove('snapshot');
      cache.see(JsonNode.resource(json));
    }
    return cache;
  }

  const engine = FhirValidationEngine(r4Validation);

  /// HL7's Validation_VAL_Profile_NoSnapshot (Messages.properties).
  String noSnapshot(String url) =>
      'StructureDefinition $url has no snapshot - validation is against the '
      'snapshot, so it must be provided';

  List<String> errors(ValidationResults r) => [
    for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
      '${d.path}: ${d.diagnostics}',
  ];

  /// What a snapshot element constrains, for comparing two snapshots:
  /// the parts validation reads.
  List<String> shape(Map<String, dynamic> sd) => [
    for (final e in (sd['snapshot'] as Map)['element'] as List)
      jsonEncode({
        // in name order: the two are written in different orders
        for (final k in ((e as Map).keys.toList() as List<String>)..sort())
          if (const {
                'id',
                'path',
                'sliceName',
                'slicing',
                'min',
                'max',
                'type',
                'contentReference',
                'mustSupport',
                'isModifier',
              }.contains(k) ||
              k.startsWith('fixed') ||
              k.startsWith('pattern'))
            k: e[k],
        // the binding's extensions left out: the publisher that made
        // these (2022) kept isCommonBinding, which HL7 now leaves out of a
        // derived snapshot (ProfileUtilities.NON_INHERITED_ED_URLS)
        if (e['binding'] case final Map<String, dynamic> b)
          'binding': {'strength': b['strength'], 'valueSet': b['valueSet']},
        'constraint': [
          for (final c in e['constraint'] as List? ?? const [])
            (c as Map)['key'],
        ],
      }),
  ];

  test('a max written as a JSON number is read as its text', () async {
    // HL7's JSON parser reads a primitive by its text: the validator
    // suite's opdef-out-profile.json has "max": 0, and HL7's validator
    // (7.0.10) gives that element max "0"
    const url = 'http://example.org/StructureDefinition/no-address';
    final inner = cacheWith({})..see(
      JsonNode.resource({
        'resourceType': 'StructureDefinition',
        'url': url,
        'name': 'NoAddress',
        'status': 'active',
        'fhirVersion': '4.3.0',
        'kind': 'resource',
        'abstract': false,
        'type': 'Patient',
        'baseDefinition': 'http://hl7.org/fhir/StructureDefinition/Patient',
        'derivation': 'constraint',
        'differential': {
          'element': [
            {'id': 'Patient.address', 'path': 'Patient.address', 'max': 0},
          ],
        },
      }),
    );
    final cache = SnapshotResourceCache.over(inner, r4Validation);
    final sd = r4Validation.pathBinding.jsonOf(
      (await cache.getStructureDefinition(url))!,
    );
    final address = ((sd['snapshot'] as Map)['element'] as List).firstWhere(
      (e) => (e as Map)['id'] == 'Patient.address',
    );
    expect((address as Map)['max'], '0');
  });

  group('a profile held without a snapshot', () {
    const url = 'http://hl7.org/fhir/StructureDefinition/resprate';

    test('gets the snapshot HL7 publishes for it', () async {
      final cache = SnapshotResourceCache.over(
        cacheWith({'resprate'}),
        r4Validation,
      );
      final node = (await cache.getStructureDefinition(url))!;
      final made = r4Validation.pathBinding.jsonOf(node);
      // as HL7 loads the published one (R4ToRNLoader, PackageHackerR5):
      // the SimpleQuantity fix adds sqty-1, which this 2022 snapshot lacks
      final published = fixPackageResource(
        fixStructureDefinition(fixture('resprate'), '4.3.0'),
        '',
      );
      expect(shape(made), shape(published));
    });

    test('is generated once, and the cache given is not changed', () async {
      final inner = cacheWith({'resprate'});
      final cache = SnapshotResourceCache.over(inner, r4Validation);
      final first = await cache.getStructureDefinition(url);
      expect(await cache.getStructureDefinition(url), same(first));
      expect(SnapshotResourceCache.over(inner, r4Validation), same(cache));
      final held = await inner.getStructureDefinition(url);
      expect(held!.getChildByName('snapshot'), isNull);
    });

    test('whose base cannot be found comes back as it is held', () async {
      final inner =
          CanonicalResourceCache()..see(
            JsonNode.resource(fixture('resprate')..remove('snapshot')),
          );
      final cache = SnapshotResourceCache.over(inner, r4Validation);
      final node = await cache.getStructureDefinition(url);
      expect(node, same(await inner.getStructureDefinition(url)));
    });

    // Validated against its differential, an Observation using the
    // profile had every element the differential leaves out reported
    // unknown.
    Map<String, dynamic> observation({bool withValue = true}) => {
      'resourceType': 'Observation',
      'meta': {
        'profile': [url],
      },
      'status': 'final',
      'category': [
        {
          'coding': [
            {
              'system':
                  'http://terminology.hl7.org/CodeSystem/observation-category',
              'code': 'vital-signs',
            },
          ],
        },
      ],
      'code': {
        'coding': [
          {'system': 'http://loinc.org', 'code': '9279-1'},
        ],
      },
      'subject': {'reference': 'Patient/example'},
      'effectiveDateTime': '2026-12-09',
      'issued': '2026-12-09T10:00:00Z',
      if (withValue)
        'valueQuantity': {
          'value': 26,
          'unit': 'breaths/minute',
          'system': 'http://unitsofmeasure.org',
          'code': '/min',
        },
    };

    test('validates as it does with its published snapshot', () async {
      final published = await engine.validateFhirMap(
        structureToValidate: observation(),
        resourceCache: cacheWith({}),
      );
      final generated = await engine.validateFhirMap(
        structureToValidate: observation(),
        resourceCache: cacheWith({'resprate'}),
      );
      expect(errors(generated), errors(published));
      expect(errors(generated), isNot(contains(contains('issued'))));
    });

    test('still reports what the profile requires', () async {
      // vitalsigns: Observation.value[x] has no minimum, but vs-2 requires
      // a value or a dataAbsentReason (or a component)
      final r = await engine.validateFhirMap(
        structureToValidate: observation(withValue: false),
        resourceCache: cacheWith({'resprate'}),
      );
      expect(errors(r), contains(contains('vs-2')));
    });

    /// The fixtures without vitalsigns, resprate's base, and with
    /// resprate held without its snapshot.
    CanonicalResourceCache withoutBase() {
      final cache = CanonicalResourceCache();
      for (final f
          in Directory('test/fixtures/r4b').listSync().whereType<File>()) {
        final json =
            fhirJsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
        if (json['id'] == 'vitalsigns') continue;
        if (json['id'] == 'resprate') json.remove('snapshot');
        cache.see(JsonNode.resource(json));
      }
      return cache;
    }

    test('whose generation fails is reported as HL7 reports it', () async {
      // Validation_VAL_Profile_NoSnapshot (HL7 Messages.properties): HL7
      // never validates against a differential
      final r = await engine.validateFhirMap(
        structureToValidate: observation(),
        resourceCache: withoutBase(),
      );
      expect(errors(r), [
        // startInner: at the resource, with the versioned url
        'Observation: ${noSnapshot('$url|4.3.0')}',
      ]);
    });

    test('whose generation failed is tried again when fetched again', () async {
      final inner = withoutBase();
      final cache = SnapshotResourceCache.over(inner, r4Validation);
      final before = (await cache.getStructureDefinition(url))!;
      expect(before.getChildByName('snapshot'), isNull);
      expect(cache.problemWith(before), contains('vitalsigns'));
      inner.see(JsonNode.resource(fixture('vitalsigns')));
      final after = (await cache.getStructureDefinition(url))!;
      expect(after.getChildByName('snapshot'), isNotNull);
      expect(cache.problemWith(before), isNull);
    });

    test(
      'validated twice at once over one cache, validates the same',
      () async {
        final published = await engine.validateFhirMap(
          structureToValidate: observation(withValue: false),
          resourceCache: cacheWith({}),
        );
        final shared = cacheWith({'resprate'});
        final both = await Future.wait([
          for (var i = 0; i < 2; i++)
            engine.validateFhirMap(
              structureToValidate: observation(withValue: false),
              resourceCache: shared,
            ),
        ]);
        for (final r in both) {
          expect(errors(r), errors(published));
        }
      },
    );

    test('and its base, fetched at once, both get their snapshots', () async {
      // generation reads the base through the context while the base's
      // own fetch generates it: one definition, generated one at a time
      final cache = SnapshotResourceCache.over(
        cacheWith({'resprate', 'vitalsigns'}),
        r4Validation,
      );
      final both = await Future.wait([
        cache.getStructureDefinition(url),
        cache.getStructureDefinition(
          'http://hl7.org/fhir/StructureDefinition/vitalsigns',
        ),
      ]);
      for (final (node, name) in [
        (both[0]!, 'resprate'),
        (both[1]!, 'vitalsigns'),
      ]) {
        expect(
          shape(r4Validation.pathBinding.jsonOf(node)),
          shape(
            fixPackageResource(
              fixStructureDefinition(fixture(name), '4.3.0'),
              '',
            ),
          ),
          reason: name,
        );
      }
    });

    test(
      'for a model with no FHIRPath binding, is reported, not thrown',
      () async {
        // the test model's pathBinding throws UnimplementedError; generation
        // failing is HL7's logged failure, and the profile has no snapshot
        final r = await const FhirValidationEngine(TestModel()).validateFhirMap(
          structureToValidate: {'resourceType': 'Patient'},
          resourceCache: CanonicalResourceCache(),
          structureDefinition: JsonNode.resource({
            'resourceType': 'StructureDefinition',
            'url': 'http://example.org/StructureDefinition/active-patient',
            'kind': 'resource',
            'type': 'Patient',
            'baseDefinition': 'http://hl7.org/fhir/StructureDefinition/Patient',
            'derivation': 'constraint',
            'differential': {
              'element': [
                {'id': 'Patient.active', 'path': 'Patient.active', 'min': 1},
              ],
            },
          }),
        );
        expect(errors(r), [contains('has no snapshot')]);
      },
    );

    // The test model has no FHIRPath binding, so no snapshot is ever
    // generated through it: every definition held without one stays so.
    Map<String, dynamic> sd(
      String url,
      String type,
      String base, {
      List<Map<String, dynamic>>? snapshot,
      List<Map<String, dynamic>> differential = const [],
    }) => {
      'resourceType': 'StructureDefinition',
      'url': url,
      'name': type,
      'status': 'active',
      'kind': 'resource',
      'abstract': false,
      'type': type,
      'baseDefinition': base,
      'derivation': 'constraint',
      if (snapshot != null) 'snapshot': {'element': snapshot},
      'differential': {'element': differential},
    };
    const patientUrl = 'http://hl7.org/fhir/StructureDefinition/Patient';

    test(
      'of the resource type, the resource profiles are still checked',
      () async {
        // HL7's start(): startInner(type) reports the missing snapshot, then
        // the meta.profile loop validates against each profile regardless
        const profile = 'http://example.org/StructureDefinition/active';
        final cache =
            CanonicalResourceCache()
              ..see(
                JsonNode.resource(
                  sd(
                    patientUrl,
                    'Patient',
                    'http://hl7.org/fhir/StructureDefinition/DomainResource',
                    differential: [
                      {'id': 'Patient', 'path': 'Patient'},
                    ],
                  ),
                ),
              )
              ..see(
                JsonNode.resource(
                  sd(
                    profile,
                    'Patient',
                    patientUrl,
                    snapshot: [
                      {
                        'id': 'Patient',
                        'path': 'Patient',
                        'min': 0,
                        'max': '*',
                      },
                      {
                        'id': 'Patient.meta',
                        'path': 'Patient.meta',
                        'min': 0,
                        'max': '1',
                        'type': [
                          {'code': 'Meta'},
                        ],
                      },
                      {
                        'id': 'Patient.active',
                        'path': 'Patient.active',
                        'min': 1,
                        'max': '1',
                        'type': [
                          {'code': 'boolean'},
                        ],
                      },
                    ],
                  ),
                ),
              );
        final r = await const FhirValidationEngine(TestModel()).validateFhirMap(
          structureToValidate: {
            'resourceType': 'Patient',
            'meta': {
              'profile': [profile],
            },
          },
          resourceCache: cache,
        );
        // (Patient.meta's type is not in this cache: that error is the
        // cache's, not the point)
        expect(errors(r).first, 'Patient: ${noSnapshot(patientUrl)}');
        expect(
          errors(r),
          contains(contains('Patient.active: minimum required = 1')),
        );
      },
    );

    test('named as a type profile, is reported as HL7 reports it', () async {
      // one profile on the type: SNAPSHOT_IS_EMPTY, at the element that
      // holds the value (InstanceValidator checkChildByDefinition)
      const nameProfile = 'http://example.org/StructureDefinition/name';
      final cache =
          CanonicalResourceCache()
            ..see(
              JsonNode.resource(
                sd(
                  patientUrl,
                  'Patient',
                  'http://hl7.org/fhir/StructureDefinition/DomainResource',
                  snapshot: [
                    {'id': 'Patient', 'path': 'Patient', 'min': 0, 'max': '*'},
                    {
                      'id': 'Patient.name',
                      'path': 'Patient.name',
                      'min': 0,
                      'max': '*',
                      'type': [
                        {
                          'code': 'HumanName',
                          'profile': [nameProfile],
                        },
                      ],
                    },
                  ],
                ),
              ),
            )
            ..see(
              JsonNode.resource(
                sd(
                  nameProfile,
                  'HumanName',
                  'http://hl7.org/fhir/StructureDefinition/HumanName',
                  differential: [
                    {'id': 'HumanName', 'path': 'HumanName'},
                  ],
                ),
              ),
            );
      final r = await const FhirValidationEngine(TestModel()).validateFhirMap(
        structureToValidate: {
          'resourceType': 'Patient',
          'name': [
            {'family': 'Okello'},
          ],
        },
        resourceCache: cache,
      );
      const empty =
          "The snapshot for the profile '$nameProfile' is empty. This is "
          'usually due to a processing error logged elsewhere';
      expect(errors(r), ['Patient: $empty']);
    });

    test('one cache read by two models is completed for each', () {
      final inner = cacheWith({'resprate'});
      expect(
        SnapshotResourceCache.over(inner, const TestModel()),
        isNot(same(SnapshotResourceCache.over(inner, r4Validation))),
      );
    });

    test('given as the profile to validate against', () async {
      final r = await engine.validateFhirMap(
        structureToValidate: observation(withValue: false),
        resourceCache: cacheWith({}),
        structureDefinition: JsonNode.resource(
          fixture('resprate')..remove('snapshot'),
        ),
      );
      expect(errors(r), contains(contains('vs-2')));
    });
  });
}
