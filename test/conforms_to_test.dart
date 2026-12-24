import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_path/fhir_path.dart' show PathEngineException;
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:http/http.dart' show ClientException, Response;
import 'package:http/testing.dart';
import 'package:test/test.dart';

/// conformsTo() answered by validating, as HL7's InstanceValidator answers
/// it for its FHIRPath engine (InstanceValidator.conformsToProfile, 7.0.10):
/// the item is validated against the profile, and it conforms when there
/// are no errors. R4B fhirpath.html (read 2026-12-24): "Returns true if the
/// single input element conforms to the profile specified by the structure
/// argument, and false otherwise. If the structure cannot be resolved to a
/// valid profile, an error is thrown."
///
/// The first three are HL7's FHIRPath tests testConformsTo1-3
/// (fhir-test-cases tests-fhir-r4b.xml) on the same Patient example
/// (hl7.fhir.r4b.core 4.3.0 patient-example.json, fixtures/conforms_to).
/// HL7's own runner answers them with a stand-in host that knows two urls
/// (org.hl7.fhir.r4b FHIRPathTests.java, conformsToProfile); here the
/// Patient and Person definitions decide.
void main() {
  final cache = CanonicalResourceCache();
  for (final f in Directory('test/fixtures/r4b').listSync().whereType<File>()) {
    cache.see(
      JsonNode.resource(
        fhirJsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
      ),
    );
  }
  final example =
      fhirJsonDecode(
            File(
              'test/fixtures/conforms_to/patient-example.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;

  const patient = 'http://hl7.org/fhir/StructureDefinition/Patient';
  const person = 'http://hl7.org/fhir/StructureDefinition/Person';
  // A Patient profile that requires a birthDate.
  const born = 'http://example.org/StructureDefinition/patient-born';
  // A Patient profile whose own constraint asks conformsTo(born).
  const asksBorn = 'http://example.org/StructureDefinition/patient-asks-born';

  Map<String, dynamic> patientProfile(
    String url,
    List<Map<String, dynamic>> elements,
  ) => {
    'resourceType': 'StructureDefinition',
    'url': url,
    'name': url.split('/').last.replaceAll('-', ''),
    'status': 'draft',
    'fhirVersion': '4.3.0',
    'kind': 'resource',
    'abstract': false,
    'type': 'Patient',
    'baseDefinition': patient,
    'derivation': 'constraint',
    'differential': {'element': elements},
  };

  cache
    ..see(
      JsonNode.resource(
        patientProfile(born, [
          {'id': 'Patient', 'path': 'Patient'},
          {'id': 'Patient.birthDate', 'path': 'Patient.birthDate', 'min': 1},
        ]),
      ),
    )
    ..see(
      JsonNode.resource(
        patientProfile(asksBorn, [
          {
            'id': 'Patient',
            'path': 'Patient',
            'constraint': [
              {
                'key': 'born-1',
                'severity': 'error',
                'human': 'conforms to patient-born',
                'expression': "conformsTo('$born')",
              },
            ],
          },
        ]),
      ),
    );

  Map<String, dynamic> withoutBirthDate() =>
      Map.of(example)
        ..remove('birthDate')
        ..remove('_birthDate');

  Future<List<String>> evaluate(
    FhirNode input,
    String expression, {
    ResourceCache? resources,
  }) async {
    final lookup = resources ?? cache;
    final engine = await engineFor(
      r4Validation,
      lookup,
      host: ValidatorHostServices.validating(
        model: r4Validation,
        resourceCache: lookup,
      ),
    );
    final result = await engine.evaluate(input, engine.parse(expression));
    return [for (final n in result) n.primitiveValue ?? n.fhirType];
  }

  // The resource as the FHIR model builds it, and as plain JSON.
  final inputs = <String, FhirNode Function(Map<String, dynamic>)>{
    'typed': r4Validation.fromJson,
    'JSON': JsonNode.resource,
  };

  for (final MapEntry(key: form, value: build) in inputs.entries) {
    group('a $form resource', () {
      test('testConformsTo1: Patient conforms to Patient', () async {
        expect(
          await evaluate(build(example), "conformsTo('$patient')"),
          ['true'],
        );
      });

      test('testConformsTo2: a Patient is not a Person', () async {
        expect(
          await evaluate(build(example), "conformsTo('$person')"),
          ['false'],
        );
      });

      test('testConformsTo3: a url that is no profile is an error', () async {
        await expectLater(
          evaluate(build(example), "conformsTo('http://trash')"),
          throwsA(isA<PathEngineException>()),
        );
      });

      test('a profile it meets is true, one it fails is false', () async {
        expect(await evaluate(build(example), "conformsTo('$born')"), [
          'true',
        ]);
        expect(
          await evaluate(build(withoutBirthDate()), "conformsTo('$born')"),
          ['false'],
        );
      });

      if (form == 'typed') {
        test('a data type is checked against its own profile', () async {
          const humanName = 'http://hl7.org/fhir/StructureDefinition/HumanName';
          expect(
            await evaluate(
              build(example),
              "name.first().conformsTo('$humanName')",
            ),
            ['true'],
          );
          // Not of the profile's type (HL7 VALIDATION_VAL_PROFILE_WRONGTYPE).
          expect(
            await evaluate(
              build(example),
              "name.first().conformsTo('$patient')",
            ),
            ['false'],
          );
        });
      } else {
        // In plain JSON a part is typed by its element's name only (`name`),
        // which names no definition: it cannot be checked, which is not
        // the same as failing.
        test('a part with no type of its own is an error, not false', () async {
          await expectLater(
            evaluate(
              build(example),
              "name.first().conformsTo('http://hl7.org/fhir/StructureDefinition/HumanName')",
            ),
            throwsA(isA<PathEngineException>()),
          );
        });
      }
    });
  }

  group('a profile that cannot be found is never false', () {
    test('offline: not in the resources given', () async {
      // Only what was put in it: no client, nothing fetched.
      final offline = CanonicalResourceCache();
      await expectLater(
        evaluate(
          JsonNode.resource(example),
          "conformsTo('$born')",
          resources: offline,
        ),
        throwsA(isA<PathEngineException>()),
      );
    });

    test('online, but the server cannot be reached', () async {
      var asked = 0;
      final unreachable = OnlineResourceCache(
        parse: JsonNode.resource,
        client: MockClient((request) async {
          asked++;
          throw ClientException('no network', request.url);
        }),
      );
      await expectLater(
        evaluate(
          JsonNode.resource(example),
          "conformsTo('$born')",
          resources: unreachable,
        ),
        throwsA(isA<PathEngineException>()),
      );
      expect(asked, greaterThan(0));
    });

    test('online, and the server has no such profile', () async {
      final missing = OnlineResourceCache(
        parse: JsonNode.resource,
        client: MockClient((request) async => Response('', 404)),
      );
      await expectLater(
        evaluate(
          JsonNode.resource(example),
          "conformsTo('$born')",
          resources: missing,
        ),
        throwsA(isA<PathEngineException>()),
      );
    });
  });

  group('a constraint that asks conformsTo() during a validation', () {
    const engine = FhirValidationEngine(r4Validation);
    Future<List<String>> errors(Map<String, dynamic> resource) async {
      final results = await engine.validateFhirMap(
        structureToValidate: resource,
        structureDefinition: await cache.getStructureDefinition(asksBorn),
        resourceCache: cache,
      );
      return [
        for (final d
            in results.toJson()['error'] as List<ValidationDiagnostics>)
          d.diagnostics,
      ];
    }

    test('holds for a Patient that meets the profile it names', () async {
      expect(await errors(example), isEmpty);
    });

    test('fails for a Patient that does not', () async {
      expect(
        await errors(withoutBirthDate()),
        contains(contains('(born-1)')),
      );
    });
  });
}
