import 'package:collection/collection.dart';
import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_path/fhir_path.dart';
import 'package:fhir_validation/fhir_validation.dart';
import 'package:fhir_validation/src/snapshot/profile_utilities.dart'
    show extProfileElement;
import 'package:fhir_validation/src/validation/expression_fixer.dart';

// Slicing, as HL7's InstanceValidator decides which slice a value is in
// (hapifhir/org.hl7.fhir.core 89a4df6d, read 2026-12-07: sliceMatches,
// buildFixedExpression, buildPattternExpression and the build*Expression
// helpers, getCriteriaForDiscriminator, makeTypeForFHIRPath). Each slice
// becomes one FHIRPath expression, built from its discriminators, and a
// value is in the slice when the expression is true on it. Messages are
// HL7's, from Messages.properties at the same commit.

/// ElementDefinition.slicing.discriminator: how a slice is told apart.
class Discriminator {
  /// A discriminator of [type] (value, exists, pattern, type, profile,
  /// position) at FHIRPath [path].
  const Discriminator(this.type, this.path);

  /// value | exists | pattern | type | profile | position.
  final String type;

  /// The FHIRPath of the element the discriminator reads.
  final String path;
}

/// ElementDefinition.slicing of an element.
class Slicing {
  /// The slicing of an element.
  const Slicing(this.discriminators, this.rules, {required this.ordered});

  /// The discriminators, in order.
  final List<Discriminator> discriminators;

  /// closed | open | openAtEnd.
  final String rules;

  /// Whether the slices must be in the order they are defined.
  final bool ordered;

  /// The slicing of [element], or null when it is not sliced.
  static Slicing? of(ElementNode element) {
    final slicing = element.node.getChildByName('slicing');
    if (slicing == null) return null;
    return Slicing(
      [
        for (final d in slicing.getChildrenByName('discriminator'))
          Discriminator(
            d.getChildByName('type')?.primitiveValue ?? '',
            d.getChildByName('path')?.primitiveValue ?? '',
          ),
      ],
      slicing.getChildByName('rules')?.primitiveValue ?? 'open',
      ordered: slicing.getChildByName('ordered')?.primitiveValue == 'true',
    );
  }
}

/// Whether [element] is a slice: the last part of its id names one
/// (`Observation.category:VSCat`).
bool isSlice(ElementNode element) {
  final id = idOf(element);
  return id.substring(id.lastIndexOf('.') + 1).contains(':');
}

/// ElementDefinition.sliceName of [element].
String? sliceNameOf(ElementNode element) =>
    element.node.getChildByName('sliceName')?.primitiveValue;

/// Why a slice cannot be tested. HL7 reports it with
/// SLICING_CANNOT_BE_EVALUATED (Messages.properties, 89a4df6d): "Slicing
/// cannot be evaluated: {0}".
class SlicingException implements Exception {
  /// Slicing that cannot be evaluated, for [message].
  const SlicingException(this.message);

  /// The reason, in HL7's words.
  final String message;

  @override
  String toString() => message;
}

/// An element definition and the definitions it is one of.
typedef DefinitionAt = ({Definitions definitions, ElementNode element});

/// What decides whether a value is in one slice.
sealed class SliceTest {
  const SliceTest();
}

/// A FHIRPath [expression] that is true on a value in the slice; [profiles]
/// are the profile discriminators, each a path in the value and the
/// profiles one of which what it reaches must conform to.
class ExpressionSliceTest extends SliceTest {
  /// A test by [expression] and [profiles].
  const ExpressionSliceTest(this.expression, this.profiles);

  /// Built as HL7 builds it, starting `true`.
  final String expression;

  /// Profile discriminators: (path, the profiles allowed).
  final List<(String, List<String>)> profiles;

  /// The expression as HL7 prints it in Does_not_match_slice_ (without its
  /// leading `true and `).
  String get shown =>
      expression.startsWith('true and ') ? expression.substring(9) : expression;
}

/// A position discriminator: the value's index in the list is in
/// [[from], [to]).
class PositionSliceTest extends SliceTest {
  /// The positions from [from] up to, not including, [to].
  const PositionSliceTest(this.from, this.to);

  /// The first position in the slice.
  final int from;

  /// The first position after the slice.
  final int to;
}

/// Builds the test for each slice, once, as HL7's sliceMatches does.
class SliceTests {
  /// Tests that look definitions up with [definitionsAt] (a
  /// StructureDefinition's definitions by canonical URL).
  SliceTests(this.definitionsAt, this.engine, this.fhirVersion);

  /// The definitions of the StructureDefinition at a canonical URL.
  final Future<Definitions?> Function(String url) definitionsAt;

  /// The run's FHIRPath engine, which parses each discriminator.
  final Future<FHIRPathEngine> Function() engine;

  /// The FHIR version of the model, for fixedExpression.
  final String Function() fhirVersion;

  final Expando<Future<SliceTest>> _built = Expando('slice test');

