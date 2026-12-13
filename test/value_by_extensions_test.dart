import 'dart:convert';
import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:test/test.dart';

/// A primitive value given only by its `_name` part (extensions, no
/// value) is a value: ext-1 (`extension.exists() != value.exists()`)
/// holds for an extension whose value is only extensions. HL7's
/// valueset-parameter-extension-name-no-value case (fhir-test-cases
/// 876e36e, valid in HL7) was a false ext-1 until fhir_r4 0.15.3
/// (PrimitiveType.isEmpty).
void main() {
  final cache = CanonicalResourceCache();
  for (final f in Directory('test/fixtures/r4b').listSync().whereType<File>()) {
    cache.see(
      JsonNode.resource(
        fhirJsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
      ),
    );
  }

  Future<List<String>> errors(Map<String, dynamic> resource) async {
    final r = await const FhirValidationEngine(r4Validation).validateFhirString(
      structureToValidate: jsonEncode(resource),
      resourceCache: cache,
    );
    return [
      for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
        '${d.path}: ${d.diagnostics}',
    ];
  }

  const dar = 'http://hl7.org/fhir/StructureDefinition/data-absent-reason';

  Map<String, dynamic> patient(Map<String, dynamic> inner) => {
    'resourceType': 'Patient',
    'extension': [
      {
        'url': 'http://example.org/fhir/StructureDefinition/x',
        'extension': [
          {'url': 'name', ...inner},
        ],
      },
    ],
    'active': true,
  };

  test('a value that is only extensions satisfies ext-1', () async {
    final found = await errors(
      patient({
        '_valueCode': {
          'extension': [
            {'url': dar, 'valueCode': 'unknown'},
          ],
        },
      }),
    );
    expect(found, isNot(contains(contains('(ext-1)'))));
  });

  test('neither value nor extensions still fails ext-1', () async {
    final found = await errors(patient({}));
    expect(found, contains(contains('(ext-1)')));
  });
}
