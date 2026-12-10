// A port of HL7's SnapshotGenerationPreProcessor
// (org.hl7.fhir.r5.conformance.profile, hapifhir/org.hl7.fhir.core
// 89a4df6d): readies a differential for snapshot generation. It marks the
// differential's extensions with their source and merges each additional
// base (structuredefinition-additionalBase) into the differential, so a
// profile can conform to more than one base. Not ported: trimSnapshot and
// supplementMissingDiffElements, which snapshot generation does not call.
import 'package:fhir_validation/src/snapshot/definition_navigator.dart';
import 'package:fhir_validation/src/snapshot/ed.dart';
import 'package:fhir_validation/src/snapshot/messages.dart';
import 'package:fhir_validation/src/snapshot/profile_utilities.dart';

const _extAdditionalBase =
    'http://hl7.org/fhir/StructureDefinition/structuredefinition-additionalBase';

/// HL7's SnapshotGenerationPreProcessor.
class SnapshotGenerationPreProcessor {
  /// A preprocessor for [utils].
  SnapshotGenerationPreProcessor(this.utils);

  /// The utilities.
  final ProfileUtilities utils;

  /// HL7's process: marks [diff]'s extensions with their source and
  /// merges any additional bases of [srcOriginal] into [diff], in place.
  Future<void> process(List<Json> diff, Json srcOriginal) async {
    final srcWrapper = _shallowClone(srcOriginal, diff);
    for (final ed in diff) {
      utils.markExtensions(ed, false, srcWrapper);
    }
    if (hasExtension(srcWrapper, _extAdditionalBase)) {
      insertMissingSparseElements(diff, _typeName(srcWrapper));
      for (final ext in extensionsOf(srcWrapper)) {
        if (ext['url'] != _extAdditionalBase) continue;
        final url = extensionValue(ext);
        final ab = await utils.fetchStructureDefinition(url);
        if (ab == null) {
          throw DefinitionException("Unable to find additional base '$url'");
        }
        if (srcWrapper['type'] != ab['type']) {
          throw DefinitionException('Type mismatch');
        }
        // HL7 processes the additional base's own differential, in place
        final abDiff = _liveDifferential(ab);
        final abpp = SnapshotGenerationPreProcessor(utils);
        await abpp.process(abDiff, ab);
        abpp.insertMissingSparseElements(abDiff, _typeName(srcWrapper));
        await _mergeElementsFromAdditionalBase(srcWrapper, ab);
      }
    }
  }

  // HL7's shallowClone: the profile's identity and extensions, with the
  // differential being processed
  static Json _shallowClone(Json src, List<Json> diff) => {
    'resourceType': 'StructureDefinition',
    if (src['url'] != null) 'url': src['url'],
    if (src['version'] != null) 'version': src['version'],
    if (src['type'] != null) 'type': src['type'],
    if (src['derivation'] != null) 'derivation': src['derivation'],
    if (src['baseDefinition'] != null) 'baseDefinition': src['baseDefinition'],
    if (src['extension'] != null) 'extension': src['extension'],
    'differential': <String, dynamic>{'element': diff},
  };

  // StructureDefinition.getDifferential().getElement(): made if absent,
  // the live list
  static List<Json> _liveDifferential(Json sd) {
    final d = (sd['differential'] ??= <String, dynamic>{}) as Json;
    return (d['element'] ??= <dynamic>[]) is List<Json>
        ? d['element'] as List<Json>
        : (d['element'] as List).cast<Json>();
  }

  // StructureDefinition.getTypeName
  static String _typeName(Json sd) {
    final t = sd['type'] as String? ?? '';
    return sd['kind'] == 'logical' && t.contains('/')
        ? t.substring(t.lastIndexOf('/') + 1)
        : t;
  }

  static String _versionedUrl(Json sd) =>
      sd['version'] != null ? '${sd['url']}|${sd['version']}' : '${sd['url']}';

  Future<void> _mergeElementsFromAdditionalBase(
    Json sourceSD,
    Json baseSD,
  ) async {
    final sourceDiff = differentialOf(sourceSD);
    final baseDiff = _liveDifferential(baseSD);
    final output = <Json>[
      await _mergeElementDefinitions(
        _firstRep(baseDiff),
        _firstRep(sourceDiff),
        baseSD,
      ),
    ];
    final base = DefinitionNavigator(
      utils,
      baseSD,
      diff: true,
      followTypes: false,
    );
    final source = DefinitionNavigator(
      utils,
      sourceSD,
      diff: true,
      followTypes: false,
    );
    final sdt = await utils.fetchTypeDefinition(sourceSD['type'] as String);
    if (sdt == null) {
      throw DefinitionException('Unknown type ${sourceSD['type']}');
    }
    final children = await utils.getChildMap(
      sdt,
      snapshotOf(sdt).first,
      false,
    );
    await _mergeElements(output, base, source, children, baseSD);
    sourceDiff
      ..clear()
      ..addAll(output);
  }

  // getElementFirstRep: the first element, made if the list is empty
  static Json _firstRep(List<Json> list) {
    if (list.isEmpty) list.add(<String, dynamic>{});
    return list.first;
  }

