// Snapshot generation for the validator. HL7's validator never validates
// against a differential: its context generates a StructureDefinition's
// snapshot the first time the definition is fetched, if it has none
// (SimpleWorkerContext.fetchResource -> BaseWorkerContext.generateSnapshot
// -> ContextUtilities.generateSnapshot, hapifhir/org.hl7.fhir.core master,
// read 2026-12-09). SnapshotResourceCache does the same over the
// validator's ResourceCache: a definition without a snapshot comes back
// with one, made by the port of ProfileUtilities in this folder.
import 'dart:convert';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_path/fhir_path.dart';
import 'package:fhir_validation/src/snapshot/ed.dart';
import 'package:fhir_validation/src/snapshot/package_hacker.dart';
import 'package:fhir_validation/src/snapshot/profile_utilities.dart';
import 'package:fhir_validation/src/snapshot/structure_definition_hacker.dart';
import 'package:fhir_validation/src/validation_model.dart';

/// A [ResourceCache] whose StructureDefinitions always come with a
/// snapshot: one held without one is given one, generated from its
/// differential and its base, once per definition held.
///
/// Generation reads and writes copies: the resources in [inner] are never
/// changed. A definition whose snapshot cannot be generated comes back as
/// [inner] holds it, and is tried again the next time it is fetched (HL7
/// marks a definition's snapshot generated only when generation got that
/// far, ContextUtilities.generateSnapshot); [problemWith] says why.
/// Generation runs one definition at a time, as HL7's does: definitions
/// fetched together wait for each other.
class SnapshotResourceCache extends ResourceCache {
  SnapshotResourceCache._(this.inner, this._context)
    : super(client: inner.client);

  /// The cache over [inner] for [model]'s FHIR version: the same one
  /// each time for the same [inner] and [model], so a snapshot is
  /// generated once. The first call's [binaryForKey] is the one kept.
  /// [binaryForKey] reads a file of a loaded package's `other` folder
  /// (HL7's getBinaryForKey); the cross-version extension definitions
  /// (`xver-paths-<version>.json`, package hl7.fhir.xver-extensions) are
  /// read through it, and without it no cross-version extension resolves.
  factory SnapshotResourceCache.over(
    ResourceCache inner,
    ValidationModel<FhirNode> model, {
    String? Function(String key)? binaryForKey,
  }) {
    if (inner is SnapshotResourceCache &&
        identical(inner._context._model, model)) {
      return inner;
    }
    final byModel = _made[inner] ??= {};
    return byModel[model] ??= SnapshotResourceCache._(
      inner,
      _CacheContext(inner, model, binaryForKey),
    );
  }

  static final Expando<Map<ValidationModel<FhirNode>, SnapshotResourceCache>>
  _made = Expando();

  /// The cache the resources are read from.
  final ResourceCache inner;

  final _CacheContext _context;

  /// The node [inner] gave -> the same definition with its snapshot.
  final Expando<FhirNode> _withSnapshot = Expando();

  /// The node [inner] gave -> its generation, while it runs.
  final Expando<Future<FhirNode>> _pending = Expando();

  /// The node [inner] gave -> why generation could not start.
  final Expando<String> _failed = Expando();

  /// Why generation failed, for a definition [inner] gave, or null (HL7
  /// logs it and goes on: a snapshot made before the failure is still
  /// used, as HL7's is).
  String? problemWith(FhirNode node) {
    final json = _context._json[node];
    return _failed[node] ?? (json == null ? null : snapshotProblem[json]);
  }

  /// [node], or, when it is a StructureDefinition with no snapshot, the
  /// definition with its snapshot generated; [node] itself when that
  /// fails.
  Future<FhirNode> withSnapshot(FhirNode node) async {
    if (node.fhirType != 'StructureDefinition' || _hasSnapshot(node)) {
      return node;
    }
    final made = _withSnapshot[node];
    if (made != null) return made;
    final pending = _pending[node];
    if (pending != null) return pending;
    final generation = _context.serially(() => _generate(node));
    _pending[node] = generation;
    try {
      return await generation;
    } finally {
      _pending[node] = null;
    }
  }

  Future<FhirNode> _generate(FhirNode node) async {
    final Json json;
    try {
      await _context._readVersion();
      json = _context.jsonOf(node);
      // this attempt's failure, if any, is the one reported
      _failed[node] = null;
      snapshotProblem[json] = null;
      // the context's generation (BaseWorkerContext.generateSnapshot): a
      // failure is passed over, as HL7 logs and passes over it
      await ProfileUtilities(_context, []).ensureSnapshot(json);
    } on Object catch (e) {
      // Anything going wrong, an Error too (a model with no FHIRPath
      // binding throws UnimplementedError when generation reads it), is
      // HL7's logged failure: validation goes on with the definition as
      // held.
      _failed[node] = '$e';
      return node;
    }
    if (!hasSnapshot(json)) return node;
    final result = JsonNode.resource(json);
    _withSnapshot[node] = result;
    return result;
  }

  static bool _hasSnapshot(FhirNode sd) =>
      sd.getChildByName('snapshot')?.getChildrenByName('element').isNotEmpty ??
      false;

  Future<FhirNode?> _complete(FhirNode? node) async =>
      node == null ? null : withSnapshot(node);

  @override
  Future<FhirNode?> getCanonicalResource(String url, [String? version]) async =>
      _complete(await inner.getCanonicalResource(url, version));

  @override
  Future<FhirNode?> getStructureDefinition(String url) async =>
      _complete(await inner.getStructureDefinition(url));

  /// Every StructureDefinition held, as [inner] holds it: a snapshot is
  /// generated for a definition when it is fetched by its url.
  @override
  Future<List<FhirNode>> getStructureDefinitions() =>
      inner.getStructureDefinitions();

