// A port of HL7's ProfilePathProcessor (org.hl7.fhir.r5.conformance.profile,
// hapifhir/org.hl7.fhir.core 0d7ce714): the walk that lays a profile's
// differential over its base's snapshot to make the profile's snapshot.
// Method names follow the Java so each can be read against it. Checked by
// tool/snapshot_cases against HL7's snapshot-generation suite (240 tests)
// and against the snapshots HL7 publishes.
import 'package:fhir_validation/src/snapshot/ed.dart';
import 'package:fhir_validation/src/snapshot/messages.dart';
import 'package:fhir_validation/src/snapshot/profile_utilities.dart';
import 'package:fhir_validation/src/snapshot/type_profile_root_merger.dart';

/// The element a content reference or a type redirects the walk from.
class ElementRedirection {
  /// A redirection.
  ElementRedirection(this.element, this.path);

  /// The element.
  final Json element;

  /// Its path.
  final String path;
}

/// HL7's PathSlicingParams.
class PathSlicingParams {
  /// Slicing parameters.
  PathSlicingParams([this.done = false, this.elementDefinition, this.path]);

  /// Whether slicing is done.
  final bool done;

  /// The slicer.
  final Json? elementDefinition;

  /// The path sliced.
  final String? path;

  /// The slices after the first diff match.
  final List<Json> slices = [];

  /// Adds every diff match after the first to [slices].
  void withDiffs(List<Json> diffMatches) {
    for (var i = 1; i < diffMatches.length; i++) {
      slices.add(diffMatches[i]);
    }
  }
}

/// HL7's ProfilePathProcessorState: where the walk is.
class ProcessorState {
  /// A state.
  ProcessorState(
    this.baseSource,
    this.base,
    this.baseCursor,
    this.diffCursor,
    this.contextName,
    this.resultPathBase,
  );

  /// The StructureDefinition the base elements come from.
  Json baseSource;

  /// The base snapshot's elements.
  List<Json> base;

  /// The base element being processed.
  int baseCursor;

  /// The differential element being processed.
  int diffCursor;

  /// The url of the structure in context.
  String? contextName;

  /// The path every result element must start with.
  String? resultPathBase;
}

/// HL7's TypeSlice.
class TypeSlice {
  /// A type slice.
  TypeSlice(this.defn, this.type);

  /// The differential element.
  final Json defn;

  /// The type it slices to.
  final String? type;
}

/// HL7's ProfilePathProcessor. Immutable but for [result] and
/// [differential], which the walk fills and edits.
class ProfilePathProcessor {
  /// A processor; [copy] makes the `with` variants.
  ProfilePathProcessor({
    required this.pu,
    required this.result,
    required this.differential,
    required this.baseLimit,
    required this.diffLimit,
    required this.url,
    required this.webUrl,
    required this.profileName,
    required this.contextPathSource,
    required this.contextPathTarget,
    required this.trimDifferential,
    required this.redirector,
    required this.sourceStructureDefinition,
    required this.derived,
    required this.slicing,
  });

  /// The utilities (HL7's ProfileUtilities).
  final ProfileUtilities pu;

  /// The snapshot being built.
  final List<Json> result;

  /// The (preprocessed copy of the) differential.
  final List<Json> differential;

  /// The last base element in scope.
  final int baseLimit;

  /// The last differential element in scope.
  final int diffLimit;

  /// The profile's url.
  final String? url;

  /// Its web url.
  final String? webUrl;

  /// The profile name used in messages.
  final String profileName;

  /// The source path a data type's children are walked from.
  final String? contextPathSource;

  /// The target path they are written to.
  final String? contextPathTarget;

  /// Whether to trim the differential.
  final bool trimDifferential;

  /// The content-reference redirections in force.
  final List<ElementRedirection> redirector;

  /// The StructureDefinition the base elements come from.
  final Json sourceStructureDefinition;

  /// The profile being generated.
  final Json derived;

  /// The slicing in force.
  final PathSlicingParams slicing;

  static const _keep = Object();

  /// A copy with the given fields changed (HL7's `with` methods).
  ProfilePathProcessor copy({
    List<Json>? differential,
    bool? trimDifferential,
    int? baseLimit,
    int? diffLimit,
    String? webUrl,
    String? profileName,
    Object? contextPathSource = _keep,
    Object? contextPathTarget = _keep,
    List<ElementRedirection>? redirector,
    Json? sourceStructureDefinition,
    PathSlicingParams? slicing,
  }) => ProfilePathProcessor(
    pu: pu,
    result: result,
    differential: differential ?? this.differential,
    baseLimit: baseLimit ?? this.baseLimit,
    diffLimit: diffLimit ?? this.diffLimit,
    url: url,
    webUrl: webUrl ?? this.webUrl,
    profileName: profileName ?? this.profileName,
    contextPathSource:
        identical(contextPathSource, _keep)
            ? this.contextPathSource
            : contextPathSource as String?,
    contextPathTarget:
        identical(contextPathTarget, _keep)
            ? this.contextPathTarget
            : contextPathTarget as String?,
    trimDifferential: trimDifferential ?? this.trimDifferential,
    redirector: redirector ?? this.redirector,
    sourceStructureDefinition:
        sourceStructureDefinition ?? this.sourceStructureDefinition,
    derived: derived,
    slicing: slicing ?? this.slicing,
  );

  /// HL7's static processPaths: the walk from the base's first element.
  static Future<void> processPathsFrom(
    ProfileUtilities pu,
    Json base,
    Json derived,
    String? url,
    String? webUrl,
    List<Json> differential,
    List<Json> baseSnapshot,
    List<Json> result,
  ) async {
    final cursors = ProcessorState(
      base,
      baseSnapshot,
      0,
      0,
      base['url'] as String?,
      null,
    );
    await ProfilePathProcessor(
      pu: pu,
      result: result,
      differential: differential,
      baseLimit: baseSnapshot.length - 1,
      diffLimit: differential.isNotEmpty ? differential.length - 1 : -1,
      url: url,
      webUrl: webUrl,
      profileName: pu.present(derived),
      contextPathSource: null,
      contextPathTarget: null,
      trimDifferential: false,
      redirector: [],
      sourceStructureDefinition: base,
      derived: derived,
      slicing: PathSlicingParams(),
    ).processPaths(cursors, null);
  }

  /// HL7's processPaths.
  Future<Json?> processPaths(
    ProcessorState cursors,
    Json? slicerElement,
  ) async {
    Json? res;
    final typeList = <TypeSlice>[];
    var first = true;
    while (cursors.baseCursor <= baseLimit &&
        cursors.baseCursor < cursors.base.length) {
      final currentBase = cursors.base[cursors.baseCursor];
      final currentBasePath = pu.fixedPathSource(
        contextPathSource,
        currentBase.path,
        redirector,
      );
      final diffMatches = pu.getDiffMatches(
        differential,
        currentBasePath,
        cursors.diffCursor,
        diffLimit,
        profileName,
      );
      final dc = cursors.diffCursor;
      if (!currentBase.hasSlicing || currentBasePath == slicing.path) {
        final currentRes = await processSimplePath(
          currentBase,
          currentBasePath,
          diffMatches,
          typeList,
          cursors,
          first ? slicerElement : null,
          first,
        );
        res ??= currentRes;
      } else {
        await processPathWithSlicedBase(
          currentBase,
          currentBasePath,
          diffMatches,
          typeList,
          cursors,
        );
      }
      if (diffMatches.isNotEmpty && dc == cursors.diffCursor) {
        cursors.diffCursor = cursors.diffCursor + diffMatches.length;
      }
      first = false;
    }
    checkAllElementsOK();
    return res;
  }

  /// HL7's checkAllElementsOK: a min with no value (only an extension, in
  /// JSON `_min` without `min`) cannot be processed.
  void checkAllElementsOK() {
    for (final e in result) {
      if (e.containsKey('_min') && e['min'] == null) {
        throw DefinitionException(formatMessage('NULL_MIN'));
      }
    }
  }

  /// HL7's processSimplePath.
  Future<Json?> processSimplePath(
    Json currentBase,
    String currentBasePath,
    List<Json> diffMatches,
    List<TypeSlice> typeList,
    ProcessorState cursors,
    Json? slicerElement,
    bool first,
  ) async {
    Json? res;
    if (diffMatches.isEmpty) {
      await processSimplePathWithEmptyDiffMatches(
        currentBase,
        currentBasePath,
        diffMatches,
        cursors,
      );
    } else if (oneMatchingElementInDifferential(
      slicing.done && first,
      currentBasePath,
      diffMatches,
    )) {
      // slicing done applies to the slice itself, not its children
      res = await processSimplePathWithOneMatchingElementInDifferential(
        currentBase,
        currentBasePath,
        diffMatches,
        cursors,
        slicerElement,
      );
    } else if (await pu.diffsConstrainTypes(
      diffMatches,
      currentBasePath,
      typeList,
    )) {
      await processSimplePathWhereDiffsConstrainTypes(
        currentBasePath,
        diffMatches,
        typeList,
        cursors,
      );
    } else {
      await processSimplePathDefault(
        currentBase,
        currentBasePath,
        diffMatches,
        cursors,
      );
    }
    return res;
  }