  Future<void> _mergeElements(
    List<Json> output,
    DefinitionNavigator? base,
    DefinitionNavigator? source,
    SourcedChildDefinitions children,
    Json baseSD,
  ) async {
    for (final child in children.list) {
      final name = tail(child.path);
      final baseChild = base == null ? null : await base.childByName(name);
      final sourceChild =
          source == null ? null : await source.childByName(name);
      if (baseChild != null && sourceChild != null) {
        if (!baseChild.hasSlices() && !sourceChild.hasSlices()) {
          output.add(
            await _mergeElementDefinitions(
              baseChild.current()!,
              sourceChild.current()!,
              baseSD,
            ),
          );
          if (await sourceChild.hasChildren() ||
              await baseChild.hasChildren()) {
            await _mergeElements(
              output,
              baseChild,
              sourceChild,
              await _getChildren(
                children,
                child,
                sourceChild,
                baseChild,
                baseSD,
              ),
              baseSD,
            );
          }
        } else if (baseChild.hasSlices() && sourceChild.hasSlices()) {
          if (!_slicingIsConsistent(
            baseChild.getSlicing()!,
            sourceChild.getSlicing()!,
          )) {
            throw DefinitionException(
              formatMessage('SD_ADDITIONAL_BASE_INCOMPATIBLE_VALUES', [
                _versionedUrl(baseSD),
                '${child.path}.slicing',
                _describeDiscriminators(baseChild.getSlicing()!),
                _describeDiscriminators(sourceChild.getSlicing()!),
              ]),
            );
          }
          output.add(
            await _mergeElementDefinitions(
              baseChild.current()!,
              sourceChild.current()!,
              baseSD,
            ),
          );
          await _mergeElements(
            output,
            baseChild,
            sourceChild,
            await _getChildren(children, child, sourceChild, baseChild, baseSD),
            baseSD,
          );
          final handled = <DefinitionNavigator>[];
          for (final slice in await sourceChild.slices()) {
            final match = await _getMatchingSlice(
              baseChild,
              slice,
              sourceChild.getSlicing()!,
            );
            if (match != null) {
              handled.add(match);
              output.add(
                await _mergeElementDefinitions(
                  match.current()!,
                  slice.current()!,
                  baseSD,
                ),
              );
              await _mergeElements(
                output,
                match,
                slice,
                await _getChildren(children, child, match, slice, baseSD),
                baseSD,
              );
            } else {
              // this slice isn't in the base
              output.add(utils.copyElement(slice.current()!));
              await _mergeElements(
                output,
                null,
                slice,
                await _getChildren(children, child, slice, null, baseSD),
                baseSD,
              );
            }
          }
          for (final slice in await baseChild.slices()) {
            if (!handled.contains(slice)) {
              output.add(utils.copyElement(slice.current()!));
              await _mergeElements(
                output,
                slice,
                null,
                await _getChildren(children, child, null, slice, baseSD),
                baseSD,
              );
            }
          }
        } else {
          throw DefinitionException('Not done yet');
        }
      } else if (baseChild != null) {
        output.add(utils.copyElement(baseChild.current()!));
        if (await baseChild.hasChildren()) {
          await _mergeElements(
            output,
            baseChild,
            sourceChild,
            await _getChildren(children, child, null, baseChild, baseSD),
            baseSD,
          );
        }
        if (baseChild.hasSlices()) {
          for (final slice in await baseChild.slices()) {
            await _mergeElements(
              output,
              slice,
              null,
              await _getChildren(children, child, null, slice, baseSD),
              baseSD,
            );
          }
        }
      } else if (sourceChild != null) {
        output.add(utils.copyElement(sourceChild.current()!));
        if (sourceChild.hasSlices()) {
          for (final slice in await sourceChild.slices()) {
            await _mergeElements(
              output,
              null,
              slice,
              await _getChildren(children, child, slice, null, baseSD),
              baseSD,
            );
          }
        }
        if (await sourceChild.hasChildren()) {
          await _mergeElements(
            output,
            baseChild,
            sourceChild,
            await _getChildren(children, child, sourceChild, null, baseSD),
            baseSD,
          );
        }
      }
      // else: no match on either side - nothing to do
    }
  }

  Future<DefinitionNavigator?> _getMatchingSlice(
    DefinitionNavigator base,
    DefinitionNavigator slice,
    Json slicing,
  ) async {
    final discriminators = listOf(slicing, 'discriminator');
    final values = [
      for (final d in discriminators) await _getDiscriminatorValue(slice, d),
    ];
    DefinitionNavigator? match;
    for (final t in await base.slices()) {
      final values2 = [
        for (final d in discriminators) await _getDiscriminatorValue(t, d),
      ];
      if (_valuesMatchAll(values, values2)) {
        if (match == null) {
          match = t;
        } else {
          throw StateError('Duplicate slice');
        }
      }
    }
    return match;
  }

  Future<_Val?> _getDiscriminatorValue(
    DefinitionNavigator slice,
    Json d,
  ) async {
    // HL7: "we're not following types, because we want to stop where the
    // differential stops. but right here and now, we have to follow the
    // types. So we're going to clone the navigator"
    final dn = DefinitionNavigator.copy(slice, followTypes: true);
    switch (d['type']) {
      case 'type':
        if (d['path'] == r'$this') {
          return _Val(
            'code',
            dn.manualType != null
                ? dn.manualType!['code']
                : dn.current()!.typeSummary,
          );
        }
        throw StateError('Not supported yet');
      case 'value':
        final child = await dn.childByName(d['path'] as String);
        if (child == null) return null;
        final ed = child.current()!;
        final v = await _choice(ed, 'fixed') ?? await _choice(ed, 'pattern');
        if (v != null) return v;
        // HL7 falls through to its default case
        throw StateError('Not supported yet');
      default:
        throw StateError('Not supported yet');
    }
  }

  static bool _valuesMatchAll(List<_Val?> values1, List<_Val?> values2) {
    for (var i = 0; i < values1.length; i++) {
      final v1 = values1[i];
      final v2 = values2[i];
      if (v1 == null && v2 == null) continue;
      if (v1 == null || v2 == null || !v1.equalsDeep(v2)) return false;
    }
    return true;
  }

