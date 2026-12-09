// A port of HL7's DefinitionNavigator (org.hl7.fhir.r5.utils,
// hapifhir/org.hl7.fhir.core 89a4df6d): walks a StructureDefinition's
// differential or snapshot as a tree of children and slices. Ported: what
// SnapshotGenerationPreProcessor uses (the constructors, current, children,
// slices, childByName, childByPath, hasChildren, hasSlices, sliced,
// getSlicing, getManualType, names and paths). Not ported: the typed
// children (hasTypeChildren, childrenFromType), which nothing in snapshot
// generation calls.
import 'package:fhir_validation/src/snapshot/ed.dart';
import 'package:fhir_validation/src/snapshot/messages.dart';
import 'package:fhir_validation/src/snapshot/profile_utilities.dart';

/// HL7's DefinitionNavigator.
class DefinitionNavigator {
  /// HL7's DefinitionNavigator(context, structure, diff, followTypes): the
  /// root of [structure].
  DefinitionNavigator(
    this.utils,
    this.structure, {
    required this.diff,
    required this.followTypes,
  }) : index = 0 {
    if (!diff && !hasSnapshot(structure)) {
      throw DefinitionException('Snapshot required');
    }
    if (diff) {
      // HL7: "fragile?"
      globalPath = structure['type'] as String? ?? '';
      final l = _list();
      indexMatches = l.isNotEmpty && globalPath == l[0].path;
    } else {
      indexMatches = true;
      globalPath = current()!.path;
    }
    localPath = globalPath;
    names.add(nameTail());
  }

  DefinitionNavigator._child(
    this.utils,
    this.structure,
    this.diff,
    this.followTypes,
    this.index,
    this.globalPath,
    this.localPath,
    List<String> parentNames,
    String? type,
  ) : indexMatches = true {
    if (type == null) {
      for (final name in parentNames) {
        names.add('$name.${nameTail()}');
      }
    } else {
      names
        ..addAll(parentNames)
        ..add(type);
    }
  }

  /// HL7's DefinitionNavigator(other, followTypes): [other] again with
  /// [followTypes] changed. As in HL7, its children, slices, names and
  /// level are not carried over.
  DefinitionNavigator.copy(
    DefinitionNavigator other, {
    required this.followTypes,
  }) : utils = other.utils,
       structure = other.structure,
       index = other.index,
       diff = other.diff,
       globalPath = other.globalPath,
       localPath = other.localPath,
       indexMatches = other.indexMatches,
       _typeOfChildren = other._typeOfChildren,
       _inlineChildren = other._inlineChildren,
       _manualSlice = other._manualSlice,
       manualType = other.manualType;

  // HL7: "this is arbitrary, but we get 20 levels deep, we decide that
  // we've run into a infinite loop somehow, and go bang"
  static const _levelLimit = 20;

  /// The generator, for its context's fetches.
  final ProfileUtilities utils;

  /// The StructureDefinition walked.
  final Json structure;

  /// The index of [current] in the element list.
  final int index;

  /// Whether the differential is walked, rather than the snapshot.
  final bool diff;

  /// Whether an element with no children of its own walks into its type.
  final bool followTypes;

  /// Whether [index] names an element (false for a differential that does
  /// not start at the root).
  late final bool indexMatches;

  /// The path from the root, through types followed.
  late final String globalPath;

  /// The element's path in [structure].
  late final String localPath;

  /// HL7's getNames.
  final List<String> names = [];

  List<DefinitionNavigator>? _children;
  List<DefinitionNavigator>? _slices;
  // ignore: unused_field
  Json? _typeOfChildren;
  bool _inlineChildren = false;
  // ignore: unused_field
  bool _childrenFromReference = false;
  Json? _manualSlice;

  /// HL7's getManualType: the type a choice's slice was given from its
  /// name, when it states none.
  Json? manualType;
  int _level = 0;

