// Runs HL7's validator test suite (https://github.com/FHIR/fhir-test-cases,
// folder validator/) through this validator and writes one line per
// validation step, as it goes.
//
//   dart run tool/hl7_test_cases/run_suite.dart <validator dir> <out.tsv>
//       [test name pattern] [--snapshots=<dir>] [--converted=<dir>]
//
// --converted=<dir>: where convert_xml.py put the JSON of the XML files
// tests load as definitions, <dir>/<FHIR version>/<file>.json. Without
// it an XML supporting or profile file is not read.
//
// --snapshots=<dir>: each StructureDefinition a test's own files give
// without a snapshot is written to <dir> as the validator read it, its
// snapshot generated (or not, when generation failed), with a line in
// <dir>/index.tsv naming the test's FHIR version, packages and files (and
// why generation failed, when it did), for
// tool/hl7_test_cases/snapshot_crosscheck.sh to have HL7's validator
// generate the same snapshots.
//
// <validator dir> is the suite's validator/ folder (manifest.json,
// outcomes/java). Packages come from ~/.fhir/packages (the FHIR package
// cache); one that is not there is fetched from packages.fhir.org into it.
//
// Runs: suite commit 876e36e0 (2026-12-08). Before snapshot generation:
// run-876e36e.tsv, counts in summary-876e36e.txt (summarize.py). With
// it (2026-12-09): run-876e36e-snapshots.tsv, summary-876e36e-snapshots.txt,
// and each generated snapshot against HL7's validator 7.0.10 in
// snapshots-876e36e-vs-hl7-7.0.10.tsv (snapshot_crosscheck.sh). With
// "examples", "supporting5" and the XML files read (2026-12-10, run with
// --converted): run-876e36e-converted.tsv, summary-876e36e-converted.txt.
//
// What the suite asks (its readme.md): "the validators should agree about
// what is and isn't valid"; messages and counts may differ. So each line
// gives HL7's verdict (its expected outcome holds an error or fatal issue)
// beside ours, the error counts, and how many of HL7's error lines we
// also report an error on. Its manifest's documentation lists every test
// property; the ones this runner does not act on are listed per line.
//
// Run: tests whose file is JSON, for FHIR 4.0 (R4 definitions through the
// R4B model: there is no R4 model in the family), 4.3 and 5.0; the base
// step and the profile step. Not run, with the reason on the line: other
// file formats, other versions, logical-model and matchetype steps.
import 'dart:convert';
import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_r5_validation/fhir_r5_validation.dart' show r5Validation;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:fhir_validation/src/snapshot/snapshot_cache.dart';

final String _home = Platform.environment['HOME']!;
final _packages = '$_home/.fhir/packages';

/// Where a test's own .tgz packages are unpacked.
final _work = '$_home/.fhir/test-cases/work';

/// The definitions HL7's runner loads for each version: the core package
/// (ValidationTests.getValidationEngine) and the terminology and
/// extensions versions the manifest's `versions` names, in the version's
/// flavour (ValidationEngine loadTx / loadExt).
Map<String, List<String>> _basePackages(Map<String, dynamic> versions) {
  final tho = versions['terminology'] as String;
  final ext = versions['extensions'] as String;
  return {
    '4.0': [
      'hl7.fhir.r4.core#4.0.1',
      'hl7.terminology.r4#$tho',
      'hl7.fhir.uv.extensions.r4#$ext',
    ],
    '4.3': [
      'hl7.fhir.r4b.core#4.3.0',
      'hl7.terminology.r4#$tho',
      'hl7.fhir.uv.extensions.r4#$ext',
    ],
    '5.0': [
      'hl7.fhir.r5.core#5.0.0',
      'hl7.terminology.r5#$tho',
      'hl7.fhir.uv.extensions.r5#$ext',
    ],
  };
}

final Map<String, ValidationModel<FhirNode>> _models = {
  '4.0': r4Validation,
  '4.3': r4Validation,
  '5.0': r5Validation,
};