  /// HL7's processSimplePathDefault: the differential slices the element.
  Future<void> processSimplePathDefault(
    Json currentBase,
    String currentBasePath,
    List<Json> diffMatches,
    ProcessorState cursors,
  ) async {
    if (!pu.repeats(currentBase) &&
        !(pu.isSlicedToOneOnly(diffMatches[0]) ||
            pu.isTypeSlicing(diffMatches[0]))) {
      throw DefinitionException(
        formatMessage(
          'ATTEMPT_TO_A_SLICE_AN_ELEMENT_THAT_DOES_NOT_REPEAT__FROM__IN_',
          [
            currentBase.path,
            currentBase.path,
            cursors.contextName,
            diffMatches[0].id,
            pu.sliceNames(diffMatches),
          ],
        ),
      );
    }
    if (!diffMatches[0].hasSlicing && !pu.isExtension(currentBase)) {
      throw DefinitionException(
        formatMessage(
          'DIFFERENTIAL_DOES_NOT_HAVE_A_SLICE__B_OF_____IN_PROFILE_',
          [
            currentBase.path,
            cursors.baseCursor,
            baseLimit,
            cursors.diffCursor,
            diffLimit,
            url,
            currentBasePath,
          ],
        ),
      );
    }
    var start = 0;
    final newBaseLimit = pu.findEndOfElement(cursors.base, cursors.baseCursor);
    Json slicerElement;
    final ix0 = differential.indexOf(diffMatches[0]);
    final ix1 =
        diffMatches.length > 1 ? differential.indexOf(diffMatches[1]) : -1;
    if (diffMatches.length > 1 &&
        diffMatches[0].hasSlicing &&
        (newBaseLimit > cursors.baseCursor || ix1 > ix0 + 1)) {
      // there's a default set before the slices
      final newDiffCursor = ix0;
      final newDiffLimit = pu.findEndOfElement(differential, newDiffCursor);
      final ncursors = ProcessorState(
        cursors.baseSource,
        cursors.base,
        cursors.baseCursor,
        newDiffCursor,
        cursors.contextName,
        cursors.resultPathBase,
      );
      final e = await copy(
        baseLimit: newBaseLimit,
        diffLimit: newDiffLimit,
        profileName: profileName + pu.pathTail(diffMatches, 0),
        slicing: PathSlicingParams(true),
      ).processPaths(ncursors, null);
      if (e == null) {
        throw DefinitionException(
          formatMessage('DID_NOT_FIND_SINGLE_SLICE_', [diffMatches[0].path]),
        );
      }
      e.slicing = diffMatches[0].slicing;
      slicerElement = setPath(e, currentBasePath);
      start++;
    } else {
      var outcome = pu.updateURLs(url, webUrl, deepCopy(currentBase), true);
      outcome.path = pu.fixedPathDest(
        contextPathTarget,
        outcome.path,
        redirector,
        contextPathSource,
      );
      pu.updateFromBase(
        outcome,
        currentBase,
        sourceStructureDefinition['url'] as String?,
      );
      if (!diffMatches[0].hasSlicing) {
        outcome.slicing = pu.makeExtensionSlicing();
        pu.autoAddedSlicing.add(outcome);
      } else {
        outcome.slicing = deepCopy(diffMatches[0].slicing);
        for (var i = 1; i < diffMatches.length; i++) {
          if (diffMatches[i].hasSlicing) {
            if (!slicingMatches(
              diffMatches[0].slicing!,
              diffMatches[i].slicing!,
            )) {
              pu.addMessage(
                diffMatches[0].path,
                formatMessage('ATTEMPT_TO_CHANGE_SLICING', [
                  diffMatches[0].id,
                  slicingSummary(diffMatches[0].slicing),
                  diffMatches[i].id,
                  slicingSummary(diffMatches[i].slicing),
                ]),
                SnapshotSeverity.error,
              );
            } else {
              pu.addMessage(
                diffMatches[0].path,
                formatMessage('SLICING_RESTATED_REDUNDANTLY', [
                  diffMatches[0].id,
                  slicingSummary(diffMatches[0].slicing),
                  diffMatches[i].id,
                ]),
                SnapshotSeverity.information,
              );
            }
          }
        }
      }
      if (cursors.resultPathBase != null &&
          !outcome.path.startsWith(cursors.resultPathBase!)) {
        throw DefinitionException(formatMessage('ADDING_WRONG_PATH'));
      }
      addToResult(outcome);
      slicerElement = setPath(outcome, currentBasePath);
      if (!diffMatches[0].hasSliceName) {
        final typeProfileStatus = <String, String>{};
        final typeProfileForRoot = await getTypeProfileForRootMerge(
          diffMatches[0],
          currentBase,
        );
        if (typeProfileForRoot != null) {
          await mergeTypeProfileRoot(
            outcome,
            typeProfileForRoot,
            '$profileName.${outcome.path}',
            typeProfileStatus,
          );
        }
        await pu.updateFromDefinition(
          outcome,
          diffMatches[0],
          profileName,
          trimDifferential,
          url,
          sourceStructureDefinition,
          derived,
          diffPath(diffMatches[0]),
          fromSlicer: false,
        );
        await markTypeProfileConstraints(
          outcome,
          currentBase,
          typeProfileStatus,
        );
        if (!outcome.hasContentReference &&
            !outcome.hasType &&
            outcome.path.contains('.')) {
          throw DefinitionException(formatMessage('NOT_DONE_YET'));
        }
        if (pu.hasInnerDiffMatches(
          differential,
          currentBasePath,
          cursors.diffCursor,
          diffLimit,
          cursors.base,
          allowSlices: false,
        )) {
          if (baseHasChildren(cursors.base, currentBase)) {
            // not a new type here
            if (cursors.diffCursor == 0) {
              throw DefinitionException(
                'Error: The profile has slicing at the root '
                "('${currentBase.path}'), which is illegal",
              );
            }
            throw DefinitionException(
              'This situation is not yet handled (constrain slicing to 1..1 '
              'and fix base slice for inline structure - please report issue '
              'to grahame@fhir.org along with a test case that reproduces this '
              'error (@ $currentBasePath | ${currentBase.path})',
            );
          }
          final dt = await pu.getTypeForElement(
            differential,
            cursors.diffCursor,
            profileName,
            diffMatches,
            outcome,
            webUrl,
            derived,
          );
          cursors
            ..contextName = dt['url'] as String?
            ..diffCursor += 1;
          start = cursors.diffCursor;
          while (differential.length > cursors.diffCursor &&
              pu.pathStartsWith(
                differential[cursors.diffCursor].path,
                '$currentBasePath.',
              )) {
            cursors.diffCursor++;
          }
          cursors.diffCursor--;
          final dtSnapshot = snapshotOf(dt);
          await copy(
            baseLimit: dtSnapshot.length - 1,
            diffLimit: cursors.diffCursor,
            webUrl: pu.getWebUrl(dt, webUrl),
            contextPathSource: currentBasePath,
            contextPathTarget: outcome.path,
            slicing: PathSlicingParams(),
          ).processPaths(
            // starting again on the data type, but skip the root
            ProcessorState(
              dt,
              dtSnapshot,
              1,
              start,
              cursors.contextName,
              cursors.resultPathBase,
            ),
            slicerElement,
          );
        } else if (currentBase.hasContentReference &&
            !baseHasChildren(cursors.base, currentBase)) {
          final bstart = resolveContentReference(cursors.base, currentBase);
          final bend = pu.findEndOfElementNoSlices(cursors.base, bstart);
          for (var i = bstart + 1; i <= bend; i++) {
            final src = cursors.base[i];
            outcome = pu.updateURLs(url, webUrl, deepCopy(src), true)
              ..id = null;
            final ref = currentBase.contentReference!;
            final path = fixForRedirect(
              outcome.path,
              currentBase.path,
              ref.substring(ref.indexOf('#') + 1),
            );
            outcome.path = pu.fixedPathDest(
              contextPathTarget,
              path,
              redirector,
              contextPathSource,
            );
            pu
              ..updateFromBase(
                outcome,
                src,
                sourceStructureDefinition['url'] as String?,
              )
              ..markExtensions(outcome, false, cursors.baseSource);
            addToResult(outcome);
          }
        }
        start++;
      } else {
        pu.checkExtensionDoco(outcome);
      }
    }
    var newDiffCursor = cursors.diffCursor;
    var newDiffLimit = cursors.diffCursor;
    for (var i = start; i < diffMatches.length; i++) {
      newDiffCursor = differential.indexOf(diffMatches[i]);
      newDiffLimit = pu.findEndOfElement(differential, newDiffCursor);
      final ncursors = ProcessorState(
        cursors.baseSource,
        cursors.base,
        cursors.baseCursor,
        newDiffCursor,
        cursors.contextName,
        cursors.resultPathBase,
      );
      await copy(
        baseLimit: newBaseLimit,
        diffLimit: newDiffLimit,
        profileName: profileName + pu.pathTail(diffMatches, i),
        slicing: PathSlicingParams(true, slicerElement)..withDiffs(diffMatches),
      ).processPaths(ncursors, slicerElement);
      if (pu.isExtension(currentBase)) {
        await checkNewExtensionSlice(diffMatches[i], diffMatches[i].types);
      }
    }
    cursors
      ..baseCursor = newBaseLimit + 1
      ..diffCursor = newDiffLimit + 1;
  }

  /// HL7's setPath: clears the id (the path is left as it is).
  Json setPath(Json ed, String path) => ed..id = null;

  /// HL7's fixForRedirect.
  String fixForRedirect(String path, String rootPath, String redirect) =>
      path.replaceAll(redirect, rootPath);

  /// HL7's resolveContentReference: the index of the element a content
  /// reference names, looking back from [currentBase].
  int resolveContentReference(List<Json> base, Json currentBase) {
    final ref = currentBase.contentReference!;
    final path = ref.substring(ref.indexOf('#') + 1);
    var res = base.indexOf(currentBase) - 1;
    while (res >= 0) {
      final ed = base[res];
      if (path == ed.path && !ed.hasSliceName) return res;
      res--;
    }
    return -1;
  }

  /// HL7's checkNewExtensionSlice: a new extension slice must identify its
  /// extension, by a profile or by fixing its url.
  Future<void> checkNewExtensionSlice(Json slice, List<Json> types) async {
    if (!slice.hasSliceName || slice.sliceName!.contains('/')) return;
    for (final tr in types) {
      if (tr.hasProfile) return;
    }
    final start = differential.indexOf(slice);
    final end = pu.findEndOfElement(differential, start);
    for (var i = start + 1; i <= end && i < differential.length; i++) {
      final ed = differential[i];
      if (ed.path == '${slice.path}.url' && (ed.hasFixed || ed.hasPattern)) {
        return;
      }
    }
    final extProfile = profiledExtensionFor(slice);
    if (extProfile != null) {
      final esd = await pu.fetchStructureDefinition(extProfile);
      if (esd != null) {
        pu.addMessage(
          diffPath(slice),
          formatMessage('SNAPSHOT_EXTENSION_SLICE_NOT_IN_EXTENSION', [
            slice.id,
            pu.versionedUrl(esd),
          ]),
          SnapshotSeverity.error,
        );
      }
      return;
    }
    final slicerSlice = findSlicerSlice(slice.id);
    final named = slice.hasId ? slice.id : '${slice.path}:${slice.sliceName}';
    pu.addMessage(
      diffPath(slice),
      slicerSlice != null
          ? formatMessage('SNAPSHOT_EXTENSION_SLICE_ON_SLICER', [
            slice.id,
            slicerSlice,
          ])
          : formatMessage('SNAPSHOT_EXTENSION_SLICE_UNIDENTIFIED', [named]),
      SnapshotSeverity.error,
    );
  }

  /// HL7's profiledExtensionFor.
  String? profiledExtensionFor(Json slice) {
    if (!slice.hasId || !slice.id!.contains('.')) return null;
    final pid = slice.id!.substring(0, slice.id!.lastIndexOf('.'));
    for (final ed in differential) {
      if (pid == ed.id) {
        for (final tr in ed.types) {
          if (tr.workingCode == 'Extension' && tr.hasProfile) {
            return tr.profiles.first;
          }
        }
        return null;
      }
    }
    return null;
  }

  /// HL7's findSlicerSlice.
  String? findSlicerSlice(String? id) {
    if (id == null) return null;
    final parts = id.split('.');
    for (var i = parts.length - 2; i >= 0; i--) {
      if (parts[i].contains(':')) {
        final np = [...parts];
        np[i] = np[i].substring(0, np[i].indexOf(':'));
        final nid = np.join('.');
        for (final ed in differential) {
          if (nid == ed.id) return nid;
        }
      }
    }
    return null;
  }

  /// HL7's diffPath.
  String diffPath(Json ed) =>
      'StructureDefinition.differential.element[${differential.indexOf(ed)}]';

  /// HL7's slicingSummary: the slicing's toString. HL7's slicing has no
  /// toString of its own, so its messages print the Java object's identity
  /// (ElementDefinition\$ElementDefinitionSlicingComponent@hash); this
  /// prints the slicing as ProfileUtilities.summarizeSlicing does.
  String slicingSummary(Json? s) => s == null ? 'null' : pu.summarizeSlicing(s);

  /// HL7's slicingMatches.
  bool slicingMatches(Json s1, Json s2) {
    if ((!s1.containsKey('ordered') && s2.containsKey('ordered')) ||
        (s1.containsKey('ordered') &&
            s2.containsKey('ordered') &&
            s1['ordered'] != s2['ordered'])) {
      return false;
    }
    if ((!s1.containsKey('rules') && s2.containsKey('rules')) ||
        (s1.containsKey('rules') &&
            s2.containsKey('rules') &&
            s1['rules'] != s2['rules'])) {
      return false;
    }
    return deepEquals(s1['discriminator'], s2['discriminator']);
  }

  /// The slicing HL7 gives a type-sliced element.
  static Json typeSlicing() => {
    'discriminator': [
      <String, dynamic>{'type': 'type', 'path': r'$this'},
    ],
    'ordered': false,
    'rules': 'closed',
  };

