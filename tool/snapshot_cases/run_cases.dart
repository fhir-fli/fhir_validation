// Runs HL7's snapshot-generation tests (https://github.com/FHIR/fhir-test-cases,
// folder r5/snapshot-generation) through this package's snapshot generator
// and writes one line per test, as it goes.
//
//   dart run tool/snapshot_cases/run_cases.dart <manifest.xml> <json dir>
//       <out.tsv> [test id pattern]
//
// <json dir> holds the suite's files as JSON (tool/snapshot_cases/
// convert.sh). Each test's output goes to <out.tsv>.out/<id>.json.
//
// What is run follows HL7's own runner, SnapShotGenerationTests
// (org.hl7.fhir.r5 tests, hapifhir/org.hl7.fhir.core 0d7ce714):
// - the context is HL7's shared R5 test context (TestingUtilities):
//   hl7.fhir.r5.core#5.0.0, CodeSystem/ValueSet/NamingSystem from
//   hl7.terminology.r5, CodeSystem/ValueSet/StructureDefinition from
//   hl7.fhir.uv.extensions.r5#5.2.0 (Constants.EXTENSIONS_WORKING_VERSION),
//   then hl7.fhir.uv.sdc (setUp) and the StructureDefinitions of
//   hl7.fhir.xver-extensions#0.1.0 (testGen), each resource fixed as
//   HL7's loader fixes it (PackageHackerR5);
// - web paths as TestPackageLoader makes them: core pages at the core's
//   web location (patient.html, structuredefinition-x.html), other
//   packages' pages at their canonical (StructureDefinition-x.html); none
//   for SDC and xver, which load without one;
// - tests run in manifest order over one context, so a test's output is
//   there for the tests after it (cacheResource(output));
// - a test passes when its output equals the expected file (text
//   removed), it raises no error message, and every rule's FHIRPath is
//   true; a fail test passes when it throws or raises an error, with the
//   message matching its regex when it has one.
import 'dart:convert';
import 'dart:io';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_path/fhir_path.dart';
import 'package:fhir_r5_validation/fhir_r5_validation.dart' show r5Validation;
import 'package:fhir_validation/src/snapshot/ed.dart';
import 'package:fhir_validation/src/snapshot/profile_utilities.dart';
import 'package:fhir_validation/src/snapshot/sort_differential.dart';

import 'package_context.dart';

final List<Pkg> _contextPackages = [
  (
    id: 'hl7.fhir.r5.core#5.0.0',
    // SimpleWorkerContext.defaultTypesToLoad: every canonical type used
    types: null,
    webRoot: 'http://hl7.org/fhir/R5/',
    core: true,
  ),
  (
    id: 'hl7.terminology.r5#${latestVersion('hl7.terminology.r5')}',
    types: {'CodeSystem', 'ValueSet', 'NamingSystem'},
    webRoot: 'http://terminology.hl7.org',
    core: false,
  ),
  (
    id: 'hl7.fhir.uv.extensions.r5#5.2.0',
    types: {'CodeSystem', 'ValueSet', 'StructureDefinition'},
    webRoot: 'http://hl7.org/fhir/extensions',
    core: false,
  ),
  (
    id: 'hl7.fhir.uv.sdc#${latestVersion('hl7.fhir.uv.sdc')}',
    types: null,
    webRoot: null,
    core: false,
  ),
  (
    id: 'hl7.fhir.xver-extensions#0.1.0',
    types: {'StructureDefinition'},
    webRoot: null,
    core: false,
  ),
];

class _Test {
  _Test(this.attrs, this.rules);

  final Map<String, String> attrs;
  final List<({String text, String fhirpath})> rules;

  String get id => attrs['id']!;
  bool flag(String n) => attrs[n] == 'true';

  late Json source;
  Json? expected;
  final List<Json> included = [];
  Json? output;
}

String _unescape(String s) => s
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&');

Map<String, String> _attrs(String tag) => {
  for (final m in RegExp('([a-zA-Z-]+)="([^"]*)"').allMatches(tag))
    m.group(1)!: _unescape(m.group(2)!),
};

List<_Test> _parseManifest(String xml) {
  final text = xml.replaceAll(RegExp('<!--.*?-->', dotAll: true), '');
  final tests = <_Test>[];
  final re = RegExp(r'<test\b([^>]*?)(/>|>(.*?)</test>)', dotAll: true);
  for (final m in re.allMatches(text)) {
    final body = m.group(3) ?? '';
    tests.add(
      _Test(_attrs(m.group(1)!), [
        for (final r in RegExp(r'<rule\b([^>]*)/>').allMatches(body))
          () {
            final a = _attrs(r.group(1)!);
            return (text: a['text'] ?? '', fhirpath: a['fhirpath'] ?? '');
          }(),
      ]),
    );
  }
  return tests;
}

