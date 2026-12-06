// Validates every example of a FHIR package against that package's own
// definitions, one line per example, written as it goes.
//
//   dart run tool/validate_examples.dart <package dir> <examples dir> <out>
//
// <package dir> is an unpacked NPM package (its StructureDefinitions,
// ValueSets and CodeSystems are loaded); <examples dir> holds one JSON
// resource per file. Each output line: file, number of errors, the errors.
// Run it before and after a change to see what the change did to examples
// HL7 published as valid. R4B only (the r4Validation model).
import 'dart:convert';
import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';

Future<void> main(List<String> args) async {
  if (args.length != 3) {
    stderr.writeln('usage: validate_examples <package> <examples> <out>');
    exit(64);
  }
  final cache = CanonicalResourceCache();
  var loaded = 0;
  for (final f in Directory(args[0]).listSync().whereType<File>()) {
    if (!f.path.endsWith('.json')) continue;
    final Object? json;
    try {
      json = jsonDecode(f.readAsStringSync());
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

  final out = File(args[2]).openWrite();
  final files =
      Directory(args[1])
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.json'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  const engine = FhirValidationEngine(r4Validation);
  for (final f in files) {
    final name = f.uri.pathSegments.last;
    String line;
    try {
      final json = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      final r = await engine.validateFhirMap(
        structureToValidate: json,
        resourceCache: cache,
      );
      final errors = [
        for (final d in r.toJson()['error'] as List<ValidationDiagnostics>)
          '${d.path}: ${d.diagnostics}'.replaceAll(RegExp(r'\s+'), ' '),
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
