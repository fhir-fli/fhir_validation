import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_path/fhir_path.dart';
import 'package:fhir_validation/fhir_validation.dart';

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
  SliceTests(this.definitionsAt);

  /// The definitions of the StructureDefinition at a canonical URL.
  final Future<Definitions?> Function(String url) definitionsAt;

  final Expando<Future<SliceTest>> _built = Expando('slice test');

  // ProfileUtilities.getChildMap keeps what it finds for an element under
  // the element's id (its path when it has none), one entry with types
  // chased and one without, for the run (org.hl7.fhir.core 7.0.2,
  // ProfileUtilities lines 516-518 and 600). Where a snapshot repeats an
  // id, the first element looked up gives every other its children.
  // Measured with validator_cli 7.0.2 on colonoscopyreport.no#0.7.4
  // KRGLesion, whose component slices' code elements share the id
  // Observation.component.code: discriminator code.coding then reads the
  // first slice's (Morphology's) code.coding pattern for the slices that
  // share it. A component coded as Morphology matched Morphology,
  // TissueRemovingMethod, EndoscopicalRemoved and SentToPathologist (three
  // "matches more than one slice" errors); one coded as
  // TissueRemovingMethod or EndoscopicalRemoved matched no slice; one
  // coded as Size (whose code has its own id) matched Size.
  final Expando<Map<String, List<ElementNode>>> _childMaps = Expando(
    'child map',
  );
  final Expando<Map<String, (Definitions, List<ElementNode>)>>
  _childMapsChasing = Expando('child map chasing types');

  /// The contentReference targets being followed: a cycle of references
  /// with no children between them reaches nothing (HL7 would recurse
  /// without end).
  final Set<ElementNode> _following = Set.identity();

  /// getChildMap without chasing types, kept by id for the run. What is
  /// kept under the id is returned first, even an empty list, before any
  /// contentReference is looked at (ProfileUtilities lines 516-519). An
  /// element whose contentReference is followed gives its target's
  /// children, and HL7 keeps nothing under its id (it returns before
  /// keeping).
  Future<(Definitions, List<ElementNode>)> _childMapOnce(
    Definitions definitions,
    ElementNode element,
  ) async {
    final kept = _childMaps[definitions.ordered] ??= {};
    final id = idOf(element);
    if (kept[id] case final children?) return (definitions, children);
    if (_followsReference(definitions, element)) {
      final target = _referenceTarget(definitions, element);
      final chased = await _childMapChasingTypes((
        definitions: definitions,
        element: target,
      ));
      if (chased != null) return chased;
      if (target.types.isEmpty) {
        throw SlicingException(
          'No defined children and no type information on element '
          "'${idOf(target)}'",
        );
      }
      return (definitions, const <ElementNode>[]);
    }
    return (definitions, kept[id] = _childMap(definitions, element));
  }

  /// The element [element]'s contentReference names, by id in
  /// [definitions]; HL7's words where there is none (getChildMap,
  /// UNABLE_TO_RESOLVE_NAME_REFERENCE__AT_PATH_, as validator_cli 7.0.2
  /// prints it).
  ElementNode _referenceTarget(Definitions definitions, ElementNode element) {
    final reference = element.contentReference!;
    final target =
        definitions.byId[reference.substring(reference.indexOf('#') + 1)];
    if (target == null) {
      throw SlicingException(
        'Unable to resolve name reference $reference at path ${element.path}',
      );
    }
    return target;
  }

  /// Whether getChildMap follows [element]'s contentReference: it has one,
  /// and the element after it in the snapshot does not walk into it (its
  /// path does not start with [element]'s; ProfileUtilities lines 523-526,
  /// walksIntoElement). A slice of a contentReference element followed by
  /// another slice of it is not followed: it has no children.
  bool _followsReference(Definitions definitions, ElementNode element) {
    if (element.contentReference == null) return false;
    final list = definitions.ordered;
    var at = list.indexWhere((e) => identical(e, element));
    if (at < 0) at = list.indexWhere((e) => idOf(e) == idOf(element));
    return !(at + 1 < list.length &&
        list[at + 1].path.startsWith(element.path));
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
    if (removeResolve) {
      if (path == 'resolve()') return [slice];
      if (path.endsWith('.resolve()')) {
        path = path.substring(0, path.length - 10);
      }
    }
    final found = <DefinitionAt>[];
    final first = await _definitionAt(slice, path);
    if (first != null) found.add(first);
    // A slice typed by a profile (an extension slice, typed by the
    // extension's definition): the discriminator is read there too.
    for (final type in element.types) {
      for (final profile in type.profiles) {
        final definitions = await definitionsAt(profile);
        if (definitions == null) {
          throw SlicingException('Unable to resolve profile $profile');
        }
        final root = rootOf(definitions);
        if (root == null) continue;
        final at = await _definitionAt((
          definitions: definitions,
          element: root,
        ), path);
        if (at != null) found.add(at);
      }
    }
    return found;
  }

  /// The element the FHIRPath [path] reaches from [start], following
  /// definitions as HL7's FHIRPathEngine.evaluateDefinition does: a name is
  /// a child of the element (its own, where the definitions expand it; else
  /// those of its type's profile or type), `extension('url')` an extension
  /// slice of that url or the extension's own definition, `ofType(T)` the
  /// choice's type slice, `resolve()` the reference's target profile.
  Future<DefinitionAt?> _definitionAt(DefinitionAt start, String path) async {
    var at = start;
    // The type an ofType() step chose on an element of several types and
    // no type slice: HL7 carries it in a TypedElementDefinition, whose
    // getTypes() then gives that type alone.
    String? onlyType;
    for (final step in _steps(path)) {
      // A name step from a sliced element goes on from its first slice
      // with min > 0 (pickMandatorySlice over getSliceList;
      // FHIRPATH_DISCRIMINATOR_NAME_ALREADY_SLICED when there is none).
      // Only the starting element, or one an extension() or ofType() step
      // reached, can be sliced here: a name step never lands on one.
      if (!step.contains('(') && Slicing.of(at.element) != null) {
        final mandatory =
            _sliceList(
              at.definitions,
              at.element,
            ).where((e) => (e.min ?? 0) > 0).firstOrNull;
        if (mandatory == null) {
          throw SlicingException(
            'Error in discriminator at ${idOf(at.element)}: found a sliced '
            'element while resolving the fixed value for one of the slices',
          );
        }
        // A new TypedElementDefinition: no type carried over.
        at = (definitions: at.definitions, element: mandatory);
        onlyType = null;
      }
      if (step == r'$this') continue;
      final DefinitionAt? next;
      try {
        next = await _step(at, step, onlyType: onlyType);
      } on _NotResolved {
        return null;
      }
      if (next == null) {
        throw SlicingException(
          'Error processing path expression for discriminator: unable to '
          "find $step (src = '$path')",
        );
      }
      final ofType = RegExp(r'^ofType\(([^)]*)\)$').firstMatch(step);
      onlyType =
          ofType != null &&
                  identical(next.element, at.element) &&
                  at.element.types.length > 1
              ? ofType.group(1)!.split('.').last
              : null;
      at = next;
    }
    return at;
  }

  Future<DefinitionAt?> _step(
    DefinitionAt at,
    String step, {
    String? onlyType,
  }) async {
    final extension = RegExp(r"^extension\('([^']*)'\)$").firstMatch(step);
    if (extension != null) {
      final url = extension.group(1)!;
      final children = await _childMapChasingTypes(at);
      if (children != null) {
        for (final c in children.$2) {
          if (isSlice(c) &&
              c.path.endsWith('.extension') &&
              c.types.any((t) => t.profiles.contains(url))) {
            return (definitions: children.$1, element: c);
          }
        }
      }
      final definitions = await definitionsAt(url);
      final root = definitions == null ? null : rootOf(definitions);
      return root == null ? null : (definitions: definitions!, element: root);
    }
    final ofType = RegExp(r'^(?:ofType|as)\(([^)]*)\)$').firstMatch(step);
    if (ofType != null) {
      final type = ofType.group(1)!.split('.').last;
      final element = at.element;
      // evaluateDefinition: an element with no type is an error; one whose
      // types do not include T reaches nothing, and that is no error
      // (okToNotResolve): this slice has no criterion here.
      final codes = [for (final t in element.types) t.code];
      if (codes.isEmpty) {
        throw SlicingException(
          'Invalid use of ofType() in discriminator - no type on element '
          '${idOf(element)}',
        );
      }
      if (!codes.contains(type)) throw const _NotResolved();
      if (element.path.endsWith('[x]') && type.isNotEmpty) {
        final name = element.path.substring(
          element.path.lastIndexOf('.') + 1,
          element.path.length - 3,
        );
        final sliceName = '$name${type[0].toUpperCase()}${type.substring(1)}';
        for (final c in at.definitions.byId.values) {
          if (c.path == element.path && sliceNameOf(c) == sliceName) {
            return (definitions: at.definitions, element: c);
          }
        }
      }
      return at;
    }
    if (step == 'resolve()') {
      final targets = [
        for (final t in at.element.types)
          for (final p in t.node.getChildrenByName('targetProfile'))
            if (p.primitiveValue case final String v) v,
      ];
      if (targets.length != 1) return null;
      final definitions = await definitionsAt(targets.single);
      final root = definitions == null ? null : rootOf(definitions);
      return root == null ? null : (definitions: definitions!, element: root);
    }
    // A name: the element's own children, else those of the structure
    // fetchStructureByType names; the first that matches and is not
    // itself sliced, so a sliced child gives its first slice
    // (evaluateDefinition: tailMatches(t, name) && !t.hasSlicing()).
    var (definitions, children) = await _childMapOnce(
      at.definitions,
      at.element,
    );
    if (children.isEmpty) {
      definitions = await _structureByType(at.element, onlyType: onlyType);
      final root = rootOf(definitions);
      if (root != null) {
        (definitions, children) = await _childMapOnce(definitions, root);
      }
    }
    for (final c in children) {
      if (_tailMatches(c, step) && Slicing.of(c) == null) {
        return (definitions: definitions, element: c);
      }
    }
    return null;
  }

  /// FHIRPathEngine.fetchStructureByType: the profile the element's one
  /// type names, else that type, in HL7's words when there is none.
  Future<Definitions> _structureByType(
    ElementNode element, {
    String? onlyType,
  }) async {
    final types = [
      for (final t in element.types)
        if (onlyType == null || t.code == onlyType) t,
    ];
    final id = idOf(element);
    if (types.isEmpty) {
      throw SlicingException(
        'Error in discriminator at $id: no children, no type',
      );
    }
    if (types.length > 1) {
      throw SlicingException(
        'Error in discriminator at $id: no children, ${types.length} types',
      );
    }
    final profiles = types.single.profiles;
    if (profiles.length > 1) {
      throw SlicingException(
        'Error in discriminator at $id: no children, ${profiles.length} '
        'type profiles',
      );
    }
    final url =
        profiles.isEmpty
            ? typeCodeCanonical(types.single.code)
            : profiles.single;
    final definitions = await definitionsAt(url);
    if (definitions == null) {
      // FHIRPATH_RESOLVE_DISCRIMINATOR_CANT_FIND, with the type's profile
      // list as HL7 formats it.
      throw SlicingException(
        'Problem with use of resolve() - profile [${profiles.join(', ')}] '
        'on $id could not be resolved',
      );
    }
    return definitions;
  }

  /// ProfileUtilities.getChildMap with chaseTypes: the element's own
  /// children, else those of its type's profile or its type (Element when
  /// it has several types); null where HL7 throws.
  Future<(Definitions, List<ElementNode>)?> _childMapChasingTypes(
    DefinitionAt at,
  ) async {
    final kept = _childMapsChasing[at.definitions.ordered] ??= {};
    final id = idOf(at.element);
    if (kept[id] case final children?) return children;
    final children = await _childMapChasingTypesOf(at);
    // Not kept where HL7 throws (null here) or follows a contentReference.
    if (children != null && !_followsReference(at.definitions, at.element)) {
      kept[id] = children;
    }
    return children;
  }

  Future<(Definitions, List<ElementNode>)?> _childMapChasingTypesOf(
    DefinitionAt at,
  ) async {
    final reference = at.element.contentReference;
    if (reference != null && _followsReference(at.definitions, at.element)) {
      final target =
          at.definitions.byId[reference.substring(reference.indexOf('#') + 1)];
      if (target == null || !_following.add(target)) return null;
      try {
        return await _childMapChasingTypes((
          definitions: at.definitions,
          element: target,
        ));
      } finally {
        _following.remove(target);
      }
    }
    final own = _childMap(at.definitions, at.element);
    if (own.isNotEmpty) return (at.definitions, own);
    final types = at.element.types;
    if (types.isEmpty) return null;
    final String url;
    if (types.length > 1) {
      url = typeCodeCanonical('Element');
    } else if (types.single.profiles.length > 1) {
      return null;
    } else {
      url =
          types.single.profiles.isEmpty
              ? typeCodeCanonical(types.single.code)
              : types.single.profiles.single;
    }
    final definitions = await definitionsAt(url);
    final root = definitions == null ? null : rootOf(definitions);
    if (root == null) return null;
    return (definitions!, _childMap(definitions, root));
  }

  /// [path] split into its steps, at the dots outside brackets and quotes.
  List<String> _steps(String path) {
    final steps = <String>[];
    final current = StringBuffer();
    var depth = 0;
    var quoted = false;
    for (var i = 0; i < path.length; i++) {
      final c = path[i];
      if (c == "'" && (i == 0 || path[i - 1] != r'\')) quoted = !quoted;
      if (!quoted && c == '(') depth++;
      if (!quoted && c == ')') depth--;
      if (c == '.' && depth == 0 && !quoted) {
        steps.add(current.toString());
        current.clear();
      } else {
        current.write(c);
      }
    }
    if (current.isNotEmpty) steps.add(current.toString());
    return steps;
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

/// ProfileUtilities.getChildMap without chasing types: the elements after
/// [element], in [definitions]' order, whose path is directly inside its
/// path, up to the first that is not inside it (its slices included, each
/// followed by its own).
List<ElementNode> _childMap(Definitions definitions, ElementNode element) {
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
          (e) => e.path.startsWith('$path.'),
        ))
      if (!e.path.substring(path.length + 1).contains('.')) e,
  ];
}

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

/// An ofType() step whose type the element does not have: the path
/// reaches nothing, and HL7 lets it (evaluateDefinition, okToNotResolve).
class _NotResolved implements Exception {
  const _NotResolved();
}
