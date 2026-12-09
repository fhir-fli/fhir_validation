// Validates every example of a FHIR package against that package's own
// definitions, one line per example, written as it goes.
//
//   dart run tool/validate_examples.dart <examples dir> <out> <package dir>...
//
// Each <package dir> is an unpacked NPM package (its StructureDefinitions,
// ValueSets and CodeSystems are loaded). Load what HL7's validator loads
// for R4B (ValidationEngine.loadTx and loadExt, hapifhir/org.hl7.fhir.core):
// hl7.fhir.r4b.core, hl7.terminology.r4 and hl7.fhir.uv.extensions.r4.
// <examples dir> holds one JSON resource per file. Each output line:
// file, number of errors, the errors. With VALIDATE_WARNINGS=1 in the
// environment, warnings are listed too, each led by "warning:" (an
// extensible binding reports as a warning, so only this shows it).
// Run it before and after a change to see what the change did to examples
// HL7 published as valid. R4B only (the r4Validation model).
import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';

Future<void> main(List<String> args) async {
  if (args.length < 3) {
    stderr.writeln('usage: validate_examples <examples> <out> <package>...');
    exit(64);
  }
  final cache = CanonicalResourceCache();
  var loaded = 0;
  for (final f
      in [
        for (final dir in args.skip(2)) ...Directory(dir).listSync(),
      ].whereType<File>()) {
    if (!f.path.endsWith('.json')) continue;
    final Object? json;
    try {
      // Decimals keep their written text (fhir_node's fhirJsonDecode).
      json = fhirJsonDecode(f.readAsStringSync());
    } on FormatException {
      continue;
    }
    if (json is! Map<String, dynamic>) continue;
    if (const {
      'StructureDefinition',
      'ValueSet',
      'CodeSystem',
    }.contains(json['resourceType'])) {
      cache.see(JsonNode.resource(json));
      loaded++;
    }
  }
  stderr.writeln('definitions loaded: $loaded');

  final out = File(args[1]).openWrite();
  final files =
      Directory(args[0])
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.json'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  const engine = FhirValidationEngine(r4Validation);
  final withWarnings = Platform.environment['VALIDATE_WARNINGS'] == '1';
  for (final f in files) {
    final name = f.uri.pathSegments.last;
    String line;
    try {
      // The file's own text, so a decimal is checked as written.
      final r = await engine.validateFhirString(
        structureToValidate: f.readAsStringSync(),
        resourceCache: cache,
      );
      final errors = [
        for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
          '${d.path}: ${d.diagnostics}'.replaceAll(RegExp(r'\s+'), ' '),
        if (withWarnings)
          for (final d in r.toJson()['warning'] as List<ValidationDiagnostics>)
            'warning: ${d.path}: ${d.diagnostics}'.replaceAll(
              RegExp(r'\s+'),
              ' ',
            ),
      ];
      line = '$name\t${errors.length}\t${errors.join(' | ')}';
    } on Object catch (e) {
      line = '$name\tTHROW\t${'$e'.replaceAll(RegExp(r'\s+'), ' ')}';
    }
    out.writeln(line);
    await out.flush();
  }
  await out.close();
}