const _releaseOf = {'4.0': 'R4', '4.3': 'R4B', '5.0': 'R5'};

/// The FHIR version HL7 reads a test's files in, as convert_xml.py names
/// its folders.
const _fhirVersions = {'4.0': '4.0.1', '4.3': '4.3.0', '5.0': '5.0.0'};

/// Test properties this runner acts on; any other is listed on the line.
const _handled = {
  'name',
  'file',
  'package-map',
  'java',
  'description',
  'explanation',
  'documentation',
  'note',
  'comment',
  'tags',
  'firely-sdk-current',
  'firely-sdk-wip',
  'brianpos',
  'supporting',
  'supporting5',
  'examples',
  'profiles',
  'packages',
  'profile',
  'use-test',
  'debug',
  'txLog',
  'crumb-trail',
};

/// The core packages: never loaded as a test package's dependency (the
/// version's own core is already there).
bool _isCore(String id) => RegExp(r'^hl7\.fhir\.r\d+b?\.core$').hasMatch(id);

/// A cache over a version's base definitions, with a test's own on top.
class _Overlay extends ResourceCache {
  _Overlay(this.base);
  final CanonicalResourceCache base;
  final local = CanonicalResourceCache();

  @override
  Future<FhirNode?> getCanonicalResource(String url, [String? version]) async =>
      await local.getCanonicalResource(url, version) ??
      await base.getCanonicalResource(url, version);

  @override
  Future<void> saveCanonicalResource(FhirNode resource) async =>
      local.see(resource);

  @override
  Future<FhirNode?> getStructureDefinition(String url) async =>
      await local.getStructureDefinition(url) ??
      await base.getStructureDefinition(url);

  @override
  Future<List<FhirNode>> getStructureDefinitions() async => [
    ...await local.getStructureDefinitions(),
    ...await base.getStructureDefinitions(),
  ];

  @override
  Future<FhirNode?> getCodeSystem(String url, [String? version]) async =>
      await local.getCodeSystem(url, version) ??
      await base.getCodeSystem(url, version);

  @override
  Future<List<String>> getResourceNames() async =>
      {
        ...await local.getResourceNames(),
        ...await base.getResourceNames(),
      }.toList();
}

/// Canonical resources a package directory holds.
Iterable<Map<String, dynamic>> _canonicalsIn(Directory dir) sync* {
  if (!dir.existsSync()) return;
  for (final f in dir.listSync().whereType<File>()) {
    // Skip "._" files: macOS metadata some packages carry.
    if (!f.path.endsWith('.json') || f.uri.pathSegments.last.startsWith('._')) {
      continue;
    }
    final Object? json;
    try {
      json = fhirJsonDecode(f.readAsStringSync());
    } on FormatException {
      continue;
    } on FileSystemException {
      continue;
    }
    if (json is Map<String, dynamic> &&
        json['resourceType'] is String &&
        json['url'] is String) {
      yield json;
    }
  }
}

/// The unpacked package [idAndVersion] (fetched into the package cache when
/// absent), or null when it cannot be had.
Future<Directory?> _package(String idAndVersion, String validatorDir) async {
  if (idAndVersion.endsWith('.tgz')) {
    final tgz = File('$validatorDir/$idAndVersion');
    if (!tgz.existsSync()) return null;
    final dir = Directory(
      '$_work/${idAndVersion.replaceAll('/', '_')}',
    );
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
      final r = await Process.run('tar', ['-xzf', tgz.path, '-C', dir.path]);
      if (r.exitCode != 0) return null;
    }
    return Directory('${dir.path}/package');
  }
  var key = idAndVersion;
  if (!key.contains('#')) {
    // No version: the newest the cache holds, else the registry's latest.
    final held =
        Directory(_packages)
            .listSync()
            .map((d) => d.uri.pathSegments.where((s) => s.isNotEmpty).last)
            .where((n) => n.startsWith('$key#'))
            .toList()
          ..sort();
    if (held.isNotEmpty) {
      key = held.last;
    } else {
      key = '$key#latest';
    }
  }
  final dir = Directory('$_packages/$key/package');
  if (dir.existsSync()) return dir;
  final id = key.substring(0, key.indexOf('#'));
  final version = key.substring(key.indexOf('#') + 1);
  final client = HttpClient();
  try {
    final req = await client.getUrl(
      Uri.parse('https://packages.fhir.org/$id/$version'),
    );
    final res = await req.close();
    if (res.statusCode != 200) return null;
    Directory(_work).createSync(recursive: true);
    final tgz = File('$_work/$key.tgz');
    await res.pipe(tgz.openWrite());
    final target = Directory('$_packages/$key')..createSync(recursive: true);
    final r = await Process.run('tar', ['-xzf', tgz.path, '-C', target.path]);
    if (r.exitCode != 0) return null;
    return dir;
  } on Object {
    return null;
  } finally {
    client.close();
  }
}

