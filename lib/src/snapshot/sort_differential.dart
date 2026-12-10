// A port of HL7's ProfileUtilities.sortDifferential
// (org.hl7.fhir.r5.conformance.profile, hapifhir/org.hl7.fhir.core
// 0d7ce714): puts a differential's elements in the order of the base's
// snapshot.
import 'package:fhir_validation/src/snapshot/ed.dart';
import 'package:fhir_validation/src/snapshot/messages.dart';
import 'package:fhir_validation/src/snapshot/profile_utilities.dart';

const _maxRecursionLimit = 10;

class _Holder {
  _Holder(this.self, [this.placeHolder = false]);

  final Json self;
  final bool placeHolder;
  int baseIndex = 0;
  final List<_Holder> children = [];
}

class _Comparer {
  _Comparer(
    this.src,
    this.snapshot,
    String? base,
    this.prefixLength,
    this.name,
    this.baseName,
  ) : base =
          base != null && ProfileUtilities.isAbsoluteUrl(base)
              ? base.substring(base.lastIndexOf('/') + 1)
              : (base ?? '');

  final Json src;
  final List<Json> snapshot;
  final String base;
  final int prefixLength;
  final String? name;
  final String? baseName;
  final Set<String> errors = {};

  int find(String op, bool mandatory) {
    var path = op;
    var lc = 0;
    var actual = base + path.substring(prefixLength);
    for (var i = 0; i < snapshot.length; i++) {
      final p = snapshot[i].path;
      if (p == actual) return i;
      if (p.endsWith('[x]') &&
          actual.startsWith(p.substring(0, p.length - 3)) &&
          !actual.endsWith('[x]') &&
          !actual.substring(p.length - 3).contains('.')) {
        return i;
      }
      if (actual.endsWith('[x]') &&
          p.startsWith(actual.substring(0, actual.length - 3)) &&
          !p.substring(actual.length - 3).contains('.')) {
        return i;
      }
      if (path.startsWith('$p.') && snapshot[i].hasContentReference) {
        final ref = snapshot[i].contentReference!;
        if (ref.substring(1, 2).toUpperCase() == ref.substring(1, 2)) {
          actual =
              base +
              '${ref.substring(1)}.${path.substring(p.length + 1)}'.substring(
                prefixLength,
              );
        } else if (ref.startsWith('http:')) {
          actual =
              base +
              '${ref.substring(ref.indexOf('#') + 1)}.'
                      '${path.substring(p.length + 1)}'
                  .substring(prefixLength);
        } else {
          actual =
              base +
              '${path.substring(0, path.indexOf('.') + 1)}${ref.substring(1)}.'
                      '${path.substring(p.length + 1)}'
                  .substring(prefixLength);
        }
        path = actual;
        // HL7 sets i = 0 and the loop's i++ then starts at 1
        i = 0;
        lc++;
        if (lc > _maxRecursionLimit) {
          throw DefinitionException(
            'Internal recursion detection: find() loop path recursion > '
            '$_maxRecursionLimit - check paths are valid (for path '
            '$path/$op)',
          );
        }
      }
    }
    if (mandatory) {
      errors.add(
        prefixLength == 0
            ? 'Differential contains path $path which is not found in the '
                'base $baseName'
            : 'Differential contains path $path which is actually $actual, '
                'which is not found in the in base $baseName',
      );
    }
    return 0;
  }
}

/// HL7's sortDifferential.
extension SortDifferential on ProfileUtilities {
  /// Sorts [diff]'s differential into [base]'s snapshot order, adding to
  /// [errors] what cannot be placed.
  Future<void> sortDifferential(
    Json base,
    Json diff,
    String? name,
    List<String> errors,
    bool errorIfChanges,
  ) async {
    final diffList = differentialOf(diff);
    final original = [...diffList];
    final lastCount = diffList.length;
    if (diffList.isEmpty) return;
    _Holder edh;
    var i = 0;
    if (diffList[0].path.contains('.')) {
      edh = _Holder(<String, dynamic>{
        'path': diffList[0].path.split('.')[0],
      }, true);
    } else {
      edh = _Holder(diffList[0]);
      i = 1;
    }
    _processElementsIntoTree(edh, i, diffList);
    final cmp = _Comparer(
      base,
      snapshotOf(base),
      '',
      0,
      name,
      base['type'] as String?,
    );
    await _sortElements(edh, cmp, errors);
    final newDiff = <Json>[];
    _writeElements(edh, newDiff);
    if (errorIfChanges) _compareDiffs(original, newDiff, errors);
    diffList
      ..clear()
      ..addAll(newDiff);
    if (lastCount != diffList.length) {
      errors.add(
        'Sort failed: counts differ; at least one of the paths in the '
        'differential is illegal',
      );
    }
  }