  static bool _slicingIsConsistent(Json src, Json base) {
    if (src['rules'] != base['rules']) return false;
    final d1s = listOf(src, 'discriminator');
    final d2s = listOf(base, 'discriminator');
    if (d1s.length != d2s.length) return false;
    for (final d1 in d1s) {
      var found = false;
      for (final d2 in d2s) {
        found = found || (d1['type'] == d2['type'] && d1['path'] == d2['path']);
      }
      if (!found) return false;
    }
    return true;
  }

  static String _describeDiscriminators(Json slicing) {
    final b = [
      for (final t in listOf(slicing, 'discriminator'))
        '${t['type']}:${t['path']}',
    ].join(', ');
    return '${slicing['rules'] != null ? '${slicing['rules']}:' : ''}$b'
        '${slicing['ordered'] != null ? ' (ordered)' : ''}';
  }

  Future<SourcedChildDefinitions> _getChildren(
    SourcedChildDefinitions children,
    Json child,
    DefinitionNavigator? source,
    DefinitionNavigator? base,
    Json baseSD,
  ) async {
    if (child.types.length > 1) {
      String? type;
      if (source != null && base != null) {
        final typeSource = _statedOrImpliedType(source);
        final typeBase = _statedOrImpliedType(base);
        if (typeSource != null && typeBase != null) {
          if (typeSource == typeBase) {
            type = typeSource;
          } else {
            throw DefinitionException(
              formatMessage('SD_ADDITIONAL_BASE_INCOMPATIBLE_VALUES', [
                _versionedUrl(baseSD),
                '${child.path}.type',
                typeSource,
                typeBase,
              ]),
            );
          }
        } else {
          type = typeSource ?? typeBase;
        }
      } else if (source != null) {
        type = _statedOrImpliedType(source);
      } else if (base != null) {
        type = _statedOrImpliedType(base);
      }
      if (type == null) {
        throw DefinitionException(
          formatMessage('SD_ADDITIONAL_BASE_INDETERMINATE_TYPE', [
            _versionedUrl(baseSD),
            '${child.path}.type',
          ]),
        );
      }
      return utils.getChildMap(children.source!, child, true, type);
    }
    return utils.getChildMap(children.source!, child, true);
  }

  static String? _statedOrImpliedType(DefinitionNavigator source) {
    if (source.manualType != null) return source.manualType!['code'] as String?;
    final types = source.current()!.types;
    return types.length == 1 ? types[0]['code'] as String? : null;
  }

  // the primitive fields mergeElementDefinitions takes from the profile,
  // else from the additional base (chooseProp)
  static const _chosen = [
    'label',
    'short',
    'definition',
    'comment',
    'requirements',
    'meaningWhenMissing',
    'orderMeaning',
    'maxLength',
    'mustHaveValue',
    'mustSupport',
    'isModifier',
    'isModifierReason',
    'isSummary',
  ];

