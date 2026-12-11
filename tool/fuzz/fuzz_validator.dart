// Mutation fuzzer for FhirValidationEngine.validateFhirString.
//
//   dart run tool/fuzz/fuzz_validator.dart <core package dir>
//       <seed resources dir> <out dir> [--seconds=N] [--seed=S]
//
// <core package dir>: a FHIR package's package/ folder whose definitions
// the validator looks things up in (hl7.fhir.r4b.core#4.3.0 for the R4B
// model used here). <seed resources dir>: JSON resources to mutate (HL7's
// examples, hl7.fhir.r4.examples#4.0.1/package). Each case takes a seed,
// applies one to four mutations, to the text or to the decoded JSON, and
// validates it.
//
// What counts as a finding:
// - threw: validateFhirString throwing anything (a validator reports bad
//   input as results; it never fails on it). Grouped by error type and
//   the first stack frame in this package; the first of each group kept.
// - slow: a case slower than --slow seconds (default 120; HL7's
//   validator_cli 7.0.10 took 32 s to validate one 7 MB mutated Bundle,
//   and this one 46 s, so time alone grows with size and only a stall is
//   a finding). The first of each seed file kept.
// - died: the process ended inside a case (out of memory, a stall the
//   outer `timeout` killed). <out>/current.json is the case being run,
//   written before it starts and removed when the run ends cleanly; a run
//   that finds one left behind records it as died before it starts.
//   tool/fuzz/fuzz.sh restarts the fuzzer until its time is up.
// Each finding is written as it is found: <out>/<kind>-<n>.json (the
// input) and .txt (the error and stack, or the time), with a line in
// <out>/findings.tsv. <out>/progress.tsv gets a line every 100 cases.
// Inputs are kept under 10 MB.
//
// Deterministic for a given --seed, run number (the count of runs already
// in <out>), seed directory and package.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_validation/fhir_validation.dart';

Future<void> main(List<String> argv) async {
  String? flag(String name) =>
      argv
          .where((a) => a.startsWith('--$name='))
          .map((a) => a.substring(name.length + 3))
          .firstOrNull;
  final args = [
    for (final a in argv)
      if (!a.startsWith('--')) a,
  ];
  if (args.length != 3) {
    stderr.writeln(
      'usage: fuzz_validator <core package dir> <seed resources dir> '
      '<out dir> [--seconds=N] [--seed=S] [--slow=S]',
    );
    exit(64);
  }
  final seconds = int.parse(flag('seconds') ?? '600');
  final slow = Duration(seconds: int.parse(flag('slow') ?? '120'));
  final out = Directory(args[2])..createSync(recursive: true);

  final cache = CanonicalResourceCache();
  for (final f in _jsonFiles(args[0])) {
    final j = _decode(f);
    if (j != null && j['url'] is String) cache.see(JsonNode.resource(j));
  }
  // A seed at or over the input cap could never be mutated: every case
  // made from it would be the seed itself (HL7's 20 MB
  // Bundle-dataelements.json was run unmutated 1 time in 7,144 cases).
  final seeds = [
    for (final f in _jsonFiles(args[1]))
      if (f.lengthSync() < _maxInput)
        if (_decode(f) case final Map<String, dynamic> j
            when j['resourceType'] is String)
          (f.uri.pathSegments.last, f.readAsStringSync()),
  ];
  stderr.writeln('${seeds.length} seeds');

  const engine = FhirValidationEngine(r4Validation);
  final findings = File('${out.path}/findings.tsv').openSync(
    mode: FileMode.append,
  );
  final progress = File('${out.path}/progress.tsv').openSync(
    mode: FileMode.append,
  );
  // Each run after the first goes on from another random seed, so a
  // restart after a died case does not make the same cases again.
  final run =
      File(
        '${out.path}/progress.tsv',
      ).readAsLinesSync().where((l) => l.startsWith('start\t')).length;
  progress
    ..writeStringSync('start\t$run\n')
    ..flushSync();
  final random = Random(int.parse(flag('seed') ?? '1') * 1000 + run);
  final current = File('${out.path}/current.json');
  final groups = <String>{
    for (final line in File('${out.path}/findings.tsv').readAsLinesSync())
      if (line.split('\t') case [_, _, _, _, final group]) group,
  };
  var kept = groups.length;
  if (current.existsSync()) {
    kept++;
    current.renameSync('${out.path}/died-$kept.json');
    findings
      ..writeStringSync('died-$kept\t\t\t\tdied $kept\n')
      ..flushSync();
  }
  final clock = Stopwatch()..start();
  var cases = 0;
  while (clock.elapsed.inSeconds < seconds) {
    final (seedName, seed) = seeds[random.nextInt(seeds.length)];
    final input = _mutate(seed, random);
    current.writeAsStringSync(input, flush: true);
    final timer = Stopwatch()..start();
    String? kind;
    String? detail;
    try {
      await engine.validateFhirString(
        structureToValidate: input,
        resourceCache: cache,
      );
    } on Object catch (e, st) {
      kind = 'threw';
      detail = '${e.runtimeType}: $e\n$st';
    }
    timer.stop();
    if (kind == null && timer.elapsed > slow) {
      kind = 'slow';
      detail = '${timer.elapsedMilliseconds} ms';
    }
    cases++;
    if (kind != null) {
      final group =
          kind == 'slow' ? 'slow $seedName' : '$kind ${_groupOf(detail!)}';
      if (groups.add(group)) {
        kept++;
        final name = '$kind-$kept';
        File('${out.path}/$name.json').writeAsStringSync(input, flush: true);
        File('${out.path}/$name.txt').writeAsStringSync(detail!, flush: true);
        findings
          ..writeStringSync(
            '$name\t$cases\t${timer.elapsedMilliseconds}\t${input.length}\t'
            '${group.replaceAll(RegExp(r'\s+'), ' ')}\n',
          )
          ..flushSync();
      }
    }
    if (cases % 100 == 0) {
      progress
        ..writeStringSync(
          '${clock.elapsed.inSeconds}\t$cases\t$kept\t${groups.length}\n',
        )
        ..flushSync();
    }
  }
  progress
    ..writeStringSync('done\t$cases\t$kept\t${groups.length}\n')
    ..flushSync();
  // A run with no cases (fuzz.sh's last, recording a died case) has none.
  if (current.existsSync()) current.deleteSync();
  findings.closeSync();
  progress.closeSync();
  exit(0);
}

