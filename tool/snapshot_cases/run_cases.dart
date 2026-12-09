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
import 'package:fhir_validation/src/snapshot/package_hacker.dart';
import 'package:fhir_validation/src/snapshot/profile_utilities.dart';
import 'package:fhir_validation/src/snapshot/sort_differential.dart';

final String _home = Platform.environment['HOME']!;
final _packages = '$_home/.fhir/packages';

/// A package to load: its folder, the resource types taken from it, and
/// the web root its pages sit under (null: no web path).
typedef _Pkg = ({String id, Set<String>? types, String? webRoot, bool core});

final List<_Pkg> _contextPackages = [
  (
    id: 'hl7.fhir.r5.core#5.0.0',
    // SimpleWorkerContext.defaultTypesToLoad: every canonical type used
    types: null,
    webRoot: 'http://hl7.org/fhir/R5/',
    core: true,
  ),
  (
    id: 'hl7.terminology.r5#${_latest('hl7.terminology.r5')}',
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
    id: 'hl7.fhir.uv.sdc#${_latest('hl7.fhir.uv.sdc')}',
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

/// The highest released version of [name] in the package cache (HL7's
/// pcm.loadPackage with no version takes the current one).
String _latest(String name) {
  final versions = [
    for (final d in Directory(_packages).listSync())
      if (d.path.split('/').last.startsWith('$name#')) d.path.split('#').last,
  ]..removeWhere((v) => v.contains('-'));
  versions.sort(_compareVersions);
  return versions.last;
}

int _compareVersions(String a, String b) {
  final pa = a.split(RegExp('[.-]'));
  final pb = b.split(RegExp('[.-]'));
  for (var i = 0; i < pa.length && i < pb.length; i++) {
    final na = int.tryParse(pa[i]);
    final nb = int.tryParse(pb[i]);
    final c =
        na != null && nb != null ? na.compareTo(nb) : pa[i].compareTo(pb[i]);
    if (c != 0) return c;
  }
  return pa.length.compareTo(pb.length);
}

const _canonicalTypes = {
  'StructureDefinition',
  'ValueSet',
  'CodeSystem',
  'NamingSystem',
  'ConceptMap',
  'SearchParameter',
  'OperationDefinition',
  'CapabilityStatement',
  'CompartmentDefinition',
  'ImplementationGuide',
  'StructureMap',
  'GraphDefinition',
  'ActorDefinition',
  'Requirements',
};

class _Context extends SnapshotContext {
  final Map<String, List<Json>> _byUrl = {};
  // TypeManager: every non-constraint StructureDefinition by type name
  // (and by the tail of an absolute type), and those in the FHIR
  // namespace, which settle a name more than one definition has
  final Map<String, Set<Json>> _typeDefinitions = {};
  final Map<String, Set<Json>> _fhirTypeDefinitions = {};
  final Expando<String> _webPath = Expando();

  /// Each loaded package's `other` folder, by file name (HL7's binaries:
  /// a later package's file replaces an earlier one's).
  final Map<String, String> binaries = {};

  // ProfileUtilities makes its own engine over the context when it is
  // given none (new FHIRPathEngine(context, this)), as HL7's test does
  @override
  late final Future<FHIRPathEngine> fhirPathEngine = FHIRPathEngine.create(
    FhirWorkerContext(binding: r5Validation.pathBinding),
  );

  @override
  Iterable<Json> allStructureDefinitions() => [
    for (final list in _byUrl.values)
      for (final r in list)
        if (r['resourceType'] == 'StructureDefinition') r,
  ];

  @override
  String? binaryForKey(String key) {
    final path = binaries[key];
    return path == null ? null : File(path).readAsStringSync();
  }

  @override
  String get version => '5.0.0';

  // VersionUtilities.getSpecUrl("5.0"); BaseWorkerContext adds the '/'
  @override
  String get specUrl => 'http://hl7.org/fhir/R5';

  @override
  late final List<String> resourceNames = [
    for (final set in _fhirTypeDefinitions.values)
      for (final sd in set)
        if (sd['kind'] == 'resource' && sd['derivation'] == 'specialization')
          sd['type'] as String,
  ];

  void cache(Json r, {String? webPath}) {
    final url = r['url'];
    if (url is! String) return;
    if (webPath != null) _webPath[r] = webPath;
    final list = _byUrl.putIfAbsent(url, () => []);
    final v = r['version'];
    for (final old in list.where((x) => x['version'] == v)) {
      _unsee(old);
    }
    list
      ..removeWhere((x) => x['version'] == v)
      ..add(r);
    if (r['resourceType'] == 'StructureDefinition') _see(r);
  }

  /// TypeManager.see.
  void _see(Json sd) {
    if (sd['derivation'] == 'constraint') return;
    final type = sd['type'];
    if (type is! String) return;
    _typeDefinitions.putIfAbsent(type, Set.identity).add(sd);
    if ((sd['url'] as String).startsWith(
      'http://hl7.org/fhir/StructureDefinition/',
    )) {
      _fhirTypeDefinitions.putIfAbsent(type, Set.identity).add(sd);
    }
    if (ProfileUtilities.isAbsoluteUrl(type)) {
      final tail = type.substring(type.lastIndexOf('/') + 1);
      _typeDefinitions.putIfAbsent(tail, Set.identity).add(sd);
    }
  }

  /// A replaced definition leaves the type maps, as a reload would.
  void _unsee(Json sd) {
    for (final set in _typeDefinitions.values) {
      set.remove(sd);
    }
    for (final set in _fhirTypeDefinitions.values) {
      set.remove(sd);
    }
  }

  /// TypeManager.fetchTypeDefinition (the master-package tie-break does
  /// not arise: this context loads no master package).
  Json? _fetchTypeDefinition(String typeName) {
    final types = _typeDefinitions[typeName];
    if (types == null || types.isEmpty) return null;
    if (types.length == 1) return types.first;
    final fhir = _fhirTypeDefinitions[typeName];
    if (fhir == null || fhir.isEmpty) return null;
    if (fhir.length == 1) return fhir.first;
    throw StateError('Ambiguous type $typeName ($fhir)');
  }

  bool has(String url, String? version) =>
      _byUrl[url]?.any((x) => version == null || x['version'] == version) ??
      false;

  @override
  Future<Json?> fetchResource(String url) async => fetch(url);

  /// The resource at [url]: with `|version` that version, otherwise the
  /// highest version (CanonicalResourceManager), the last loaded on a tie.
  Json? fetch(String url) {
    var u = url;
    String? v;
    if (u.contains('|')) {
      v = u.substring(u.indexOf('|') + 1);
      u = u.substring(0, u.indexOf('|'));
    }
    final list = _byUrl[u];
    if (list == null || list.isEmpty) return null;
    if (v != null) {
      for (final r in list.reversed) {
        if (r['version'] == v) return r;
      }
      return null;
    }
    var best = list.last;
    for (final r in list.reversed) {
      final rv = r['version'] as String?;
      final bv = best['version'] as String?;
      if (rv != null && (bv == null || _compareVersions(rv, bv) > 0)) {
        best = r;
      }
    }
    return best;
  }

  @override
  Json? fetchTypeDefinitionRaw(String typeName) {
    if (ProfileUtilities.isAbsoluteUrl(typeName)) {
      final res = fetch(typeName);
      if (res != null && res['resourceType'] == 'StructureDefinition') {
        return res;
      }
    }
    return _fetchTypeDefinition(typeName);
  }

  @override
  String? webPath(Json sd) => _webPath[sd];

  // render_webroot is set only by the publisher's loaders (BaseLoaderR5),
  // which HL7's runner does not use
  @override
  String? webRoot(Json sd) => null;
}

String _pathUrl(String root, String page) =>
    root.endsWith('/') ? '$root$page' : '$root/$page';

/// TestPackageLoader.getResourcePath.
String? _resourcePath(_Pkg p, Json r) {
  final root = p.webRoot;
  if (root == null) return null;
  final type = r['resourceType'] as String;
  final id = r['id'];
  final String page;
  if (!p.core) {
    page = '$type-$id.html';
  } else if (type == 'StructureDefinition' &&
      r['derivation'] == 'specialization') {
    page = '${(id as String).toLowerCase()}.html';
  } else {
    page = '${type.toLowerCase()}-$id.html';
  }
  return _pathUrl(root, page);
}

/// The package each loaded resource came from.
final Expando<String> _packageOf = Expando();

/// Once every package is in: each resource as HL7's R5 parser reads it
/// ([_asR5]; for the R4 SDC package HL7 converts R4 to R5 on load, which
/// this does not port beyond leaving out what R5 does not define), then
/// the fixes HL7 applies to everything loaded from a package
/// (PackageHackerR5).
void _finishLoading(_Context ctx) {
  for (final list in ctx._byUrl.values) {
    for (final r in list) {
      final shaped = _asR5(ctx, r);
      r
        ..clear()
        ..addAll(shaped);
      fixPackageResource(r, _packageOf[r] ?? '');
    }
  }
}

void _loadPackage(_Context ctx, _Pkg p, IOSink log) {
  final dir = Directory('$_packages/${p.id}/package');
  if (!dir.existsSync()) {
    throw StateError('package ${p.id} is not in $_packages');
  }
  var n = 0;
  for (final f in dir.listSync()) {
    if (f is! File || !f.path.endsWith('.json')) continue;
    final name = f.path.split('/').last;
    if (name == 'package.json' || name.startsWith('.')) continue;
    final Object? r;
    try {
      r = jsonDecode(f.readAsStringSync());
    } on FormatException {
      continue;
    }
    if (r is! Map<String, dynamic>) continue;
    final type = r['resourceType'];
    if (type is! String || !_canonicalTypes.contains(type)) continue;
    if (p.types != null && !p.types!.contains(type)) continue;
    _packageOf[r] = p.id.split('#').first;
    ctx.cache(r, webPath: _resourcePath(p, r));
    n++;
  }
  // SimpleWorkerContext.loadFromPackageInt: every file in "other"
  final other = Directory('${dir.path}/other');
  if (other.existsSync()) {
    for (final f in other.listSync()) {
      if (f is File) ctx.binaries[f.path.split('/').last] = f.path;
    }
  }
  log.writeln('# loaded ${p.id}: $n resources');
}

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
  for (final m in RegExp(r'([a-zA-Z-]+)="([^"]*)"').allMatches(tag))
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

Json _read(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;

/// [json], a resource, as HL7's R5 parser reads it: a property R5 does not
/// define is left out (obs-simple's input has minLength, an R6 element).
/// Walks the R5 definitions in [ctx]: a property is kept when the
/// definition of its parent has it, as a name or as a choice with one of
/// the choice's types; `_name` (a primitive's id and extensions) goes with
/// `name`.
Json _asR5(_Context ctx, Json json) {
  final type = json['resourceType'] as String?;
  final sd = type == null ? null : ctx.fetchTypeDefinitionRaw(type);
  if (sd == null) return json;
  return _shape(ctx, json, sd, type!) as Json;
}

final Expando<Map<String, Json>> _byPath = Expando();

/// Every property [_asR5] left out, to be listed in the output.
final Set<String> _dropped = {};

Object? _shape(_Context ctx, Object? v, Json sd, String path) {
  if (v is List) return [for (final x in v) _shape(ctx, x, sd, path)];
  if (v is! Map<String, dynamic>) return v;
  final elements = _byPath[sd] ??= {for (final e in snapshotOf(sd)) e.path: e};
  final out = <String, dynamic>{};
  for (final entry in v.entries) {
    final k = entry.key;
    if (k == 'resourceType' && path == sd['type']) {
      out[k] = entry.value;
      continue;
    }
    final name = k.startsWith('_') ? k.substring(1) : k;
    var e = elements['$path.$name'];
    String? choiceType;
    if (e == null) {
      for (final c in elements.values) {
        final cp = c.path;
        if (!cp.endsWith('[x]') || !cp.startsWith('$path.')) continue;
        final base = cp.substring(path.length + 1, cp.length - 3);
        if (base.contains('.') || !name.startsWith(base)) continue;
        final suffix = name.substring(base.length);
        for (final t in c.types) {
          if (capitalize(t.workingCode) == suffix) {
            e = c;
            choiceType = t.workingCode;
          }
        }
      }
    }
    if (e == null) {
      _dropped.add('$path.$k');
      continue;
    }
    if (k.startsWith('_')) {
      // a primitive's id and extensions: an Element
      final el = ctx.fetchTypeDefinitionRaw('Element');
      out[k] =
          el == null ? entry.value : _shape(ctx, entry.value, el, 'Element');
      continue;
    }
    out[k] = _shapeChild(ctx, entry.value, sd, e, choiceType);
  }
  return out;
}

Object? _shapeChild(
  _Context ctx,
  Object? v,
  Json sd,
  Json e,
  String? choiceType,
) {
  if (e.hasContentReference) {
    final ref = e.contentReference!;
    final target = ref.substring(ref.indexOf('#') + 1);
    return _shape(ctx, v, sd, target);
  }
  final types = e.types;
  final code = choiceType ?? (types.length == 1 ? types[0].workingCode : null);
  if (code == null) return v;
  final byPath =
      _byPath[sd] ??= {
        for (final x in snapshotOf(sd)) x.path: x,
      };
  final hasChildren = byPath.keys.any((p) => p.startsWith('${e.path}.'));
  if (hasChildren && (code == 'BackboneElement' || code == 'Element')) {
    return _shape(ctx, v, sd, e.path);
  }
  if (code == 'Resource' || code == 'DomainResource') {
    if (v is List) return [for (final x in v) x is Json ? _asR5(ctx, x) : x];
    return v is Json ? _asR5(ctx, v) : v;
  }
  final tsd = ctx.fetchTypeDefinitionRaw(code);
  if (tsd == null || tsd['kind'] == 'primitive-type') return v;
  return _shape(ctx, v, tsd, tsd['type'] as String);
}

class _Host implements IEvaluationContext {
  _Host(this.ctx, this.tests);

  final _Context ctx;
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
  bool conformsToProfile(
    FHIRPathEngine engine,
    Object appContext,
    FhirNode item,
    String url,
  ) => throw UnimplementedError();

  @override
  FhirNode? resolveValueSet(
    FHIRPathEngine engine,
    Object? appContext,
    String url,
  ) => null;
}

/// [v] as FHIR JSON writes it: an empty object or array is left out
/// ("Objects are never empty", R5 json.html), which is how HL7's runner
/// sees the output, through its object model.
Object? _asWritten(Object? v) {
  if (v is Map) {
    final m = <String, dynamic>{};
    for (final e in v.entries) {
      final c = _asWritten(e.value);
      if (c != null) m[e.key as String] = c;
    }
    return m.isEmpty ? null : m;
  }
  if (v is List) {
    final l = [for (final x in v) _asWritten(x)];
    return l.isEmpty || l.every((x) => x == null) ? null : l;
  }
  return v;
}

/// The first place [a] and [b] differ, or null when they are equal.
String? _firstDiff(Object? a, Object? b, String at) {
  if (a is Map && b is Map) {
    for (final k in {...a.keys, ...b.keys}) {
      final d = _firstDiff(a[k], b[k], '$at.$k');
      if (d != null) return d;
    }
    return null;
  }
  if (a is List && b is List) {
    for (var i = 0; i < a.length || i < b.length; i++) {
      if (i >= a.length || i >= b.length) {
        return '$at: ${a.length} items expected, ${b.length} made';
      }
      final d = _firstDiff(a[i], b[i], '$at[$i]');
      if (d != null) return d;
    }
    return null;
  }
  if (a == b) return null;
  String show(Object? v) {
    final s = jsonEncode(v);
    return s.length > 160 ? '${s.substring(0, 160)}…' : s;
  }

  return '$at: expected ${show(a)}, made ${show(b)}';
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
  final ctx = _Context();
  for (final p in _contextPackages) {
    _loadPackage(ctx, p, out);
  }
  _finishLoading(ctx);
  await out.flush();

  final tests = _parseManifest(File(args[0]).readAsStringSync());
  out.writeln('# ${tests.length} tests in the manifest');
  for (final t in tests) {
    t.source = _asR5(ctx, _read('$jsonDir/${t.id}-input.json'));
    if (!t.flag('fail')) {
      final e = File('$jsonDir/${t.id}-expected.json');
      if (e.existsSync()) t.expected = _asR5(ctx, _read(e.path));
    }
    final inc = t.attrs['include'];
    if (inc != null && inc.isNotEmpty)
      t.included.add(_asR5(ctx, _read('$jsonDir/$inc.json')));
    final reg = t.attrs['register'];
    if (reg != null && reg.isNotEmpty) {
      for (final s in reg.split(',')) {
        t.included.add(_asR5(ctx, _read('$jsonDir/$s.json')));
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
    var sd = getByUrl(url) ?? ctx.fetch(url);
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
          ..allowUnknownProfile = allow(t);
    pu.setIds(t.source, false);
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
        } catch (e) {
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
                : _firstDiff(_asWritten(exp), _asWritten(t.output), '');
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
    } catch (e, st) {
      result = 'FAIL';
      // where our code threw, for anything but a deliberate exception
      final at =
          e is DefinitionException
              ? ''
              : ' at ${st.toString().split('\n').where((l) => l.contains('snapshot/')).take(3).join(' < ')}';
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
    ..writeln('# properties R5 does not define, left out: ${_dropped.length}')
    ..writeln('# ${_dropped.join(' ')}')
    ..writeln('# pass $pass, fail $fail');
  await out.close();
  stdout.writeln('pass $pass, fail $fail');
}
