// A port of HL7's TypeProfileRootMerger (org.hl7.fhir.r5.conformance.profile,
// hapifhir/org.hl7.fhir.core 0d7ce714): merges the root element of a data
// type profile into the element that uses the profile.
import 'package:fhir_validation/src/snapshot/ed.dart';
import 'package:fhir_validation/src/snapshot/messages.dart';
import 'package:fhir_validation/src/snapshot/profile_utilities.dart';

/// HL7's TypeProfileRootMerger.
class TypeProfileRootMerger {
  /// A merger reading definitions through [pu].
  TypeProfileRootMerger(this.pu);

  /// The utilities.
  final ProfileUtilities pu;

  /// Whether everything in the type profile's root was merged.
  bool complete = true;

  /// Merges [typeProfile]'s root into [element].
  Future<List<SnapshotMessage>> merge(
    Json element,
    Json typeProfile,
    String path,
  ) async {
    final snap = snapshotOf(typeProfile);
    if (snap.isEmpty) return [];
    final typeRoot = snap[0];
    final core = await pu.fetchTypeDefinition(typeProfile['type'] as String);
    final coreSnap = core == null ? <Json>[] : snapshotOf(core);
    final coreRoot = coreSnap.isEmpty ? <String, dynamic>{} : coreSnap[0];
    return mergeRoot(
      element,
      typeRoot,
      coreRoot,
      typeProfile['url'] as String?,
      path,
    );
  }

  /// HL7's merge(element, typeRoot, coreRoot, profileUrl, path).
  Future<List<SnapshotMessage>> mergeRoot(
    Json element,
    Json typeRoot,
    Json coreRoot,
    String? profileUrl,
    String path,
  ) async {
    final issues = <SnapshotMessage>[];
    complete = true;
    void error(String key, List<Object?> args) => issues.add(
      SnapshotMessage(path, formatMessage(key, args), SnapshotSeverity.error),
    );
    if (typeRoot.hasSlicing) {
      error('SNAPSHOT_TYPE_ROOT_SLICING', [profileUrl, path]);
    }
    for (final c in listOf(typeRoot, 'code')) {
      if (!listOf(element, 'code').any(
        (t) => t['system'] == c['system'] && t['code'] == c['code'],
      )) {
        listFor(element, 'code').add(deepCopy(c));
      }
    }
    if (typeRoot.hasMin && (!element.hasMin || typeRoot.min > element.min)) {
      element.min = typeRoot.min;
    }
    if (typeRoot.hasMax &&
        (!element.hasMax || _maxAsInt(typeRoot.max) < _maxAsInt(element.max))) {
      element.max = typeRoot.max;
    }
    if (choiceKey(typeRoot, 'defaultValue') != null) {
      if (choiceKey(element, 'defaultValue') == null) {
        copyChoice(element, typeRoot, 'defaultValue');
      } else if (!sameChoice(element, typeRoot, 'defaultValue')) {
        error('SNAPSHOT_TYPE_ROOT_DEFAULT_CONFLICT', [profileUrl, path]);
      }
    }
    _mergeFixedOrPattern(element, typeRoot, profileUrl, path, issues);
    for (final (field, sign) in const [('minValue', 1), ('maxValue', -1)]) {
      final tk = choiceKey(typeRoot, field);
      if (tk == null) continue;
      final ek = choiceKey(element, field);
      if (ek == null) {
        copyChoice(element, typeRoot, field);
      } else {
        final c = compareValues(tk, typeRoot[tk], ek, element[ek]);
        if (c == null) {
          issues.add(
            SnapshotMessage(
              path,
              formatMessage('SNAPSHOT_TYPE_ROOT_VALUE_UNCOMPARABLE', [
                profileUrl,
                path,
                field,
                _describe(tk, typeRoot[tk]),
                _describe(ek, element[ek]),
              ]),
              SnapshotSeverity.warning,
            ),
          );
        } else if (sign > 0 ? c > 0 : c < 0) {
          copyChoice(element, typeRoot, field);
        }
      }
    }
    if (typeRoot['maxLength'] != null &&
        (element['maxLength'] == null ||
            (typeRoot['maxLength'] as num) < (element['maxLength'] as num))) {
      element['maxLength'] = typeRoot['maxLength'];
    }
    for (final inv in listOf(typeRoot, 'constraint')) {
      // not something the type profile added
      if (listOf(coreRoot, 'constraint').any((c) => c['key'] == inv['key'])) {
        continue;
      }
      Json? existing;
      for (final c in listOf(element, 'constraint')) {
        if (c['key'] == inv['key']) {
          existing = c;
          break;
        }
      }
      if (existing == null) {
        final ninv = deepCopy(inv);
        if (ninv['source'] == null) ninv['source'] = profileUrl;
        listFor(element, 'constraint').add(ninv);
      } else if (existing['expression'] is String &&
          inv['expression'] is String &&
          (existing['expression'] as String).trim() !=
              (inv['expression'] as String).trim()) {
        error('SNAPSHOT_TYPE_ROOT_CONSTRAINT_CONFLICT', [
          profileUrl,
          path,
          inv['key'],
          inv['expression'],
          existing['expression'],
        ]);
      }
    }
    if (typeRoot['mustHaveValue'] == true) element['mustHaveValue'] = true;
    if (typeRoot['mustSupport'] == true) element['mustSupport'] = true;
    final tva = typeRoot['valueAlternatives'] as List<dynamic>?;
    if (tva != null && tva.isNotEmpty) {
      final eva = element['valueAlternatives'] as List<dynamic>?;
      if (eva == null || eva.isEmpty) {
        element['valueAlternatives'] = deepCopy(tva);
      } else {
        eva.removeWhere((ct) => !tva.contains(ct));
        dropEmpty(element, 'valueAlternatives');
      }
    }
    for (final m in listOf(typeRoot, 'mapping')) {
      final map = _mappingDelta(m, coreRoot);
      if (map != null &&
          !listOf(element, 'mapping').any(
            (x) => x['identity'] == m['identity'] && x['map'] == map,
          )) {
        listFor(element, 'mapping').add(deepCopy(m)..['map'] = map);
      }
    }
    final tb = typeRoot['binding'] as Json?;
    if (tb != null && !deepEquals(tb, coreRoot['binding'])) {
      final eb = element['binding'] as Json?;
      if (eb != null &&
          eb['strength'] == 'required' &&
          !await _sameBinding(eb, tb)) {
        // the element keeps its required binding, and the type profile's
        // binding applies through the type profile
        complete = false;
      } else if (eb != null && await _sameBinding(eb, tb)) {
        final vs = eb['valueSet'];
        _mergeBinding(element, tb);
        final nb = element['binding'] as Json;
        if (vs == null) {
          nb.remove('valueSet');
        } else {
          nb['valueSet'] = vs;
        }
      } else {
        _mergeBinding(element, tb);
      }
    }
    return issues;
  }