  void _compareDiffs(
    List<Json> diffList,
    List<Json> newDiff,
    List<String> errors,
  ) {
    if (diffList.length != newDiff.length) {
      final was = diffList.map(edString).join(', ');
      final now = newDiff.map(edString).join(', ');
      errors.add(
        'The diff list size changed when sorting - was ${diffList.length} is '
        'now ${newDiff.length} [$was]/[$now]',
      );
    } else {
      for (var i = 0; i < diffList.length; i++) {
        final e = diffList[i];
        if (newDiff[i].path != e.path) {
          errors.add(
            'The element ${e.hasId ? e.id : e.path} @diff[$i] is out of '
            'order (and maybe others after it)',
          );
          return;
        }
      }
    }
  }

  int _processElementsIntoTree(_Holder edh, int start, List<Json> list) {
    var i = start;
    final prefix = '${edh.self.path}.';
    while (i < list.length && list[i].path.startsWith(prefix)) {
      final p = list[i].path;
      // HL7 skips one character past the prefix here
      if (p.length > prefix.length + 1 &&
          p.substring(prefix.length + 1).contains('.')) {
        final newPath = prefix + p.substring(prefix.length).split('.')[0];
        final child = _Holder(<String, dynamic>{'path': newPath}, true);
        edh.children.add(child);
        i = _processElementsIntoTree(child, i, list);
      } else {
        final child = _Holder(list[i]);
        edh.children.add(child);
        i = _processElementsIntoTree(child, i + 1, list);
      }
    }
    return i;
  }

  Future<void> _sortElements(
    _Holder edh,
    _Comparer cmp,
    List<String> errors,
  ) async {
    if (edh.children.length == 1) {
      edh.children[0].baseIndex = cmp.find(edh.children[0].self.path, false);
    } else {
      // HL7's comparator finds each base index once, then compares them;
      // Collections.sort is stable, so this sort is too
      for (final c in edh.children) {
        if (c.baseIndex == 0) c.baseIndex = cmp.find(c.self.path, true);
      }
      _stableSort(edh.children);
    }
    for (final child in edh.children) {
      if (child.children.isNotEmpty) {
        final ccmp = await _getComparer(cmp, child);
        if (ccmp != null) await _sortElements(child, ccmp, errors);
      }
    }
  }

  void _stableSort(List<_Holder> list) {
    for (var i = 1; i < list.length; i++) {
      final x = list[i];
      var j = i - 1;
      while (j >= 0 && list[j].baseIndex > x.baseIndex) {
        list[j + 1] = list[j];
        j--;
      }
      list[j + 1] = x;
    }
  }

  static String _sdNs(String type) =>
      ProfileUtilities.isAbsoluteUrl(type)
          ? type
          : 'http://hl7.org/fhir/StructureDefinition/$type';

  static bool _isAbstract(String code) => const {
    'Element',
    'BackboneElement',
    'Resource',
    'DomainResource',
  }.contains(code);

  Future<String> _resolveType(String code) async {
    if (ProfileUtilities.isAbsoluteUrl(code)) {
      final sd = await findProfile(code);
      if (sd != null) return sd['type'] as String;
    }
    return code;
  }