  // ProfileUtilities.getChildMap keeps what it finds for an element under
  // the element's id (its path when it has none), one entry with types
  // chased and one without, for the run (org.hl7.fhir.core 7.0.2,
  // ProfileUtilities lines 516-518 and 600). Where a snapshot repeats an
  // id, the first element looked up gives every other its children.
  // Measured with validator_cli 7.0.2 on colonoscopyreport.no#0.7.4
  // KRGLesion, where four component slices' code elements share the id
  // Observation.component.code: discriminator code.coding then reads the
  // first slice's (Morphology's) code.coding pattern for all four. A
  // component coded as Morphology matched Morphology,
  // TissueRemovingMethod, EndoscopicalRemoved and SentToPathologist (three
  // "matches more than one slice" errors); one coded as
  // TissueRemovingMethod or EndoscopicalRemoved matched no slice; one
  // coded as Size (whose code has its own id) matched Size.
  final Expando<Map<String, (Definitions, List<ElementNode>)>> _kept = Expando(
    'child map',
  );
  final Expando<Map<String, (Definitions, List<ElementNode>)>> _keptChased =
      Expando('child map, types chased');

  /// The elements whose contentReference is being followed. HL7 follows a
  /// cycle of references until its stack overflows (validator_cli 7.0.2
  /// dies with StackOverflowError and writes no output); this validator
  /// stops and says so.
  final Set<ElementNode> _following = Set.identity();

  /// ProfileUtilities.getChildMap (org.hl7.fhir.core 7.0.2, lines
  /// 515-602): the children of [element] in [profile], with the
  /// definitions they come from, kept by id for the run.
  ///
  /// [element] is found in [profile] by identity, as Java's indexOf finds
  /// it; one that is not there is looked for from the first element on.
  /// Its contentReference is followed when the next element does not walk
  /// into it (its path does not start with [element]'s): the target, by
  /// id, in this profile (`#id`) or the one the reference names
  /// (`url#id`), gives its children with types chased, and nothing is
  /// kept under [element]'s id. Otherwise its children are the elements
  /// after it one step inside its path, up to the first not inside it;
  /// with [chaseTypes] and none, those of its type's root: Element when it
  /// has several types, else its one type profile, else its type. Where
  /// HL7 throws, a [SlicingException] in its words.
  Future<(Definitions, List<ElementNode>)> _childMap(
    Definitions profile,
    ElementNode element, {
    required bool chaseTypes,
  }) async {
    final kept = (chaseTypes ? _keptChased : _kept)[profile.ordered] ??= {};
    final key = idOf(element);
    if (kept[key] case final found?) return found;
    final elements = profile.ordered;
    final index = elements.indexWhere((e) => identical(e, element));
    final walksIntoElement =
        elements.length > index + 1 &&
        elements[index + 1].path.startsWith(element.path);
    final reference = element.contentReference;
    if (reference != null && !walksIntoElement) {
      final Definitions src;
      final String id;
      if (reference.startsWith('#')) {
        src = profile;
        id = reference.substring(1);
      } else if (reference.contains('#')) {
        final found = await definitionsAt(
          reference.substring(0, reference.indexOf('#')),
        );
        if (found == null) {
          throw SlicingException(
            "unable to process contentReference '$reference' on element "
            "'${_javaId(element)}'",
          );
        }
        src = found;
        id = reference.substring(reference.indexOf('#') + 1);
      } else {
        throw SlicingException(
          "unable to process contentReference '$reference' on element "
          "'${_javaId(element)}'",
        );
      }
      for (final e in src.ordered) {
        if (e.node.getChildByName('id')?.primitiveValue == id) {
          if (!_following.add(e)) {
            throw SlicingException(
              'contentReference $reference on element ${_javaId(element)} '
              'leads back to itself',
            );
          }
          try {
            return await _childMap(src, e, chaseTypes: true);
          } finally {
            _following.remove(e);
          }
        }
      }
      throw SlicingException(
        'Unable to resolve name reference $reference at path ${element.path}',
      );
    }
    var src = profile;
    var children = <ElementNode>[];
    final inside = '${element.path}.';
    for (final e in elements.skip(index + 1)) {
      if (!e.path.startsWith(inside)) break;
      if (!e.path.substring(inside.length).contains('.')) children.add(e);
    }
    if (children.isEmpty && chaseTypes) {
      final types = element.types;
      final summary = types.map((t) => t.code).join(', ');
      final id = _javaId(element);
      final String url;
      if (types.isEmpty) {
        throw SlicingException(
          "No defined children and no type information on element '$id'",
        );
      } else if (types.length > 1) {
        url = typeCodeCanonical('Element');
      } else if (types.single.profiles.length > 1) {
        throw SlicingException(
          'No defined children and multiple possible type profiles '
          "'$summary' on element '$id'",
        );
      } else if (types.single.profiles.isNotEmpty) {
        url = types.single.profiles.single;
      } else {
        url = typeCodeCanonical(types.single.code);
      }
      final type = await definitionsAt(url);
      if (type == null) {
        throw SlicingException(
          types.length == 1 && types.single.profiles.isNotEmpty
              ? "No defined children and unknown type profile '$summary' on "
                  "element '$id'"
              : "No defined children and unknown type '$summary' on element "
                  "'$id'",
        );
      }
      src = type;
      final root = rootOf(type);
      children =
          root == null
              ? <ElementNode>[]
              : (await _childMap(type, root, chaseTypes: false)).$2;
    }
    return kept[key] = (src, children);
  }