  /// HL7's processSimplePathWhereDiffsConstrainTypes.
  Future<void> processSimplePathWhereDiffsConstrainTypes(
    String currentBasePath,
    List<Json> diffMatches,
    List<TypeSlice> typeList,
    ProcessorState cursors,
  ) async {
    // implied type slices are built from this, not from the slicer
    final impliedSliceBase = cursors.base[cursors.baseCursor];
    var start = 0;
    final newBaseLimit = pu.findEndOfElement(cursors.base, cursors.baseCursor);
    var newDiffCursor = differential.indexOf(diffMatches[0]);
    Json? elementToRemove;
    final shortCut = typeList.isNotEmpty && typeList[0].type != null;
    final path = diffMatches[0].path;
    if (shortCut) {
      final ed = <String, dynamic>{
        'path': pu.determineTypeSlicePath(path, currentBasePath),
        if (!pu.isNewSlicingProcessing)
          'type': [
            for (final ts in typeList) <String, dynamic>{'code': ts.type},
          ],
        'slicing': typeSlicing(),
      };
      diffMatches.insert(0, ed);
      differential.insert(newDiffCursor, ed);
      elementToRemove = ed;
    } else {
      // if it's not a short cut, then the path has to be correct
      final t1 = currentBasePath.substring(
        currentBasePath.lastIndexOf('.') + 1,
      );
      final t2 = path.substring(path.lastIndexOf('.') + 1);
      if (t1 != t2) {
        throw DefinitionException(
          formatMessage('ED_PATH_WRONG_TYPE_MATCH', [
            path.replaceAll(t2, t1),
            path,
          ]),
        );
      }
    }
    var newDiffLimit = pu.findEndOfElement(differential, newDiffCursor);
    final s0 = diffMatches[0].slicing;
    if (s0?['ordered'] == true) {
      throw DefinitionException(
        formatMessage(
          'ERROR_AT_PATH__IN__TYPE_SLICING_WITH_SLICINGORDERED__TRUE',
          [currentBasePath, url],
        ),
      );
    }
    final disc = s0?['discriminator'] as List<dynamic>?;
    if (disc != null && disc.isNotEmpty) {
      if (disc.length != 1) {
        throw DefinitionException(
          formatMessage(
            'ERROR_AT_PATH__IN__TYPE_SLICING_WITH_SLICINGDISCRIMINATORCOUNT__1',
            [currentBasePath, url],
          ),
        );
      }
      final d = disc.first as Json;
      if (d['type'] != 'type') {
        throw DefinitionException(
          formatMessage(
            'ERROR_AT_PATH__IN__TYPE_SLICING_WITH_SLICINGDISCRIMINATORTYPE__'
            'TYPE',
            [currentBasePath, url],
          ),
        );
      }
      if (d['path'] != r'$this') {
        throw DefinitionException(
          formatMessage(
            'ERROR_AT_PATH__IN__TYPE_SLICING_WITH_SLICINGDISCRIMINATORPATH__'
            'THIS',
            [currentBasePath, url],
          ),
        );
      }
    }
    final where =
        (contextPathSource?.isNotEmpty ?? false)
            ? contextPathSource
            : currentBasePath;
    for (final ts in typeList) {
      if (ts.type != null) {
        final tn = pu.rootName(currentBasePath) + capitalize(ts.type!);
        if (!ts.defn.hasSliceName) {
          ts.defn.sliceName = tn;
        } else if (ts.defn.sliceName != tn) {
          if (pu.autoFixSliceNames) {
            ts.defn.sliceName = tn;
          } else {
            throw DefinitionException(
              formatMessage('ERROR_AT_PATH__SLICE_NAME_MUST_BE__BUT_IS_', [
                where,
                tn,
                ts.defn.sliceName,
              ]),
            );
          }
        }
        if (!ts.defn.hasType) {
          ts.defn.typeList.add(<String, dynamic>{'code': ts.type});
        } else if (ts.defn.types.length > 1) {
          throw DefinitionException(
            formatMessage(
              'ERROR_AT_PATH__SLICE_FOR_TYPE__HAS_MORE_THAN_ONE_TYPE_',
              [where, tn, ts.defn.typeSummary],
            ),
          );
        } else if (ts.defn.types[0].code != ts.type) {
          throw DefinitionException(
            formatMessage('ERROR_AT_PATH__SLICE_FOR_TYPE__HAS_WRONG_TYPE_', [
              where,
              tn,
              ts.defn.typeSummary,
            ]),
          );
        }
      }
    }
    final ncursors = ProcessorState(
      cursors.baseSource,
      cursors.base,
      cursors.baseCursor,
      newDiffCursor,
      cursors.contextName,
      cursors.resultPathBase,
    );
    final elementDefinition = await copy(
      baseLimit: newBaseLimit,
      diffLimit: newDiffLimit,
      profileName: profileName + pu.pathTail(diffMatches, 0),
      slicing: PathSlicingParams(true),
    ).processPaths(ncursors, null);
    if (elementDefinition == null) {
      throw DefinitionException(
        formatMessage('DID_NOT_FIND_TYPE_ROOT_', [path]),
      );
    }
    // type slicing is always closed; the differential might call it open,
    // but that just means it's not constraining the slices it doesn't
    // mention
    elementDefinition.slicing = typeSlicing();
    final slicerElement = deepCopy(elementDefinition);
    if (elementDefinition.types.length > 1) slicerElement.min = 0;
    start++;
    String? fixedType;
    for (var i = start; i < diffMatches.length; i++) {
      if (diffMatches[i].min > 0) {
        if (diffMatches.length > i + 1) {
          throw DefinitionException(
            formatMessage(
              'INVALID_SLICING__THERE_IS_MORE_THAN_ONE_TYPE_SLICE_AT__BUT_ONE_'
              'OF_THEM__HAS_MIN__1_SO_THE_OTHER_SLICES_CANNOT_EXIST',
              [diffMatches[i].path, diffMatches[i].sliceName],
            ),
          );
        }
        elementDefinition.min = 1;
        fixedType = await pu.determineFixedType(diffMatches, fixedType, i);
      }
      newDiffCursor = differential.indexOf(diffMatches[i]);
      newDiffLimit = pu.findEndOfElement(differential, newDiffCursor);
      final ncursors2 = ProcessorState(
        cursors.baseSource,
        cursors.base,
        cursors.baseCursor,
        newDiffCursor,
        cursors.contextName,
        cursors.resultPathBase,
      );
      await copy(
        baseLimit: newBaseLimit,
        diffLimit: newDiffLimit,
        profileName: profileName + pu.pathTail(diffMatches, i),
        slicing: PathSlicingParams(
          true,
          elementDefinition,
        )..withDiffs(diffMatches),
      ).processPaths(ncursors2, slicerElement);
    }
    if (elementToRemove != null) {
      differential.remove(elementToRemove);
      newDiffLimit--;
    }
    if (fixedType != null) {
      elementDefinition.types = [
        for (final tr in elementDefinition.types)
          if (tr.code == fixedType) tr,
      ];
    }
    if (elementDefinition.max != '0') {
      final allowedTypes = pu.getListOfTypes(elementDefinition);
      for (final t in typeList) {
        if (t.type != null) {
          allowedTypes.remove(t.type);
        } else if (t.defn.hasSliceName && t.defn.types.length == 1) {
          allowedTypes.remove(t.defn.types[0].code);
        }
      }
      if (allowedTypes.isNotEmpty) {
        if (currentBasePath.contains('xtension.value') && shortCut) {
          elementDefinition.types = [
            for (final tr in elementDefinition.types)
              if (!allowedTypes.contains(tr.code)) tr,
          ];
        } else {
          await addImpliedTypeSlices(
            elementDefinition,
            impliedSliceBase,
            currentBasePath,
            allowedTypes,
          );
        }
      }
    }
    cursors
      ..baseCursor = newBaseLimit + 1
      ..diffCursor = newDiffLimit + 1;
  }

  /// HL7's checkWalkIntoMultipleTypes: a differential walking into an
  /// element of several types (other than only Reference) may constrain
  /// only its extensions.
  void checkWalkIntoMultipleTypes(
    Json outcome,
    String path,
    int start,
    int end,
  ) {
    if (outcome.types.length < 2) return;
    if (!outcome.types.any((t) => t.workingCode != 'Reference')) return;
    var first = -1;
    for (var i = start; i < end && i < differential.length; i++) {
      final ed = differential[i];
      if (!isExtensionChild(ed.path, path)) {
        pu.diffErrorReported.add(ed);
        if (first == -1) first = i;
      }
    }
    if (first > -1) {
      pu.addMessage(
        'StructureDefinition.differential.element[$first]',
        formatMessage('_HAS_CHILDREN__AND_MULTIPLE_TYPES__IN_PROFILE_', [
          path,
          differential[first].path,
          pu.typeCode(outcome.types),
          profileName,
        ]),
        SnapshotSeverity.error,
      );
    }
  }

  /// HL7's isExtensionChild.
  bool isExtensionChild(String childPath, String path) {
    String? rest;
    if (childPath.startsWith('$path.')) {
      rest = childPath.substring(path.length + 1);
    } else if (path.endsWith('[x]')) {
      final stem = path.substring(0, path.length - 3);
      if (childPath.startsWith(stem) &&
          childPath.indexOf('.', stem.length) > -1) {
        rest = childPath.substring(childPath.indexOf('.', stem.length) + 1);
      }
    }
    if (rest == null) return false;
    return rest == 'extension' ||
        rest == 'modifierExtension' ||
        rest.startsWith('extension.') ||
        rest.startsWith('modifierExtension.');
  }

  /// HL7's oneMatchingElementInDifferential.
  bool oneMatchingElementInDifferential(
    bool slicingDone,
    String path,
    List<Json> diffMatches,
  ) {
    if (diffMatches.length != 1) return false;
    if (slicingDone) return true;
    if (pu.isImplicitSlicing(diffMatches[0], path)) return false;
    return !(diffMatches[0].hasSlicing ||
        (pu.isExtension(diffMatches[0]) && diffMatches[0].hasSliceName));
  }