class _Host implements IEvaluationContext {
  _Host(this.ctx, this.tests);

  final PackageContext ctx;
  final List<_Test> tests;

  Json? fixture(String fid) {
    const core = {
      'patient': 'Patient',
      'valueset': 'ValueSet',
      'organization': 'Organization',
      'operationoutcome': 'OperationOutcome',
      'parameters': 'Parameters',
    };
    if (core.containsKey(fid)) {
      return ctx.fetch('http://hl7.org/fhir/StructureDefinition/${core[fid]}');
    }
    var id = fid;
    var mode = 'input';
    if (id.endsWith('-output')) {
      id = id.substring(0, id.length - '-output'.length);
      mode = 'output';
    } else if (id.endsWith('-include')) {
      id = id.substring(0, id.length - '-include'.length);
      mode = 'include';
    }
    for (final t in tests) {
      if (t.id != id) continue;
      switch (mode) {
        case 'input':
          return t.source;
        case 'output':
          if (t.output == null) throw StateError('Not generated yet');
          return t.output;
        default:
          return t.included[0];
      }
    }
    return null;
  }

  @override
  FunctionDetails resolveFunction(FHIRPathEngine engine, String name) {
    if (name == 'fixture') {
      return FunctionDetails(
        'Access a fixture defined in the testing context',
        0,
        1,
      );
    }
    throw StateError('The name $name is not a valid function name');
  }

  @override
  List<FhirNode> executeFunction(
    FHIRPathEngine engine,
    Object? appContext,
    List<FhirNode> focus,
    String? functionName,
    List<List<FhirNode>> parameters,
  ) {
    final id = parameters[0].map((n) => n.primitiveValue ?? '').join();
    final res = fixture(id);
    if (res == null) throw StateError('Could not resolve $id');
    return [JsonNode.resource(res)];
  }

  @override
  bool fpLog(String argument, List<FhirNode> focus) => true;

  @override
  List<FhirNode> resolveConstant(
    FHIRPathEngine? engine,
    Object? appContext,
    String? name,
    bool beforeContext,
    bool explicitConstant,
  ) => const [];

  @override
  TypeDetails resolveConstantType(
    FHIRPathEngine engine,
    Object appContext,
    String name,
    bool explicitConstant,
  ) => throw UnimplementedError();

  @override
  TypeDetails checkFunction(
    FHIRPathEngine engine,
    Object appContext,
    String functionName,
    TypeDetails focus,
    List<TypeDetails> parameters,
  ) => throw UnimplementedError();

  @override
  FhirNode resolveReference(
    FHIRPathEngine engine,
    Object appContext,
    String url,
    FhirNode refContext,
  ) => throw UnimplementedError();

  @override
  Future<bool?> conformsToProfile(
    FHIRPathEngine engine,
    Object? appContext,
    FhirNode item,
    String url,
  ) => throw UnimplementedError();

  @override
  Future<FhirNode?> resolveValueSet(
    FHIRPathEngine engine,
    Object? appContext,
    String url,
  ) async => null;
}

/// Where [d] is in the snapshot, by element id.
String _locate(String d, Json expected) {
  final m = RegExp(
    r'^\.(snapshot|differential)\.element\[(\d+)\]',
  ).firstMatch(d);
  if (m == null) return d;
  final list = (expected[m.group(1)!] as Map?)?['element'] as List?;
  final i = int.parse(m.group(2)!);
  final id = list != null && i < list.length ? (list[i] as Map)['id'] : null;
  return '$d (${m.group(1)} $id)';
}