  /// The test for [slice], one of [slices] of [slicer] in [definitions].
  Future<SliceTest> testFor(
    Definitions definitions,
    ElementNode slicer,
    List<ElementNode> slices,
    ElementNode slice,
  ) => _built[slice] ??= _build(definitions, slicer, slices, slice);

  Future<SliceTest> _build(
    Definitions definitions,
    ElementNode slicer,
    List<ElementNode> slices,
    ElementNode slice,
  ) async {
    final slicing = Slicing.of(slicer)!;
    final expression = StringBuffer('true');
    final profiles = <(String, List<String>)>[];
    var anyFound = false;
    final names = [for (final d in slicing.discriminators) d.path];
    for (final d in slicing.discriminators) {
      var discriminator = d.path;
      final criteria = await _criteriaFor(
        (definitions: definitions, element: slice),
        discriminator,
        removeResolve: d.type == 'profile',
      );
      var found = false;
      for (final criterion in criteria) {
        found = true;
        final c = criterion.element;
        if (c.max == '0') {
          expression.write(' and $discriminator.empty()');
        } else if (d.type == 'type') {
          final types = c.types;
          if (!c.path.contains('[') && discriminator.contains('[')) {
            discriminator = discriminator.substring(
              0,
              discriminator.indexOf('['),
            );
            final lastNode = discriminator.substring(
              discriminator.lastIndexOf('.') + 1,
            );
            final type = _typeForFhirPath(c.path).substring(lastNode.length);
            expression.write(' and $discriminator is $type');
          } else if (types.length <= 1) {
            if (discriminator.contains('[')) {
              discriminator = discriminator.substring(
                0,
                discriminator.indexOf('['),
              );
            }
            final String type;
            if (types.isNotEmpty) {
              type = _typeForFhirPath(types.first.code);
            } else if (!c.path.contains('.')) {
              type = _typeForFhirPath(c.path);
            } else {
              throw SlicingException(
                'Discriminator ($discriminator) is based on type, but slice '
                '${idOf(slice)} in ${definitions.url} has no types',
              );
            }
            expression.write(' and $discriminator is $type');
          } else {
            final alternatives = [
              for (final t in types)
                '$discriminator is ${_typeForFhirPath(t.code)}',
            ];
            expression.write(' and (${alternatives.join(' or ')})');
          }
        } else if (d.type == 'profile') {
          if (c.types.isEmpty) {
            throw SlicingException(
              'Profile based discriminators must have a type (${idOf(c)} in '
              'profile ${definitions.url})',
            );
          }
          final ref =
              discriminator.endsWith('.resolve()') ||
              discriminator == 'resolve()';
          final list = <String>[
            for (final t in c.types) ...ref ? _targetProfiles(t) : t.profiles,
          ];
          if (list.isNotEmpty) profiles.add((discriminator, list));
        } else if (d.type == 'exists') {
          final min = c.min;
          if (min != null && min >= 1) {
            expression.write(' and ($discriminator.exists())');
          } else if (c.max == '0') {
            expression.write(' and ($discriminator.exists().not())');
          } else {
            throw SlicingException(
              'Discriminator ($discriminator) is based on element existence, '
              'but slice ${idOf(slice)} neither sets min>=1 or max=0',
            );
          }
        } else if (d.type == 'position') {
          if (slicing.discriminators.length != 1) {
            throw SlicingException(_couldNotMatch(names, slice, definitions));
          }
          var offset = 0;
          for (final s in slices) {
            if (identical(s, slice)) break;
            if (s.max != '${s.min ?? 0}') {
              throw SlicingException(_couldNotMatch(names, slice, definitions));
            }
            offset += s.min ?? 0;
          }
          final max = slice.max;
          return PositionSliceTest(
            offset,
            max == '*' || max == null ? 1 << 31 : offset + int.parse(max),
          );
        } else if (c.node.getChildByName('fixed') case final FhirNode fixed) {
          _fixed(slice, expression, discriminator, fixed);
        } else if (c.node.getChildByName('pattern')
            case final FhirNode pattern) {
          _pattern(slice, expression, discriminator, pattern);
        } else if (c.binding case final binding?
            when binding.strength == 'required' && binding.valueSet != null) {
          expression.write(
            " and ($discriminator memberOf '${binding.valueSet}')",
          );
        } else {
          found = false;
        }
        if (found) break;
      }
      if (found) anyFound = true;
    }
    if (!anyFound) {
      throw SlicingException(_couldNotMatch(names, slice, definitions));
    }
    return ExpressionSliceTest(expression.toString(), profiles);
  }