  void _mergeFixedOrPattern(
    Json element,
    Json typeRoot,
    String? profileUrl,
    String path,
    List<SnapshotMessage> issues,
  ) {
    final tf = choiceKey(typeRoot, 'fixed');
    final tp = choiceKey(typeRoot, 'pattern');
    if (tf == null && tp == null) return;
    final tk = tf ?? tp!;
    final ef = choiceKey(element, 'fixed');
    final ep = choiceKey(element, 'pattern');
    if (ef == null && ep == null) {
      copyPrim(element, typeRoot, tk);
    } else {
      final ek = ef ?? ep!;
      // HL7 compares the values, whatever they are held as
      final sameValue =
          ek.substring(ef != null ? 5 : 7) ==
              tk.substring(tf != null ? 5 : 7) &&
          deepEquals(element[ek], typeRoot[tk]) &&
          deepEquals(element['_$ek'], typeRoot['_$tk']);
      if (!sameValue) {
        issues.add(
          SnapshotMessage(
            path,
            formatMessage('SNAPSHOT_TYPE_ROOT_FIXED_CONFLICT', [
              profileUrl,
              path,
              if (tf != null) 'fixed' else 'pattern',
              if (ef != null) 'fixed' else 'pattern',
            ]),
            SnapshotSeverity.error,
          ),
        );
      } else if (tf != null && ef == null) {
        removeChoice(element, 'pattern');
        copyPrim(element, typeRoot, tf);
      }
    }
  }

  Future<bool> _sameBinding(Json b1, Json b2) async =>
      b1['strength'] == b2['strength'] &&
      await _sameValueSet(b1['valueSet'] as String?, b2['valueSet'] as String?);

  Future<bool> _sameValueSet(String? vs1, String? vs2) async {
    if (vs1 == vs2) return true;
    if (vs1 == null || vs2 == null) return false;
    String noVersion(String u) =>
        u.contains('|') ? u.substring(0, u.indexOf('|')) : u;
    final u1 = noVersion(vs1);
    if (u1 != noVersion(vs2)) return false;
    // same url, different versions
    if (vs1.contains('|') && vs2.contains('|')) return false;
    final version =
        vs1.contains('|')
            ? vs1.substring(vs1.indexOf('|') + 1)
            : vs2.substring(vs2.indexOf('|') + 1);
    final vs = await pu.context.fetchResource(u1);
    return vs != null && version == vs['version'];
  }

