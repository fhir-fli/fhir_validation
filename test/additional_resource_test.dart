import 'dart:convert';
import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:test/test.dart';

/// A resource FHIR does not define (an additional resource, marked by the
/// tools extension additional-resource) names its definition in
/// resourceDefinition, as HL7's JsonParser.parse and InstanceValidator.start
/// read it (hapifhir/org.hl7.fhir.core bb1f1d6b); messages are HL7's
/// (Messages.properties): VALIDATION_ADDITIONAL_RESOURCE_ABSENT, _WRONG,
/// _NO_WRONG, _NO, RESOURCEDEFINITION_PROPERTY_WRONG_TYPE and _UNKNOWN.
/// Found by HL7's validator suite, viewdefinition-profile-definition and
/// its -derived, -wrong and -absent cases (fhir-test-cases 876e36e).
void main() {
  final cache = CanonicalResourceCache();
  Map<String, dynamic> fixture(String name) =>
      fhirJsonDecode(
            File(
              'test/fixtures/r4b/StructureDefinition-$name.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  for (final f in Directory('test/fixtures/r4b').listSync().whereType<File>()) {
    cache.see(
      JsonNode.resource(
        fhirJsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
      ),
    );
  }

  // Thing: DomainResource's elements under another name, marked as an
  // additional resource; ThingProfile constrains it.
  // Its url is a core one, as an additional resource's is
  // (http://hl7.org/fhir/StructureDefinition/ViewDefinition), so its type
  // finds it.
  const thing = 'http://hl7.org/fhir/StructureDefinition/Thing';
  const thingVersioned = '$thing|1.0.0';
  final domain = fixture('DomainResource');
  final elements = [
    for (final e
        in (domain['snapshot'] as Map<String, dynamic>)['element']
            as List<dynamic>)
      (jsonDecode(jsonEncode(e)) as Map<String, dynamic>)
        ..['id'] = (e as Map<String, dynamic>)['id'].toString().replaceFirst(
          'DomainResource',
          'Thing',
        )
        ..['path'] = e['path'].toString().replaceFirst(
          'DomainResource',
          'Thing',
        ),
  ];
  cache
    ..see(
      JsonNode.resource(
        {
          ...domain,
          'id': 'Thing',
          'url': thing,
          'version': '1.0.0',
          'name': 'Thing',
          'type': 'Thing',
          'abstract': false,
          'derivation': 'specialization',
          'baseDefinition':
              'http://hl7.org/fhir/StructureDefinition/DomainResource',
          'extension': [
            {
              'url':
                  'http://hl7.org/fhir/tools/StructureDefinition/additional-resource',
              'valueBoolean': true,
            },
          ],
          'snapshot': {'element': elements},
        }..remove('differential'),
      ),
    )
    ..see(
      JsonNode.resource(
        {
          ...domain,
          'id': 'ThingProfile',
          'url': 'http://example.org/StructureDefinition/ThingProfile',
          'version': '1.0.0',
          'name': 'ThingProfile',
          'type': 'Thing',
          'abstract': false,
          'derivation': 'constraint',
          'baseDefinition': thing,
          'snapshot': {'element': elements},
        }..remove('differential'),
      ),
    );

  const engine = FhirValidationEngine(r4Validation);
  Future<List<String>> issues(
    Map<String, dynamic> resource, {
    String level = 'error',
    bool againstProfile = false,
  }) async {
    final r = await engine.validateFhirMap(
      structureToValidate: resource,
      resourceCache: cache,
      structureDefinition:
          againstProfile
              ? await cache.getStructureDefinition(
                'http://example.org/StructureDefinition/ThingProfile',
              )
              : null,
    );
    return [
      for (final d in r.toJson()[level] as List<ValidationDiagnostics>)
        d.diagnostics,
    ];
  }

  Map<String, dynamic> aThing([
    Object? resourceDefinition = thingVersioned,
  ]) => {
    'resourceType': 'Thing',
    if (resourceDefinition != null) 'resourceDefinition': resourceDefinition,
    'language': 'en',
  };

  test('named by its definition, it is read with it', () async {
    expect(await issues(aThing()), isEmpty);
  });
  test('against a profile of it, the definition named is still the '
      'resource it specialises', () async {
    expect(await issues(aThing(), againstProfile: true), isEmpty);
  });
  test('without one', () async {
    const absent =
        'This resource is an additional resource, so must have a '
        "resourceDefinition of '$thingVersioned'";
    expect(await issues(aThing(null)), [absent]);
  });
  test('naming another definition it knows', () async {
    const profile = 'http://example.org/StructureDefinition/ThingProfile';
    const wrong =
        "The value for resourceDefinition of '$profile' must be "
        "'$thingVersioned'";
    expect(await issues(aThing(profile)), [wrong]);
  });
  test('naming one it does not know', () async {
    const unknown = 'http://example.org/StructureDefinition/Nothing';
    expect(
      await issues(aThing(unknown)),
      contains(
        "The 'resourceDefinition' is '$unknown', but no additional "
        'resource is known for that reference',
      ),
    );
  });
  test('not a string', () async {
    expect(
      await issues(aThing(12)),
      contains(
        "The JSON element for 'resourceDefinition' has the wrong JSON "
        'type: Number',
      ),
    );
  });

  // The rest as validator_cli 7.0.10 reports them (-version 4.0.1 for the
  // two Patients with their own definition, 4.3.0 after).
  test('read as the type of the definition named', () async {
    const bundle = 'http://hl7.org/fhir/StructureDefinition/Bundle|4.3.0';
    // HL7: "Unrecognized property 'foo'" and the _NO warning only; type is
    // Bundle's, not an unknown Patient element.
    final resource = {
      'resourceType': 'Patient',
      'resourceDefinition': bundle,
      'type': 'collection',
      'foo': 1,
    };
    final r = await engine.validateFhirMap(
      structureToValidate: resource,
      resourceCache: cache,
    );
    final errors = r.toJson()['error'] as List<ValidationDiagnostics>;
    expect(
      [for (final d in errors) (d.diagnostics, d.path)],
      [
        (
          'Element not found in StructureDefinition (from '
              'http://hl7.org/fhir/StructureDefinition/Bundle|4.3.0)',
          'Bundle.foo',
        ),
      ],
    );
    expect(
      await issues(resource, level: 'warning'),
      contains(
        'This resource is not an additional resource, so should not have a '
        "resourceDefinition of '$bundle'",
      ),
    );
  });
  group('against a profile for another type', () {
    // validator_cli 7.0.10, -version 4.3.0 -profile <the profile>:
    // VALIDATION_VAL_PROFILE_WRONGTYPE, and nothing checked against it;
    // what HL7's JSON parser finds, reading the resource as its own type
    // ("Unrecognized property 'foo'"), is still reported.
    Future<List<String>> against(
      String profile,
      Map<String, dynamic> resource,
    ) async {
      final r = await engine.validateFhirMap(
        structureToValidate: resource,
        resourceCache: cache,
        structureDefinition: await cache.getStructureDefinition(profile),
      );
      return [
        for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
          d.diagnostics,
      ];
    }

    test('read as another type by its resourceDefinition', () async {
      const notFound =
          'Element not found in StructureDefinition (from '
          'http://hl7.org/fhir/StructureDefinition/Bundle|4.3.0)';
      const wrong =
          "Specified profile type was 'Patient' in profile "
          "'http://hl7.org/fhir/StructureDefinition/Patient|4.3.0', but "
          "found type 'Bundle'";
      expect(
        await against('http://hl7.org/fhir/StructureDefinition/Patient', {
          'resourceType': 'Patient',
          'resourceDefinition':
              'http://hl7.org/fhir/StructureDefinition/Bundle|4.3.0',
          'type': 'collection',
          'foo': 1,
        }),
        [notFound, wrong],
      );
    });
    test('a Bundle: its first entry is checked instead', () async {
      // HL7: "Unrecognized property 'foo'" at Bundle.entry[0].resource,
      // and nothing of the Bundle (its missing type).
      final r = await engine.validateFhirMap(
        structureToValidate: {
          'resourceType': 'Bundle',
          'entry': [
            {
              'resource': {'resourceType': 'Patient', 'foo': 1},
            },
          ],
        },
        resourceCache: cache,
        structureDefinition: await cache.getStructureDefinition(
          'http://hl7.org/fhir/StructureDefinition/Patient',
        ),
      );
      final errors = r.toJson()['error'] as List<ValidationDiagnostics>;
      expect(
        [for (final d in errors) (d.diagnostics, d.path)],
        [
          (
            'Element not found in StructureDefinition (from '
                'http://hl7.org/fhir/StructureDefinition/Patient|4.3.0)',
            'Bundle.entry[0].resource.foo',
          ),
        ],
      );
    });
    test('a Bundle: its first entry keeps its place in the Bundle', () async {
      // HL7's getFirstEntry pushes the entry's resource onto the Bundle's
      // node stack, so an extension whose context is
      // Bundle.entry.resource is allowed on it (validator_cli 7.0.10: no
      // issue; the same Patient alone is refused that extension).
      const url = 'http://example.org/StructureDefinition/on-entry';
      final extension = fixture('Extension');
      cache.see(
        JsonNode.resource(
          {
            ...extension,
            'id': 'on-entry',
            'url': url,
            'name': 'OnEntry',
            'derivation': 'constraint',
            'baseDefinition':
                'http://hl7.org/fhir/StructureDefinition/Extension',
            'context': [
              {'type': 'element', 'expression': 'Bundle.entry.resource'},
            ],
          }..remove('differential'),
        ),
      );
      final r = await engine.validateFhirMap(
        structureToValidate: {
          'resourceType': 'Bundle',
          'entry': [
            {
              'resource': {
                'resourceType': 'Patient',
                'extension': [
                  {'url': url, 'valueString': 'a'},
                ],
              },
            },
          ],
        },
        resourceCache: cache,
        structureDefinition: await cache.getStructureDefinition(
          'http://hl7.org/fhir/StructureDefinition/Patient',
        ),
      );
      expect(r.toJson()['error'], isEmpty);
    });
    test('a Bundle: what the parser finds outside the first entry', () async {
      // HL7: "This property must be a simple value, not an Array" and
      // "Unrecognized property 'foo'" at Bundle.entry[1].resource, and
      // "Unrecognized property 'foo'" at Bundle; nothing of the Bundle's
      // missing type.
      final r = await engine.validateFhirMap(
        structureToValidate: {
          'resourceType': 'Bundle',
          'foo': 1,
          'entry': [
            {
              'resource': {'resourceType': 'Patient'},
            },
            {
              'resource': {
                'resourceType': 'Patient',
                'foo': 2,
                'gender': [1],
              },
            },
          ],
        },
        resourceCache: cache,
        structureDefinition: await cache.getStructureDefinition(
          'http://hl7.org/fhir/StructureDefinition/Patient',
        ),
      );
      final errors = r.toJson()['error'] as List<ValidationDiagnostics>;
      expect(
        {for (final d in errors) (d.diagnostics.split(' (').first, d.path)},
        {
          ('Element not found in StructureDefinition', 'Bundle.foo'),
          (
            'Element not found in StructureDefinition',
            'Bundle.entry[1].resource.foo',
          ),
          (
            'This property must be a simple value, not an Array',
            'Bundle.entry[1].resource.gender',
          ),
        },
      );
    });
    test('a Bundle whose first entry is another type', () async {
      const wrong =
          "Specified profile type was 'Patient' in profile "
          "'http://hl7.org/fhir/StructureDefinition/Patient|4.3.0', but "
          "found type 'Bundle'";
      expect(
        await against('http://hl7.org/fhir/StructureDefinition/Patient', {
          'resourceType': 'Bundle',
          'type': 'collection',
          'entry': [
            {
              'resource': {'resourceType': 'Bundle', 'type': 'collection'},
            },
          ],
        }),
        [wrong],
      );
    });
    test('of another resourceType', () async {
      const wrong =
          "Specified profile type was 'Bundle' in profile "
          "'http://hl7.org/fhir/StructureDefinition/Bundle|4.3.0', but "
          "found type 'Patient'";
      expect(
        await against('http://hl7.org/fhir/StructureDefinition/Bundle', {
          'resourceType': 'Patient',
          'id': 'a',
        }),
        [wrong],
      );
    });
  });

  const wrongType =
      "The JSON element for 'resourceDefinition' has the wrong JSON type: "
      'Number';
  test('not a string: its text is still compared', () async {
    const noWrong =
        "The value for resourceDefinition of '12' does not match the required "
        "value of 'http://hl7.org/fhir/StructureDefinition/Patient|4.3.0'. "
        "In addition, this is not an additional resource, and shouldn't "
        'have a resourceDefinition at all';
    expect(
      await issues({'resourceType': 'Patient', 'resourceDefinition': 12}),
      [wrongType, noWrong],
    );
  });
  test('with no resourceType, still told', () async {
    expect(await issues({'id': 'a', 'resourceDefinition': 12}), [
      wrongType,
      'ResourceType is missing',
    ]);
  });
  group('inside another resource, never read', () {
    Map<String, dynamic> bundle(Map<String, dynamic> resource) => {
      'resourceType': 'Bundle',
      'type': 'collection',
      'entry': [
        {'fullUrl': 'http://example.org/Thing/1', 'resource': resource},
      ],
    };
    test('naming one unknown, or its own: nothing', () async {
      for (final rd in [
        'http://example.org/StructureDefinition/Nothing',
        'http://hl7.org/fhir/StructureDefinition/Patient|4.3.0',
      ]) {
        final resource = bundle({
          'resourceType': 'Patient',
          'resourceDefinition': rd,
        });
        expect(await issues(resource), isEmpty, reason: rd);
        expect(
          await issues(resource, level: 'warning'),
          isNot(contains(contains('resourceDefinition'))),
          reason: rd,
        );
      }
    });
    test('so an additional resource is told it has none', () async {
      // HL7 (R5, a Bundle entry ViewDefinition with the right
      // resourceDefinition): VALIDATION_ADDITIONAL_RESOURCE_ABSENT.
      const absent =
          'This resource is an additional resource, so must have a '
          "resourceDefinition of '$thingVersioned'";
      expect(await issues(bundle(aThing())), [absent]);
    });
  });

  group('a resource FHIR defines', () {
    const patient = 'http://hl7.org/fhir/StructureDefinition/Patient|4.3.0';
    test('with its own definition: a warning', () async {
      final resource = {
        'resourceType': 'Patient',
        'resourceDefinition': patient,
      };
      expect(await issues(resource), isEmpty);
      expect(
        await issues(resource, level: 'warning'),
        contains(
          'This resource is not an additional resource, so should not have '
          "a resourceDefinition of '$patient'",
        ),
      );
    });
    test('with its definition unversioned: an error', () async {
      const unversioned = 'http://hl7.org/fhir/StructureDefinition/Patient';
      final resource = {
        'resourceType': 'Patient',
        'resourceDefinition': unversioned,
      };
      expect(
        await issues(resource),
        contains(
          "The value for resourceDefinition of '$unversioned' does not match "
          "the required value of '$patient'. In addition, this is not an "
          "additional resource, and shouldn't have a resourceDefinition at "
          'all',
        ),
      );
    });
  });
}