  /// Could_not_match_discriminator_for_slice_in_profile (Messages.properties,
  /// org.hl7.fhir.core 7.0.2, line 216), its one and other forms. Its last
  /// argument is HL7's set of discriminators (InstanceValidator lines
  /// 6500-6501), which Java prints in brackets also when it holds one, as
  /// validator_cli 7.0.2 output shows.
  String _couldNotMatch(
    List<String> names,
    ElementNode slice,
    Definitions definitions,
  ) =>
      names.length == 1
          ? 'Could not match discriminator (${names.first}) for slice '
              '${idOf(slice)} in profile ${definitions.url} - the '
              'discriminator [${names.first}] does not have fixed value, '
              'binding or existence assertions'
          : 'Could not match any of the ${names.length} discriminators for '
              'slice ${idOf(slice)} in profile ${definitions.url} - None of '
              'the ${names.join('|')} discriminators $names have fixed '
              'value, binding or existence assertions';

  // -----------------------------------------------------------------------
  // The element a discriminator reads (getCriteriaForDiscriminator)
  // -----------------------------------------------------------------------

  Future<List<DefinitionAt>> _criteriaFor(
    DefinitionAt slice,
    String discriminator, {
    required bool removeResolve,
  }) async {
    final element = slice.element;
    if (discriminator == 'value' &&
        element.node.getChildByName('fixed') != null) {
      return [slice];
    }
    var path = discriminator;
    // Profile slicing reads the profile on the reference, not on its
    // target: a trailing resolve() is dropped, and the walk does not go
    // into Reference.reference (dontFollowReference).
    var dontWalkIntoReferences = false;
    if (removeResolve) {
      if (path == 'resolve()') return [slice];
      if (path.endsWith('.resolve()')) {
        path = path.substring(0, path.length - 10);
        dontWalkIntoReferences = true;
      }
    }
    // The discriminator as HL7 parses it, after FHIRPathExpressionFixer;
    // one that does not parse is DISCRIMINATOR_BAD_PATH, with the
    // parser's message.
    final fp = fixedExpression(path, null, fhirVersion());
    final ExpressionNode expression;
    try {
      expression = (await engine()).parse(fp);
    } on PathEngineException catch (e) {
      throw SlicingException(
        'Error processing path expression for discriminator: ${e.message} '
        "(src = '$fp')",
      );
    }
    final found = <DefinitionAt>[];
    final first = await _evaluate(
      expression,
      slice.definitions,
      element,
      null,
      slice.definitions,
      dontWalkIntoReferences: dontWalkIntoReferences,
    );
    if (first != null) found.add(first);
    // A slice typed by a profile (an extension slice, typed by the
    // extension's definition): the discriminator is read there too, from
    // the profile's root or from the element its profile-element
    // extension names.
    for (final type in element.types) {
      final profiles = type.node.getChildrenByName('profile');
      // A JSON primitive's extensions are in its `_profile` partner, at the
      // same index (R4B json.html 2.6.2.3), which JsonNode does not merge
      // into the primitive.
      final partners = type.node.getChildrenByName('_profile');
      for (final (i, p) in profiles.indexed) {
        final profile = p.primitiveValue;
        final definitions =
            profile == null ? null : await definitionsAt(profile);
        if (definitions == null) {
          // SD_ED_TYPE_PROFILE_UNKNOWN, given the CanonicalType itself.
          throw SlicingException(
            'Unable to resolve profile CanonicalType[$profile]',
          );
        }
        final id =
            _extensionString(p, extProfileElement) ??
            (i < partners.length
                ? _extensionString(partners[i], extProfileElement)
                : null);
        final ElementNode? start;
        if (id == null) {
          start = rootOf(definitions);
        } else {
          start = definitions.ordered.lastWhereOrNull((t) => _rawId(t) == id);
          if (start == null) {
            // UNABLE_TO_RESOLVE_ELEMENT__IN_PROFILE_, given the
            // CanonicalType.
            throw SlicingException(
              'Unable to resolve element $id in profile '
              'CanonicalType[$profile]',
            );
          }
        }
        if (start == null) continue;
        final at = await _evaluate(
          expression,
          definitions,
          start,
          null,
          slice.definitions,
          dontWalkIntoReferences: dontWalkIntoReferences,
        );
        if (at != null) found.add(at);
      }
    }
    return found;
  }

