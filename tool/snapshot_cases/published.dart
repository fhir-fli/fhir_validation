// Regenerates the snapshot of every constrained profile in the local
// package cache (~/.fhir/packages) from its differential and compares it
// with the snapshot its package publishes, writing one line per profile as
// it goes.
//
//   dart run tool/snapshot_cases/published.dart <out.tsv> [package pattern]
//
// Each package is loaded into its own context with the packages it lists
// as dependencies (package.json), transitively; a dependency missing from
// the cache is noted on the package's line and left out. Each profile is
// generated as the validator generates a missing snapshot (HL7's
// ContextUtilities.generateSnapshot: sort the differential, then generate
// from the base the context gives). The comparison is the whole
// StructureDefinition minus text, as FHIR JSON writes it.
//
// The published snapshots were made by the IG Publisher release each
// package was built with, so a difference is a lead to check against
// HL7's code, not by itself a defect.
//
// Output: <out.tsv> has `package url result first-difference categories`;
// `<out.tsv>.categories.tsv` counts the paths (indexes removed) where
// made and published differ, over all profiles.
import 'dart:convert';
import 'dart:io';

import 'package:fhir_path/fhir_path.dart' show FhirModelBinding;
import 'package:fhir_r4_validation/fhir_r4_validation.dart' show r4Validation;
import 'package:fhir_r5_validation/fhir_r5_validation.dart' show r5Validation;
import 'package:fhir_validation/src/snapshot/ed.dart';
import 'package:fhir_validation/src/snapshot/profile_utilities.dart';
import 'package:fhir_validation/src/snapshot/sort_differential.dart';

import 'package_context.dart';

/// The core package, spec address and model for a FHIR version.
({String core, String specUrl, FhirModelBinding binding})? _coreFor(
  String fhirVersion,
) {
  if (fhirVersion.startsWith('4.0')) {
    return (
      core: 'hl7.fhir.r4.core#4.0.1',
      specUrl: 'http://hl7.org/fhir/R4',
      binding: r4Validation.pathBinding,
    );
  }
  if (fhirVersion.startsWith('4.3')) {
    return (
      core: 'hl7.fhir.r4b.core#4.3.0',
      specUrl: 'http://hl7.org/fhir/R4B',
      binding: r4Validation.pathBinding,
    );
  }
  if (fhirVersion.startsWith('5.0')) {
    return (
      core: 'hl7.fhir.r5.core#5.0.0',
      specUrl: 'http://hl7.org/fhir/R5',
      binding: r5Validation.pathBinding,
    );
  }
  return null;
}

Json? _manifest(String id) {
  final f = File('$packagesDir/$id/package/package.json');
  if (!f.existsSync()) return null;
  return jsonDecode(f.readAsStringSync()) as Json;
}

/// The cached package for [name] at [version]: that version, or for
/// current/dev/latest the highest one; null when the cache lacks it.
String? _resolve(String name, String version) {
  if (Directory('$packagesDir/$name#$version').existsSync()) {
    return '$name#$version';
  }
  if (const {'current', 'dev', 'latest'}.contains(version)) {
    try {
      return '$name#${latestVersion(name)}';
    } on Object {
      return null;
    }
  }
  return null;
}

/// VersionUtilities.isCorePackage.
const _corePackages = {
  'hl7.fhir.core',
  'hl7.fhir.r2.core',
  'hl7.fhir.r2b.core',
  'hl7.fhir.r3.core',
  'hl7.fhir.r4.core',
  'hl7.fhir.r4b.core',
  'hl7.fhir.r5.core',
  'hl7.fhir.r6.core',
};