  Future<_Comparer?> _getComparer(_Comparer cmp, _Holder child) async {
    final ed = cmp.snapshot[child.baseIndex];
    final self = child.self;
    final et = ed.types;
    final st = self.types;
    final childLength = self.path.length;
    if (et.isEmpty ||
        _isAbstract(et[0].workingCode) ||
        et[0].workingCode == ed.path) {
      if (et.isNotEmpty &&
          et[0].workingCode == 'Resource' &&
          st.isNotEmpty &&
          st[0].hasProfile) {
        if (st[0].profiles.length > 1) {
          throw DefinitionException(
            formatMessage(
              'UNHANDLED_SITUATION_RESOURCE_IS_PROFILED_TO_MORE_THAN_ONE_'
              'OPTION__CANNOT_SORT_PROFILE',
            ),
          );
        }
        var profile = await findProfile(st[0].profiles[0]);
        while (profile != null && profile['derivation'] == 'constraint') {
          profile = await findProfile(profile['baseDefinition'] as String?);
        }
        // this might happen before everything is loaded
        if (profile == null) return null;
        return _Comparer(
          profile,
          snapshotOf(profile),
          profile['type'] as String?,
          childLength,
          cmp.name,
          present(profile),
        );
      }
      return _Comparer(
        cmp.src,
        cmp.snapshot,
        cmp.base,
        cmp.prefixLength,
        cmp.name,
        cmp.name,
      );
    } else if (et[0].workingCode == 'Extension' &&
        st.length == 1 &&
        st[0].hasProfile) {
      final profile = await findProfile(st[0].profiles[0]);
      if (profile == null) return null;
      return _Comparer(
        profile,
        snapshotOf(profile),
        await _resolveType(et[0].workingCode),
        childLength,
        cmp.name,
        present(profile),
      );
    } else if (et.length == 1 && et[0].workingCode != '*') {
      final profile = await findProfile(_sdNs(et[0].workingCode));
      if (profile == null) {
        throw DefinitionException(
          formatMessage('UNABLE_TO_RESOLVE_PROFILE__IN_ELEMENT_', [
            _sdNs(et[0].workingCode),
            ed.path,
          ]),
        );
      }
      return _Comparer(
        profile,
        snapshotOf(profile),
        await _resolveType(et[0].workingCode),
        childLength,
        cmp.name,
        present(profile),
      );
    } else if (st.length == 1) {
      final profile = await findProfile(_sdNs(st[0].workingCode));
      if (profile == null) {
        throw DefinitionException(
          formatMessage('UNABLE_TO_RESOLVE_PROFILE__IN_ELEMENT_', [
            _sdNs(et[0].workingCode),
            ed.path,
          ]),
        );
      }
      return _Comparer(
        profile,
        snapshotOf(profile),
        st[0].workingCode,
        childLength,
        cmp.name,
        present(profile),
      );
    } else if (ed.path.endsWith('[x]') && !self.path.endsWith('[x]')) {
      final edLastNode = tail(ed.path);
      final childLastNode = tail(self.path);
      var p = childLastNode.substring(edLastNode.length - 3);
      if (await isPrimitive(uncapitalize(p))) p = uncapitalize(p);
      final sd = await findProfile(_sdNs(p));
      if (sd == null) {
        throw DefinitionException(
          formatMessage('UNABLE_TO_FIND_PROFILE__AT_', [p, ed.id]),
        );
      }
      return _Comparer(
        sd,
        snapshotOf(sd),
        p,
        childLength,
        cmp.name,
        present(sd),
      );
    } else if (st.isNotEmpty && st[0].workingCode == 'Reference') {
      for (final t in st) {
        if (t.workingCode != 'Reference') {
          throw DefinitionException(
            formatMessage(
              'CANT_HAVE_CHILDREN_ON_AN_ELEMENT_WITH_A_POLYMORPHIC_TYPE__YOU_'
              'MUST_SLICE_AND_CONSTRAIN_THE_TYPES_FIRST_SORTELEMENTS_',
              [ed.path, typeCode(et)],
            ),
          );
        }
      }
      final profile = await findProfile(_sdNs(et[0].workingCode));
      return _Comparer(
        profile!,
        snapshotOf(profile),
        et[0].workingCode,
        childLength,
        cmp.name,
        present(profile),
      );
    } else if (st.isEmpty && et[0].workingCode == 'Reference') {
      for (final t in et) {
        if (t.workingCode != 'Reference') {
          throw DefinitionException(
            formatMessage('NOT_HANDLED_YET_SORTELEMENTS_', [
              ed.path,
              typeCode(et),
            ]),
          );
        }
      }
      final profile = await findProfile(_sdNs(et[0].workingCode));
      return _Comparer(
        profile!,
        snapshotOf(profile),
        et[0].workingCode,
        childLength,
        cmp.name,
        present(profile),
      );
    }
    final profile = await findProfile(_sdNs('Element'));
    if (profile == null) {
      throw DefinitionException(
        formatMessage('UNABLE_TO_RESOLVE_PROFILE__IN_ELEMENT_', [
          _sdNs(et[0].workingCode),
          ed.path,
        ]),
      );
    }
    return _Comparer(
      profile,
      snapshotOf(profile),
      'Element',
      childLength,
      cmp.name,
      present(profile),
    );
  }

  void _writeElements(_Holder edh, List<Json> list) {
    if (!edh.placeHolder) list.add(edh.self);
    for (final child in edh.children) {
      _writeElements(child, list);
    }
  }
}