  /// HL7's FHIRPathEngine.evaluateDefinition (org.hl7.fhir.core 7.0.2,
  /// lines 7532-7660): the element [expression] reaches, [profile] the
  /// structure the step is in, [element] with [type] the
  /// TypedElementDefinition (a type an ofType() step chose), [source] the
  /// profile the step before was in. Null where an ofType() step names a
  /// type the element does not have (okToNotResolve).
  Future<DefinitionAt?> _evaluate(
    ExpressionNode expression,
    Definitions profile,
    ElementNode element,
    String? type,
    Definitions source, {
    required bool dontWalkIntoReferences,
  }) async {
    // makeException: PathEngineException adds where the node starts.
    SlicingException fail(String message) => SlicingException(
      '$message'
      '${PathEngineException.rep(expression.start, expression.toString())}',
    );
    // TypedElementDefinition.getTypes: the type chosen, else all.
    List<ElementType> typesOf(ElementNode e, String? chosen) => [
      for (final t in e.types)
        if (chosen == null || t.code == chosen) t,
    ];
    var sd = profile;
    var at = element;
    var atType = type;
    ElementNode? focus;
    String? focusType;
    var okToNotResolve = false;
    switch (expression.kind) {
      case ExpressionNodeKind.name:
        // From a sliced element, its first slice with min > 0
        // (pickMandatorySlice).
        if (Slicing.of(at) != null) {
          final slice =
              _sliceList(sd, at).where((e) => (e.min ?? 0) > 0).firstOrNull;
          if (slice == null) {
            throw fail(
              'Error in discriminator at ${_javaId(at)}: found a sliced '
              'element while resolving the fixed value for one of the slices',
            );
          }
          at = slice;
          atType = null;
        }
        final name = expression.name ?? '';
        if (name == r'$this') {
          focus = at;
          focusType = atType;
        } else {
          var children = (await _childMap(sd, at, chaseTypes: false)).$2;
          if (children.isEmpty) {
            sd = await _structureByType(at, typesOf(at, atType), fail);
            final root = rootOf(sd);
            children =
                root == null
                    ? const <ElementNode>[]
                    : (await _childMap(sd, root, chaseTypes: false)).$2;
          }
          for (final c in children) {
            // A sliced child is passed over, so its first slice is taken.
            if (_tailMatches(c, name) && Slicing.of(c) == null) {
              focus = c;
              break;
            }
          }
        }
      case ExpressionNodeKind.function:
        final types = typesOf(at, atType);
        final id = _javaId(at);
        switch (expression.name) {
          case 'resolve':
            if (types.isEmpty) {
              throw fail(
                'Invalid use of resolve() in discriminator - no type on '
                'element $id',
              );
            }
            if (types.length > 1) {
              throw fail(
                'Invalid use of resolve() in discriminator - '
                '${types.length} possible types on $id (can only be one)',
              );
            }
            // TypeRefComponent.hasTarget: the type's code alone.
            if (!const [
              'Reference',
              'canonical',
              'CodeableReference',
            ].contains(types.single.code)) {
              throw fail(
                'Invalid use of resolve() in discriminator - type on $id is '
                'not Reference ${at.types.first.code})',
              );
            }
            final targets = [
              for (final p in types.single.node.getChildrenByName(
                'targetProfile',
              ))
                p.primitiveValue,
            ];
            // More than one is HL7's error. With none, 7.0.2 reads the
            // first of an empty list and the run stops with
            // IndexOutOfBoundsException; this reports the count in the
            // same words instead.
            if (targets.length != 1) {
              throw fail(
                'Invalid use of resolve() in discriminator - '
                '${targets.length} possible target type profiles on $id '
                '(can only be one)',
              );
            }
            final url = targets.single;
            final target = url == null ? null : await definitionsAt(url);
            final root = target == null ? null : rootOf(target);
            if (target == null || root == null) {
              throw fail(
                'Problem with use of resolve() - profile '
                '${_canonicals(targets)} on $id could not be resolved',
              );
            }
            sd = target;
            focus = root;
          case 'extension':
            final url =
                expression.parameters.firstOrNull?.constant?.primitiveValue;
            final children = (await _childMap(sd, at, chaseTypes: true)).$2;
            for (final t in children) {
              if (!t.path.endsWith('.extension') || !isSlice(t)) continue;
              final profiles = t.types.isEmpty ? null : t.types.first.profiles;
              var extension =
                  profiles == null || profiles.isEmpty
                      ? null
                      : await definitionsAt(profiles.first);
              // Up to the profile whose base is Extension itself.
              while (extension != null &&
                  _noVersion(extension.baseDefinition) !=
                      typeCodeCanonical('Extension')) {
                final base = extension.baseDefinition;
                extension = base == null ? null : await definitionsAt(base);
              }
              if (extension != null && _noVersion(extension.url) == url) {
                if ((await _childMap(sd, t, chaseTypes: false)).$2.isEmpty) {
                  sd = extension;
                }
                focus = t;
                break;
              }
            }
            if (focus == null) {
              throw fail(
                "Unable to resolve discriminator '$expression' on '$id' "
                "found in the definitions because the extension '$url' "
                "wasn't found in the profile '${_noVersion(sd.url)}'",
              );
            }
          case 'ofType':
            if (at.types.isEmpty) {
              throw fail(
                'Invalid use of ofType() in discriminator - no type on '
                'element $id',
              );
            }
            if (types.any((t) => t.node.getChildByName('code') == null)) {
              throw fail(
                'Invalid use of ofType() in discriminator - Type has no '
                'code on $id',
              );
            }
            // The parameter's name: ofType(FHIR.string) gives FHIR.
            final named = expression.parameters.firstOrNull?.name;
            okToNotResolve = true;
            if (types.any((t) => t.code == named)) {
              focus = at;
              focusType = types.length > 1 ? named : atType;
            }
          default:
            throw fail(
              'Invalid function name ${expression.name}() in discriminator',
            );
        }
      case ExpressionNodeKind.group:
        throw fail(
          "Invalid expression syntax in discriminator (group '$expression')",
        );
      case ExpressionNodeKind.constant:
        throw fail('Invalid expression syntax in discriminator (const)');
      case ExpressionNodeKind.unary:
      case null:
        break;
    }
    if (focus == null) {
      if (okToNotResolve) return null;
      throw fail(
        "Unable to resolve discriminator in definitions: '$expression' in "
        "profile '${_noVersion(source.url)}' on element '${_javaId(at)}', "
        "looking in profile '${_noVersion(profile.url)}'",
      );
    }
    var next = expression.inner;
    // On a reference, a profile discriminator stays on the Reference.
    if (dontWalkIntoReferences &&
        typesOf(focus, focusType).any((t) => t.code == 'Reference') &&
        next != null &&
        next.kind == ExpressionNodeKind.name &&
        next.name == 'reference') {
      next = next.inner;
    }
    if (next == null) return (definitions: sd, element: focus);
    return _evaluate(
      next,
      sd,
      focus,
      focusType,
      profile,
      dontWalkIntoReferences: dontWalkIntoReferences,
    );
  }