  /// HL7's processSimplePathWithOneMatchingElementInDifferential.
  Future<Json?> processSimplePathWithOneMatchingElementInDifferential(
    Json currentBase,
    String currentBasePath,
    List<Json> diffMatches,
    ProcessorState cursors,
    Json? slicerElement,
  ) async {
    final fromSlicer = slicerElement != null;
    Json? template;
    Json? templateSD;
    // how much of each type profile's root has been merged into this element
    final typeProfileStatus = <String, String>{};
    final d0 = diffMatches[0];
    if (d0.hasType &&
        d0.types[0].workingCode == 'Reference' &&
        !await pu.isValidType(d0.types[0], currentBase)) {
      throw DefinitionException(
        formatMessage('VALIDATION_VAL_ILLEGAL_TYPE_CONSTRAINT', [
          url,
          d0.path,
          typeRefString(d0.types[0]),
          currentBase.typeSummary,
        ]),
      );
    }
    final id = d0.id ?? '';
    final lid = tail(id);
    if (lid.contains('/')) {
      pu.generateIds(
        result,
        url,
        sourceStructureDefinition['type'] as String?,
        sourceStructureDefinition,
      );
      // this is wrong if there's more than one reslice (HL7: one thing at
      // a time)
      final baseId =
          id.substring(0, id.length - lid.length) +
          lid.substring(0, lid.indexOf('/'));
      template = pu.getById(result, baseId);
      templateSD = sourceStructureDefinition;
    } else if (d0.hasType &&
        d0.types.length == 1 &&
        d0.types[0].hasProfile &&
        d0.types[0].workingCode != 'Reference' &&
        !(currentBase.hasType &&
            currentBase.types[0].hasProfile &&
            currentBase.types[0].profiles[0] == d0.types[0].profiles[0])) {
      final firstTypeProfile = d0.types[0].profiles[0];
      final profileElement = profileExtension(
        d0.types[0],
        0,
        extProfileElement,
      );
      var firstTypeSd = await pu.fetchStructureDefinition(firstTypeProfile);
      firstTypeSd ??= await pu.xverDefinitionOrThrow(firstTypeProfile, webUrl);
      if (firstTypeSd != null) {
        if (!pu.isGenerating(firstTypeSd) &&
            !await pu.isMatchingType(
              firstTypeSd,
              d0.types,
              profileElement,
            )) {
          throw DefinitionException(
            formatMessage('VALIDATION_VAL_PROFILE_WRONGTYPE2', [
              firstTypeSd['url'],
              d0.path,
              firstTypeSd['type'],
              firstTypeProfile,
              d0.types[0].workingCode,
            ]),
          );
        }
        if (pu.isGenerating(firstTypeSd)) {
          if (snapshotOf(firstTypeSd).isEmpty) {
            throw DefinitionException(
              formatMessage(
                'ATTEMPT_TO_USE_A_SNAPSHOT_ON_PROFILE__AS__BEFORE_IT_IS_'
                'GENERATED',
                [firstTypeSd['url'], 'Source for first element'],
              ),
            );
          }
        } else if (!hasSnapshot(firstTypeSd)) {
          await pu.generateSnapshotFor(firstTypeSd, webUrl);
        }
        Json? src;
        Json? srcSD;
        if (profileElement != null) {
          for (final t in snapshotOf(firstTypeSd)) {
            if (profileElement == t.id) {
              src = t;
              srcSD = firstTypeSd;
            }
          }
          if (src == null &&
              !pu.isGenerating(firstTypeSd) &&
              (currentBase.typeSummary == 'Extension' ||
                  currentBase.typeSummary == 'Resource')) {
            throw DefinitionException(
              formatMessage('UNABLE_TO_FIND_ELEMENT__IN_', [
                profileElement,
                firstTypeProfile,
              ]),
            );
          }
        } else {
          final snap = snapshotOf(firstTypeSd);
          if (snap.isEmpty) {
            throw DefinitionException(
              formatMessage('SNAPSHOT_IS_EMPTY', [
                pu.versionedUrl(firstTypeSd),
                'Source for first element',
              ]),
            );
          }
          final s0 = deepCopy(snap[0]);
          src = s0;
          srcSD = firstTypeSd;
          if (!s0.path.contains('.') && firstTypeSd['kind'] == 'resource') {
            s0.remove('constraint');
          }
        }
        if (src != null &&
            (currentBase.typeSummary == 'Extension' ||
                currentBase.typeSummary == 'Resource')) {
          template = merge(src, slicerElement)..path = currentBase.path;
          templateSD = srcSD;
          if (firstTypeSd['kind'] == 'resource') {
            typeProfileStatus[canonicalWithoutVersion(firstTypeProfile)!] =
                'partial';
          }
          template.sliceName = null;
          if (d0.types[0].code != 'Extension') {
            template
              ..remove('min')
              ..remove('max');
            if (currentBase.hasMin) template['min'] = currentBase['min'];
            if (currentBase.hasMax) template['max'] = currentBase['max'];
          }
        }
      }
    }
    final Json filled;
    if (template == null) {
      filled = deepCopy(currentBase);
      templateSD = cursors.baseSource;
    } else {
      filled = pu.fillOutFromBase(template, currentBase);
    }
    final outcome = pu.updateURLs(url, webUrl, filled, true);
    outcome.path = pu.fixedPathDest(
      contextPathTarget,
      outcome.path,
      redirector,
      contextPathSource,
    );
    final res = outcome;
    pu.updateFromBase(
      outcome,
      currentBase,
      sourceStructureDefinition['url'] as String?,
    );
    if (d0.hasSliceName) {
      template = pu.updateURLs(
        url,
        webUrl,
        merge(currentBase, slicerElement),
        true,
      );
      template.path = pu.fixedPathDest(
        contextPathTarget,
        template.path,
        redirector,
        contextPathSource,
      );
      checkToSeeIfSlicingExists(d0, template);
      outcome.sliceName = d0.sliceName;
      if (!d0.hasMin) {
        final slicer = slicing.elementDefinition;
        if ((slicer == null || slicer.slicing?['rules'] != 'closed') &&
            !currentBase.hasSliceName) {
          // hack work around for problems with snapshots in official
          // releases (HL7)
          if (!currentBasePath.endsWith('xtension.value[x]')) outcome.min = 0;
        } else if (slicer != null &&
            slicer.slicing?['rules'] == 'closed' &&
            slicing.slices.length > 1) {
          outcome.min = 0;
        }
      }
    }
    pu.markExtensions(outcome, false, templateSD);
    final typeProfileForRoot = await getTypeProfileForRootMerge(
      d0,
      currentBase,
    );
    if (typeProfileForRoot != null) {
      await mergeTypeProfileRoot(
        outcome,
        typeProfileForRoot,
        '$profileName.${outcome.path}',
        typeProfileStatus,
      );
    }
    if (currentBase.hasSliceName && currentBase.sliceName == d0.sliceName) {
      // constraining an existing slice - see checkExtensionDoco
      pu.inheritedInlineExtension.add(outcome);
    }
    await pu.updateFromDefinition(
      outcome,
      d0,
      profileName,
      trimDifferential,
      url,
      sourceStructureDefinition,
      derived,
      diffPath(d0),
      fromSlicer: fromSlicer,
    );
    pu.inheritedInlineExtension.remove(outcome);
    await markTypeProfileConstraints(outcome, currentBase, typeProfileStatus);
    if (slicerElement != null && outcome.maxAsInt > slicerElement.maxAsInt) {
      outcome.max = slicerElement.max;
    }
    outcome.slicing = null;
    if (cursors.resultPathBase == null) {
      cursors.resultPathBase = outcome.path;
    } else if (!outcome.path.startsWith(cursors.resultPathBase!)) {
      throw DefinitionException(formatMessage('ADDING_WRONG_PATH'));
    }
    addToResult(outcome);
    cursors
      ..baseCursor += 1
      ..diffCursor = differential.indexOf(d0) + 1;
    // don't want to do this for the root, since that's base, and we're
    // already processing it
    if (diffLimit >= cursors.diffCursor &&
        outcome.path.contains('.') &&
        (await pu.isDataType(outcome.types) ||
            pu.isBaseResource(outcome.types) ||
            outcome.hasContentReference)) {
      if (pu.pathStartsWith(
            differential[cursors.diffCursor].path,
            '${d0.path}.',
          ) &&
          !pu.baseWalksInto(cursors.base, cursors.baseCursor)) {
        if (outcome.types.length > 1 &&
            outcome.path.endsWith('[x]') &&
            !d0.path.endsWith('[x]')) {
          final en = tail(outcome.path);
          final tn = tail(d0.path);
          var t = tn.substring(en.length - 3);
          if (await pu.isPrimitive(uncapitalize(t))) t = uncapitalize(t);
          // keep any additional information
          final ntr = pu.getByTypeName(outcome.types, t);
          if (ntr.isEmpty) ntr.add(<String, dynamic>{'code': t});
          outcome.types = ntr;
        }
        final start = cursors.diffCursor;
        while (cursors.diffCursor <= diffLimit &&
            differential.length > cursors.diffCursor &&
            pu.pathStartsWith(
              differential[cursors.diffCursor].path,
              '${d0.path}.',
            )) {
          cursors.diffCursor++;
        }
        checkWalkIntoMultipleTypes(outcome, d0.path, start, cursors.diffCursor);
        if (outcome.hasContentReference) {
          final target = await pu.getElementById(
            sourceStructureDefinition,
            cursors.base,
            outcome.contentReference!,
          );
          if (target == null) {
            throw DefinitionException(
              formatMessage('UNABLE_TO_RESOLVE_REFERENCE_TO_', [
                outcome.contentReference,
              ]),
            );
          }
          pu.replaceFromContentReference(outcome, target.element);
          final sameSource = identical(
            target.source,
            sourceStructureDefinition,
          );
          final base = sameSource ? cursors.base : snapshotOf(target.source);
          final newBaseCursor = base.indexOf(target.element) + 1;
          var newBaseLimit = newBaseCursor;
          while (newBaseLimit < base.length &&
              base[newBaseLimit].path.startsWith('${target.element.path}.')) {
            newBaseLimit++;
          }
          final ncursors = ProcessorState(
            sameSource ? cursors.baseSource : target.source,
            base,
            newBaseCursor,
            start - 1,
            cursors.contextName,
            cursors.resultPathBase,
          );
          await copy(
            baseLimit: newBaseLimit - 1,
            diffLimit: cursors.diffCursor - 1,
            contextPathSource: target.element.path,
            contextPathTarget: d0.path,
            redirector: pu.redirectorStack(
              redirector,
              outcome,
              currentBasePath,
            ),
            sourceStructureDefinition: sameSource ? null : target.source,
            slicing: PathSlicingParams(),
          ).processPaths(ncursors, null);
        } else {
          Json? dt;
          Json? tr;
          if (outcome.types.length > 1) {
            final types = {for (final t in outcome.types) t.code};
            if (types.length == 1) {
              tr = outcome.types.first;
            } else {
              dt = await pu.getProfileForDataTypeCode('Element');
            }
          } else {
            tr = outcome.types.first;
          }
          if (dt == null && tr != null) {
            dt =
                tr.profiles.length > 1
                    ? await pu.fetchTypeDefinition(tr.workingCode)
                    : await pu.getProfileForDataType(tr, webUrl, derived);
          }
          if (dt == null) {
            throw DefinitionException(
              formatMessage(
                '_HAS_CHILDREN__FOR_TYPE__IN_PROFILE__BUT_CANT_FIND_TYPE',
                [
                  d0.path,
                  differential[cursors.diffCursor].path,
                  pu.typeCode(outcome.types),
                  profileName,
                ],
              ),
            );
          }
          cursors.contextName = dt['url'] as String?;
          final dtSnapshot = snapshotOf(dt);
          await copy(
            baseLimit: dtSnapshot.length - 1,
            diffLimit: cursors.diffCursor - 1,
            webUrl: pu.getWebUrl(dt, webUrl),
            profileName: profileName + pu.pathTail(diffMatches, 0),
            contextPathSource: d0.path,
            contextPathTarget: outcome.path,
            redirector: [],
            slicing: PathSlicingParams(),
          ).processPaths(
            // starting again on the data type, but skip the root
            ProcessorState(
              dt,
              dtSnapshot,
              1,
              start,
              cursors.contextName,
              cursors.resultPathBase,
            ),
            null,
          );
        }
      }
    }
    return res;
  }

  /// HL7's getTypeProfileForRootMerge: the data type profile the
  /// differential gives the element (and its base does not), with a
  /// snapshot, so its root can be merged into the element.
  Future<Json?> getTypeProfileForRootMerge(Json diffItem, Json base) async {
    if (diffItem.types.length != 1 || diffItem.types[0].profiles.length != 1) {
      return null;
    }
    final profile = diffItem.types[0].profiles[0];
    if (profileExtension(diffItem.types[0], 0, extProfileElement) != null) {
      return null;
    }
    // already in the base, so already merged
    if (baseHasProfile(base, profile)) return null;
    final sd = await pu.fetchStructureDefinition(profile);
    if (sd == null || !isDataTypeProfile(sd)) return null;
    if (!hasSnapshot(sd) && !pu.isGenerating(sd)) {
      await pu.generateSnapshotFor(sd, webUrl);
    }
    return snapshotOf(sd).isEmpty ? null : sd;
  }

  /// HL7's mergeTypeProfileRoot.
  Future<void> mergeTypeProfileRoot(
    Json outcome,
    Json typeProfile,
    String path,
    Map<String, String> typeProfileStatus,
  ) async {
    final before = deepCopy(outcome);
    final merger = TypeProfileRootMerger(pu);
    final msgs = await merger.merge(outcome, typeProfile, path);
    msgs.forEach(pu.messages.add);
    final String status;
    if (msgs.isEmpty && merger.complete) {
      status = 'full';
    } else if (msgs.isEmpty && deepEquals(before, outcome)) {
      status = 'none';
    } else {
      status = 'partial';
    }
    typeProfileStatus[canonicalWithoutVersion(typeProfile['url'] as String?)!] =
        status;
  }

  /// HL7's markTypeProfileConstraints.
  Future<void> markTypeProfileConstraints(
    Json outcome,
    Json? base,
    Map<String, String> typeProfileStatus,
  ) async {
    for (final tr in outcome.types) {
      if (tr.workingCode == 'Extension') continue;
      final profiles = tr.profiles;
      for (var i = 0; i < profiles.length; i++) {
        if (profileExtension(tr, i, extTypeProfileConstraints) == null) {
          final url = canonicalWithoutVersion(profiles[i]);
          String? status;
          if (typeProfileStatus.containsKey(url)) {
            status = typeProfileStatus[url];
          } else {
            final found = findProfile(base, url);
            status =
                found != null
                    ? profileExtension(
                      found.$1,
                      found.$2,
                      extTypeProfileConstraints,
                    )
                    : 'none';
          }
          if (status != null) {
            addProfileExtension(tr, i, extTypeProfileConstraints, {
              'valueCode': status,
            });
          }
        }
      }
    }
  }

  /// HL7's findProfile: the type and index in [base] of the profile [url].
  (Json, int)? findProfile(Json? base, String? url) {
    if (base != null) {
      for (final tr in base.types) {
        final profiles = tr.profiles;
        for (var i = 0; i < profiles.length; i++) {
          if (url != null && url == canonicalWithoutVersion(profiles[i])) {
            return (tr, i);
          }
        }
      }
    }
    return null;
  }

  /// HL7's baseHasProfile.
  bool baseHasProfile(Json base, String profile) {
    final p = canonicalWithoutVersion(profile);
    for (final tr in base.types) {
      for (final ct in tr.profiles) {
        if (p != null && p == canonicalWithoutVersion(ct)) return true;
      }
    }
    return false;
  }

