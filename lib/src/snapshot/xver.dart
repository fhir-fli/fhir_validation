// A port of HL7's cross-version extension manager, the variant the
// factory makes by default (XVerExtensionManager and
// XVerExtensionManagerOld, org.hl7.fhir.r5.utils.xver,
// hapifhir/org.hl7.fhir.core 89a4df6d). An extension URL of the form
// http://hl7.org/fhir/4.0/StructureDefinition/extension-Patient.animal
// names an element of another FHIR version; the manager builds a
// StructureDefinition for it from the xver-paths-<version>.json files
// that the hl7.fhir.xver-extensions package carries in its "other"
// folder.
import 'dart:convert';

import 'package:fhir_validation/src/snapshot/ed.dart';
import 'package:fhir_validation/src/snapshot/profile_utilities.dart';

/// HL7's XVerExtensionStatus.
enum XVerExtensionStatus {
  /// The version in the URL has no xver-paths file.
  badVersion,

  /// The element is not in that version.
  unknown,

  /// The element is there but cannot be an extension.
  invalid,

  /// Not used by this variant (HL7 declares it for the new loader).
  notAllowed,

  /// The extension can be defined.
  valid,
}

/// HL7's XVER_EXT_MARKER and XVER_VER_MARKER: the source version of a
/// definition this manager made. The validator reads it to word its
/// context messages.
final Expando<String> xverSourceVersion = Expando('XVER_VER_MARKER');

/// The web path HL7's getDefinition sets on a definition it makes.
final Expando<String> xverWebPath = Expando('webPath');

/// HL7's XVerExtensionManagerOld.
class XVerExtensionManager {
  /// A manager that reads its path files from [context].
  XVerExtensionManager(this.context);

  /// Where the path files and the resource names come from.
  final SnapshotContext context;

  final Map<String, Json> _lists = {};

  /// HL7's matchingUrl.
  bool matchingUrl(String? url) {
    if (url == null || url.length < 56) return false;
    final pfx = url.substring(0, 20);
    final v = url.substring(20, 23);
    final sfx = url.substring(23, 54);
    return pfx == 'http://hl7.org/fhir/' &&
        _isVersionPattern(v) &&
        sfx == '/StructureDefinition/extension-';
  }

  bool _isVersionPattern(String v) =>
      v.length == 3 && _isDigit(v[0]) && v[1] == '.' && _isDigit(v[2]);

  static bool _isDigit(String c) {
    final u = c.codeUnitAt(0);
    return u >= 0x30 && u <= 0x39;
  }

  /// HL7's Utilities.pathURL for two parts: joined with one slash.
  static String _pathUrl(String a, String b) =>
      '${a.endsWith('/') ? a.substring(0, a.length - 1) : a}/$b';

  /// The parsed xver-paths file for version [v], or null when there is
  /// none.
  Json? _list(String v) {
    final cached = _lists[v];
    if (cached != null) return cached;
    final text = context.binaryForKey('xver-paths-$v.json');
    if (text == null) return null;
    return _lists[v] = jsonDecode(text) as Json;
  }

  /// HL7's JsonObject.getJsonObject: the member when it is an object.
  static Json? _object(Json root, String name) {
    final v = root[name];
    return v is Json ? v : null;
  }

  /// HL7's forceArray: a single value is a one-item array.
  static List<Object?> _forceArray(Json o, String name) {
    final v = o[name];
    if (v == null) return const [];
    return v is List ? v : [v];
  }

  /// HL7's status.
  XVerExtensionStatus status(String url) {
    if (url.length < 54) return XVerExtensionStatus.invalid;
    final u = url.replaceAll('%5Bx%5D', '[x]');
    final v = u.substring(20, 23);
    final e = u.substring(54);
    final root = _list(v);
    if (root == null) return XVerExtensionStatus.badVersion;
    final path = _object(root, e) ?? _object(root, '$e[x]');
    if (path == null) return XVerExtensionStatus.unknown;
    if (path.containsKey('elements') || path.containsKey('types')) {
      return XVerExtensionStatus.valid;
    }
    return XVerExtensionStatus.invalid;
  }