  void _mergeBinding(Json element, Json typeBinding) {
    final nb =
        (element['binding'] is Json
              ? deepCopy(element['binding'] as Json)
              : <String, dynamic>{})
          ..remove('extension')
          ..remove('description')
          ..remove('_description');
    for (final ext in extensionsOf(typeBinding)) {
      listFor(nb, 'extension').add(deepCopy(ext));
    }
    if (typeBinding['strength'] != null) {
      nb['strength'] = typeBinding['strength'];
    }
    if (typeBinding['description'] != null) {
      nb['description'] = typeBinding['description'];
    }
    if (hasPrim(typeBinding, 'valueSet')) {
      copyPrim(nb, typeBinding, 'valueSet');
    }
    for (final ab in listOf(typeBinding, 'additional')) {
      final add = listFor(nb, 'additional');
      final i = add.indexWhere(
        (t) =>
            t is Json &&
            t['valueSet'] == ab['valueSet'] &&
            t['purpose'] == ab['purpose'],
      );
      if (i == -1) {
        add.add(deepCopy(ab));
      } else {
        add[i] = deepCopy(ab);
      }
    }
    element['binding'] = nb;
  }

  String? _mappingDelta(Json m, Json coreRoot) {
    for (final cm in listOf(coreRoot, 'mapping')) {
      if (cm['identity'] == m['identity'] && cm['map'] != null) {
        if (cm['map'] == m['map']) return null;
        final mm = m['map'];
        if (mm is String && mm.startsWith('${cm['map']},')) {
          return mm.substring((cm['map'] as String).length + 1);
        }
      }
    }
    return m['map'] as String?;
  }

  /// HL7's describe: a Quantity as its value and unit, a primitive as its
  /// value, anything else as its type. [key] is the minValue[x] or
  /// maxValue[x] key, whose suffix is the type.
  static String _describe(String key, Object? v) {
    final type = key.substring('minValue'.length);
    if (type == 'Quantity' && v is Json) {
      final unit = v['code'] ?? v['unit'] ?? '';
      return '${v['value']} $unit';
    }
    if (v is Map || v is List) return type;
    return '$v';
  }

  static int _maxAsInt(String? max) {
    if (max == null || max == '*') return 0x7fffffff;
    return int.tryParse(max) ?? 0x7fffffff;
  }

  /// HL7's compareValues: the order of two minValue/maxValue values, given
  /// their JSON keys ([k1], [k2]), or null when they cannot be compared.
  static int? compareValues(String k1, Object? v1, String k2, Object? v2) {
    String typeOf(String k) {
      for (final p in const ['minValue', 'maxValue', 'fixed', 'pattern']) {
        if (k.startsWith(p)) return k.substring(p.length);
      }
      return k;
    }

    final t1 = typeOf(k1);
    final t2 = typeOf(k2);
    const numeric = {'Integer', 'Integer64', 'Decimal'};
    if (numeric.contains(t1) && numeric.contains(t2)) {
      final n1 = num.tryParse('$v1');
      final n2 = num.tryParse('$v2');
      if (n1 != null && n2 != null) return n1.compareTo(n2);
      return null;
    }
    if (t1 == 'Quantity' && t2 == 'Quantity' && v1 is Json && v2 is Json) {
      final sameUnits =
          v1['code'] != null || v2['code'] != null
              ? v1['system'] == v2['system'] && v1['code'] == v2['code']
              : v1['unit'] == v2['unit'];
      if (sameUnits && v1['value'] != null && v2['value'] != null) {
        return (v1['value'] as num).compareTo(v2['value'] as num);
      }
      return null;
    }
    const dates = {'Date', 'DateTime', 'Instant'};
    if (dates.contains(t1) && t1 == t2) {
      // a partial date stands for its first moment, as HL7's getValue
      DateTime? parse(Object? v) {
        final t = '$v';
        return DateTime.tryParse(
          RegExp(r'^\d{4}$').hasMatch(t)
              ? '$t-01-01'
              : RegExp(r'^\d{4}-\d{2}$').hasMatch(t)
              ? '$t-01'
              : t,
        );
      }

      final d1 = parse(v1);
      final d2 = parse(v2);
      return d1 == null || d2 == null ? null : d1.compareTo(d2);
    }
    if (t1 == 'Time' && t2 == 'Time') {
      return v1 == null || v2 == null ? null : '$v1'.compareTo('$v2');
    }
    return null;
  }
}
