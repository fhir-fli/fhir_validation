// The worker context the snapshot tools load packages into: a port of the
// parts of HL7's SimpleWorkerContext that snapshot generation reads
// (canonical resources by url and version, TypeManager's type lookup, the
// packages' binaries), with HL7's package loading (TestPackageLoader web
// paths, PackageHackerR5 fixes). Shared by run_cases.dart (HL7's snapshot
// suite) and published.dart (the snapshots published in IG packages).
import 'dart:convert';
import 'dart:io';

import 'package:fhir_path/fhir_path.dart';
import 'package:fhir_validation/src/snapshot/ed.dart';
import 'package:fhir_validation/src/snapshot/package_hacker.dart';
import 'package:fhir_validation/src/snapshot/profile_utilities.dart';
import 'package:fhir_validation/src/snapshot/structure_definition_hacker.dart';

final String _home = Platform.environment['HOME']!;
final packagesDir = '$_home/.fhir/packages';

/// A package to load: its folder, the resource types taken from it, and
/// the web root its pages sit under (null: no web path).
typedef Pkg = ({String id, Set<String>? types, String? webRoot, bool core});

/// The highest released version of [name] in the package cache (HL7's
/// pcm.loadPackage with no version takes the current one).
String latestVersion(String name) {
  final versions =
      [
          for (final d in Directory(packagesDir).listSync())
            if (d.path.split('/').last.startsWith('$name#'))
              d.path.split('#').last,
        ]
        ..removeWhere((v) => v.contains('-'))
        ..sort(compareVersions);
  return versions.last;
}

