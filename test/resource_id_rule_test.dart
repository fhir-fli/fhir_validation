import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:test/test.dart';

/// HL7's InstanceValidator.validateResource (org.hl7.fhir.core master,
/// read 2026-12-25) checks a resource's own id, the element whose
/// definition's base is Resource.id: longer than 64 characters it reports
/// Resource_RES_ID_Malformed_Length, otherwise one failing
/// FormatUtilities.isValidId (RegexConstants.ID_REGEX,
/// `[A-Za-z0-9\-\.]{1,64}`, the regex on id.value in R4B id.profile.json)
/// Resource_RES_ID_Malformed_Chars. Messages.properties (same source):
/// "Invalid Resource id: Too long ({0} chars)" and "Invalid Resource id:
/// Invalid Characters (''{0}'')". The models read any id text (Java's
/// IdType.setValue: "TODO: add validation"), so the validator reports it.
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
  Future<List<String>> idErrors(Map<String, dynamic> resource) async {
    final r = await engine.validateFhirMap(
      structureToValidate: resource,
      resourceCache: cache,
    );
    return [
      for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
        if (d.diagnostics.startsWith('Invalid Resource id'))
          '${d.path}: ${d.diagnostics}',
    ];
  }

  Map<String, dynamic> patient(String id) => {
    'resourceType': 'Patient',
    'id': id,
  };

  test('a valid id is not reported', () async {
    expect(await idErrors(patient('pat-1.a')), isEmpty);
    expect(await idErrors(patient('a' * 64)), isEmpty);
  });

  test('an id with an underscore is reported', () async {
    expect(await idErrors(patient('rule_a')), [
      "Patient.id: Invalid Resource id: Invalid Characters ('rule_a')",
    ]);
  });

  test('an id longer than 64 characters is reported by its length', () async {
    expect(await idErrors(patient('a' * 67)), [
      'Patient.id: Invalid Resource id: Too long (67 chars)',
    ]);
  });

  test('a contained resource id is checked too', () async {
    final found = await idErrors({
      'resourceType': 'Patient',
      'id': 'p1',
      'contained': [
        {'resourceType': 'Organization', 'id': 'o_1'},
      ],
      'managingOrganization': {'reference': '#o_1'},
    });
    expect(found, hasLength(1));
    expect(found.single, endsWith("Invalid Characters ('o_1')"));
  });

  test('an id with only _id is reported as null, as HL7 reports it', () async {
    expect(
      await idErrors({
        'resourceType': 'Patient',
        '_id': {
          'extension': [
            {'url': 'http://example.org/x', 'valueString': 'y'},
          ],
        },
      }),
      hasLength(1),
    );
  });

  test('a numeric id is checked as its text', () async {
    expect(await idErrors({'resourceType': 'Patient', 'id': 123}), isEmpty);
  });

  test('the id is checked when the profile is for another type', () async {
    final r = await engine.validateFhirMap(
      structureToValidate: patient('bad_id'),
      structureDefinition: JsonNode.resource(
        fhirJsonDecode(
              File(
                'test/fixtures/r4b/StructureDefinition-Organization.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>,
      ),
      resourceCache: cache,
    );
    final errors = [
      for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
        d.diagnostics,
    ];
    expect(
      errors,
      contains("Invalid Resource id: Invalid Characters ('bad_id')"),
    );
    expect(errors.any((e) => e.startsWith('Specified profile type')), isTrue);
  });
}
