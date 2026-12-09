// Times validation of each named example, written as it goes.
//
//   dart run tool/time_examples.dart <out.tsv> <package dir>... -- <file>...
//
// Loads the packages' StructureDefinitions, ValueSets and CodeSystems once
// (timed), then validates each file three times: the first run of a file
// pays for looking up the definitions it needs; the later runs show the
// cost once those are cached. Each line: file, bytes, ms run 1, 2, 3,
// errors. R4B only (the r4Validation model).
import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';

Future<void> main(List<String> args) async {
  final split = args.indexOf('--');
  if (args.length < 3 || split < 2) {
    stderr.writeln('usage: time_examples <out> <package>... -- <file>...');
    exit(64);
  }
  final out = File(args[0]).openWrite();
  final load = Stopwatch()..start();
  final cache = CanonicalResourceCache();
  var loaded = 0;
  for (final f
      in [
        for (final dir in args.sublist(1, split)) ...Directory(dir).listSync(),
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
  out.writeln('#load\t$loaded definitions\t${load.elapsedMilliseconds} ms');
  await out.flush();
  const engine = FhirValidationEngine(r4Validation);
  for (final path in args.sublist(split + 1)) {
    final file = File(path);
    final text = file.readAsStringSync();
    final times = <int>[];
    var errors = 0;
    for (var run = 0; run < 3; run++) {
      final watch = Stopwatch()..start();
      final r = await engine.validateFhirString(
        structureToValidate: text,
        resourceCache: cache,
      );
      times.add(watch.elapsedMilliseconds);
      errors = (r.toJson()['error'] as List).length;
    }
    out.writeln(
      '${file.uri.pathSegments.last}\t${text.length}\t${times.join('\t')}'
      '\t$errors',
    );
    await out.flush();
  }
  await out.close();
}
