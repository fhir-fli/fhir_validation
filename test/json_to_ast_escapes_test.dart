import 'dart:convert';

import 'package:fhir_validation/fhir_validation.dart';
import 'package:test/test.dart';

/// RFC 8259 section 7: an escape in a JSON string stands for the character
/// it names. The parser wrote the escape's letter instead: `\n` became
/// "n" and `é` became "00e9", so every narrative line break and every
/// escaped character reached the checks as other text (found when a form
/// feed in a string, which jsonEncode writes as `\f`, passed the string
/// regex as the letter f).
void main() {
  String parsed(String value) {
    final node = parse(
      jsonEncode({'resourceType': 'Patient', 'id': value}),
      Settings(),
      'Patient',
    );
    final property = (node as ObjectNode).children.firstWhere(
      (p) => p.key?.value == 'id',
    );
    return (property.value! as LiteralNode).value! as String;
  }

  for (final value in [
    'line\nbreak',
    'tab\there',
    'cr\rlf',
    'feed\x0Cform',
    'back\x08space',
    r'quote " and \ backslash / slash',
    'café',
    'control \u0001',
    'emoji \u{1F600}',
  ]) {
    test('${jsonEncode(value)} is read back as written', () {
      expect(parsed(value), value);
    });
  }

  test('escapes jsonEncode leaves alone are decoded too', () {
    final node = parse(
      r'{"resourceType": "Patient", "id": "aé\/\nb"}',
      Settings(),
      'Patient',
    );
    final property = (node as ObjectNode).children.firstWhere(
      (p) => p.key?.value == 'id',
    );
    expect((property.value! as LiteralNode).value, 'aé/\nb');
  });
}