/// The JSON files in [dir], by name, so a run does not depend on the
/// order the file system lists them in.
List<File> _jsonFiles(String dir) =>
    Directory(dir)
        .listSync()
        .whereType<File>()
        .where(
          (f) => f.path.endsWith('.json') && !f.path.endsWith('package.json'),
        )
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

Map<String, dynamic>? _decode(File f) {
  try {
    final j = jsonDecode(f.readAsStringSync());
    return j is Map<String, dynamic> ? j : null;
  } on FormatException {
    return null;
  }
}

/// The error's type and the first stack frame inside this package (or the
/// first frame), so one fault found many ways is kept once.
String _groupOf(String detail) {
  final lines = detail.split('\n');
  final head = lines.first;
  final type = head.split(':').first;
  final frame = lines.firstWhere(
    (l) => l.contains('package:fhir_validation/'),
    orElse: () => lines.length > 1 ? lines[1] : '',
  );
  final at = RegExp(r'\((package:[^)]*)\)').firstMatch(frame)?.group(1);
  return '$type ${at ?? frame.trim()}';
}

/// [seed] with one to four mutations.
String _mutate(String seed, Random random) {
  var text = seed;
  final count = 1 + random.nextInt(4);
  for (var i = 0; i < count; i++) {
    try {
      final next =
          random.nextInt(3) == 0
              ? _mutateText(text, random)
              : _mutateJson(text, random);
      if (next.length < _maxInput) text = next;
      // The fuzzer's own encoder overflowing on nesting it built is
      // expected: keep the text as it was before this mutation.
      // ignore: avoid_catching_errors
    } on StackOverflowError {
      // (kept as it was)
    }
  }
  return text;
}

String _mutateText(String text, Random random) {
  if (text.isEmpty) return '{';
  final at = random.nextInt(text.length);
  switch (random.nextInt(5)) {
    case 0: // truncate
      return text.substring(0, at);
    case 1: // replace one character
      return text.replaceRange(at, at + 1, _oddChar(random));
    case 2: // insert one
      return text.replaceRange(at, at, _oddChar(random));
    case 3: // delete a run
      return text.replaceRange(
        at,
        min(text.length, at + random.nextInt(40)),
        '',
      );
    default: // duplicate a run
      final end = min(text.length, at + random.nextInt(200));
      return text.replaceRange(end, end, text.substring(at, end));
  }
}

const _chars = [
  '{',
  '}',
  '[',
  ']',
  '"',
  ',',
  ':',
  r'\',
  '0',
  '-',
  'e',
  '.',
  ' ',
  '\n',
  'null',
  'true',
  '\u0000',
  ' ',
  '﻿',
  '\uD800',
  '😀',
  'é',
];

String _oddChar(Random random) => _chars[random.nextInt(_chars.length)];