  /// FHIRPathEngine.fetchStructureByType: the profile [element]'s one type
  /// names, else that type; null where none is found. The errors are
  /// [fail]'s, with HL7's place in the discriminator.
  Future<Definitions> _structureByType(
    ElementNode element,
    List<ElementType> types,
    SlicingException Function(String message) fail,
  ) async {
    final id = _javaId(element);
    if (types.isEmpty) {
      throw fail('Error in discriminator at $id: no children, no type');
    }
    if (types.length > 1) {
      throw fail(
        'Error in discriminator at $id: no children, ${types.length} types',
      );
    }
    final profiles = types.single.profiles;
    if (profiles.length > 1) {
      throw fail(
        'Error in discriminator at $id: no children, ${profiles.length} '
        'type profiles',
      );
    }
    final found = await definitionsAt(
      profiles.isEmpty ? typeCodeCanonical(types.single.code) : profiles.single,
    );
    if (found == null) {
      // FHIRPATH_RESOLVE_DISCRIMINATOR_CANT_FIND, given the element's first
      // type's profiles.
      throw fail(
        'Problem with use of resolve() - profile '
        '${_canonicals(element.types.first.profiles)} on $id could not be '
        'resolved',
      );
    }
    return found;
  }

  // -----------------------------------------------------------------------
  // Fixed values and patterns (buildFixedExpression,
  // buildPattternExpression)
  // -----------------------------------------------------------------------

  void _fixed(
    ElementNode slice,
    StringBuffer expression,
    String discriminator,
    FhirNode fixed,
  ) {
    switch (fixed.fhirType) {
      case 'CodeableConcept':
        expression.write(' and ');
        _codeableConcept(slice, expression, discriminator, fixed);
      case 'Identifier':
        expression.write(' and ');
        _identifier(slice, expression, discriminator, fixed);
      case 'Coding':
        expression.write(' and ');
        _coding(slice, expression, discriminator, fixed);
      default:
        final type = fixed.fhirType;
        final value = fixed.primitiveValue;
        final String literal;
        if (_stringTypes.contains(type) || _uriTypes.contains(type)) {
          literal = fhirPathString(value);
        } else if (_integerTypes.contains(type) ||
            type == 'decimal' ||
            type == 'boolean') {
          literal = '$value';
        } else {
          throw SlicingException(
            'Unsupported fixed value type for discriminator ($discriminator) '
            'for slice ${idOf(slice)}: $type',
          );
        }
        expression.write(' and ($literal in $discriminator)');
    }
  }

  void _pattern(
    ElementNode slice,
    StringBuffer expression,
    String discriminator,
    FhirNode pattern,
  ) {
    final type = pattern.fhirType;
    expression.write(' and ');
    switch (type) {
      case 'CodeableConcept':
        _codeableConcept(slice, expression, discriminator, pattern);
      case 'Coding':
        _coding(slice, expression, discriminator, pattern);
      case 'Identifier':
        _identifier(slice, expression, discriminator, pattern);
      case 'HumanName':
        _humanName(slice, expression, discriminator, pattern);
      case 'Address':
        _address(slice, expression, discriminator, pattern);
      default:
        if (!pattern.isPrimitive) {
          throw SlicingException(
            'Unsupported fixed pattern type for discriminator '
            '($discriminator) for slice ${idOf(slice)}: $type',
          );
        }
        if (_hasExtension(pattern)) {
          throw _extensionsNotAllowed(discriminator, slice);
        }
        final quotes =
            !(_integerTypes.contains(type) ||
                type == 'boolean' ||
                type == 'decimal');
        final value = pattern.primitiveValue;
        expression.write(
          '$discriminator.where(value = '
          '${quotes ? fhirPathString(value) : value}).exists()',
        );
    }
  }

  void _identifier(
    ElementNode slice,
    StringBuffer expression,
    String discriminator,
    FhirNode ii,
  ) {
    if (_hasExtension(ii)) throw _identifierExtensions(discriminator, slice);
    final parts = <String>[];
    for (final name in ['system', 'value', 'use']) {
      final v = ii.getChildByName(name)?.primitiveValue;
      if (v != null) parts.add('$name = ${fhirPathString(v)}');
    }
    final type = ii.getChildByName('type');
    if (type != null) {
      final b = StringBuffer();
      _codeableConcept(slice, b, 'type', type);
      parts.add(b.toString());
    }
    if (parts.isEmpty) throw _noProperties(discriminator, slice, ii);
    expression.write('$discriminator.where(${parts.join(' and ')}).exists()');
  }