  /// HL7's canonicalWithoutVersion.
  static String? canonicalWithoutVersion(String? url) =>
      url == null || !url.contains('|')
          ? url
          : url.substring(0, url.indexOf('|'));

  /// HL7's isDataTypeProfile.
  bool isDataTypeProfile(Json sd) =>
      (sd['kind'] == 'complex-type' || sd['kind'] == 'primitive-type') &&
      sd['derivation'] == 'constraint' &&
      sd['type'] != 'Extension';

  /// HL7's merge, with APPLY_PROPERTIES_FROM_SLICER false: a copy of
  /// [src].
  Json merge(Json src, Json? slicer) => deepCopy(src);

  /// HL7's checkToSeeIfSlicingExists.
  void checkToSeeIfSlicingExists(Json ed, Json template) {
    var i = result.length - 1;
    Json? m;
    while (i >= 0) {
      final t = result[i];
      if (pathsMatch(t.path, ed.path) &&
          (t.hasSlicing || t.hasSliceName || t.path.endsWith('[x]'))) {
        m = t;
        break;
      }
      if (pathDepth(t.path) < pathDepth(ed.path)) break;
      i--;
    }
    if (m == null) {
      if (template.path.endsWith('.extension')) {
        final s = (template['slicing'] ??= <String, dynamic>{}) as Json;
        s['rules'] = 'open';
        s['ordered'] = false;
        ((s['discriminator'] ??= <dynamic>[]) as List<dynamic>).add(
          <String, dynamic>{
            'type': 'value',
            'path': 'url',
          },
        );
        addToResult(template);
      } else if (isJumpingIntoTypeSlicing(ed, template)) {
        final s = (template['slicing'] ??= <String, dynamic>{}) as Json;
        s['rules'] = 'closed';
        s['ordered'] = false;
        ((s['discriminator'] ??= <dynamic>[]) as List<dynamic>).add(
          <String, dynamic>{
            'type': 'type',
            'path': r'$this',
          },
        );
        addToResult(template);
      }
    }
  }

  /// HL7's pathDepth: the number of dots.
  int pathDepth(String path) => '.'.allMatches(path).length;

  /// HL7's isJumpingIntoTypeSlicing.
  bool isJumpingIntoTypeSlicing(Json ed, Json template) =>
      template.path.endsWith('[x]') &&
      !template.hasSliceName &&
      !template.hasSlicing &&
      ed.hasSliceName &&
      ed.types.isNotEmpty;

  /// HL7's pathsMatch.
  bool pathsMatch(String path1, String path2) {
    final p1 = path1.split('.');
    final p2 = path2.split('.');
    if (p1.length != p2.length) return false;
    for (var i = 0; i < p1.length; i++) {
      final pp1 = p1[i];
      final pp2 = p2[i];
      if (pp1 != pp2) {
        if (pp1.endsWith('[x]')) {
          if (!pp2.startsWith(pp1.substring(0, pp1.length - 3))) return false;
        } else if (pp2.endsWith('[x]')) {
          if (!pp1.startsWith(pp2.substring(0, pp2.length - 3))) return false;
        } else {
          return false;
        }
      }
    }
    return true;
  }

  /// HL7's indexOfFirstNonChild.
  int indexOfFirstNonChild(
    List<Json> base,
    Json currentBase,
    int i,
    int baseLimit,
  ) {
    var index = base.indexOf(currentBase);
    if (index == -1) return baseLimit + 1; // though this is an error
    if (index == baseLimit - 1) return baseLimit + 1;
    index++;
    while (index < baseLimit && index < base.length) {
      if (!base[index].path.startsWith('${currentBase.path}.')) {
        return index + 1;
      }
      index++;
    }
    return baseLimit + 1;
  }

  /// HL7's baseHasChildren.
  bool baseHasChildren(List<Json> base, Json ed) {
    final index = base.indexOf(ed);
    if (index == -1 || index >= base.length - 1) return false;
    return isChildOf(base[index + 1].path, ed.path);
  }

  /// HL7's isChildOf.
  bool isChildOf(String sub, String focus) =>
      focus.endsWith('[x]')
          ? sub.startsWith(focus.substring(0, focus.length - 3))
          : sub.startsWith('$focus.');

  /// HL7's processSimplePathWithEmptyDiffMatches: the differential says
  /// nothing about the element itself.
  Future<void> processSimplePathWithEmptyDiffMatches(
    Json currentBase,
    String currentBasePath,
    List<Json> diffMatches,
    ProcessorState cursors,
  ) async {
    final outcome = pu.updateURLs(url, webUrl, deepCopy(currentBase), true);
    outcome.path = pu.fixedPathDest(
      contextPathTarget,
      outcome.path,
      redirector,
      contextPathSource,
    );
    pu
      ..updateFromBase(
        outcome,
        currentBase,
        sourceStructureDefinition['url'] as String?,
      )
      ..updateConstraintSources(
        outcome,
        sourceStructureDefinition['url'] as String?,
      )
      ..checkExtensions(outcome)
      ..markExtensions(outcome, false, cursors.baseSource);
    await pu.updateFromObligationProfiles(outcome);
    pu
      ..updateURLs(url, webUrl, outcome, true)
      ..markDerived(outcome);
    if (cursors.resultPathBase == null) {
      cursors.resultPathBase = outcome.path;
    } else if (!outcome.path.startsWith(cursors.resultPathBase!)) {
      throw DefinitionException(
        formatMessage('ADDING_WRONG_PATH__OUTCOMEGETPATH___RESULTPATHBASE__', [
          outcome.path,
          cursors.resultPathBase,
        ]),
      );
    }
    addToResult(outcome);
    if (pu.hasInnerDiffMatches(
      differential,
      currentBasePath,
      cursors.diffCursor,
      diffLimit,
      cursors.base,
      allowSlices: true,
    )) {
      if (baseHasChildren(cursors.base, currentBase)) {
        // not a new type here
        var newBaseLimit = cursors.baseCursor + 1;
        while (newBaseLimit < cursors.base.length &&
            cursors.base[newBaseLimit].path.startsWith(
              '${cursors.base[cursors.baseCursor].path}.',
            )) {
          newBaseLimit++;
        }
        final ncursors = ProcessorState(
          cursors.baseSource,
          cursors.base,
          cursors.baseCursor + 1,
          cursors.diffCursor,
          cursors.contextName,
          cursors.resultPathBase,
        );
        await copy(
          slicing: PathSlicingParams(),
          baseLimit: newBaseLimit - 1,
        ).processPaths(ncursors, null);
        cursors
          ..baseCursor =
              newBaseLimit -
              1 // will get +1 below
          ..diffCursor = ncursors.diffCursor;
      } else {
        if (outcome.types.isEmpty && !outcome.hasContentReference) {
          throw DefinitionException(
            formatMessage('_HAS_NO_CHILDREN__AND_NO_TYPES_IN_PROFILE_', [
              currentBasePath,
              differential[cursors.diffCursor].path,
              profileName,
            ]),
          );
        }
        if (!pu.pathStartsWith(
          differential[cursors.diffCursor].path,
          '$currentBasePath.',
        )) {
          cursors.diffCursor++;
        }
        final start = cursors.diffCursor;
        while (differential.length > cursors.diffCursor &&
            pu.pathStartsWith(
              differential[cursors.diffCursor].path,
              '$currentBasePath.',
            )) {
          cursors.diffCursor++;
        }
        checkWalkIntoMultipleTypes(
          outcome,
          currentBasePath,
          start,
          cursors.diffCursor,
        );
        if (outcome.hasContentReference) {
          final tgt = await pu.getElementById(
            sourceStructureDefinition,
            cursors.base,
            outcome.contentReference!,
          );
          if (tgt == null) {
            throw DefinitionException(
              formatMessage('UNABLE_TO_RESOLVE_REFERENCE_TO_', [
                outcome.contentReference,
              ]),
            );
          }
          pu.replaceFromContentReference(outcome, tgt.element);
          if (!identical(tgt.source, sourceStructureDefinition)) {
            cursors.base = snapshotOf(tgt.source);
            final newBaseCursor = cursors.base.indexOf(tgt.element) + 1;
            var newBaseLimit = newBaseCursor;
            while (newBaseLimit < cursors.base.length &&
                cursors.base[newBaseLimit].path.startsWith(
                  '${tgt.element.path}.',
                )) {
              newBaseLimit++;
            }
            await copy(
              baseLimit: newBaseLimit - 1,
              diffLimit: cursors.diffCursor - 1,
              contextPathSource: tgt.element.path,
              contextPathTarget:
                  diffMatches.isEmpty ? null : diffMatches[0].path,
              redirector: pu.redirectorStack(
                redirector,
                outcome,
                currentBasePath,
              ),
              sourceStructureDefinition: tgt.source,
              slicing: PathSlicingParams(),
            ).processPaths(
              ProcessorState(
                cursors.baseSource,
                cursors.base,
                newBaseCursor,
                start - 1,
                cursors.contextName,
                cursors.resultPathBase,
              ),
              null,
            );
          } else {
            final newBaseCursor = cursors.base.indexOf(tgt.element) + 1;
            var newBaseLimit = newBaseCursor;
            while (newBaseLimit < cursors.base.length &&
                cursors.base[newBaseLimit].path.startsWith(
                  '${tgt.element.path}.',
                )) {
              newBaseLimit++;
            }
            await copy(
              baseLimit: newBaseLimit - 1,
              diffLimit: cursors.diffCursor - 1,
              contextPathSource: tgt.element.path,
              contextPathTarget: outcome.path,
              redirector: pu.redirectorStack(
                redirector,
                outcome,
                currentBasePath,
              ),
              slicing: PathSlicingParams(),
            ).processPaths(
              ProcessorState(
                cursors.baseSource,
                cursors.base,
                newBaseCursor,
                start,
                cursors.contextName,
                cursors.resultPathBase,
              ),
              null,
            );
          }
        } else {
          final dt =
              outcome.types.length > 1
                  ? await pu.fetchTypeDefinition('Element')
                  : await pu.getProfileForDataType(
                    outcome.types[0],
                    webUrl,
                    derived,
                  );
          if (dt == null) {
            throw DefinitionException(
              formatMessage('UNKNOWN_TYPE__AT_', [
                typeRefString(outcome.types[0]),
                currentBasePath,
              ]),
            );
          }
          cursors.contextName = dt['url'] as String?;
          final dtSnapshot = snapshotOf(dt);
          await copy(
            baseLimit: dtSnapshot.length - 1,
            diffLimit: cursors.diffCursor - 1,
            webUrl: pu.getWebUrl(dt, webUrl),
            contextPathSource: currentBasePath,
            contextPathTarget: outcome.path,
            redirector:
                redirector.isEmpty
                    ? null
                    : pu.redirectorStack(
                      redirector,
                      currentBase,
                      currentBasePath,
                    ),
            slicing: PathSlicingParams(),
          ).processPaths(
            // starting again on the data type, but skip the root
            ProcessorState(
              dt,
              dtSnapshot,
              1,
              start,
              cursors.contextName,
              cursors.resultPathBase,
            ),
            null,
          );
        }
      }
    }
    cursors.baseCursor++;
  }

  /// HL7's processPathWithSlicedBase: the base element is sliced.
  Future<void> processPathWithSlicedBase(
    Json currentBase,
    String currentBasePath,
    List<Json> diffMatches,
    List<TypeSlice> typeList,
    ProcessorState cursors,
  ) async {
    final path = currentBase.path;
    if (diffMatches.isEmpty) {
      await processPathWithSlicedBaseAndEmptyDiffMatches(
        currentBase,
        currentBasePath,
        diffMatches,
        cursors,
        path,
      );
    } else if (await pu.diffsConstrainTypes(
      diffMatches,
      currentBasePath,
      typeList,
    )) {
      await processPathWithSlicedBaseWhereDiffsConstrainTypes(
        currentBasePath,
        diffMatches,
        typeList,
        cursors,
      );
    } else {
      await processPathWithSlicedBaseDefault(
        currentBase,
        currentBasePath,
        diffMatches,
        cursors,
        path,
      );
    }
  }