  Future<Json> _mergeElementDefinitions(
    Json base,
    Json source,
    Json baseSD,
  ) async {
    final vurl = _versionedUrl(baseSD);
    final merged = <String, dynamic>{'path': source.path};
    if (source.hasSlicing) merged['slicing'] = deepCopy(source.slicing);
    for (final f in _chosen) {
      _chooseProp(merged, source, base, f);
    }
    if (_hasPrimValue(source, 'min') && _hasPrimValue(base, 'min')) {
      _copyPrimFrom(merged, source.min > base.min ? source : base, 'min');
    } else {
      _chooseProp(merged, source, base, 'min');
    }
    if (_hasPrimValue(source, 'max') && _hasPrimValue(base, 'max')) {
      _copyPrimFrom(
        merged,
        source.maxAsInt < base.maxAsInt ? source : base,
        'max',
      );
    } else {
      _chooseProp(merged, source, base, 'max');
    }

    final sFixed = await _choice(source, 'fixed');
    final bFixed = await _choice(base, 'fixed');
    final sPattern = await _choice(source, 'pattern');
    final bPattern = await _choice(base, 'pattern');
    if (sFixed != null || bFixed != null) {
      if (sFixed != null) {
        if (bFixed != null) {
          if (!sFixed.equalsDeep(bFixed)) {
            throw DefinitionException(
              formatMessage('SD_ADDITIONAL_BASE_INCOMPATIBLE_VALUES', [
                vurl,
                '${source.path}.fixed',
                sFixed.javaString(),
                bFixed.javaString(),
              ]),
            );
          }
          _setChoice(merged, 'fixed', sFixed.copy());
        } else if (bPattern != null) {
          _setChoice(
            merged,
            'fixed',
            await _checkPatternValues(
              vurl,
              '${source.path}.fixed',
              sFixed,
              bPattern,
              false,
            ),
          );
        } else {
          _setChoice(merged, 'fixed', sFixed.copy());
        }
      } else if (sPattern != null) {
        // base has the fixed value
        _setChoice(
          merged,
          'fixed',
          await _checkPatternValues(
            vurl,
            '${source.path}.pattern',
            bFixed!,
            sPattern,
            false,
          ),
        );
      } else {
        _setChoice(merged, 'fixed', bFixed!.copy());
      }
    } else if (sPattern != null && bPattern != null) {
      _setChoice(
        merged,
        'pattern',
        await _checkPatternValues(
          vurl,
          '${source.path}.pattern',
          sPattern,
          bPattern,
          true,
        ),
      );
    } else {
      final p = _chooseValue(sPattern, bPattern);
      if (p != null) _setChoice(merged, 'pattern', p);
    }

    final sMin = await _choice(source, 'minValue');
    final bMin = await _choice(base, 'minValue');
    if (sMin != null && bMin != null) {
      _setChoice(
        merged,
        'minValue',
        _isLower(vurl, source.path, 'minValue', sMin, bMin)
            ? bMin.copy()
            : sMin.copy(),
      );
    } else {
      final v = _chooseValue(sMin, bMin);
      if (v != null) _setChoice(merged, 'minValue', v);
    }
    final sMax = await _choice(source, 'maxValue');
    final bMax = await _choice(base, 'maxValue');
    if (sMax != null && bMax != null) {
      _setChoice(
        merged,
        'maxValue',
        _isLower(vurl, source.path, 'maxValue', sMax, bMax)
            ? sMax.copy()
            : bMax.copy(),
      );
    } else {
      final v = _chooseValue(sMax, bMax);
      if (v != null) _setChoice(merged, 'maxValue', v);
    }
    if (_hasPrimValue(source, 'maxLength') &&
        _hasPrimValue(base, 'maxLength')) {
      _copyPrimFrom(
        merged,
        (source['maxLength'] as int) < (base['maxLength'] as int)
            ? source
            : base,
        'maxLength',
      );
    } else {
      _chooseProp(merged, source, base, 'maxLength');
    }

    // union: HL7 tests membership with equals(), which for these types is
    // object identity, so every item of the base is added after the
    // profile's
    for (final f in const [
      'alias',
      'code',
      'example',
      'constraint',
      'mapping',
    ]) {
      _union(merged, f, source, base);
    }

    // intersection: equals() is identity here too, so two value
    // alternative lists never share an item
    final sAlt = source['valueAlternatives'] as List? ?? const [];
    final bAlt = base['valueAlternatives'] as List? ?? const [];
    if (sAlt.isNotEmpty && bAlt.isNotEmpty) {
      final out = [
        for (final st in sAlt)
          if (bAlt.any((st2) => identical(st, st2))) deepCopy(st),
      ];
      if (out.isNotEmpty) merged['valueAlternatives'] = out;
    } else if (sAlt.isNotEmpty) {
      merged['valueAlternatives'] = deepCopy(sAlt);
    } else if (bAlt.isNotEmpty) {
      merged['valueAlternatives'] = deepCopy(bAlt);
    }

    if (source.hasType && base.hasType) {
      final types = <Json>[];
      for (final t1 in source.types) {
        for (final t2 in base.types) {
          if (t1.workingCode == t2.workingCode) {
            types.add(await _mergeTypes(vurl, source.path, t1, t2));
          }
        }
      }
      if (types.isEmpty) {
        throw DefinitionException(
          formatMessage('SD_ADDITIONAL_BASE_INCOMPATIBLE_VALUES', [
            vurl,
            '${source.path}.type',
            _typeSummary(source),
            _typeSummary(base),
          ]),
        );
      }
      merged['type'] = types;
    } else if (source.hasType) {
      merged['type'] = [for (final t in source.types) deepCopy(t)];
    } else if (base.hasType) {
      merged['type'] = [for (final t in base.types) deepCopy(t)];
    }

    final sb = source['binding'];
    final bb = base['binding'];
    if (sb is Json && sb.isNotEmpty && bb is Json && bb.isNotEmpty) {
      throw StateError('not done yet');
    } else if (sb is Json && sb.isNotEmpty) {
      merged['binding'] = deepCopy(sb);
    } else if (bb is Json && bb.isNotEmpty) {
      merged['binding'] = deepCopy(bb);
    }
    return merged;
  }

  // ElementDefinition.typeSummary: the working codes, ", " between
  static String _typeSummary(Json e) => [
    for (final tr in e.types)
      if (tr.code.isNotEmpty) tr.workingCode,
  ].join(', ');

  // a primitive that is not empty: a value, or an id or extensions
  static bool _hasPrimValue(Json e, String f) {
    if (e[f] != null) return true;
    final x = e['_$f'];
    return x is Map && x.isNotEmpty;
  }

  static void _copyPrimFrom(Json merged, Json from, String f) {
    removePrim(merged, f);
    if (from[f] != null) merged[f] = deepCopy(from[f]);
    if (from['_$f'] != null) merged['_$f'] = deepCopy(from['_$f']);
  }

  // HL7's chooseProp on a primitive field
  static void _chooseProp(Json merged, Json source, Json base, String f) {
    if (_hasPrimValue(source, f)) {
      _copyPrimFrom(merged, source, f);
    } else if (_hasPrimValue(base, f)) {
      _copyPrimFrom(merged, base, f);
    } else {
      removePrim(merged, f);
    }
  }

  // HL7's chooseProp on a value
  static _Val? _chooseValue(_Val? source, _Val? base) {
    if (source != null && !source.isEmpty) return source.copy();
    if (base != null && !base.isEmpty) return base.copy();
    return null;
  }

  static void _union(Json merged, String f, Json source, Json base) {
    final out = [
      for (final st in source[f] as List? ?? const []) deepCopy(st),
      for (final st in base[f] as List? ?? const []) deepCopy(st),
    ];
    if (out.isNotEmpty) merged[f] = out;
  }