  void _humanName(
    ElementNode slice,
    StringBuffer expression,
    String discriminator,
    FhirNode name,
  ) {
    if (_hasExtension(name)) throw _identifierExtensions(discriminator, slice);
    final parts = <String>[];
    for (final p in ['use', 'text', 'family']) {
      final v = name.getChildByName(p)?.primitiveValue;
      if (v != null) parts.add('$p = ${fhirPathString(v)}');
    }
    for (final p in ['given', 'prefix', 'suffix', 'period']) {
      if (name.getChildrenByName(p).isNotEmpty) {
        throw _unsupportedProperty(discriminator, slice, name, p);
      }
    }
    if (parts.isEmpty) throw _noProperties(discriminator, slice, name);
    expression.write('$discriminator.where(${parts.join(' and ')}).exists()');
  }

  void _address(
    ElementNode slice,
    StringBuffer expression,
    String discriminator,
    FhirNode address,
  ) {
    if (_hasExtension(address)) {
      throw _identifierExtensions(discriminator, slice);
    }
    final parts = <String>[];
    for (final p in [
      'use',
      'type',
      'text',
      'city',
      'district',
      'state',
      'postalCode',
      'country',
    ]) {
      final v = address.getChildByName(p)?.primitiveValue;
      if (v != null) parts.add('$p = ${fhirPathString(v)}');
    }
    for (final p in ['line', 'period']) {
      if (address.getChildrenByName(p).isNotEmpty) {
        throw _unsupportedProperty(discriminator, slice, address, p);
      }
    }
    if (parts.isEmpty) throw _noProperties(discriminator, slice, address);
    expression.write('$discriminator.where(${parts.join(' and ')}).exists()');
  }

  void _codeableConcept(
    ElementNode slice,
    StringBuffer expression,
    String discriminator,
    FhirNode cc,
  ) {
    if (cc.getChildByName('text') != null) {
      throw SlicingException(
        'Unsupported CodeableConcept pattern - using text - for '
        'discriminator ($discriminator) for slice ${idOf(slice)}',
      );
    }
    final codings = cc.getChildrenByName('coding');
    if (codings.isEmpty) {
      throw SlicingException(
        'Unsupported CodeableConcept pattern - must have at least one coding '
        '- for discriminator ($discriminator) for slice ${idOf(slice)}',
      );
    }
    if (_hasExtension(cc)) throw _extensionsNotAllowed(discriminator, slice);
    var first = true;
    for (final c in codings) {
      if (_hasExtension(c)) throw _extensionsNotAllowed(discriminator, slice);
      if (!first) expression.write(' and ');
      first = false;
      final parts = _codingParts(slice, discriminator, c, cc);
      expression.write('$discriminator.coding.where($parts).exists()');
    }
  }

  void _coding(
    ElementNode slice,
    StringBuffer expression,
    String discriminator,
    FhirNode c,
  ) {
    if (_hasExtension(c)) throw _extensionsNotAllowed(discriminator, slice);
    final parts = _codingParts(slice, discriminator, c, c);
    expression.write('$discriminator.where($parts).exists()');
  }

  String _codingParts(
    ElementNode slice,
    String discriminator,
    FhirNode c,
    FhirNode reportAs,
  ) {
    final parts = <String>[];
    for (final name in ['system', 'version', 'code', 'display']) {
      final v = c.getChildByName(name)?.primitiveValue;
      if (v != null) parts.add('$name = ${fhirPathString(v)}');
    }
    final userSelected = c.getChildByName('userSelected')?.primitiveValue;
    if (userSelected != null) parts.add('userSelected = $userSelected');
    if (parts.isEmpty) throw _noProperties(discriminator, slice, reportAs);
    return parts.join(' and ');
  }

  bool _hasExtension(FhirNode node) =>
      node.getChildrenByName('extension').isNotEmpty;

  SlicingException _extensionsNotAllowed(
    String discriminator,
    ElementNode slice,
  ) => SlicingException(
    'Unsupported CodeableConcept pattern - extensions are not allowed - for '
    'discriminator ($discriminator) for slice ${idOf(slice)}',
  );

  SlicingException _identifierExtensions(
    String discriminator,
    ElementNode slice,
  ) => SlicingException(
    'Unsupported Identifier pattern - extensions are not allowed - for '
    'discriminator ($discriminator) for slice ${idOf(slice)}',
  );

  SlicingException _noProperties(
    String discriminator,
    ElementNode slice,
    FhirNode value,
  ) => SlicingException(
    'Unsupported: no properties with values found on type ${value.fhirType} '
    'for pattern for discriminator ($discriminator) for slice ${idOf(slice)}',
  );

  SlicingException _unsupportedProperty(
    String discriminator,
    ElementNode slice,
    FhirNode value,
    String property,
  ) => SlicingException(
    'Unsupported property $property on type ${value.fhirType} for pattern '
    'for discriminator ($discriminator) for slice ${idOf(slice)}',
  );