  /// HL7's processPathWithSlicedBaseDefault.
  Future<void> processPathWithSlicedBaseDefault(
    Json currentBase,
    String currentBasePath,
    List<Json> diffMatches,
    ProcessorState cursors,
    String path,
  ) async {
    final closed = currentBase.slicing?['rules'] == 'closed';
    var diffpos = 0;
    final d0 = diffMatches[0];
    if (d0.hasSlicing) {
      // it might be null if the differential doesn't want to say anything
      // about slicing
      final dSlice = d0.slicing!;
      final bSlice = currentBase.slicing!;
      if (dSlice.containsKey('ordered') &&
          bSlice.containsKey('ordered') &&
          !pu.orderMatches(dSlice['ordered'], bSlice['ordered'])) {
        throw DefinitionException(
          formatMessage(
            'SLICING_RULES_ON_DIFFERENTIAL__DO_NOT_MATCH_THOSE_ON_BASE___ORDER_'
            '__',
            [
              pu.summarizeSlicing(dSlice),
              pu.summarizeSlicing(bSlice),
              path,
              cursors.contextName,
            ],
          ),
        );
      }
      if (!pu.discriminatorMatches(
        dSlice['discriminator'] as List<dynamic>?,
        bSlice['discriminator'] as List<dynamic>?,
      )) {
        throw DefinitionException(
          formatMessage(
            'SLICING_RULES_ON_DIFFERENTIAL__DO_NOT_MATCH_THOSE_ON_BASE___'
            'DISCIMINATOR___',
            [
              pu.summarizeSlicing(dSlice),
              pu.summarizeSlicing(bSlice),
              path,
              url,
            ],
          ),
        );
      }
      if (!currentBase.path.endsWith('[x]') &&
          !pu.ruleMatches(
            dSlice['rules'] as String?,
            bSlice['rules'] as String?,
          )) {
        throw DefinitionException(
          formatMessage(
            'SLICING_RULES_ON_DIFFERENTIAL__DO_NOT_MATCH_THOSE_ON_BASE___RULE__'
            '_',
            [
              pu.summarizeSlicing(dSlice),
              pu.summarizeSlicing(bSlice),
              path,
              cursors.contextName,
            ],
          ),
        );
      }
    }
    var outcome = pu.updateURLs(url, webUrl, deepCopy(currentBase), true);
    outcome.path = pu.fixedPathDest(
      contextPathTarget,
      outcome.path,
      redirector,
      contextPathSource,
    );
    pu.updateFromBase(
      outcome,
      currentBase,
      sourceStructureDefinition['url'] as String?,
    );
    if (d0.hasSlicing || !d0.hasSliceName) {
      pu.updateFromSlicing(outcome.slicing, d0.slicing);
      final typeProfileStatus = <String, String>{};
      final typeProfileForRoot = await getTypeProfileForRootMerge(
        d0,
        currentBase,
      );
      if (typeProfileForRoot != null) {
        await mergeTypeProfileRoot(
          outcome,
          typeProfileForRoot,
          '$profileName.${outcome.path}',
          typeProfileStatus,
        );
      }
      // if there's no slice, we don't want to update the unsliced
      // description
      await pu.updateFromDefinition(
        outcome,
        d0,
        profileName,
        closed,
        url,
        sourceStructureDefinition,
        derived,
        diffPath(d0),
        fromSlicer: false,
      );
      await markTypeProfileConstraints(outcome, currentBase, typeProfileStatus);
    } else {
      pu.autoAddedSlicing.add(outcome);
    }
    pu.markExtensions(outcome, false, cursors.baseSource);
    addToResult(outcome);
    // it's not real content, just the slice
    if (!d0.hasSliceName) diffpos++;
    if (pu.hasInnerDiffMatches(
      differential,
      currentBasePath,
      cursors.diffCursor,
      diffLimit,
      cursors.base,
      allowSlices: false,
    )) {
      final newBaseLimit = pu.findEndOfElement(
        cursors.base,
        cursors.baseCursor,
      );
      final ndx = differential.indexOf(d0);
      final newDiffCursor = ndx + (d0.hasSlicing ? 1 : 0);
      final newDiffLimit = pu.findEndOfElement(differential, ndx);
      if (newBaseLimit == cursors.baseCursor) {
        final b = cursors.base[cursors.baseCursor];
        if (b.types.length != 1) {
          throw DefinitionException(
            formatMessage(
              'DIFFERENTIAL_WALKS_INTO____BUT_THE_BASE_DOES_NOT_AND_THERE_IS_'
              'NOT_A_SINGLE_FIXED_TYPE_THE_TYPE_IS__THIS_IS_NOT_HANDLED_YET',
              [currentBasePath, edString(d0), b.typeSummary],
            ),
          );
        }
        final dt = await pu.getProfileForDataType(b.types[0], webUrl, derived);
        if (dt == null) {
          throw DefinitionException(
            formatMessage('UNKNOWN_TYPE__AT_', [
              if (outcome.types.isEmpty)
                null
              else
                typeRefString(outcome.types[0]),
              d0.path,
            ]),
          );
        }
        cursors.contextName = dt['url'] as String?;
        while (differential.length > cursors.diffCursor &&
            pu.pathStartsWith(
              differential[cursors.diffCursor].path,
              '$currentBasePath.',
            )) {
          cursors.diffCursor++;
        }
        final dtSnapshot = snapshotOf(dt);
        await copy(
          baseLimit: dtSnapshot.length - 1,
          diffLimit: newDiffLimit,
          webUrl: pu.getWebUrl(dt, webUrl),
          contextPathSource: currentBasePath,
          contextPathTarget: outcome.path,
          redirector: [],
          slicing: PathSlicingParams(),
        ).processPaths(
          ProcessorState(
            dt,
            dtSnapshot,
            1,
            newDiffCursor,
            cursors.contextName,
            cursors.resultPathBase,
          ),
          null,
        );
      } else {
        await copy(
          baseLimit: newBaseLimit,
          diffLimit: newDiffLimit,
          profileName: profileName + pu.pathTail(diffMatches, 0),
          slicing: PathSlicingParams(),
        ).processPaths(
          ProcessorState(
            cursors.baseSource,
            cursors.base,
            cursors.baseCursor + 1,
            newDiffCursor,
            cursors.contextName,
            cursors.resultPathBase,
          ),
          null,
        );
      }
    } else if (currentBase.types.isNotEmpty &&
        currentBase.types[0].code == 'BackboneElement') {
      final newBaseLimit = pu.findEndOfElement(
        cursors.base,
        cursors.baseCursor,
      );
      for (var i = cursors.baseCursor + 1; i <= newBaseLimit; i++) {
        outcome = pu.updateURLs(url, webUrl, deepCopy(cursors.base[i]), true);
        outcome.path = pu.fixedPathDest(
          contextPathTarget,
          outcome.path,
          redirector,
          contextPathSource,
        );
        pu.markExtensions(outcome, false, sourceStructureDefinition);
        addToResult(outcome);
      }
    }
    final baseMatches = pu.getSiblings(cursors.base, currentBase);
    for (var baseIndex = 0; baseIndex < baseMatches.length; baseIndex++) {
      final baseItem = baseMatches[baseIndex];
      cursors.baseCursor = cursors.base.indexOf(baseItem);
      outcome = pu.updateURLs(url, webUrl, deepCopy(baseItem), true);
      pu.updateFromBase(
        outcome,
        currentBase,
        sourceStructureDefinition['url'] as String?,
      );
      outcome
        ..path = pu.fixedPathDest(
          contextPathTarget,
          outcome.path,
          redirector,
          contextPathSource,
        )
        ..slicing = null;
      pu.markExtensions(outcome, false, sourceStructureDefinition);
      if (!outcome.path.startsWith(cursors.resultPathBase ?? '')) {
        throw DefinitionException(formatMessage('ADDING_WRONG_PATH'));
      }
      if (diffpos < diffMatches.length &&
          diffMatches[diffpos].hasSliceName &&
          diffMatches[diffpos].sliceName == outcome.sliceName) {
        final newBaseLimit = pu.findEndOfElement(
          cursors.base,
          cursors.baseCursor,
        );
        final newDiffCursor = differential.indexOf(diffMatches[diffpos]);
        final newDiffLimit = pu.findEndOfElement(differential, newDiffCursor);
        await copy(
          baseLimit: newBaseLimit,
          diffLimit: newDiffLimit,
          profileName: profileName + pu.pathTail(diffMatches, diffpos),
          trimDifferential: closed,
          slicing: PathSlicingParams(true),
        ).processPaths(
          ProcessorState(
            cursors.baseSource,
            cursors.base,
            cursors.baseCursor,
            newDiffCursor,
            cursors.contextName,
            cursors.resultPathBase,
          ),
          null,
        );
        cursors
          ..baseCursor = newBaseLimit
          ..diffCursor = newDiffLimit + 1;
        diffpos++;
      } else {
        addToResult(outcome);
        cursors.baseCursor++;
        while (cursors.baseCursor < cursors.base.length &&
            cursors.base[cursors.baseCursor].path.startsWith(path) &&
            cursors.base[cursors.baseCursor].path != path) {
          outcome = pu.updateURLs(
            url,
            webUrl,
            deepCopy(cursors.base[cursors.baseCursor]),
            true,
          );
          outcome.path = pu.fixedPathDest(
            contextPathTarget,
            outcome.path,
            redirector,
            contextPathSource,
          );
          if (!outcome.path.startsWith(cursors.resultPathBase ?? '')) {
            throw DefinitionException(formatMessage('ADDING_WRONG_PATH'));
          }
          pu.markExtensions(outcome, false, sourceStructureDefinition);
          addToResult(outcome);
          cursors.baseCursor++;
        }
        cursors.baseCursor--;
      }
      if (!closed && isLastOfSliceGroup(baseMatches, baseIndex)) {
        final group = sliceGroup(baseItem.sliceName);
        while (diffpos < diffMatches.length &&
            isNewResliceOf(diffMatches[diffpos], group, baseMatches)) {
          outcome = await processNewSlice(
            diffMatches[diffpos],
            currentBase,
            currentBasePath,
            cursors,
          );
          diffpos++;
        }
      }
    }
    if (closed &&
        diffpos < diffMatches.length &&
        !currentBase.path.endsWith('[x]')) {
      throw DefinitionException(
        formatMessage(
          'THE_BASE_SNAPSHOT_MARKS_A_SLICING_AS_CLOSED_BUT_THE_DIFFERENTIAL_'
          'TRIES_TO_EXTEND_IT_IN__AT__',
          [profileName, path, currentBasePath],
        ),
      );
    }
    if (diffpos != diffMatches.length) {
      while (diffpos < diffMatches.length) {
        final diffItem = diffMatches[diffpos];
        for (final baseItem in baseMatches) {
          if (baseItem.sliceName == diffItem.sliceName) {
            throw DefinitionException(
              formatMessage('NAMED_ITEMS_ARE_OUT_OF_ORDER_IN_THE_SLICE'),
            );
          }
        }
        outcome = await processNewSlice(
          diffItem,
          currentBase,
          currentBasePath,
          cursors,
        );
        diffpos++;
      }
      if (outcome.hasContentReference && outcome.hasType) {
        outcome.remove('type');
      }
    }
    cursors.baseCursor++;
  }