  Future<Json> _mergeTypes(String vurl, String path, Json t1, Json t2) async {
    final tr = deepCopy(t1);
    if (t1.hasProfile && t2.hasProfile) {
      // HL7: "this is tricky, because we need to know what the merged
      // additional bases of the pairings will be"
      if (t1.profiles.length > 1 || t2.profiles.length > 1) {
        throw DefinitionException('Not handled yet: multiple profiles');
      }
      final sd1 = await utils.fetchStructureDefinition(t1.profiles[0]);
      if (sd1 == null) {
        throw DefinitionException(
          "Unknown type profile at '$path': ${t1.profiles[0]}",
        );
      }
      final sd2 = await utils.fetchStructureDefinition(t2.profiles[0]);
      if (sd2 == null) {
        throw DefinitionException(
          "Unknown type profile at '$path': ${t2.profiles[0]}",
        );
      }
      if (await _specialises(sd1, sd2)) {
        // sd1 applies everything in sd2, so it's just sd1
        _setProfiles(tr, [_canonicalAt(t1, 'profile', 0)]);
      } else if (await _specialises(sd2, sd1)) {
        // sd2 applies everything in sd1, so it's just sd2
        _setProfiles(tr, [_canonicalAt(t2, 'profile', 0)]);
      } else {
        // HL7: "oh dear. We have to find a type that is both of them"
        final sd3 = await _findJointProfile(sd1, sd2);
        if (sd3 == null) {
          throw DefinitionException(
            formatMessage('SD_ADDITIONAL_BASE_NO_TYPE', [
              vurl,
              path,
              _versionedUrl(sd1),
              _versionedUrl(sd2),
            ]),
          );
        }
        _setProfiles(tr, [(sd3['url'] as String, null)]);
      }
    } else if (t2.hasProfile) {
      _addCanonicals(tr, t2, 'profile');
    }
    if (t1.targetProfiles.isNotEmpty && t2.targetProfiles.isNotEmpty) {
      // HL7: "this is tricky, because we need to know what the merged
      // additional bases of the pairings will be" - nothing done
    } else if (t2.targetProfiles.isNotEmpty) {
      _addCanonicals(tr, t2, 'targetProfile');
    }
    final a1 = t1['aggregation'] as List?;
    final a2 = t2['aggregation'] as List?;
    if (a1 != null &&
        a1.isNotEmpty &&
        a2 != null &&
        a2.isNotEmpty &&
        !deepEquals(a1, a2)) {
      throw DefinitionException(
        formatMessage('SD_ADDITIONAL_BASE_INCOMPATIBLE_VALUES', [
          vurl,
          '$path.type[${tr.workingCode}].aggregation',
          '[${a1.map((a) => 'Enumeration[$a]').join(', ')}]',
          '[${a2.map((a) => 'Enumeration[$a]').join(', ')}]',
        ]),
      );
    }
    final v1 = t1['versioning'];
    final v2 = t2['versioning'];
    if (v1 != null && v2 != null && v1 != v2) {
      // HL7 names the aggregation here too, and prints the Java enum names
      throw DefinitionException(
        formatMessage('SD_ADDITIONAL_BASE_INCOMPATIBLE_VALUES', [
          vurl,
          '$path.type[${tr.workingCode}].aggregation',
          '$v1'.toUpperCase(),
          '$v2'.toUpperCase(),
        ]),
      );
    }
    return tr;
  }

  // the i-th canonical of list f on t, with its element
  static (String, Object?) _canonicalAt(Json t, String f, int i) {
    final values = t[f] as List;
    final elements = t['_$f'] as List?;
    return (
      values[i] as String,
      elements != null && i < elements.length ? deepCopy(elements[i]) : null,
    );
  }

  static void _setProfiles(Json tr, List<(String, Object?)> profiles) {
    tr['profile'] = [for (final p in profiles) p.$1];
    if (profiles.any((p) => p.$2 != null)) {
      tr['_profile'] = [for (final p in profiles) p.$2];
    } else {
      tr.remove('_profile');
    }
  }

  static void _addCanonicals(Json tr, Json from, String f) {
    final values = from[f] as List? ?? const [];
    final elements = from['_$f'] as List?;
    final had = (tr[f] as List?)?.length ?? 0;
    listFor(tr, f).addAll([for (final v in values) deepCopy(v)]);
    if (elements != null || tr['_$f'] != null) {
      final te = listFor(tr, '_$f');
      while (te.length < had) {
        te.add(null);
      }
      for (var i = 0; i < values.length; i++) {
        te.add(
          elements != null && i < elements.length
              ? deepCopy(elements[i])
              : null,
        );
      }
    }
  }

  // StructureDefinition.getBaseDefinitions: the base and the additional
  // bases
  static List<String?> _baseDefinitions(Json sd) => [
    sd['baseDefinition'] as String?,
    for (final ex in extensionsOf(sd))
      if (ex['url'] == _extAdditionalBase && extensionValue(ex) != null)
        extensionValue(ex),
  ];

  Future<Json?> _findJointProfile(Json sd1, Json sd2) async {
    for (final sd in await utils.context.allStructureDefinitions()) {
      final bases = _baseDefinitions(sd);
      final b1 =
          bases.contains(sd1['url']) || bases.contains(_versionedUrl(sd1));
      final b2 =
          bases.contains(sd2['url']) || bases.contains(_versionedUrl(sd2));
      if (b1 && b2) return sd;
    }
    return null;
  }

  // HL7: "we ignore impose and compliesWith - for now?"
  Future<bool> _specialises(Json focus, Json other) async {
    for (final url in _baseDefinitions(focus)) {
      final base = await utils.fetchStructureDefinition(url);
      if (base != null) {
        if (identical(base, other) || await _specialises(base, other)) {
          return true;
        }
      }
    }
    return false;
  }

