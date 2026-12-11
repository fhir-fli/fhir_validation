import 'dart:convert';
import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:test/test.dart';

/// Inputs the mutation fuzzer (tool/fuzz/fuzz_validator.dart) made the
/// validator throw on, 2026-12-10. A validator reports bad input; it does
/// not fail on it. Each is reported here as HL7's JsonParser reports it
/// (hapifhir/org.hl7.fhir.core bb1f1d6b: org.hl7.fhir.utilities
/// json.parser.JsonParser, org.hl7.fhir.r5 elementmodel.JsonParser).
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

  Future<List<String>> errors(String text) async {
    final r = await engine.validateFhirString(
      structureToValidate: text,
      resourceCache: cache,
    );
    return [
      for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
        d.diagnostics,
    ];
  }

  const wrongType = 'RESOURCETYPE_PROPERTY_WRONG_TYPE';
  test('a resourceType that is not a string ($wrongType)', () async {
    for (final (value, name) in [
      (1.5, 'Number'),
      ({'a': 1}, 'Object'),
      (['Patient'], 'Array'),
      (true, 'Boolean'),
      // Present as a JSON null: HL7's rt is a JsonNull, not absent.
      (null, 'Null'),
    ]) {
      expect(
        await errors(jsonEncode({'resourceType': value})),
        [
          "The JSON element 'resourceType' has the wrong JSON type: $name",
        ],
      );
    }
  });

  test('a contained resource whose resourceType is not a string '
      '(parseResource)', () async {
    expect(
      await errors(
        jsonEncode({
          'resourceType': 'Patient',
          'contained': [
            {'resourceType': 12, 'id': 'a'},
          ],
        }),
      ),
      contains(
        "The JSON element 'resourceType' has the wrong JSON type: Number",
      ),
    );
  });

  test('JSON that is not an object (parseSource)', () async {
    const start =
        'Failed to parse resource JSON: Unexpected content at start of JSON:';
    expect(await errors('["Patient"]'), ['$start OpenArray']);
    expect(await errors('"Patient"'), ['$start String']);
  });

  group('nesting (MAX_JSON_DEPTH, 500)', () {
    // parseDepth counts each object and array, the resource itself 1.
    // A number at the bottom: an empty array there is refused by HL7 for
    // another reason (Unexpected content at end of JSON: Close).
    String arrays(int depth) {
      Object? inner = [1];
      for (var i = 2; i < depth; i++) {
        inner = [inner];
      }
      return jsonEncode({'resourceType': 'Patient', 'x': inner});
    }

    // Extensions inside extensions, which the validator walks into: each
    // adds an array and an object.
    String extensions(int depth) {
      Object? inner = {'url': 'http://example.org/x', 'valueString': 'x'};
      for (var d = 3; d + 2 <= depth; d += 2) {
        inner = {
          'url': 'http://example.org/x',
          'extension': [inner],
        };
      }
      return jsonEncode({
        'resourceType': 'Patient',
        'extension': [inner],
      });
    }

    const refused =
        'Failed to parse resource JSON: Exceeded maximum JSON nesting depth '
        'of 500';
    test('501 deep is refused, 500 is not', () async {
      expect(await errors(arrays(501)), [refused]);
      expect(await errors(arrays(500)), isNot(contains(refused)));
    });
    test('far past it is refused, not a stack overflow', () async {
      expect(await errors(extensions(3001)), [refused]);
    });
    test('extensions 499 deep are validated without failing', () async {
      expect(await errors(extensions(499)), isNot(contains(refused)));
    });
  });

  test('a Coding.system that is not a string, in a bound code', () async {
    // Observation.category is a bound CodeableConcept; its system here a
    // number. HL7's JsonParser (policy EVERYTHING):
    // ERROR_PARSING_JSON_THE_PRIMITIVE_VALUE_MUST_BE_A_STRING.
    final r = await errors(
      jsonEncode({
        'resourceType': 'Observation',
        'status': 'final',
        'code': {'text': 'x'},
        'category': [
          {
            'coding': [
              {'system': 12, 'code': 'vital-signs'},
            ],
          },
        ],
      }),
    );
    expect(
      r,
      contains('Error parsing JSON: the primitive value must be a string'),
    );
  });

  test('an extension url that is not a string, under a pattern', () async {
    // A Patient profile whose name has a pattern holding one extension;
    // the instance's extension has a number for its url, so the pattern's
    // extension is not found (HL7's checkFixedValue,
    // "Extension count mismatch: unable to find extension").
    final sd =
        fhirJsonDecode(
                File(
                  'test/fixtures/r4b/StructureDefinition-Patient.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>
          ..['url'] = 'http://example.org/pattern-name-extension'
          ..['derivation'] = 'constraint'
          ..['baseDefinition'] =
              'http://hl7.org/fhir/StructureDefinition/Patient'
          ..remove('differential');
    for (final e
        in ((sd['snapshot'] as Map<String, dynamic>)['element']
                as List<dynamic>)
            .cast<Map<String, dynamic>>()) {
      if (e['id'] == 'Patient.name') {
        e['patternHumanName'] = {
          'extension': [
            {'url': 'http://example.org/e', 'valueString': 'x'},
          ],
        };
      }
    }
    cache.see(JsonNode.resource(sd));
    final r = await errors(
      jsonEncode({
        'resourceType': 'Patient',
        'meta': {
          'profile': ['http://example.org/pattern-name-extension'],
        },
        'name': [
          {
            'family': 'Ng',
            'extension': [
              {'url': 12, 'valueString': 'x'},
            ],
          },
        ],
      }),
    );
    expect(
      r,
      contains(
        contains(
          'Extension count mismatch: unable to find extension: '
          'http://example.org/e',
        ),
      ),
    );
  });

  group('blank values and quoted numbers, as HL7 validator_cli 7.0.10 '
      'reports them (errors only; ele-1 aside)', () {
    // Each expected list is HL7's output for the same Patient, run with
    // -version 4.0.1 -tx n/a; its ele-1 errors (FHIRPath over its own
    // element tree) are left out here.
    Future<List<String>> own(Map<String, dynamic> patient) async => [
      for (final e in await errors(jsonEncode(patient)))
        if (!e.contains('ele-1')) e,
    ];

    test('an empty boolean', () async {
      expect(await own({'resourceType': 'Patient', 'active': ''}), [
        'Error parsing JSON: the primitive value must be a boolean',
        'value cannot be empty',
      ]);
    });
    test('a boolean of only whitespace: a type error, then a hint', () async {
      expect(await own({'resourceType': 'Patient', 'active': '  '}), [
        'Error parsing JSON: the primitive value must be a boolean',
      ]);
    });
    test('an empty code with a required binding', () async {
      expect(await own({'resourceType': 'Patient', 'gender': ''}), [
        'value cannot be empty',
        'No code provided, and a code is required from the value set',
      ]);
    });
    test('an empty date', () async {
      expect(await own({'resourceType': 'Patient', 'birthDate': ''}), [
        'value cannot be empty',
      ]);
    });
    test('a quoted integer in its own form', () async {
      expect(
        await own({'resourceType': 'Patient', 'multipleBirthInteger': '5'}),
        ['Error parsing JSON: the primitive value must be a number'],
      );
    });
    test('a quoted integer that is not one: the value is still checked '
        '(HL7: "The value \' 5\' is not a valid integer")', () async {
      final r = await own({
        'resourceType': 'Patient',
        'multipleBirthInteger': ' 5',
      });
      expect(
        r.first,
        'Error parsing JSON: the primitive value must be a '
        'number',
      );
      expect(r, hasLength(greaterThan(1)));
    });
  });
}