  /// HL7's processNewSlice: a slice the base does not have.
  Future<Json> processNewSlice(
    Json diffItem,
    Json currentBase,
    String currentBasePath,
    ProcessorState cursors,
  ) async {
    final id = diffItem.id ?? '';
    final lid = tail(id);
    var template = currentBase;
    SliceTemplate? sliceTemplate;
    if (lid.contains('/')) {
      pu.generateIds(
        result,
        url,
        sourceStructureDefinition['type'] as String?,
        sourceStructureDefinition,
      );
      // this is wrong if there's more than one reslice
      final baseId =
          id.substring(0, id.length - lid.length) +
          lid.substring(0, lid.indexOf('/'));
      template = pu.getById(result, baseId) ?? currentBase;
    } else {
      sliceTemplate = await findSliceTemplate(cursors.baseSource, currentBase);
      if (sliceTemplate != null) template = sliceTemplate.ed;
    }
    final outcome = pu.updateURLs(url, webUrl, deepCopy(template), true);
    if (sliceTemplate != null) {
      outcome
        ..path = currentBase.path
        ..id = currentBase.id
        ..sliceName = null;
    }
    outcome.path = pu.fixedPathDest(
      contextPathTarget,
      outcome.path,
      redirector,
      contextPathSource,
    );
    pu.updateFromBase(
      outcome,
      currentBase,
      sourceStructureDefinition['url'] as String?,
    );
    // we're in a slice, so it's only a mandatory if it's explicitly marked
    // so
    outcome
      ..slicing = null
      ..min = 0;
    if (!outcome.path.startsWith(cursors.resultPathBase ?? '')) {
      throw DefinitionException(formatMessage('ADDING_WRONG_PATH'));
    }
    pu.markExtensions(outcome, false, sourceStructureDefinition);
    addToResult(outcome);
    final typeProfileStatus = <String, String>{};
    final typeProfileForRoot = await getTypeProfileForRootMerge(
      diffItem,
      template,
    );
    if (typeProfileForRoot != null) {
      await mergeTypeProfileRoot(
        outcome,
        typeProfileForRoot,
        '$profileName.${outcome.path}:${diffItem.sliceName}',
        typeProfileStatus,
      );
    }
    await pu.updateFromDefinition(
      outcome,
      diffItem,
      profileName,
      trimDifferential,
      url,
      sourceStructureDefinition,
      derived,
      diffPath(diffItem),
      fromSlicer: false,
    );
    if (pu.isExtension(currentBase)) {
      await checkNewExtensionSlice(diffItem, outcome.types);
    }
    final profiles = [
      for (final tr in outcome.types) ...tr.profiles,
    ];
    if (profiles.length == 1) {
      final sdt = await pu.fetchStructureDefinition(profiles[0]);
      if (sdt != null && !isDataTypeProfile(sdt)) {
        if (sdt['kind'] == 'resource') {
          // only the cardinality
          typeProfileStatus[canonicalWithoutVersion(profiles[0])!] = 'partial';
        }
        final snap = snapshotOf(sdt);
        if (snap.isNotEmpty) {
          final edt = snap.first;
          if (edt.min > 0 && outcome.min == 0) outcome.min = edt.min;
          if (!pu.elementRepeats(edt) && pu.elementRepeats(outcome)) {
            outcome.max = edt.max;
          }
        }
      }
    }
    await markTypeProfileConstraints(outcome, template, typeProfileStatus);
    cursors.diffCursor = differential.indexOf(diffItem) + 1;
    // don't want to do this for the root, since that's base, and we're
    // already processing it
    if (outcome.types.isNotEmpty &&
        differential.length > cursors.diffCursor &&
        outcome.path.contains('.') &&
        !pu.baseWalksInto(cursors.base, cursors.baseCursor) &&
        differential.length > cursors.diffCursor &&
        pu.pathStartsWith(
          differential[cursors.diffCursor].path,
          '${diffItem.path}.',
        )) {
      if (outcome.types.length > 1) {
        for (final t in outcome.types) {
          if (t.code != 'Reference') {
            throw DefinitionException(
              formatMessage('_HAS_CHILDREN__AND_MULTIPLE_TYPES__IN_PROFILE_', [
                diffItem.path,
                differential[cursors.diffCursor].path,
                pu.typeCode(outcome.types),
                profileName,
              ]),
            );
          }
        }
      }
      final t = outcome.types[0];
      if (const {'Base', 'Element', 'BackboneElement'}.contains(t.code)) {
        var childSource = cursors.baseSource;
        var childBase = cursors.base;
        var childParent = currentBase;
        var contextSource = cursors.base[0].path;
        var contextTarget = contextSource;
        var viaContentReference = false;
        if (sliceTemplate != null &&
            sliceTemplate.ed.path == currentBase.path) {
          final tl = snapshotOf(sliceTemplate.sd);
          final ti = tl.indexOf(sliceTemplate.ed);
          final hasChildren =
              ti + 1 < tl.length &&
              tl[ti + 1].path.startsWith('${sliceTemplate.ed.path}.');
          if (!hasChildren && sliceTemplate.ed.hasContentReference) {
            final target = await pu.getElementById(
              sliceTemplate.sd,
              tl,
              sliceTemplate.ed.contentReference!,
            );
            if (target != null) {
              childSource = target.source;
              childBase = snapshotOf(target.source);
              childParent = target.element;
              contextSource = target.element.path;
              contextTarget = currentBase.path;
              viaContentReference = true;
            }
          } else {
            childSource = sliceTemplate.sd;
            childBase = snapshotOf(sliceTemplate.sd);
            childParent = sliceTemplate.ed;
          }
        }
        final baseStart = childBase.indexOf(childParent) + 1;
        var baseMax = baseStart + 1;
        while (baseMax < childBase.length &&
            childBase[baseMax].path.startsWith('${childParent.path}.')) {
          baseMax++;
        }
        final start = cursors.diffCursor;
        while (differential.length > cursors.diffCursor &&
            pu.pathStartsWith(
              differential[cursors.diffCursor].path,
              '${diffItem.path}.',
            )) {
          cursors.diffCursor++;
        }
        await copy(
          baseLimit: baseMax - 1,
          diffLimit: cursors.diffCursor - 1,
          profileName: profileName + pu.pathTail([diffItem], 0),
          contextPathSource: contextSource,
          contextPathTarget: contextTarget,
          slicing: PathSlicingParams(),
          redirector:
              viaContentReference
                  ? pu.redirectorStack(redirector, outcome, currentBasePath)
                  : null,
          sourceStructureDefinition:
              identical(childSource, sourceStructureDefinition)
                  ? null
                  : childSource,
        ).processPaths(
          ProcessorState(
            childSource,
            childBase,
            baseStart,
            start,
            cursors.contextName,
            cursors.resultPathBase,
          ),
          null,
        );
      } else {
        final dt = await pu.getProfileForDataType(
          outcome.types[0],
          webUrl,
          derived,
        );
        if (dt == null) {
          throw DefinitionException(
            formatMessage(
              '_HAS_CHILDREN__FOR_TYPE__IN_PROFILE__BUT_CANT_FIND_TYPE',
              [
                diffItem.path,
                differential[cursors.diffCursor].path,
                pu.typeCode(outcome.types),
                profileName,
              ],
            ),
          );
        }
        cursors.contextName = dt['url'] as String?;
        final start = cursors.diffCursor;
        while (differential.length > cursors.diffCursor &&
            pu.pathStartsWith(
              differential[cursors.diffCursor].path,
              '${diffItem.path}.',
            )) {
          cursors.diffCursor++;
        }
        final dtSnapshot = snapshotOf(dt);
        await copy(
          baseLimit: dtSnapshot.length - 1,
          diffLimit: cursors.diffCursor - 1,
          webUrl: pu.getWebUrl(dt, webUrl),
          profileName: profileName + pu.pathTail([diffItem], 0),
          contextPathSource: diffItem.path,
          contextPathTarget: outcome.path,
          redirector: [],
          slicing: PathSlicingParams(),
        ).processPaths(
          // starting again on the data type, but skip the root
          ProcessorState(
            dt,
            dtSnapshot,
            1,
            start,
            cursors.contextName,
            cursors.resultPathBase,
          ),
          null,
        );
      }
    }
    return outcome;
  }

  /// HL7's isLastOfSliceGroup.
  bool isLastOfSliceGroup(List<Json> baseMatches, int index) {
    if (index + 1 >= baseMatches.length) return true;
    final group = sliceGroup(baseMatches[index].sliceName);
    return group == null ||
        group != sliceGroup(baseMatches[index + 1].sliceName);
  }

  /// HL7's sliceGroup.
  String? sliceGroup(String? sliceName) =>
      sliceName == null
          ? null
          : sliceName.contains('/')
          ? sliceName.substring(0, sliceName.indexOf('/'))
          : sliceName;

  /// HL7's isNewResliceOf.
  bool isNewResliceOf(Json diffItem, String? group, List<Json> baseMatches) {
    if (group == null ||
        !diffItem.hasSliceName ||
        !diffItem.sliceName!.startsWith('$group/')) {
      return false;
    }
    for (final baseItem in baseMatches) {
      if (diffItem.sliceName == baseItem.sliceName) return false;
    }
    return true;
  }

  /// HL7's findSliceTemplate: the element a slicer's slices were built
  /// from, up its profile chain.
  Future<SliceTemplate?> findSliceTemplate(Json? sd, Json slicer) async {
    if (sd == null ||
        !hasSnapshot(sd) ||
        !snapshotOf(sd).contains(slicer) ||
        !slicer.hasId) {
      return null;
    }
    var csd = sd;
    var ced = slicer;
    var depth = 0;
    while (ced.hasSlicing) {
      if (csd['derivation'] != 'constraint') {
        // the slicing is part of the definition of the type itself
        return SliceTemplate(csd, ced);
      }
      if (csd['baseDefinition'] == null || depth++ > 50) return null;
      final psd = await pu.fetchStructureDefinition(
        csd['baseDefinition'] as String,
      );
      final st = await findElementById(psd, ced.id!, 0);
      if (st == null) return null;
      csd = st.sd;
      ced = st.ed;
    }
    return SliceTemplate(csd, ced);
  }

  /// HL7's findElementById.
  Future<SliceTemplate?> findElementById(Json? sd, String id, int depth) async {
    if (sd == null || !hasSnapshot(sd) || depth > 10) return null;
    final list = snapshotOf(sd);
    var ed = pu.getById(list, id);
    if (ed != null) return SliceTemplate(sd, ed);
    final uid = unslicedId(id);
    ed = pu.getById(list, uid);
    if (ed != null) return SliceTemplate(sd, ed);
    final parts = uid.split('.');
    for (var i = parts.length - 1; i > 0; i--) {
      final ped = pu.getById(list, parts.sublist(0, i).join('.'));
      if (ped != null) {
        if (ped.types.length != 1 ||
            ped.types[0].profiles.length > 1 ||
            ped.hasContentReference) {
          return null;
        }
        final tr = ped.types[0];
        final tsd =
            tr.hasProfile
                ? await pu.fetchStructureDefinition(tr.profiles[0])
                : await pu.fetchTypeDefinition(tr.workingCode);
        if (tsd == null) return null;
        return findElementById(
          tsd,
          '${tsd['type']}.${parts.sublist(i).join('.')}',
          depth + 1,
        );
      }
    }
    return null;
  }

  /// HL7's unslicedId.
  String unslicedId(String id) => [
    for (final p in id.split('.'))
      if (p.contains(':')) p.substring(0, p.indexOf(':')) else p,
  ].join('.');

  /// HL7's addImpliedTypeSlices: type slices for the types a closed type
  /// slicing would otherwise shut out.
  Future<void> addImpliedTypeSlices(
    Json slicer,
    Json base,
    String currentBasePath,
    Set<String> missingTypes,
  ) async {
    for (final tr in slicer.types) {
      if (missingTypes.contains(tr.code)) {
        final slice = pu.updateURLs(url, webUrl, deepCopy(base), true);
        pu.updateFromBase(
          slice,
          base,
          sourceStructureDefinition['url'] as String?,
        );
        slice
          ..path = slicer.path
          ..slicing = null
          ..sliceName = pu.rootName(currentBasePath) + capitalize(tr.code);
        if (slicer.hasId) slice.id = '${slicer.id}:${slice.sliceName}';
        slice
          ..min = 0
          ..types = [deepCopy(tr)];
        await pu.removeInapplicableTypeConstraints(slice, true);
        addExtension(slice, extImpliedTypeSlice, <String, dynamic>{
          'valueBoolean': true,
        });
        addToResult(slice);
      }
    }
  }

  /// HL7's isImpliedTypeSlice.
  static bool isImpliedTypeSlice(Json ed) =>
      hasExtension(ed, extImpliedTypeSlice);

  /// HL7's addToResult.
  void addToResult(Json outcome) => result.add(outcome);