  bool _isLower(
    String vurl,
    String path,
    String property,
    _Val v1,
    _Val v2,
  ) {
    if (_quantityTypes.contains(v1.type) && _quantityTypes.contains(v2.type)) {
      final q1 = v1.value as Json? ?? const {};
      final q2 = v2.value as Json? ?? const {};
      if (_hasPrimValue(q1, 'unit') || _hasPrimValue(q2, 'unit')) {
        if (q1['unit'] != q2['unit']) {
          throw DefinitionException(
            formatMessage('SD_ADDITIONAL_BASE_INCOMPATIBLE_VALUES', [
              vurl,
              '$path.$property.unit',
              q1['unit'],
              q2['unit'],
            ]),
          );
        }
      }
      return _isLower(
        vurl,
        path,
        '$property.value',
        _Val('decimal', q1['value'], q1['_value'] as Json?),
        _Val('decimal', q2['value'], q2['_value'] as Json?),
      );
    } else if (_dateTypes.contains(v1.type) && _dateTypes.contains(v2.type)) {
      // HL7 casts both to DateTimeType: a date or an instant fails the
      // cast (ClassCastException)
      for (final v in [v1, v2]) {
        if (v.type != 'dateTime') {
          throw StateError(
            'class org.hl7.fhir.r5.model.${capitalize(v.type)}Type cannot '
            'be cast to class org.hl7.fhir.r5.model.DateTimeType',
          );
        }
      }
      final d1 = _instantOf(v1.primitiveValue());
      final d2 = _instantOf(v2.primitiveValue());
      if (d1 == null || d2 == null) {
        // BaseDateTimeType.validateBeforeOrAfter
        throw ArgumentError('This value or the other value is null');
      }
      return d1.isBefore(d2);
    } else if (_isDecimal(v1.primitiveValue()) &&
        _isDecimal(v2.primitiveValue())) {
      return _compareDecimal(v1.primitiveValue()!, v2.primitiveValue()!) < 0;
    }
    throw DefinitionException(
      formatMessage('SD_ADDITIONAL_BASE_INCOMPATIBLE_VALUES', [
        vurl,
        '$path.$property',
        v1.type,
        v2.type,
      ]),
    );
  }

  // Quantity and its specialisations in the R5 model
  static const _quantityTypes = {
    'Quantity',
    'Age',
    'Count',
    'Distance',
    'Duration',
    'MoneyQuantity',
    'SimpleQuantity',
  };

  // the types whose isDateTime() is true (BaseDateTimeType)
  static const _dateTypes = {'date', 'dateTime', 'instant'};

  // DateTimeType.getValue: the first moment the value covers; with no
  // offset, the local time zone, as Java's default
  static DateTime? _instantOf(String? s) {
    if (s == null) return null;
    final m = RegExp(
      r'^(\d{4})(?:-(\d{2})(?:-(\d{2})(?:T(\d{2}):(\d{2})(?::(\d{2})(\.\d+)?)?'
      r'(Z|[+-]\d{2}:\d{2})?)?)?)?$',
    ).firstMatch(s);
    if (m == null) return null;
    final y = m[1]!;
    final mo = m[2] ?? '01';
    final d = m[3] ?? '01';
    final time = '${m[4] ?? '00'}:${m[5] ?? '00'}:${m[6] ?? '00'}${m[7] ?? ''}';
    return DateTime.tryParse('$y-$mo-${d}T$time${m[8] ?? ''}');
  }

  // Utilities.isDecimal(s, true): exponent allowed
  static bool _isDecimal(String? s) =>
      s != null && RegExp(r'^[+-]?\d+(\.\d+)?([eE][+-]?\d+)?$').hasMatch(s);

  // BigDecimal.compareTo, exactly
  static int _compareDecimal(String a, String b) {
    (BigInt, int) parse(String s) {
      final m =
          RegExp(
            r'^([+-]?)(\d+)(?:\.(\d+))?(?:[eE]([+-]?\d+))?$',
          ).firstMatch(s)!;
      final frac = m[3] ?? '';
      final digits = BigInt.parse('${m[2]}$frac');
      final exp = int.parse(m[4] ?? '0') - frac.length;
      return (m[1] == '-' ? -digits : digits, exp);
    }

    final (ma, ea) = parse(a);
    final (mb, eb) = parse(b);
    final e = ea < eb ? ea : eb;
    final na = ma * BigInt.from(10).pow(ea - e);
    final nb = mb * BigInt.from(10).pow(eb - e);
    return na.compareTo(nb);
  }

  Future<_Val> _checkPatternValues(
    String vurl,
    String path,
    _Val v1,
    _Val v2,
    bool extras,
  ) async {
    if (v1.type != v2.type) {
      throw DefinitionException(
        formatMessage('SD_ADDITIONAL_BASE_INCOMPATIBLE_VALUES', [
          vurl,
          path,
          v1.type,
          v2.type,
        ]),
      );
    }
    final merged = v1.copy();
    if (await _isPrimitive(v1)) {
      if (v1.primitiveValue() != v2.primitiveValue()) {
        throw DefinitionException(
          formatMessage('SD_ADDITIONAL_BASE_INCOMPATIBLE_VALUES', [
            vurl,
            '$path.value',
            v1.primitiveValue(),
            v2.primitiveValue(),
          ]),
        );
      }
    }
    for (final p1 in await _children(v1)) {
      final p2 = (await _children(v2)).firstWhere((p) => p.name == p1.name);
      if (p1.values.isNotEmpty && p2.values.isNotEmpty) {
        // HL7: "A repeating child merges as a union: every value in a
        // pattern has to be present in the instance, so satisfying both
        // bases means satisfying both lists. Only a single-valued child has
        // to be reconciled value by value."
        if (p1.max == 1) {
          await _replaceChild(merged, p1, [
            await _checkPatternValues(
              vurl,
              '$path.${p1.name}',
              p1.values[0],
              p2.values[0],
              extras,
            ),
          ]);
        } else {
          final union = [for (final b in p1.values) b.copy()];
          for (final b in p2.values) {
            if (!union.any((u) => u.equalsDeep(b))) {
              if (!extras) {
                // v1 is a fixed value: it's exact, so it can't take on
                // values it doesn't already have
                throw DefinitionException(
                  formatMessage('SD_ADDITIONAL_BASE_INCOMPATIBLE_VALUES', [
                    vurl,
                    '$path.${p1.name}',
                    '(not present)',
                    b.javaString(),
                  ]),
                );
              }
              union.add(b.copy());
            }
          }
          await _replaceChild(merged, p1, union);
        }
      } else if (p2.values.isNotEmpty) {
        if (!extras) {
          throw DefinitionException(
            formatMessage('SD_ADDITIONAL_BASE_INCOMPATIBLE_VALUES', [
              vurl,
              '$path.${p1.name}',
              'null',
              v2.primitiveValue(),
            ]),
          );
        }
        await _replaceChild(merged, p1, [for (final b in p2.values) b.copy()]);
      }
    }
    return merged;
  }