  @override
  Future<void> saveCanonicalResource(FhirNode resource) =>
      inner.saveCanonicalResource(resource);

  @override
  Future<FhirNode?> getCodeSystem(String url, [String? version]) =>
      inner.getCodeSystem(url, version);

  @override
  Future<List<String>> getResourceNames() => inner.getResourceNames();
}

/// The definitions snapshot generation reads (HL7's IWorkerContext), from
/// a [ResourceCache].
class _CacheContext extends SnapshotContext {
  _CacheContext(this.cache, this._model, this._binaryForKey);

  final ResourceCache cache;

  Future<void> _last = Future<void>.value();

  /// Runs [task] after every task given before it has finished: HL7's
  /// context generates one snapshot at a time, and a definition two
  /// generations reach (a shared base) is one map here.
  Future<T> serially<T>(Future<T> Function() task) {
    final run = _last.then((_) => task());
    _last = run.then((_) {}, onError: (_) {});
    return run;
  }

  // read only when a snapshot is generated: a model made for checks that
  // need no FHIRPath has no binding
  final ValidationModel<FhirNode> _model;
  FhirModelBinding get binding => _model.pathBinding;
  final String? Function(String key)? _binaryForKey;

  /// Each node the cache gave -> the copy generation reads and changes:
  /// the same map each time, as HL7's context hands out the same object.
  final Expando<Json> _json = Expando();

  Json jsonOf(FhirNode node) =>
      _json[node] ??= _loaded(
        jsonDecode(jsonEncode(binding.jsonOf(node))) as Map<String, dynamic>,
      );

  /// [r] with the fixes HL7 makes to a definition as it loads it: the
  /// R4 loader's (R4ToRNLoader: StructureDefinitionHacker.fixSD, for a
  /// definition of FHIR 3.x or 4.x), then PackageHackerR5's. A cache does
  /// not say which package a resource came from, so the PackageHackerR5
  /// fixes for one named package are not made.
  static Json _loaded(Json r) {
    if (r['resourceType'] == 'StructureDefinition') {
      // HL7's JSON parser reads a primitive by its text: a max written as
      // a number ("max": 0) is the string "0"
      for (final part in const ['differential', 'snapshot']) {
        for (final e in (r[part] as Map?)?['element'] as List? ?? const []) {
          if (e is! Map) continue;
          if (e['max'] is num) e['max'] = '${e['max']}';
          final base = e['base'];
          if (base is Map && base['max'] is num) base['max'] = '${base['max']}';
        }
      }
      final v = r['fhirVersion'] as String? ?? '';
      if (RegExp(r'^(4\.0|4\.1|4\.3|3\.2|3\.3|3\.5)').hasMatch(v)) {
        fixStructureDefinition(r, v);
      }
    }
    return fixPackageResource(r, '');
  }

  String? _version;

  /// The version of the core definitions the cache holds (HL7's
  /// getVersion: the core package's), else the model's.
  @override
  String get version => _version ?? binding.fhirVersion;

  /// Reads [version] from the core Resource definition, once.
  Future<void> _readVersion() async {
    if (_version != null) return;
    final resource = await cache.getStructureDefinition(
      typeCodeCanonical('Resource'),
    );
    _version =
        resource?.getChildByName('fhirVersion')?.primitiveValue ??
        binding.fhirVersion;
  }

  // VersionUtilities.getSpecUrl
  @override
  String get specUrl {
    final parts = version.split('.');
    final mm = parts.length > 1 ? '${parts[0]}.${parts[1]}' : version;
    return switch (mm) {
      '1.0' => 'http://hl7.org/fhir/DSTU2',
      '1.4' => 'http://hl7.org/fhir/2016May',
      '3.0' => 'http://hl7.org/fhir/STU3',
      '4.0' => 'http://hl7.org/fhir/R4',
      '4.3' => 'http://hl7.org/fhir/R4B',
      '5.0' => 'http://hl7.org/fhir/R5',
      '6.0' => 'http://build.fhir.org',
      _ => 'http://hl7.org/fhir',
    };
  }

  @override
  late final List<String> resourceNames = binding.resourceTypeNames.toList();

  @override
  Future<Json?> fetchResource(String url) async {
    await _readVersion();
    var u = url;
    String? v;
    final bar = u.indexOf('|');
    if (bar >= 0) {
      v = u.substring(bar + 1);
      u = u.substring(0, bar);
    }
    final node = await cache.getCanonicalResource(u, v);
    return node == null ? null : jsonOf(node);
  }

  // TypeManager.fetchTypeDefinition: a type name is resolved against
  // http://hl7.org/fhir/StructureDefinition (typeCodeCanonical has the
  // spec rule); an absolute URL is fetched as it is
  @override
  Future<Json?> fetchTypeDefinitionRaw(String typeName) async {
    final sd = await fetchResource(typeCodeCanonical(typeName));
    return sd != null && sd['resourceType'] == 'StructureDefinition'
        ? sd
        : null;
  }

  @override
  late final Future<FHIRPathEngine> fhirPathEngine = FHIRPathEngine.create(
    FhirWorkerContext(binding: binding, resourceCache: cache),
  );

  @override
  Future<Iterable<Json>> allStructureDefinitions() async => [
    for (final sd in await cache.getStructureDefinitions()) jsonOf(sd),
  ];

  // The cache has no web pages: HL7's validator reads packages without
  // a publisher's web paths, and these only change the links written into
  // the definitions' text
  @override
  String? webPath(Json sd) => null;

  @override
  String? webRoot(Json sd) => null;

  @override
  String? binaryForKey(String key) => _binaryForKey?.call(key);
}