Future<void> main(List<String> args) async {
  if (args.length < 3) {
    stderr.writeln(
      'usage: run_cases.dart <manifest.xml> <json dir> <out.tsv> [pattern]',
    );
    exit(64);
  }
  final jsonDir = args[1];
  final pattern = args.length > 3 ? RegExp(args[3]) : null;
  final out = File(args[2]).openWrite();
  final outDir = Directory('${args[2]}.out')..createSync(recursive: true);
  // VersionUtilities.getSpecUrl("5.0")
  final ctx = PackageContext(
    version: '5.0.0',
    specUrl: 'http://hl7.org/fhir/R5',
    pathBinding: r5Validation.pathBinding,
  );
  for (final p in _contextPackages) {
    loadPackage(ctx, p, out);
  }
  finishLoading(ctx);
  await out.flush();

  final tests = _parseManifest(File(args[0]).readAsStringSync());
  out.writeln('# ${tests.length} tests in the manifest');
  for (final t in tests) {
    t.source = asR5(ctx, readJson('$jsonDir/${t.id}-input.json'));
    if (!t.flag('fail')) {
      final e = File('$jsonDir/${t.id}-expected.json');
      if (e.existsSync()) t.expected = asR5(ctx, readJson(e.path));
    }
    final inc = t.attrs['include'];
    if (inc != null && inc.isNotEmpty) {
      t.included.add(asR5(ctx, readJson('$jsonDir/$inc.json')));
    }
    final reg = t.attrs['register'];
    if (reg != null && reg.isNotEmpty) {
      for (final s in reg.split(',')) {
        t.included.add(asR5(ctx, readJson('$jsonDir/$s.json')));
      }
    }
  }

  final host = _Host(ctx, tests);
  final engine = await FHIRPathEngine.create(
    FhirWorkerContext(binding: r5Validation.pathBinding),
    host,
  );

  Json? getByUrl(String? url) {
    if (url == null) return null;
    for (final t in tests) {
      if (t.expected != null && url == t.expected!['url']) return t.expected;
      for (final sd in t.included) {
        if (url == sd['url']) return sd;
      }
    }
    return null;
  }

  Future<Json> getSD(String url, List<SnapshotMessage> messages) async {
    final sd = getByUrl(url) ?? ctx.fetch(url);
    if (sd == null) {
      final u = url.contains('|') ? url.substring(0, url.indexOf('|')) : url;
      throw DefinitionException('Unable to find profile $u');
    }
    if (!hasSnapshot(sd)) {
      final base = await getSD(sd['baseDefinition'] as String, messages);
      final pu = ProfileUtilities(ctx, messages)..isNewSlicingProcessing = true;
      final errors = <String>[];
      await pu.sortDifferential(base, sd, url, errors, false);
      if (errors.isNotEmpty) throw DefinitionException(errors.first);
      pu.setIds(sd, false);
      await pu.generateSnapshot(
        base,
        sd,
        sd['url'] as String?,
        'http://test.org/profile',
        sd['name'] as String?,
      );
    }
    return sd;
  }

  String allow(_Test t) => switch (t.attrs['allow']) {
    'no-extensions' => 'non-extensions',
    'none' => 'none',
    _ => 'all-types',
  };

  /// HL7's testGen: the error messages it raised.
  Future<List<String>> testGen(_Test t) async {
    if (t.included.isNotEmpty && (t.attrs['register'] ?? '').isNotEmpty) {
      final messages = <SnapshotMessage>[];
      final pu =
          ProfileUtilities(ctx, messages)
            ..isNewSlicingProcessing = true
            ..allowUnknownProfile = allow(t);
      for (final sd in t.included) {
        pu.setIds(sd, false);
      }
      for (final sd in t.included) {
        if (!ctx.has(sd['url'] as String, sd['version'] as String?)) {
          ctx.cache(sd);
        }
      }
      final first = t.included[0];
      final base = ctx.fetch(first['baseDefinition'] as String);
      if (base != null) {
        await pu.generateSnapshot(
          base,
          first,
          first['url'] as String?,
          'http://test.org/profile',
          first['name'] as String?,
        );
      }
      final errs = [
        for (final m in messages)
          if (m.severity == SnapshotSeverity.error) '${m.path}: ${m.message}',
      ];
      if (errs.isNotEmpty) {
        throw DefinitionException('register gen failed: $errs');
      }
    }
    final messages = <SnapshotMessage>[];
    final base = await getSD(t.source['baseDefinition'] as String, messages);
    final bd = t.source['baseDefinition'];
    if (base['url'] != bd && '${base['url']}|${base['version']}' != bd) {
      throw DefinitionException(
        'URL mismatch on base: ${base['url']} wanting $bd',
      );
    }
    final output = deepCopy(t.source);
    final pu =
        ProfileUtilities(ctx, messages)
          ..isNewSlicingProcessing = t.attrs['new-slice-processing'] != 'false'
          ..wantThrowExceptions = false
          ..forPublication = t.flag('for-publication')
          ..allowUnknownProfile = allow(t)
          ..setIds(t.source, false);
    if (t.flag('sort')) {
      final errors = <String>[];
      await pu.sortDifferential(
        base,
        output,
        t.source['name'] as String?,
        errors,
        false,
      );
      if (errors.isNotEmpty) {
        throw DefinitionException('Sort failed: $errors');
      }
    }
    messages.clear();
    await pu.generateSnapshot(
      base,
      output,
      t.source['url'] as String?,
      'http://test.org/profile',
      t.source['name'] as String?,
    );
    output.remove('text');
    if (!t.flag('fail')) {
      t.output = output;
      ctx.cache(output);
    }
    File('${outDir.path}/${t.id}.json').writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(output),
    );
    return [
      for (final m in messages)
        if (m.severity == SnapshotSeverity.error) '${m.path}: ${m.message}',
    ];
  }

  /// HL7's testSort.
  Future<void> testSort(_Test t) async {
    final base = await getSD(t.source['baseDefinition'] as String, []);
    t.output = deepCopy(t.source);
    ProfileUtilities(ctx).setIds(t.source, false);
    final errors = <String>[];
    await ProfileUtilities(
      ctx,
    ).sortDifferential(
      base,
      t.output!,
      t.output!['url'] as String?,
      errors,
      false,
    );
    if (errors.isNotEmpty) throw DefinitionException(errors.first);
    File('${outDir.path}/${t.id}.json').writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(t.output),
    );
  }

  out.writeln('id\tmode\texpect\tresult\tdetail');
  var pass = 0;
  var fail = 0;
  for (final t in tests) {
    if (pattern != null && !pattern.hasMatch(t.id)) continue;
    final mode = t.flag('gen') ? 'gen' : 'sort';
    final expectFail = t.flag('fail');
    String result;
    var detail = '';
    try {
      if (expectFail) {
        String? thrown;
        var errs = <String>[];
        try {
          if (mode == 'gen') {
            errs = await testGen(t);
          } else {
            await testSort(t);
          }
        } on Object catch (e) {
          thrown = '$e';
        }
        // HL7's testGen throws when an error message was raised
        thrown ??=
            errs.isEmpty
                ? null
                : 'Snapshot Generation failed for ${t.source['url']}: $errs';
        final regex = t.attrs['regex'];
        if (thrown == null) {
          result = 'FAIL';
          detail = 'should have failed';
        } else if (regex != null &&
            regex.isNotEmpty &&
            !RegExp('^(?:$regex)\$', dotAll: true).hasMatch(
              thrown.replaceFirst(RegExp('^[A-Za-z]*Exception: '), ''),
            )) {
          result = 'FAIL';
          detail = 'message does not match /$regex/: $thrown';
        } else {
          result = 'pass';
          detail = thrown;
        }
      } else {
        final errs = mode == 'gen' ? await testGen(t) : <String>[];
        if (mode == 'sort') await testSort(t);
        final exp =
            t.expected == null ? null : deepCopy(t.expected!)
              ?..remove('text');
        final d =
            exp == null
                ? 'no expected file'
                : firstDiff(asWritten(exp), asWritten(t.output), '');
        if (d != null) {
          result = 'FAIL';
          detail = 'differs at ${exp == null ? d : _locate(d, exp)}';
        } else if (errs.isNotEmpty) {
          result = 'FAIL';
          detail = 'errors: ${errs.join(' | ')}';
        } else {
          result = 'pass';
        }
      }
      if (result == 'pass') {
        for (final r in t.rules) {
          final ok = await engine.evaluateToBoolean(
            Object(),
            null,
            null,
            JsonNode.resource({'resourceType': 'StructureDefinition'}),
            engine.parse(r.fhirpath),
          );
          if (!ok) {
            result = 'FAIL';
            detail = 'rule false: ${r.text} (${r.fhirpath})';
            break;
          }
        }
      }
    } on Object catch (e, st) {
      result = 'FAIL';
      // where our code threw, for anything but a deliberate exception
      final at =
          e is DefinitionException
              ? ''
              : ' at ${st.toString().split('\n').where(
                (l) => l.contains('snapshot/'),
              ).take(3).join(' < ')}';
      detail = 'threw: $e$at';
    }
    if (result == 'pass') {
      pass++;
    } else {
      fail++;
    }
    final clean = detail.replaceAll(RegExp(r'\s+'), ' ');
    out.writeln(
      '${t.id}\t$mode\t${expectFail ? 'fail' : 'ok'}\t$result\t'
      '${clean.length > 600 ? '${clean.substring(0, 600)}…' : clean}',
    );
    await out.flush();
  }
  out
    ..writeln(
      '# properties R5 does not define, left out: ${droppedProperties.length}',
    )
    ..writeln('# ${droppedProperties.join(' ')}')
    ..writeln('# pass $pass, fail $fail');
  await out.close();
  stdout.writeln('pass $pass, fail $fail');
}