String _mutateJson(String text, Random random) {
  Object? root;
  try {
    root = jsonDecode(text);
  } on FormatException {
    return _mutateText(text, random);
  }
  final places = <(Object, Object)>[]; // (container, key or index)
  void collect(Object? node) {
    if (node is Map<String, dynamic>) {
      for (final k in node.keys.toList()) {
        places.add((node, k));
        collect(node[k]);
      }
    } else if (node is List<dynamic>) {
      for (var i = 0; i < node.length; i++) {
        places.add((node, i));
        collect(node[i]);
      }
    }
  }

  collect(root);
  if (places.isEmpty) return _mutateText(text, random);
  final (container, key) = places[random.nextInt(places.length)];
  void set(Object? value) {
    if (container is Map<String, dynamic>) {
      container[key as String] = value;
    } else if (container is List<dynamic>) {
      container[key as int] = value;
    }
  }

  switch (random.nextInt(9)) {
    case 0: // remove
      if (container is Map<String, dynamic>) {
        container.remove(key);
      } else if (container is List<dynamic>) {
        container.removeAt(key as int);
      }
    case 1: // another JSON type
      set(_oddValue(random));
    case 2: // rename a key
      if (container is Map<String, dynamic>) {
        final value = container.remove(key);
        container[_oddKey(random, key as String)] = value;
      }
    case 3: // a value deep inside nesting
      var deep = _oddValue(random);
      // Either side of HL7's MAX_JSON_DEPTH of 500, and far past it.
      final depth = const [50, 495, 505, 1500][random.nextInt(4)];
      for (var i = 0; i < depth; i++) {
        deep = random.nextBool() ? [deep] : {'extension': deep};
      }
      set(deep);
    case 4: // a list where one value was, or the reverse
      final value =
          container is Map<String, dynamic>
              ? container[key as String]
              : (container as List<dynamic>)[key as int];
      set(value is List<dynamic> && value.isNotEmpty ? value.first : [value]);
    case 5: // another resource type
      if (root is Map<String, dynamic>) {
        root['resourceType'] =
            _resourceTypes[random.nextInt(
              _resourceTypes.length,
            )];
      }
    case 6: // a primitive's _partner
      if (container is Map<String, dynamic>) {
        container['_$key'] = _oddValue(random);
      }
    case 7: // a long list
      // Its value short: 5,000 copies of a 100,000-character string would
      // be built before the size cap could refuse them.
      final value = _oddValue(random);
      set(
        List<Object?>.filled(
          2000 + random.nextInt(3000),
          value is String && value.length > 100
              ? value.substring(0, 100)
              : value,
        ),
      );
    default: // the resource held inside itself
      if (root is Map<String, dynamic>) {
        set(jsonDecode(_encode(root)));
      }
  }
  return _encode(root);
}

/// [json] as text. A number past a double's range (1e999 made by a text
/// mutation) decodes to infinity, which JSON cannot hold: written as the
/// largest double of its sign instead.
String _encode(Object? json) => JsonEncoder(
  (o) =>
      o is double ? (o.isNegative ? -double.maxFinite : double.maxFinite) : o,
).convert(json);

const _resourceTypes = [
  'Patient',
  'Observation',
  'Bundle',
  'Parameters',
  'Questionnaire',
  'QuestionnaireResponse',
  'StructureDefinition',
  'ValueSet',
  'CodeSystem',
  'NotAResource',
  '',
  'Resource',
  'DomainResource',
  'Element',
  'Extension',
  'Binary',
  'MedicationRequest',
  'Composition',
];

Object? _oddValue(Random random) {
  switch (random.nextInt(14)) {
    case 0:
      return null;
    case 1:
      return true;
    case 2:
      return 0;
    case 3:
      return -1;
    case 4:
      return 1e308;
    case 5:
      return 9223372036854775807;
    case 6:
      return 0.1;
    case 7:
      return '';
    case 8:
      return ' ';
    case 9:
      return 'x' * (1 + random.nextInt(100000));
    case 10:
      return '\u0000\uD800😀';
    case 11:
      return <Object?>[];
    case 12:
      return <String, Object?>{};
    default:
      return {'resourceType': 'Patient', 'id': r'$'};
  }
}

String _oddKey(Random random, String key) {
  switch (random.nextInt(6)) {
    case 0:
      return '';
    case 1:
      return '_';
    case 2:
      return '$key[x]';
    case 3:
      return '$key.$key';
    case 4:
      return key.toUpperCase();
    default:
      return 'value${String.fromCharCode(65 + random.nextInt(26))}';
  }
}

/// The largest input made, in characters.
const int _maxInput = 10 * 1024 * 1024;
