import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:test/test.dart';

/// JSON as HL7's validator reads it: leniently, then reporting what was
/// not JSON (org.hl7.fhir.r5 elementmodel.JsonParser over
/// org.hl7.fhir.utilities json.parser.JsonParser with isJson5 true,
/// hapifhir/org.hl7.fhir.core 89a4df6d). Each expectation is
/// validator_cli 7.0.10's for the same text (-version 4.3.0, 2026-12-12):
/// its line, path and message, for every message about how the JSON is
/// written.
void main() {
  final cache = CanonicalResourceCache();
  for (final f in Directory('test/fixtures/r4b').listSync().whereType<File>()) {
    cache.see(
      JsonNode.resource(
        fhirJsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
      ),
    );
  }

  const written = [
    'Comments are not allowed in JSON',
    'A Comma is missing in the JSON',
    'There is an extra comma',
    'has no quotes around',
    'is a duplicate and will be ignored',
  ];

  Future<Set<(int?, String, String)>> writing(
    String json, {
    bool allowComments = false,
  }) async {
    final r = await FhirValidationEngine(
      r4Validation,
      allowComments: allowComments,
    ).validateFhirString(structureToValidate: json, resourceCache: cache);
    return {
      for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
        if (written.any(d.diagnostics.contains))
          (d.line, d.path, d.diagnostics),
    };
  }

  const comment = 'Comments are not allowed in JSON';

  // Comments: each is given to the value made next (JsonLexer
  // .takeComments), and reported where HL7 checks that value's comments:
  // an object's at the object (checkObject), a primitive's at its element
  // by the definition's name (value[x]), a repeating complex element's at
  // its owner, once its first item is read. Two on one element are
  // reported once (c27 and c24, c29 and c30). Those given to nothing HL7
  // reads (inside an unknown property, before the last close, after it)
  // are not reported.
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const comments = '''{
  "resourceType" : "Patient",
  "id" : "p1",
  "contained" : [
    // c4 contained
    {
      "resourceType" : "Organization",
      // c6 in contained
      "id" : "o1",
      "name" : "Org"
    }
  ],
  "extension" : [
    {
      "url" : "http://example.org/x",
      // c15 before choice
      "valueString" : "abc"
    }
  ],
  "identifier" : [ { "value" : "x" } ],
  "name" : [
    {
      "given" : [
        // c24 before item
        "Sarah",
        "Mary"
        // c27 before close of primitive array
      ],
      // c29 two
      // c30 in a row
      "family" : "S"
    }
  ],
  // c34 before complex array
  "telecom" : [ { "system" : "phone", "value" : "1" } ],
  "_birthDate" : {
    // c37 inside partner
    "extension" : [ { "url" : "http://example.org/y", "valueBoolean" : true } ]
  },
  "birthDate" : "1977-09-07",
  "unknownThing" : {
    // c42 inside unknown
    "a" : "b"
  },
  "managingOrganization" : { "reference" : "#o1" }
  // c46 before final close
}
// c48 after end''';

  test('comments are reported where HL7 reports them', () async {
    expect(await writing(comments), {
      (5, 'Patient.contained[0]', comment),
      (8, 'Patient.contained[0].id', comment),
      (16, 'Patient.extension[0].value[x]', comment),
      (24, 'Patient.name[0].given', comment),
      (29, 'Patient.name[0].family', comment),
      (34, 'Patient', comment),
      (37, 'Patient.birthDate', comment),
    });
  });

  test('allowComments lets them through, the resource read', () async {
    expect(await writing(comments, allowComments: true), isEmpty);
    final r = await const FhirValidationEngine(
      r4Validation,
      allowComments: true,
    ).validateFhirString(structureToValidate: comments, resourceCache: cache);
    final errors = [
      for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
        d.diagnostics,
    ];
    expect(errors, isNot(anyElement(startsWith('Failed to parse'))));
    expect(errors, contains(startsWith('Element not found')));
  });

  test('without leniency, parse still refuses what is not JSON', () {
    for (final text in [
      '{\n// c\n"a": 1}',
      '{"a": 1,}',
      '{"a": [1,]}',
      '{"a": 1 "b": 2}',
      '{a: 1}',
      '{"a": b}',
    ]) {
      expect(
        () => parse(text, Settings(), ''),
        throwsA(isA<JSONASTException>()),
        reason: text,
      );
      expect(() => parse(text, Settings(json5: true), ''), returnsNormally);
    }
  });

  test('a word is a keyword only when it is the whole word', () {
    final node =
        parse(
              '{"a": trueish, "b": true, "c": null_x}',
              Settings(json5: true),
              '',
            )
            as ObjectNode;
    final values = [
      for (final p in node.children) (p.value! as LiteralNode),
    ];
    expect([for (final v in values) v.value], ['trueish', true, 'null_x']);
    expect([for (final v in values) v.unquoted], [true, false, true]);
  });

  // Commas: a missing one is reported before a property, never between an
  // array's items; an extra one at the object or array it ends, on the
  // comma's line (a contained resource's once).
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const commas = '''{
  "resourceType" : "Patient",
  "id" : "p2",
  "contained" : [
    {
      "resourceType" : "Organization",
      "id" : "o1",
      "name" : "Org",
    }
  ],
  "name" : [
    {
      "given" : [ "Sarah" "Mary", ],
      "family" : "S"
    },
  ],
  "telecom" : [ { "system" : "phone", "value" : "1" } ]
  "gender" : "female",
  "managingOrganization" : { "reference" : "#o1" },
}''';

  test('missing and extra commas', () async {
    expect(await writing(commas), {
      (18, 'Patient', 'A Comma is missing in the JSON'),
      (
        8,
        'Patient.contained[0]',
        'There is an extra comma at the end of the Object in the JSON',
      ),
      (
        15,
        'Patient.name',
        'There is an extra comma at the end of the Array in the JSON',
      ),
      (
        13,
        'Patient.name[0].given',
        'There is an extra comma at the end of the Array in the JSON',
      ),
      (
        19,
        'Patient',
        'There is an extra comma at the end of the Object in the JSON',
      ),
    });
  });

  // A missing comma is recorded on the first property of the value that
  // follows it, and of each first value inside that, until an item is read
  // (itemNoComma); an array item's on its object's first property. One
  // message per path (gender, line 17, is not reported again at Patient).
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const inherited = '''{
  "resourceType" : "Patient",
  "id" : "p4"
  "_id" : {
    "extension" : [
      {
        "url" : "http://example.org/z",
        "valueString" : "q"
      }
    ]
  },
  "name" : [
    { "family" : "a" }
    { "family" : "b", "given" : [ "x" ] }
  ],
  "telecom" : [ { "system" : "phone", "value" : "1" } ]
  "gender" : "male"
}''';

  test('a missing comma is inherited by first children', () async {
    const missing = 'A Comma is missing in the JSON';
    expect(await writing(inherited), {
      (4, 'Patient', missing),
      (5, 'Patient.id', missing),
      (7, 'Patient.id.extension[0]', missing),
      (14, 'Patient.name[1]', missing),
    });
  });

  // Inside a choice of complex type, HL7's parser names the element by its
  // definition (`value[x]`).
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const choice = '''{
  "resourceType" : "Observation",
  "status" : "final",
  "code" : { "text" : "x" },
  // a5 before complex choice
  "valueQuantity" : {
    // a7 inside
    "value" : 1
    unit : "mg"
  },
  "extension" : [ { "url" : "http://example.org/x", "valueCodeableConcept" : { text : "t", } } ]
}''';

  test('in a complex choice, at value[x]', () async {
    expect(await writing(choice), {
      (
        11,
        'Observation.extension[0].value[x]',
        "The JSON property 'text' has no quotes around the name of the "
            'property',
      ),
      (
        11,
        'Observation.extension[0].value[x]',
        'There is an extra comma at the end of the Object in the JSON',
      ),
      (5, 'Observation.value[x]', comment),
      (
        9,
        'Observation.value[x]',
        "The JSON property 'unit' has no quotes around the name of the "
            'property',
      ),
      (9, 'Observation.value[x]', 'A Comma is missing in the JSON'),
      (7, 'Observation.value[x].value', comment),
    });
  });

  // A repeating complex element's comments (before its `[`) are checked
  // only as its first item is read as an object: not before an array of
  // strings (c3) or an empty one (c5).
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const arrays = '''{
  "resourceType" : "Patient",
  // c3 before array of primitive in complex list
  "name" : [ "x" ],
  // c5 before empty complex array
  "telecom" : [ ],
  "address" : [ { "city" : "a" } ],
  "identifier": // c8 after colon
     [ { "value" : "x" } ]
}''';

  test('array comments only before an object item', () async {
    expect(await writing(arrays), {(8, 'Patient', comment)});
  });

  // identifier comes first in Patient's definitions; its comment is not
  // checked, its first item being a string, so address's is the one kept.
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const stringsFirst = '''{
  "resourceType" : "Patient",
  "identifier" : // c3 before strings
    [ "x" ],
  "address" : // c5 before object
    [ { "city" : "a" } ]
}''';

  test('a comment before an array of strings is not checked', () async {
    expect(await writing(stringsFirst), {(5, 'Patient', comment)});
  });

  // Children are read in the order of their definitions, and the first
  // message kept at a path is the first in that order: identifier comes
  // before telecom in Patient, so h5, not h3. h8 and h9 both go to
  // birthDate's value (the token after a primitive is read first).
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const order = '''{
  "resourceType" : "Patient",
  // h3 before telecom
  "telecom" : [ { "system" : "phone", "value" : "1" } ],
  // h5 before identifier
  "identifier" : [ { "value" : "x" } ],
  "name" : [ { "family" : "a" } ],
  "_birthDate" : { "id" : "q" }, // h8 after partner
  "birthDate" : "1977-09-07" // h9 after birthDate
}''';

  test('one comment per path, the first in definition order', () async {
    expect(await writing(order), {
      (5, 'Patient', comment),
      (8, 'Patient.birthDate', comment),
    });
  });

  test('a line break inside a string counts toward later lines', () async {
    final r = await const FhirValidationEngine(
      r4Validation,
    ).validateFhirString(
      structureToValidate:
          '{"resourceType":"Patient","name":[{"text":"a\nb"}],\n"bogus":1}',
      resourceCache: cache,
    );
    final bogus = (r.toJson()['error'] as List<ValidationDiagnostics>)
        .firstWhere((d) => d.path == 'Patient.bogus');
    // validator_cli 7.0.10: Unrecognized property 'bogus', line 3.
    expect(bogus.line, 3);
  });

  test('a syntax error before deep nesting is the one reported', () async {
    final r = await const FhirValidationEngine(
      r4Validation,
    ).validateFhirString(
      structureToValidate:
          '{"resourceType":"Patient", "a": tru e, "b":'
          '${'[' * 600}${']' * 600}}',
      resourceCache: cache,
    );
    // validator_cli 7.0.10: "JSON syntax error - found Comma expecting
    // Colon", not the nesting limit.
    expect(
      [
        for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
          d.diagnostics,
      ],
      ['Failed to parse resource JSON: Unexpected token <,> at 1:38'],
    );
  });

  // A `_` partner under a choice: the choice by its definition's name, the
  // partner as its element, without the `_`.
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const partnerUnderChoice = '''{
  "resourceType" : "Observation",
  "status" : "final",
  "code" : { "text" : "x", "_text" : { "id" : "a" "extension" : [ { "url" : "http://example.org/b", "valueInteger" : 1 } ] } },
  "valueCodeableConcept" : {
    "text" : "v",
    "_text" : { "id" : "a" "extension" : [ { "url" : "http://example.org/b", "valueInteger" : 1 }, ] }
  }
}''';

  test('a partner under a choice', () async {
    const missing = 'A Comma is missing in the JSON';
    expect(await writing(partnerUnderChoice), {
      (4, 'Observation.code.text', missing),
      (4, 'Observation.code.text.extension[0]', missing),
      (7, 'Observation.value[x].text', missing),
      (
        7,
        'Observation.value[x].text.extension',
        'There is an extra comma at the end of the Array in the JSON',
      ),
      (7, 'Observation.value[x].text.extension[0]', missing),
    });
  });

  // HL7 reads only the first property of a name: what is written in it is
  // reported, nothing of a later one's value, which is "a duplicate and
  // will be ignored", at the object.
  String dup(String name) =>
      "The JSON property '$name' is a duplicate and will be ignored";
  const extraObject =
      'There is an extra comma at the end of the Object in the JSON';
  const extraArray =
      'There is an extra comma at the end of the Array in the JSON';
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const duplicates = '''{
  "resourceType" : "Patient",
  "identifier" : [ { "value" : "1" } ],
  "active" : true,
  // c5 before second identifier
  "identifier" : [ { "value" : "2" } ],
  "gender" : "male",
  "gender" : male
}''';
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const duplicateObject = '''{
  "resourceType" : "Patient",
  "maritalStatus" : { "text" : "a" },
  "maritalStatus" : { "text" : "b" "id" : "x", },
  "active" : true
}''';
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const dupArray = '''{
  "resourceType": "Patient",
  "name": [{"family": "a", // cb1
     }, ],
  "name": [{"family": "b"}]
}''';
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const dupComplex = '''{
  "resourceType": "Patient",
  "maritalStatus": {"text": "a", },
  "maritalStatus": {"text": "b"}
}''';
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const dupUnquoted = '''{
  "resourceType": "Patient",
  "gender": male,
  "gender": "female"
}''';
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const dupItems = '''{
  "resourceType": "Patient",
  "name": [{"given": ["a", b, ], "given": ["c"]}]
}''';
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const dupPartner = '''{
  "resourceType": "Patient",
  "birthDate": "2000-01-01",
  "_birthDate": { // c11
    "extension": [{"url": "http://example.org/x", "valueString": "q"}],
  },
  "birthDate": "2000-01-02",
  "_birthDate": { "id": "r", }
}''';

  test('the first of a repeated name is read, the others not', () async {
    expect(await writing(duplicates), {
      (6, 'Patient', dup('identifier')),
      (8, 'Patient', dup('gender')),
    });
    expect(await writing(duplicateObject), {
      (4, 'Patient', dup('maritalStatus')),
    });
    expect(await writing(dupArray), {
      (4, 'Patient.name', extraArray),
      (3, 'Patient.name[0]', extraObject),
      (5, 'Patient', dup('name')),
    });
    expect(await writing(dupComplex), {
      (3, 'Patient.maritalStatus', extraObject),
      (4, 'Patient', dup('maritalStatus')),
    });
    expect(await writing(dupUnquoted), {
      (
        3,
        'Patient',
        "The JSON property 'gender' has no quotes around the value of the "
            "property 'male'",
      ),
      (4, 'Patient', dup('gender')),
    });
    expect(await writing(dupItems), {
      (3, 'Patient.name[0].given', extraArray),
      (
        3,
        'Patient.name[0].given[1]',
        "The JSON property 'item' has no quotes around the value of the "
            "property 'b'",
      ),
      (3, 'Patient.name[0]', dup('given')),
    });
    expect(await writing(dupPartner), {
      (4, 'Patient.birthDate', comment),
      (5, 'Patient.birthDate', extraObject),
      (7, 'Patient', dup('birthDate')),
      (8, 'Patient', dup('_birthDate')),
    });
  });

  // Constraints see the first copy: two `contained` arrays, the second
  // ignored, so #p1 resolves and #p2 does not (ref-1, dom-3).
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const containedTwiceP1 = '''{
  "resourceType": "Patient",
  "contained": [{"resourceType": "Practitioner", "id": "p1"}],
  "contained": [{"resourceType": "Practitioner", "id": "p2"}],
  "generalPractitioner": [{"reference": "#p1"}]
}''';
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const containedTwiceP2 = '''{
  "resourceType": "Patient",
  "contained": [{"resourceType": "Practitioner", "id": "p1"}],
  "contained": [{"resourceType": "Practitioner", "id": "p2"}],
  "generalPractitioner": [{"reference": "#p2"}]
}''';

  Future<List<(String, String)>> allErrors(String json) async {
    final r = await const FhirValidationEngine(
      r4Validation,
    ).validateFhirString(structureToValidate: json, resourceCache: cache);
    return [
      for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
        (d.path, d.diagnostics),
    ];
  }

  test('constraints see the first of a repeated name', () async {
    final p1 = await allErrors(containedTwiceP1);
    expect(p1, [('Patient', dup('contained'))]);
    final p2 = await allErrors(containedTwiceP2);
    expect(p2, contains(('Patient', dup('contained'))));
    expect(
      p2.map((e) => e.$2),
      containsAll([contains('ref-1'), contains('dom-3')]),
    );
  });

  // A repeat of a choice's name left unread (deceasedBoolean is read,
  // being first in Patient's types) is as unknown as the first: no
  // duplicate.
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const choiceUnreadTwice = '''{
  "resourceType": "Patient",
  "deceasedDateTime": "2000-01-01",
  "deceasedBoolean": true,
  "deceasedDateTime": "2001-01-01"
}''';

  test(
    'a repeat of an unread choice name is unknown, not a duplicate',
    () async {
      expect(await allErrors(choiceUnreadTwice), [
        (
          'Patient.deceasedDateTime',
          'Element not found in StructureDefinition',
        ),
      ]);
    },
  );

  // HL7 reads resourceType with JsonObject.get: the last one.
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const typeTwice = '''{
  "resourceType": "Observation",
  "resourceType": "Patient",
  "gender": "male"
}''';
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const containedTypeTwice = '''{
  "resourceType": "Patient",
  "id": "a",
  "contained": [{
    "resourceType": "Observation",
    "resourceType": "Practitioner",
    "id": "p1",
    "gender": "male"
  }],
  "generalPractitioner": [{"reference": "#p1"}]
}''';

  test('the last resourceType is the one read', () async {
    expect(await allErrors(typeTwice), isEmpty);
    expect(await allErrors(containedTypeTwice), isEmpty);
  });

  // A resource inside another with no or an unknown resourceType: its own
  // comments and extra comma are reported (checkObject, parseResource),
  // nothing inside it.
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const unknownResources = '''{
  "resourceType" : "Patient",
  "contained" : [ {
    "resourceType" : "Bogus",
    // c5 in unknown contained
    "id" : "a"
    "x" : 1,
  }, {
    "id" : "nort"
    "y" : 2,
  } ],
  "gender" : [ "male", ],
  "active" : [ true ],
  "name" : [ { "given" : [ "a" "b", ] } ],
  "unknownArr" : [ 1, 2, ],
  "telecom" : [ { "value" : "1", "system" : "phone" } { "value" : "2", "system" : "phone" }, ]
}''';
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const unknownCommented = '''{
  "resourceType" : "Patient",
  "contained" : [
    // c4 before unknown contained
    { "resourceType" : "Bogus", "id" : "a" },
    {
      // c7 inside contained with unknown type
      "resourceType" : "Bogus2", "id" : "b" }
  ]
}''';

  test('a contained resource HL7 does not read', () async {
    expect(await writing(unknownResources), {
      (7, 'Patient.contained[0]', extraObject),
      (10, 'Patient.contained[1]', extraObject),
      (14, 'Patient.name[0].given', extraArray),
      (16, 'Patient.telecom', extraArray),
      (16, 'Patient.telecom[1]', 'A Comma is missing in the JSON'),
    });
    expect(await writing(unknownCommented), {
      (4, 'Patient.contained[0]', comment),
    });
  });

  // Words not in quotes: a name, at its object; a primitive's value, at
  // its owner by its JSON name; an array item, at its own position as
  // 'item'. An unknown property's value is not reported.
  // Starts on its first line, so its lines are the probe's.
  // ignore: leading_newlines_in_multiline_strings
  const quotes = '''{
  "resourceType" : "Patient",
  "id" : "p3",
  unknownName : "v",
  "other" : unknownValue,
  "extension" : [ { "url" : "http://example.org/x", "valueString" : abc } ],
  "name" : [ { "given" : [ "Sarah", Mary ], family : S } ],
  "active" : yes,
  "gender" : femalex
}''';

  test('names and values not in quotes', () async {
    String name(String n) =>
        "The JSON property '$n' has no quotes around the name of the "
        'property';
    String value(String n, String v) =>
        "The JSON property '$n' has no quotes around the value of the "
        "property '$v'";
    expect(await writing(quotes), {
      (4, 'Patient', name('unknownName')),
      (6, 'Patient.extension[0]', value('valueString', 'abc')),
      (8, 'Patient', value('active', 'yes')),
      (7, 'Patient.name[0]', name('family')),
      (7, 'Patient.name[0]', value('family', 'S')),
      (7, 'Patient.name[0].given[1]', value('item', 'Mary')),
      (9, 'Patient', value('gender', 'femalex')),
    });
  });
}
