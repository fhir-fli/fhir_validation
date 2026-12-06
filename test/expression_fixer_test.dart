import 'package:fhir_validation/src/validation/expression_fixer.dart';
import 'package:test/test.dart';

/// expression_fixer.dart is generated from HL7's
/// FHIRPathExpressionFixer.java (hapifhir/org.hl7.fhir.core master
/// f6d3c306, fetched 2026-12-06). These check the port against that
/// source's own lines.
void main() {
  // ref-1 as R4B publishes it (StructureDefinition-Reference.json,
  // hl7.fhir.r4b.core#4.3.0, read 2026-12-06), and the Java's R5 branch,
  // which is the text it matches.
  const ref1 =
      "reference.startsWith('#').not() or "
      "(reference.substring(1).trace('url') in "
      "%rootResource.contained.id.trace('ids')) or "
      "(reference='#' and %rootResource!=%resource)";

  test('ref-1 holds where there is no reference to check', () {
    // Java: return "reference.exists() implies ("+expr+")";
    expect(
      fixedExpression(ref1, 'ref-1', '4.3.0'),
      'reference.exists() implies ($ref1)',
    );
  });

  test('dom-6 asks for narrative on the resource itself only', () {
    expect(
      fixedExpression('text.`div`.exists()', 'dom-6', '4.3.0'),
      r'(%rootResource != $this) or text.`div`.exists()',
    );
  });

  test('a rule for one version is not applied to another', () {
    // opd-3: one replacement for R5, another for R4 and R4B, none for R6.
    const published = 'anything';
    expect(
      fixedExpression(published, 'opd-3', '5.0.0'),
      contains('all-resource-types'),
    );
    expect(
      fixedExpression(published, 'opd-3', '4.3.0'),
      contains("ValueSet/resource-types'"),
    );
    expect(fixedExpression(published, 'opd-3', '6.0.0'), published);
  });

  test('eld-19 keeps every backslash the Java string holds', () {
    // The Java literal "path.matches('^[^\\\\s..." is the string
    // path.matches('^[^\\s...: two backslashes, which FHIRPath reads as
    // one, so the regular expression sees \s.
    final fixed = fixedExpression('x', 'eld-19', '4.3.0');
    expect(fixed, startsWith(r"path.matches('^[^\\s\\.,:;\\\'"));
  });

  test('an expression with no rule is evaluated as published', () {
    expect(fixedExpression('code.exists()', 'obs-0', '4.3.0'), 'code.exists()');
  });
}
