import 'dart:convert';
import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:test/test.dart';

/// `%context`, `%resource` and `%rootResource` in a constraint on an
/// element that holds a resource. The profiles and instances are HL7's
/// contained-invariant and bundle-invariant cases (fhir-test-cases
/// 876e36e, validator/, Apache-2.0), which HL7's validator passes: the
/// constraint on the holding element is checked from the resource around
/// it, while one on an element inside the held resource has that resource
/// as %resource.
void main() {
  const suite = 'http://hl7.org//fhir/test/StructureDefinition';
  const minimum =
      'Patient.contained[0]: Patient.contained.name: minimum required = 1, '
      'but only found 0 (from $suite/contained-cardinality|1.0.0)';
  final cache = CanonicalResourceCache();
  for (final f in Directory('test/fixtures/r4b').listSync().whereType<File>()) {
    cache.see(
      JsonNode.resource(
        fhirJsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
      ),
    );
  }

  Map<String, dynamic> constraint(String key, String expression) => {
    'key': key,
    'severity': 'error',
    'human': 'Check context variables are set correctly',
    'expression': expression,
  };

  Map<String, dynamic> profile(
    String id,
    String type,
    List<Map<String, dynamic>> elements,
  ) => {
    'resourceType': 'StructureDefinition',
    'id': id,
    'url': '$suite/$id',
    'version': '1.0.0',
    'name': id,
    'status': 'draft',
    'fhirVersion': '4.0.1',
    'kind': 'resource',
    'abstract': false,
    'type': type,
    'baseDefinition': 'http://hl7.org/fhir/StructureDefinition/$type',
    'derivation': 'constraint',
    'differential': {'element': elements},
  };

  // contained-invariant-profile.json, with cont-2's %resource as given.
  Map<String, dynamic> containedProfile(String id, String cont2Resource) =>
      profile(id, 'Patient', [
        {
          'id': 'Patient.contained',
          'path': 'Patient.contained',
          'type': [
            {'code': 'Practitioner'},
          ],
          'constraint': [
            constraint(
              'cont-1',
              "%context.type().name = 'Practitioner' and "
                  "%resource.type().name = 'Patient' and "
                  "%rootResource.type().name = 'Patient'",
            ),
          ],
        },
        {
          'id': 'Patient.contained.name',
          'path': 'Patient.contained.name',
          'constraint': [
            constraint(
              'cont-2',
              "%context.type().name = 'HumanName' and "
                  "%resource.type().name = '$cont2Resource' and "
                  "%rootResource.type().name = 'Patient'",
            ),
          ],
        },
        {
          'id': 'Patient.generalPractitioner',
          'path': 'Patient.generalPractitioner',
          'constraint': [
            constraint(
              'cont-3',
              "%context.type().name = 'Reference' and "
                  "%resource.type().name = 'Patient' and "
                  "%rootResource.type().name = 'Patient'",
            ),
          ],
        },
      ]);

  // Cardinality on children of Patient.contained, measured with
  // validator_cli 7.0.10 (-version 4.0.1): both reported at the contained
  // resource, Practitioner's other elements silent.
  final cardinality = profile('contained-cardinality', 'Patient', [
    {
      'id': 'Patient.contained',
      'path': 'Patient.contained',
      'type': [
        {'code': 'Practitioner'},
      ],
    },
    {
      'id': 'Patient.contained.name',
      'path': 'Patient.contained.name',
      'min': 1,
    },
    {
      'id': 'Patient.contained.gender',
      'path': 'Patient.contained.gender',
      'max': '0',
    },
  ]);

  // The same, with Patient.contained's type naming a profile that cannot
  // be found: HL7 reports only that.
  final unknownTypeProfile = profile('contained-unknown', 'Patient', [
    {
      'id': 'Patient.contained',
      'path': 'Patient.contained',
      'type': [
        {
          'code': 'Practitioner',
          'profile': ['http://example.org/StructureDefinition/nope'],
        },
      ],
    },
    {
      'id': 'Patient.contained.name',
      'path': 'Patient.contained.name',
      'min': 1,
    },
  ]);

  // Value rules the profile sets on those children, and a type naming two
  // profiles of which only the last is found, each measured with
  // validator_cli 7.0.10 (-version 4.0.1).
  final valueRules = profile('contained-values', 'Patient', [
    {
      'id': 'Patient.contained',
      'path': 'Patient.contained',
      'type': [
        {'code': 'Practitioner'},
      ],
    },
    {
      'id': 'Patient.contained.implicitRules',
      'path': 'Patient.contained.implicitRules',
      'maxLength': 3,
    },
    {
      'id': 'Patient.contained.active',
      'path': 'Patient.contained.active',
      'fixedBoolean': true,
    },
  ]);
  final lastFound = profile('contained-last-found', 'Patient', [
    {
      'id': 'Patient.contained',
      'path': 'Patient.contained',
      'type': [
        {
          'code': 'Practitioner',
          'profile': [
            'http://example.org/StructureDefinition/missing',
            'http://hl7.org/fhir/StructureDefinition/Practitioner',
          ],
        },
      ],
    },
    {
      'id': 'Patient.contained.name',
      'path': 'Patient.contained.name',
      'min': 1,
    },
  ]);

  for (final p in [
    valueRules,
    lastFound,
    cardinality,
    unknownTypeProfile,
    containedProfile('contained-invariant-profile', 'Practitioner'),
    containedProfile('contained-wrong-resource', 'Patient'),
    // bundle-invariant-profile.json.
    profile('bundle-invariant-profile', 'Bundle', [
      {
        'id': 'Bundle.entry.resource',
        'path': 'Bundle.entry.resource',
        'constraint': [
          constraint(
            'variables-test',
            "%context.type().name = 'Patient' and "
                "%resource.type().name = 'Bundle' and "
                "%rootResource.type().name = 'Bundle'",
          ),
        ],
      },
    ]),
  ]) {
    cache.see(JsonNode.resource(p));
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

  // contained-invariant-instance.json, the contained resource's type as
  // given.
  Map<String, dynamic> patient(String profileId, String containedType) => {
    'resourceType': 'Patient',
    'meta': {
      'profile': ['$suite/$profileId'],
    },
    'contained': [
      {
        'resourceType': containedType,
        'id': 'p1',
        'name': [
          {'text': 'Dr Malaprop'},
        ],
      },
    ],
    'generalPractitioner': [
      {'reference': '#p1'},
    ],
  };

  test(
    'a constraint on Patient.contained has the Patient as %resource',
    () async {
      expect(
        await errors(patient('contained-invariant-profile', 'Practitioner')),
        isEmpty,
      );
    },
  );

  test('inside the contained resource, it is %resource', () async {
    // cont-2 is evaluated: wanting the Patient there fails it.
    expect(await errors(patient('contained-wrong-resource', 'Practitioner')), [
      contains('(cont-2)'),
    ]);
  });

  // A guard, not a test of the change: the outer %resource must not
  // silence a real failure. HL7 (measured) reports cont-1 once, at
  // Patient.contained[0].
  test('cont-1 still fails for a contained resource of another type', () async {
    final found = await errors(
      patient('contained-invariant-profile', 'Organization'),
    );
    expect(found.where((e) => e.contains('(cont-1)')), [
      startsWith('Patient.contained[0]: '),
    ]);
  });

  test('a constraint on Bundle.entry.resource has the Bundle as %resource '
      'and %rootResource', () async {
    // bundle-invariant-instance.json.
    expect(
      await errors({
        'resourceType': 'Bundle',
        'meta': {
          'profile': [
            '$suite/bundle-invariant-profile',
          ],
        },
        'type': 'collection',
        'entry': [
          for (final (uuid, gender) in [
            ('edff0671-3ce0-45dd-ab54-fbc1ef233440', 'male'),
            ('acc3fc18-451e-4228-b502-3dfb002d2d22', 'female'),
          ])
            {
              'fullUrl': 'urn:uuid:$uuid',
              'resource': {'resourceType': 'Patient', 'gender': gender},
            },
        ],
      }),
      isEmpty,
    );
  });

  test('cardinality of children the profile spells out', () async {
    expect(
      await errors({
        'resourceType': 'Patient',
        'meta': {
          'profile': [
            '$suite/contained-cardinality',
          ],
        },
        'contained': [
          {
            'resourceType': 'Practitioner',
            'id': 'p1',
            'gender': 'male',
            'active': true,
            'birthDate': '1970-01-01',
          },
        ],
        'generalPractitioner': [
          {'reference': '#p1'},
        ],
      }),
      // The maximum's wording is not yet HL7's ("max allowed = 0, but
      // found 1", at Patient.contained[0]).
      [
        startsWith('Patient.contained[0].gender: Too many elements'),
        minimum,
      ],
    );
  });

  test('not when the profile on the type cannot be found', () async {
    final found = await errors({
      'resourceType': 'Patient',
      'meta': {
        'profile': [
          '$suite/contained-unknown',
        ],
      },
      'contained': [
        {'resourceType': 'Practitioner', 'id': 'p1', 'gender': 'male'},
      ],
      'generalPractitioner': [
        {'reference': '#p1'},
      ],
    });
    // HL7 also reports the profile as not found, twice ("Specified
    // profile ... not found for contained resource", "Unknown profile");
    // this validator does not yet.
    expect(found, isNot(contains(contains('minimum required'))));
  });
  Map<String, dynamic> holding(String profileId, Map<String, dynamic> held) => {
    'resourceType': 'Patient',
    'meta': {
      'profile': ['$suite/$profileId'],
    },
    'contained': [
      {'resourceType': 'Practitioner', 'id': 'p1', ...held},
    ],
    'generalPractitioner': [
      {'reference': '#p1'},
    ],
  };

  const tooLong =
      'Patient.contained[0].implicitRules: value is longer than permitted '
      'maximum length of 3';
  const fixed =
      "Patient.contained[0].active: Value is 'false' but is fixed to 'true' "
      'in the profile $suite/contained-values|1.0.0#Patient.contained.active';
  test(
    'fixed values and maxLength of children the profile spells out',
    () async {
      expect(
        await errors(
          holding('contained-values', {
            'implicitRules': 'http://x',
            'active': false,
          }),
        ),
        [
          tooLong,
          fixed,
        ],
      );
    },
  );

  test('a type naming two profiles: checked when the last is found', () async {
    expect(
      await errors(holding('contained-last-found', {'gender': 'male'})),
      contains(
        'Patient.contained[0]: Patient.contained.name: minimum required = 1, '
        'but only found 0 (from $suite/contained-last-found|1.0.0)',
      ),
    );
  });
}
