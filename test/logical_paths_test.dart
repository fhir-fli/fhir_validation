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

  test('the element-name filter never refuses a path hasElementName '
      'finds the name in', () {
    // HL7's InstanceValidator.hasElementName for one path, with the
    // element taken to have a content reference (its recursion case on).
    bool finds(List<String> pathParts, List<String> nameParts) {
      if (pathParts.join('.') == nameParts.join('.')) return true;
      var pi = 0;
      var ni = 0;
      var mismatch = false;
      while (pi < pathParts.length && ni < nameParts.length) {
        final pathPart = pathParts[pi];
        final namePart = nameParts[ni];
        if (pathPart != namePart) {
          if (namePart.endsWith('[x]') &&
              pathPart == namePart.substring(0, namePart.length - 3) &&
              pi < pathParts.length - 1 &&
              pathParts[pi + 1].startsWith('ofType(')) {
            pi++;
          } else {
            mismatch = true;
          }
        }
        pi++;
        ni++;
      }
      if (!mismatch && pi == pathParts.length && ni == nameParts.length) {
        return true;
      }
      if (mismatch) return false;
      for (var i = nameParts.length; i < pathParts.length; i++) {
        if (pathParts[i] != nameParts.last) return false;
      }
      return true;
    }

    const vocabulary = [
      'Questionnaire',
      'item',
      'value',
      'value[x]',
      'ofType(string)',
      'valueString',
      'extension',
    ];
    const names = [
      'Questionnaire.item',
      'Questionnaire.item.item',
      'Extension.value[x]',
      'extension.value[x].extension',
      'item.value[x]',
    ];
    var found = 0;
    var runOn = 0;
    void each(List<String> parts) {
      for (final name in names) {
        final nameParts = name.split('.');
        if (!finds(parts, nameParts)) continue;
        found++;
        if (parts.length > nameParts.length &&
            !parts.any((p) => p.startsWith('ofType('))) {
          runOn++;
        }
        final viable = couldBeElementName(name);
        for (var n = 1; n <= parts.length; n++) {
          expect(
            viable(parts.sublist(0, n)),
            isTrue,
            reason: '${parts.join('.')} finds $name; refused at $n parts',
          );
        }
      }
      if (parts.length < 6) {
        for (final v in vocabulary) {
          each([...parts, v]);
        }
      }
    }

    each([]);
    // The instrument finds paths, some running on past the name (the
    // recursion case).
    expect(found, greaterThan(0));
    expect(runOn, greaterThan(0));
    expect(
      finds('Questionnaire.item.item.item'.split('.'), [
        'Questionnaire',
        'item',
      ]),
      isTrue,
    );
  });

  group('extension contexts, end to end', () {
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
    // An extension definition with [contexts], each (type, expression).
    String define(String name, List<(String, String)> contexts) {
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
              for (final (type, expression) in contexts)
                {'type': type, 'expression': expression},
            ]
            ..remove('differential'),
        ),
      );
      return url;
    }

    const engine = FhirValidationEngine(r4Validation);
    Future<List<String>> errors(Map<String, dynamic> resource) async {
      final r = await engine.validateFhirMap(
        structureToValidate: resource,
        resourceCache: cache,
      );
      return [
        for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
          '${d.path}: ${d.diagnostics}',
      ];
    }

    // [url] on a Patient, then inside its own valueCodeableConcept,
    // [depth] times.
    Map<String, dynamic> nested(String url, int depth) {
      var x = <String, dynamic>{'url': url, 'valueString': 'x'};
      for (var i = 0; i < depth; i++) {
        x = {
          'url': url,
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

    String notAllowed(String url, String element, String allowed) =>
        'The extension $url v4.3.0 is not allowed to be used at this point '
        '(this element is [$element]; allowed for this version = $allowed)';

    test('30 choices deep', () async {
      // HL7's validator_cli 7.0.10 ran out of memory on 14 levels; this
      // package took 20 s on 12 and ran out of memory on 16.
      final url = define('OnValue', [('element', 'Extension.value[x]')]);
      // Allowed on every extension inside a value; not on the Patient's
      // own, whose element is only Patient.
      final message = notAllowed(url, 'Patient', 'e:Extension.value[x]');
      expect(await errors(nested(url, 30)), ['Patient.extension[0]: $message']);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('a context on a base type of the path (checkExtensionContext: the '
        "path's first part's base types)", () async {
      // Extension.value[x] is Element.value[x] by Extension's base type.
      final url = define('OnElementValue', [('element', 'Element.value[x]')]);
      final message = notAllowed(url, 'Patient', 'e:Element.value[x]');
      expect(await errors(nested(url, 3)), ['Patient.extension[0]: $message']);
    });

    test('an extension context names its parent; the url then counts as a '
        'path for the element contexts after it (plist.add)', () async {
      final parent = define('Parent', [('element', 'Patient')]);
      // Its extension context does not name the parent, so the parent's
      // url joins the list, and its element context, the parent's url,
      // matches it.
      final child = define('Child', [
        ('extension', 'http://example.org/StructureDefinition/Other'),
        ('element', parent),
      ]);
      expect(
        await errors({
          'resourceType': 'Patient',
          'extension': [
            {
              'url': parent,
              'extension': [
                {'url': child, 'valueString': 'x'},
              ],
            },
          ],
        }),
        isEmpty,
      );
    });

    test(
      'a context on a recursive element (hasElementName: a path that '
      "runs on past a content reference, repeating the element's name)",
      () async {
        final url = define('OnItem', [('element', 'Questionnaire.item')]);
        Map<String, dynamic> item(int depth) => {
          'linkId': '$depth',
          'type': 'group',
          'extension': [
            {'url': url, 'valueString': 'x'},
          ],
          if (depth > 1) 'item': [item(depth - 1)],
        };
        expect(
          await errors({
            'resourceType': 'Questionnaire',
            'status': 'draft',
            'item': [item(4)],
          }),
          isEmpty,
        );
      },
    );
  });
}