  /// HL7's insertMissingSparseElements: adds the parent elements a sparse
  /// differential leaves out.
  void insertMissingSparseElements(List<Json> list, String typeName) {
    if (list.isEmpty || list[0].path.contains('.')) {
      list.insert(0, <String, dynamic>{'path': typeName});
    }
    var i = 1;
    while (i < list.length) {
      final pathCurrent = list[i].path.split('.');
      final pathLast = list[i - 1].path.split('.');
      // the first entry must be a match
      var firstDiff = 0;
      while (firstDiff < pathCurrent.length &&
          firstDiff < pathLast.length &&
          pathCurrent[firstDiff] == pathLast[firstDiff]) {
        firstDiff++;
      }
      final isSibling =
          pathCurrent.length == pathLast.length &&
          firstDiff == pathCurrent.length - 1;
      final isChild =
          pathCurrent.length == pathLast.length + 1 &&
          firstDiff == pathLast.length;
      if (!(isSibling || isChild)) {
        // work backwards down to lastMatch inserting missing path nodes
        final parent = _findParent(list, i, list[i].path);
        final parentDepth = '.'.allMatches(parent.path).length + 1;
        final childDepth = '.'.allMatches(list[i].path).length + 1;
        if (childDepth > parentDepth + 1) {
          final basePath = parent.path;
          // HL7 writes a missing id as "null"
          final baseId = parent.id;
          for (var index = parentDepth; index >= firstDiff; index--) {
            // HL7's makeTail: empty when index is below parentDepth
            final mtail =
                index < parentDepth
                    ? ''
                    : pathCurrent.sublist(parentDepth, index + 1).join('.');
            list.insert(i, <String, dynamic>{
              'id': '$baseId.$mtail',
              'path': '$basePath.$mtail',
            });
          }
        }
      }
      i++;
    }
  }

  static Json _findParent(List<Json> list, int i, String path) {
    var j = i;
    while (j > 0 && !path.startsWith('${list[j].path}.')) {
      j--;
    }
    return list[j];
  }

  // ---- values: a fixed, pattern, minValue or maxValue as HL7's DataType,
  // with its properties read from the type's definition

  Future<bool> _isPrimitive(_Val v) async {
    if (v.backbone != null) return false;
    final sd = await utils.fetchTypeDefinition(v.type);
    return sd != null && sd['kind'] == 'primitive-type';
  }

  /// The value of the choice [prefix] (`fixed`, `pattern`...) on [e].
  Future<_Val?> _choice(Json e, String prefix) async {
    final k = choiceKey(e, prefix);
    if (k == null) return null;
    final suffix = k.substring(prefix.length);
    final complex = await utils.fetchTypeDefinition(suffix);
    final type =
        complex != null && complex['kind'] != 'primitive-type'
            ? suffix
            : uncapitalize(suffix);
    return _Val(type, e[k], e['_$k'] as Json?);
  }

  static void _setChoice(Json e, String prefix, _Val v) {
    removeChoice(e, prefix);
    final k = '$prefix${capitalize(v.type)}';
    if (v.value != null) e[k] = v.value;
    if (v.element != null) e['_$k'] = v.element;
  }

  // the properties of v (HL7's children()): a primitive has its element's,
  // id and extension; a complex value has its type's
  Future<List<_Property>> _children(_Val v) async {
    final Json? sd;
    final String root;
    final Json container;
    if (await _isPrimitive(v)) {
      sd = await utils.fetchTypeDefinition('Element');
      root = 'Element';
      container = v.element ?? const {};
    } else {
      sd = v.backbone?.$1 ?? await utils.fetchTypeDefinition(v.type);
      root = v.backbone?.$2 ?? (sd?['type'] as String? ?? v.type);
      container = v.value is Json ? v.value! as Json : const {};
    }
    if (sd == null) return const [];
    final snapshot = snapshotOf(sd);
    final result = <_Property>[];
    for (final e in snapshot) {
      final p = e.path;
      if (!p.startsWith('$root.') ||
          p.substring(root.length + 1).contains('.')) {
        continue;
      }
      result.add(await _property(sd, snapshot, e, container));
    }
    return result;
  }