/// [id] and its dependencies, transitively, dependencies first; the
/// missing ones in [missing].
List<String> _closure(String id, Set<String> missing) {
  final order = <String>[];
  final seen = <String>{};
  void visit(String pid) {
    if (!seen.add(pid)) return;
    final m = _manifest(pid);
    final deps = (m?['dependencies'] as Map?)?.cast<String, dynamic>() ?? {};
    for (final d in deps.entries) {
      // IgLoader.loadIg: a core package is never loaded as a dependency
      // (VersionUtilities.isCorePackage), and the core examples never
      // go into the context (NpmPackage.isCoreExamples)
      if (_corePackages.contains(d.key) ||
          (d.key.startsWith('hl7.fhir.r') && d.key.endsWith('.examples'))) {
        continue;
      }
      final r = _resolve(d.key, '${d.value}');
      if (r == null) {
        missing.add('${d.key}#${d.value}');
      } else {
        visit(r);
      }
    }
    order.add(pid);
  }

  visit(id);
  return order;
}

/// Removes, everywhere in [v], each `|version` that is the version of the
/// resource the canonical names (the pin CanonicalVisitor adds).
Object? _unpinAll(PackageContext ctx, Object? v) {
  if (v is Map) {
    for (final k in v.keys.toList()) {
      v[k] = _unpinAll(ctx, v[k]);
    }
    return v;
  }
  if (v is List) {
    for (var i = 0; i < v.length; i++) {
      v[i] = _unpinAll(ctx, v[i]);
    }
    return v;
  }
  if (v is String && v.contains('|') && v.startsWith('http')) {
    final i = v.indexOf('|');
    final target = ctx.fetch(v.substring(0, i));
    if (target != null && target['version'] == v.substring(i + 1)) {
      return v.substring(0, i);
    }
  }
  return v;
}

/// The pages a package's spec.internals lists (its `targets`).
Set<String>? _targets(String id) {
  final f = File('$packagesDir/$id/package/other/spec.internals');
  if (!f.existsSync()) return null;
  var text = f.readAsStringSync();
  if (text.startsWith('﻿')) text = text.substring(1);
  final t = (jsonDecode(text) as Map)['targets'];
  return t is List ? {for (final x in t) '$x'} : null;
}

/// PublisherBase.generateSnapshot for [sd], a profile with no snapshot:
/// the differential sorted, ids set, a root element added when the
/// differential lacks one, then the snapshot generated from the base with
/// the base's web root. Returns the messages.
Future<List<SnapshotMessage>> _publisherGenerate(
  ProfileUtilities pu,
  PackageContext ctx,
  Json sd,
) async {
  final messages = <SnapshotMessage>[];
  pu.setMessages(messages);
  final url = sd['url'] as String?;
  final base = await ProfileUtilities(
    ctx,
  ).fetchStructureDefinition(sd['baseDefinition'] as String?);
  if (base == null) {
    throw StateError(
      'Cannot find or generate snapshot for base definition '
      '(${sd['baseDefinition']} from $url)',
    );
  }
  final errors = <String>[];
  try {
    await pu.sortDifferential(base, sd, 'profile $url', errors, true);
  } on Object catch (e) {
    messages.add(
      SnapshotMessage(
        "StructureDefinition.where(url = '$url')",
        'Exception generating snapshot: $e',
        SnapshotSeverity.error,
      ),
    );
  }
  for (final e in errors) {
    messages.add(
      SnapshotMessage(
        "StructureDefinition.where(url = '$url')",
        e,
        SnapshotSeverity.error,
      ),
    );
  }
  pu.setIds(sd, true);
  final diff = listFor(
    (sd['differential'] ??= <String, dynamic>{}) as Json,
    'element',
  );
  final p = diff.isNotEmpty ? (diff[0] as Json)['path'] as String? : null;
  if (p == null || p.contains('.')) {
    diff.insert(0, <String, dynamic>{
      'path': p == null ? sd['type'] : p.substring(0, p.indexOf('.')),
    });
  }
  await pu.generateSnapshot(
    base,
    sd,
    url,
    ctx.webRoot(base),
    sd['name'] as String?,
  );
  return messages;
}