  /// HL7's getDefinition: a new StructureDefinition, differential only,
  /// for the extension [url]. HL7 also stamps today's date on it; that is
  /// left out here, since nothing in snapshot generation reads it and a
  /// clock makes the output differ run to run.
  Json? getDefinition(String url) {
    final u = url.replaceAll('%5Bx%5D', '[x]');
    final verSource = u.substring(20, 23);
    final verTarget = _majMin(context.version);
    final e = u.substring(54);
    final r = e.contains('.') ? e.substring(0, e.indexOf('.')) : e;
    final root = _list(verSource);
    if (root == null) return null;
    final path = _object(root, e) ?? _object(root, '$e[x]');
    final diff = <Json>[];
    final sd = <String, dynamic>{
      'resourceType': 'StructureDefinition',
      'url': u,
      'version': context.version,
      'name': 'Extension-$verSource-$e',
      'title': 'Extension Definition for $e for Version $verSource',
      'status': 'active',
      'experimental': false,
      'publisher': 'FHIR Project',
      'purpose':
          'Defined so the validator can validate cross version extensions '
          '(see http://hl7.org/fhir/versions.html#extensions)',
      'fhirVersion': context.version,
      'kind': 'complex-type',
      'abstract': false,
      'context': [
        <String, dynamic>{'type': 'element', 'expression': _head(e)},
      ],
      'type': 'Extension',
      'baseDefinition': 'http://hl7.org/fhir/StructureDefinition/Extension',
      'derivation': 'constraint',
      'differential': <String, dynamic>{'element': diff},
    };
    xverSourceVersion[sd] = verSource;
    xverWebPath[sd] =
        context.resourceNames.contains(r)
            ? _pathUrl(
              context.specUrl,
              '${r.toLowerCase()}-definitions.html#$e',
            )
            : 'https://hl7.org/fhir/versions.html#extensions';
    if (path == null) {
      throw StateError(
        'Internal error - attempt to define extension for $u when it is '
        'invalid',
      );
    }
    if (path.containsKey('types')) {
      diff
        ..add(<String, dynamic>{'path': 'Extension.extension', 'max': '0'})
        ..add(<String, dynamic>{'path': 'Extension.url', 'fixedUri': u});
      final val = <String, dynamic>{'path': 'Extension.value[x]', 'min': 1};
      diff.add(val);
      _populateTypes(path, val, verTarget);
    } else if (path.containsKey('elements')) {
      for (final i in _forceArray(path, 'elements')) {
        final apath = '$e.$i';
        final elt = _object(root, apath);
        if (elt != null) {
          _genExtensionContents(
            root,
            apath,
            verTarget,
            diff,
            '$i',
            elt,
            'Extension.extension',
          );
        }
      }
      diff
        ..add(<String, dynamic>{'path': 'Extension.url', 'fixedUri': u})
        ..add(<String, dynamic>{'path': 'Extension.value[x]', 'max': '0'});
    } else {
      throw StateError(
        'Internal error - attempt to define extension for $u when it is '
        'invalid',
      );
    }
    if (path['modifier'] == true) {
      diff.insert(0, <String, dynamic>{
        'path': 'Extension',
        'isModifier': true,
      });
    }
    return sd;
  }

  void _genExtensionContents(
    Json root,
    String apath,
    String verTarget,
    List<Json> diff,
    String i,
    Json elt,
    String epath,
  ) {
    final s = i.replaceAll('[x]', '');
    diff.add(<String, dynamic>{'path': epath, 'sliceName': s});
    if (elt.containsKey('types')) {
      diff
        ..add(<String, dynamic>{'path': '$epath.extension', 'max': '0'})
        ..add(<String, dynamic>{'path': '$epath.url', 'fixedUri': s});
      final val = <String, dynamic>{'path': '$epath.value[x]', 'min': 1};
      diff.add(val);
      _populateTypes(elt, val, verTarget);
    } else if (elt.containsKey('elements')) {
      for (final ic in _forceArray(elt, 'elements')) {
        final apathC = '$apath.$ic';
        final eltC = _object(root, apathC);
        if (eltC != null) {
          _genExtensionContents(
            root,
            apathC,
            verTarget,
            diff,
            '$ic',
            eltC,
            '$epath.extension',
          );
        }
      }
      diff
        ..add(<String, dynamic>{'path': '$epath.url', 'fixedUri': s})
        ..add(<String, dynamic>{'path': '$epath.value[x]', 'max': '0'});
    } else if (elt.containsKey('ref')) {
      // the content is a problem of context, but the sub-extension still
      // has to be identified
      diff.add(<String, dynamic>{'path': '$epath.url', 'fixedUri': s});
    } else {
      throw StateError('Internal error - unknown element $apath');
    }
  }

  void _populateTypes(Json path, Json val, String verTarget) {
    final types = listFor(val, 'type');
    for (final i in _forceArray(path, 'types')) {
      var s = '$i';
      if (s.startsWith('!')) continue;
      if (s.contains('(')) {
        final t = s.substring(0, s.indexOf('('));
        final tr = <String, dynamic>{'code': _translateDataType(verTarget, t)};
        types.add(tr);
        if (const {
          'canonical',
          'Reference',
          'CodeableReference',
        }.contains(tr['code'])) {
          s = s.substring(t.length + 1);
          final targets = listFor(tr, 'targetProfile');
          for (final p in s.substring(0, s.length - 1).split('|')) {
            if (p == 'Any') {
              targets.add('http://hl7.org/fhir/StructureDefinition/Resource');
            } else if (p.contains(',')) {
              for (final pp in p.split(',')) {
                if (context.resourceNames.contains(pp)) {
                  targets.add('http://hl7.org/fhir/StructureDefinition/$pp');
                }
              }
            } else if (context.resourceNames.contains(p)) {
              targets.add('http://hl7.org/fhir/StructureDefinition/$p');
            }
          }
          if (targets.isEmpty) tr.remove('targetProfile');
        }
      } else {
        types.add(<String, dynamic>{'code': _translateDataType(verTarget, s)});
      }
    }
  }

  /// HL7's translateDataType: R2 and R3 had no canonical or url type.
  static String _translateDataType(String v, String dt) {
    final r2 = v == '1.0' || v == '1.4';
    final r3 = v == '3.0';
    if ((r2 || r3) && (dt == 'canonical' || dt == 'url')) return 'uri';
    if (r2 && dt == 'uuid') return 'id';
    return dt;
  }

  /// HL7's VersionUtilities.getMajMin.
  static String _majMin(String version) {
    final parts = version.split('.');
    return parts.length < 2 ? version : '${parts[0]}.${parts[1]}';
  }

  static String _head(String id) =>
      id.contains('.') ? id.substring(0, id.lastIndexOf('.')) : id;
}