/// Each package read once per run: its canonical resources and its
/// dependencies; null when it cannot be had.
final Map<
  String,
  ({List<Map<String, dynamic>> canonicals, List<String> dependencies})?
>
_read = {};

/// Loads [idAndVersion] and its dependencies (not the core) into [cache].
/// Returns the ones that could not be had. A dependency named in the
/// test's [packageMap] ("package-map": id#version -> a .tgz in the suite)
/// is read from that file, as HL7's test runner reads it
/// (ValidationTests.fetchByPackage).
Future<List<String>> _loadPackage(
  String idAndVersion,
  String validatorDir,
  void Function(Map<String, dynamic>) see, {
  Map<String, String> packageMap = const {},
  Set<String>? done,
}) async {
  final seen = done ?? <String>{};
  if (!seen.add(idAndVersion)) return const [];
  final mapped = packageMap[idAndVersion];
  if (mapped != null && mapped != idAndVersion) {
    return _loadPackage(
      mapped,
      validatorDir,
      see,
      packageMap: packageMap,
      done: seen,
    );
  }
  final read =
      _read[idAndVersion] ??= await () async {
        final dir = await _package(idAndVersion, validatorDir);
        if (dir == null) return null;
        final manifest = File('${dir.path}/package.json');
        final deps =
            manifest.existsSync()
                ? (jsonDecode(manifest.readAsStringSync())
                            as Map<String, dynamic>)['dependencies']
                        as Map<String, dynamic>? ??
                    const <String, dynamic>{}
                : const <String, dynamic>{};
        return (
          canonicals: _canonicalsIn(dir).toList(),
          dependencies: [
            for (final MapEntry(:key, :value) in deps.entries)
              if (!_isCore(key)) '$key#$value',
          ],
        );
      }();
  if (read == null) return [idAndVersion];
  read.canonicals.forEach(see);
  return [
    for (final d in read.dependencies)
      ...await _loadPackage(
        d,
        validatorDir,
        see,
        packageMap: packageMap,
        done: seen,
      ),
  ];
}

/// A test's supporting or profile file, read as JSON; an XML one from
/// its JSON in [converted] for [fhirVersion] (convert_xml.py), null when
/// that is not there or for another format.
Map<String, dynamic>? _readJson(
  String dir,
  String name,
  String fhirVersion,
  String? converted,
) {
  final path =
      name.endsWith('.xml') && converted != null
          ? '$converted/$fhirVersion/$name.json'
          : '$dir/$name';
  if (!path.endsWith('.json')) return null;
  final f = File(path);
  if (!f.existsSync()) return null;
  final json = fhirJsonDecode(f.readAsStringSync());
  return json is Map<String, dynamic> ? json : null;
}