/// Every path where [a] and [b] differ, indexes removed.
void _diffPaths(Object? a, Object? b, String at, Set<String> out) {
  if (a is Map && b is Map) {
    for (final k in {...a.keys, ...b.keys}) {
      _diffPaths(a[k], b[k], '$at.$k', out);
    }
    return;
  }
  if (a is List && b is List) {
    if (a.length != b.length) out.add('$at (count)');
    for (var i = 0; i < a.length && i < b.length; i++) {
      _diffPaths(a[i], b[i], '$at[]', out);
    }
    return;
  }
  if (!deepEquals(a, b)) out.add(at);
}

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('usage: published.dart <out.tsv> [package pattern]');
    exit(64);
  }
  final pattern = args.length > 1 ? RegExp(args[1]) : null;
  final out = File(args[0]).openWrite();
  final stacks = File('${args[0]}.stacks').openWrite();
  final categories = <String, int>{};
  var same = 0;
  var differ = 0;
  var failed = 0;
  final packages = [
    for (final d in Directory(packagesDir).listSync())
      if (d is Directory) d.path.split('/').last,
  ]..sort();
  for (final pid in packages) {
    if (pattern != null && !pattern.hasMatch(pid)) continue;
    final m = _manifest(pid);
    if (m == null) continue;
    final versions =
        (m['fhirVersions'] as List?)?.cast<String>() ??
        [
          if (m['fhir-version-list'] is List)
            ...(m['fhir-version-list'] as List).cast<String>(),
        ];
    final core = versions.isEmpty ? null : _coreFor(versions.first);
    if (core == null) {
      out.writeln('$pid\t\tskipped\tFHIR version ${versions.join(',')}\t');
      await out.flush();
      continue;
    }
    final missing = <String>{};
    final ids = _closure(pid, missing);
    if (!ids.contains(core.core)) ids.insert(0, core.core);
    final ctx = PackageContext(
      version: _manifest(core.core)?['version'] as String? ?? '',
      specUrl: core.specUrl,
      pathBinding: core.binding,
    );
    final log = StringBuffer();
    final sink = _BufferSink(log);
    Pkg? own;
    for (final id in ids) {
      final p = (
        id: id,
        types: null,
        // NpmPackage.getWebLocation
        webRoot:
            (_manifest(id)?['url'] ?? _manifest(id)?['canonical']) as String?,
        core: id == core.core,
      );
      if (id == pid) own = p;
      try {
        loadPackage(ctx, p, sink, publisher: true);
      } on Object catch (e) {
        missing.add('$id (load failed: $e)');
      }
    }
    // PublisherIGLoader.loadPubPack: the publishing package and the
    // cross-version extensions package, loaded with no loader (no web
    // paths)
    for (final id in const [
      'hl7.fhir.pubpack#0.2.14',
      'hl7.fhir.xver-extensions#0.1.0',
    ]) {
      if (!Directory('$packagesDir/$id').existsSync()) {
        missing.add(id);
        continue;
      }
      loadPackage(
        ctx,
        (id: id, types: null, webRoot: null, core: false),
        sink,
      );
    }
    finishLoading(ctx, shapeAsR5: core.core.startsWith('hl7.fhir.r5'));
    // HL7 converts a package of another FHIR version as it loads it
    // (ValidatorUtils.loaderForVersion); this loads it as written
    final otherVersion = [
      for (final id in ids)
        if (id != core.core &&
            !((_manifest(id)?['fhirVersions'] as List?)?.any(
                  (v) => '$v'.startsWith(versions.first.substring(0, 3)),
                ) ??
                true))
          id,
    ];
    if (otherVersion.isNotEmpty) {
      out.writeln(
        '$pid\t\tnote\tother FHIR version, not converted: '
        '${otherVersion.join(' ')}\t',
      );
    }
    if (missing.isNotEmpty) {
      out.writeln('$pid\t\tnote\tmissing: ${missing.join(' ')}\t');
    }
    if (own == null) continue;
    final profiles = [
      for (final r in ctx.loadedFrom(pid))
        if (r['resourceType'] == 'StructureDefinition' &&
            r['derivation'] == 'constraint' &&
            hasSnapshot(r) &&
            differentialOf(r).isNotEmpty)
          r,
    ];
    // the IG Publisher's pin-canonicals parameter: after generating, the
    // publisher adds the version to canonical references; the validator
    // does not
    final pinned = ctx
        .loadedFrom(pid)
        .any(
          (r) =>
              r['resourceType'] == 'ImplementationGuide' &&
              RegExp(
                // R4: the ig-parameter extension or parameter.code; R5:
                // parameter.code as a Coding
                r'pin-canonicals"(?:\},\{"url":"value","valueString"|,"value"|'
                r'\},"value"):'
                '"pin-(?!none)',
              ).hasMatch(jsonEncode(r)),
        );
    if (pinned) {
      out.writeln('$pid\t\tnote\tpin-canonicals: versions removed\t');
      // the publisher pins each profile's canonicals right after
      // generating its snapshot, so a profile it generated earlier was
      // the base of a later one either pinned or not, by file order; the
      // check takes the pins off the guide's own profiles before any is
      // generated
      for (final r in ctx.loadedFrom(pid)) {
        if (r['resourceType'] == 'StructureDefinition') _unpinAll(ctx, r);
      }
    }
    // one ProfileUtilities for the package, set up as the IG Publisher
    // sets it up (PublisherBase.generateSnapshots)
    final pu =
        ProfileUtilities(ctx, [])
          ..forPublication = true
          // VersionUtilities.isR4Plus
          ..isNewSlicingProcessing = RegExp(
            r'^[4-9]\.',
          ).hasMatch(versions.first)
          ..masterSourceFileNames = _targets(core.core)
          ..localFileNames = _targets(pid);
    final igCanonical = _manifest(pid)?['canonical'] as String?;
    if (igCanonical != null) pu.defWebRoot = igCanonical;
    for (final published in profiles) {
      final url = published['url'];
      final made =
          deepCopy(published)
            ..remove('snapshot')
            ..remove('text');
      String result;
      var detail = '';
      final cats = <String>{};
      try {
        final messages = await _publisherGenerate(pu, ctx, made);
        final errs = [
          for (final m in messages)
            if (m.severity == SnapshotSeverity.error) m.message,
        ];
        if (errs.isNotEmpty) {
          final joined = errs.join(' | ').replaceAll(RegExp(r'\s+'), ' ');
          out.writeln('$pid\t$url\tmessages\t$joined\t');
        }
        final dir = Directory('${args[0]}.out/$pid')
          ..createSync(recursive: true);
        File(
          '${dir.path}/${published['id']}.json',
        ).writeAsStringSync(const JsonEncoder.withIndent(' ').convert(made));
        final expected = deepCopy(published)..remove('text');
        if (pinned) {
          _unpinAll(ctx, expected);
          _unpinAll(ctx, made);
        }
        _diffPaths(asWritten(expected), asWritten(made), '', cats);
        if (cats.isEmpty) {
          result = 'same';
          same++;
        } else {
          result = 'differ';
          differ++;
          detail = firstDiff(asWritten(expected), asWritten(made), '') ?? '';
          for (final c in cats) {
            categories[c] = (categories[c] ?? 0) + 1;
          }
        }
      } on Object catch (e, st) {
        result = 'error';
        failed++;
        detail = '$e'.replaceAll(RegExp(r'\s+'), ' ');
        // where in the generator it was raised, in <out.tsv>.stacks
        stacks
          ..writeln('== $pid $url: $e')
          ..writeln(
            st
                .toString()
                .split('\n')
                .where((l) => l.contains('/snapshot/'))
                .join('\n'),
          );
      }
      if (detail.length > 400) detail = '${detail.substring(0, 400)}…';
      out.writeln('$pid\t$url\t$result\t$detail\t${cats.join(' ')}');
      await out.flush();
    }
  }
  await stacks.close();
  out.writeln('# same $same, differ $differ, error $failed');
  await out.flush();
  await out.close();
  final cat = File('${args[0]}.categories.tsv').openWrite();
  final sorted =
      categories.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  for (final e in sorted) {
    cat.writeln('${e.value}\t${e.key}');
  }
  await cat.close();
}

/// An IOSink that keeps the package loader's lines.
class _BufferSink implements IOSink {
  _BufferSink(this._b);
  final StringBuffer _b;
  @override
  Encoding encoding = utf8;
  @override
  void writeln([Object? object = '']) => _b.writeln(object);
  @override
  void write(Object? object) => _b.write(object);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