  List<Json> _list() =>
      diff ? differentialOf(structure) : snapshotOf(structure);

  /// HL7's current: the element, or null.
  Json? current() => indexMatches ? _list()[index] : null;

  /// HL7's slices.
  Future<List<DefinitionNavigator>> slices() async {
    if (_children == null) await _loadChildren();
    return _slices ?? const [];
  }

  /// HL7's children.
  Future<List<DefinitionNavigator>> children() async {
    if (_children == null) await _loadChildren();
    return _children!;
  }

  Future<void> _loadChildren() async {
    if (_level > _levelLimit) {
      throw StateError('Level limit reached @ $_level: $globalPath');
    }
    final children = _children = [];
    var prefix = '$localPath.';
    final nameMap = <String, DefinitionNavigator>{};
    var workingIndex = index;
    final curr = current();
    final list = _list();
    if (curr != null && curr.hasContentReference) {
      if (!(workingIndex < list.length - 1 &&
          list[workingIndex + 1].path.startsWith(prefix))) {
        var ref = curr.contentReference!;
        if (ref.contains('#')) ref = ref.substring(ref.indexOf('#') + 1);
        _childrenFromReference = true;
        prefix = ref;
        workingIndex = _getById(list, ref);
      }
    }
    DefinitionNavigator? last;
    String? polymorphicRoot;
    DefinitionNavigator? polymorphicDN;
    for (
      var i = indexMatches ? workingIndex + 1 : workingIndex;
      i < list.length;
      i++
    ) {
      final path = list[i].path;
      if (path.startsWith(prefix)) {
        if (!path.substring(prefix.length).contains('.')) {
          final dn = DefinitionNavigator._child(
            utils,
            structure,
            diff,
            followTypes,
            i,
            '$globalPath.${tail(path)}',
            path,
            names,
            null,
          );
          last = dn;
          if (nameMap.containsKey(path)) {
            final master = nameMap[path]!;
            final cm = master.current()!;
            if (!diff && !cm.hasSlicing) {
              final cmPath = cm.path;
              final isExtension =
                  cmPath.endsWith('.extension') ||
                  cmPath.endsWith('.modifierExtension');
              if (!isExtension) {
                throw DefinitionException(
                  'Found slices with no slicing details at '
                  '${dn.current()!.path}',
                );
              }
            }
            (master._slices ??= []).add(dn);
          } else if (polymorphicRoot != null &&
              path.startsWith(polymorphicRoot) &&
              !path.substring(polymorphicRoot.length).contains('.')) {
            final pdn = polymorphicDN!;
            if (pdn._slices == null) {
              pdn
                .._slices = []
                .._manualSlice = {
                  'discriminator': [
                    <String, dynamic>{'type': 'type', 'path': r'$this'},
                  ],
                  'ordered': false,
                  'rules': 'closed',
                };
            }
            pdn._slices!.add(dn);
            if (!dn.current()!.hasType) {
              final t = path.substring(polymorphicRoot.length);
              var sd = await utils.fetchTypeDefinition(t);
              sd ??= await utils.fetchTypeDefinition(uncapitalize(t));
              if (sd != null)
                dn.manualType = <String, dynamic>{'code': sd['type']};
            }
          } else if (dn.current()!.hasSliceName) {
            if (diff && tail(dn.current()!.path) == 'extension') {
              // a fake wrapper for a placeholder element
              final vsd = <String, dynamic>{
                'differential': {
                  'element': [_makeExtensionDefinitionElement(path)],
                },
              };
              final master = DefinitionNavigator._child(
                utils,
                vsd,
                diff,
                followTypes,
                0,
                '$globalPath.${tail(path)}',
                path,
                names,
                null,
              );
              nameMap[path] = master;
              children.add(master);
              master._slices = [dn];
            } else {
              throw DefinitionException(
                formatMessage('DN_SLICE_NO_DEFINITION', [path]),
              );
            }
          } else {
            nameMap[path] = dn;
            children.add(dn);
            if (diff && path.endsWith('[x]')) {
              polymorphicRoot = path.substring(0, path.length - 3);
              polymorphicDN = dn;
            } else {
              polymorphicRoot = null;
              polymorphicDN = null;
            }
          }
        } else if (last == null || !path.startsWith(last.localPath)) {
          final dn = DefinitionNavigator._child(
            utils,
            structure,
            diff,
            followTypes,
            i,
            '$globalPath.${tail(path)}',
            path,
            names,
            null,
          );
          nameMap[path] = dn;
          children.add(dn);
        }
      } else if (path.length < prefix.length) {
        break;
      }
    }
    if (children.isEmpty && (current()?.hasContentReference ?? false)) {
      throw StateError('What?');
    }
    _inlineChildren = children.isNotEmpty;
    if (children.isEmpty && followTypes) {
      final ed = current()!;
      if (ed.types.length != 1) return; // HL7: "what to do?"
      final tr = ed.types[0];
      Json? sdt;
      if (tr.profiles.length > 1) {
        return;
      } else if (tr.profiles.length == 1) {
        sdt = await utils.fetchStructureDefinition(tr.profiles[0]);
      } else {
        sdt = await utils.fetchTypeDefinition(tr.workingCode);
      }
      if (sdt == null) return;
      final tl = diff ? differentialOf(sdt) : snapshotOf(sdt);
      for (var i = 0; i < tl.length; i++) {
        final edt = tl[i];
        if ('.'.allMatches(edt.path).length == 1) {
          children.add(
            DefinitionNavigator._child(
              utils,
              sdt,
              diff,
              followTypes,
              i,
              '$globalPath.${tail(edt.path)}',
              edt.path,
              names,
              null,
            ),
          );
        }
      }
    }
    for (final dn in children) {
      dn._level = _level + 1;
    }
  }

