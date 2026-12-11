import 'dart:convert';
import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:fhir_validation/src/validation/logical_paths.dart';
import 'package:test/test.dart';

/// HL7's NodeStack.pushInternal (hapifhir/org.hl7.fhir.core bb1f1d6b),
/// building the set as HL7 does: each parent path isRealPath lets through,
/// with the element's name, and for a choice `name.ofType(T)` and the
/// typed name; then the object's own type.
Set<String> hl7Paths(Set<String> parent, Level level) => {
  for (final lp in parent)
    if (LogicalPaths.isRealPath(lp, level.tail))
      for (final step in level.steps) '$lp.$step',
  ...level.own,
};

typedef Level = ({String tail, List<String> steps, Set<String> own});

void main() {
  group('the paths held as built are the paths HL7 builds', () {
    // An extension whose valueCodeableConcept holds an extension, nested,
    // under a Patient: the shape that triples HL7's set at each level.
    const extension = (
      tail: 'extension',
      steps: ['extension'],
      own: {'Extension'},
    );
    const value = (
      tail: 'value[x]',
      steps: [
        'value[x]',
        'value.ofType(CodeableConcept)',
        'valueCodeableConcept',
      ],
      own: {'CodeableConcept'},
    );
    // The base types, which isRealPath limits.
    const element = (tail: 'id', steps: ['id'], own: {'string'});

    for (final levels in <List<Level>>[
      [extension, value, extension, value, extension],
      [extension, value, extension, value, extension, value, extension],
      [extension, element],
      [
        (tail: 'text', steps: ['text'], own: {'Narrative'}),
      ],
    ]) {
      test('${levels.length} levels', () {
        // Patient, and an object whose own paths are the base types.
        for (final start in [
          {'Patient'},
          {'Element', 'DomainResource', 'Resource'},
        ]) {
          var expected = start;
          var held = LogicalPaths(start);
          for (final level in levels) {
            expected = hl7Paths(expected, level);
            held = LogicalPaths.under(
              held,
              tail: level.tail,
              steps: level.steps,
              own: level.own,
            );
          }
          expect(held.listed(100000), expected.toList()..sort());
          for (final p in expected) {
            expect(held.contains(p), isTrue, reason: p);
          }
          for (final p in [
            'Patient.extension.value',
            'Element.extension.id',
            'Patient.extension.valueString',
            'Extension',
            '',
          ]) {
            expect(held.contains(p), expected.contains(p), reason: p);
          }
        }
      });
    }

    test('past the limit, listed says so', () {
      var held = LogicalPaths({'Patient'});
      for (var i = 0; i < 8; i++) {
        held = LogicalPaths.under(
          held,
          tail: value.tail,
          steps: value.steps,
          own: value.own,
        );
      }
      // 3^8 = 6,561 from Patient, and more from each CodeableConcept.
      expect(held.listed(1000), isNull);
      expect(held.listed(100000), hasLength(greaterThan(6561)));
    });
  });

  test('an extension 30 choices deep is checked against its context', () async {
    // HL7's validator_cli 7.0.10 ran out of memory on 14 levels; this
    // package took 20 s on 12 and ran out of memory on 16.
    final cache = CanonicalResourceCache();
    for (final f
        in Directory('test/fixtures/r4b').listSync().whereType<File>()) {
      cache.see(
        JsonNode.resource(
          fhirJsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
        ),
      );
    }
    final base =
        fhirJsonDecode(
              File(
                'test/fixtures/r4b/StructureDefinition-Extension.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    String define(String name, String context) {
      final url = 'http://example.org/StructureDefinition/$name';
      cache.see(
        JsonNode.resource(
          (jsonDecode(jsonEncode(base)) as Map<String, dynamic>)
            ..['url'] = url
            ..['name'] = name
            ..['derivation'] = 'constraint'
            ..['baseDefinition'] =
                'http://hl7.org/fhir/StructureDefinition/Extension'
            ..['context'] = [
              {'type': 'element', 'expression': context},
            ]
            ..remove('differential'),
        ),
      );
      return url;
    }

    final onValue = define('OnValue', 'Extension.value[x]');
    Map<String, dynamic> nested(int depth) {
      var x = <String, dynamic>{'url': onValue, 'valueString': 'x'};
      for (var i = 0; i < depth; i++) {
        x = {
          'url': onValue,
          'valueCodeableConcept': {
            'extension': [x],
          },
        };
      }
      return {
        'resourceType': 'Patient',
        'extension': [x],
      };
    }

    const engine = FhirValidationEngine(r4Validation);
    final r = await engine.validateFhirMap(
      structureToValidate: nested(30),
      resourceCache: cache,
    );
    final errors = [
      for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
        '${d.path}: ${d.diagnostics}',
    ];
    // Allowed on every extension inside a value; not on the Patient's own,
    // whose element is only Patient.
    const message =
        'is not allowed to be used at this point (this element is '
        '[Patient]; allowed for this version = e:Extension.value[x])';
    expect(errors, [
      'Patient.extension[0]: The extension $onValue v4.3.0 $message',
    ]);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
