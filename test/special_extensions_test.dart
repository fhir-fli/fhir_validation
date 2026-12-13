import 'dart:convert';
import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:test/test.dart';

/// Extensions HL7's validator knows with no definition loaded
/// (SpecialExtensions). Each expectation was measured with validator_cli
/// 7.0.10 (-version 4.0.1 -tx n/a), which loads no package defining
/// instance-name or the build urls below.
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

  const sd = 'http://hl7.org/fhir/StructureDefinition';
  const unknown =
      'Patient.meta.extension[1]: The extension $sd/zz-not-real could not '
      'be found so is not allowed here';
  const notHere =
      'Patient.extension[0]: The extension $sd/instance-name v4.5.0 is not '
      'allowed to be used at this point (this element is [Patient]; allowed '
      'for this version = e:Resource.meta)';

  test('instance-name is known, an unknown url is not', () async {
    expect(
      await errors({
        'resourceType': 'Patient',
        'meta': {
          'extension': [
            {'url': '$sd/instance-name', 'valueString': 'x'},
            {'url': '$sd/zz-not-real', 'valueString': 'y'},
          ],
        },
        'active': true,
      }),
      [unknown],
    );
  });

  test("HL7's definitions check the value", () async {
    final found = await errors({
      'resourceType': 'Patient',
      'meta': {
        'extension': [
          {'url': '$sd/instance-name', 'valueBoolean': true},
          {'url': '$sd/instance-description', 'valueBoolean': true},
        ],
      },
      'active': true,
    });
    expect(
      found,
      containsAll([
        contains(
          "The Extension '$sd/instance-name' definition allows for the types "
          '[string] but found type boolean',
        ),
        contains(
          "The Extension '$sd/instance-description' definition allows for "
          'the types [markdown] but found type boolean',
        ),
      ]),
    );
  });

  test('and where it may be used', () async {
    expect(
      await errors({
        'resourceType': 'Patient',
        'extension': [
          {'url': '$sd/instance-name', 'valueString': 'x'},
        ],
        'active': true,
      }),
      // HL7 reports it at Patient, the element holding the extension;
      // this validator, at the extension (as for every context error).
      [
        notHere,
      ],
    );
  });

  test('the build urls it knows with no definition pass unchecked', () async {
    expect(
      await errors({
        'resourceType': 'Patient',
        'extension': [
          {
            'url':
                'http://hl7.org/fhir/build/StructureDefinition/'
                'binding-definition',
            'valueString': 'x',
          },
          {
            'url': 'http://hl7.org/fhir/build/StructureDefinition/definition',
            'valueBoolean': true,
          },
        ],
        'active': true,
      }),
      isEmpty,
    );
  });
}
