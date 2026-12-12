import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:test/test.dart';

/// Whole resources validated against the published definitions, as a server
/// validates them. The StructureDefinitions in test/fixtures/r4b are copied
/// unchanged from the package hl7.fhir.r4b.core#4.3.0 (CC0-1.0).
///
/// The other suites build each ElementDefinition by hand, so they never met
/// three things these files hold (read from them 2026-12-06):
/// - an element that occurs once and is its own section:
///   StructureDefinition-AuditEvent.json, snapshot, `AuditEvent.source`,
///   min 1, max "1", type BackboneElement;
/// - a type's root element, which has constraints and no type:
///   StructureDefinition-Reference.json, snapshot element `Reference`, no
///   `type`, constraints ele-1 and ref-1;
/// - a differential shorter than the snapshot:
///   StructureDefinition-Observation.json, root element constraints
///   dom-2 to dom-6, obs-6, obs-7 in the snapshot, obs-7 and obs-6 alone in
///   the differential.
/// Found 2026-12-06 validating AuditEvents in fhirant, with
/// fhir_validation 0.13.2 and the server's own definitions.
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

  Future<ValidationResults> validate(Map<String, dynamic> resource) =>
      engine.validateFhirMap(
        structureToValidate: resource,
        resourceCache: cache,
      );

  List<String> errors(ValidationResults r) => [
    for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
      '${d.path}: ${d.diagnostics}',
  ];

  /// A login, shaped as scarab records one.
  Map<String, dynamic> login() => {
    'resourceType': 'AuditEvent',
    'type': {
      'system': 'http://dicom.nema.org/resources/ontology/DCM',
      'code': '110114',
    },
    'action': 'E',
    'recorded': '2026-12-06T08:00:00Z',
    'outcome': '0',
    'agent': [
      {
        'who': {
          'reference': 'Practitioner/p1',
          'identifier': {
            'system': 'urn:ietf:rfc:3986',
            'value': 'urn:uuid:3f2a9c1e-5b7d-4e8f-9a0b-1c2d3e4f5a6b',
          },
        },
        'requestor': true,
      },
    ],
    'source': {
      'site': 'clinic',
      'observer': {
        'type': 'Device',
        'identifier': {
          'system': 'urn:ietf:rfc:3986',
          'value': 'urn:uuid:7d1c2b3a-4e5f-4a6b-8c7d-9e0f1a2b3c4d',
        },
        'display': 'Scarab on this device',
      },
    },
  };

  group('a section that occurs once', () {
    test('is validated, not thrown on', () async {
      final r = await validate(login());
      expect(errors(r), isEmpty);
    });

    test('its children are checked against the resource definition', () async {
      final event = login();
      (event['source'] as Map<String, dynamic>)['nonsense'] = 'x';
      final r = await validate(event);
      expect(errors(r), contains(contains('AuditEvent.source.nonsense')));
    });
  });

  group("a type's own constraints", () {
    test('a reference that holds is no error', () async {
      final r = await validate({
        'resourceType': 'Observation',
        'status': 'final',
        'code': {'text': 'weight'},
        'subject': {'reference': 'Patient/p1'},
      });
      expect(errors(r), isEmpty);
    });

    test('a reference that breaks ref-1 is an error naming it', () async {
      // ref-1, StructureDefinition-Reference.json: "SHALL have a contained
      // resource if a local reference is provided".
      final r = await validate({
        'resourceType': 'Observation',
        'status': 'final',
        'code': {'text': 'weight'},
        'subject': {'reference': '#nowhere'},
      });
      expect(errors(r), contains(contains('ref-1')));
    });

    test("the resource's inherited constraints are checked too", () async {
      // dom-6, in Observation's snapshot and not its differential, a
      // best-practice constraint (so a warning): "A resource should have
      // narrative for robust management".
      final r = await validate({
        'resourceType': 'Observation',
        'status': 'final',
        'code': {'text': 'weight'},
      });
      final warnings = [
        for (final d in r.toJson()['warning'] as List<ValidationDiagnostics>)
          d.diagnostics,
      ];
      expect(warnings, contains(contains('dom-6')));
    });
  });

  group('a choice of type, [x]', () {
    // AuditEvent.entity.detail.value[x], StructureDefinition-AuditEvent.json
    // (read 2026-12-06): min 1, types string and base64Binary. Scarab
    // records what changed in a sign-in this way.
    test('in a repeating section: the one type it names', () async {
      final event =
          login()
            ..['entity'] = [
              {
                'detail': [
                  {'type': 'changed', 'valueString': 'pin'},
                  {'type': 'raw', 'valueBase64Binary': 'cGlu'},
                ],
              },
            ];
      final r = await validate(event);
      expect(errors(r), isEmpty);
    });

    test('missing from a repeating section: an error', () async {
      final event =
          login()
            ..['entity'] = [
              {
                'detail': [
                  {'type': 'changed'},
                ],
              },
            ];
      final r = await validate(event);
      expect(errors(r), contains(contains('value[x]')));
    });
  });

  group('an element defined by reference to another', () {
    // Questionnaire.item.item: no type, contentReference
    // "#Questionnaire.item" (StructureDefinition-Questionnaire.json, read
    // 2026-12-06). que-2, on the root: "The link ids for groups and
    // questions must be unique within the questionnaire".
    Map<String, dynamic> questionnaire(String innerLinkId) => {
      'resourceType': 'Questionnaire',
      'status': 'draft',
      'item': [
        {
          'linkId': '1',
          'type': 'group',
          'item': [
            {'linkId': innerLinkId, 'type': 'string'},
          ],
        },
      ],
    };

    test('takes the type of the element it refers to', () async {
      final r = await validate(questionnaire('1.1'));
      expect(errors(r), isNot(contains(contains('type or path is missing'))));
      expect(errors(r), isNot(contains(contains('que-2'))));
    });

    test('is checked by its own rules: a nested item needs a type', () async {
      final q = questionnaire('1.1');
      final outer = (q['item'] as List).first as Map<String, dynamic>;
      ((outer['item'] as List).first as Map<String, dynamic>).remove('type');
      final r = await validate(q);
      // validator_cli 7.0.10 (-version 4.3.0): at the nested item, by the
      // element's id (Validation_VAL_Profile_Minimum).
      expect(
        errors(r),
        contains(
          startsWith(
            'Questionnaire.item[0].item[0]: Questionnaire.item.type: '
            'minimum required = 1',
          ),
        ),
      );
    });

    test('a linkId used twice, once nested, fails que-2', () async {
      final r = await validate(questionnaire('1'));
      expect(errors(r), contains(contains('que-2')));
    });
  });

  group('a section with a property named resourceType', () {
    // Not a resource: an AuditEvent.entity.detail is a BackboneElement,
    // whatever its properties are called. (ExampleScenario.instance has a
    // resourceType element of its own.)
    test('is checked as the section it is', () async {
      final event =
          login()
            ..['entity'] = [
              {
                'detail': [
                  {
                    'type': 'changed',
                    'valueString': 'pin',
                    'resourceType': 'Patient',
                  },
                ],
              },
            ];
      final r = await validate(event);
      // Taken for a resource, its resourceType was skipped unreported.
      expect(
        errors(r),
        contains(contains('AuditEvent.entity[0].detail[0].resourceType')),
      );
    });
  });

  group('a contained resource (dom-3)', () {
    // dom-3, Observation snapshot root, severity error: "If the resource
    // is contained in another resource, it SHALL be referred to from
    // elsewhere in the resource or SHALL refer to the containing resource".
    Map<String, dynamic> withContained({required bool referenced}) => {
      'resourceType': 'Observation',
      'status': 'final',
      'code': {'text': 'weight'},
      'contained': [
        {'resourceType': 'Patient', 'id': 'p1'},
      ],
      if (referenced) 'subject': {'reference': '#p1'},
    };

    test('referred to: no error', () async {
      final r = await validate(withContained(referenced: true));
      expect(errors(r), isEmpty);
    });

    test('referred to by nothing: an error naming dom-3', () async {
      final r = await validate(withContained(referenced: false));
      expect(errors(r), contains(contains('dom-3')));
    });
  });

  group('a required element that is missing', () {
    test('is an error, and hasErrors says so', () async {
      final event = login()..remove('recorded');
      final r = await validate(event);
      expect(r.hasErrors, isTrue);
      expect(errors(r), contains(contains('AuditEvent.recorded')));
    });

    test('an empty AuditEvent misses each of its four', () async {
      // Snapshot min 1: type, recorded, agent, source.
      final r = await validate({'resourceType': 'AuditEvent'});
      expect(r.hasErrors, isTrue);
      for (final path in ['type', 'recorded', 'agent', 'source']) {
        expect(errors(r), contains(contains('AuditEvent.$path')));
      }
    });

    test('in the second of two agents, though the first has it', () async {
      // AuditEvent.agent.requestor, min 1: each agent must say.
      final event = login();
      (event['agent'] as List).add({
        'who': {'reference': 'Device/d1'},
      });
      final r = await validate(event);
      // Reported at the agent that lacks it, by the element's id, as HL7's
      // Validation_VAL_Profile_Minimum is.
      expect(
        errors(r),
        contains(
          startsWith(
            'AuditEvent.agent[1]: AuditEvent.agent.requestor: minimum '
            'required = 1',
          ),
        ),
      );
      expect(
        errors(r),
        isNot(contains(contains('AuditEvent.agent[0].requestor'))),
      );
    });

    test('a primitive given only its extension is present', () async {
      // R4B json.html 2.6.2.3: the _name property carries the value's id
      // and extensions.
      final event =
          login()
            ..remove('recorded')
            ..['_recorded'] = {
              'extension': [
                {
                  'url':
                      'http://hl7.org/fhir/StructureDefinition/data-absent-reason',
                  'valueCode': 'unknown',
                },
              ],
            };
      final r = await validate(event);
      expect(errors(r), isNot(contains(contains('minimum required'))));
    });
  });
}