  Future<_Property> _property(
    Json sd,
    List<Json> snapshot,
    Json e,
    Json container,
  ) async {
    final name = tail(e.path);
    final max = e.maxAsInt;
    final values = <_Val>[];
    final keys = <String>[];
    if (name.endsWith('[x]')) {
      final base = name.substring(0, name.length - 3);
      for (final t in e.types) {
        keys.add('$base${capitalize(t.workingCode)}');
      }
    } else {
      keys.add(name);
    }
    for (final key in keys) {
      final raw = container[key];
      final rawEl = container['_$key'];
      if (raw == null && rawEl == null) continue;
      final (String type, (Json, String)? backbone) = await _typeOfChild(
        sd,
        snapshot,
        e,
        key,
        name,
      );
      final list = raw is List ? raw : (raw == null ? null : [raw]);
      final els = rawEl is List ? rawEl : (rawEl == null ? null : [rawEl]);
      final n = list?.length ?? els!.length;
      for (var i = 0; i < n; i++) {
        values.add(
          _Val(
            type,
            list != null && i < list.length ? list[i] : null,
            els != null && i < els.length ? els[i] as Json? : null,
            backbone,
          ),
        );
      }
    }
    return _Property(name, max, values, keys, e);
  }

  Future<(String, (Json, String)?)> _typeOfChild(
    Json sd,
    List<Json> snapshot,
    Json e,
    String key,
    String name,
  ) async {
    if (e.hasContentReference) {
      final ref = e.contentReference!;
      final target = ref.substring(ref.indexOf('#') + 1);
      return (target, (sd, target));
    }
    if (name.endsWith('[x]')) {
      final base = name.substring(0, name.length - 3);
      return (uncapitalizeType(e, key.substring(base.length)), null);
    }
    final types = e.types;
    final code = types.isEmpty ? 'Element' : types[0].workingCode;
    final inline = snapshot.any((x) => x.path.startsWith('${e.path}.'));
    if (inline && (code == 'Element' || code == 'BackboneElement')) {
      return (e.path, (sd, e.path));
    }
    return (code, null);
  }

  // the type of a choice from its key's suffix
  static String uncapitalizeType(Json e, String suffix) {
    for (final t in e.types) {
      if (capitalize(t.workingCode) == suffix) return t.workingCode;
    }
    return suffix;
  }

  // HL7's replaceChild: the property's values replaced by [values]
  Future<void> _replaceChild(
    _Val merged,
    _Property p,
    List<_Val> values,
  ) async {
    final Json container;
    if (await _isPrimitive(merged)) {
      container = merged.element ??= <String, dynamic>{};
    } else {
      container = merged.value! as Json;
    }
    for (final k in p.keys) {
      container
        ..remove(k)
        ..remove('_$k');
    }
    if (values.isEmpty) return;
    final key =
        p.e.path.endsWith('[x]')
            ? '${p.name.substring(0, p.name.length - 3)}'
                '${capitalize(values.first.type)}'
            : p.name;
    if (p.max == 1) {
      final v = values.first;
      if (v.value != null) container[key] = v.value;
      if (v.element != null) container['_$key'] = v.element;
    } else {
      container[key] = [for (final v in values) v.value];
      if (values.any((v) => v.element != null)) {
        container['_$key'] = [for (final v in values) v.element];
      }
    }
  }
}

/// A value as HL7's DataType: its type, its JSON value (a primitive's
/// scalar, or an object), and a primitive's element (`_name`).
class _Val {
  _Val(this.type, this.value, [this.element, this.backbone]);

  /// HL7's fhirType: the type code, or for an inline backbone its path.
  final String type;

  /// The JSON value.
  final Object? value;

  /// A primitive's id and extensions.
  Json? element;

  /// For an inline backbone: the definition holding it, and its path.
  final (Json, String)? backbone;

  /// HL7's copy.
  _Val copy() => _Val(type, deepCopy(value), deepCopy(element), backbone);

  /// HL7's equalsDeep.
  bool equalsDeep(_Val o) =>
      type == o.type &&
      deepEquals(value, o.value) &&
      deepEquals(element, o.element);

  /// HL7's isEmpty: no value and no id or extensions.
  bool get isEmpty =>
      (value == null || (value is Map && (value! as Map).isEmpty)) &&
      (element == null || element!.isEmpty);

  /// HL7's primitiveValue: the value of a primitive, else null.
  String? primitiveValue() =>
      value is Map || value is List ? null : value?.toString();

  /// The text HL7's toString gives, used in its messages: a primitive is
  /// `ClassName[value]`, a Coding `system|version#code ('display')`, a
  /// CodeableConcept its codings as a list (or `[text]`). Others print
  /// HL7's Java object identity, which has no equivalent here: the class
  /// name is given.
  String javaString() {
    final v = value;
    if (v is! Map) return '${capitalize(type)}Type[${v ?? ''}]';
    if (type == 'Coding') return _codingString(v.cast<String, dynamic>());
    if (type == 'CodeableConcept') {
      final codings = v['coding'];
      if (codings is List && codings.isNotEmpty) {
        final coded = codings
            .map((c) => _codingString((c as Map).cast<String, dynamic>()))
            .join(', ');
        return '[$coded]';
      }
      return '[${v['text']}]';
    }
    return 'org.hl7.fhir.r5.model.$type';
  }

  static String _codingString(Json c) {
    var base = c['system'] as String? ?? '';
    if (c['version'] != null) base = '$base|${c['version']}';
    base = '$base#${c['code']}';
    if (c['display'] != null) base = "$base ('${c['display']}')";
    return base;
  }
}

/// A property of a value (HL7's Property): its name, its maximum
/// cardinality, its values, and the JSON keys it is written under.
class _Property {
  _Property(this.name, this.max, this.values, this.keys, this.e);

  final String name;
  final int max;
  final List<_Val> values;
  final List<String> keys;
  final Json e;
}