int compareVersions(String a, String b) {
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

/// The context: FHIR [version], its specification's web address, and the
/// model binding its FHIRPath engine runs over.
class PackageContext extends SnapshotContext {
  /// An empty context.
  PackageContext({
    required this.version,
    required this.specUrl,
    required this.pathBinding,
  });

  @override
  final String version;

  // VersionUtilities.getSpecUrl; BaseWorkerContext adds the '/'
  @override
  final String specUrl;

  /// The model the FHIRPath engine walks.
  final FhirModelBinding pathBinding;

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
    FhirWorkerContext(binding: pathBinding),
  );

  /// The resources loaded from package [id] (`name#version`).
  List<Json> loadedFrom(String id) => [
    for (final list in _byUrl.values)
      for (final r in list)
        if (_packageIdOf[r] == id) r,
  ];

  @override
  Future<Iterable<Json>> allStructureDefinitions() async => [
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
  late final List<String> resourceNames = [
    for (final set in _fhirTypeDefinitions.values)
      for (final sd in set)
        if (sd['kind'] == 'resource' && sd['derivation'] == 'specialization')
          sd['type'] as String,
  ];

  final Expando<String> _webRoot = Expando();

  /// Adds [r], with its web page and the web root of its package.
  void cache(Json r, {String? webPath, String? webRoot}) {
    final url = r['url'];
    if (url is! String) return;
    if (webPath != null) _webPath[r] = webPath;
    if (webRoot != null) _webRoot[r] = webRoot;
    final list = _byUrl.putIfAbsent(url, () => []);
    final v = r['version'];
    list.where((x) => x['version'] == v).forEach(_unsee);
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
      if (rv != null && (bv == null || compareVersions(rv, bv) > 0)) {
        best = r;
      }
    }
    return best;
  }

  @override
  Future<Json?> fetchTypeDefinitionRaw(String typeName) async =>
      typeDefinition(typeName);

  /// [fetchTypeDefinitionRaw], from memory.
  Json? typeDefinition(String typeName) {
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

  // render_webroot: set by the publisher's loaders (PublisherLoader, its
  // package's web location); HL7's snapshot runner loads without them
  @override
  String? webRoot(Json sd) => _webRoot[sd];
}

String _pathUrl(String root, String page) =>
    root.endsWith('/') ? '$root$page' : '$root/$page';

/// TestPackageLoader.getResourcePath.
String? _resourcePath(Pkg p, Json r) {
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

/// The package each loaded resource came from, with its version.
final Expando<String> _packageIdOf = Expando();

/// The FHIR version of the package each resource came from.
final Expando<String> _fhirVersionOf = Expando();

/// NpmPackage.fhirVersion: the first of the manifest's FHIR versions.
String _packageFhirVersion(String id) {
  final f = File('$packagesDir/$id/package/package.json');
  if (!f.existsSync()) return '';
  final m = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
  final list = (m['fhirVersions'] ?? m['fhir-version-list']) as List?;
  return list != null && list.isNotEmpty ? '${list.first}' : '';
}

/// Once every package is in: each resource as HL7's R5 parser reads it
/// ([asR5]; for the R4 SDC package HL7 converts R4 to R5 on load, which
/// this does not port beyond leaving out what R5 does not define), then
/// the fixes HL7 applies to everything loaded from a package
/// (PackageHackerR5).
///
/// [shapeAsR5] false leaves the resources as read, for a context of
/// another FHIR version.
void finishLoading(PackageContext ctx, {bool shapeAsR5 = true}) {
  for (final list in ctx._byUrl.values) {
    for (final r in list) {
      // R4ToRNLoader / R4BToRNLoader.loadResource
      final v = _fhirVersionOf[r] ?? '';
      if (r['resourceType'] == 'StructureDefinition' &&
          RegExp(r'^(4\.0|4\.1|4\.3|3\.2|3\.3|3\.5)').hasMatch(v)) {
        fixStructureDefinition(r, v);
      }
      if (shapeAsR5) {
        final shaped = asR5(ctx, r);
        r
          ..clear()
          ..addAll(shaped);
      }
      fixPackageResource(r, _packageOf[r] ?? '');
    }
  }
}

///
/// [publisher]: web paths and roots as the IG Publisher's loader
/// (PublisherLoader) sets them: the page the package's spec.internals
/// names for a resource, under the package's web location, which is
/// also every resource's render_webroot.
void loadPackage(
  PackageContext ctx,
  Pkg p,
  IOSink log, {
  bool publisher = false,
}) {
  final dir = Directory('$packagesDir/${p.id}/package');
  if (!dir.existsSync()) {
    throw StateError('package ${p.id} is not in $packagesDir');
  }
  Map<String, dynamic>? specPaths;
  final internals = File('${dir.path}/other/spec.internals');
  if (publisher && internals.existsSync()) {
    var text = internals.readAsStringSync();
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    specPaths = (jsonDecode(text) as Map)['paths'] as Map<String, dynamic>?;
  }
  final fhirVersion = _packageFhirVersion(p.id);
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
    _packageIdOf[r] = p.id;
    _fhirVersionOf[r] = fhirVersion;
    if (publisher) {
      final url = (r['url'] as String?)?.split('|').first;
      final page = url == null ? null : specPaths?[url] as String?;
      ctx.cache(
        r,
        webPath:
            page == null
                ? _resourcePath(p, r)
                : (page.contains('://') ? page : '${p.webRoot}/$page'),
        webRoot: p.webRoot ?? '',
      );
    } else {
      ctx.cache(r, webPath: _resourcePath(p, r));
    }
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

Json readJson(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;

/// [json], a resource, as HL7's R5 parser reads it: a property R5 does not
/// define is left out (obs-simple's input has minLength, an R6 element).
/// Walks the R5 definitions in [ctx]: a property is kept when the
/// definition of its parent has it, as a name or as a choice with one of
/// the choice's types; `_name` (a primitive's id and extensions) goes with
/// `name`.
Json asR5(PackageContext ctx, Json json) {
  final type = json['resourceType'] as String?;
  final sd = type == null ? null : ctx.typeDefinition(type);
  if (sd == null) return json;
  return _shape(ctx, json, sd, type!)! as Json;
}

final Expando<Map<String, Json>> _byPath = Expando();

/// Every property [asR5] left out, to be listed in the output.
final Set<String> droppedProperties = {};

Object? _shape(PackageContext ctx, Object? v, Json sd, String path) {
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
      droppedProperties.add('$path.$k');
      continue;
    }
    if (k.startsWith('_')) {
      // a primitive's id and extensions: an Element
      final el = ctx.typeDefinition('Element');
      out[k] =
          el == null ? entry.value : _shape(ctx, entry.value, el, 'Element');
      continue;
    }
    out[k] = _shapeChild(ctx, entry.value, sd, e, choiceType);
  }
  return out;
}

Object? _shapeChild(
  PackageContext ctx,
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
    if (v is List) {
      return [
        for (final x in v)
          if (x is Json) asR5(ctx, x) else x,
      ];
    }
    return v is Json ? asR5(ctx, v) : v;
  }
  final tsd = ctx.typeDefinition(code);
  if (tsd == null || tsd['kind'] == 'primitive-type') return v;
  return _shape(ctx, v, tsd, tsd['type'] as String);
}

/// [v] as FHIR JSON writes it: an empty object or array is left out
/// ("Objects are never empty", R5 json.html), which is how HL7's runner
/// sees the output, through its object model.
Object? asWritten(Object? v) {
  if (v is Map) {
    final m = <String, dynamic>{};
    for (final e in v.entries) {
      final c = asWritten(e.value);
      if (c != null) m[e.key as String] = c;
    }
    return m.isEmpty ? null : m;
  }
  if (v is List) {
    final l = [for (final x in v) asWritten(x)];
    return l.isEmpty || l.every((x) => x == null) ? null : l;
  }
  return v;
}

/// The first place [a] and [b] differ, or null when they are equal.
String? firstDiff(Object? a, Object? b, String at) {
  if (a is Map && b is Map) {
    for (final k in {...a.keys, ...b.keys}) {
      final d = firstDiff(a[k], b[k], '$at.$k');
      if (d != null) return d;
    }
    return null;
  }
  if (a is List && b is List) {
    for (var i = 0; i < a.length || i < b.length; i++) {
      if (i >= a.length || i >= b.length) {
        return '$at: ${a.length} items expected, ${b.length} made';
      }
      final d = firstDiff(a[i], b[i], '$at[$i]');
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
