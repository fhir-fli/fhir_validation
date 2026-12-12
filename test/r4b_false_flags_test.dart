import 'dart:convert';
import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4/fhir_r4.dart' as r4;
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:test/test.dart';

/// False errors found by validating all 3,022 examples of
/// hl7.fhir.r4b.core#4.3.0 (examples HL7 publishes as valid) with
/// fhir_validation 0.13.3 on 2026-12-06: 511 came back clean, and the rest
/// carried 283,474 errors. Each group below is one cause, shown with the
/// shape of the example it was found in, and each also checks that a real
/// error of the same kind is still reported. Definitions are the files in
/// test/fixtures/r4b, copied unchanged from the package (CC0-1.0).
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

  List<String> issues(ValidationResults r, String level) => [
    for (final d in r.toJson()[level] as List<ValidationDiagnostics>)
      '${d.path}: ${d.diagnostics}',
  ];
  List<String> errors(ValidationResults r) => issues(r, 'error');

  const dar = 'http://hl7.org/fhir/StructureDefinition/data-absent-reason';

  group('a section inside a data type (Timing.repeat)', () {
    // Timing.repeat is defined in StructureDefinition-Timing.json with type
    // Element: its children are Timing's own. It was looked up in the
    // resource's definitions (~209,000 errors in 1,027 examples:
    // ElementDefinition.type, Dosage.doseAndRate, Timing.repeat,
    // DataRequirement.codeFilter).
    Map<String, dynamic> observation(Map<String, dynamic> repeat) => {
      'resourceType': 'Observation',
      'status': 'final',
      'code': {'text': 'x'},
      'effectiveTiming': {'repeat': repeat},
    };

    test('its children are found', () async {
      final r = await validate(
        observation({'frequency': 1, 'period': 1, 'periodUnit': 'd'}),
      );
      expect(errors(r), isNot(contains(contains('Element not found'))));
    });
    test('a child it does not have is still an error', () async {
      final r = await validate(observation({'nonsense': 1}));
      expect(
        errors(r),
        contains(
          contains(
            'Observation.effectiveTiming.repeat.nonsense: Element not found',
          ),
        ),
      );
    });
  });

  group('a resource inside a Bundle', () {
    // Bundle.entry.resource is of type Resource: the entry is checked
    // against the definition its resourceType names, not Bundle's (69,152
    // errors in 51 examples).
    Map<String, dynamic> bundle(Map<String, dynamic> patient) => {
      'resourceType': 'Bundle',
      'type': 'collection',
      'entry': [
        {'fullUrl': 'urn:uuid:1', 'resource': patient},
      ],
    };

    test('is checked against its own definition', () async {
      final r = await validate(
        bundle({
          'resourceType': 'Patient',
          'active': true,
          'gender': 'female',
        }),
      );
      expect(errors(r), isNot(contains(contains('Element not found'))));
    });
    test('an element its definition lacks is still an error', () async {
      final r = await validate(
        bundle({'resourceType': 'Patient', 'status': 'final'}),
      );
      expect(
        errors(r),
        contains(
          contains('Bundle.entry[0].resource.status: Element not found'),
        ),
      );
    });
  });

  group('a contained resource', () {
    // 2,159 errors in 262 examples.
    Map<String, dynamic> observation(Map<String, dynamic> contained) => {
      'resourceType': 'Observation',
      'contained': [contained],
      'status': 'final',
      'code': {'text': 'x'},
      'subject': {'reference': '#p1'},
    };

    test('is checked against its own definition', () async {
      final r = await validate(
        observation({
          'resourceType': 'Patient',
          'id': 'p1',
          'active': true,
          'birthDate': '1974-12-25',
        }),
      );
      expect(errors(r), isNot(contains(contains('Element not found'))));
    });
    test('an element its definition lacks is still an error', () async {
      final r = await validate(
        observation({'resourceType': 'Patient', 'id': 'p1', 'code': 'x'}),
      );
      expect(
        errors(r),
        contains(contains('Observation.contained[0].code: Element not found')),
      );
    });
  });

  group('an element defined by reference to another (item.item)', () {
    // Questionnaire.item.item has contentReference #Questionnaire.item.
    Map<String, dynamic> questionnaire(Map<String, dynamic> inner) => {
      'resourceType': 'Questionnaire',
      'status': 'draft',
      'item': [
        {
          'linkId': '1',
          'type': 'group',
          'item': [inner],
        },
      ],
    };

    test('its children are found', () async {
      final r = await validate(
        questionnaire({'linkId': '1.1', 'type': 'string', 'text': 'Name'}),
      );
      expect(errors(r), isNot(contains(contains('Element not found'))));
    });
    test('a child it does not have is still an error', () async {
      final r = await validate(
        questionnaire({'linkId': '1.1', 'type': 'string', 'bogus': 1}),
      );
      expect(
        errors(r),
        contains(contains('item[0].item[0].bogus: Element not found')),
      );
    });
  });

  group("a primitive's _ partner", () {
    // R4B json.html 2.6.2.3 (read 2026-12-06): "a JSON property with _
    // prepended to the name of the element, which, if present, contains
    // the value's id and/or extensions". `_birthDate` was "not found".
    test('is the same element as the value', () async {
      final r = await validate({
        'resourceType': 'Patient',
        '_birthDate': {
          'extension': [
            {'url': dar, 'valueCode': 'unknown'},
          ],
        },
      });
      expect(errors(r), isEmpty);
    });
    test('beside an element that has no such name is an error', () async {
      final r = await validate({
        'resourceType': 'Patient',
        '_nonsense': {'id': 'x'},
      });
      expect(errors(r), contains(contains('Patient._nonsense: Element not')));
    });
  });

  group('a null in a repeating primitive', () {
    // json.html, same section: "when one of the repeating elements has no
    // value, it is represented in the first array using a null". Found in
    // ActivityDefinition examples, timingTiming.event: [null] with
    // _event carrying a cqf-expression.
    Map<String, dynamic> observation(List<Object?> event, [Object? partner]) =>
        {
          'resourceType': 'Observation',
          'status': 'final',
          'code': {'text': 'x'},
          'effectiveTiming': {
            'event': event,
            if (partner != null) '_event': partner,
          },
        };

    test('with its _ partner holding the extension, is valid', () async {
      final r = await validate(
        observation(
          [null],
          [
            {
              'extension': [
                {'url': dar, 'valueCode': 'unknown'},
              ],
            },
          ],
        ),
      );
      expect(errors(r), isEmpty);
    });
    test('with nothing beside it, is an error', () async {
      // HL7's JSON_PROPERTY_INVALID_ARRAY as HL7 prints it (fhir-test-cases
      // patient-hs-1 expects "The JSON array for '1' is invalid at index
      // {1} - ..." for a null at index 1).
      final r = await validate(observation([null]));
      expect(
        errors(r),
        contains(
          contains(
            "effectiveTiming.event: The JSON array for '0' is invalid at "
            'index {1} - must have at least one valid value',
          ),
        ),
      );
    });
  });

  group('a partial date', () {
    // StructureDefinition-date.json, date.value regex: a year, or a year
    // and month, is a date. "2004" and "2012-01" were rejected because
    // the check used Dart's DateTime.parse.
    for (final date in ['1974', '1974-12', '1974-12-25']) {
      test('$date is a date', () async {
        final r = await validate({
          'resourceType': 'Patient',
          'birthDate': date,
        });
        expect(errors(r), isEmpty);
      });
    }
    test('1974-13 is not', () async {
      final r = await validate({
        'resourceType': 'Patient',
        'birthDate': '1974-13',
      });
      expect(errors(r), contains(contains('not a valid date format')));
    });
  });

  group('a code from a code system the cache does not hold', () {
    // ValueSet-mimetypes.json includes all of urn:ietf:bcp:13, which no
    // package carries; every code was "not valid" (280 errors across
    // currencies and mime types). HL7 (InstanceValidator
    // checkPrimitiveBindingValue): CODESYSTEM_UNSUPPORTED is a warning,
    // "A definition for CodeSystem '{0}' could not be found, so the code
    // cannot be validated".
    test('is a warning that it was not checked, not an error', () async {
      final r = await validate({
        'resourceType': 'Patient',
        'photo': [
          {'contentType': 'image/jpeg', 'url': 'http://example.org/p.jpg'},
        ],
      });
      expect(errors(r), isEmpty);
      expect(
        issues(r, 'warning'),
        contains(contains("CodeSystem 'urn:ietf:bcp:13' could not be found")),
      );
    });
    test('a code outside a value set the cache can list is an error', () async {
      final r = await validate({
        'resourceType': 'Patient',
        '_birthDate': {
          'extension': [
            {'url': dar, 'valueCode': 'not-a-reason'},
          ],
        },
      });
      expect(errors(r), contains(contains('"not-a-reason" is not valid')));
    });
  });

  group('an extension', () {
    // validateExtensions looked only at the top level and reported every
    // `extension` array as "Extension must be an ObjectNode" (1,952
    // errors, 1,950 examples).
    test('in an array, known, with the type it allows, is valid', () async {
      final r = await validate({
        'resourceType': 'Patient',
        'extension': [
          {'url': dar, 'valueCode': 'unknown'},
        ],
      });
      expect(errors(r), isEmpty);
    });
    test('with a type its definition does not allow is an error', () async {
      final r = await validate({
        'resourceType': 'Patient',
        'extension': [
          {'url': dar, 'valueString': 'unknown'},
        ],
      });
      expect(
        errors(r),
        contains(contains('allows for the types [code] but found type string')),
      );
    });
  });

  group('%resource inside a Bundle entry', () {
    // R4B fhirpath.html 2.9.1.4: "%resource // the resource that contains
    // the original node". HL7's validator makes an entry's resource both
    // %resource and %rootResource (ValidationContext.forEntry). Read as the
    // Bundle, every StructureDefinition in dataelements.json and
    // extension-definitions.json failed sdf-8 or sdf-8a (1,070 errors).
    Map<String, dynamic> bundle(String firstPath) => {
      'resourceType': 'Bundle',
      'type': 'collection',
      'entry': [
        {
          'resource': {
            'resourceType': 'StructureDefinition',
            'url': 'http://example.org/StructureDefinition/p',
            'name': 'P',
            'status': 'draft',
            'kind': 'resource',
            'abstract': false,
            'type': 'Patient',
            'baseDefinition': 'http://hl7.org/fhir/StructureDefinition/Patient',
            'derivation': 'constraint',
            'snapshot': {
              'element': [
                {'id': firstPath, 'path': firstPath},
                {'id': '$firstPath.active', 'path': '$firstPath.active'},
              ],
            },
          },
        },
      ],
    };

    test('is the entry: sdf-8 holds for a Patient profile', () async {
      final r = await validate(bundle('Patient'));
      expect(errors(r), isNot(contains(contains('(sdf-8)'))));
    });
    test('a snapshot that starts with another type fails sdf-8', () async {
      final r = await validate(bundle('Observation'));
      expect(errors(r), contains(contains('(sdf-8)')));
    });
    test('dom-3 looks for the reference inside the entry only', () async {
      // A contained resource referred to only from another entry is not
      // referred to from the resource that contains it.
      final r = await validate({
        'resourceType': 'Bundle',
        'type': 'collection',
        'entry': [
          {
            'resource': {
              'resourceType': 'Patient',
              'contained': [
                {'resourceType': 'Patient', 'id': 'x', 'active': true},
              ],
              'active': true,
            },
          },
          {
            'resource': {
              'resourceType': 'Observation',
              'status': 'final',
              'code': {'text': 'x'},
              'subject': {'reference': '#x'},
            },
          },
        ],
      });
      expect(errors(r), contains(contains('(dom-3)')));
    });
  });

  group('base64Binary', () {
    // HL7 checks it by counting, not by the type's regex, which recursed
    // per four characters in Dart: Stack Overflow on the 4.6 MB
    // Library.content.data of library-fhir-model-definition.
    Map<String, dynamic> patient(String data) => {
      'resourceType': 'Patient',
      'photo': [
        {'contentType': 'image/png', 'data': data},
      ],
    };

    test('a 4.8 MB value is checked without overflowing', () async {
      final r = await validate(patient('QUJD' * 1200000));
      expect(errors(r), isEmpty);
    });
    test('characters not in fours are an error', () async {
      final r = await validate(patient('QUJ'));
      expect(errors(r), contains(contains("'QUJ' is not a valid Base64")));
    });
  });

  group('an extension the cache does not hold', () {
    // HL7's InstanceValidator.checkExtension with default settings: the
    // urls of its own build (BuildExtensions) pass without a word, as do
    // nema.org and HL7's tools extensions; anything else is an error.
    Future<List<String>> all(
      String url, {
      FhirValidationEngine using = engine,
    }) async {
      final r = await using.validateFhirMap(
        structureToValidate: {
          'resourceType': 'Patient',
          'extension': [
            {'url': url, 'valueString': 'x'},
          ],
        },
        resourceCache: cache,
      );
      // Only what is said of the extension: dom-6 warns of the narrative.
      return [
        for (final level in const ['error', 'warning', 'information'])
          ...issues(r, level).where((m) => m.contains('extension[0]')),
      ];
    }

    test('one of the urls HL7 builds with is accepted silently', () async {
      expect(
        await all('http://hl7.org/fhir/build/StructureDefinition/no-binding'),
        isEmpty,
      );
    });
    test('one of HL7 tools extensions is accepted silently', () async {
      expect(
        await all('http://hl7.org/fhir/tools/StructureDefinition/x'),
        isEmpty,
      );
    });
    test('an example.org url is an error', () async {
      expect(
        await all('http://example.org/fhir/StructureDefinition/x'),
        contains(contains('could not be found so is not allowed here')),
      );
    });
    // HL7's allowExamples (InstanceValidator.allowUnknownExtension): on, a
    // url containing example.org or acme.com is let through; any other
    // still is not.
    const examples = FhirValidationEngine(r4Validation, allowExamples: true);
    test('allowing examples, example.org and acme.com are accepted', () async {
      expect(
        await all(
          'http://example.org/fhir/StructureDefinition/x',
          using: examples,
        ),
        isEmpty,
      );
      expect(
        await all('http://acme.com/StructureDefinition/x', using: examples),
        isEmpty,
      );
    });
    test('allowing examples, another url is still an error', () async {
      expect(
        await all('http://other.test/StructureDefinition/x', using: examples),
        contains(contains('could not be found so is not allowed here')),
      );
    });
  });

  group(
    'a section evaluated over its JSON (TestScript.setup.action.assert)',
    () {
      // tst-5 counts `response` and `responseCode` apart. Over JSON with no
      // definition, `response` was taken for a choice and found
      // `responseCode`, so an assert checking only a response code had two
      // assertions (testscript-example and 3 more).
      Map<String, dynamic> testScript(Map<String, dynamic> assertion) => {
        'resourceType': 'TestScript',
        'url': 'http://example.org/TestScript/t',
        'name': 'T',
        'status': 'draft',
        'setup': {
          'action': [
            {
              'assert': {'warningOnly': false, ...assertion},
            },
          ],
        },
      };

      test('one assertion holds tst-5', () async {
        final r = await validate(testScript({'responseCode': '200'}));
        expect(errors(r), isNot(contains(contains('(tst-5)'))));
      });
      test('two assertions fail tst-5', () async {
        final r = await validate(
          testScript({'responseCode': '200', 'response': 'okay'}),
        );
        expect(errors(r), contains(contains('(tst-5)')));
      });
    },
  );

  group(
    'found in review, checked against HL7 (InstanceValidator, JsonParser)',
    () {
      Map<String, dynamic> observation(
        String code, {
        List<Object>? contained,
      }) => {
        'resourceType': 'Observation',
        if (contained != null) 'contained': contained,
        'status': 'final',
        'code': {
          'coding': [
            {'system': 'http://loinc.org', 'code': code},
          ],
        },
        'valueString': 'x',
        'component': [
          {
            'code': {
              'coding': [
                {'system': 'http://loinc.org', 'code': 'AAA'},
              ],
            },
            'valueString': 'y',
          },
        ],
      };

      // obs-7 compares component.code with %resource.code. HL7 validates a
      // contained resource with itself as %resource (forContained).
      test('a contained Observation is its own %resource (obs-7)', () async {
        final fine = await validate(
          observation(
            'AAA',
            contained: [
              {...observation('BBB'), 'id': 'c'},
            ],
          ),
        );
        expect(errors(fine), contains(contains('Observation: Invariant')));
        expect(
          errors(fine),
          isNot(contains(contains('contained[0]: Invariant violation'))),
        );
        final broken = await validate(
          observation(
            'BBB',
            contained: [
              {...observation('AAA'), 'id': 'c'},
            ],
          ),
        );
        expect(errors(broken), contains(contains('contained[0]: Invariant')));
      });

      test(
        'an extension whose value has only its _ part has a value',
        () async {
          final r = await validate({
            'resourceType': 'Patient',
            'extension': [
              {
                'url': dar,
                '_valueCode': {'id': 'v'},
              },
            ],
          });
          expect(errors(r), isNot(contains(contains('must contain a value'))));
        },
      );

      test('a choice name is case-sensitive', () async {
        final r = await validate({
          'resourceType': 'Observation',
          'status': 'final',
          'code': {'text': 'x'},
          'valueSTRING': 'x',
        });
        expect(errors(r), contains(contains('valueSTRING: Element not found')));
      });

      for (final (label, patient, message) in [
        (
          'one value given as an array',
          {
            'active': [true],
          },
          'must be a simple value, not an Array',
        ),
        (
          'a repeating element given as an object',
          {
            'name': {'family': 'x'},
          },
          'must be a JSON Array, not an Object',
        ),
        ('an empty array', {'name': <Object>[]}, 'Array cannot be empty'),
        (
          'an empty object',
          {
            'name': [<String, Object>{}],
          },
          'Object must have some content',
        ),
      ]) {
        test('$label is an error', () async {
          final r = await validate({'resourceType': 'Patient', ...patient});
          expect(errors(r), contains(contains(message)));
        });
      }

      // ele-1, `hasValue() or (children().count() > id.count())`: an element
      // with nothing but an id. hasValue() was true for any complex item
      // (fhir_path before 0.15.5).
      test('an element with only an id fails ele-1', () async {
        final r = await validate({
          'resourceType': 'Patient',
          'name': [
            {'id': 'x'},
          ],
        });
        expect(errors(r), contains(contains('(ele-1)')));
      });

      // Java's \s, where HL7 runs the string regex, includes form feed and
      // vertical tab; Dart's also includes Unicode spaces.
      test(
        'a form feed is not a string character; a no-break space is',
        () async {
          Future<ValidationResults> named(String text) => validate({
            'resourceType': 'Patient',
            'name': [
              {'text': text},
            ],
          });
          expect(
            errors(await named('a\x0Cb')),
            contains(contains('meet regex')),
          );
          expect(errors(await named('a\u00A0b')), isEmpty);
        },
      );
    },
  );

  // A primitive's value and its `_name` part are one element: HL7's
  // JsonParser joins them, and InstanceValidator (hapifhir/org.hl7.fhir.core
  // 89a4df6d) runs checkInvariants on every element it walks, so ele-1,
  // `hasValue() or (children().count() > id.count())`, sees the id and
  // extensions of a value given only by its `_name` part. In a list the
  // two arrays line up by position, with nulls as placeholders (R4B
  // json.html 2.6.2.3, read 2026-12-08 from the published page).
  group('a primitive given by its _name part', () {
    const absent = {
      'extension': [
        {'url': dar, 'valueCode': 'unknown'},
      ],
    };
    List<String> warnings(ValidationResults r) => issues(r, 'warning');

    test('with only an id it fails ele-1', () async {
      final r = await validate({
        'resourceType': 'Patient',
        '_birthDate': {'id': 'x'},
      });
      // validator_cli 7.0.10 (-version 4.3.0) reports it where the element
      // is, Patient.birthDate: HL7 joins `birthDate` and `_birthDate`.
      expect(errors(r), contains(startsWith('Patient.birthDate: ')));
      expect(errors(r), contains(contains('(ele-1)')));
    });

    test('with an extension it holds', () async {
      final r = await validate({
        'resourceType': 'Patient',
        '_birthDate': absent,
      });
      expect(errors(r), isEmpty);
    });

    test('in a list, with only an id, it fails ele-1', () async {
      final r = await validate({
        'resourceType': 'Patient',
        'name': [
          {
            'given': ['a', null],
            '_given': [
              null,
              {'id': 'x'},
            ],
          },
        ],
      });
      expect(errors(r), contains(contains('(ele-1)')));
      expect(warnings(r), isNot(contains(contains('context type'))));
    });

    test('in a list, with an extension, it holds', () async {
      final r = await validate({
        'resourceType': 'Patient',
        'name': [
          {
            'given': ['a', null],
            '_given': [null, absent],
          },
        ],
      });
      expect(errors(r), isEmpty);
      expect(warnings(r), isNot(contains(contains('context type'))));
    });
  });

  group('where an extension may be used (its context)', () {
    // HL7's InstanceValidator.checkExtensionContext
    // (hapifhir/org.hl7.fhir.core 89a4df6d): Extension_EXTP_Context_Wrong,
    // "The extension {0} is not allowed to be used at this point (this
    // element is {2}; allowed for this version = {1})". Found in
    // codesystem-dicom-dcim.json, where HL7's validator 7.0.2 gives the same
    // 14 errors for valueset-concept-comments on CodeSystem.concept.
    const maiden =
        'http://hl7.org/fhir/StructureDefinition/patient-mothersMaidenName';
    const ownPrefix =
        'http://hl7.org/fhir/StructureDefinition/humanname-own-prefix';
    Map<String, dynamic> ext(String url) => {'url': url, 'valueString': 'x'};
    List<String> contextErrors(ValidationResults r) => [
      for (final e in errors(r))
        if (e.contains('is not allowed to be used at this point') ||
            e.contains('not allowed on Resource.id'))
          e,
    ];

    test('on the resource its context names', () async {
      final r = await validate({
        'resourceType': 'Patient',
        'extension': [ext(maiden)],
      });
      expect(contextErrors(r), isEmpty);
    });
    test('on a data type its context names, a primitive', () async {
      final r = await validate({
        'resourceType': 'Patient',
        'name': [
          {
            'family': 'Dorothy',
            '_family': {
              'extension': [ext(ownPrefix)],
            },
          },
        ],
      });
      expect(contextErrors(r), isEmpty);
    });
    test('an extension allowed on any Element', () async {
      final r = await validate({
        'resourceType': 'Patient',
        'name': [
          {
            'extension': [
              {'url': dar, 'valueCode': 'unknown'},
            ],
          },
        ],
      });
      expect(contextErrors(r), isEmpty);
    });
    test('anywhere else is an error', () async {
      final r = await validate({
        'resourceType': 'Patient',
        'name': [
          {
            'family': 'Dorothy',
            'extension': [ext(maiden), ext(ownPrefix)],
          },
        ],
      });
      const first =
          'Patient.name[0].extension[0]: The extension $maiden v4.3.0 is not '
          'allowed to be used at this point (this element is [HumanName, '
          'Patient.name]; allowed for this version = e:Patient)';
      const second =
          'Patient.name[0].extension[1]: The extension $ownPrefix v4.3.0 is '
          'not allowed to be used at this point (this element is [HumanName, '
          'Patient.name]; allowed for this version = e:HumanName.family)';
      expect(contextErrors(r), [first, second]);
    });
    test('never on Resource.id', () async {
      final r = await validate({
        'resourceType': 'Patient',
        'id': 'a',
        '_id': {
          'extension': [
            {'url': dar, 'valueCode': 'unknown'},
          ],
        },
      });
      // validator_cli 7.0.10 (-version 4.3.0): at Patient.id, the
      // container (checkExtensionContext's containerStack), with `id` and
      // `_id` one element.
      const message =
          'Patient.id: Extensions are not allowed on '
          "Resource.id ('$dar')";
      expect(contextErrors(r), [message]);
    });
  });

  group('a fixed or pattern value of a complex type', () {
    // HL7's InstanceValidator.checkFixedValue (hapifhir/org.hl7.fhir.core
    // 89a4df6d), messages from its Messages.properties. Only primitive
    // fixed and pattern values were checked before 0.13.12. The profiles
    // are the R4B core ones in test/fixtures/r4b: cholesterol fixes
    // Observation.code and referenceRange.high (Quantity, value 4.5 only);
    // triglyceride gives Observation.code as a pattern.
    const cholesterol = 'http://hl7.org/fhir/StructureDefinition/cholesterol';
    const triglyceride = 'http://hl7.org/fhir/StructureDefinition/triglyceride';
    const loinc = 'http://loinc.org';
    const cholesterolName =
        'Cholesterol [Moles/\u200bvolume] in Serum or Plasma';
    const triglycerideName =
        'Triglyceride [Moles/\u200bvolume] in Serum or Plasma';
    Map<String, dynamic> observation(
      String profile,
      List<Map<String, dynamic>> codings, {
      Map<String, dynamic>? high,
    }) => {
      'resourceType': 'Observation',
      'meta': {
        'profile': [profile],
      },
      'status': 'final',
      'code': {'coding': codings},
      'subject': {'reference': 'Patient/a'},
      'valueQuantity': {
        'value': 6.3,
        'unit': 'mmol/L',
        'system': 'http://unitsofmeasure.org',
        'code': 'mmol/L',
      },
      'referenceRange': [
        {
          'high': high ?? {'value': 4.5},
        },
      ],
    };
    List<String> fixedErrors(ValidationResults r) => [
      for (final e in errors(r))
        if (e.contains('fixed') ||
            e.contains('pattern') ||
            e.contains('Expected ') ||
            e.contains('Missing element') ||
            e.contains('count mismatch'))
          e,
    ];

    test('the fixed CodeableConcept and Quantity, exactly', () async {
      final r = await validate(
        observation(cholesterol, [
          {'system': loinc, 'code': '35200-5', 'display': cholesterolName},
        ]),
      );
      expect(fixedErrors(r), isEmpty);
    });
    test('a second coding breaks a fixed CodeableConcept', () async {
      final r = await validate(
        observation(cholesterol, [
          {'system': loinc, 'code': '35200-5', 'display': cholesterolName},
          {'system': 'http://example.org', 'code': 'x'},
        ]),
      );
      // Terminology_TX_Coding_Count.
      expect(
        fixedErrors(r),
        contains('Observation.code: Expected 1 but found 2 coding elements'),
      );
    });
    test('a fixed Quantity has nothing the profile leaves out', () async {
      final r = await validate(
        observation(
          cholesterol,
          [
            {'system': loinc, 'code': '35200-5', 'display': cholesterolName},
          ],
          high: {'value': 4.5, 'unit': 'mmol/L'},
        ),
      );
      // Profile_VAL_NotAllowed.
      const message =
          'Observation.referenceRange[0].high.unit: The element unit is '
          'present in the instance but not allowed in the applicable fixed '
          'value specified in profile';
      expect(fixedErrors(r), [message]);
    });
    test('a pattern takes extra codings and text', () async {
      final r = await validate(
        observation(triglyceride, [
            {'system': 'http://example.org', 'code': 'x'},
            {'system': loinc, 'code': '35217-9', 'display': triglycerideName},
          ])
          ..['code'] = {
            'coding': [
              {'system': 'http://example.org', 'code': 'x'},
              {'system': loinc, 'code': '35217-9', 'display': triglycerideName},
            ],
            'text': 'TG',
          },
      );
      expect(fixedErrors(r), isEmpty);
    });
    test('a pattern coding that is not there is an error', () async {
      final r = await validate(
        observation(triglyceride, [
          {'system': loinc, 'code': '2571-8'},
        ]),
      );
      // TYPE_CHECKS_PATTERN_CC.
      expect(
        fixedErrors(r),
        contains(
          startsWith(
            'Observation.code: The pattern [system $loinc, code 35217-9, and '
            "display '$triglycerideName'] defined in the profile "
            '$triglyceride',
          ),
        ),
      );
    });

    // Profiles made here from the R4B core definitions in
    // test/fixtures/r4b, each with one fixed or pattern value added.
    Map<String, dynamic> fixture(String name) =>
        fhirJsonDecode(
              File(
                'test/fixtures/r4b/StructureDefinition-$name.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    String profile(
      String from,
      String url,
      String elementId,
      String key,
      Object value, {
      Map<String, Object>? also,
      bool typed = false,
    }) {
      final sd =
          fixture(from)
            ..['url'] = url
            ..['derivation'] = 'constraint'
            ..['baseDefinition'] =
                'http://hl7.org/fhir/StructureDefinition/$from'
            ..remove('differential');
      final elements =
          (sd['snapshot'] as Map<String, dynamic>)['element'] as List<dynamic>;
      for (final e in elements.cast<Map<String, dynamic>>()) {
        if (e['id'] == elementId) {
          e[key] = value;
          if (also != null) e.addAll(also);
        }
      }
      cache.see(
        typed ? r4.StructureDefinition.fromJson(sd) : JsonNode.resource(sd),
      );
      return url;
    }

    Map<String, dynamic> patient(String url, Map<String, dynamic> parts) => {
      'resourceType': 'Patient',
      'meta': {
        'profile': [url],
      },
      ...parts,
    };

    test('a fixed name counts its given names apart from its family', () async {
      // HL7 gathers family and given into one list (its
      // Element.getNamedChildren appends to the list it is handed, and
      // checkHumanName hands the same list to each part), so it counts this
      // name's family among its given names. Each part is counted alone.
      final url = profile(
        'Patient',
        'http://example.org/fixed-name',
        'Patient.name',
        'fixedHumanName',
        {
          'family': 'Ng',
          'given': ['Ana'],
        },
      );
      final ok = await validate(
        patient(url, {
          'name': [
            {
              'family': 'Ng',
              'given': ['Ana'],
            },
          ],
        }),
      );
      expect(fixedErrors(ok), isEmpty);
      final r = await validate(
        patient(url, {
          'name': [
            {
              'family': 'Ng',
              'given': ['Ana', 'B'],
            },
          ],
        }),
      );
      // Fixed_Type_Checks_DT_Name_Given.
      const given = 'Patient.name[0]: Expected 1 but found 2 given elements';
      expect(fixedErrors(r), [given]);
    });

    test('a fixed code takes no extensions; a pattern code may', () async {
      const extension = {
        'extension': [
          {
            'url': 'http://hl7.org/fhir/StructureDefinition/data-absent-reason',
            'valueCode': 'unknown',
          },
        ],
      };
      final fixed = profile(
        'Patient',
        'http://example.org/fixed-gender',
        'Patient.gender',
        'fixedCode',
        'female',
      );
      final r = await validate(
        patient(fixed, {'gender': 'female', '_gender': extension}),
      );
      // Extension_EXT_Fixed_Banned.
      const banned =
          'Patient.gender: No extensions allowed, as the specified fixed '
          "value doesn't contain any extensions";
      expect(fixedErrors(r), [banned]);
      final pattern = profile(
        'Patient',
        'http://example.org/pattern-gender',
        'Patient.gender',
        'patternCode',
        'female',
      );
      final p = await validate(
        patient(pattern, {'gender': 'female', '_gender': extension}),
      );
      expect(fixedErrors(p), isEmpty);
    });

    test('a fixed decimal written as an integer is matched as text', () async {
      // R4B decimal precision is part of the value, and HL7 compares the
      // text: 100.0 is not the 100 the profile fixes.
      final url = profile(
        'cholesterol',
        'http://example.org/fixed-high',
        'Observation.referenceRange.high',
        'fixedQuantity',
        {'value': 100},
      );
      final codings = [
        {'system': loinc, 'code': '35200-5', 'display': cholesterolName},
      ];
      final ok = await validate(
        observation(url, codings, high: {'value': 100}),
      );
      expect(fixedErrors(ok), isEmpty);
      final r = await validate(
        observation(url, codings, high: {'value': 100.0}),
      );
      // _DT_Fixed_Wrong.
      final wrong =
          "Observation.referenceRange[0].high.value: Value is '100.0' but is "
          "fixed to '100' in the profile "
          '$url|4.3.0#Observation.referenceRange.high';
      expect(fixedErrors(r), [wrong]);
    });

    test('a fixed part that is not there is missing', () async {
      final r = await validate(
        observation(
          cholesterol,
          [
            {'system': loinc, 'code': '35200-5', 'display': cholesterolName},
          ],
          high: {'unit': 'mmol/L'},
        ),
      );
      // Profile_VAL_MissingElement and Profile_VAL_NotAllowed.
      const missing =
          'Observation.referenceRange[0].high.value: Missing element '
          "'value' - required by fixed value assigned in profile "
          '$cholesterol|4.3.0';
      const notAllowed =
          'Observation.referenceRange[0].high.unit: The element unit is '
          'present in the instance but not allowed in the applicable '
          'fixed value specified in profile';
      expect(fixedErrors(r), unorderedEquals([missing, notAllowed]));
    });

    const absent = 'http://hl7.org/fhir/StructureDefinition/data-absent-reason';
    Map<String, dynamic> absentBecause(String code) => {
      'url': absent,
      'valueCode': code,
    };

    test(
      "a primitive's fixed extensions, in a JSON or a typed definition",
      () async {
        // A typed definition (the R4B model) holds the extensions on the
        // primitive itself; JSON holds them in `_fixedCode`.
        for (final typed in [false, true]) {
          final url = profile(
            'Patient',
            'http://example.org/fixed-gender-ext-$typed',
            'Patient.gender',
            'fixedCode',
            'female',
            also: {
              '_fixedCode': {
                'extension': [absentBecause('unknown')],
              },
            },
            typed: typed,
          );
          final same = await validate(
            patient(url, {
              'gender': 'female',
              '_gender': {
                'extension': [absentBecause('unknown')],
              },
            }),
          );
          expect(fixedErrors(same), isEmpty, reason: 'typed: $typed');
          final other = await validate(
            patient(url, {
              'gender': 'female',
              '_gender': {
                'extension': [absentBecause('asked-unknown')],
              },
            }),
          );
          // _DT_Fixed_Wrong, on the extension's value.
          final wrong =
              'Patient._gender.extension[0].valueCode: Value is '
              "'asked-unknown' but is fixed to 'unknown' in the profile "
              '$url|4.3.0#Patient.gender';
          expect(fixedErrors(other), [wrong], reason: 'typed: $typed');
          final none = await validate(patient(url, {'gender': 'female'}));
          // Extension_EXT_Count_Mismatch.
          const mismatch =
              'Patient.gender: Extensions count mismatch: expected 1 but '
              'found 0';
          expect(fixedErrors(none), [mismatch], reason: 'typed: $typed');
        }
      },
    );

    test('a pattern finds each of its given names, in any order', () async {
      // pattern[x], read 2026-12-09 in StructureDefinition-
      // ElementDefinition.json (hl7.fhir.r4b.core#4.3.0): "each element
      // provided in the pattern[x] array must (recursively) match at least
      // one element from the instance array". HL7 wants the same count and
      // order for HumanName parts.
      final url = profile(
        'Patient',
        'http://example.org/pattern-given',
        'Patient.name',
        'patternHumanName',
        {
          'given': ['Ana'],
        },
      );
      final ok = await validate(
        patient(url, {
          'name': [
            {
              'given': ['B', 'Ana'],
            },
          ],
        }),
      );
      expect(fixedErrors(ok), isEmpty);
      final r = await validate(
        patient(url, {
          'name': [
            {
              'given': ['B'],
            },
          ],
        }),
      );
      // PATTERN_CHECK_STRING.
      expect(fixedErrors(r), [
        startsWith(
          'Patient.name[0]: The pattern [Ana] defined in the profile '
          '$url|4.3.0 not found.',
        ),
      ]);
    });

    test("a pattern's events and extensions may come with others", () async {
      final url = profile(
        'Observation',
        'http://example.org/pattern-timing',
        'Observation.effective[x]',
        'patternTiming',
        {
          'extension': [absentBecause('unknown')],
          'event': ['2020-01-01'],
        },
      );
      final r = await validate({
        'resourceType': 'Observation',
        'meta': {
          'profile': [url],
        },
        'status': 'final',
        'code': {'text': 'x'},
        'effectiveTiming': {
          'extension': [
            absentBecause('unknown'),
            {'url': 'http://example.org/other', 'valueString': 'y'},
          ],
          'event': ['2019-01-01', '2020-01-01'],
        },
      });
      expect(fixedErrors(r), isEmpty);
    });

    test('parts HL7 leaves out are compared too', () async {
      // HL7's checkTiming hands Timing.repeat to a check with no case for
      // it, and checkAddress and checkContactPoint skip Address.type and
      // ContactPoint.rank. fixed[x], read 2026-12-09 in StructureDefinition-
      // ElementDefinition.json (hl7.fhir.r4b.core#4.3.0): "all values must
      // be an exact match".
      final url = profile(
        'Observation',
        'http://example.org/fixed-timing',
        'Observation.effective[x]',
        'fixedTiming',
        {
          'repeat': {'frequency': 2, 'period': 1, 'periodUnit': 'd'},
        },
      );
      Future<List<String>> timing(int frequency) async => fixedErrors(
        await validate({
          'resourceType': 'Observation',
          'meta': {
            'profile': [url],
          },
          'status': 'final',
          'code': {'text': 'x'},
          'effectiveTiming': {
            'repeat': {'frequency': frequency, 'period': 1, 'periodUnit': 'd'},
          },
        }),
      );
      expect(await timing(2), isEmpty);
      final frequency =
          "Observation.effectiveTiming.repeat.frequency: Value is '3' but is "
          "fixed to '2' in the profile $url|4.3.0#Observation.effective[x]";
      expect(await timing(3), [frequency]);

      final address = profile(
        'Patient',
        'http://example.org/fixed-address',
        'Patient.address',
        'fixedAddress',
        {'type': 'postal', 'postalCode': '30322'},
      );
      final sameAddress = await validate(
        patient(address, {
          'address': [
            {'type': 'postal', 'postalCode': '30322'},
          ],
        }),
      );
      expect(fixedErrors(sameAddress), isEmpty);
      final otherAddress = await validate(
        patient(address, {
          'address': [
            {'type': 'physical', 'postalCode': '30303'},
          ],
        }),
      );
      final type =
          "Patient.address[0].type: Value is 'physical' but is fixed to "
          "'postal' in the profile $address|4.3.0#Patient.address";
      final postalCode =
          "Patient.address[0].postalCode: Value is '30303' but is fixed to "
          "'30322' in the profile $address|4.3.0#Patient.address";
      expect(fixedErrors(otherAddress), unorderedEquals([type, postalCode]));

      final telecom = profile(
        'Patient',
        'http://example.org/fixed-telecom',
        'Patient.telecom',
        'fixedContactPoint',
        {'system': 'phone', 'rank': 1},
      );
      final r = await validate(
        patient(telecom, {
          'telecom': [
            {'system': 'phone', 'rank': 2},
          ],
        }),
      );
      final rank =
          "Patient.telecom[0].rank: Value is '2' but is fixed to '1' in the "
          'profile $telecom|4.3.0#Patient.telecom';
      expect(fixedErrors(r), [rank]);
    });

    test('a pattern address line that is not there is reported', () async {
      // HL7 builds this message into a list it then drops.
      final url = profile(
        'Patient',
        'http://example.org/pattern-line',
        'Patient.address',
        'patternAddress',
        {
          'line': ['1 Main St'],
        },
      );
      final r = await validate(
        patient(url, {
          'address': [
            {
              'line': ['2 Oak Ave'],
            },
          ],
        }),
      );
      expect(fixedErrors(r), [
        startsWith(
          'Patient.address[0]: The pattern [1 Main St] defined in the '
          'profile $url|4.3.0 not found.',
        ),
      ]);
    });

    test("a decimal's written text counts where both sides keep it", () async {
      // validateFhirString walks the text as written. The definitions here
      // are read with fhirJsonDecode (fhir_node), which keeps cholesterol's
      // fixed `4.5` as written, so `4.50` is not it, as HL7 also reports
      // (tool/hl7_cases, o9). A typed definition keeps the text too. A
      // fixed value held as a Dart double (JSON read with jsonDecode) has
      // lost its text, so there the same number matches.
      Future<List<String>> high(String url) async {
        final resource = jsonEncode({
          'resourceType': 'Observation',
          'meta': {
            'profile': [url],
          },
          'status': 'final',
          'code': {
            'coding': [
              {'system': loinc, 'code': '35200-5', 'display': cholesterolName},
            ],
          },
          'referenceRange': [
            {
              'high': {'value': 'FOUR'},
            },
          ],
        }).replaceFirst('"FOUR"', '4.50');
        return fixedErrors(
          await engine.validateFhirString(
            structureToValidate: resource,
            resourceCache: cache,
          ),
        );
      }

      String written(String url) =>
          "Observation.referenceRange[0].high.value: Value is '4.50' but is "
          "fixed to '4.5' in the profile "
          '$url|4.3.0#Observation.referenceRange.high';
      final typed = profile(
        'cholesterol',
        'http://example.org/typed-cholesterol',
        'Observation.referenceRange.high',
        'fixedQuantity',
        {'value': 4.5},
        typed: true,
      );
      expect(await high(typed), [written(typed)]);
      expect(await high(cholesterol), [written(cholesterol)]);
      final number = profile(
        'cholesterol',
        'http://example.org/number-cholesterol',
        'Observation.referenceRange.high',
        'fixedQuantity',
        {'value': 4.5},
      );
      expect(await high(number), isEmpty);
    });

    test(
      'a complex fixed value on a choice the instance gave as text',
      () async {
        // HL7 validator_cli 7.0.2 compares part by part and finds each fixed
        // part missing (tool/hl7_cases, o13).
        final url = profile(
          'Observation',
          'http://example.org/fixed-value-quantity',
          'Observation.value[x]',
          'fixedQuantity',
          {'value': 4.5, 'unit': 'mg'},
        );
        final r = await validate({
          'resourceType': 'Observation',
          'meta': {
            'profile': [url],
          },
          'status': 'final',
          'code': {'text': 'x'},
          'valueString': 'hello',
        });
        String missing(String part) =>
            "Observation.valueString.$part: Missing element '$part' - "
            'required by fixed value assigned in profile $url|4.3.0';
        expect(
          fixedErrors(r),
          unorderedEquals([missing('value'), missing('unit')]),
        );
      },
    );

    test('a fixed part given only by its extensions', () async {
      final url = profile(
        'Patient',
        'http://example.org/fixed-family-absent',
        'Patient.name',
        'fixedHumanName',
        {
          '_family': {
            'extension': [absentBecause('unknown')],
          },
        },
      );
      final same = await validate(
        patient(url, {
          'name': [
            {
              '_family': {
                'extension': [absentBecause('unknown')],
              },
            },
          ],
        }),
      );
      expect(fixedErrors(same), isEmpty);
      final r = await validate(
        patient(url, {
          'name': [
            {'text': 'x'},
          ],
        }),
      );
      const missing =
          "Patient.name[0].family: Missing element 'family' - required by "
          'fixed value assigned in profile '
          'http://example.org/fixed-family-absent|4.3.0';
      const text =
          'Patient.name[0].text: The element text is present in the instance '
          'but not allowed in the applicable fixed value specified in profile';
      expect(fixedErrors(r), unorderedEquals([missing, text]));
    });

    test('a fixed list of one, in a JSON or a typed definition', () async {
      // A typed value does not show that coding repeats; its definition
      // does. Both give HL7's Terminology_TX_Coding_Count.
      for (final typed in [false, true]) {
        final url = profile(
          'Observation',
          'http://example.org/fixed-code-one-$typed',
          'Observation.code',
          'fixedCodeableConcept',
          {
            'coding': [
              {'system': loinc, 'code': '35200-5'},
            ],
          },
          typed: typed,
        );
        final r = await validate({
          'resourceType': 'Observation',
          'meta': {
            'profile': [url],
          },
          'status': 'final',
          'code': {'text': 'x'},
        });
        expect(
          fixedErrors(r),
          contains('Observation.code: Expected 1 but found 0 coding elements'),
          reason: 'typed: $typed',
        );
      }
    });

    test('a JSON null is reported once, not again as a fixed value', () async {
      final url = profile(
        'Patient',
        'http://example.org/fixed-gender-null',
        'Patient.gender',
        'fixedCode',
        'female',
      );
      final r = await validate(patient(url, {'gender': null}));
      expect(
        errors(r),
        isNot(contains(contains("Value is 'null' but is fixed to"))),
      );
    });
  });

  group("a profile on an element's type", () {
    // HL7's InstanceValidator.checkChildByDefinition checks a value against
    // the profile its type names (ElementDefinition.type.profile) in place
    // of the type. R4B Observation.referenceRange.low is a Quantity with
    // profile SimpleQuantity, which forbids comparator (max 0, sqty-1).
    // HL7 validator_cli 7.0.2 reports both for the first case below
    // (output read 2026-12-09).
    Map<String, dynamic> observation(Map<String, dynamic> low) => {
      'resourceType': 'Observation',
      'status': 'final',
      'code': {'text': 'x'},
      'valueQuantity': {'value': 6.3},
      'referenceRange': [
        {'low': low},
      ],
    };

    test('a comparator is not allowed on a SimpleQuantity', () async {
      final r = await validate(observation({'value': 1, 'comparator': '>'}));
      const cardinality =
          'Observation.referenceRange[0].low.comparator: Too many elements '
          'for: Observation.referenceRange[0].low.comparator. maximum '
          'allowed is 0. (from '
          'http://hl7.org/fhir/StructureDefinition/SimpleQuantity|4.3.0)';
      const invariant =
          'Observation.referenceRange[0].low: Invariant violation: The '
          'comparator is not used on a SimpleQuantity (sqty-1) (from '
          'http://hl7.org/fhir/StructureDefinition/SimpleQuantity|4.3.0)';
      expect(errors(r), unorderedEquals([cardinality, invariant]));
    });
    test('a SimpleQuantity without one is clean', () async {
      final r = await validate(observation({'value': 1, 'unit': 'mmol/L'}));
      expect(errors(r), isEmpty);
    });
    test("Observation.value[x]'s Quantity has no profile", () async {
      final r = await validate(
        observation({'value': 1})
          ..['valueQuantity'] = {'value': 6.3, 'comparator': '<'},
      );
      expect(errors(r), isEmpty);
    });

    // A copy of Observation whose referenceRange.low names [profiles].
    String lowProfiles(String url, List<String> profiles) {
      final sd =
          jsonDecode(
                  File(
                    'test/fixtures/r4b/StructureDefinition-Observation.json',
                  ).readAsStringSync(),
                )
                as Map<String, dynamic>
            ..['url'] = url
            ..['derivation'] = 'constraint'
            ..['baseDefinition'] =
                'http://hl7.org/fhir/StructureDefinition/Observation'
            ..remove('differential');
      final elements =
          (sd['snapshot'] as Map<String, dynamic>)['element'] as List<dynamic>;
      for (final e in elements.cast<Map<String, dynamic>>()) {
        if (e['id'] == 'Observation.referenceRange.low') {
          e['type'] = [
            {'code': 'Quantity', 'profile': profiles},
          ];
        }
      }
      cache.see(JsonNode.resource(sd));
      return url;
    }

    Map<String, dynamic> claiming(String url, Map<String, dynamic> low) =>
        observation(low)
          ..['meta'] = {
            'profile': [url],
          };

    test('a type profile that cannot be found', () async {
      // Validation_VAL_Unknown_Profile.
      final url = lowProfiles('http://example.org/low-unknown', [
        'http://example.org/no-such-quantity',
      ]);
      final r = await validate(claiming(url, {'value': 1}));
      expect(
        errors(r),
        contains(
          'Observation.referenceRange[0].low: Unknown profile '
          'http://example.org/no-such-quantity (from $url|4.3.0)',
        ),
      );
    });

    test('several type profiles: one, all or none may hold', () async {
      // HL7's checkChildByDefinition: one profile holds, its messages;
      // several, Validation_VAL_Profile_MultipleMatches (a warning); none,
      // Validation_VAL_Profile_NoMatch and each profile's errors.
      // The base Observation already holds low to SimpleQuantity, so the
      // second profile here is a SimpleQuantity that also needs a unit.
      const simple = 'http://hl7.org/fhir/StructureDefinition/SimpleQuantity';
      const withUnit = 'http://example.org/quantity-with-unit';
      final unitSd =
          jsonDecode(
                  File(
                    'test/fixtures/r4b/StructureDefinition-SimpleQuantity.json',
                  ).readAsStringSync(),
                )
                as Map<String, dynamic>
            ..['url'] = withUnit
            ..remove('differential');
      for (final e
          in ((unitSd['snapshot'] as Map<String, dynamic>)['element']
                  as List<dynamic>)
              .cast<Map<String, dynamic>>()) {
        if (e['id'] == 'Quantity.unit') e['min'] = 1;
      }
      cache.see(JsonNode.resource(unitSd));
      final url = lowProfiles('http://example.org/low-either', [
        simple,
        withUnit,
      ]);
      final one = await validate(claiming(url, {'value': 1}));
      expect(errors(one), isEmpty);
      final both = await validate(claiming(url, {'value': 1, 'unit': 'mg'}));
      expect(errors(both), isEmpty);
      expect(
        issues(both, 'warning'),
        contains(
          startsWith(
            'Observation.referenceRange[0].low: Found multiple matching '
            'profiles among 2 choices: $withUnit, $simple',
          ),
        ),
      );
      // qty-3: a unit code needs its system, in either profile.
      final none = await validate(
        claiming(url, {'value': 1, 'code': 'mg'}),
      );
      expect(
        errors(none),
        contains(
          'Observation.referenceRange[0].low: Unable to find a match for '
          'the specified profile among choices: $withUnit, $simple '
          '(from $url|4.3.0)',
        ),
      );
      // Each profile's own errors come too, marked as HL7 marks them, and
      // its missing elements among them (Quantity.unit, min 1).
      expect(
        errors(none),
        contains(
          contains(
            'minimum required = 1, but only found 0 (from $withUnit|4.3.0) '
            '(validating against $withUnit|4.3.0 [SimpleQuantity])',
          ),
        ),
      );
      expect(
        errors(none),
        contains(
          endsWith(
            '(validating against $withUnit|4.3.0 [SimpleQuantity])',
          ),
        ),
      );
    });

    // A copy of Observation with [edits] made to its elements by id, and
    // [extra] elements added after the one whose id they extend.
    String observationProfile(
      String url,
      Map<String, Map<String, Object>> edits, [
      List<Map<String, Object>> extra = const [],
    ]) {
      final sd =
          fhirJsonDecode(
                  File(
                    'test/fixtures/r4b/StructureDefinition-Observation.json',
                  ).readAsStringSync(),
                )
                as Map<String, dynamic>
            ..['url'] = url
            ..['derivation'] = 'constraint'
            ..['baseDefinition'] =
                'http://hl7.org/fhir/StructureDefinition/Observation'
            ..remove('differential');
      final elements =
          (sd['snapshot'] as Map<String, dynamic>)['element'] as List<dynamic>;
      for (final e in elements.cast<Map<String, dynamic>>()) {
        final edit = edits[e['id']];
        if (edit != null) e.addAll(edit);
      }
      for (final x in extra) {
        final parent = (x['id']! as String).substring(
          0,
          (x['id']! as String).lastIndexOf('.'),
        );
        final at = elements.indexWhere(
          (e) => (e as Map<String, dynamic>)['id'] == parent,
        );
        elements.insert(at + 1, x);
      }
      cache.see(JsonNode.resource(sd));
      return url;
    }

    const simpleQuantity =
        'http://hl7.org/fhir/StructureDefinition/SimpleQuantity';
    Map<String, dynamic> valued(String url, Map<String, dynamic> value) => {
      'resourceType': 'Observation',
      'meta': {
        'profile': [url],
      },
      'status': 'final',
      'code': {'text': 'x'},
      'valueQuantity': value,
    };

    test('a type profile holds on a choice', () async {
      // HL7: the first profile of the type the value has.
      final url = observationProfile('http://example.org/value-simple', {
        'Observation.value[x]': {
          'type': [
            {
              'code': 'Quantity',
              'profile': [simpleQuantity],
            },
            {'code': 'string'},
          ],
        },
      });
      final r = await validate(valued(url, {'value': 1, 'comparator': '<'}));
      expect(
        errors(r),
        contains(
          'Observation.valueQuantity: Invariant violation: The comparator is '
          'not used on a SimpleQuantity (sqty-1) (from '
          '$simpleQuantity|4.3.0)',
        ),
      );
    });

    test(
      'a type profile holds where the profile spells out children too',
      () async {
        // HL7 checks the value against the type's profile, then the
        // children its own profile gives (validator_cli 7.0.2: both
        // SimpleQuantity errors).
        final url = observationProfile(
          'http://example.org/value-simple-inline',
          {
            'Observation.value[x]': {
              'type': [
                {
                  'code': 'Quantity',
                  'profile': [simpleQuantity],
                },
              ],
            },
          },
          [
            {
              'id': 'Observation.value[x].value',
              'path': 'Observation.value[x].value',
              'min': 1,
              'max': '1',
              'base': {'path': 'Quantity.value', 'min': 0, 'max': '1'},
              'type': [
                {'code': 'decimal'},
              ],
            },
          ],
        );
        final r = await validate(valued(url, {'value': 1, 'comparator': '<'}));
        expect(
          errors(r),
          contains(
            'Observation.valueQuantity: Invariant violation: The comparator is '
            'not used on a SimpleQuantity (sqty-1) (from '
            '$simpleQuantity|4.3.0)',
          ),
        );
      },
    );

    test("a binding is checked whatever the type's profiles", () async {
      // HL7 checks the binding before it looks at profiles.
      const codeableConcept =
          'http://hl7.org/fhir/StructureDefinition/CodeableConcept';
      final url = observationProfile('http://example.org/code-two', {
        'Observation.code': {
          'type': [
            {
              'code': 'CodeableConcept',
              'profile': [codeableConcept, '$codeableConcept-copy'],
            },
          ],
          'binding': {
            'strength': 'required',
            'valueSet': 'http://hl7.org/fhir/ValueSet/data-absent-reason',
          },
        },
      });
      final r = await validate({
        'resourceType': 'Observation',
        'meta': {
          'profile': [url],
        },
        'status': 'final',
        'code': {
          'coding': [
            {
              'system':
                  'http://terminology.hl7.org/CodeSystem/data-absent-reason',
              'code': 'not-a-code',
            },
          ],
        },
      });
      expect(
        errors(r),
        contains(
          'Observation.code.coding[0]: Code "not-a-code" is not valid '
          'according to ValueSet '
          'http://hl7.org/fhir/ValueSet/data-absent-reason',
        ),
      );
    });
  });
}