/// Every canonical resource in [resource], contained ones and a Bundle's
/// entries included.
Iterable<Map<String, dynamic>> _canonicalsOf(
  Map<String, dynamic> resource,
) sync* {
  if (resource['resourceType'] is String && resource['url'] is String) {
    yield resource;
  }
  for (final c in resource['contained'] as List<dynamic>? ?? const []) {
    if (c is Map<String, dynamic>) yield* _canonicalsOf(c);
  }
  for (final e in resource['entry'] as List<dynamic>? ?? const []) {
    final r = e is Map<String, dynamic> ? e['resource'] : null;
    if (r is Map<String, dynamic>) yield* _canonicalsOf(r);
  }
}

String _flat(Object? s) => '$s'.replaceAll(RegExp(r'\s+'), ' ');

/// HL7's expected issues: severity, "[line,col]", message, and whether a
/// terminology server raised it (the issue-server extension).
List<({String severity, int? line, String text, bool tx})> _expected(File f) {
  final oo = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
  return [
    for (final i in oo['issue'] as List<dynamic>? ?? const [])
      if (i is Map<String, dynamic>)
        (
          severity: i['severity'] as String,
          line: int.tryParse(
            RegExp(r'^\[(\d+),').firstMatch('${i['diagnostics']}')?[1] ?? '',
          ),
          text: _flat(
            (i['details'] as Map<String, dynamic>?)?['text'] ?? '',
          ),
          tx: '${i['extension']}'.contains('operationoutcome-issue-server'),
        ),
  ];
}

bool _isError(String severity) => severity == 'error' || severity == 'fatal';

