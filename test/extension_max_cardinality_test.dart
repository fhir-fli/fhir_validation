import 'dart:convert';
import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:test/test.dart';

/// R4B defining-extensions.html 2.5.1.3, Cardinality (read 2026-12-16): "The
/// cardinality constraints asserted by the extension definition itself
/// apply to any contexts where the extension is used." Maximum Cardinality:
/// "If the Extension maximum cardinality is 1, then the extension is only
/// allowed once on any element on which it appears. ... If the Extension
/// maximum cardinality is >1, then the extension is allowed up to the
/// specified number of times on any element on which it appears."
///
/// Unlike the minimum, which binds only where a profile uses the extension,
/// the maximum holds wherever the extension appears, profile or none.
/// fhir-fli/fhir_validation#35: an extension defined 0..1 was accepted
/// twice. HL7's validator_cli (7.0.2 and 7.0.10) accepts it too
/// (hapifhir/org.hl7.fhir.core#1602, closed stale), so its messages are
/// not the reference here; the wording is its Validation_VAL_Profile_Maximum.
void main() {
  final cache = CanonicalResourceCache();
  for (final f in Directory('test/fixtures/r4b').listSync().whereType<File>()) {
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

  /// An extension definition whose root allows [max], with a string value,
  /// usable on any element.
  String define(String name, String max) {
    final url = 'http://example.org/StructureDefinition/$name';
    final sd = jsonDecode(jsonEncode(base)) as Map<String, dynamic>;
    final elements =
        ((sd['snapshot'] as Map<String, dynamic>)['element'] as List)
            .cast<Map<String, dynamic>>();
    for (final e in elements) {
      if (e['id'] == 'Extension') e['max'] = max;
      if (e['id'] == 'Extension.url') e['fixedUri'] = url;
      if (e['id'] == 'Extension.value[x]') {
        e['type'] = [
          {'code': 'string'},
        ];
      }
    }
    cache.see(
      JsonNode.resource(
        sd
          ..['url'] = url
          ..['name'] = name
          ..['derivation'] = 'constraint'
          ..['baseDefinition'] =
              'http://hl7.org/fhir/StructureDefinition/Extension'
          ..['context'] = [
            {'type': 'element', 'expression': 'Element'},
          ]
          ..remove('differential'),
      ),
    );
    return url;
  }

  // The message names the definition as the other profile messages do,
  // url|version (the fixture's version, 4.3.0).
  final once = define('once', '1');
  final twice = define('twice', '2');
  final many = define('many', '*');
  final never = define('never', '0');

  /// A Patient profile slicing `extension` with one slice, [slice], typed
  /// to [extension], allowing it at most [max] times.
  String profile(String name, String extension, String max) {
    final url = 'http://example.org/StructureDefinition/$name';
    final sd =
        fhirJsonDecode(
              File(
                'test/fixtures/r4b/StructureDefinition-Patient.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final elements =
        ((sd['snapshot'] as Map<String, dynamic>)['element'] as List)
            .cast<Map<String, dynamic>>();
    final at = elements.indexWhere((e) => e['id'] == 'Patient.extension');
    elements[at]['slicing'] = {
      'discriminator': [
        {'type': 'value', 'path': 'url'},
      ],
      'rules': 'open',
    };
    elements.insert(at + 1, {
      'id': 'Patient.extension:s',
      'path': 'Patient.extension',
      'sliceName': 's',
      'min': 0,
      'max': max,
      'base': {'path': 'DomainResource.extension', 'min': 0, 'max': '*'},
      'type': [
        {
          'code': 'Extension',
          'profile': [extension],
        },
      ],
    });
    cache.see(
      JsonNode.resource(
        sd
          ..['url'] = url
          ..['name'] = name
          ..['derivation'] = 'constraint'
          ..['baseDefinition'] =
              'http://hl7.org/fhir/StructureDefinition/Patient'
          ..remove('differential'),
      ),
    );
    return url;
  }

  final slicedOnce = profile('sliced-once', once, '1');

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

  // An expected message, written over two lines.
  String message(String text) => text;

  List<Map<String, dynamic>> uses(String url, int n) => [
    for (var i = 0; i < n; i++) {'url': url, 'valueString': 'v$i'},
  ];

  Map<String, dynamic> patient(List<Map<String, dynamic>> extensions) => {
    'resourceType': 'Patient',
    'extension': extensions,
  };

  test('defined 0..1, used once: no error', () async {
    expect(await errors(patient(uses(once, 1))), isEmpty);
  });

  test('defined 0..1, used twice: an error naming the extension', () async {
    expect(await errors(patient(uses(once, 2))), [
      message(
        'Patient: Patient.extension:$once: max allowed = 1, but found 2 '
        '(from $once|4.3.0)',
      ),
    ]);
  });

  test('defined 0..2: twice is allowed, three times is not', () async {
    expect(await errors(patient(uses(twice, 2))), isEmpty);
    expect(await errors(patient(uses(twice, 3))), [
      message(
        'Patient: Patient.extension:$twice: max allowed = 2, but found 3 '
        '(from $twice|4.3.0)',
      ),
    ]);
  });

  test('defined 0..*: any number is allowed', () async {
    expect(await errors(patient(uses(many, 5))), isEmpty);
  });

  test('each url is counted on its own', () async {
    expect(
      await errors(patient([...uses(once, 1), ...uses(twice, 2)])),
      isEmpty,
    );
  });

  test('counted on each element, not across the resource', () async {
    // Once on the Patient and once on its name: two elements, once each.
    expect(
      await errors({
        ...patient(uses(once, 1)),
        'name': [
          {'family': 'Okello', 'extension': uses(once, 1)},
        ],
      }),
      isEmpty,
    );
    expect(
      await errors({
        'resourceType': 'Patient',
        'name': [
          {'family': 'Okello', 'extension': uses(once, 2)},
        ],
      }),
      [
        message(
          'Patient.name[0]: Patient.name[0].extension:$once: max allowed = 1, '
          'but found 2 (from $once|4.3.0)',
        ),
      ],
    );
  });

  test('defined 0..0: used once is an error', () async {
    expect(await errors(patient(uses(never, 1))), [
      message(
        'Patient: Patient.extension:$never: max allowed = 0, but found 1 '
        '(from $never|4.3.0)',
      ),
    ]);
  });

  test('a modifierExtension is counted on its own property', () async {
    expect(
      await errors({
        'resourceType': 'Patient',
        'extension': uses(once, 1),
        'modifierExtension': uses(once, 1),
      }),
      isNot(contains(contains('max allowed'))),
    );
  });

  test('on a primitive value too', () async {
    expect(
      await errors({
        'resourceType': 'Patient',
        'birthDate': '1970-01-01',
        '_birthDate': {'extension': uses(once, 2)},
      }),
      contains(contains('extension:$once: max allowed = 1, but found 2')),
    );
  });

  test('a url with a version is the same extension as the bare url', () async {
    expect(
      await errors(
        patient([
          ...uses(once, 1),
          {'url': '$once|4.3.0', 'valueString': 'x'},
        ]),
      ),
      contains(contains('extension:$once: max allowed = 1, but found 2')),
    );
  });

  test(
    'a profile slice that also limits it: both rules are reported',
    () async {
      // The extension's definition allows 1, and so does the profile's
      // slice: each maximum is broken, and each says so in its own words
      // (the slice's is HL7's Validation_VAL_Profile_Maximum on the slice).
      final found = await errors({
        ...patient(uses(once, 2)),
        'meta': {
          'profile': [slicedOnce],
        },
      });
      expect(found.where((e) => e.contains('max allowed')), [
        message(
          'Patient: Patient.extension:$once: max allowed = 1, but found 2 '
          '(from $once|4.3.0)',
        ),
        message(
          'Patient: Patient.extension:s: max allowed = 1, but found 2 '
          '(from $slicedOnce|4.3.0)',
        ),
      ]);
    },
  );
}
