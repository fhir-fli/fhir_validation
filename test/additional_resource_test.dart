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

  // Both as validator_cli 7.0.10 reports them, -version 4.0.1.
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