  // HL7's getById, which compares paths
  static int _getById(List<Json> list, String ref) {
    for (var i = 0; i < list.length; i++) {
      if (ref == list[i].path) return i;
    }
    return -1;
  }

  static Json _makeExtensionDefinitionElement(String path) => {
    'path': path,
    'slicing': {
      'discriminator': [
        <String, dynamic>{'type': 'value', 'path': 'url'},
      ],
      'ordered': false,
      'rules': 'open',
    },
  };

  /// HL7's nameTail.
  String nameTail() => tail(localPath);

  /// HL7's getId.
  String getId() {
    final c = current();
    if (c == null) return localPath;
    return c.hasSliceName ? '${c.path}:${c.sliceName}' : c.path;
  }

  @override
  String toString() => getId();

  /// HL7's sliced.
  bool sliced() {
    if (_manualSlice != null) return true;
    final c = current();
    return c != null && c.hasSlicing;
  }

  /// HL7's childByPath.
  Future<DefinitionNavigator?> childByPath(String path) async {
    for (final child in await children()) {
      if (child.globalPath == path) return child;
    }
    return null;
  }

  /// HL7's hasChildren.
  Future<bool> hasChildren() async => (await children()).isNotEmpty;

  /// HL7's hasSlices.
  bool hasSlices() => sliced() && (_slices?.isNotEmpty ?? false);

  /// HL7's hasInlineChildren.
  Future<bool> hasInlineChildren() async {
    if (_children == null) await _loadChildren();
    return _inlineChildren;
  }

  /// HL7's childByName: the child named [name], or the choice child
  /// `[name][x]`.
  Future<DefinitionNavigator?> childByName(String name) async {
    for (final child in await children()) {
      final n = tail(child.current()!.path);
      if (n == name) return child;
      if (n.startsWith('$name[x]')) return child;
    }
    return null;
  }

  /// HL7's isManualSliced.
  bool isManualSliced() => _manualSlice != null;

  /// HL7's getSlicing.
  Json? getSlicing() => _manualSlice ?? current()?.slicing;
}