  /// HL7's makeTypeForFHIRPath: a type named by URL is its last part; a
  /// primitive type is written in lower case.
  String _typeForFhirPath(String type) {
    if (Uri.tryParse(type)?.hasScheme ?? false) {
      return type.substring(type.lastIndexOf('/') + 1);
    }
    if (type.isEmpty) return type;
    final lower = '${type[0].toLowerCase()}${type.substring(1)}';
    return isPrimitiveType(lower) ? lower : type;
  }
}

/// The targetProfile values of [type].
List<String> _targetProfiles(ElementType type) => [
  for (final p in type.node.getChildrenByName('targetProfile'))
    if (p.primitiveValue case final String v) v,
];

/// The first element of [definitions], the one with no parent.
ElementNode? rootOf(Definitions definitions) {
  for (final e in definitions.byId.values) {
    if (!idOf(e).contains('.')) return e;
  }
  for (final e in definitions.elements.values) {
    if (!e.path.contains('.')) return e;
  }
  return null;
}

/// The types Java's StringType stands for in HL7's buildFixedExpression
/// (StringType and its subclasses).
const _stringTypes = {'string', 'code', 'id', 'markdown'};

/// UriType and its subclasses.
const _uriTypes = {'uri', 'url', 'canonical', 'oid', 'uuid'};

/// IntegerType and its subclasses.
const _integerTypes = {'integer', 'positiveInt', 'unsignedInt', 'integer64'};

/// A FHIRPath string literal for [s], quoted and escaped as HL7's
/// Utilities.escapeFhirPathString escapes it (89a4df6d).
String fhirPathString(String? s) {
  final b = StringBuffer("'");
  for (final c in (s ?? '').runes) {
    switch (c) {
      case 0x5C:
        b.write(r'\\');
      case 0x27:
        b.write(r"\'");
      case 0x0D:
        b.write(r'\r');
      case 0x0A:
        b.write(r'\n');
      case 0x09:
        b.write(r'\t');
      case 0x20:
        b.write(' ');
      default:
        if (c < 32 || _isHl7Whitespace(c)) {
          b.write('\\u${c.toRadixString(16).padLeft(4, '0')}');
        } else {
          b.writeCharCode(c);
        }
    }
  }
  b.write("'");
  return b.toString();
}

/// HL7's Utilities.isWhitespace (89a4df6d): space, U+0009 to U+000D, and
/// the Unicode spaces it lists.
bool _isHl7Whitespace(int c) =>
    c == 0x20 ||
    (c >= 0x09 && c <= 0x0D) ||
    const {
      0x0085, 0x00A0, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004, //
      0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200A, 0x2028, 0x2029,
      0x202F, 0x205F, 0x3000,
    }.contains(c);

/// The value of [node]'s extension [url], where it has one with a value.
String? _extensionString(FhirNode node, String url) {
  for (final e in node.getChildrenByName('extension')) {
    if (e.getChildByName('url')?.primitiveValue == url) {
      for (final v in e.getChildrenByName('value')) {
        if (v.primitiveValue case final String value) return value;
      }
    }
  }
  return null;
}

/// [element]'s id as ElementDefinition.getId() gives it: null for none.
String? _rawId(ElementNode element) =>
    element.node.getChildByName('id')?.primitiveValue;

/// A Java `List<CanonicalType>` as it prints: `[CanonicalType[url], ...]`.
String _canonicals(List<String?> urls) =>
    '[${urls.map((u) => 'CanonicalType[$u]').join(', ')}]';

/// [url] without its `|version`, as StructureDefinition.getUrl() gives it.
String _noVersion(String? url) {
  if (url == null) return 'null';
  final bar = url.indexOf('|');
  return bar < 0 ? url : url.substring(0, bar);
}

/// [element]'s id as Java prints ElementDefinition.getId(): null when it
/// has none.
String _javaId(ElementNode element) =>
    element.node.getChildByName('id')?.primitiveValue ?? 'null';

/// ProfileUtilities.getSliceList: the elements after [element] with its
/// path, up to the first whose path is not its own or inside it.
List<ElementNode> _sliceList(Definitions definitions, ElementNode element) {
  final list = definitions.ordered;
  final start = list.indexWhere((e) => identical(e, element));
  final from =
      start >= 0 ? start : list.indexWhere((e) => idOf(e) == idOf(element));
  if (from < 0) return const [];
  final path = element.path;
  return [
    for (final e in list
        .skip(from + 1)
        .takeWhile(
          (e) => e.path == path || e.path.startsWith('$path.'),
        ))
      if (e.path == path) e,
  ];
}

/// FHIRPathEngine.tailMatches: whether [element]'s last path part is the
/// name [step].
bool _tailMatches(ElementNode element, String step) {
  final tail = element.path.substring(element.path.lastIndexOf('.') + 1);
  if (step.contains('[')) {
    return tail.startsWith(step.substring(0, step.indexOf('[')));
  }
  if (tail == step) return true;
  final types = element.types;
  if (types.length == 1 &&
      element.path.toUpperCase().endsWith(types.single.code.toUpperCase())) {
    return tail.startsWith(step);
  }
  return element.path.endsWith('[x]') && tail.startsWith(step);
}
