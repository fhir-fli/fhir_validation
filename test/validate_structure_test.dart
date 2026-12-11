import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_validation/fhir_validation.dart';
import 'package:test/test.dart';

import 'support/test_model.dart';

void main() {
  group('validateStructure Tests', () {
    test('Validates a simple ObjectNode successfully', () async {
      final node = ObjectNode(path: 'Patient')
        ..children.add(
          PropertyNode(path: 'Patient.id')
            ..key = ValueNode('id', 'id')
            ..value = LiteralNode('12345', '12345', path: 'Patient.id'),
        );
      final elements = {'Patient.id': typed('Patient.id', 'string')};

      final results = await validateStructure(
        model: testModel,
        node: node,
        elements: elements,
        type: 'Patient',
        resourceCache: CanonicalResourceCache(),
      );

      expect(results.results, isEmpty); // No errors expected
    });

    test('Reports missing fields in ObjectNode', () async {
      // Create a node with a property that's NOT in the StructureDefinition
      final node = ObjectNode(path: 'Patient')
        ..children.add(
          PropertyNode(path: 'Patient.unknownField')
            ..key = ValueNode('unknownField', 'unknownField')
            ..value = LiteralNode('test', 'test', path: 'Patient.unknownField'),
        );

      final results = await validateStructure(
        model: testModel,
        node: node,
        elements: {},
        type: 'Patient',
        resourceCache: CanonicalResourceCache(),
      );

      expect(results.results, isNotEmpty);
      expect(
        results.results.first.diagnostics,
        contains('Element not found in StructureDefinition'),
      );
    });

    test(
      'a resourceType property of a known type is not an unknown element',
      () async {
        final node = ObjectNode(path: 'Patient')
          ..children.add(
            PropertyNode(path: 'Patient.resourceType')
              ..key = ValueNode('resourceType', 'resourceType')
              ..value = LiteralNode(
                'Patient',
                'Patient',
                path: 'Patient.resourceType',
              ),
          );

        final results = await validateStructure(
          model: testModel,
          node: node,
          elements: {},
          type: 'Patient',
          resourceCache: CanonicalResourceCache(),
        );

        expect(results.results, isEmpty);
      },
    );

    test('Validates nested properties in ObjectNode', () async {
      final node = ObjectNode(path: 'Patient')
        ..children.add(
          PropertyNode(path: 'Patient.name')
            ..key = ValueNode('name', 'name')
            ..value = (ArrayNode(path: 'Patient.name')
              ..children.add(
                ObjectNode(path: 'Patient.name[0]')
                  ..children.add(
                    // HumanName.given repeats (max *), so its JSON is an
                    // array. The test gave a bare string, which HL7's
                    // parser rejects ("must be a JSON Array").
                    PropertyNode(path: 'Patient.name[0].given')
                      ..key = ValueNode('given', 'given')
                      ..value = (ArrayNode(path: 'Patient.name[0].given')
                        ..children.add(
                          LiteralNode(
                            'John',
                            'John',
                            path: 'Patient.name[0].given[0]',
                          ),
                        )),
                  ),
              )),
        );
      final elements = {
        'Patient.name': typed('Patient.name', 'HumanName'),
        'Patient.name.given': typed('Patient.name.given', 'string'),
      };
      // Create a minimal StructureDefinition for HumanName
      final humanNameStructureDefinition = resource({
        'resourceType': 'StructureDefinition',
        'id': 'HumanName',
        'url': 'http://hl7.org/fhir/StructureDefinition/HumanName',
        'name': 'HumanName',
        'type': 'HumanName',
        'kind': 'complex-type',
        'abstract': false,
        'status': 'active',
        'snapshot': {
          'element': [
            {'path': 'HumanName', 'min': 0, 'max': '1'},
            {
              'path': 'HumanName.given',
              'min': 0,
              'max': '*',
              'type': [
                {'code': 'string'},
              ],
            },
          ],
        },
      });
      // Create a resourceCache that can return the HumanName
      // StructureDefinition.
      final resourceCache = _TestResourceCache(humanNameStructureDefinition);

      final results = await validateStructure(
        model: testModel,
        node: node,
        elements: elements,
        type: 'Patient',
        resourceCache: resourceCache,
      );

      expect(results.results, isEmpty); // No errors expected
    });

    test('Fails validation for invalid primitive value', () async {
      final node = ObjectNode(path: 'Patient')
        ..children.add(
          PropertyNode(path: 'Patient.active')
            ..key = ValueNode('active', 'active')
            ..value = LiteralNode('yes', 'yes', path: 'Patient.active'),
        );

      final results = await validateStructure(
        model: testModel,
        node: node,
        elements: {'Patient.active': typed('Patient.active', 'boolean')},
        type: 'Patient',
        resourceCache: CanonicalResourceCache(),
      );

      // HL7's JsonParser (a JSON string where a boolean belongs), then its
      // checkPrimitive on the text (TYPE_SPECIFIC_CHECKS_DT_BOOLEAN_VALUE).
      expect(
        results.results.map((r) => r.diagnostics),
        containsAll([
          'Error parsing JSON: the primitive value must be a boolean',
          "Boolean values must be 'true' or 'false'",
        ]),
      );
    });

    test('a required binding rejects a code outside the value set', () async {
      final node = ObjectNode(path: 'Observation')
        ..children.add(
          PropertyNode(path: 'Observation.status')
            ..key = ValueNode('status', 'status')
            ..value = LiteralNode('bogus', 'bogus', path: 'Observation.status'),
        );
      final cache =
          CanonicalResourceCache()..see(
            resource({
              'resourceType': 'ValueSet',
              'url': 'http://example.org/vs/status',
              'compose': {
                'include': [
                  {
                    'system': 'http://example.org/cs',
                    'concept': [
                      {'code': 'final'},
                      {'code': 'amended'},
                    ],
                  },
                ],
              },
            }),
          );

      final results = await validateStructure(
        model: testModel,
        node: node,
        elements: {
          'Observation.status': typed(
            'Observation.status',
            'code',
            binding: {
              'strength': 'required',
              'valueSet': 'http://example.org/vs/status',
            },
          ),
        },
        type: 'Observation',
        resourceCache: cache,
      );

      expect(
        results.results.map((r) => r.diagnostics),
        contains(
          'Code "bogus" is not valid according to ValueSet '
          'http://example.org/vs/status',
        ),
      );
    });

    test('a string pattern and a numeric range are checked', () async {
      final node = ObjectNode(path: 'Observation')
        ..children.addAll([
          PropertyNode(path: 'Observation.id')
            ..key = ValueNode('id', 'id')
            ..value = LiteralNode(
              'no spaces',
              'no spaces',
              path: 'Observation.id',
            ),
          PropertyNode(path: 'Observation.valueInteger')
            ..key = ValueNode('valueInteger', 'valueInteger')
            ..value = LiteralNode(7, '7', path: 'Observation.valueInteger'),
        ]);

      final results = await validateStructure(
        model: testModel,
        node: node,
        elements: {
          'Observation.id': element({
            'path': 'Observation.id',
            'type': [
              {'code': 'string'},
            ],
            'patternString': r'^[A-Za-z0-9\-\.]+$',
          }),
          'Observation.value[x]': element({
            'path': 'Observation.value[x]',
            'type': [
              {'code': 'integer'},
              {'code': 'string'},
            ],
            'minValueInteger': 10,
            'maxValueInteger': 20,
          }),
        },
        type: 'Observation',
        resourceCache: CanonicalResourceCache(),
      );

      final diagnostics = results.results.map((r) => r.diagnostics).toList();
      expect(
        diagnostics,
        // HL7's message for a pattern too (_DT_Fixed_Wrong, "Value is
        // '{0}' but is fixed to '{1}' in the profile {2}").
        contains(contains("Value is 'no spaces' but is fixed to")),
      );
      expect(
        diagnostics,
        contains(contains('less than the minimum allowed value: 10')),
      );
    });

    test('a pattern on a primitive is its exact value, not a regex', () async {
      // ElementDefinition.pattern[x] (StructureDefinition-ElementDefinition
      // .json, hl7.fhir.r4b.core#4.3.0): "When pattern[x] is used to
      // constrain a primitive, it means that the value provided in the
      // pattern[x] must match the instance value exactly." It was matched
      // as a regular expression, so ".*" let any value through.
      Future<List<String>> check(String value) async {
        final node = ObjectNode(path: 'Observation')
          ..children.add(
            PropertyNode(path: 'Observation.id')
              ..key = ValueNode('id', 'id')
              ..value = LiteralNode(value, value, path: 'Observation.id'),
          );
        final results = await validateStructure(
          model: testModel,
          node: node,
          elements: {
            'Observation.id': element({
              'path': 'Observation.id',
              'type': [
                {'code': 'string'},
              ],
              'patternString': '.*',
            }),
          },
          type: 'Observation',
          resourceCache: CanonicalResourceCache(),
        );
        return results.results.map((r) => r.diagnostics).toList();
      }

      expect(await check('.*'), isEmpty);
      expect(
        await check('anything'),
        contains(contains("Value is 'anything' but is fixed to '.*'")),
      );
    });

    test('a date that does not parse is reported', () async {
      final node = ObjectNode(path: 'Patient')
        ..children.add(
          PropertyNode(path: 'Patient.birthDate')
            ..key = ValueNode('birthDate', 'birthDate')
            ..value = LiteralNode(
              'yesterday',
              'yesterday',
              path: 'Patient.birthDate',
            ),
        );
      final results = await validateStructure(
        model: testModel,
        node: node,
        elements: {'Patient.birthDate': typed('Patient.birthDate', 'date')},
        type: 'Patient',
        resourceCache: CanonicalResourceCache(),
      );
      expect(
        results.results.map((r) => r.diagnostics),
        contains('Value "yesterday" is not a valid date format.'),
      );
    });

    // ElementDefinition.maxLength, as HL7's InstanceValidator.checkPrimitive
    // applies it (hapifhir/org.hl7.fhir.core 89a4df6d): string, uri, oid,
    // uuid, url, canonical, dateTime, date and code; 0 means no limit;
    // Type_Specific_Checks_DT_Primitive_Length, "value is longer than
    // permitted maximum length of {0}". It was not checked before 0.13.11.
    group('maxLength', () {
      Future<List<String>> run(String type, Object value, int maxLength) async {
        final node = ObjectNode(path: 'Patient')
          ..children.add(
            PropertyNode(path: 'Patient.x')
              ..key = ValueNode('x', 'x')
              ..value = LiteralNode(value, '$value', path: 'Patient.x'),
          );
        final results = await validateStructure(
          model: testModel,
          node: node,
          elements: {
            'Patient.x': element({
              'path': 'Patient.x',
              'maxLength': maxLength,
              'type': [
                {'code': type},
              ],
            }),
          },
          type: 'Patient',
          resourceCache: CanonicalResourceCache(),
        );
        return [
          for (final r in results.results)
            if (r.diagnostics.contains('maximum length')) r.diagnostics,
        ];
      }

      test('a string longer than maxLength is an error', () async {
        expect(await run('string', 'abcdef', 5), [
          'value is longer than permitted maximum length of 5',
        ]);
      });
      test('a string as long as maxLength is not', () async {
        expect(await run('string', 'abcde', 5), isEmpty);
      });
      test('a code and a uri are limited too', () async {
        expect(await run('code', 'abcdef', 5), hasLength(1));
        expect(await run('uri', 'urn:abcdef', 5), hasLength(1));
      });
      test('maxLength 0 is no limit', () async {
        expect(await run('string', 'abcdef', 0), isEmpty);
      });
      test('a string over 1 MB gets the 1 MB message instead', () async {
        // Type_Specific_Checks_DT_String_Length, "value is longer than
        // permitted maximum length of 1 MB (1048576 bytes)".
        const message =
            'value is longer than permitted maximum length of 1 MB '
            '(1048576 bytes)';
        expect(await run('string', 'a' * 1048577, 5), [message]);
      });
      test('an integer is not limited by length', () async {
        expect(await run('integer', 123456, 5), isEmpty);
      });
    });
  });
}

// Test ResourceCache that provides StructureDefinitions
class _TestResourceCache extends CanonicalResourceCache {
  _TestResourceCache(FhirNode? humanName) {
    if (humanName != null) {
      _cache['HumanName'] = humanName;
      _cache['http://hl7.org/fhir/StructureDefinition/HumanName'] = humanName;
    }
  }
  final Map<String, FhirNode> _cache = {};

  @override
  Future<FhirNode?> getStructureDefinition(String? type) async {
    if (type == null) return null;
    final cached =
        _cache[type] ?? _cache['http://hl7.org/fhir/StructureDefinition/$type'];
    if (cached != null) return cached;
    return super.getStructureDefinition(type);
  }
}