  /// HL7's processPathWithSlicedBaseWhereDiffsConstrainTypes.
  Future<void> processPathWithSlicedBaseWhereDiffsConstrainTypes(
    String currentBasePath,
    List<Json> diffMatches,
    List<TypeSlice> typeList,
    ProcessorState cursors,
  ) async {
    // implied type slices are built from this, not from the slicer
    var impliedSliceBase = cursors.base[cursors.baseCursor];
    // the base element is the inherited slicer - use what its slices were
    // built from
    final impliedSliceTemplate = await findSliceTemplate(
      cursors.baseSource,
      impliedSliceBase,
    );
    if (impliedSliceTemplate != null) {
      impliedSliceBase = impliedSliceTemplate.ed;
    }
    var start = 0;
    final newBaseLimit = pu.findEndOfElement(cursors.base, cursors.baseCursor);
    var newDiffCursor = differential.indexOf(diffMatches[0]);
    Json? elementToRemove;
    final shortCut =
        (typeList.isNotEmpty && typeList[0].type != null) ||
        (diffMatches[0].hasSliceName && !diffMatches[0].hasSlicing);
    if (shortCut) {
      final ed = <String, dynamic>{
        'path': pu.determineTypeSlicePath(diffMatches[0].path, currentBasePath),
        if (!pu.isNewSlicingProcessing)
          'type': [
            for (final ts in typeList) <String, dynamic>{'code': ts.type},
          ],
        'slicing': typeSlicing(),
      };
      diffMatches.insert(0, ed);
      differential.insert(newDiffCursor, ed);
      elementToRemove = ed;
    }
    var newDiffLimit = pu.findEndOfElement(differential, newDiffCursor);
    final s0 = diffMatches[0].slicing;
    if (s0?['ordered'] == true) {
      throw DefinitionException(
        formatMessage(
          'ERROR_AT_PATH__IN__TYPE_SLICING_WITH_SLICINGORDERED__TRUE',
          [currentBasePath, url],
        ),
      );
    }
    final disc = s0?['discriminator'] as List<dynamic>?;
    if (disc != null && disc.isNotEmpty) {
      if (disc.length != 1) {
        throw DefinitionException(
          formatMessage(
            'ERROR_AT_PATH__IN__TYPE_SLICING_WITH_SLICINGDISCRIMINATORCOUNT__1',
            [currentBasePath, url],
          ),
        );
      }
      final d = disc.first as Json;
      if (d['type'] != 'type') {
        throw DefinitionException(
          formatMessage(
            'ERROR_AT_PATH__IN__TYPE_SLICING_WITH_SLICINGDISCRIMINATORTYPE__'
            'TYPE',
            [currentBasePath, url],
          ),
        );
      }
      if (d['path'] != r'$this') {
        throw DefinitionException(
          formatMessage(
            'ERROR_AT_PATH__IN__TYPE_SLICING_WITH_SLICINGDISCRIMINATORPATH__'
            'THIS',
            [currentBasePath, url],
          ),
        );
      }
    }
    final where =
        (contextPathSource?.isNotEmpty ?? false)
            ? contextPathSource
            : currentBasePath;
    for (final ts in typeList) {
      if (ts.type != null) {
        final tn = pu.rootName(currentBasePath) + capitalize(ts.type!);
        if (!ts.defn.hasSliceName) {
          ts.defn.sliceName = tn;
        } else if (ts.defn.sliceName != tn) {
          throw DefinitionException(
            formatMessage('ERROR_AT_PATH__SLICE_NAME_MUST_BE__BUT_IS_', [
              where,
              tn,
              ts.defn.sliceName,
            ]),
          );
        }
        if (!ts.defn.hasType) {
          ts.defn.typeList.add(<String, dynamic>{'code': ts.type});
        } else if (ts.defn.types.length > 1) {
          throw DefinitionException(
            formatMessage(
              'ERROR_AT_PATH__SLICE_FOR_TYPE__HAS_MORE_THAN_ONE_TYPE_',
              [where, tn, ts.defn.typeSummary],
            ),
          );
        } else if (ts.defn.types[0].code != ts.type) {
          throw DefinitionException(
            formatMessage('ERROR_AT_PATH__SLICE_FOR_TYPE__HAS_WRONG_TYPE_', [
              where,
              tn,
              ts.defn.typeSummary,
            ]),
          );
        }
      }
    }
    final e = await copy(
      baseLimit: newBaseLimit,
      diffLimit: newDiffLimit,
      profileName: profileName + pu.pathTail(diffMatches, 0),
      slicing: PathSlicingParams(true, null, currentBasePath),
    ).processPaths(
      ProcessorState(
        cursors.baseSource,
        cursors.base,
        cursors.baseCursor,
        newDiffCursor,
        cursors.contextName,
        cursors.resultPathBase,
      ),
      null,
    );
    if (e == null) {
      throw DefinitionException(
        formatMessage('DID_NOT_FIND_TYPE_ROOT_', [diffMatches[0].path]),
      );
    }
    // type slicing is always closed
    e.slicing = typeSlicing();
    start++;
    String? fixedType;
    final baseSlices = pu.findBaseSlices(cursors.base, cursors.baseCursor);
    final realSlices = <BaseTypeSlice>[];
    final coveredTypes = <String>{};
    for (final bs in baseSlices) {
      if (!isImpliedTypeSlice(bs.defn)) {
        realSlices.add(bs);
        if (bs.type != null) coveredTypes.add(bs.type!);
      }
    }
    for (var i = start; i < diffMatches.length; i++) {
      final type = await pu.determineFixedType(diffMatches, fixedType, i);
      if (diffMatches[i].min > 0) {
        if (diffMatches.length > i + 1) {
          throw DefinitionException(
            formatMessage(
              'INVALID_SLICING__THERE_IS_MORE_THAN_ONE_TYPE_SLICE_AT__BUT_ONE_'
              'OF_THEM__HAS_MIN__1_SO_THE_OTHER_SLICES_CANNOT_EXIST',
              [diffMatches[i].path, diffMatches[i].sliceName],
            ),
          );
        }
        fixedType = type;
      }
      newDiffCursor = differential.indexOf(diffMatches[i]);
      newDiffLimit = pu.findEndOfElement(differential, newDiffCursor);
      var sStart = cursors.baseCursor;
      var sEnd = newBaseLimit;
      if (type != null) coveredTypes.add(type);
      final bs = pu.chooseMatchingBaseSlice(realSlices, type);
      if (bs != null) {
        sStart = bs.start;
        sEnd = bs.end;
        bs.handled = true;
      }
      var nc2 = ProcessorState(
        cursors.baseSource,
        cursors.base,
        sStart,
        newDiffCursor,
        cursors.contextName,
        cursors.resultPathBase,
      );
      Json? sliceSource;
      if (bs == null &&
          impliedSliceTemplate != null &&
          impliedSliceTemplate.ed.path ==
              cursors.base[cursors.baseCursor].path) {
        final tsnap = snapshotOf(impliedSliceTemplate.sd);
        final ti = tsnap.indexOf(impliedSliceTemplate.ed);
        nc2 = ProcessorState(
          impliedSliceTemplate.sd,
          tsnap,
          ti,
          newDiffCursor,
          cursors.contextName,
          cursors.resultPathBase,
        );
        sEnd = pu.findEndOfElement(tsnap, ti);
        sliceSource = impliedSliceTemplate.sd;
      }
      await copy(
        baseLimit: sEnd,
        diffLimit: newDiffLimit,
        profileName: profileName + pu.pathTail(diffMatches, i),
        slicing: PathSlicingParams(true, e, currentBasePath),
        sourceStructureDefinition:
            sliceSource != null &&
                    !identical(sliceSource, sourceStructureDefinition)
                ? sliceSource
                : null,
      ).processPaths(nc2, null);
    }
    if (elementToRemove != null) {
      differential.remove(elementToRemove);
      newDiffLimit--;
    }
    if (fixedType != null) {
      e.types = [
        for (final tr in e.types)
          if (tr.code == fixedType) tr,
      ];
    }
    for (final bs in realSlices) {
      if (!bs.handled) {
        final fakeDiff = <Json>[
          <String, dynamic>{'path': bs.defn.path},
        ];
        await copy(
          differential: fakeDiff,
          baseLimit: bs.end,
          diffLimit: 0,
          profileName: profileName + tail(bs.defn.path),
          slicing: PathSlicingParams(true, e, currentBasePath),
        ).processPaths(
          ProcessorState(
            cursors.baseSource,
            cursors.base,
            bs.start,
            0,
            cursors.contextName,
            cursors.resultPathBase,
          ),
          null,
        );
      }
    }
    if (e.max != '0') {
      final missingTypes = pu.getListOfTypes(e)..removeAll(coveredTypes);
      await addImpliedTypeSlices(
        e,
        impliedSliceBase,
        currentBasePath,
        missingTypes,
      );
    }
    cursors
      ..baseCursor =
          baseSlices.isEmpty ? newBaseLimit + 1 : baseSlices.last.end + 1
      ..diffCursor = newDiffLimit + 1;
  }

  /// HL7's processPathWithSlicedBaseAndEmptyDiffMatches.
  Future<void> processPathWithSlicedBaseAndEmptyDiffMatches(
    Json currentBase,
    String currentBasePath,
    List<Json> diffMatches,
    ProcessorState cursors,
    String path,
  ) async {
    if (pu.hasInnerDiffMatches(
      differential,
      path,
      cursors.diffCursor,
      diffLimit,
      cursors.base,
      allowSlices: true,
    )) {
      final outcome = pu.updateURLs(url, webUrl, deepCopy(currentBase), true);
      outcome.path = pu.fixedPathDest(
        contextPathTarget,
        outcome.path,
        redirector,
        contextPathSource,
      );
      pu
        ..updateFromBase(
          outcome,
          currentBase,
          sourceStructureDefinition['url'] as String?,
        )
        ..markDerived(outcome);
      if (cursors.resultPathBase == null) {
        cursors.resultPathBase = outcome.path;
      } else if (!outcome.path.startsWith(cursors.resultPathBase!)) {
        throw DefinitionException(formatMessage('ADDING_WRONG_PATH'));
      }
      addToResult(outcome);
      if (baseHasChildren(cursors.base, currentBase)) {
        // not a new type here
        final nc = ProcessorState(
          cursors.baseSource,
          cursors.base,
          cursors.baseCursor + 1,
          cursors.diffCursor,
          cursors.contextName,
          cursors.resultPathBase,
        );
        await copy(slicing: PathSlicingParams()).processPaths(nc, null);
        cursors.baseCursor = indexOfFirstNonChild(
          cursors.base,
          currentBase,
          cursors.baseCursor,
          baseLimit,
        );
      } else {
        final dt = await pu.getTypeForElement(
          differential,
          cursors.diffCursor,
          profileName,
          diffMatches,
          outcome,
          webUrl,
          derived,
        );
        cursors.contextName = dt['url'] as String?;
        final start = cursors.diffCursor;
        if (differential[cursors.diffCursor].path == currentBasePath) {
          cursors.diffCursor++;
        }
        while (differential.length > cursors.diffCursor &&
            pu.pathStartsWith(
              differential[cursors.diffCursor].path,
              '$currentBasePath.',
            )) {
          cursors.diffCursor++;
        }
        if (cursors.diffCursor > start) {
          final dtSnapshot = snapshotOf(dt);
          await copy(
            baseLimit: dtSnapshot.length - 1,
            diffLimit: cursors.diffCursor - 1,
            webUrl: pu.getWebUrl(dt, webUrl),
            contextPathSource: currentBasePath,
            contextPathTarget: outcome.path,
            slicing: PathSlicingParams(),
          ).processPaths(
            // starting again on the data type, but skip the root
            ProcessorState(
              dt,
              dtSnapshot,
              1,
              start,
              cursors.contextName,
              cursors.resultPathBase,
            ),
            null,
          );
        }
      }
      cursors.baseCursor++;
    } else {
      while (cursors.baseCursor < cursors.base.length &&
          cursors.base[cursors.baseCursor].path.startsWith(path)) {
        final outcome = pu.updateURLs(
          url,
          webUrl,
          deepCopy(cursors.base[cursors.baseCursor]),
          true,
        );
        outcome.path = pu.fixedPathDest(
          contextPathTarget,
          outcome.path,
          redirector,
          contextPathSource,
        );
        if (!outcome.path.startsWith(cursors.resultPathBase ?? '')) {
          throw DefinitionException(
            formatMessage('ADDING_WRONG_PATH_IN_PROFILE___VS_', [
              profileName,
              outcome.path,
              cursors.resultPathBase,
            ]),
          );
        }
        pu.markExtensions(outcome, false, sourceStructureDefinition);
        addToResult(outcome); // so we just copy it in
        cursors.baseCursor++;
      }
    }
  }
}

/// HL7's SliceTemplate: an element and the StructureDefinition holding it.
class SliceTemplate {
  /// A template.
  SliceTemplate(this.sd, this.ed);

  /// The StructureDefinition.
  final Json sd;

  /// The element.
  final Json ed;
}
