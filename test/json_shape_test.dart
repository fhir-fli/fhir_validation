import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:test/test.dart';

/// A primitive's JSON as HL7's JsonParser reads it (hapifhir/
/// org.hl7.fhir.core, elementmodel JsonParser, parseChildPrimitive and
/// parseChildPrimitiveInstance): a value that is not a JSON boolean, number
/// or string, or else a `_` partner that is not an object, is reported, by
/// the element's name and path, and nothing more of it is read (its
/// constraints included). Those problems are reported even where a
/// profile for another type stops the rest of the check. Expected texts
/// and paths are validator_cli 7.0.10's (-version 4.3.0).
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

  Future<List<(String, String)>> errors(String json, {String? profile}) async {
    final r = await engine.validateFhirString(
      structureToValidate: json,
      resourceCache: cache,
      structureDefinition:
          profile == null
              ? null
              : await cache.getStructureDefinition(
                'http://hl7.org/fhir/StructureDefinition/$profile',
              ),
    );
    return [
      for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
        (d.path, d.diagnostics.split(' (from ').first),
    ];
  }

  test('an object where a primitive belongs: not read, no ele-1', () async {
    expect(await errors('{"resourceType":"Patient","gender":{"x":1}}'), [
      (
        'Patient.gender',
        'This property must be a simple value, not an Object (gender at '
            'Patient.gender)',
      ),
    ]);
  });
  test('a partner that is no object: named as the element', () async {
    expect(
      await errors(
        '{"resourceType":"Patient","gender":"male","_gender":"x"}',
      ),
      [
        (
          'Patient.gender',
          'This property must be an object, not a Primitive property '
              '(gender at Patient.gender)',
        ),
      ],
    );
  });
  test('a partner that is no array where the value is one', () async {
    // HL7's THIS_BASE_PROPERTY_MUST_BE_AN_ARRAY_NOT_ describes the value.
    expect(
      await errors(
        '{"resourceType":"Patient","name":[{"given":["Jo"],'
        '"_given":{"id":"a"}}]}',
      ),
      [
        (
          'Patient.name[0].given',
          'This base property must be an Array, not an Array',
        ),
      ],
    );
  });
  test('an object in an array of primitives: the element path', () async {
    expect(
      await errors(
        '{"resourceType":"Patient","name":[{"family":"A","given":[{"a":1}]}]}',
      ),
      [
        (
          'Patient.name[0].given',
          'This property must be a simple value, not an Object (given at '
              'Patient.name[0].given)',
        ),
      ],
    );
  });
  group('against a profile for another type', () {
    test('the parser problems are still reported', () async {
      final found = await errors(
        '{"resourceType":"Patient","gender":{"x":1},"_birthDate":"x",'
        '"name":[{"given":[{"a":1}]}]}',
        profile: 'Observation',
      );
      const gender =
          'This property must be a simple value, not an Object (gender at '
          'Patient.gender)';
      const birthDate =
          'This property must be an object, not a Primitive property '
          '(birthDate at Patient.birthDate)';
      const given =
          'This property must be a simple value, not an Object (given at '
          'Patient.name[0].given)';
      const wrong =
          "Specified profile type was 'Observation' in profile "
          "'http://hl7.org/fhir/StructureDefinition/Observation|4.3.0', "
          "but found type 'Patient'";
      expect(found.map((e) => e.$2).toSet(), {
        gender,
        birthDate,
        given,
        wrong,
      });
    });
    test('a null is no simple value', () async {
      expect(
        await errors(
          '{"resourceType":"Patient","gender":null}',
          profile: 'Observation',
        ),
        [
          (
            'Patient.gender',
            'This property must be a simple value, not a Null (gender at '
                'Patient.gender)',
          ),
          (
            'Patient',
            "Specified profile type was 'Observation' in profile "
                "'http://hl7.org/fhir/StructureDefinition/Observation|4.3.0', "
                "but found type 'Patient'",
          ),
        ],
      );
    });
  });

  // Each expectation is validator_cli 7.0.10's (-version 4.3.0) for the
  // same JSON, its errors only (the dom-6 and best-practice warnings left
  // out).
  group('what is not read', () {
    test('is not counted toward a minimum', () async {
      expect(
        await errors(
          '{"resourceType":"Observation","status":{"x":1},'
          '"code":{"text":"a"}}',
        ),
        [
          (
            'Observation.status',
            'This property must be a simple value, not an Object (status at '
                'Observation.status)',
          ),
          (
            'Observation',
            'Observation.status: minimum required = 1, but only found 0',
          ),
        ],
      );
    });
    test('has no constraints checked, at its position', () async {
      expect(
        await errors(
          '{"resourceType":"Patient","name":[{"family":"A",'
          '"given":["a",{"x":1}],"_given":[null,"bad"]}]}',
        ),
        [
          (
            'Patient.name[0].given',
            'This property must be a simple value, not an Object (given at '
                'Patient.name[0].given)',
          ),
        ],
      );
    });
  });
  group("a partner's problems are the element's", () {
    test('an array beside a single value', () async {
      expect(
        await errors(
          '{"resourceType":"Patient","gender":"male","_gender":[{}]}',
        ),
        [
          (
            'Patient.gender',
            'This property must be an object, not an Array (gender at '
                'Patient.gender)',
          ),
        ],
      );
    });
    test('a partner alone', () async {
      expect(await errors('{"resourceType":"Patient","_birthDate":"x"}'), [
        (
          'Patient.birthDate',
          'This property must be an object, not a Primitive property '
              '(birthDate at Patient.birthDate)',
        ),
      ]);
    });
    test("inside it: the parser's with no index, the rest with one", () async {
      expect(
        await errors(
          '{"resourceType":"Patient","name":[{"family":"A","given":["a"],'
          '"_given":[{},{"id":"x"}]}]}',
        ),
        [
          ('Patient.name[0].given', 'Object must have some content'),
          (
            'Patient.name[0].given[1]',
            'Invariant violation: All FHIR elements must have a @value or '
                'children (ele-1)',
          ),
        ],
      );
    });
  });

  // validator_cli 7.0.10 (-version 4.3.0), errors only; the unknown
  // extension's own error left out where the test is about the JSON.
  group('a choice', () {
    test('is named by its definition, value[x], where HL7 parses it', () async {
      final found = await errors(
        '{"resourceType":"Patient","extension":[{"url":'
        '"http://hl7.org/fhir/StructureDefinition/patient-mothersMaidenName",'
        '"valueString":["a"]}]}',
      );
      expect(
        found,
        contains((
          'Patient.extension[0].value[x]',
          'This property must be a simple value, not an Array (valueString '
              'at Patient.extension[0].value[x])',
        )),
      );
      // Inside a partner, in the path and in the text.
      final nested = await errors(
        '{"resourceType":"Patient","name":[{"family":"A","given":["a"],'
        '"_given":[{"extension":[{"url":"http://a.org/y",'
        '"valueString":{"x":1}}]}]}]}',
      );
      expect(
        nested,
        contains((
          'Patient.name[0].given.extension[0].value[x]',
          'This property must be a simple value, not an Object (valueString '
              'at Patient.name[0].given.extension[0].value[x])',
        )),
      );
    });
    test(
      "is read by its definition's first type; the rest are unknown",
      () async {
        // HL7's parseChildItem breaks at the first type with a key, so
        // valueBoolean is "Unrecognized property" (here: Element not found).
        expect(
          await errors(
            '{"resourceType":"Observation","status":"final",'
            '"code":{"text":"a"},"valueString":{"x":1},"valueBoolean":true}',
          ),
          unorderedEquals([
            (
              'Observation.valueBoolean',
              'Element not found in StructureDefinition',
            ),
            (
              'Observation.value[x]',
              'This property must be a simple value, not an Object '
                  '(valueString at Observation.value[x])',
            ),
          ]),
        );
      },
    );
  });

  /// A profile on Observation whose element [id] gets [changes].
  String observationProfile(
    String name,
    String id,
    Map<String, Object> changes,
  ) {
    final sd =
        fhirJsonDecode(
              File(
                'test/fixtures/r4b/StructureDefinition-Observation.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final url = 'http://example.org/StructureDefinition/$name';
    sd
      ..['url'] = url
      ..['derivation'] = 'constraint'
      ..['baseDefinition'] =
          'http://hl7.org/fhir/StructureDefinition/Observation'
      ..remove('differential');
    final elements =
        (sd['snapshot'] as Map<String, dynamic>)['element'] as List<dynamic>;
    for (final e in elements.cast<Map<String, dynamic>>()) {
      if (e['id'] == id) e.addAll(changes);
    }
    cache.see(JsonNode.resource(sd));
    return url;
  }

  // validator_cli 7.0.10 (-version 4.3.0), errors only.
  group('read once, by the base definition', () {
    test("a complex type's _ partner reads nothing", () async {
      expect(
        await errors(
          '{"resourceType":"Observation","status":"final",'
          '"code":{"text":"a"},"_valueQuantity":{"id":"q"},'
          '"valueString":"hello"}',
        ),
        [
          (
            'Observation._valueQuantity',
            'Element not found in StructureDefinition',
          ),
        ],
      );
    });
    test("a choice's first type is the base's, whatever the profile", () async {
      // The profile lists string first; the base lists CodeableConcept
      // first, and HL7 parses by the base: valueString is unknown, once.
      final url = observationProfile('string-first', 'Observation.value[x]', {
        'type': [
          {'code': 'string'},
          {'code': 'CodeableConcept'},
        ],
      });
      expect(
        await errors(
          '{"resourceType":"Observation","meta":{"profile":["$url"]},'
          '"status":"final","code":{"text":"x"},"valueString":"a",'
          '"valueCodeableConcept":{"text":"c"}}',
        ),
        [
          (
            'Observation.valueString',
            'Element not found in StructureDefinition',
          ),
        ],
      );
    });
  });
  group('a minimum', () {
    test('partly met is reported', () async {
      final url = observationProfile('two-ids', 'Observation.identifier', {
        'min': 2,
      });
      expect(
        await errors(
          '{"resourceType":"Observation","meta":{"profile":["$url"]},'
          '"identifier":[{"value":"a"}],"status":"final",'
          '"code":{"text":"x"}}',
        ),
        [
          (
            'Observation',
            'Observation.identifier: minimum required = 2, but only found 1',
          ),
        ],
      );
    });
    test('an extension with no url says so', () async {
      expect(
        await errors(
          '{"resourceType":"Patient","extension":[{"valueString":"x"}]}',
        ),
        unorderedEquals([
          (
            'Patient.extension[0]',
            'Extension.url is required in order to identify, use and '
                'validate the extension',
          ),
          (
            'Patient.extension[0]',
            'Extension.url: minimum required = 1, but only found 0',
          ),
        ]),
      );
    });
    test('counts only the objects of a complex list', () async {
      // HL7's parseChildComplex reads no string where an Identifier
      // belongs: 1 found, not 2.
      final url = observationProfile(
        'two-ids-again',
        'Observation.identifier',
        {
          'min': 2,
        },
      );
      final found = await errors(
        '{"resourceType":"Observation","meta":{"profile":["$url"]},'
        '"identifier":[{"value":"a"},"x"],"status":"final",'
        '"code":{"text":"x"}}',
      );
      expect(
        found,
        contains((
          'Observation',
          'Observation.identifier: minimum required = 2, but only found 1',
        )),
      );
    });
    test('a null, object or array url is no url', () async {
      for (final url in ['null', '{}', '["http://a.org/x"]']) {
        expect(
          await errors(
            '{"resourceType":"Patient","extension":[{"url":$url,'
            '"valueString":"x"}]}',
          ),
          contains((
            'Patient.extension[0]',
            'Extension.url is required in order to identify, use and '
                'validate the extension',
          )),
          reason: url,
        );
      }
    });
    test('an array where one object belongs counts none', () async {
      final found = await errors(
        '{"resourceType":"Observation","status":"final",'
        '"code":[{"text":"a"},{"text":"b"}]}',
      );
      expect(
        found,
        contains((
          'Observation',
          'Observation.code: minimum required = 1, but only found 0',
        )),
      );
      expect(found.map((e) => e.$2), isNot(contains(startsWith('Too many'))));
    });
    test('inside a partner, on its own line', () async {
      final r = await engine.validateFhirString(
        structureToValidate:
            '{"resourceType":"Patient",\n"birthDate":"2000-01-01",\n'
            '"_birthDate":{\n"extension":[\n{"valueString":"x"}]}}',
        resourceCache: cache,
      );
      final minimum = (r.toJson()['error'] as List<ValidationDiagnostics>)
          .firstWhere((d) => d.diagnostics.contains('minimum required'));
      expect(minimum.path, 'Patient.birthDate.extension[0]');
      expect(minimum.line, 5);
    });
  });
}