Future<void> main(List<String> argv) async {
  const dumpFlag = '--snapshots=';
  const convertedFlag = '--converted=';
  String? flag(String name) =>
      argv
          .where((a) => a.startsWith(name))
          .map((a) => a.substring(name.length))
          .firstOrNull;
  final dumpDir = flag(dumpFlag);
  final converted = flag(convertedFlag);
  final args = [
    for (final a in argv)
      if (!a.startsWith(dumpFlag) && !a.startsWith(convertedFlag)) a,
  ];
  if (args.length < 2 || args.length > 3) {
    stderr.writeln(
      'usage: run_suite <validator dir> <out.tsv> [name pattern] '
      '[--snapshots=<dir>] [--converted=<dir>]',
    );
    exit(64);
  }
  final dumpIndex =
      dumpDir == null
          ? null
          : (File('$dumpDir/index.tsv')
            ..createSync(recursive: true)).openWrite();
  final dir = args[0];
  final only = args.length > 2 ? RegExp(args[2]) : null;
  final manifest =
      jsonDecode(File('$dir/manifest.json').readAsStringSync())
          as Map<String, dynamic>;
  final bases = _basePackages(manifest['versions'] as Map<String, dynamic>);
  final caches = <String, CanonicalResourceCache>{};
  final out =
      File(args[1]).openWrite()..writeln(
        [
          'version',
          'suite',
          'name',
          'step',
          'status',
          'hl7_valid',
          'our_valid',
          'hl7_errors',
          'our_errors',
          'hl7_error_lines_we_flag',
          'hl7_tx_errors',
          'not_acted_on',
          'hl7_messages',
          'our_messages',
        ].join('\t'),
      );
  await out.flush();

  Future<void> line(List<Object?> fields) async {
    out.writeln(fields.map(_flat).join('\t'));
    await out.flush();
  }

  for (final suite
      in (manifest['suites'] as List<dynamic>).cast<Map<String, dynamic>>()) {
    for (final sub
        in (suite['suites'] as List<dynamic>).cast<Map<String, dynamic>>()) {
      final version = sub['version'] as String;
      for (final test
          in (sub['tests'] as List<dynamic>).cast<Map<String, dynamic>>()) {
        final name = test['name'] as String;
        if (only != null && !only.hasMatch(name)) continue;
        final file = test['file'] as String;
        final id = suite['name'];
        Future<void> skip(String step, String why) =>
            line([version, id, name, step, 'not run: $why']);
        if (test['use-test'] == false) {
          await skip('base', 'use-test false');
          continue;
        }
        if (!_models.containsKey(version)) {
          await skip('base', 'FHIR $version (no model)');
          continue;
        }
        if (!file.endsWith('.json')) {
          await skip('base', 'format ${file.split('.').last}');
          continue;
        }
        if (test.containsKey('logical')) {
          await skip('logical', 'logical-model step');
          continue;
        }

        final clock = Stopwatch()..start();
        try {
          final base =
              caches[version] ??= await () async {
                final c = CanonicalResourceCache();
                for (final p in bases[version]!) {
                  final missing = await _loadPackage(p, dir, (j) {
                    c.see(JsonNode.resource(j));
                  });
                  if (missing.isNotEmpty) {
                    stderr.writeln('base package missing: $missing');
                  }
                }
                return c;
              }();
          final cache = _Overlay(base);
          final notes = <String>[
            for (final k in test.keys)
              if (!_handled.contains(k)) k,
          ];
          void seeAll(Map<String, dynamic> j) {
            for (final c in _canonicalsOf(j)) {
              cache.local.see(JsonNode.resource(c));
            }
          }

          // the test's own files and packages, and the definitions in its
          // files held without a snapshot, for --snapshots
          final ownFiles = <String>[];
          final ownPackages = <String>[...bases[version]!];
          final noSnapshot = <String>{};
          void noteOwn(String file, Map<String, dynamic> j) {
            ownFiles.add(file);
            for (final c in _canonicalsOf(j)) {
              if (c['resourceType'] == 'StructureDefinition' &&
                  (c['snapshot'] as Map<String, dynamic>?)?['element'] ==
                      null) {
                noSnapshot.add(c['url'] as String);
              }
            }
          }

          // A test reads supporting, supporting5, profiles and packages;
          // its profile step only supporting and packages
          // (ValidationTests.java).
          Future<void> load(
            Map<String, dynamic> from, {
            bool profileStep = false,
          }) async {
            for (final p
                in (from['packages'] as List<dynamic>? ?? const [])
                    .cast<String>()) {
              ownPackages.add(p);
              final missing = await _loadPackage(
                p,
                dir,
                seeAll,
                packageMap: {
                  for (final MapEntry(:key, :value)
                      in (test['package-map'] as Map<String, dynamic>? ??
                              const {})
                          .entries)
                    key: value as String,
                },
              );
              notes.addAll([for (final m in missing) 'package missing $m']);
            }
            // HL7 reads "supporting5" files as FHIR 5.0.0, the others in
            // the test's version (ValidationTests.java).
            for (final (s, v) in [
              for (final f in [
                ...(from['supporting'] as List<dynamic>? ?? const []),
                if (!profileStep)
                  ...(from['profiles'] as List<dynamic>? ?? const []),
              ])
                (f as String, _fhirVersions[version]!),
              if (!profileStep)
                for (final f
                    in from['supporting5'] as List<dynamic>? ?? const [])
                  (f as String, '5.0.0'),
            ]) {
              final j = _readJson(dir, s, v, converted);
              if (j == null) {
                notes.add('supporting not read $s');
              } else {
                seeAll(j);
                noteOwn(s, j);
              }
            }
          }

          await load(test);
          final text = File('$dir/$file').readAsStringSync();
          stderr.writeln(
            '$version $name: set up ${clock.elapsedMilliseconds} ms',
          );
          clock.reset();
          // HL7's runner allows examples unless the test says not, and
          // comments when the test says so (ValidationTests.java:
          // setAllowExamples, setAllowComments); it checks held resources
          // as the test's validateContains says (policyForContained).
          final engine = FhirValidationEngine(
            _models[version]!,
            allowExamples: test['examples'] as bool? ?? true,
            allowComments: test['allow-comments'] as bool? ?? false,
            validateContains: switch (test['validateContains']) {
              'IGNORE' => ContainedPolicy.ignore,
              'CHECK_TYPE' => ContainedPolicy.checkType,
              _ => ContainedPolicy.checkValid,
            },
          );
          final release = _releaseOf[version]!;

          Future<void> step(
            String stepName,
            FhirNode? profile,
            Object? java,
          ) async {
            final expectedFile = File(
              '$dir/outcomes/java/$release.${name.replaceAll('/', '-')}'
              '-$stepName.json',
            );
            if (java == null || !expectedFile.existsSync()) {
              await skip(stepName, 'no java outcome');
              return;
            }
            final expected = _expected(expectedFile);
            final hl7Errors = [
              for (final e in expected)
                if (_isError(e.severity)) e,
            ];
            List<ValidationDiagnostics> ours;
            String status;
            try {
              final r = await engine.validateFhirString(
                structureToValidate: text,
                resourceCache: cache,
                structureDefinition: profile,
              );
              ours = r.toJson()['error'] as List<ValidationDiagnostics>;
              status = 'run';
              stderr.writeln(
                '$version $name $stepName: validated '
                '${clock.elapsedMilliseconds} ms',
              );
              clock.reset();
            } on Object catch (e) {
              ours = const [];
              status = 'threw: ${_flat(e)}';
            }
            final ourLines = {for (final d in ours) d.line};
            final flagged =
                hl7Errors
                    .where((e) => e.line != null && ourLines.contains(e.line))
                    .length;
            await line([
              version,
              id,
              name,
              stepName,
              status,
              hl7Errors.isEmpty,
              if (status == 'run') ours.isEmpty else '',
              hl7Errors.length,
              if (status == 'run') ours.length else '',
              flagged,
              // The issue-server extension marks an issue a terminology
              // server raised; this validator has none.
              hl7Errors.where((e) => e.tx).length,
              notes.join('; '),
              [for (final e in hl7Errors) '[${e.line}] ${e.text}'].join(' || '),
              [
                for (final d in ours) '[${d.line}] ${d.path}: ${d.diagnostics}',
              ].join(' || '),
            ]);
          }

          await step('base', null, test['java']);
          if (test['profile'] case final Map<String, dynamic> p) {
            await load(p, profileStep: true);
            final source = p['source'] as String?;
            FhirNode? sd;
            if (source != null) {
              final j = _readJson(
                dir,
                source,
                _fhirVersions[version]!,
                converted,
              );
              if (j != null) {
                seeAll(j);
                noteOwn(source, j);
                sd = JsonNode.resource(j);
              } else {
                sd = await cache.getStructureDefinition(source);
              }
            }
            if (sd == null) {
              await skip('profile', 'profile not found $source');
            } else {
              await step('profile', sd, p['java']);
            }
          }
          if (dumpDir != null && noSnapshot.isNotEmpty) {
            final withSnapshots = SnapshotResourceCache.over(
              cache,
              _models[version]!,
            );
            final safe = name.replaceAll(RegExp('[^A-Za-z0-9._-]'), '_');
            for (final url in noSnapshot) {
              final sd = await withSnapshots.getStructureDefinition(url);
              final held = await cache.getStructureDefinition(url);
              final problem =
                  held == null ? null : withSnapshots.problemWith(held);
              final tail = url
                  .split('/')
                  .last
                  .replaceAll(
                    RegExp('[^A-Za-z0-9._-]'),
                    '_',
                  );
              final file = '${_releaseOf[version]}.$safe.$tail.json';
              File('$dumpDir/$file').writeAsStringSync(
                sd == null
                    ? '{}'
                    : jsonEncode(_models[version]!.pathBinding.jsonOf(sd)),
              );
              dumpIndex!.writeln(
                [
                  file,
                  version,
                  url,
                  ownPackages.join(','),
                  ownFiles.join(','),
                  _flat(problem ?? ''),
                ].join('\t'),
              );
              await dumpIndex.flush();
            }
          }
          if (test.containsKey('matchetype')) {
            await skip('matchetype', 'matchetype step');
          }
        } on Object catch (e) {
          // One test's set-up failing is that test's result, not the run's.
          await skip('base', 'runner error ${_flat(e)}');
        }
      }
    }
  }
  await out.close();
  await dumpIndex?.close();
}
