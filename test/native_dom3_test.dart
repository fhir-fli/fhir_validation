import 'dart:convert';
import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:test/test.dart';

/// dom-3 as HL7 enforces it, in code (InstanceValidator
/// .checkContainedReferences), never by its expression, and the policy
/// for held resources (ContainedPolicy). Each expectation is
/// validator_cli 7.0.10's own output, run with -version 4.0.1 on the same
/// resource, or HL7's suite outcome where it says so.
void main() {
  final cache = CanonicalResourceCache();
  for (final f in Directory('test/fixtures/r4b').listSync().whereType<File>()) {
    cache.see(
      JsonNode.resource(
        fhirJsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
      ),
    );
  }

  Future<List<String>> dom3(
    Map<String, dynamic> resource, {
    ContainedPolicy policy = ContainedPolicy.checkValid,
  }) async {
    final r = await FhirValidationEngine(
      r4Validation,
      validateContains: policy,
    ).validateFhirString(
      structureToValidate: jsonEncode(resource),
      resourceCache: cache,
    );
    return [
      for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
        if (d.diagnostics.contains('dom-3')) '${d.path}: ${d.diagnostics}',
    ];
  }

  String orphan(String path, String id) =>
      "$path: The contained resource '$id' is not referenced to from "
      'elsewhere in the containing resource nor does it refer to the '
      'containing resource (dom-3)';

  Map<String, dynamic> practitioner([String? id = 'p1']) => {
    'resourceType': 'Practitioner',
    if (id != null) 'id': id,
    'name': [
      {'family': 'Doe'},
    ],
  };
  Map<String, dynamic> organization(
    String id, [
    Map<String, dynamic> more = const {},
  ]) => {'resourceType': 'Organization', 'id': id, 'name': 'O', ...more};
  Map<String, dynamic> narrative(String inner) => {
    'status': 'generated',
    'div': '<div xmlns="http://www.w3.org/1999/xhtml">$inner</div>',
  };

  test('referred to by a Reference: no error', () async {
    expect(
      await dom3({
        'resourceType': 'Patient',
        'contained': [practitioner()],
        'generalPractitioner': [
          {'reference': '#p1'},
        ],
      }),
      isEmpty,
    );
  });

  test("referred to by nothing: HL7's message, at the contained one", () async {
    expect(
      await dom3({
        'resourceType': 'Patient',
        'contained': [practitioner()],
      }),
      [orphan('Patient.contained[0]', 'p1')],
    );
  });

  test("no id: named 'null'", () async {
    expect(
      await dom3({
        'resourceType': 'Patient',
        'contained': [practitioner(null)],
      }),
      [orphan('Patient.contained[0]', 'null')],
    );
  });

  test('a reference to # refers to the container', () async {
    expect(
      await dom3({
        'resourceType': 'Patient',
        'contained': [
          organization('o1', {
            'partOf': {'reference': '#'},
          }),
        ],
      }),
      isEmpty,
    );
  });

  test('referred to by one that is referred to: no error', () async {
    expect(
      await dom3({
        'resourceType': 'Patient',
        'contained': [
          organization('o1', {
            'partOf': {'reference': '#o2'},
          }),
          organization('o2'),
        ],
        'managingOrganization': {'reference': '#o1'},
      }),
      isEmpty,
    );
  });

  test('a chain the container does not start: both reported', () async {
    expect(
      await dom3({
        'resourceType': 'Patient',
        'contained': [
          organization('o1', {
            'partOf': {'reference': '#o2'},
          }),
          organization('o2'),
        ],
      }),
      [
        orphan('Patient.contained[0]', 'o1'),
        orphan('Patient.contained[1]', 'o2'),
      ],
    );
  });

  test('a narrative link or image refers to it', () async {
    for (final inner in ['<a href="#p1">gp</a>', '<img src="#p1"/>']) {
      expect(
        await dom3({
          'resourceType': 'Patient',
          'text': narrative(inner),
          'contained': [practitioner()],
        }),
        isEmpty,
        reason: inner,
      );
    }
    expect(
      await dom3({
        'resourceType': 'Patient',
        'text': narrative('<p>see p1</p>'),
        'contained': [practitioner()],
      }),
      [orphan('Patient.contained[0]', 'p1')],
    );
  });

  test('a canonical or uri refers to it; a canonical url does not', () async {
    expect(
      await dom3({
        'resourceType': 'Questionnaire',
        'status': 'draft',
        'contained': [organization('p1')],
        'item': [
          {'linkId': '1', 'type': 'choice', 'answerValueSet': '#p1'},
        ],
      }),
      isEmpty,
    );
    expect(
      await dom3({
        'resourceType': 'Patient',
        'contained': [practitioner()],
        'extension': [
          {'url': 'http://example.org/x', 'valueUri': '#p1'},
        ],
      }),
      isEmpty,
    );
    expect(
      await dom3({
        'resourceType': 'Questionnaire',
        'status': 'draft',
        'url': '#p1',
        'contained': [organization('p1')],
      }),
      [orphan('Questionnaire.contained[0]', 'p1')],
    );
  });

  group('references between contained resources', () {
    // A typed reference to a contained resource validates it against its
    // target profile, in the container's context (checkReference,
    // forLocalReference), once per profile (ResourceValidationTracker).
    // validator_cli 7.0.10, -version 4.0.1, on each resource.
    Map<String, dynamic> orgs(List<Map<String, dynamic>> contained) => {
      'resourceType': 'Patient',
      'contained': contained,
    };
    Map<String, dynamic> partOf(String id, String ref) => organization(id, {
      'partOf': {'reference': ref},
    });

    test('two that refer to each other: neither reported', () async {
      expect(
        await dom3(orgs([partOf('o1', '#o2'), partOf('o2', '#o1')])),
        isEmpty,
      );
    });

    test('a chain of three: the first two reported', () async {
      expect(
        await dom3(
          orgs([partOf('o1', '#o2'), partOf('o2', '#o3'), organization('o3')]),
        ),
        [
          orphan('Patient.contained[0]', 'o1'),
          orphan('Patient.contained[1]', 'o2'),
        ],
      );
    });

    test('a pair referring to each other, and one nobody refers to', () async {
      expect(
        await dom3(
          orgs([partOf('o1', '#o2'), partOf('o2', '#o1'), organization('o3')]),
        ),
        [orphan('Patient.contained[2]', 'o3')],
      );
    });

    test('# from one validated first as a target does not count', () async {
      expect(
        await dom3(orgs([partOf('o1', '#o2'), partOf('o2', '#')])),
        [
          orphan('Patient.contained[0]', 'o1'),
          orphan('Patient.contained[1]', 'o2'),
        ],
      );
      expect(
        await dom3(orgs([partOf('o2', '#'), partOf('o1', '#o2')])),
        [orphan('Patient.contained[1]', 'o1')],
      );
    });
  });

  test("a number for an id is the id's text", () async {
    final numeric = {'resourceType': 'Practitioner', 'id': 5};
    expect(
      await dom3({
        'resourceType': 'Patient',
        'contained': [numeric],
        'generalPractitioner': [
          {'reference': '#5'},
        ],
      }),
      isEmpty,
    );
    expect(
      await dom3({
        'resourceType': 'Patient',
        'contained': [numeric],
      }),
      [orphan('Patient.contained[0]', '5')],
    );
  });

  test(
    'one with no type or an unknown one: read with no id, still checked',
    () async {
      for (final unread in [
        {'id': 'x'},
        {'resourceType': 'Foo', 'id': 'x'},
      ]) {
        expect(
          await dom3({
            'resourceType': 'Patient',
            'contained': [unread, practitioner()],
          }),
          [
            orphan('Patient.contained[0]', 'null'),
            orphan('Patient.contained[1]', 'p1'),
          ],
          reason: '$unread',
        );
      }
    },
  );

  test(
    'numbered among the entries read: an entry not an object is not',
    () async {
      expect(
        await dom3({
          'resourceType': 'Patient',
          'contained': ['str', practitioner()],
        }),
        [orphan('Patient.contained[0]', 'p1')],
      );
    },
  );

  test("canonical resources are the definitions' version's", () async {
    // EffectEvidenceSynthesis is a canonical resource in 4.0.1 (not in
    // 4.3.0, the model's version): its url is its own, not a reference.
    final r4 = CanonicalResourceCache();
    for (final dir in ['test/fixtures/r4b', 'test/fixtures/r4-4.0.1']) {
      for (final f in Directory(dir).listSync().whereType<File>()) {
        // The 4.0.1 Resource, not the 4.3.0 one: the definitions' version.
        if (dir.endsWith('r4b') &&
            f.path.endsWith('StructureDefinition-Resource.json')) {
          continue;
        }
        r4.see(
          JsonNode.resource(
            fhirJsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
          ),
        );
      }
    }
    final r = await const FhirValidationEngine(r4Validation).validateFhirString(
      structureToValidate: jsonEncode({
        'resourceType': 'EffectEvidenceSynthesis',
        'url': '#p1',
        'status': 'draft',
        'population': {'reference': 'Group/1'},
        'exposure': {'reference': 'EvidenceVariable/1'},
        'exposureAlternative': {'reference': 'EvidenceVariable/2'},
        'outcome': {'reference': 'EvidenceVariable/3'},
        'contained': [practitioner()],
      }),
      resourceCache: r4,
    );
    expect(
      [
        for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
          if (d.diagnostics.contains('dom-3')) '${d.path}: ${d.diagnostics}',
      ],
      [orphan('EffectEvidenceSynthesis.contained[0]', 'p1')],
    );
  });

  // HL7's suite: contained-resource.json, validateContains CHECK_VALID
  // (contained-resource-bad-id) and IGNORE (contained-resource-bad-id-
  // ignore, no issues at all); CHECK_TYPE does not validate it either
  // (validateContains: checkValid() alone calls validateResource).
  final containedResource = {
    'resourceType': 'Condition',
    'subject': {
      'reference': 'http://some.random.reference.that.doesnt.matter.com/yeah',
    },
    'contained': [
      {
        'resourceType': 'Practitioner',
        'id':
            '12345678901234567890123456789012345678901234567890123456789012345',
        'name': [
          {
            'family': 'Person',
            'given': ['Patricia'],
          },
        ],
      },
    ],
  };

  test('checked: the orphan reported', () async {
    expect(await dom3(containedResource), [
      orphan(
        'Condition.contained[0]',
        '12345678901234567890123456789012345678901234567890123456789012345',
      ),
    ]);
  });

  test(
    'ignored or only type-checked: not validated, dom-3 not checked',
    () async {
      for (final policy in [
        ContainedPolicy.ignore,
        ContainedPolicy.checkType,
      ]) {
        final r = await FhirValidationEngine(
          r4Validation,
          validateContains: policy,
        ).validateFhirString(
          structureToValidate: jsonEncode(containedResource),
          resourceCache: cache,
        );
        expect(r.toJson()['error'], isEmpty, reason: '$policy');
      }
    },
  );

  test('ignored: what the parser finds in it is still reported', () async {
    final r = await const FhirValidationEngine(
      r4Validation,
      validateContains: ContainedPolicy.ignore,
    ).validateFhirString(
      structureToValidate: jsonEncode({
        'resourceType': 'Patient',
        'contained': [
          {'resourceType': 'Practitioner', 'id': 'p1', 'nonsense': true},
        ],
      }),
      resourceCache: cache,
    );
    expect(
      (r.toJson()['error'] as List<ValidationDiagnostics>).map((d) => d.path),
      contains('Patient.contained[0].nonsense'),
    );
  });
}
