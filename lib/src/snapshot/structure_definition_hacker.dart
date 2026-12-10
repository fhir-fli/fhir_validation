// A port of HL7's StructureDefinitionHacker (org.hl7.fhir.r5.conformance,
// read in hapifhir/org.hl7.fhir.core 89a4df6d,
// StructureDefinitionHacker.java): fixes to known problems in published
// StructureDefinitions, which HL7's R4 and R4B package loaders
// (R4ToRNLoader.loadResource, R4BToRNLoader) apply to every
// StructureDefinition they load, before PackageHackerR5. Among them: the
// vitalsigns profile's vs-1 rule, whose R4 expression fails on a Period.
import 'package:fhir_validation/src/snapshot/ed.dart';

const _vitalSigns = 'http://hl7.org/fhir/StructureDefinition/vitalsigns';
// the comment HL7 sets on ClinicalImpression.problem; its Java comment
// (StructureDefinitionHacker.java) gives the reason as a bidi problem
const _bidiComment =
    'e.g. The patient is a pregnant, has congestive heart failure, has an '
    'Adenocarcinoma, and is allergic to penicillin.';

List<Json> _elements(Json sd, String part) {
  final p = sd[part];
  if (p is! Json) return const [];
  final e = p['element'];
  return e is List ? e.whereType<Json>().toList() : const [];
}

// VersionUtilities.isR4Ver
bool _isR4Ver(String version) =>
    version.startsWith('4.0') ||
    version.startsWith('3.2') ||
    version.startsWith('3.3') ||
    version.startsWith('3.5');

/// HL7's fixSD: [sd], loaded from a package of FHIR [version], fixed in
/// place.
Json fixStructureDefinition(Json sd, String version) {
  final url = sd['url'];
  final r4 = _isR4Ver(version);
  final snapshot = _elements(sd, 'snapshot');
  final differential = _elements(sd, 'differential');
  if (r4 &&
      url == 'http://hl7.org/fhir/StructureDefinition/example-composition') {
    snapshot.forEach(_fixDocSecUrl);
    for (final ed in differential) {
      _fixDocSecUrl(ed);
      if (ed['path'] == 'ClinicalImpression.problem') {
        ed['comment'] = _bidiComment;
      }
    }
  }
  if (r4 &&
      url == 'http://hl7.org/fhir/StructureDefinition/ClinicalImpression') {
    for (final ed in [...snapshot, ...differential]) {
      if (ed['path'] == 'ClinicalImpression.problem') {
        ed['comment'] = _bidiComment;
      }
    }
  }
  if (r4 && url == 'http://hl7.org/fhir/StructureDefinition/Consent') {
    for (final ed in [...snapshot, ...differential]) {
      if (ed['path'] == 'Consent.identifier') {
        // getExampleFirstRep().getValueIdentifier(): made when absent
        final examples = listFor(ed, 'example');
        if (examples.isEmpty) examples.add(<String, dynamic>{});
        final example = examples.first as Json;
        final key = choiceKey(example, 'value');
        if (key != null && key != 'valueIdentifier') {
          throw StateError(
            'Type mismatch: the type Identifier was expected, but '
            '${key.substring(5)} was encountered',
          );
        }
        final id = (example['valueIdentifier'] ??= <String, dynamic>{}) as Json;
        id['system'] = 'http://acme.org/identifier/local/eCMS';
      }
    }
  }
  if (r4 &&
      url == 'http://hl7.org/fhir/StructureDefinition/ExplanationOfBenefit') {
    for (final ed in [...snapshot, ...differential]) {
      final b = ed['binding'];
      if (b is Json &&
          b['valueSet'] ==
              'http://terminology.hl7.org/CodeSystem/processpriority') {
        b['valueSet'] = 'http://hl7.org/fhir/ValueSet/process-priority';
      }
    }
  }
  if (url is String &&
      url.startsWith('http://hl7.org/fhir/uv/subscriptions-backport')) {
    [...differential, ...snapshot].forEach(_fixMarkdownR4BUrls);
  }
  final base = (sd['baseDefinition'] as String?)?.split('|').first;
  if (url == _vitalSigns || base == _vitalSigns) {
    for (final ed in [...differential, ...snapshot]) {
      for (final c in ed['constraint'] as List? ?? const []) {
        if (c is Json && c['key'] == 'vs-1') {
          c['expression'] =
              r'$this is dateTime implies $this.toString().length() >= 10';
        }
      }
    }
  }
  return sd;
}

void _fixMarkdownR4BUrls(Json ed) {
  for (final f in const ['definition', 'comment', 'requirements']) {
    final v = ed[f];
    if (v is String && v.isNotEmpty) {
      ed[f] = v.replaceAll(
        'http://hl7.org/fhir/R4B/',
        'http://hl7.org/fhir/R4/',
      );
    }
  }
}

void _fixDocSecUrl(Json ed) {
  for (final t in ed.types) {
    final l = t['profile'];
    if (l is List) {
      for (var i = 0; i < l.length; i++) {
        if (l[i] ==
            'http://hl7.org/fhir/StructureDefinition/document-section-library') {
          l[i] =
              'http://hl7.org/fhir/StructureDefinition/example-section-library';
        }
      }
    }
  }
}
