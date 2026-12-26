import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_path/fhir_path.dart'
    show ConceptIndex, FHIRPathEngine, codeInFilter, typeCodeCanonical;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:fhir_validation/src/snapshot/snapshot_cache.dart';
import 'package:fhir_validation/src/utils/defined_json_node.dart';
import 'package:fhir_validation/src/utils/json_type_name.dart';
import 'package:fhir_validation/src/validation/fixed_value.dart';
import 'package:fhir_validation/src/validation/internal_references.dart';
import 'package:fhir_validation/src/validation/logical_paths.dart';
import 'package:fhir_validation/src/validation/special_extensions.dart';

/// The checks one walk of an instance makes.
enum InstanceCheck {
  /// Every property is an element of its definition, and every primitive
  /// value is one its type allows.
  structure,

  /// Each element occurs as often as its definition allows.
  cardinality,

  /// Coded values are in the value sets they are bound to.
  bindings,

  /// Each element's constraints hold.
  invariants,

  /// Each extension is one whose definition is known, used as defined.
  extensions,
}

/// One StructureDefinition's elements, with the children of each.
class Definitions {
  /// The definitions [elements] (keyed by path) from the StructureDefinition
  /// at [url]. [ordered] is every element in the definition's order, slices
  /// included; without it, [elements] in their order.
  Definitions(
    this.elements,
    this.url, {
    Map<String, ElementNode>? byId,
    List<ElementNode>? ordered,
    this.hasSnapshot = true,
    this.baseDefinition,
  }) : byId = byId ?? const {},
       ordered = ordered ?? elements.values.toList() {
    for (final element in elements.values) {
      final path = element.path;
      final dot = path.lastIndexOf('.');
      if (dot < 0) continue;
      (_children[path.substring(0, dot)] ??= []).add(element);
    }
    // ElementDefinition.id (R4B elementdefinition.html 2.30.0.3, read
    // 2026-12-06): "For each token in the path, use the syntax
    // pathpart:slicename/reslicename". A slice name has no `.` (eld-16), so
    // an element's parent is its id up to the last `.`: the children of a
    // slice are its own (`Observation.category:VSCat.coding`), apart from
    // the unsliced element's.
    for (final element in ordered ?? elements.values) {
      final id = idOf(element);
      final dot = id.lastIndexOf('.');
      if (dot < 0) continue;
      (_childrenById[id.substring(0, dot)] ??= []).add(element);
    }
    // HL7's ProfileUtilities.getChildMap (org.hl7.fhir.core 7.0.2) finds
    // an element's children in a snapshot by place, not id: the elements
    // after it whose path is one step inside its path, up to the first
    // that is not inside it. A snapshot whose ids are wrong (a slice's
    // child with the unsliced element's id, colonoscopyreport.no#0.7.4
    // GastronetBundle) still gives each slice its children.
    if (hasSnapshot && ordered != null) {
      _childrenById.clear();
      for (var i = 0; i < ordered.length; i++) {
        final path = ordered[i].path;
        final inside = '$path.';
        final children = <ElementNode>[];
        for (var j = i + 1; j < ordered.length; j++) {
          final childPath = ordered[j].path;
          if (!childPath.startsWith(inside)) break;
          if (!childPath.substring(inside.length).contains('.')) {
            children.add(ordered[j]);
          }
        }
        // Each element has its own, also where a snapshot repeats an id
        // (colonoscopyreport.no#0.7.4 KRGLesion gives each component
        // slice's code the unsliced code's id). This rests on a
        // measurement: on a profile built that way, validator_cli 7.0.2
        // checks a value in one slice against that slice's code children
        // only, in either order of the values. getChildMap's cache, keyed
        // by id, would predict the other result; why HL7's walk does not
        // show it is unknown. A discriminator read through such an element
        // does show it (SliceTests in slicing.dart, also measured). By id
        // (a contentReference), the first element, as getChildMap's
        // contentReference loop takes it.
        _childrenOf[ordered[i]] = children;
        _childrenById.putIfAbsent(idOf(ordered[i]), () => children);
      }
    }
  }

  /// The definitions of [structureDefinition].
  factory Definitions.of(FhirNode structureDefinition) {
    List<FhirNode> elementsOf(String part) =>
        structureDefinition
            .getChildByName(part)
            ?.getChildrenByName('element') ??
        const <FhirNode>[];
    final snapshot = elementsOf('snapshot');
    final all = [
      for (final e
          in snapshot.isNotEmpty ? snapshot : elementsOf('differential'))
        ElementNode(e),
    ];
    // The first element with each id, as getChildMap's contentReference
    // loop finds it, in the definition's order.
    final byId = <String, ElementNode>{};
    for (final e in all) {
      if (e.node.getChildByName('id')?.primitiveValue case final String id) {
        byId.putIfAbsent(id, () => e);
      }
    }
    return Definitions(
      extractElements(structureDefinition),
      structureDefinitionUrl(structureDefinition),
      byId: byId,
      ordered: all,
      hasSnapshot: snapshot.isNotEmpty,
      baseDefinition:
          structureDefinition.getChildByName('baseDefinition')?.primitiveValue,
    );
  }

  /// The StructureDefinition's baseDefinition, where it was read from one.
  final String? baseDefinition;

  /// Whether the elements are a snapshot's. A StructureDefinition with
  /// none (its generation failed) gives its differential's, which HL7
  /// never validates against: Validation_VAL_Profile_NoSnapshot.
  final bool hasSnapshot;

  /// The elements, by path (the unsliced element where a path is sliced).
  final Map<String, ElementNode> elements;

  /// The elements by ElementDefinition.id, slices included.
  final Map<String, ElementNode> byId;

  /// Every element in the definition's order, slices included.
  final List<ElementNode> ordered;

  /// These definitions, reported as from [url].
  Definitions reportedAs(String? url) => Definitions(
    elements,
    url,
    byId: byId,
    ordered: ordered,
    hasSnapshot: hasSnapshot,
    baseDefinition: baseDefinition,
  );

  /// The canonical URL (with `|version`) the definitions came from.
  final String? url;

  final Map<String, List<ElementNode>> _children = {};
  final Map<String, List<ElementNode>> _childrenById = {};
  final Map<ElementNode, List<ElementNode>> _childrenOf = Map.identity();

  /// The elements directly inside [path] (no slices).
  List<ElementNode> childrenOf(String path) => _children[path] ?? const [];

  /// The elements directly inside the element whose id is [id], in the
  /// definition's order: each element, followed by its slices.
  List<ElementNode> childrenOfId(String id) => _childrenById[id] ?? const [];

  /// The elements directly inside [element], one of these: in a snapshot,
  /// found by its place in it; otherwise by its id.
  List<ElementNode> childrenOfElement(ElementNode element) =>
      _childrenOf[element] ?? childrenOfId(idOf(element));
}

/// The id of [element], or its path when it has none (a definition built by
/// hand).
String idOf(ElementNode element) =>
    element.node.getChildByName('id')?.primitiveValue ?? element.path;

/// Walks [node], an object whose definition is [definitions] at
/// [definitionPath], and everything inside it, making [checks]; findings are
/// added to [results]. [root] is the resource being validated.
///
/// Each object is matched against the definitions of its own children, and
/// each value goes on to the definitions of its own type: a structure
/// defined inline (BackboneElement, Element) against the same definitions at
/// its path, one defined by a contentReference at the path it names, a data
/// type against that type's StructureDefinition, and a resource held inside
/// another (`contained`, `Bundle.entry.resource`,
/// `Parameters.parameter.resource`) against the StructureDefinition its
/// `resourceType` names. HL7's InstanceValidator walks an instance the same
/// way, element by element against the definition each sits under
/// (validateElement, hapifhir/org.hl7.fhir.core master 89a4df6d).
Future<void> walkInstance({
  ValidationModel<FhirNode>? model,
  required ResourceCache resourceCache,
  required ObjectNode root,
  required ObjectNode node,
  required Definitions definitions,
  required String definitionPath,
  required ValidationResults results,
  required Set<InstanceCheck> checks,
  bool isResource = false,
  bool allowComments = false,
}) async {
  final walker = _Walker(
    model,
    resourceCache,
    root,
    results,
    checks,
    allowComments: allowComments,
  );
  await walker.object(
    node,
    definitions,
    definitionPath,
    isResource: isResource,
  );
  if (isResource) {
    await walker.rootConstraints(node, definitions, definitionPath);
  }
}

/// Walks [node], a resource, against the StructureDefinition its
/// `resourceType` names (or [structureDefinition] when given).
Future<void> walkResource({
  ValidationModel<FhirNode>? model,
  required ResourceCache resourceCache,
  required ObjectNode node,
  required ValidationResults results,
  required Set<InstanceCheck> checks,
  FhirNode? structureDefinition,
  bool allowExamples = false,
  bool allowComments = false,
  ContainedPolicy containedPolicy = ContainedPolicy.checkValid,
}) => _Walker(
  model,
  resourceCache,
  node,
  results,
  checks,
  allowExamples: allowExamples,
  allowComments: allowComments,
  containedPolicy: containedPolicy,
).resource(node, structureDefinition: structureDefinition, root: true);

/// Whether [item] conforms to the StructureDefinition at [url]: walked
/// against it with every check, it has no errors. Null when [url] names no
/// StructureDefinition [resourceCache] can find (or one with no root
/// element): offline, or not among its resources. HL7's
/// InstanceValidator.conformsToProfile (7.0.10) validates the item against
/// the profile and answers whether there were no errors; it throws
/// UNABLE_TO_RESOLVE_ for a profile it cannot find, which the FHIRPath
/// engine does from null (fhir_path 0.16.0 funcConformsTo).
///
/// For a FHIRPath host outside a validation run (ValidatorHostServices).
/// HL7's conformsToProfile also takes an ImplementationGuide's url or
/// package id, "an extension to conformsTo() in the FHIR specification";
/// that is not done here.
Future<bool?> profileConformance({
  required ValidationModel<FhirNode> model,
  required ResourceCache resourceCache,
  required FhirNode item,
  required String url,
}) => _Walker(
  model,
  // Every StructureDefinition read with its snapshot, as a validation
  // reads them (FhirValidationEngine).
  SnapshotResourceCache.over(resourceCache, model),
  ObjectNode(),
  ValidationResults(),
  InstanceCheck.values.toSet(),
)._conformsToItem(item, url);

/// [item] as JSON: a typed primitive as its `value` and `_value` (FhirBase
/// toJson), a JsonNode's own value, any other class's toJson.
Object? _jsonOfItem(ValidationModel<FhirNode> model, FhirNode item) {
  if (item is JsonNode) return item.value;
  if (item.isResource) return model.toJson(item);
  // Every class of the FHIR models has toJson (FhirBase); a node without
  // one throws, and the engine reports the expression as not evaluated.
  return (item as dynamic).toJson();
}

class _Walker {
  _Walker(
    this.model,
    this.cache,
    this.root,
    this.results,
    this.checks, {
    this.allowExamples = false,
    this.allowComments = false,
    this.containedPolicy = ContainedPolicy.checkValid,
    ValidationResults? parsedTo,
  }) : _parsedTo = parsedTo;

  /// The version's model; a walk making only checks that need none (the
  /// cardinality, bindings and extensions checks) is given none.
  final ValidationModel<FhirNode>? model;
  final ResourceCache cache;
  final ObjectNode root;
  final ValidationResults results;
  final Set<InstanceCheck> checks;

  /// HL7's allowExamples setting (FhirValidationEngine.allowExamples).
  final bool allowExamples;

  /// HL7's allowComments setting (FhirValidationEngine.allowComments).
  final bool allowComments;

  /// How a resource held inside another is checked
  /// (FhirValidationEngine.validateContains).
  final ContainedPolicy containedPolicy;

  /// The references to `#id` each resource makes, collected as it is
  /// walked: HL7's internal references (ValidationContext
  /// .INTERNAL_REFERENCES_NAME), set up for a resource when it is
  /// validated, which then tell whether each resource it contains is
  /// referred to (dom-3, [_orphans]).
  Expando<Set<String>> _internalRefs = Expando('internal references');

  /// The set the references found now go into: the resource being walked.
  Set<String>? _refsInto;

  /// Whether this walk reports how the JSON is written (comments, commas,
  /// quotes: [_writtenObject]). HL7's parser reports that once, as it
  /// reads the resource; a walk that only asks whether a value conforms
  /// (a slice's, a profile's) does not.
  bool _reportsWriting = true;

  final Map<String, Future<Definitions?>> _types = {};
  final Map<String, Future<FhirNode?>> _extensionDefinitions = {};

  /// The definition each extension object was matched to, for the
  /// extensions inside it.
  Expando<Definitions> _extensionOf = Expando('extension definition');

  /// The objects that are extensions, known or not.
  Expando<bool> _isExtension = Expando('extension');

  /// Where each object stands, as HL7's NodeStack.getLogicalPaths gives it
  /// (logical_paths.dart). An extension's context is matched against these.
  Expando<LogicalPaths> _logical = Expando('logical paths');

  /// The object each object is a value in.
  Expando<ObjectNode> _parentOf = Expando('parent');

  /// The element definition each object is a value of.
  Expando<ElementNode> _elementOf = Expando('element');

  /// The element definition each object is a value of in the walk that
  /// last placed it (the profile's, walking against a profile): HL7's
  /// checkDefn, whose Reference type gives a reference's target profiles.
  Expando<ElementNode> _definedBy = Expando('defined by');

  /// The definitions (their url) each resource has been walked against:
  /// HL7's ResourceValidationTracker, which validates a resource against
  /// a profile once and replays what it found after (startInner).
  Expando<Set<String?>> _walkedAgainst = Expando('walked against');

  /// The resources being walked, outermost first, each with how it is
  /// held: what HL7's localResolve climbs to resolve `#id`.
  List<(ObjectNode, _Held)> _resources = [];

  /// Held resources read as no type (no resourceType, or one with no
  /// definition): HL7 reads them as Resource, with no id.
  Expando<bool> _unknownType = Expando('unknown type');

  bool _does(InstanceCheck check) => checks.contains(check);

  /// For a walk standing in for HL7's JSON parser alone: where the
  /// problems its parser reports go ([results] then collects, and drops,
  /// everything else).
  final ValidationResults? _parsedTo;

  /// Objects a parser walk leaves alone: what the rest of the run checks.
  final Set<ObjectNode> _skip = {};

  /// HL7 reads the whole document with its JSON parser (elementmodel
  /// JsonParser) before validating it, against the definition of the type
  /// each resource is read as, and reports what that reading finds whatever
  /// profile is then checked. Where the rest of the run does not walk
  /// [node] against its own definitions, [definitions] (a profile for
  /// another type stops it: validateResource), this walk finds those
  /// problems, leaving out [skip].
  Future<void> _parseOnly(
    ObjectNode node,
    Definitions definitions,
    String type, {
    ObjectNode? skip,
  }) async {
    final walker =
        _Walker(
            model,
            cache,
            root,
            ValidationResults(),
            const {InstanceCheck.structure},
            allowExamples: allowExamples,
            allowComments: allowComments,
            containedPolicy: containedPolicy,
            // Where this walk's own parser problems go.
            parsedTo: _parsedTo ?? results,
          )
          .._types.addAll(_types)
          .._extensionDefinitions.addAll(_extensionDefinitions)
          .._sliceTests = _sliceTests
          .._engines = _engines;
    if (skip != null) walker._skip.add(skip);
    await walker.object(node, definitions, type, isResource: true);
  }

  /// A problem HL7's JSON parser reports, the walk standing in for it or
  /// not. HL7's parser reads the document once, so each problem is
  /// reported once at its node, however many definitions (the type's, each
  /// profile's) the node is walked against: validator_cli 7.0.2 gives one
  /// "Unrecognized property" for a Patient that claims a profile, where
  /// both walks find it. The first walk's url is kept.
  void _parseError(Node node, String message, String? url) {
    final to = _parsedTo ?? results;
    if (_parsedAlready(to, node.path, message)) return;
    to.addResult(node, withUrlIfExists(message, url), Severity.error);
  }

  /// Whether [to] has [message] at [path], from any definition or none.
  static bool _parsedAlready(
    ValidationResults to,
    String path,
    String message,
  ) => to.results.any(
    (e) =>
        e.path == path &&
        (e.diagnostics == message ||
            e.diagnostics.startsWith('$message (from ')),
  );

  /// [_parseError] at [path], which is not [node]'s own: a primitive's
  /// element path when the problem is in its `_name` partner.
  /// Once at [path], as [_parseError] is once at its node.
  void _parseErrorAt(Node node, String path, String message, String? url) {
    final to = _parsedTo ?? results;
    final text = withUrlIfExists(message, url);
    if (_parsedAlready(to, path, message)) return;
    final at = ValidationDiagnostics.create(node, text, Severity.error);
    to.results.add(
      ValidationDiagnostics(
        path,
        text,
        Severity.error,
        line: at.line,
        column: at.column,
      ),
    );
  }

  /// A problem in how the JSON is written, which HL7's JsonParser reports
  /// as it reads the resource (org.hl7.fhir.r5 elementmodel.JsonParser,
  /// 89a4df6d; the texts are JSON_COMMENTS_NOT_ALLOWED, JSON_COMMA_MISSING,
  /// JSON_COMMA_EXTRA, JSON_PROPERTY_NO_QUOTES and
  /// JSON_PROPERTY_VALUE_NO_QUOTES in Messages.properties): at [path], with
  /// no profile's url, located at [node] or [at]. Each path and text once,
  /// as HL7's output gives them (two comments on one element, measured
  /// with validator_cli 7.0.10: one message, at the first).
  void _writing(String path, String message, {Node? node, Loc? at}) {
    if (!_reportsWriting) return;
    final to = _parsedTo ?? results;
    if (to.results.any((e) => e.path == path && e.diagnostics == message)) {
      return;
    }
    final where =
        node == null
            ? null
            : ValidationDiagnostics.create(node, message, Severity.error);
    to.results.add(
      ValidationDiagnostics(
        path,
        message,
        Severity.error,
        line: at?.line ?? where?.line,
        column: at?.column ?? where?.column,
      ),
    );
  }

  /// The comments given to [value] (json_to_ast.dart, JsonComment), at
  /// [path], unless comments are allowed: HL7's JsonParser.checkComments.
  void _comments(Node value, String path) {
    if (allowComments) return;
    for (final c in value.comments) {
      _writing(
        path,
        'Comments are not allowed in JSON',
        at: Loc(line: c.line, column: c.column),
      );
    }
  }

  /// What HL7's JsonParser reports of how object [node] is written, at
  /// [path]: its comments (checkObject), each property whose name has no
  /// quotes or that no comma comes before, at its value
  /// (processChildren), and a comma after its last property
  /// (parseChildren).
  void _writtenObject(ObjectNode node, String path) {
    _comments(node, path);
    for (final p in node.children) {
      final at = p.value ?? p;
      if (p.unquotedName) {
        _writing(
          path,
          "The JSON property '${p.key?.value}' has no quotes around the "
          'name of the property',
          node: at,
        );
      }
      if (p.noComma) {
        _writing(path, 'A Comma is missing in the JSON', node: at);
      }
    }
    if (node.extraComma case final Loc at) {
      _writing(
        path,
        'There is an extra comma at the end of the Object in the JSON',
        at: at,
      );
    }
  }

  /// [node]'s path as HL7's JsonParser names it: each choice by its
  /// definition's name (`Observation.value[x]`, npath = path + "." +
  /// property.getName()), not its JSON name.
  String _parserPath(Node node) {
    final parent = _parentOf[node];
    final element = _elementOf[node];
    if (parent == null ||
        element == null ||
        !node.path.startsWith(parent.path)) {
      return node.path;
    }
    final tail = _tail(element.path);
    var step = node.path.substring(parent.path.length);
    if (tail.endsWith('[x]')) {
      step = '.$tail';
    } else if (step.startsWith('._')) {
      // A primitive's `_name` partner is the element itself, with no
      // index (parseChildPrimitiveInstance's npath).
      step = '.${step.substring(2).replaceFirst(RegExp(r'\[\d+\]$'), '')}';
    }
    return '${_parserPath(parent)}$step';
  }

  /// What HL7 reports of how a resource it does not read inside another
  /// is written (no or an unknown resourceType): its comments
  /// (checkObject, before parseResource) and an extra comma after its last
  /// property (parseResource); not its children.
  void _writtenUnreadResource(ObjectNode node) {
    final path = _parserPath(node);
    _comments(node, path);
    if (node.extraComma case final Loc at) {
      _writing(
        path,
        'There is an extra comma at the end of the Object in the JSON',
        at: at,
      );
    }
  }

  /// A comma after the last item of [value], when it is an array, at
  /// [path] (JsonParser.parseChildComplex and parseChildPrimitive).
  void _extraArrayComma(Node? value, String path) {
    if (value is ArrayNode && value.extraComma != null) {
      _writing(
        path,
        'There is an extra comma at the end of the Array in the JSON',
        at: value.extraComma,
      );
    }
  }

  /// A walker over the same run making [other] checks, sharing what this
  /// one has looked up.
  _Walker _withChecks(Set<InstanceCheck> other) =>
      _Walker(
          model,
          cache,
          root,
          results,
          other,
          allowComments: allowComments,
          containedPolicy: containedPolicy,
        )
        .._reportsWriting = _reportsWriting
        .._types.addAll(_types)
        .._extensionDefinitions.addAll(_extensionDefinitions)
        .._valueSets.addAll(_valueSets)
        .._sliceTests = _sliceTests
        .._engines = _engines
        .._extensionOf = _extensionOf
        .._isExtension = _isExtension
        .._logical = _logical
        .._parentOf = _parentOf
        .._elementOf = _elementOf
        .._definedBy = _definedBy
        .._walkedAgainst = _walkedAgainst
        .._resources = _resources
        .._unknownType = _unknownType
        .._internalRefs = _internalRefs
        .._refsInto = _refsInto;

  /// This walk with every check, for a held resource checked a second time
  /// against the parent's definitions: what HL7's parser reports
  /// (unknown elements, how the JSON is written) went with the first walk
  /// and is not said again.
  _Walker _againstParentDefinitions() =>
      _Walker(
          model,
          cache,
          root,
          results,
          checks,
          allowExamples: allowExamples,
          allowComments: allowComments,
          containedPolicy: containedPolicy,
          parsedTo: ValidationResults(),
        )
        .._reportsWriting = false
        .._types.addAll(_types)
        .._extensionDefinitions.addAll(_extensionDefinitions)
        .._valueSets.addAll(_valueSets)
        .._sliceTests = _sliceTests
        .._engines = _engines
        .._extensionOf = _extensionOf
        .._isExtension = _isExtension
        .._logical = _logical
        .._parentOf = _parentOf
        .._elementOf = _elementOf
        .._definedBy = _definedBy
        .._walkedAgainst = _walkedAgainst
        .._resources = _resources
        .._unknownType = _unknownType
        .._internalRefs = _internalRefs;

  /// HL7's Validation_VAL_Profile_NoSnapshot (Messages.properties,
  /// hapifhir/org.hl7.fhir.core master, read 2026-12-09), where HL7's
  /// InstanceValidator checks a profile has a snapshot before validating
  /// against it (the resource's profiles, and the profiles on an element's
  /// type).
  void _noSnapshot(Node node, String? url) => results.addResult(
    node,
    'StructureDefinition $url has no snapshot - validation is against the '
    'snapshot, so it must be provided',
    Severity.error,
  );

  Future<Definitions?> definitionsOf(String code) =>
      definitionsAt(typeCodeCanonical(code));

  /// The definitions of the StructureDefinition at canonical [url].
  Future<Definitions?> definitionsAt(String url) =>
      _types[url] ??= () async {
        final sd = await cache.getStructureDefinition(url);
        return sd == null ? null : Definitions.of(sd);
      }();

  /// The test for each slice, built once per run.
  late SliceTests _sliceTests = SliceTests(
    definitionsAt,
    () => _engine!,
    () => model!.fhirVersion,
  );

  /// The one FHIRPath engine of the run (validate_invariant.dart
  /// engineFor), shared by every walker of the run and made when a
  /// constraint is first evaluated.
  _Engine _engines = _Engine();

  Future<FHIRPathEngine>? get _engine => switch (model) {
    final ValidationModel<FhirNode> m =>
      _engines.engine ??= engineFor(
        m,
        cache,
        host: ValidatorHostServices(_conformsToItem),
      ),
    null => null,
  };

  /// Checks resource [node]: the resource validated when [root], else one
  /// held inside it.
  /// [held]: how the resource is held in the one walked around it
  /// ([_Held.none] for the resource validated). [refsInto]: where the
  /// references it makes go, for a resource walked as the target of a
  /// reference (HL7's forLocalReference: the resource it was found in);
  /// otherwise its own internal references, set up as HL7's
  /// ValidationContext sets them up for any resource it validates, typed
  /// or not.
  Future<void> resource(
    ObjectNode node, {
    FhirNode? structureDefinition,
    bool root = false,
    bool parseOnly = false,
    _Held held = _Held.none,
    Set<String>? refsInto,
  }) async {
    if (_skip.contains(node)) return;
    if (!parseOnly && refsInto == null) _internalRefs[node] ??= <String>{};
    _resources.add((node, held));
    try {
      await _resource(
        node,
        structureDefinition: structureDefinition,
        root: root,
        parseOnly: parseOnly,
        held: held,
        refsInto: refsInto,
      );
    } finally {
      _resources.removeLast();
    }
  }

  Future<void> _resource(
    ObjectNode node, {
    FhirNode? structureDefinition,
    required bool root,
    required bool parseOnly,
    required _Held held,
    required Set<String>? refsInto,
  }) async {
    // HL7's JsonParser.parse reads resourceDefinition, before resourceType,
    // for the resource validated only; parseResource, for each resource
    // inside it, never reads it, so InstanceValidator.start sees none.
    final (named, resourceDefinition) =
        root ? await _resourceDefinition(node) : (null, null);
    final type = _property(node, 'resourceType');
    if (type is! String) {
      if (_does(InstanceCheck.structure)) {
        final present = _propertyNode(node, 'resourceType');
        _parseError(
          node,
          present == null
              ? 'ResourceType is missing'
              // HL7's JsonParser.parseResource.
              : resourceTypeWrongType(switch (present) {
                LiteralNode(:final value) => jsonTypeName(value),
                ArrayNode() => 'Array',
                _ => 'Object',
              }),
          null,
        );
        if (!root) _writtenUnreadResource(node);
      }
      _unknownType[node] = true;
      return;
    }
    // HL7's JsonParser.parse: a resourceDefinition names the definition
    // the resource is read with (an additional resource, one FHIR does not
    // define), in place of its resourceType's, and the type it is read as
    // (name = sd.getType()).
    final definition =
        structureDefinition ??
        named ??
        await cache.getStructureDefinition(typeCodeCanonical(type));
    final definitions =
        structureDefinition == null && named == null
            ? await definitionsOf(type)
            : definition == null
            ? null
            : Definitions.of(definition);
    if (definitions == null) {
      if (_does(InstanceCheck.structure)) {
        _parseError(
          node,
          'No StructureDefinition found for resourceType: $type',
          null,
        );
        if (!root) _writtenUnreadResource(node);
      }
      _unknownType[node] = true;
      return;
    }
    final readAs = switch (named?.getChildByName('type')?.primitiveValue) {
      final String t => t,
      _ => type,
    };
    // HL7's validateResource, "special case: we have a bundle, and the
    // profile is not for a bundle. We'll try the first entry instead"
    // (typeMatchesDefn, getFirstEntry): only that entry's resource is then
    // checked, against the profile.
    // What HL7's JSON parser finds, against the definition of the type
    // the resource is read as, where the profile stops the walk below.
    Future<void> parsed({ObjectNode? skip}) async {
      final own =
          named != null ? Definitions.of(named) : await definitionsOf(readAs);
      if (own != null && own.hasSnapshot && _does(InstanceCheck.structure)) {
        await _parseOnly(node, own, readAs, skip: skip);
      }
    }

    if (parseOnly) {
      // A held resource the policy does not have checked
      // (ContainedPolicy): HL7's parser still reads it.
      await parsed();
      return;
    }
    if (structureDefinition != null &&
        readAs == 'Bundle' &&
        !_typeMatches('Bundle', structureDefinition)) {
      final entries = node.getPropertyNode('entry');
      final entry =
          entries is ArrayNode && entries.children.isNotEmpty
              ? entries.children.first
              : null;
      final first =
          entry is ObjectNode ? entry.getPropertyNode('resource') : null;
      final firstType =
          first is ObjectNode ? _property(first, 'resourceType') : null;
      if (entry is ObjectNode &&
          first is ObjectNode &&
          firstType is String &&
          _typeMatches(firstType, structureDefinition)) {
        // getFirstEntry pushes the resource onto the Bundle's node stack,
        // so it is also Bundle.entry.resource (an extension context).
        final bundle = _logical[node] ??= LogicalPaths({readAs});
        final inEntry =
            _logical[entry] ??= LogicalPaths.under(
              bundle,
              tail: 'entry',
              steps: const ['entry'],
              own: const {'BackboneElement'},
            );
        _logical[first] ??= LogicalPaths.under(
          inEntry,
          tail: 'resource',
          steps: const ['resource'],
          own: {firstType},
        );
        await parsed(skip: first);
        await resource(
          first,
          structureDefinition: structureDefinition,
          held: _Held.entry,
        );
        return;
      }
    }
    // HL7's validateResource checks the resource's own id before it
    // compares the profile's type with the resource's.
    if (_does(InstanceCheck.structure)) {
      await _checkResourceId(node, readAs, named);
    }
    // HL7's validateResource: a profile for another type than the one the
    // resource is read as is reported (VALIDATION_VAL_PROFILE_WRONGTYPE,
    // checkResourceName: its type, or the type's last url segment) and
    // nothing else is checked against it (start is not called).
    if (structureDefinition?.getChildByName('type')?.primitiveValue
        case final String profileType
        when readAs != profileType &&
            readAs != profileType.substring(profileType.lastIndexOf('/') + 1)) {
      await parsed();
      if (_does(InstanceCheck.structure)) {
        _error(
          node,
          "Specified profile type was '$profileType' in profile "
          "'${structureDefinitionUrl(structureDefinition!)}', but found type "
          "'$readAs'",
          null,
        );
      }
      return;
    }
    if (definition != null && _does(InstanceCheck.structure)) {
      await _checkAdditionalResource(node, definition, resourceDefinition);
    }
    // HL7's start(): startInner reports a definition with no snapshot and
    // validates nothing against it; the resource's profiles are still
    // checked
    // HL7's ValidationContext sets up the resource's internal references
    // as it validates it; what it refers to is collected into them.
    // Validated against these definitions before (as the target of a
    // reference, or the other way round): HL7 replays what it found then,
    // and collects no references again (ResourceValidationTracker).
    final outer = _refsInto;
    final first = (_walkedAgainst[node] ??= {}).add(definitions.url);
    _refsInto = first ? refsInto ?? _internalRefs[node] : null;
    try {
      if (definitions.hasSnapshot) {
        await object(node, definitions, readAs, isResource: true);
        await rootConstraints(node, definitions, readAs);
      } else {
        _noSnapshot(node, definitions.url);
      }
      await _declaredProfiles(node, definitions);
    } finally {
      _refsInto = outer;
    }
    // Not for a reference's target (validateResource, forReference).
    if (refsInto == null && _does(InstanceCheck.invariants)) _orphans(node);
  }

  /// HL7's validateResource on a resource's own id, the element whose
  /// definition's base is Resource.id, for a resource that is not a logical
  /// model: longer than 64 characters, Resource_RES_ID_Malformed_Length;
  /// otherwise failing FormatUtilities.isValidId (RegexConstants.ID_REGEX,
  /// `[A-Za-z0-9\-\.]{1,64}`), Resource_RES_ID_Malformed_Chars
  /// (InstanceValidator and Messages.properties, org.hl7.fhir.core master,
  /// read 2026-12-25). The models keep any id text, as Java's IdType does.
  Future<void> _checkResourceId(
    ObjectNode node,
    String readAs,
    FhirNode? named,
  ) async {
    // The element's own structure (the type the resource is read as), as
    // HL7's element.getProperty().getStructure(), not the profile.
    final own =
        named ?? await cache.getStructureDefinition(typeCodeCanonical(readAs));
    if (own?.getChildByName('kind')?.primitiveValue == 'logical') return;
    final definitions =
        named != null ? Definitions.of(named) : await definitionsOf(readAs);
    if (definitions == null || definitions.ordered.isEmpty) return;
    final element =
        definitions.elements['${definitions.ordered.first.path}.id'];
    final base =
        element?.node
            .getChildByName('base')
            ?.getChildByName('path')
            ?.primitiveValue;
    if (base != 'Resource.id' && element?.path != 'Resource.id') return;
    // HL7's JsonParser makes the id element from `id` or from `_id` alone;
    // its primitiveValue is the JSON value's text, null with only `_id`,
    // and FormatUtilities.isValidId(null) is false.
    final id = _propertyNode(node, 'id') ?? _propertyNode(node, '_id');
    if (id == null) return;
    final value = switch (id) {
      LiteralNode(:final value) when value != null => '$value',
      _ => null,
    };
    if (value != null && value.length > 64) {
      _error(id, 'Invalid Resource id: Too long (${value.length} chars)', null);
    } else if (value == null ||
        !RegExp(r'^[A-Za-z0-9\-\.]{1,64}$').hasMatch(value)) {
      _error(id, "Invalid Resource id: Invalid Characters ('$value')", null);
    }
  }

  /// dom-3, as HL7 enforces it in code in place of its expression
  /// (InstanceValidator.checkContainedReferences, after validateResource's
  /// start; checkInvariant never evaluates dom-3, "it takes too long (and
  /// is wrong)"): once every resource [node] contains has been validated
  /// (has its internal references), each must be referred to from [node],
  /// refer to [node] (`#`), or be referred to by one that is
  /// (isReferencedFromBase). A contained resource not validated (the
  /// policy ignores it) leaves them all unchecked.
  void _orphans(ObjectNode node) {
    final base = _internalRefs[node];
    final contained = node.getPropertyNode('contained');
    if (base == null || contained is! ArrayNode) return;
    final list = contained.children.whereType<ObjectNode>().toList();
    if (list.isEmpty || list.any((c) => _internalRefs[c] == null)) return;
    for (var i = 0; i < list.length; i++) {
      final c = list[i];
      if (!_referredTo(c, base, list, const [])) {
        // CONTAINED_ORPHAN_DOM3, with getIdBase: `null` when it has none;
        // at the index among the entries HL7's parser read (objects).
        final text =
            "The contained resource '${_idOf(c)}' is not referenced to from "
            'elsewhere in the containing resource nor does it refer to the '
            'containing resource (dom-3)';
        final path = '${contained.path}[$i]';
        if (results.results.any(
          (e) => e.path == path && e.diagnostics == text,
        )) {
          continue;
        }
        final at = ValidationDiagnostics.create(c, text, Severity.error);
        results.results.add(
          ValidationDiagnostics(
            path,
            text,
            Severity.error,
            line: at.line,
            column: at.column,
          ),
        );
      }
    }
  }

  /// HL7's getIdBase: the id as its parser read it (a number's text too),
  /// none for a resource read with no type.
  String? _idOf(ObjectNode resource) =>
      _unknownType[resource] ?? false
          ? null
          : switch (_property(resource, 'id')) {
            final String id => id,
            final num id => '$id',
            final bool id => '$id',
            _ => null,
          };

  /// HL7's isReferencedFromBase.
  bool _referredTo(
    ObjectNode contained,
    Set<String> base,
    List<ObjectNode> list,
    List<ObjectNode> ignore,
  ) {
    final id = _idOf(contained);
    if (base.contains(id)) return true;
    if (_internalRefs[contained]!.contains('')) return true;
    for (final c in list) {
      if (c != contained && !ignore.contains(c)) {
        final refs = _internalRefs[c];
        if (refs != null &&
            refs.contains(id) &&
            _referredTo(c, base, list, [...ignore, c])) {
          return true;
        }
      }
    }
    return false;
  }

  /// Notes the `#id` reference [value] makes, if any, in the resource
  /// being walked, as HL7 does while it checks one: a Reference's
  /// reference (checkReference); a uri, url, canonical, oid or uuid
  /// (validateReference from checkPrimitive), not a canonical resource's
  /// own url (isCanonicalURLElement) nor Bundle.entry.fullUrl; the links
  /// and images of a narrative (checkXhtml). `#` alone refers to the
  /// resource that contains this one: it is noted as "".
  Future<void> _noteReference(
    ObjectNode owner,
    ElementNode element,
    String type,
    Object? value,
  ) async {
    final into = _refsInto;
    if (into == null || value is! String) return;
    final basePath =
        element.node
            .getChildByName('base')
            ?.getChildByName('path')
            ?.primitiveValue ??
        element.path;
    if (type == 'xhtml') {
      into.addAll(narrativeReferences(value));
    } else if (!value.startsWith('#')) {
      return;
    } else if (basePath == 'Reference.reference') {
      into.add(value.substring(1));
      await _validateTarget(owner, value);
    } else if (const {
          'uri',
          'url',
          'canonical',
          'oid',
          'uuid',
        }.contains(_fhirTypeOf(element, type)) &&
        element.path != 'Bundle.entry.fullUrl' &&
        !await _isDefiningUrl(basePath)) {
      into.add(value.substring(1));
    }
  }

  /// A reference to a resource held here, checked as HL7's checkReference
  /// does: where the Reference's type names target profiles (not
  /// Resource), the target is validated against each one its type matches
  /// (CHECK_VALID, always for a contained or internal target), in a
  /// context whose internal references are those of the resource it was
  /// found in (forLocalReference). Its messages are not shown; what it
  /// refers to counts as referred to from that resource (dom-3), and a
  /// resource validated so against its own definitions is not validated
  /// again (ResourceValidationTracker; [resource]).
  Future<void> _validateTarget(ObjectNode reference, String ref) async {
    final resolved = _localResolve(ref);
    final element = _definedBy[reference];
    if (resolved == null || element == null) return;
    final (target, at) = resolved;
    final targetType = _property(target, 'resourceType');
    if (targetType is! String) return;
    final referenceType = element.types.firstWhereOrNull(
      (t) => t.code == 'Reference',
    );
    final targets = [
      for (final p
          in referenceType?.node.getChildrenByName('targetProfile') ??
              const <FhirNode>[])
        if (p.primitiveValue case final String url) url,
    ];
    if (targets.isEmpty ||
        targets.contains('http://hl7.org/fhir/StructureDefinition/Resource')) {
      return;
    }
    final profiles = <FhirNode>[];
    for (final url in targets) {
      final sd = await cache.getStructureDefinition(url);
      if (sd?.getChildByName('type')?.primitiveValue == targetType) {
        profiles.add(sd!);
      }
    }
    final (holder, _) = _resources[at];
    for (final sd in profiles) {
      final walker =
          _Walker(
              model,
              cache,
              root,
              ValidationResults(),
              checks,
              allowExamples: allowExamples,
              allowComments: allowComments,
              containedPolicy: containedPolicy,
              parsedTo: ValidationResults(),
            )
            .._reportsWriting = false
            .._types.addAll(_types)
            .._extensionDefinitions.addAll(_extensionDefinitions)
            .._valueSets.addAll(_valueSets)
            .._sliceTests = _sliceTests
            .._engines = _engines
            .._internalRefs = _internalRefs
            .._walkedAgainst = _walkedAgainst
            .._unknownType = _unknownType
            .._resources = _resources.sublist(0, at + 1);
      await walker.resource(
        target,
        structureDefinition: sd,
        held: target == holder ? _resources[at].$2 : _Held.contained,
        refsInto: _internalRefs[holder] ??= <String>{},
      );
    }
  }

  /// HL7's localResolve for `#id`: the resource it names and the index in
  /// [_resources] of the one it was found in. Up from the resource being
  /// walked, each one's contained resources by id; `#` alone, the first
  /// resource not contained above a contained one; never across a Bundle
  /// entry or a Parameters parameter.
  (ObjectNode, int)? _localResolve(String ref) {
    final id = ref.substring(1);
    var wasContained = false;
    for (var i = _resources.length - 1; i >= 0; i--) {
      final (resource, held) = _resources[i];
      if (ref == '#' && held != _Held.contained && wasContained) {
        return (resource, i);
      }
      if (held == _Held.contained) wasContained = true;
      final contained = resource.getPropertyNode('contained');
      if (contained is ArrayNode) {
        for (final c in contained.children.whereType<ObjectNode>()) {
          if (_idOf(c) == id) return (c, i);
        }
      }
      if (held == _Held.entry || held == _Held.parameter) return null;
    }
    return null;
  }

  /// HL7's isCanonicalURLElement, by the element's base path: `url` of
  /// CanonicalResource, MetadataResource or a canonical resource.
  Future<bool> _isDefiningUrl(String basePath) async {
    final p = basePath.split('.');
    if (p.length != 2 || p[1] != 'url') return false;
    return p[0] == 'CanonicalResource' ||
        p[0] == 'MetadataResource' ||
        await _isCanonicalResource(p[0]);
  }

  final Map<String, Future<bool>> _canonicalResources = {};

  /// HL7's ContextUtilities.isCanonicalResource: before R5, the version's
  /// list of canonical resources or the type's definition; from R5, the
  /// type's definition (a CanonicalResource, or one implementing it
  /// through structuredefinition-implements), the list when there is
  /// none.
  Future<bool> _isCanonicalResource(String type) =>
      _canonicalResources[type] ??= () async {
        // HL7's context version: that of the definitions loaded.
        final version =
            (await cache.getStructureDefinition(
              typeCodeCanonical('Resource'),
            ))?.getChildByName('fhirVersion')?.primitiveValue ??
            model?.fhirVersion ??
            '';
        final names =
            canonicalResourceNames[version.length >= 3
                ? version.substring(0, 3)
                : version] ??
            const <String>{};
        final sd = await cache.getStructureDefinition(typeCodeCanonical(type));
        final r5Plus = (int.tryParse(version.split('.').first) ?? 0) >= 5;
        if (sd == null || !r5Plus) {
          return names.contains(type) || await _implementsCanonical(sd, {});
        }
        return _implementsCanonical(sd, {});
      }();

  Future<bool> _implementsCanonical(FhirNode? sd, Set<String?> visited) async {
    var current = sd;
    while (current != null && visited.add(structureDefinitionUrl(current))) {
      if (current.getChildByName('type')?.primitiveValue ==
          'CanonicalResource') {
        return true;
      }
      for (final ext in current.getChildrenByName('extension')) {
        if (ext.getChildByName('url')?.primitiveValue !=
            resourceImplementsExtension) {
          continue;
        }
        final implemented = ext.getChildByName('value')?.primitiveValue;
        if (implemented ==
            'http://hl7.org/fhir/StructureDefinition/CanonicalResource') {
          return true;
        }
        if (implemented != null &&
            await _implementsCanonical(
              await cache.getStructureDefinition(implemented),
              visited,
            )) {
          return true;
        }
      }
      final base = current.getChildByName('baseDefinition')?.primitiveValue;
      current = base == null ? null : await cache.getStructureDefinition(base);
    }
    return false;
  }

  /// HL7's InstanceValidator.typeMatchesDefn: whether a resource of type
  /// [name] is one [definition] is for. A logical model's type, name or
  /// id; otherwise its type, read as a regular expression.
  bool _typeMatches(String name, FhirNode definition) {
    String? child(String n) => switch (definition
        .getChildByName(n)
        ?.primitiveValue) {
      final String v => v,
      _ => null,
    };
    final type = child('type');
    if (child('kind') == 'logical') {
      return name == type || name == child('name') || name == child('id');
    }
    if (type == null) return false;
    try {
      return RegExp('^(?:$type)\$').hasMatch(name);
    } on FormatException {
      return name == type;
    }
  }

  /// [node]'s resourceDefinition, as HL7's JsonParser.parse reads it: the
  /// StructureDefinition it names, when it is a string that names one
  /// (RESOURCEDEFINITION_PROPERTY_WRONG_TYPE and _UNKNOWN when not), and
  /// its text: a number, boolean or null as written, as HL7's
  /// JsonObject.asString gives it, and none for an object or array.
  Future<(FhirNode?, String?)> _resourceDefinition(ObjectNode node) async {
    final value = _propertyNode(node, 'resourceDefinition');
    if (value == null) return (null, null);
    if (value case LiteralNode(value: final String url)) {
      final found = await cache.getStructureDefinition(url);
      if (found == null && _does(InstanceCheck.structure)) {
        _parseError(node, resourceDefinitionUnknown(url), null);
      }
      return (found, url);
    }
    if (_does(InstanceCheck.structure)) {
      _parseError(
        node,
        resourceDefinitionWrongType(switch (value) {
          LiteralNode(:final value) => jsonTypeName(value),
          ArrayNode() => 'Array',
          _ => 'Object',
        }),
        null,
      );
    }
    return (
      null,
      switch (value) {
        LiteralNode(:final value, :final raw) => raw ?? '$value',
        _ => null,
      },
    );
  }

  /// HL7's InstanceValidator.start (hapifhir/org.hl7.fhir.core bb1f1d6b):
  /// the definition the resource is checked against, followed back through
  /// the profiles it constrains to the resource it specialises
  /// (getResourceSpecialization), says whether the resource is an
  /// additional resource (the tools extension additional-resource). One
  /// must have that definition's versioned url as its resourceDefinition
  /// (VALIDATION_ADDITIONAL_RESOURCE_ABSENT, _WRONG); any other should
  /// have none (VALIDATION_ADDITIONAL_RESOURCE_NO_WRONG, and _NO as a
  /// warning).
  Future<void> _checkAdditionalResource(
    ObjectNode node,
    FhirNode definition,
    String? resourceDefinition,
  ) async {
    var specialization = definition;
    final visited = <String?>{};
    for (
      FhirNode? sd = definition;
      sd != null &&
          sd.getChildByName('derivation')?.primitiveValue == 'constraint' &&
          visited.add(structureDefinitionUrl(sd));
    ) {
      final base = sd.getChildByName('baseDefinition')?.primitiveValue;
      if (base == null) break;
      sd = await cache.getStructureDefinition(base);
      if (sd == null) {
        specialization = definition;
        break;
      }
      specialization = sd;
    }
    final url = structureDefinitionUrl(specialization);
    final additional =
        specialization
            .getChildrenByName('extension')
            .any(
              (e) =>
                  e.getChildByName('url')?.primitiveValue ==
                      _additionalResource &&
                  e.getChildByName('value')?.primitiveValue == 'true',
            ) &&
        specialization.getChildByName('derivation')?.primitiveValue ==
            'specialization';
    final given =
        resourceDefinition == null || resourceDefinition.isEmpty
            ? null
            : resourceDefinition;
    if (additional) {
      if (given == null) {
        _error(
          node,
          'This resource is an additional resource, so must have a '
          "resourceDefinition of '$url'",
          null,
        );
      } else if (given != url) {
        _error(
          node,
          "The value for resourceDefinition of '$given' must be '$url'",
          null,
        );
      }
    } else if (given != null && given != url) {
      _error(
        node,
        "The value for resourceDefinition of '$given' does not match the "
        "required value of '$url'. In addition, this is not an additional "
        "resource, and shouldn't have a resourceDefinition at all",
        null,
      );
    } else if (given != null) {
      results.addResult(
        node,
        'This resource is not an additional resource, so should not have a '
        "resourceDefinition of '$given'",
        Severity.warning,
      );
    }
  }

  /// The profiles [node] claims in `meta.profile`, each checked as HL7's
  /// InstanceValidator checks them (hapifhir/org.hl7.fhir.core 89a4df6d,
  /// read 2026-12-07): the resource is validated against every one it can
  /// find, as well as against its type; one it cannot find is a warning,
  /// Validation_VAL_Profile_Unknown (Messages.properties, same commit):
  /// "Profile reference '{0}' has not been checked because it could not be
  /// found"; an entry with no value, VALIDATION_VAL_PROFILE_NO_VALUE:
  /// "meta.profile[{0}] has no value, so it does not claim any profile".
  Future<void> _declaredProfiles(
    ObjectNode node,
    Definitions definitions,
  ) async {
    final meta = node.children.firstWhereOrNull(
      (p) => p.key?.value == 'meta',
    );
    final metaValue = meta?.value;
    if (metaValue is! ObjectNode) return;
    final profile = metaValue.children.firstWhereOrNull(
      (p) => p.key?.value == 'profile',
    );
    final list = profile?.value;
    if (list is! ArrayNode) return;
    final base = definitions.url?.split('|').first;
    for (var i = 0; i < list.children.length; i++) {
      final item = list.children[i];
      final url = item is LiteralNode ? item.value : null;
      if (url is! String) {
        results.addResult(
          item,
          'meta.profile[$i] has no value, so it does not claim any profile',
          Severity.warning,
        );
        continue;
      }
      if (url == base || url == definitions.url) continue;
      final claimed = await definitionsAt(url);
      if (claimed == null) {
        results.addResult(
          item,
          "Profile reference '$url' has not been checked because it could "
          'not be found',
          Severity.warning,
        );
        continue;
      }
      if (!claimed.hasSnapshot) {
        // startInner reports it at the resource, with the versioned url
        _noSnapshot(node, claimed.url);
        continue;
      }
      final root = rootOf(claimed);
      if (root == null) continue;
      await object(node, claimed, idOf(root), isResource: true);
      await rootConstraints(node, claimed, root.path);
    }
  }

  /// The constraints on the first element of [definitions] (a resource's,
  /// or a data type's own), evaluated on [node].
  Future<void> rootConstraints(
    ObjectNode node,
    Definitions definitions,
    String type,
  ) async {
    final model = this.model;
    if (!_does(InstanceCheck.invariants) || model == null) return;
    final element = definitions.elements[type];
    if (element == null || element.constraints.isEmpty) return;
    await validateInvariants(
      model: model,
      url: definitions.url,
      node: node,
      element: element,
      results: results,
      resourceCache: cache,
      engine: _engine,
      root: root,
      elements: definitions.elements,
    );
  }

  /// [typeChildren]: the children of the value's actual type, for an
  /// element whose definitions spell out children but leave a choice of
  /// types open; those the definitions do not spell out are added, as
  /// HL7's validateElement does (mergeChildLists).
  Future<void> object(
    ObjectNode node,
    Definitions definitions,
    String definitionPath, {
    bool isResource = false,
    (Definitions, String)? typeChildren,
    ElementNode? element,
  }) async {
    // HL7's JsonParser.checkObject: "Object must have some content".
    if (node.children.isEmpty && _does(InstanceCheck.structure)) {
      _parseError(node, 'Object must have some content', definitions.url);
    }
    if (_does(InstanceCheck.structure)) _writtenObject(node, _parserPath(node));
    if (isResource) {
      // The type the resource is read as: its resourceType's or, for the
      // resource validated, that of the definition its resourceDefinition
      // names (HL7's JsonParser.parse, name = sd.getType()). A resource
      // tested against a slice's profile keeps its own.
      final type = _property(node, 'resourceType');
      final path =
          identical(node, root) || type is! String ? definitionPath : type;
      _logical[node] = _logical[node]?.adding(path) ?? LogicalPaths({path});
    } else {
      _logical[node] ??= LogicalPaths({definitionPath});
    }
    // The definitions inside this one, by id: the slices of an element come
    // after it, and are matched to values below, after the element is.
    final all =
        element == null
            ? definitions.childrenOfId(definitionPath)
            : definitions.childrenOfElement(element);
    String tail(ElementNode e) => e.path.substring(e.path.lastIndexOf('.') + 1);
    final own = {for (final c in all) tail(c)};
    final groups = [
      (definitions, all),
      if (typeChildren case (final typeDefinitions, final id))
        (
          typeDefinitions,
          [
            for (final c in typeDefinitions.childrenOfId(id))
              if (!own.contains(tail(c))) c,
          ],
        ),
    ];
    final matched = [
      for (final _ in groups) <ElementNode, List<PropertyNode>>{},
    ];
    // HL7's JsonParser reads only the first property of a name
    // (getJsonPropertyByName); a later one is not read, and is reported
    // once the first was (checkNotProcessed: DUPLICATE_JSON_PROPERTY_KEY).
    final firstFound = <String, PropertyNode>{};
    final duplicates = <(PropertyNode, PropertyNode)>[];
    for (final property in node.children) {
      final key = property.key?.value;
      if (key == null) continue;
      // A resource's own resourceType, and the resourceDefinition of an
      // additional resource, which no element definition lists (HL7's
      // JsonParser.checkNotProcessed).
      if (isResource &&
          (key == 'resourceType' || key == 'resourceDefinition')) {
        continue;
      }
      if (firstFound[key] case final PropertyNode first) {
        duplicates.add((first, property));
        continue;
      }
      final name = key.startsWith('_') ? key.substring(1) : key;
      var found = false;
      for (var g = 0; g < groups.length && !found; g++) {
        final element = _match([
          for (final c in groups[g].$2)
            if (!isSlice(c)) c,
        ], name);
        if (element != null) {
          (matched[g][element] ??= []).add(property);
          found = true;
          firstFound[key] = property;
        }
      }
      if (!found && _does(InstanceCheck.structure)) {
        _parseError(
          property,
          'Element not found in StructureDefinition',
          definitions.url,
        );
      }
    }
    // HL7's JsonParser.parseChildItem reads a choice by the first of the
    // base definition's types that has a key (`break`), once, whatever
    // profile is then checked: a complex type by its key alone, a
    // primitive by its key or its `_` partner. Any other key is left
    // unread, an unknown property (checkNotProcessed), reported with no
    // profile's url, so each profile layer reports it alike.
    if (_does(InstanceCheck.structure)) {
      for (final m in matched) {
        for (final MapEntry(key: element, value: properties) in m.entries) {
          final tail = _tail(element.path);
          if (!tail.endsWith('[x]')) continue;
          final base = tail.substring(0, tail.length - 3);
          final basePath =
              element.node
                  .getChildByName('base')
                  ?.getChildByName('path')
                  ?.primitiveValue ??
              element.path;
          final baseTypes =
              (await definitionsOf(
                basePath.split('.').first,
              ))?.elements[basePath]?.types ??
              element.types;
          int rank(PropertyNode p) {
            final key = p.key!.value;
            final partner = key.startsWith('_');
            // By the base's types: a profile narrowing them is checked
            // later, not parsed by.
            final suffix = key.substring(
              partner ? base.length + 1 : base.length,
            );
            final i = baseTypes.indexWhere(
              (t) =>
                  t.code.isNotEmpty &&
                  suffix == '${t.code[0].toUpperCase()}${t.code.substring(1)}',
            );
            final code = i < 0 ? null : baseTypes[i].code;
            // A complex type's `_` partner reads nothing.
            if (i < 0 || (partner && code != null && !_isPrimitive(code))) {
              return baseTypes.length;
            }
            return i;
          }

          final first = properties.map(rank).reduce((a, b) => a < b ? a : b);
          final unread = [
            for (final p in properties)
              if (rank(p) != first || first == baseTypes.length) p,
          ];
          for (final p in unread) {
            properties.remove(p);
            _parseError(p, 'Element not found in StructureDefinition', null);
          }
        }
        m.removeWhere((_, properties) => properties.isEmpty);
      }
      // A repeat of a name read is a duplicate; of a choice's name left
      // unread, as unknown as that one.
      for (final (first, duplicate) in duplicates) {
        final read = matched.any(
          (m) => m.values.any((ps) => ps.any((p) => identical(p, first))),
        );
        if (read) {
          _parseErrorAt(
            duplicate.value ?? duplicate,
            _parserPath(node),
            "The JSON property '${duplicate.key!.value}' is a duplicate and "
            'will be ignored',
            null,
          );
        } else {
          _parseError(
            duplicate,
            'Element not found in StructureDefinition',
            null,
          );
        }
      }
    }
    // HL7's JsonParser.parseChildren reads the children in the order of
    // their definitions, and checks a repeating complex element's comments
    // (those before its `[`) at the object as its first item is read, when
    // that item is an object (parseChildComplexInstance's commentContext).
    // Where two are reported at one path, the first kept is so the first
    // in that order.
    if (_does(InstanceCheck.structure) && !allowComments) {
      for (var g = 0; g < groups.length; g++) {
        for (final element in groups[g].$2) {
          for (final p in matched[g][element] ?? const <PropertyNode>[]) {
            final key = p.key!.value;
            final value = p.value;
            if (key.startsWith('_') ||
                _isList(element) != true ||
                value is! ArrayNode ||
                value.children.isEmpty ||
                value.children.first is! ObjectNode) {
              continue;
            }
            final type = _typeOf(element, key, groups[g].$1);
            if (type == null || _isPrimitive(type)) continue;
            _comments(value, _parserPath(node));
          }
        }
      }
    }
    for (var g = 0; g < groups.length; g++) {
      await _children(node, groups[g].$1, groups[g].$2, matched[g]);
    }
  }

  /// Checks the children [all] of [definitions] against [matched], the
  /// values of [node] each was matched to: cardinality, slicing, and each
  /// value in turn.
  Future<void> _children(
    ObjectNode node,
    Definitions definitions,
    List<ElementNode> all,
    Map<ElementNode, List<PropertyNode>> matched,
  ) async {
    final children = [
      for (final c in all)
        if (!isSlice(c)) c,
    ];
    if (_does(InstanceCheck.cardinality)) {
      _cardinality(node, definitions, children, matched);
      // A sliced element with no value at all: its slices are still
      // counted, as HL7's checkCardinalities counts every child definition,
      // slices included, whether or not anything matched it
      // (InstanceValidator 89a4df6d).
      for (final element in children) {
        if (matched.containsKey(element) || Slicing.of(element) == null) {
          continue;
        }
        final slices = [
          for (final c in all)
            if (isSlice(c) && c.path == element.path) c,
        ];
        if (slices.isNotEmpty) {
          await _sliceCardinality(node, definitions, slices, const []);
        }
      }
    }

    for (final MapEntry(key: element, value: properties) in matched.entries) {
      // A choice may appear under more than one name (an error the
      // cardinality check reports); each name is walked as its own type.
      final names = <String>{
        for (final p in properties) p.key!.value.replaceFirst(RegExp('^_'), ''),
      };
      for (final name in names) {
        PropertyNode? valueProperty;
        PropertyNode? partner;
        for (final p in properties) {
          if (p.key!.value == name) valueProperty = p;
          if (p.key!.value == '_$name') partner = p;
        }
        _place(node, definitions, element, name, [valueProperty, partner]);
        final slices = [
          for (final c in all)
            if (isSlice(c) && c.path == element.path) c,
        ];
        final slicing = Slicing.of(element);
        final itemDefinitions =
            slicing != null && slices.isNotEmpty
                ? await _assignSlices(
                  node,
                  definitions,
                  element,
                  slicing,
                  slices,
                  name,
                  _items(valueProperty, partner),
                )
                : null;
        await _element(
          node,
          definitions,
          element,
          name,
          valueProperty,
          partner,
          itemDefinitions: itemDefinitions,
        );
      }
    }
  }

  /// Records where each object value of [properties] (the values of
  /// [element] under [name] in [owner]) stands, as HL7's
  /// NodeStack.pushInternal does: each of the owner's logical paths with
  /// the element's name added (a choice also as `name.ofType(T)` and by its
  /// typed name), less those isRealPath rules out, and the value's own
  /// type: the type of a resource, the path a content reference names, or
  /// the element's type.
  void _place(
    ObjectNode owner,
    Definitions definitions,
    ElementNode element,
    String name,
    List<PropertyNode?> properties,
  ) {
    final type = _typeOf(element, name, definitions);
    final tail = element.path.substring(element.path.lastIndexOf('.') + 1);
    final from = _logical[owner];
    final steps = [
      tail,
      if (tail.endsWith('[x]') && type != null) ...[
        '${tail.substring(0, tail.length - 3)}.ofType($type)',
        name,
      ],
    ];
    final reference = element.contentReference;
    for (final property in properties) {
      final value = property?.value;
      final items =
          value is ArrayNode ? value.children : [if (value != null) value];
      for (final item in items) {
        if (item is! ObjectNode) continue;
        final resourceType = _property(item, 'resourceType');
        _logical[item] ??= LogicalPaths.under(
          from,
          tail: tail,
          steps: steps,
          own: {
            if (reference != null)
              reference.substring(reference.indexOf('#') + 1)
            else if (resourceType is String)
              resourceType
            else if (type != null)
              type,
          },
        );
        _parentOf[item] ??= owner;
        _elementOf[item] ??= element;
        _definedBy[item] = element;
      }
    }
  }

  /// The element of [children] that a property named [name] is: the one of
  /// that name, or a choice of type `x[x]` whose type the name ends with.
  ElementNode? _match(List<ElementNode> children, String name) {
    ElementNode? choice;
    for (final element in children) {
      final last = element.path.substring(element.path.lastIndexOf('.') + 1);
      if (last == name) return element;
      if (last.endsWith('[x]')) {
        final base = last.substring(0, last.length - 3);
        if (name.length > base.length &&
            name.startsWith(base) &&
            _choiceType(element, name.substring(base.length)) != null) {
          choice = element;
        }
      }
    }
    return choice;
  }

  /// The type of choice [element] that the property-name [suffix] names
  /// (`String` in `valueString` is string), or null.
  String? _choiceType(ElementNode element, String suffix) {
    for (final type in element.types) {
      // JSON names are case-sensitive: the suffix is the type code with
      // its first letter upper-cased (json.html, choice elements), so
      // `effectivedatetime` names nothing.
      final code = type.code;
      if (code.isNotEmpty &&
          suffix == '${code[0].toUpperCase()}${code.substring(1)}') {
        return code;
      }
    }
    return null;
  }

  /// The type of the property [name] that is [element].
  String? _typeOf(ElementNode element, String name, Definitions definitions) {
    final last = element.path.substring(element.path.lastIndexOf('.') + 1);
    if (last.endsWith('[x]')) {
      return _choiceType(element, name.substring(last.length - 3));
    }
    final codes = typeCodesOf(element, definitions.elements);
    if (codes.length == 1) return codes.first;
    // A profile that narrows a resource element to more than one type
    // (Bundle.entry.resource to Practitioner or PractitionerRole): the
    // value is a resource, read as its own type ([_contains]). HL7's
    // checkChildByDefinition (org.hl7.fhir.core 7.0.2): with more than one
    // type, `else if (ei.getElement().isResource()) { type =
    // ei.getElement().fhirType(); }`.
    if (codes.length > 1 && codes.every(_isResourceType)) return 'Resource';
    return null;
  }

  /// The JSON shape of [property], as HL7's JsonParser checks it
  /// (hapifhir/org.hl7.fhir.core 89a4df6d, parseChildComplex and
  /// parseChildPrimitive): an element that repeats (its base max is not 1,
  /// Property.isJsonList) is an array, never empty (ARRAY_CANNOT_BE_EMPTY);
  /// one that does not is never an array.
  /// Whether the shape is right (true when it is not reported). For a
  /// primitive's `_` partner, [main] is the value's own property.
  bool _checkShape(
    ObjectNode owner,
    PropertyNode property,
    ElementNode element,
    Definitions definitions,
    bool primitive, {
    PropertyNode? main,
    bool report = true,
  }) {
    void problem(Node at, String message, {String? path}) {
      if (!report) return;
      if (path == null) {
        _parseError(at, message, definitions.url);
      } else {
        _parseErrorAt(at, path, message, definitions.url);
      }
    }

    final value = property.value;
    final list = _isList(element);
    if (value == null || list == null) return true;
    final name = property.key?.value;
    if (list) {
      final isPartner = name != null && name.startsWith('_');
      if (value is! ArrayNode && isPartner) {
        // HL7's THIS_BASE_PROPERTY_MUST_BE_AN_ARRAY_NOT_, at the value's
        // path, describing the value's JSON (parseChildPrimitive passes
        // describe(main.getValue())).
        problem(
          main ?? property,
          'This base property must be an Array, not '
          '${_describe(main?.value ?? value)}',
        );
        return false;
      }
      if (value is! ArrayNode) {
        problem(
          property,
          'The property $name must be a JSON Array, not ${_describe(value)} '
          '(at ${owner.path})',
        );
        return false;
      } else if (value.children.isEmpty) {
        problem(
          property,
          'Array cannot be empty - the property should not be present if it '
          'has no values',
        );
      }
    } else if (value is ArrayNode) {
      // A primitive's is parseChildPrimitiveInstance's, at npath (the
      // definition's name: `value[x]` for a choice).
      final npath = '${owner.path}.${_tail(element.path)}';
      problem(
        property,
        primitive
            ? 'This property must be a simple value, not an Array '
                '($name at $npath)'
            : 'This property must be an object, not an Array '
                '($name at ${owner.path})',
        path: primitive ? npath : null,
      );
      return false;
    }
    return true;
  }

  /// Whether a primitive's value and `_` partner both have the JSON shape
  /// HL7's JsonParser.parseChildPrimitive reads; a primitive that has not
  /// is reported (when [report]) and not read at all.
  bool _primitiveShaped(
    ObjectNode owner,
    ElementNode element,
    Definitions definitions,
    PropertyNode? valueProperty,
    PropertyNode? partner, {
    bool report = true,
  }) {
    final valueShaped =
        valueProperty == null ||
        _checkShape(
          owner,
          valueProperty,
          element,
          definitions,
          true,
          report: report,
        );
    // Only a repeating element's partner has its shape checked here
    // (parseChildPrimitive's isJsonList branch); a single value's partner
    // is looked at by parseChildPrimitiveInstance, once the value is sound
    // (`else if`), in [_positions].
    final partnerShaped =
        partner == null ||
        _isList(element) != true ||
        _checkShape(
          owner,
          partner,
          element,
          definitions,
          false,
          main: valueProperty,
          report: report,
        );
    return valueShaped && partnerShaped;
  }

  /// HL7's Property.isList: the base max, or the max when there is no base,
  /// is not 1. Null for a definition that gives neither (one built by hand;
  /// a published snapshot always has them).
  bool? _isList(ElementNode element) {
    final base =
        element.node
            .getChildByName('base')
            ?.getChildByName('max')
            ?.primitiveValue;
    final max = base ?? element.max;
    return max == null ? null : max != '1';
  }

  /// HL7's JsonParser.describe.
  String _describe(Node node) => switch (node) {
    ArrayNode() => 'an Array',
    ObjectNode() => 'an Object',
    LiteralNode(value: null) => 'a Null',
    _ => 'a Primitive property',
  };

  Future<void> _element(
    ObjectNode owner,
    Definitions definitions,
    ElementNode element,
    String name,
    PropertyNode? valueProperty,
    PropertyNode? partner, {
    List<ElementNode>? itemDefinitions,
  }) async {
    final type = _typeOf(element, name, definitions);
    if (type == null) {
      if (_does(InstanceCheck.structure)) {
        _error(
          valueProperty ?? partner!,
          'Element type is missing for ${element.path}',
          definitions.url,
        );
      }
      return;
    }
    if (_does(InstanceCheck.structure)) {
      // HL7's JsonParser.parseChildPrimitive (and
      // parseChildPrimitiveInstance): a primitive whose value or `_`
      // partner has the wrong JSON shape is reported and not read at all.
      if (_isPrimitive(type)) {
        // parseChildPrimitive: a string value not in quotes, at the
        // owner, by its JSON name; it is still read.
        final value = valueProperty?.value;
        if (value is LiteralNode && value.unquoted) {
          _writing(
            _parserPath(owner),
            "The JSON property '${valueProperty!.key?.value}' has no quotes "
            "around the value of the property '${value.value}'",
            node: value,
          );
        }
        if (!_primitiveShaped(
          owner,
          element,
          definitions,
          valueProperty,
          partner,
        )) {
          return;
        }
      } else if (valueProperty != null) {
        _checkShape(owner, valueProperty, element, definitions, false);
        // parseChildComplex: a repeating element's array, its extra comma
        // at the element (its comments are the owner's: object).
        final value = valueProperty.value;
        if (_isList(element) == true && value is ArrayNode) {
          _extraArrayComma(
            value,
            '${_parserPath(owner)}.${valueProperty.key?.value}',
          );
        }
      }
    }
    // The positions of a primitive HL7's parser did not read: no element
    // of the instance, so nothing is checked on them, their constraints
    // included.
    var unread = const <int>{};
    if (_isPrimitive(type)) {
      final skipped = await _primitive(
        owner,
        definitions,
        element,
        type,
        valueProperty,
        partner,
      );
      if (skipped == null) return;
      unread = skipped;
    } else {
      if (partner != null && _does(InstanceCheck.structure)) {
        _parseError(
          partner,
          'Element not found in StructureDefinition',
          definitions.url,
        );
      }
      if (valueProperty != null) {
        await _complex(
          owner,
          definitions,
          element,
          type,
          valueProperty,
          itemDefinitions: itemDefinitions,
        );
      }
    }
    final model = this.model;
    if (itemDefinitions != null) {
      // Values in slices: each by its own definition, the slice's. Every
      // sliced primitive is a single value[x] or effective[x] (census of
      // ~/.fhir/packages, 2026-12-07: 48 of 11,844 sliced elements, all
      // max 1), checked with its `_name` part as one element.
      if (_isPrimitive(type)) {
        if (itemDefinitions.isNotEmpty) {
          await _invariants(
            definitions,
            itemDefinitions.first,
            valueProperty,
            partner,
          );
        }
        return;
      }
      final value = valueProperty?.value;
      final items =
          value is ArrayNode ? value.children : [if (value != null) value];
      for (var i = 0; i < items.length && i < itemDefinitions.length; i++) {
        final definition = itemDefinitions[i];
        if (_does(InstanceCheck.invariants) &&
            model != null &&
            definition.constraints.isNotEmpty) {
          await validateInvariants(
            model: model,
            url: definitions.url,
            node: items[i],
            element: definition,
            results: results,
            resourceCache: cache,
            engine: _engine,
            root: root,
            elements: definitions.elements,
          );
        }
      }
      return;
    }
    await _invariants(
      definitions,
      element,
      valueProperty,
      _isPrimitive(type) ? partner : null,
      skip: unread,
    );
  }

  /// The constraints of [element] on its value, and, for a primitive, its
  /// `_name` part ([partner]): HL7's JsonParser joins the two into one
  /// element, and InstanceValidator (hapifhir/org.hl7.fhir.core 89a4df6d)
  /// runs checkInvariants on every element it walks, one with only a
  /// `_name` part included.
  Future<void> _invariants(
    Definitions definitions,
    ElementNode element,
    PropertyNode? valueProperty,
    PropertyNode? partner, {
    Set<int> skip = const {},
  }) async {
    final model = this.model;
    final node = valueProperty ?? partner;
    if (!_does(InstanceCheck.invariants) ||
        model == null ||
        node == null ||
        element.constraints.isEmpty) {
      return;
    }
    Future<void> check(_Walker walker) => validateInvariants(
      model: model,
      url: definitions.url,
      node: node,
      element: element,
      results: walker.results,
      resourceCache: cache,
      engine: _engine,
      root: root,
      elements: definitions.elements,
      partner: partner,
      skip: skip,
    );
    if (partner == null) {
      await check(this);
      return;
    }
    // A value given by its `_name` part alone is reported where the
    // element is (HL7's joined element: `Patient.birthDate`, not
    // `Patient._birthDate`).
    final partnerPath = partner.path;
    final name = partner.key!.value.substring(1);
    final prefix = partnerPath.substring(0, partnerPath.lastIndexOf('.') + 1);
    await _asElement(
      partnerPath,
      '$prefix${_tail(element.path)}',
      '$prefix$name',
      check,
    );
  }

  // ---------------------------------------------------------------------
  // Primitives
  // ---------------------------------------------------------------------

  /// A primitive element: its value (one, or an array) and its `_name`
  /// partner, which holds the value's id and extensions. R4B json.html
  /// 2.6.2.3 (read 2026-12-06): "In the case where the primitive element
  /// may repeat, it is represented in two arrays. JSON null values are used
  /// to fill out both arrays so that the id and/or extension are aligned
  /// with the matching value in the first array"; "when one of the
  /// repeating elements has no value, it is represented in the first array
  /// using a null."
  /// The positions not read (HL7's parser made no element of them), or
  /// null when none was.
  Future<Set<int>?> _primitive(
    ObjectNode owner,
    Definitions definitions,
    ElementNode element,
    String type,
    PropertyNode? valueProperty,
    PropertyNode? partner,
  ) async {
    final structure = _does(InstanceCheck.structure);
    final value = valueProperty?.value;
    final partnerValue = partner?.value;
    final (:count, :inArray, :unread) = _positions(
      _isList(element),
      value,
      partnerValue,
    );
    Node? at(Node? n, int i) => _at(n, i);
    // HL7 names the element and its path (npath), whichever part is
    // wrong, and reports where the value's property is.
    final anchor = (valueProperty ?? partner)!;
    final jsonName = switch (anchor.key?.value) {
      final String k when k.startsWith('_') => k.substring(1),
      final String k => k,
      _ => '',
    };
    // HL7's npath is path + "." + property.getName(): the definition's
    // name, `value[x]` for a choice (JsonParser.parseChildPrimitive). The
    // validator's paths keep the JSON name.
    final prefix = anchor.path.substring(0, anchor.path.lastIndexOf('.') + 1);
    final npath = '$prefix${_tail(element.path)}';
    // The same by HL7's parser's path for the owner, a choice above it
    // named `x[x]`: where the problems in how the JSON is written go.
    final writtenPrefix = '${_parserPath(owner)}.';
    final written = structure;
    final writtenNpath = '$writtenPrefix${_tail(element.path)}';
    if (written && inArray) {
      _extraArrayComma(value, writtenNpath);
      _extraArrayComma(partnerValue, writtenNpath);
    }
    if (structure) {
      for (final MapEntry(key: i, value: why) in unread.entries) {
        switch (why) {
          case (_Unread.notSimple, final Node m):
            // An array where one value belongs was reported by
            // _checkShape.
            if (m is ArrayNode && value is! ArrayNode) continue;
            _parseErrorAt(
              anchor,
              npath,
              'This property must be a simple value, not ${_describe(m)} '
              '($jsonName at $npath)',
              definitions.url,
            );
          case (_Unread.partnerNotObject, final Node f):
            _parseErrorAt(
              anchor,
              npath,
              'This property must be an object, not ${_describe(f)} '
              '($jsonName at $npath)',
              definitions.url,
            );
          case (_Unread.unquoted, final Node m):
            // parseChildPrimitive: an item not in quotes, at its own
            // position, and not read.
            if (written) {
              _writing(
                '$writtenPrefix$jsonName[$i]',
                "The JSON property 'item' has no quotes around the value of "
                    "the property '${(m as LiteralNode).value}'",
                node: m,
              );
            }
          case (_Unread.empty, _):
            // HL7's JSON_PROPERTY_INVALID_ARRAY ("The JSON array for
            // ''{0}'' is invalid at index {1} - ...", Messages.properties),
            // which parseChildPrimitive formats with the index alone: HL7
            // prints the index as {0} and leaves {1} as written
            // (fhir-test-cases patient-hs-1 expects exactly that).
            _parseErrorAt(
              anchor,
              npath,
              "The JSON array for '$i' is invalid at index {1} - must have "
              'at least one valid value',
              null,
            );
        }
      }
    }
    final partners = <Node?>[
      for (var i = 0; i < count; i++)
        if (unread.containsKey(i))
          null
        else if (inArray)
          at(partnerValue, i)
        else
          partnerValue,
    ];
    bool hasPartner(int index) =>
        index < partners.length &&
        partners[index] is ObjectNode &&
        (partners[index]! as ObjectNode).children.isNotEmpty;

    final items = <(int, Node)>[
      for (var i = 0; i < count; i++)
        if (!unread.containsKey(i) && (inArray ? at(value, i) : value) != null)
          (i, (inArray ? at(value, i) : value)!),
    ];
    // parseChildPrimitiveInstance: the comments each value read was given,
    // at npath (a partner's, by its object's walk).
    if (written) {
      for (final (_, item) in items) {
        _comments(item, writtenNpath);
      }
    }
    for (final (index, item) in items) {
      if (item is! LiteralNode) continue;
      await _checkLiteral(
        definitions,
        element,
        type,
        item,
        value:
            structure ? await _asJsonTypeOf(element, type, item) : item.value,
        hasPartner: hasPartner(index),
      );
      await _noteReference(owner, element, type, item.value);
    }
    // fixed[x] and pattern[x] on each value, with the id and extensions its
    // partner carries; a value given by its partner alone is still there.
    if (structure) {
      final values =
          value is ArrayNode ? value.children : [if (value != null) value];
      for (var i = 0; i < count; i++) {
        if (unread.containsKey(i)) continue;
        final item = i < values.length ? values[i] : null;
        final partnerItem = hasPartner(i) ? partners[i] : null;
        final noValue =
            item == null || (item is LiteralNode && item.value == null);
        if (item is! LiteralNode? || (noValue && partnerItem == null)) {
          continue;
        }
        await _checkFixed(definitions, element, item, partner: partnerItem);
      }
    }

    // The id and extensions of each value, checked as the primitive type's
    // own definition gives them. A FHIRPath system type (Resource.id,
    // Element.id, Extension.url) is the FHIR primitive its
    // structuredefinition-fhir-type extension names, as HL7's JsonParser
    // reads it (Resource.id: `id`), else the primitive of the same name.
    final fhirType = _fhirTypeOf(element, type);
    final typeDefinitions =
        partners.any((p) => p is ObjectNode)
            ? await definitionsOf(fhirType)
            : null;
    final partnerPath =
        '${anchor.path.substring(0, anchor.path.lastIndexOf('.') + 1)}'
        '_$jsonName';
    for (final p in partners) {
      if (p is ObjectNode && typeDefinitions != null) {
        await _asElement(
          partnerPath,
          npath,
          '$prefix$jsonName',
          (walker) => walker.object(p, typeDefinitions, fhirType),
        );
      }
    }
    return unread.length < count ? unread.keys.toSet() : null;
  }

  /// Runs [walk] over a primitive's `_name` partner ([partnerPath]) and
  /// reports what it finds where the element is: HL7's JsonParser joins
  /// `name` and `_name` into one element. Its parser reports at [npath]
  /// (the definition's name, `value[x]` for a choice) with no index
  /// (parseChildPrimitiveInstance passes npath to checkObject and
  /// parseChildren); its validator at the element's path by its JSON name
  /// ([elementPath]), with the index (`given[1]`). Paths written in the
  /// messages move the same way.
  Future<void> _asElement(
    String partnerPath,
    String npath,
    String elementPath,
    Future<void> Function(_Walker walker) walk,
  ) async {
    final checked = ValidationResults();
    final parsed = ValidationResults();
    final walker =
        _Walker(
            model,
            cache,
            root,
            checked,
            checks,
            allowExamples: allowExamples,
            allowComments: allowComments,
            containedPolicy: containedPolicy,
            parsedTo: parsed,
          )
          .._reportsWriting = _reportsWriting
          .._types.addAll(_types)
          .._extensionDefinitions.addAll(_extensionDefinitions)
          .._valueSets.addAll(_valueSets)
          .._sliceTests = _sliceTests
          .._engines = _engines
          .._extensionOf = _extensionOf
          .._isExtension = _isExtension
          .._logical = _logical
          .._parentOf = _parentOf
          .._elementOf = _elementOf
          .._definedBy = _definedBy
          .._walkedAgainst = _walkedAgainst
          .._resources = _resources
          .._unknownType = _unknownType
          .._internalRefs = _internalRefs
          .._refsInto = _refsInto
          .._skip.addAll(_skip);
    await walk(walker);
    final at = RegExp('${RegExp.escape(partnerPath)}(\\[\\d+\\])?(?![\\w\\[])');
    String moved(String text, {required bool index}) => text.replaceAllMapped(
      at,
      (m) => index ? '$elementPath${m[1] ?? ''}' : npath,
    );

    void add(ValidationResults to, ValidationResults from, bool index) {
      for (final d in from.results) {
        final path = moved(d.path, index: index);
        final text = moved(d.diagnostics, index: index);
        if (!to.results.any((e) => e.path == path && e.diagnostics == text)) {
          to.results.add(
            ValidationDiagnostics(
              path,
              text,
              d.severity,
              line: d.line,
              column: d.column,
            ),
          );
        }
      }
      for (final d in from.missingResults) {
        final path = moved(d.path, index: index);
        final text = moved(d.diagnostics, index: index);
        if (!to.missingResults.any(
          (e) => e.path == path && e.diagnostics == text,
        )) {
          to.missingResults.add(
            ValidationDiagnostics(
              path,
              text,
              d.severity,
              line: d.line,
              column: d.column,
            ),
          );
        }
      }
    }

    add(_parsedTo ?? results, parsed, false);
    add(results, checked, true);
  }

  /// HL7's JsonParser.parseChildPrimitiveInstance, for each value of a
  /// primitive (one, or each position of the arrays): a value that is not
  /// a JSON boolean, number or string is not read
  /// (THIS_PROPERTY_MUST_BE_AN_SIMPLE_VALUE_NOT_), else a partner that is
  /// not an object (THIS_PROPERTY_MUST_BE_AN_OBJECT_NOT_); in an array a
  /// place with neither a value nor a partner is no value
  /// (JSON_PROPERTY_INVALID_ARRAY). A null in an array only holds a place
  /// (arrI), for a partner's id or extensions.
  static ({int count, bool inArray, Map<int, (_Unread, Node?)> unread})
  _positions(bool? list, Node? value, Node? partnerValue) {
    // A repeating element's are its arrays' positions (parseChildPrimitive's
    // isJsonList branch); a single value is one, whatever its JSON. A
    // definition that does not say goes by the JSON.
    final inArray = list ?? (value is ArrayNode || partnerValue is ArrayNode);
    final count = switch ((value, partnerValue)) {
      _ when !inArray => 1,
      (ArrayNode(:final children), ArrayNode(children: final other)) =>
        children.length > other.length ? children.length : other.length,
      (ArrayNode(:final children), _) => children.length,
      (_, ArrayNode(:final children)) => children.length,
      _ => 1,
    };
    final unread = <int, (_Unread, Node?)>{};
    for (var i = 0; i < count; i++) {
      final m = inArray ? _at(value, i) : value;
      final f = inArray ? _at(partnerValue, i) : partnerValue;
      if (inArray && m is LiteralNode && m.unquoted) {
        // HL7's parseChildPrimitive reports an item not in quotes
        // (JSON_PROPERTY_VALUE_NO_QUOTES) in place of reading it.
        unread[i] = (_Unread.unquoted, m);
      } else if (m != null && !(m is LiteralNode && m.value != null)) {
        unread[i] = (_Unread.notSimple, m);
      } else if (f != null && f is! ObjectNode) {
        unread[i] = (_Unread.partnerNotObject, f);
      } else if (inArray && m == null && f == null) {
        unread[i] = (_Unread.empty, null);
      }
    }
    return (count: count, inArray: inArray, unread: unread);
  }

  /// Position [i] of an array (a JSON null holds a place and is no value),
  /// or a single value at position 0.
  static Node? _at(Node? n, int i) => switch (n) {
    ArrayNode(:final children) =>
      i < children.length &&
              !(children[i] is LiteralNode &&
                  (children[i] as LiteralNode).value == null)
          ? children[i]
          : null,
    _ => i == 0 ? n : null,
  };

  /// [node]'s value, after checking its JSON type against the primitive's
  /// as HL7's JsonParser does under policy EVERYTHING (org.hl7.fhir.r5
  /// elementmodel.JsonParser, parseChildPrimitiveInstance): a boolean is a
  /// JSON boolean (ERROR_PARSING_JSON_THE_PRIMITIVE_VALUE_MUST_BE_A_BOOLEAN),
  /// integer, unsignedInt, positiveInt and decimal a JSON number (_NUMBER),
  /// any other a JSON string (_STRING). HL7 then takes the value as its
  /// text (p.asString()) and checks that; so is it here, read back as the
  /// type the primitive wants when the text is that type's own form (the
  /// regex on its definition's `value`, as `integer.value` gives it), and
  /// kept as text otherwise, so the checks on the value report it.
  Future<Object?> _asJsonTypeOf(
    ElementNode element,
    String type,
    LiteralNode node,
  ) async {
    final value = node.value;
    final fhirType = _fhirTypeOf(element, type);
    final String? wanted;
    if (fhirType == 'boolean') {
      wanted = value is bool ? null : 'boolean';
    } else if (const {
      'integer',
      'unsignedInt',
      'positiveInt',
      'decimal',
    }.contains(fhirType)) {
      wanted = value is num ? null : 'number';
    } else {
      wanted = value is String ? null : 'string';
    }
    if (wanted == null) return value;
    _parseError(
      node,
      'Error parsing JSON: the primitive value must be a $wanted',
      null,
    );
    final text = value is String ? value : node.raw ?? '$value';
    return switch (wanted) {
      'boolean' => switch (text) {
        'true' => true,
        'false' => false,
        _ => text,
      },
      'number' => await _numberIn(fhirType, text) ?? text,
      _ => text,
    };
  }

  /// [text] as a number when it is [fhirType]'s own form: the regex on
  /// the type's `value` element. Dart's num.tryParse also takes " 5",
  /// "+5" and "0x10", which the type does not.
  Future<num?> _numberIn(String fhirType, String text) async {
    final definitions = await definitionsOf(fhirType);
    final valueElement = definitions?.elements['$fhirType.value'];
    final regex =
        (valueElement == null ? null : _regexOf(valueElement, null)) ??
        _numberRegexes[fhirType];
    if (regex == null || !_fullMatch(regex, text)) return null;
    return num.tryParse(text);
  }

  Future<void> _checkLiteral(
    Definitions definitions,
    ElementNode element,
    String type,
    LiteralNode node, {
    required Object? value,
    bool hasPartner = false,
  }) async {
    final primitive = _primitiveName(type);
    if (value is String && value.runes.every(_isJavaWhitespace)) {
      // HL7's checkPrimitive on a blank value (isBlank): an empty one is
      // an error (TYPE_SPECIFIC_CHECKS_DT_PRIMITIVE_NOTEMPTY), one of only
      // whitespace a hint (_WS_OTHER, JSON being neither XML nor RDF),
      // either allowed when the value has an id or extensions; a required
      // binding wants a code (Terminology_TX_Code_ValueSet_MISSING). Then
      // it checks nothing else of the value.
      if (_does(InstanceCheck.structure) && !hasPartner) {
        if (value.isEmpty) {
          results.addResult(node, 'value cannot be empty', Severity.error);
        } else {
          results.addResult(
            node,
            'This value contains only whitespace. Handling whitespace is '
            'tricky if this resource is represented in XML/RDF due to '
            'schema rules about whitespace, so this is not an error, but it '
            'is not recommended if it can be avoided',
            Severity.information,
          );
        }
      }
      if (_does(InstanceCheck.bindings) &&
          element.binding?.strength == 'required') {
        results.addResult(
          node,
          'No code provided, and a code is required from the value set',
          Severity.error,
        );
      }
      return;
    }
    if (_does(InstanceCheck.structure)) {
      if (primitive == 'boolean' && value is! bool) {
        // HL7's checkPrimitive: TYPE_SPECIFIC_CHECKS_DT_BOOLEAN_VALUE on
        // the value's text; the rule failing, the type's regex is not
        // checked (`ok && ...`), and nothing else applies to a boolean.
        results.addResult(
          node,
          "Boolean values must be 'true' or 'false'",
          Severity.error,
        );
        return;
      }
      if (model?.isValidPrimitive(primitive, value) == false) {
        results.addResult(
          node,
          'Invalid value for primitive type: $type',
          Severity.error,
        );
      }
      await _checkRegex(element, type, primitive, value, node);
      _checkRange(definitions.url, primitive, element, value, node);
      _checkLength(element, _fhirTypeOf(element, type), value, node);
    }
    if (_does(InstanceCheck.bindings)) {
      await _bindPrimitive(definitions, element, primitive, value, node);
    }
  }

  /// The regular expression a value of [type] must match: on the element's
  /// own type (Resource.id), or on the `value` of the type's definition
  /// (StructureDefinition-date.json, `date.value`). HL7's InstanceValidator
  /// checks it (Type_Specific_Checks_DT_Primitive_Regex, "Element value
  /// '{0}' does not meet regex '{1}'").
  Future<void> _checkRegex(
    ElementNode element,
    String type,
    String primitive,
    Object? value,
    LiteralNode node,
  ) async {
    if (value is! String) return;
    // HL7's InstanceValidator.checkPrimitive skips the type's regex for
    // base64Binary and markdown (ID_EXEMPT_LIST; id is checked by its own
    // rule here). The base64Binary regex, `(\s*([0-9a-zA-Z\+\=]){4}\s*)+`,
    // recursed once per four characters in Dart and overflowed the stack on
    // a 4.6 MB value (R4B example library-fhir-model-definition).
    if (primitive == 'base64Binary') {
      _checkBase64(value, node);
      return;
    }
    if (primitive == 'markdown') return;
    var regex = _regexOf(element, type);
    if (regex == null && !type.contains('/')) {
      final definitions = await definitionsOf(type);
      final valueElement = definitions?.elements['$type.value'];
      if (valueElement != null) {
        regex = _regexOf(valueElement, null);
      }
    }
    // The published date types: their own message, and their own regex
    // when the type's definition is not in the cache.
    final dateRegex = _dateRegexes[primitive];
    if (dateRegex != null) {
      if (!_fullMatch(regex ?? dateRegex, value)) {
        results.addResult(
          node,
          'Value "$value" is not a valid $primitive format.',
          Severity.error,
        );
      }
      return;
    }
    if (regex != null && !_fullMatch(regex, value)) {
      results.addResult(
        node,
        "Element value '$value' does not meet regex '$regex'",
        Severity.error,
      );
    }
  }

  /// HL7's checks on base64Binary (InstanceValidator.checkPrimitive with
  /// Base64Util, hapifhir/org.hl7.fhir.core master): the letters, digits,
  /// `+`, `/` and `=` must come in fours, whitespace aside
  /// (Type_Specific_Checks_DT_Base64_Valid, an error), and whitespace is a
  /// warning before R5 (TYPE_SPECIFIC_CHECKS_DT_BASE64_NO_WS_WARNING).
  void _checkBase64(String value, LiteralNode node) {
    var count = 0;
    var whitespace = false;
    for (final rune in value.runes) {
      if (_isHl7Whitespace(rune)) {
        whitespace = true;
      } else if (_isLetterOrDigit(rune) ||
          rune == 0x2F ||
          rune == 0x3D ||
          rune == 0x2B) {
        count++;
      }
    }
    if (count > 0 && count % 4 != 0) {
      final shown = value.length < 100 ? value : '(snip)';
      results.addResult(
        node,
        "The value '$shown' is not a valid Base64 value",
        Severity.error,
      );
    } else if (whitespace) {
      results.addResult(
        node,
        'Base64 encoded values SHOULD not contain any whitespace (per RFC '
        '4648). Note that non-validating readers are encouraged to accept '
        'whitespace anyway',
        Severity.warning,
      );
    }
  }

  /// The `regex` extension on [element]'s type [type] (any type when null).
  String? _regexOf(ElementNode element, String? type) {
    for (final t in element.types) {
      if (type != null && t.code != type) continue;
      for (final extension in t.node.getChildrenByName('extension')) {
        if (extension.getChildByName('url')?.primitiveValue == _regexUrl) {
          return extension.getChildByName('value')?.primitiveValue;
        }
      }
    }
    return null;
  }

  /// ElementDefinition.fixed[x] and pattern[x], read 2026-12-09 in
  /// StructureDefinition-ElementDefinition.json, hl7.fhir.r4b.core#4.3.0:
  /// fixed, "Specifies a value that SHALL be exactly the value  for this
  /// element in the instance"; pattern, "Specifies a value that the value in
  /// the instance SHALL follow - that is, any value in the pattern must be
  /// found in the instance". Checked as HL7's
  /// InstanceValidator.checkFixedValue checks them ([FixedValues]), on
  /// primitive values and complex ones alike.
  Future<void> _checkFixed(
    Definitions definitions,
    ElementNode element,
    Node? node, {
    Node? partner,
  }) async {
    for (final (name, pattern) in const [('fixed', false), ('pattern', true)]) {
      final required = element.node.getChildByName(name);
      if (required == null) continue;
      final url = definitions.url ?? '';
      FixedValues(
        (n, m) => results.addResult(n, m, Severity.error),
        repeating: await _repeatingIn(required),
      ).check(
        node,
        required,
        partner: partner,
        fixedPartner: _fixedPartnerOf(element, name),
        fixedSource: url,
        propName:
            element.node.getChildByName('sliceName')?.primitiveValue ?? name,
        pattern: pattern,
        context: '$url#${idOf(element)}',
      );
    }
  }

  /// The repeating elements (`CodeableConcept.coding`) of the types inside
  /// a typed fixed value, from their definitions' max. A JSON value shows
  /// its lists itself, so it needs none.
  Future<Set<String>> _repeatingIn(FhirNode fixed) async {
    final found = <String>{};
    final seen = <String>{};
    Future<void> visit(FhirNode node) async {
      if (node is JsonNode || node.isPrimitive) return;
      final type = node.fhirType;
      if (seen.add(type)) {
        final typeDefinitions = await definitionsOf(type);
        for (final e in typeDefinitions?.elements.values ?? <ElementNode>[]) {
          final path = e.path;
          if (path.startsWith('$type.') &&
              !path.substring(type.length + 1).contains('.') &&
              e.max != null &&
              e.max != '1' &&
              e.max != '0') {
            final child = path.substring(type.length + 1);
            found.add('$type.${child.replaceFirst('[x]', '')}');
          }
        }
      }
      for (final name in node.listChildrenNames()) {
        for (final child in node.getChildrenByName(name)) {
          await visit(child);
        }
      }
    }

    await visit(fixed);
    return found;
  }

  /// The `_fixedCode` (or `_patternCode`) object that carries a primitive
  /// fixed or pattern value's id and extensions.
  FhirNode? _fixedPartnerOf(ElementNode element, String name) {
    final partner = element.node.getChildByName('_$name');
    return partner == null || partner.isPrimitive ? null : partner;
  }

  /// ElementDefinition.maxLength, as HL7's InstanceValidator.checkPrimitive
  /// applies it (hapifhir/org.hl7.fhir.core 89a4df6d): to string, uri,
  /// oid, uuid, url, canonical, dateTime, date and code values, none when
  /// it is 0, counting UTF-16 code units (Java String.length), message
  /// Type_Specific_Checks_DT_Primitive_Length, "value is longer than
  /// permitted maximum length of {0}". A string over 1 MB is
  /// Type_Specific_Checks_DT_String_Length instead ("value is longer than
  /// permitted maximum length of 1 MB (1048576 bytes)"), and an empty one
  /// is left to the empty-value rule.
  void _checkLength(
    ElementNode element,
    String fhirType,
    Object? value,
    LiteralNode node,
  ) {
    if (value is! String) return;
    if (fhirType.toLowerCase() == 'string') {
      if (value.isEmpty) return;
      if (value.length > _maxStringLength) {
        results.addResult(
          node,
          'value is longer than permitted maximum length of 1 MB '
          '(1048576 bytes)',
          Severity.error,
        );
        return;
      }
    } else if (!_lengthChecked.contains(fhirType)) {
      return;
    }
    final max = int.tryParse(
      element.node.getChildByName('maxLength')?.primitiveValue ?? '',
    );
    if (max == null || max == 0 || value.length <= max) return;
    results.addResult(
      node,
      'value is longer than permitted maximum length of $max',
      Severity.error,
    );
  }

  static const _maxStringLength = 1048576;
  static const _lengthChecked = {
    'uri',
    'oid',
    'uuid',
    'url',
    'canonical',
    'dateTime',
    'date',
    'code',
  };

  void _checkRange(
    String? url,
    String primitive,
    ElementNode element,
    Object? value,
    LiteralNode node,
  ) {
    if (!isComparablePrimitive(primitive) || value == null) return;
    final min = element.minValue;
    if (min != null && _compareValues(value, min) < 0) {
      results.addResult(
        node,
        withUrlIfExists(
          'Value "$value" is less than the minimum allowed value: $min',
          url,
        ),
        Severity.error,
      );
    }
    final max = element.maxValue;
    if (max != null && _compareValues(value, max) > 0) {
      results.addResult(
        node,
        withUrlIfExists(
          'Value "$value" is greater than the maximum allowed value: $max',
          url,
        ),
        Severity.error,
      );
    }
  }

  // ---------------------------------------------------------------------
  // Complex values
  // ---------------------------------------------------------------------

  Future<void> _complex(
    ObjectNode owner,
    Definitions definitions,
    ElementNode sliced,
    String type,
    PropertyNode property, {
    List<ElementNode>? itemDefinitions,
  }) async {
    final value = property.value;
    final items =
        value is ArrayNode ? value.children : [if (value != null) value];
    for (var index = 0; index < items.length; index++) {
      final item = items[index];
      // The slice a value is in, or the element itself.
      final element =
          itemDefinitions != null && index < itemDefinitions.length
              ? itemDefinitions[index]
              : sliced;
      if (item is! ObjectNode) {
        if (_does(InstanceCheck.structure) ||
            (type == 'Extension' && _does(InstanceCheck.extensions))) {
          // HL7's JsonParser (This_property_must_be_an_object_not_, with
          // its describe() of the JSON found).
          _parseError(
            item,
            'This property must be an object, not ${_describe(item)} '
            '(${property.key?.value} at ${owner.path})',
            definitions.url,
          );
        }
        continue;
      }
      if (_does(InstanceCheck.structure)) {
        await _checkFixed(definitions, element, item);
      }
      final reference = element.contentReference;
      if (reference != null) {
        // R4B: "#Questionnaire.item"; a canonical URL before the # in R5.
        await object(
          item,
          definitions,
          reference.substring(reference.indexOf('#') + 1),
        );
      } else if (type != 'Extension' &&
          !_isResourceType(type) &&
          definitions.childrenOfElement(element).isNotEmpty) {
        // A structure these definitions spell out: a BackboneElement or
        // Element defined inline, or a data type a profile constrains
        // inside (HL7's getChildMap; its type's definitions only when
        // there are none, getActualTypeChildren).
        // A choice the definitions leave open: the value's own type adds
        // the children they do not spell out (HL7 mergeChildLists).
        final typeDefinitions =
            element.types.length > 1 ? await definitionsOf(type) : null;
        await object(
          item,
          definitions,
          idOf(element),
          element: element,
          // HL7 checks the merged list against the profile, and says so
          // in its messages (validateElement).
          typeChildren:
              typeDefinitions == null
                  ? null
                  : (typeDefinitions.reportedAs(definitions.url), type),
        );
        if (type != 'BackboneElement' && type != 'Element') {
          // A profile on the type holds here too: HL7 checks the value
          // against it, then the children the profile spells out.
          final profiles = _typeProfiles(element, type);
          if (profiles.isNotEmpty) {
            await _againstTypeProfiles(owner, item, profiles, definitions.url);
          } else {
            final typeDefinitions = await definitionsOf(type);
            if (typeDefinitions != null) {
              await rootConstraints(item, typeDefinitions, type);
            }
          }
        }
      } else if (_isResourceType(type)) {
        final held = await _contains(item, element, definitions);
        // A profile that spells out children of the element holding the
        // resource (Patient.contained.name) checks them too: HL7's
        // checkChildByDefinition, after validateContains, calls
        // validateElement with the parent profile and this element
        // (forContained), whose children are the profile's (getChildMap).
        // The JSON was read once, by the resource's own type: what it
        // found is not reported again, and a child the profile does not
        // list is no error (measured with validator_cli 7.0.10: min and
        // max of Patient.contained.name/gender reported, Practitioner's
        // other elements silent; fixed and pattern values, maxLength and
        // minValue checked). HL7 runs it when the last profile the type
        // names is found (checkChildByDefinition leaves p as the last one's
        // lookup): measured, a missing last profile gives only "Unknown
        // profile", a missing first one does not stop it.
        if (definitions.childrenOfElement(element).isNotEmpty &&
            await _lastTypeProfileFound(element, held)) {
          // HL7 walks it in a context for the held resource (forContained,
          // forEntry), whose internal references are the resource's.
          await (_againstParentDefinitions()
                .._refsInto = _internalRefs[item] ??= <String>{})
              .object(item, definitions, idOf(element), element: element);
        }
      } else {
        // An extension is checked against the definition its url names,
        // HL7's checkExtension: "is the content of the extension valid?"
        // (validateElement against the extension's own definition).
        final own =
            type == 'Extension' && _does(InstanceCheck.extensions)
                ? await _extension(
                  owner,
                  item,
                  isModifier: property.key?.value == 'modifierExtension',
                )
                : null;
        // A profile on the type (Observation.referenceRange.low:
        // SimpleQuantity) is what the value is checked against, in place
        // of its type, as HL7's checkChildByDefinition does.
        final profiles =
            own == null ? _typeProfiles(element, type) : const <String>[];
        final typeDefinitions =
            profiles.isNotEmpty ? null : own ?? await definitionsOf(type);
        if (profiles.isNotEmpty) {
          await _againstTypeProfiles(owner, item, profiles, definitions.url);
        } else if (typeDefinitions == null) {
          if (_does(InstanceCheck.structure)) {
            _error(
              property,
              'No StructureDefinition or Profile found for Element type $type',
              definitions.url,
            );
          }
          continue;
        } else if (own != null && !_does(InstanceCheck.structure)) {
          final walker = _withChecks({
            ...checks,
            InstanceCheck.structure,
            InstanceCheck.cardinality,
          });
          await walker.object(item, own, type);
          await walker.rootConstraints(item, own, type);
          continue;
        } else {
          await object(item, typeDefinitions, type);
          await rootConstraints(item, typeDefinitions, type);
        }
      }
      if (_does(InstanceCheck.bindings)) {
        await _bindCoded(definitions, element, type, item);
      }
    }
    if (type == 'Extension' && _does(InstanceCheck.extensions)) {
      _extensionMaximum(owner, property, items);
    }
  }

  /// Each extension in [items], the values of [owner]'s `extension` or
  /// `modifierExtension` [property], used no more often than its own
  /// definition's root element allows. R4B defining-extensions.html
  /// 2.5.1.3 (read 2026-12-16): "The cardinality constraints asserted by
  /// the extension definition itself apply to any contexts where the
  /// extension is used", and "If the Extension maximum cardinality is 1,
  /// then the extension is only allowed once on any element on which it
  /// appears". The minimum binds only where a profile uses the extension;
  /// the maximum holds wherever it appears. HL7's validator (7.0.2 and
  /// 7.0.10) does not check it (fhir-fli/fhir_validation#35); the message
  /// is its Validation_VAL_Profile_Maximum. Only extensions whose
  /// definition was found ([_extension]) are counted, by url without its
  /// version. A profile slice that also limits the extension says so in
  /// its own words ([_sliceCardinality]); both rules are broken, and both
  /// are reported.
  void _extensionMaximum(
    ObjectNode owner,
    PropertyNode property,
    List<Node> items,
  ) {
    final counts = <String, (int, Definitions)>{};
    for (final item in items) {
      if (item is! ObjectNode) continue;
      final definitions = _extensionOf[item];
      final url = _property(item, 'url');
      if (definitions == null || url is! String) continue;
      final bare = url.contains('|') ? url.substring(0, url.indexOf('|')) : url;
      final (count, _) = counts[bare] ?? (0, definitions);
      counts[bare] = (count + 1, definitions);
    }
    counts.forEach((url, entry) {
      final (count, definitions) = entry;
      final max = definitions.elements['Extension']?.max;
      final limit = max == null || max == '*' ? null : int.tryParse(max);
      if (limit != null && count > limit) {
        _error(
          owner,
          '${owner.path}.${property.key?.value}:$url: max allowed = $limit, '
          'but found $count (from ${definitions.url ?? url})',
          null,
        );
      }
    });
  }

  /// Resource [item], held in [element] (contained, a Bundle entry, a
  /// parameter), checked as HL7's checkChildByDefinition and
  /// validateContains check it (InstanceValidator.java, org.hl7.fhir.core
  /// 7.0.2): its type against the types [element] allows, then the
  /// resource against the profiles its type names, or its own definition.
  /// Returns the type it is read as.
  Future<String> _contains(
    ObjectNode item,
    ElementNode element,
    Definitions definitions,
  ) async {
    final held = _Held.of(element);
    final types = element.types;
    // Element.getType() and fhirType() of a resource with no resourceType
    // give Resource: measured with validator_cli 7.0.2, which reports such
    // an entry of a Practitioner-or-PractitionerRole element as of type
    // Resource.
    final name = switch (_property(item, 'resourceType')) {
      final String t => t,
      _ => 'Resource',
    };
    final structure = _does(InstanceCheck.structure);
    // checkChildByDefinition, one type: a value not of that type, unless it
    // is abstract (EXTENSION_PROF_TYPE, Messages.properties).
    if (structure &&
        types.length == 1 &&
        types.single.code != name &&
        !await _isAbstract(types.single.code)) {
      results.addResult(
        item,
        "The Profile '${definitions.url}' definition allows for the type "
        '${types.single.code} but found type $name',
        Severity.error,
      );
    }
    await _containsValid(item, types, name, held);
    // checkChildByDefinition, after validateContains: the profiles the one
    // type names. One that cannot be found is reported again at the
    // element (VALIDATION_VAL_UNKNOWN_PROFILE); several are each checked,
    // one of them must hold (VALIDATION_VAL_PROFILE_NOMATCH,
    // MULTIPLEMATCHES). HL7's rule messages here carry no profile url.
    final profiles =
        types.length == 1 ? types.single.profiles : const <String>[];
    if (structure &&
        profiles.length == 1 &&
        await definitionsAt(profiles.single) == null) {
      results.addResult(
        item,
        'Unknown profile ${profiles.single}',
        Severity.error,
      );
    } else if (structure && profiles.length > 1) {
      await _againstProfiles(item, profiles, null, isResource: true);
    }
    // checkChildByDefinition, more than one type: the type read is looked
    // up among them (getProfileForType; VALIDATION_VAL_NOTYPE).
    if (structure &&
        types.length > 1 &&
        !await _typeAmong(name, types.map((t) => t.code))) {
      results.addResult(item, 'Unknown type $name', Severity.error);
    }
    return name;
  }

  /// HL7's validateContains for [item] of type [name], held as [held] in an
  /// element of [types]: the policy (ignore, checkType, checkValid); the
  /// first type that is Resource or [name] (BUNDLE_BUNDLE_ENTRY_TYPE when
  /// none is); whether [name] fits it (isValidResourceType, else
  /// BUNDLE_BUNDLE_ENTRY_TYPE2 or TYPE3); then the resource checked against
  /// the type's one profile, its own definition, or one of several
  /// profiles. HL7's parser reads the resource whatever is checked.
  Future<void> _containsValid(
    ObjectNode item,
    List<ElementType> types,
    String name,
    _Held held,
  ) async {
    final structure = _does(InstanceCheck.structure);
    Future<void> readOnly() => resource(item, parseOnly: true, held: held);
    if (containedPolicy == ContainedPolicy.ignore) return readOnly();
    final typeFor = types.firstWhereOrNull(
      (t) => t.code == 'Resource' || t.code == name,
    );
    if (typeFor == null) {
      await readOnly();
      if (structure) {
        results.addResult(
          item,
          "The type '$name' is not valid - no resources allowed here "
          '(allowed = ${types.map((t) => t.code).join(', ')})',
          Severity.error,
        );
      }
      return;
    }
    if (!await _validResourceType(name, typeFor)) {
      await readOnly();
      if (!structure) return;
      final allowed = <String>[];
      for (final profile in typeFor.profiles) {
        final sd = await cache.getStructureDefinition(profile);
        final type = sd?.getChildByName('type')?.primitiveValue;
        if (type != null && !allowed.contains(type)) allowed.add(type);
      }
      // As HL7 formats them (Messages.properties): Bundle_BUNDLE_Entry_Type2
      // is given two of its three arguments, so its {2} is printed as it
      // stands; Type3 is plural on the count, its list a Java List's
      // toString.
      results.addResult(
        item,
        allowed.length == 1
            ? "The type '$name' is not valid - must be ${allowed.single} "
                '(allowed = {2})'
            : "The type '$name' is not valid - must be one of "
                '${allowed.length} types: [${allowed.join(', ')}]',
        Severity.error,
      );
      return;
    }
    if (containedPolicy != ContainedPolicy.checkValid) return readOnly();
    final profiles = typeFor.profiles;
    if (profiles.isEmpty) return resource(item, held: held);
    if (profiles.length == 1) {
      final sd = await cache.getStructureDefinition(profiles.single);
      if (sd != null) {
        return resource(item, structureDefinition: sd, held: held);
      }
      await readOnly();
      if (structure) {
        // Bundle_BUNDLE_Entry_NoProfile_EXPL (Messages.properties) names
        // its argument {0} twice, and HL7 passes the holder's name there.
        results.addResult(
          item,
          'Specified profile ${profiles.single} not found for '
          "${held.human} resource of type '${held.human}'",
          Severity.error,
        );
      }
      return;
    }
    // It has to conform to one of them: each is tried; what a profile
    // found is reported only when none holds.
    final good = <String>[];
    final bad = <String, ValidationResults>{};
    for (final profile in profiles) {
      final sd = await cache.getStructureDefinition(profile);
      if (sd == null) {
        if (structure) {
          // Bundle_BUNDLE_Entry_NoProfile_TYPE.
          results.addResult(
            item,
            "No profile found for ${held.human} resource of type '$profile'",
            Severity.error,
          );
        }
        continue;
      }
      final scratch = ValidationResults();
      await _scratch(
        scratch,
      ).resource(item, structureDefinition: sd, held: held);
      if (scratch.hasErrors) {
        bad[profile] = scratch;
      } else {
        good.add(profile);
      }
    }
    await readOnly();
    if (!structure) return;
    if (good.isEmpty) {
      results.addResult(
        item,
        'The ${held.human} resource did not match any of the allowed '
        'profiles (Type ${typeFor.code}: ${profiles.join(', ')})',
        Severity.error,
      );
      bad.forEach((profile, found) {
        // Errors in the order found; a missing element's go to
        // missingResults.
        final errors = [
          for (final r in [...found.results, ...found.missingResults])
            if (r.severity == Severity.error) r.diagnostics,
        ];
        // summariseErrors: joined with ", ", the last with " and ".
        final summary =
            errors.length < 2
                ? errors.join()
                : '${errors.sublist(0, errors.length - 1).join(', ')} and '
                    '${errors.last}';
        results.addResult(
          item,
          'The ${held.human} resource did not match the profile $profile '
          'because: $summary',
          Severity.information,
        );
      });
    } else if (good.length > 1) {
      results.addResult(
        item,
        'The ${held.human} resource matched more than one of the allowed '
        'profiles (${good.join(', ')})',
        Severity.information,
      );
    }
  }

  /// A walker that reports into [into], sharing what this one knows.
  _Walker _scratch(ValidationResults into) =>
      _Walker(
          model,
          cache,
          root,
          into,
          checks,
          allowExamples: allowExamples,
          allowComments: allowComments,
          containedPolicy: containedPolicy,
          parsedTo: ValidationResults(),
        )
        .._reportsWriting = false
        .._types.addAll(_types)
        .._extensionDefinitions.addAll(_extensionDefinitions)
        .._valueSets.addAll(_valueSets)
        .._sliceTests = _sliceTests
        .._engines = _engines
        .._logical = _logical
        .._parentOf = _parentOf
        .._elementOf = _elementOf
        .._definedBy = _definedBy
        .._internalRefs = _internalRefs
        .._walkedAgainst = _walkedAgainst
        .._unknownType = _unknownType
        .._resources = _resources;

  /// Whether the StructureDefinition of type [code] is abstract (HL7's
  /// isAbstractType).
  Future<bool> _isAbstract(String code) async =>
      (await cache.getStructureDefinition(
        typeCodeCanonical(code),
      ))?.getChildByName('abstract')?.primitiveValue ==
      'true';

  /// HL7's isValidResourceType: [name] fits [type] when it is Resource with
  /// no profile, is [name], or is Resource naming a profile whose url or
  /// type is that of [name] or a type it derives from.
  Future<bool> _validResourceType(String name, ElementType type) async {
    if (type.code == 'Resource' && type.profiles.isEmpty) return true;
    if (type.code == name) return true;
    if (type.code != 'Resource') return false;
    final profiled = [
      for (final p in type.profiles)
        if (await cache.getStructureDefinition(p) case final FhirNode sd) sd,
    ];
    var sdt = await cache.getStructureDefinition(typeCodeCanonical(name));
    final seen = <String>{};
    while (sdt != null) {
      final url = sdt.getChildByName('url')?.primitiveValue;
      final sdtType = sdt.getChildByName('type')?.primitiveValue;
      if (url == null || !seen.add(url)) break;
      for (final sd in profiled) {
        if (sd.getChildByName('url')?.primitiveValue == url) return true;
        if (sd.getChildByName('type')?.primitiveValue == sdtType) return true;
      }
      final base = sdt.getChildByName('baseDefinition')?.primitiveValue;
      sdt = base == null ? null : await cache.getStructureDefinition(base);
    }
    return false;
  }

  /// HL7's getProfileForType found something: [type] is the type of one of
  /// [codes] (with a snapshot), or derives from an abstract one of them.
  Future<bool> _typeAmong(String type, Iterable<String> codes) async {
    for (final code in codes) {
      final sd = await cache.getStructureDefinition(typeCodeCanonical(code));
      if (sd == null) continue;
      final url = sd.getChildByName('url')?.primitiveValue;
      final sdType = sd.getChildByName('type')?.primitiveValue;
      if ((sdType == type || url == type) &&
          sd.getChildByName('snapshot') != null) {
        return true;
      }
      if (sd.getChildByName('abstract')?.primitiveValue != 'true') continue;
      var tt = await cache.getStructureDefinition(typeCodeCanonical(type));
      final seen = <String>{};
      while (tt != null) {
        final base = tt.getChildByName('baseDefinition')?.primitiveValue;
        if (base == null || !seen.add(base)) break;
        if (base.split('|').first == url) return true;
        tt = await cache.getStructureDefinition(base);
      }
    }
    return false;
  }

  /// The profiles ElementDefinition.type gives for [type] on [element], as
  /// HL7's checkChildByDefinition gathers them: every profile of a single
  /// type; for a choice, the first profile of the type the value has,
  /// never a Reference's.
  List<String> _typeProfiles(ElementNode element, String type) {
    final types = element.types;
    if (types.length == 1) return types.single.profiles;
    for (final t in types) {
      if (t.code == type && t.code != 'Reference' && t.profiles.isNotEmpty) {
        return [t.profiles.first];
      }
    }
    return const [];
  }

  /// [item] checked against the [profiles] its type names, in place of
  /// its type: one, as its own definitions (Validation_VAL_Unknown_Profile
  /// when it cannot be found); several, [_againstProfiles].
  Future<void> _againstTypeProfiles(
    ObjectNode owner,
    ObjectNode item,
    List<String> profiles,
    String? url,
  ) async {
    if (profiles.length > 1) {
      if (_does(InstanceCheck.structure)) {
        await _againstProfiles(item, profiles, url);
      }
      return;
    }
    final profile = await definitionsAt(profiles.single);
    final first = profile == null ? null : rootOf(profile);
    if (profile == null || first == null) {
      if (_does(InstanceCheck.structure)) {
        // Validation_VAL_Unknown_Profile.
        _error(item, 'Unknown profile ${profiles.single}', url);
      }
      return;
    }
    if (!profile.hasSnapshot) {
      // HL7's SNAPSHOT_IS_EMPTY (Messages.properties), at the element
      // that holds the value (InstanceValidator checkChildByDefinition
      // reports it on stack, not the value's localStack)
      if (_does(InstanceCheck.structure)) {
        results.addResult(
          owner,
          "The snapshot for the profile '${profile.url}' is empty. This is "
          'usually due to a processing error logged elsewhere',
          Severity.error,
        );
      }
      return;
    }
    await object(item, profile, idOf(first));
    await rootConstraints(item, profile, idOf(first));
  }

  /// Whether the last profile [element]'s [type] names can be found, or
  /// it names none.
  Future<bool> _lastTypeProfileFound(ElementNode element, String type) async {
    final profiles = _typeProfiles(element, type);
    return profiles.isEmpty || await definitionsAt(profiles.last) != null;
  }

  /// A value whose type names several profiles, checked as HL7 checks it:
  /// against each; one that holds gives its messages; none,
  /// Validation_VAL_Profile_NoMatch and each profile's errors marked with
  /// the profile; more than one, Validation_VAL_Profile_MultipleMatches.
  Future<void> _againstProfiles(
    ObjectNode item,
    List<String> profiles,
    String? url, {
    bool isResource = false,
  }) async {
    final good = <String, ValidationResults>{};
    final bad = <String, ValidationResults>{};
    for (final profile in profiles) {
      final definitions = await definitionsAt(profile);
      final first = definitions == null ? null : rootOf(definitions);
      if (definitions == null || first == null) {
        // Validation_VAL_Unknown_Profile.
        _error(item, 'Unknown profile $profile', url);
        continue;
      }
      if (!definitions.hasSnapshot) {
        _noSnapshot(item, profile);
        continue;
      }
      final scratch = ValidationResults();
      final walker =
          _Walker(
              model,
              cache,
              root,
              scratch,
              checks,
              containedPolicy: containedPolicy,
            )
            .._reportsWriting = false
            .._types.addAll(_types)
            .._sliceTests = _sliceTests
            .._engines = _engines
            .._logical = _logical
            .._parentOf = _parentOf
            .._elementOf = _elementOf
            .._definedBy = _definedBy
            .._walkedAgainst = _walkedAgainst
            .._resources = _resources
            .._unknownType = _unknownType
            .._internalRefs = _internalRefs
            .._refsInto = _refsInto;
      await walker.object(
        item,
        definitions,
        idOf(first),
        isResource: isResource,
      );
      await walker.rootConstraints(item, definitions, idOf(first));
      (scratch.hasErrors ? bad : good)[profile] = scratch;
    }
    // HL7's marker: the profile's versioned url and its name.
    final markers = <String, String>{};
    for (final profile in profiles) {
      final sd = await cache.getStructureDefinition(profile);
      final version = sd?.getChildByName('version')?.primitiveValue;
      final name = sd?.getChildByName('name')?.primitiveValue ?? '';
      markers[profile] =
          ' (validating against $profile${version == null ? '' : '|$version'}'
          ' [$name])';
    }
    void addMarked(String profile, ValidationResults found) {
      List<ValidationDiagnostics> marked(List<ValidationDiagnostics> all) => [
        for (final r in all)
          ValidationDiagnostics(
            r.path,
            '${r.diagnostics}${markers[profile]}',
            r.severity,
            line: r.line,
            column: r.column,
          ),
      ];
      results.combineResults(
        ValidationResults()
          ..results.addAll(marked(found.results))
          ..missingResults.addAll(marked(found.missingResults)),
      );
    }

    if (good.length == 1) {
      results.combineResults(good.values.single);
    } else if (good.isEmpty) {
      final sorted = [...profiles]..sort();
      _error(
        item,
        'Unable to find a match for the specified profile among choices: '
        '${sorted.join(', ')}',
        url,
      );
      bad.forEach(addMarked);
    } else {
      results.addResult(
        item,
        'Found multiple matching profiles among ${good.length} choices: '
        '${(good.keys.toList()..sort()).join(', ')}',
        Severity.warning,
      );
      good.forEach(addMarked);
    }
  }

  bool _isResourceType(String type) =>
      type == 'Resource' ||
      type == 'DomainResource' ||
      (model?.resourceTypeNames.contains(type) ?? false);

  // ---------------------------------------------------------------------
  // Extensions
  // ---------------------------------------------------------------------

  /// [node], an extension inside [owner], checked against the definition its
  /// url names, as HL7's InstanceValidator.checkExtension does (master
  /// 89a4df6d): an unknown url is an error unless the validator allows it
  /// (EXTENSION_EXT_UNKNOWN_NOTHERE), a modifier must be used as one and
  /// only as one (EXTENSION_EXT_MODIFIER_Y/N), and the value must be of a
  /// type the definition allows (EXTENSION_EXT_TYPE), and present when it
  /// is a simple extension (EXTENSION_EXT_SIMPLE_ABSENT). Inside a complex
  /// extension a relative url names one of its slices. Whether the
  /// extension may be used at this place in the resource (its context) is
  /// not checked.
  Future<Definitions?> _extension(
    ObjectNode owner,
    ObjectNode node, {
    required bool isModifier,
  }) async {
    final url = _property(node, 'url');
    // HL7's Extension_EXT_Url_NotFound, besides the cardinality check's
    // minimum: no url, or an empty one (InstanceValidator.validateElement,
    // `eurl != null`, then `!Utilities.noString(url)`).
    // A JSON null, object or array is no url either: HL7's parser makes no
    // element of it.
    final urlNode = node.getPropertyNode('url');
    if (!(urlNode is LiteralNode &&
            urlNode.value != null &&
            urlNode.value != '') &&
        _does(InstanceCheck.extensions)) {
      _error(
        node,
        'Extension.url is required in order to identify, use and validate '
        'the extension',
        null,
      );
    }
    if (url is! String || url.isEmpty) return null;
    _isExtension[node] = true;
    final parent = _extensionOf[owner];
    // A relative url inside a complex extension names one of its slices.
    // HL7 checks it only against a definition it holds; under an extension
    // it does not know, nothing is said.
    if (!_isAbsolute(url) && (_isExtension[owner] ?? false)) {
      if (parent == null) return null;
      final slice = parent.byId['Extension.extension:$url'];
      if (slice == null) {
        _error(
          node,
          "Sub-extension url '$url' is not defined by the Extension "
          '${parent.url}',
          parent.url,
        );
        return null;
      }
      _checkExtensionValue(
        node,
        url,
        parent.byId['Extension.extension:$url.value[x]'],
        parent.url,
      );
      return null;
    }
    final bare = url.contains('|') ? url.substring(0, url.indexOf('|')) : url;
    final definition =
        _isAbsolute(bare)
            ? await (_extensionDefinitions[url] ??= _definitionOf(bare, url))
            : null;
    if (definition == null) {
      // HL7 says nothing of the urls its own build uses
      // (BuildExtensions.allConsts), of those it knows with no definition
      // (SpecialExtensions), or of one it lets through.
      // HL7 asks these with the url as written, version and all
      // (checkExtension's url, not the one it cuts the version from).
      if (_buildExtensions.contains(url) ||
          specialExtensionsWithoutDefinition.contains(url) ||
          _allowUnknownExtension(url)) {
        return null;
      } else {
        results.addResult(
          node,
          'The extension $url could not be found so is not allowed here',
          Severity.error,
        );
      }
      return null;
    }
    final definitions = Definitions.of(definition);
    _extensionOf[node] = definitions;
    final first = definitions.elements['Extension'];
    final definedAsModifier =
        first?.node.getChildByName('isModifier')?.primitiveValue == 'true';
    if (isModifier && !definedAsModifier) {
      _error(
        node,
        "The Extension '$url' must not be used as a modifierExtension "
        "(it's a regular extension)",
        definitions.url,
      );
    } else if (!isModifier && definedAsModifier) {
      _error(
        node,
        "The Extension '$url' must not be used as an extension (it's a "
        'modifierExtension)',
        definitions.url,
      );
    }
    await _checkContext(owner, node, definition, bare, isModifier);
    _checkExtensionValue(
      node,
      url,
      definitions.elements['Extension.value[x]'],
      definitions.url,
    );
    return definitions;
  }

  /// The definition of the extension at [url]: the one the cache holds
  /// for [bare] (the url without its version), else the one HL7's
  /// validator builds for [url] as written (SpecialExtensions).
  Future<FhirNode?> _definitionOf(String bare, String url) async {
    final held = await cache.getStructureDefinition(bare);
    if (held != null) return held;
    final special = specialExtensionDefinitions[url];
    return special == null
        ? null
        : JsonNode.resource(jsonDecode(special) as Map<String, dynamic>);
  }

  /// Whether extension [definition] may be used on [container], as HL7's
  /// InstanceValidator.checkExtensionContext decides it
  /// (hapifhir/org.hl7.fhir.core 89a4df6d), with its messages
  /// (Messages.properties, same commit): Extension_EXTP_Context_Wrong, "The
  /// extension {0} is not allowed to be used at this point (this element is
  /// {2}; allowed for this version = {1})", Extension_EXTM_Context_Wrong
  /// for a modifier, FHIR_RESOURCE_ID_CANT_BE_EXTENDED, and
  /// EXTENSION_CONTEXT_UNABLE_TO_CHECK_PROFILE / _FIND_PROFILE for an
  /// element context inside a profile (`url#path`). Not done: a `fhirpath`
  /// context is not evaluated (taken as met), nor are contextInvariant and
  /// the FHIR-version-specific-use extension.
  Future<void> _checkContext(
    ObjectNode container,
    ObjectNode extension,
    FhirNode definition,
    String url,
    bool isModifier,
  ) async {
    final element = _elementOf[container];
    final basePath =
        element?.node
            .getChildByName('base')
            ?.getChildByName('path')
            ?.primitiveValue;
    if (basePath == 'Resource.id' || element?.path == 'Resource.id') {
      // Reported where the id is: HL7 passes the container's NodeStack.
      _error(
        container,
        "Extensions are not allowed on Resource.id ('$url')",
        null,
      );
      return;
    }
    final logical = _logical[container];
    if (logical == null || logical.isEmpty) return;
    // ElementDefinition.example.value, pattern and fixed take any
    // extension (EXTENSION_CONTEXT_LIST).
    const anywhere = {
      'ElementDefinition.example.value',
      'ElementDefinition.pattern',
      'ElementDefinition.fixed',
    };
    if (anywhere.any(logical.contains)) return;
    // The extension urls an `extension` context adds to the list, after
    // the paths, as HL7 adds them to plist.
    final extras = <String>[];
    final contexts = <String>[];
    final isResource = _property(container, 'resourceType') is String;
    var ok = false;
    for (final context in _fixContexts(url, definition)) {
      if (ok) break;
      final (kind, expression) = context;
      if (expression == null) continue;
      switch (kind) {
        case 'element':
          contexts.add('e:$expression');
          String? profile;
          var en = expression;
          if (en.contains('#')) {
            profile = en.substring(0, en.indexOf('#'));
            en = en.substring(en.indexOf('#') + 1);
          }
          if (const {'Element', 'Any', 'Base'}.contains(en)) {
            ok = true;
          } else if (en == 'Resource' && isResource) {
            ok = true;
          } else if (en == 'CanonicalResource' &&
              (_canonicalResourceNames.any(logical.contains) ||
                  extras.any(_canonicalResourceNames.contains))) {
            ok = true;
          } else if (profile == null &&
              await _hasElementName([
                ...logical.where(couldBeElementName(en)),
                ...extras,
              ], en)) {
            ok = true;
          }
          if (!ok &&
              await _contextProfileHolds(extension, url, expression, profile)) {
            // Only a path with en's parts after its first can be en, or
            // en with its first part a type the path's first part
            // specialises.
            final rest = en.split('.').sublist(1);
            bool sameRest(List<String> parts) {
              if (parts.length - 1 > rest.length) return false;
              for (var i = 1; i < parts.length; i++) {
                if (parts[i] != rest[i - 1]) return false;
              }
              return true;
            }

            for (final p in [...logical.where(sameRest), ...extras]) {
              if (ok) break;
              if (p == en) {
                ok = true;
                break;
              }
              final dot = p.indexOf('.');
              final pn = dot < 0 ? p : p.substring(0, dot);
              final pt = dot < 0 ? '' : p.substring(dot);
              var sd = await cache.getStructureDefinition(
                typeCodeCanonical(pn),
              );
              final seen = <String>{};
              while (sd != null) {
                final sdType = sd.getChildByName('type')?.primitiveValue;
                if ('$sdType$pt' == en) {
                  ok = true;
                  break;
                }
                final base =
                    sd.getChildByName('baseDefinition')?.primitiveValue;
                if (base == null || !seen.add(base)) break;
                sd = await cache.getStructureDefinition(base);
              }
            }
          }
        case 'extension':
          contexts.add('x:$expression');
          String? ext;
          final key = container.path.split('.').last;
          if (key.startsWith('value')) {
            final parent = _parentOf[container];
            if (parent != null && (_isExtension[parent] ?? false)) {
              final value = _property(parent, 'url');
              ext = value is String ? value : null;
            }
          } else {
            final value = _property(container, 'url');
            ext = value is String ? value : null;
          }
          if (expression == ext) {
            ok = true;
          } else if (ext != null) {
            extras.add(ext);
          }
        case 'fhirpath':
          // Not evaluated: taken as met.
          contexts.add('p:$expression');
          ok = true;
        default:
          ok = true;
      }
    }
    if (!ok) {
      // extensionUrlVersioned: the url, then " v" and the version.
      final version = definition.getChildByName('version')?.primitiveValue;
      final named = version == null ? url : '$url v$version';
      // HL7 lists every path, and ran out of memory building them for an
      // element 14 choices deep (logical_paths.dart). Past [_listedPaths]
      // the list says "more than 100000 paths" in place of them. The limit
      // is this package's; HL7 has none.
      final listed = logical.listed(_listedPaths);
      final plist = [
        if (listed != null) ...listed else 'more than $_listedPaths paths',
        ...extras,
      ];
      _error(
        extension,
        isModifier
            ? 'The modifier extension $named is not allowed to be used at this '
                'point (this element is [${plist.join(', ')}]; allowed = '
                '${contexts.join(', ')})'
            : 'The extension $named is not allowed to be used at this point '
                '(this element is [${plist.join(', ')}]; allowed for this '
                'version = ${contexts.join(', ')})',
        null,
      );
    }
  }

  /// The contexts of extension [definition], with HL7's fixContexts
  /// adjustments, which it applies to the list it returns: the fhir-type
  /// extension's first context becomes ElementDefinition.type; the regex
  /// extension is also allowed on ElementDefinition.type; the
  /// normative-version extension's first context, and before FHIR 4.6 the
  /// capabilitystatement-expectation and -prohibited extensions', become
  /// Element (this is R4B).
  static List<(String?, String?)> _fixContexts(
    String url,
    FhirNode definition,
  ) {
    final contexts = [
      for (final c in definition.getChildrenByName('context'))
        (
          c.getChildByName('type')?.primitiveValue,
          c.getChildByName('expression')?.primitiveValue,
        ),
    ];
    void setFirst(String expression) {
      if (contexts.isNotEmpty) {
        contexts[0] = (contexts[0].$1, expression);
      }
    }

    switch (url) {
      case _fhirTypeUrl:
        setFirst('ElementDefinition.type');
      case _regexUrl:
        contexts.add(('element', 'ElementDefinition.type'));
      case 'http://hl7.org/fhir/StructureDefinition/structuredefinition-normative-version':
      case 'http://hl7.org/fhir/StructureDefinition/capabilitystatement-expectation':
      case 'http://hl7.org/fhir/StructureDefinition/capabilitystatement-prohibited':
        setFirst('Element');
    }
    return contexts;
  }

  /// checkConformsToProfile: an element context inside a profile
  /// (`url#path`) holds when the resource is that profile's type and
  /// conforms to it; one of another type cannot be checked (a warning),
  /// and one that cannot be found is an error.
  Future<bool> _contextProfileHolds(
    ObjectNode extension,
    String url,
    String expression,
    String? profile,
  ) async {
    if (profile == null) return true;
    final resourceType = _property(root, 'resourceType');
    if (profile == typeCodeCanonical('$resourceType')) return true;
    final sd = await cache.getStructureDefinition(profile);
    if (sd == null) {
      _error(
        extension,
        'The extension $url specifies a context of $expression but the '
        'validator cannot find that profile',
        null,
      );
      return false;
    }
    if (sd.getChildByName('type')?.primitiveValue == resourceType) {
      return _conformsTo(root, profile);
    }
    results.addResult(
      extension,
      'The extension $url specifies a context of $expression but the '
      'validator cannot check whether the profile is valid or not at this '
      'time',
      Severity.warning,
    );
    return true;
  }

  /// hasElementName: [elementName] is one of [paths], a choice `x[x]`
  /// matching `x.ofType(T)`, or a recursion: a path that runs on past an
  /// element with a content reference, repeating that element's name.
  Future<bool> _hasElementName(List<String> paths, String elementName) async {
    final nameParts = elementName.split('.');
    for (final path in paths) {
      if (path == elementName) return true;
      final pathParts = path.split('.');
      var pi = 0;
      var ni = 0;
      var mismatch = false;
      while (pi < pathParts.length && ni < nameParts.length) {
        final pathPart = pathParts[pi];
        final namePart = nameParts[ni];
        if (pathPart != namePart) {
          if (namePart.endsWith('[x]') &&
              pathPart == namePart.substring(0, namePart.length - 3) &&
              pi < pathParts.length - 1 &&
              pathParts[pi + 1].startsWith('ofType(')) {
            pi++;
          } else {
            mismatch = true;
          }
        }
        pi++;
        ni++;
      }
      if (!mismatch && pi == pathParts.length && ni == nameParts.length) {
        return true;
      }
      if (!mismatch) {
        final definitions = await definitionsOf(nameParts.first);
        final defn = definitions?.byId[elementName];
        if (defn != null && defn.contentReference != null) {
          final name = elementName.substring(elementName.lastIndexOf('.') + 1);
          var recursing = true;
          for (var i = nameParts.length; i < pathParts.length; i++) {
            if (pathParts[i] != name) {
              recursing = false;
              break;
            }
          }
          if (recursing) return true;
        }
      }
    }
    return false;
  }

  /// The value of extension [node] against [valueElement], its definition's
  /// `Extension.value[x]`.
  void _checkExtensionValue(
    ObjectNode node,
    String url,
    ElementNode? valueElement,
    String? definitionUrl,
  ) {
    final allowed = <String>{
      if (valueElement != null && valueElement.max != '0')
        for (final t in valueElement.types) t.code,
    };
    String? actual;
    for (final p in node.children) {
      // `_valueString` alone is the value too, with only its id or
      // extensions (R4B json.html 2.6.2.3).
      final key = p.key?.value.replaceFirst(RegExp('^_'), '');
      if (key != null && key.startsWith('value') && key.length > 5) {
        final suffix = key.substring(5);
        final lower = suffix[0].toLowerCase() + suffix.substring(1);
        actual = isPrimitiveType(lower) ? lower : suffix;
        break;
      }
    }
    if (actual != null) {
      if (!allowed.contains(actual)) {
        _error(
          node,
          "The Extension '$url' definition allows for the types "
          '${allowed.toList()} but found type $actual',
          definitionUrl,
        );
      }
    } else if (!node.children.any((p) => p.key?.value == 'extension') &&
        allowed.isNotEmpty) {
      _error(
        node,
        "The Extension '$url' definition is for a simple extension, so it "
        'must contain a value',
        definitionUrl,
      );
    }
  }

  /// Whether an extension whose definition is not in the cache is let
  /// through, as HL7's InstanceValidator.allowUnknownExtension decides
  /// with no extension domains and anyExtensionsAllowed false
  /// (hapifhir/org.hl7.fhir.core 89a4df6d): a url containing example.org
  /// or acme.com when [allowExamples] is on, nema.org, HL7's tools
  /// extensions, and structuredefinition-expression. Anything else is
  /// "could not be found so is not allowed here", an error. HL7's
  /// validator also loads hl7.fhir.uv.extensions.r4 for R4B
  /// (ValidationEngine.loadExt), so an HL7 extension is unknown only when
  /// the cache lacks that package.
  bool _allowUnknownExtension(String url) =>
      (allowExamples &&
          (url.contains('example.org') || url.contains('acme.com'))) ||
      url.contains('nema.org') ||
      url.startsWith('http://hl7.org/fhir/tools/StructureDefinition/') ||
      url ==
          'http://hl7.org/fhir/StructureDefinition/structuredefinition-expression';

  bool _isAbsolute(String url) => Uri.tryParse(url)?.hasScheme ?? false;

  // ---------------------------------------------------------------------
  // Bindings
  // ---------------------------------------------------------------------

  /// A primitive bound to a value set: HL7 checks one of type code, string,
  /// uri, url or canonical (InstanceValidator.checkPrimitiveBinding).
  Future<void> _bindPrimitive(
    Definitions definitions,
    ElementNode element,
    String primitive,
    Object? value,
    LiteralNode node,
  ) async {
    if (value is! String ||
        !const {
          'code',
          'string',
          'uri',
          'url',
          'canonical',
        }.contains(primitive)) {
      return;
    }
    final binding = await _binding(element, node);
    if (binding == null) return;
    final (contents, url, strength) = binding;
    _report(node, contents, contents.check(null, value), value, url, strength);
  }

  /// A Coding or CodeableConcept bound to a value set: a Coding's code, or
  /// any one of a CodeableConcept's codings. HL7's
  /// validateBindingCodeableConcept: no coding at all is an error for a
  /// required binding ("No code provided, and a code is required from the
  /// value set {0}") and a warning for an extensible one.
  Future<void> _bindCoded(
    Definitions definitions,
    ElementNode element,
    String type,
    ObjectNode node,
  ) async {
    if (type != 'Coding' && type != 'CodeableConcept') return;
    final codings = <ObjectNode>[
      if (type == 'Coding') node,
      if (type == 'CodeableConcept')
        if (node.getPropertyNode('coding') case final ArrayNode list)
          ...list.children.whereType<ObjectNode>()
        else if (node.getPropertyNode('coding') case final ObjectNode one)
          one,
    ];
    final coded = [
      for (final c in codings)
        if (_property(c, 'code') case final String code)
          (
            c,
            // A system that is not a string is reported as a primitive of
            // the wrong JSON type; for the binding it is no system.
            switch (_property(c, 'system')) {
              final String system => system,
              _ => null,
            },
            code,
          ),
    ];
    if (coded.isEmpty) {
      if (type != 'CodeableConcept') return;
      final binding = await _binding(element, node);
      if (binding == null) return;
      final (_, url, strength) = binding;
      if (strength == 'required') {
        results.addResult(
          node,
          'No code provided, and a code is required from the value set $url',
          Severity.error,
        );
      } else if (strength == 'extensible') {
        results.addResult(
          node,
          'No code provided, and a code should be provided from the value '
          'set $url',
          Severity.warning,
        );
      }
      return;
    }
    final binding = await _binding(element, node);
    if (binding == null) return;
    final (contents, url, strength) = binding;
    final outcomes = [
      for (final (_, system, code) in coded) contents.check(system, code),
    ];
    if (outcomes.contains(BindingOutcome.inValueSet)) return;
    // Report against the first coding that decided the outcome.
    final unsupported = outcomes.indexOf(BindingOutcome.systemUnknown);
    final index = unsupported >= 0 ? unsupported : 0;
    final (codingNode, system, code) = coded[index];
    _report(
      codingNode,
      contents,
      outcomes[index],
      code,
      url,
      strength,
      system: system,
    );
  }

  final Map<String, Future<ValueSetContents?>> _valueSets = {};

  /// The value set [element] is bound to and how strongly, or null when
  /// there is nothing to check (no binding, an example binding, or a value
  /// set that is not found, which is reported here).
  Future<(ValueSetContents, String, String)?> _binding(
    ElementNode element,
    Node node,
  ) async {
    final binding = element.binding;
    final url = binding?.valueSet;
    final strength = binding?.strength;
    if (url == null || strength == null || strength == 'example') return null;
    final bound = await resolveBoundValueSet(url, cache);
    if (bound.codes == null) {
      results.addResult(node, bound.problem!, bound.severity!);
      return null;
    }
    final contents = await (_valueSets[url] ??= valueSetContents(url, cache));
    if (contents == null) return null;
    return (contents, url, strength);
  }

  void _report(
    Node node,
    ValueSetContents contents,
    BindingOutcome outcome,
    String code,
    String url,
    String strength, {
    String? system,
  }) {
    switch (outcome) {
      case BindingOutcome.inValueSet:
        return;
      case BindingOutcome.systemUnknown:
        // HL7 (checkPrimitiveBindingValue): CODESYSTEM_UNSUPPORTED is a
        // warning unless unknownCodeSystemsCauseErrors, default false;
        // UNKNOWN_CODESYSTEM, "A definition for CodeSystem '{0}' could not
        // be found, so the code cannot be validated".
        if (system == null && contents.unknownSystems.isEmpty ||
            system != null && !contents.unknownSystems.contains(system)) {
          // An imported value set is missing (HL7 getVs:
          // UNABLE_TO_RESOLVE_VALUE_SET_, "A definition for the value Set
          // '{0}' could not be found").
          results.addResult(
            node,
            'A definition for the value Set '
            "'${contents.missingValueSets.first}' could not be found, so the "
            'code cannot be validated',
            Severity.warning,
          );
          return;
        }
        final unknown = system ?? contents.unknownSystems.first;
        results.addResult(
          node,
          "A definition for CodeSystem '$unknown' could not be found, so the "
          'code cannot be validated',
          Severity.warning,
        );
      case BindingOutcome.notInValueSet:
        final severity = switch (strength) {
          'required' => Severity.error,
          'extensible' => Severity.warning,
          _ => Severity.information,
        };
        results.addResult(
          node,
          'Code "$code" is not valid according to ValueSet $url',
          severity,
        );
    }
  }

  // ---------------------------------------------------------------------
  // Cardinality
  // ---------------------------------------------------------------------

  /// ElementDefinition.min (StructureDefinition-ElementDefinition.json,
  /// hl7.fhir.r4b.core#4.3.0): "The minimum number of times this element
  /// SHALL appear in the instance", in each occurrence of the object it is
  /// inside. A primitive's `_name` partner makes it present without a
  /// value (R4B json.html 2.6.2.3).
  /// The definition of each value of [property], an element [slicer]
  /// sliced into [slices]: the slice it is in, or [slicer] when it is in
  /// none. As HL7's InstanceValidator assigns them (assignChildren,
  /// matchSlice and sliceMatches, hapifhir/org.hl7.fhir.core 89a4df6d, read
  /// 2026-12-07), with its messages (Messages.properties, same commit): a
  /// value in no slice is information when the slicing is open
  /// (This_element_does_not_match_any_known_slice_) and an error when it is
  /// closed (Validation_VAL_Profile_NotSlice); a value in two slices that
  /// are not a slice and its reslice is an error
  /// (Validation_VAL_Profile_MatchMultiple); a value out of order in
  /// ordered slicing is an error (Validation_VAL_Profile_SliceOrder); each
  /// slice holds as many values as it allows (checkCardinalities).
  Future<List<ElementNode>?> _assignSlices(
    ObjectNode owner,
    Definitions definitions,
    ElementNode slicer,
    Slicing slicing,
    List<ElementNode> slices,
    String name,
    List<Node> items,
  ) async {
    final model = this.model;
    if (model == null) return null;
    final assigned = <ElementNode>[];
    final url = definitions.url;
    var unsupported = false;
    for (var index = 0; index < items.length; index++) {
      final item = items[index];
      var definition = slicer;
      ElementNode? inSlice;
      var additional = false;
      final notMatched = <String>[];
      for (final slice in slices) {
        bool match;
        try {
          final test = await _sliceTests.testFor(
            definitions,
            slicer,
            slices,
            slice,
          );
          match = await _inSlice(test, model, definitions, slicer, item, index);
          if (!match && test is ExpressionSliceTest) {
            notMatched.add(
              "${item.path}: Does not match slice '${sliceNameOf(slice)}' "
              '(discriminator: ${test.shown})',
            );
          }
        } on SlicingException catch (e) {
          _error(item, 'Slicing cannot be evaluated: ${e.message}', null);
          unsupported = true;
          continue;
        } on Object catch (e) {
          _error(
            item,
            'Slicing cannot be evaluated: Problem evaluating slicing '
            'expression for element in profile $url path ${item.path}: $e',
            null,
          );
          unsupported = true;
          continue;
        }
        if (match) {
          var update = true;
          var ok = identical(definition, slicer);
          if (!ok) {
            final existing = sliceNameOf(definition);
            final matching = sliceNameOf(slice);
            if (existing != null && matching != null) {
              if (matching.startsWith('$existing/')) {
                ok = true;
              } else if (existing.startsWith('$matching/')) {
                update = false;
                ok = true;
              }
            }
          }
          if (!ok) {
            _error(
              item,
              'Profile $url, Element matches more than one slice - '
              '${sliceNameOf(definition) ?? ''}, ${sliceNameOf(slice) ?? ''}',
              null,
            );
          } else if (update) {
            definition = slice;
          }
          inSlice = slice;
          additional = false;
        } else if (inSlice == null) {
          additional = true;
        }
      }
      assigned.add(definition);
      if (unsupported || !additional || !identical(definition, slicer)) {
        continue;
      }
      if (slicing.rules == 'closed') {
        _error(
          item,
          'This element does not match any known slice defined in the '
          'profile $url and slicing is CLOSED: ${notMatched.join(', ')}',
          null,
        );
      } else if (!(url != null &&
          url.startsWith('http://hl7.org/fhir/StructureDefinition/') &&
          slicer.path == 'Observation.code.coding')) {
        results.addResult(
          item,
          'This element does not match any known slice defined in the '
          'profile $url (this may not be a problem, but you should check '
          "that it's not intended to match a slice)",
          Severity.information,
        );
      }
    }
    if (slicing.ordered) {
      var last = -1;
      for (var i = 0; i < items.length; i++) {
        final at = slices.indexOf(assigned[i]);
        if (at < 0) {
          last = -1;
          continue;
        }
        if (at < last) {
          _error(
            items[i],
            'As specified by profile $url, Element '
            "'$name' is out of order in ordered slice",
            null,
          );
        }
        last = at;
      }
    }
    if (_does(InstanceCheck.cardinality) && !unsupported) {
      await _sliceCardinality(owner, definitions, slices, assigned);
    }
    return assigned;
  }

  /// The values of one element, by position: [value]'s, and where a
  /// primitive has only its `_name` part ([partner]), that part, as HL7's
  /// JsonParser joins the two into one element per position.
  List<Node> _items(PropertyNode? value, PropertyNode? partner) {
    List<Node> of(PropertyNode? p) => switch (p?.value) {
      final ArrayNode a => a.children,
      final Node n => [n],
      null => const [],
    };
    final values = of(value);
    final parts = of(partner);
    return [
      for (var i = 0; i < values.length || i < parts.length; i++)
        if (i < values.length &&
            !(values[i] is LiteralNode &&
                (values[i] as LiteralNode).value == null &&
                i < parts.length))
          values[i]
        else
          parts[i],
    ];
  }

  /// Whether [item], value [index] of its list, passes [test].
  Future<bool> _inSlice(
    SliceTest test,
    ValidationModel<FhirNode> model,
    Definitions definitions,
    ElementNode slicer,
    Node item,
    int index,
  ) async {
    switch (test) {
      case PositionSliceTest(:final from, :final to):
        return index >= from && index < to;
      case ExpressionSliceTest(:final expression, :final profiles):
        if (expression != 'true' &&
            !await evaluatesTrue(
              model: model,
              resourceCache: cache,
              engine: _engine,
              node: item,
              element: slicer,
              expression: expression,
              root: root,
              elements: definitions.elements,
            )) {
          return false;
        }
        for (final (path, urls) in profiles) {
          final reached = _reach(item, path);
          // conformsTo is false unless it is asked of exactly one value.
          if (reached.length != 1) return false;
          var any = false;
          for (final url in urls) {
            if (await _conformsTo(reached.single, url)) {
              any = true;
              break;
            }
          }
          if (!any) return false;
        }
        return true;
    }
  }

  /// The values [path] (names, or `$this`) reaches from [node].
  List<Node> _reach(Node node, String path) {
    var at = <Node>[node];
    for (final step in path.split('.')) {
      if (step == r'$this') continue;
      if (step.contains('(')) {
        throw SlicingException(
          'the profile discriminator $path is not supported',
        );
      }
      at = [
        for (final n in at)
          if (n is ObjectNode)
            for (final p in n.children)
              if (p.key?.value == step)
                if (p.value case final ArrayNode a)
                  ...a.children
                else if (p.value case final Node v)
                  v,
      ];
    }
    return at;
  }

  /// conformsTo() for a FHIRPath host: whether [item] conforms to the
  /// StructureDefinition at [url], walked again from its JSON as its own
  /// root (HL7 InstanceValidator.conformsToStructureDefinition 7.0.10:
  /// `new ValidationContext(appContext, e)`). Null when [url] names no
  /// StructureDefinition with a root element. Throws
  /// [ConformanceUncheckable] when the profile was found but the item
  /// cannot be checked against it.
  Future<bool?> _conformsToItem(FhirNode item, String url) async {
    final definitions = await definitionsAt(url);
    if (definitions == null || rootOf(definitions) == null) return null;
    final sd = await cache.getStructureDefinition(url);
    final profileType = sd?.getChildByName('type')?.primitiveValue;
    final json = _jsonOfItem(model!, item);
    // A profile whose constraints ask the same question of the same item
    // would ask it again forever (no rule in the spec; HL7's validator has
    // no guard either).
    final question = '$url\n${fhirJsonEncode(() => json)}';
    if (!_engines.asking.add(question)) {
      throw _engines.cycle = ConformanceUncheckable(
        'conformsTo($url) asks itself again about the same '
        '${item.fhirType} while answering it',
      );
    }
    try {
      if (item.isPrimitive) {
        return await _primitiveConforms(item, json, url, sd, profileType);
      }
      final isResource = json is Map && json['resourceType'] is String;
      final type = isResource ? json['resourceType'] as String : item.fhirType;
      final node = parse(fhirJsonEncode(() => json), Settings(), type);
      if (node is! ObjectNode) {
        throw ConformanceUncheckable(
          'conformsTo($url) cannot check ${item.fhirType}: not an object',
        );
      }
      if (!isResource) {
        // A part of plain JSON is typed by its element's name only
        // (JsonNode: `name`, not HumanName); a backbone element by a name
        // of the model's (PatientContact). With no definition of that type
        // the item cannot be walked.
        if (await definitionsOf(type) == null) {
          throw ConformanceUncheckable(
            'conformsTo($url) cannot check $type: no definition of that type',
          );
        }
        // HL7's validateResource (InstanceValidator 7.0.10, line 9282)
        // first checks the item is of the profile's type
        // (VALIDATION_VAL_PROFILE_WRONGTYPE), for an element as for a
        // resource; resource() makes that check for a resource.
        if (profileType != null && profileType != type) return false;
      }
      final conforms = await _conformsTo(node, url, within: node);
      // The walk reports what its constraints could not evaluate as errors,
      // so a question asked again inside it would read as a failure: it is
      // passed out instead, to whoever first asked.
      final cycle = _engines.cycle;
      if (cycle != null) throw cycle;
      return conforms;
    } finally {
      _engines.asking.remove(question);
      if (_engines.asking.isEmpty) _engines.cycle = null;
    }
  }

  /// A primitive against [sd]: of its type (VALIDATION_VAL_PROFILE_WRONGTYPE)
  /// and a valid value of that type. One that carries extensions cannot be
  /// checked: taken out of its resource, where each may be used (an
  /// extension's context, patient-birthTime only on Patient.birthDate)
  /// cannot be judged. Nor can a primitive of plain JSON (no FHIR type), or
  /// one against a profile that constrains its type further.
  Future<bool> _primitiveConforms(
    FhirNode item,
    Object? json,
    String url,
    FhirNode? sd,
    String? profileType,
  ) async {
    // Plain JSON types a primitive by its JSON value (`string` for a date):
    // its FHIR type is not known, so it cannot be checked.
    if (item is JsonNode && item is! DefinedJsonNode) {
      throw ConformanceUncheckable(
        'conformsTo($url) cannot check a primitive of plain JSON: its FHIR '
        'type is not known',
      );
    }
    if (profileType != item.fhirType) return false;
    if (sd?.getChildByName('derivation')?.primitiveValue == 'constraint') {
      throw ConformanceUncheckable(
        'conformsTo($url) cannot check a ${item.fhirType} against a profile '
        'that constrains its type',
      );
    }
    final value = json is Map ? json['value'] : json;
    final extensions = json is Map ? json['_value'] : null;
    if (extensions != null) {
      throw ConformanceUncheckable(
        'conformsTo($url) cannot check a ${item.fhirType} that carries '
        'extensions: out of its resource, where each may be used cannot be '
        'judged',
      );
    }
    if (value == null) return false;
    return model!.isValidPrimitive(item.fhirType, value);
  }

  /// Whether [node] conforms to the profile at [url]: walked against it, as
  /// HL7's conformsTo validates it, it has no errors.
  /// HL7's conformsToProfile (InstanceValidator 7.0.2, line 431) hands a
  /// resource to validateResource, which reports a profile for another
  /// type (VALIDATION_VAL_PROFILE_WRONGTYPE, line 9025) and checks the
  /// resource's own profiles; [resource] does both.
  Future<bool> _conformsTo(Node node, String url, {ObjectNode? within}) async {
    if (node is! ObjectNode) return false;
    final definitions = await definitionsAt(url);
    final first = definitions == null ? null : rootOf(definitions);
    if (definitions == null || first == null) return false;
    final scratch = ValidationResults();
    // conformsToProfile counts only what validateResource reports into its
    // own list; what HL7's JSON parser reported (an unrecognized property)
    // was reported once, as the document was read, and is not in it
    // (validator_cli 7.0.2: such a resource still fills its slice).
    final walker =
        _Walker(
            model,
            cache,
            within ?? root,
            scratch,
            checks,
            containedPolicy: containedPolicy,
            parsedTo: ValidationResults(),
          )
          .._reportsWriting = false
          .._types.addAll(_types)
          .._sliceTests = _sliceTests
          .._engines = _engines
          .._logical = _logical
          .._parentOf = _parentOf
          .._elementOf = _elementOf
          .._definedBy = _definedBy;
    final isResource = node.children.any(
      (p) => p.key?.value == 'resourceType',
    );
    if (isResource) {
      await walker.resource(
        node,
        structureDefinition: await cache.getStructureDefinition(url),
      );
      return !scratch.hasErrors;
    }
    await walker.object(node, definitions, idOf(first), isResource: isResource);
    await walker.rootConstraints(node, definitions, first.path);
    return !scratch.hasErrors;
  }

  /// Each slice of [slices] holds as many values as it allows, counted
  /// from [assigned] (its reslices included), as HL7's checkCardinalities
  /// counts them, with its messages (Messages.properties 89a4df6d):
  /// Validation_VAL_Profile_Minimum_SLICE, its _EXT form for an extension
  /// slice, VALIDATION_VAL_PROFILE_MINIMUM_MAGIC for a LOINC code a base
  /// profile requires, and Validation_VAL_Profile_Maximum.
  Future<void> _sliceCardinality(
    ObjectNode owner,
    Definitions definitions,
    List<ElementNode> slices,
    List<ElementNode> assigned,
  ) async {
    final url = definitions.url;
    for (final slice in slices) {
      final id = idOf(slice);
      final count =
          assigned
              .where((d) => identical(d, slice) || idOf(d).startsWith('$id/'))
              .length;
      final min = slice.min ?? 0;
      if (count < min) {
        final name = sliceNameOf(slice);
        final extensionUrl = await _profiledExtensionUrl(slice);
        final String message;
        if (url != null &&
            url.startsWith('http://hl7.org/fhir/StructureDefinition/') &&
            name != null &&
            slice.path == 'Observation.code.coding') {
          message =
              '$name: magic LOINC code ${_fixedLoincCode(definitions, slice)} '
              'required, but not found (from $url). Note that other '
              'Observation codes are allowed in addition to this required '
              'magic code';
        } else if (extensionUrl != null) {
          message =
              min == 1
                  ? "Slice '$id' for extension '$extensionUrl': a matching "
                      'slice is required, but not found (from $url). Note '
                      'that other slices are allowed in addition to this '
                      'required slice'
                  : "Slice '$id' for extension '$extensionUrl': minimum "
                      'required = $min, but only found $count (from $url)';
        } else {
          message =
              min == 1
                  ? "Slice '$id': a matching slice is required, but not "
                      'found (from $url). Note that other slices are allowed '
                      'in addition to this required slice'
                  : "Slice '$id': minimum required = $min, but only found "
                      '$count (from $url)';
        }
        _error(owner, message, null);
      }
      final max = slice.max;
      final limit = max == null || max == '*' ? null : int.tryParse(max);
      if (limit != null && count > limit) {
        _error(
          owner,
          '$id: max allowed = $limit, but found $count (from $url)',
          null,
        );
      }
    }
  }

  /// The url of the extension [slice] is typed by, when it is a profiled
  /// extension (HL7's isProfiledExtension): the extension definition's
  /// fixed Extension.url, or the profile's own url.
  Future<String?> _profiledExtensionUrl(ElementNode slice) async {
    final types = slice.types;
    if (types.isEmpty || types.first.code != 'Extension') return null;
    final profiles = types.first.profiles;
    if (profiles.isEmpty) return null;
    final definitions = await definitionsAt(profiles.first);
    final fixed =
        definitions?.elements['Extension.url']?.node
            .getChildByName('fixed')
            ?.primitiveValue;
    return fixed ?? profiles.first;
  }

  /// HL7's getFixedLOINCCode: the slice's fixed LOINC Coding's code, or a
  /// fixed value on a `.code` inside it, or `??`.
  String _fixedLoincCode(Definitions definitions, ElementNode slice) {
    final fixed = slice.node.getChildByName('fixed');
    if (fixed != null &&
        fixed.fhirType == 'Coding' &&
        fixed.getChildByName('system')?.primitiveValue == 'http://loinc.org') {
      return fixed.getChildByName('code')?.primitiveValue ?? '??';
    }
    for (final c in definitions.childrenOfElement(slice)) {
      final value = c.node.getChildByName('fixed')?.primitiveValue;
      if (c.path.endsWith('.code') && value != null) return value;
    }
    return '??';
  }

  void _cardinality(
    ObjectNode node,
    Definitions definitions,
    List<ElementNode> children,
    Map<ElementNode, List<PropertyNode>> matched,
  ) {
    for (final element in children) {
      final name = element.path.substring(element.path.lastIndexOf('.') + 1);
      final instancePath = '${node.path}.$name';
      final properties = matched[element] ?? const <PropertyNode>[];
      final values = properties.where((p) => !p.key!.value.startsWith('_'));
      final partners = properties.where((p) => p.key!.value.startsWith('_'));
      var count = 0;
      var populated = false;
      for (final p in values) {
        final value = p.value;
        final type = _typeOf(element, p.key!.value, definitions);
        if (type != null && _isPrimitive(type)) {
          final partner =
              partners
                  .where((q) => q.key!.value == '_${p.key!.value}')
                  .firstOrNull;
          count += _readCount(node, definitions, element, p, partner);
        } else {
          // HL7's parseChildComplex reads only an object (each item of an
          // array, or the one value); anything else is reported and is no
          // element to count.
          // An array where a single value belongs is passed whole to
          // parseChildComplexInstance, which reads no array: none.
          count +=
              value is ArrayNode
                  ? (_isList(element) == false
                      ? 0
                      : value.children.whereType<ObjectNode>().length)
                  : value is ObjectNode
                  ? 1
                  : 0;
        }
        if (_isPopulated(p)) populated = true;
      }
      for (final p in partners) {
        final partnerValue = p.value;
        // A value with only its id or extensions still counts.
        if (!values.any((v) => '_${v.key!.value}' == p.key!.value)) {
          final type = _typeOf(element, p.key!.value.substring(1), definitions);
          count +=
              type != null && _isPrimitive(type)
                  ? _readCount(node, definitions, element, null, p)
                  : partnerValue is ArrayNode
                  ? partnerValue.children.length
                  : 1;
        }
        if (_isPopulated(p)) populated = true;
      }
      final min = element.min ?? 0;
      if (count < min) {
        // HL7's Validation_VAL_Profile_Minimum, "{3}: minimum required =
        // {7}, but only found {0}", {3} the element's id, reported where
        // the parent is (InstanceValidator.checkCardinalities passes
        // stack.getLiteralPath(), the parent's).
        final id =
            element.node.getChildByName('id')?.primitiveValue ?? element.path;
        results.addMissingResult(
          node.path,
          withUrlIfExists(
            '$id: minimum required = $min, but only found $count',
            definitions.url,
          ),
          Severity.error,
          node: node,
        );
      }
      if (count == 0) continue;
      final max =
          element.max == null || element.max == '*'
              ? null
              : int.tryParse(element.max!);
      if (max != null && count > max) {
        results.addResult(
          properties.first,
          withUrlIfExists(
            'Too many elements for: $instancePath. maximum allowed is $max.',
            definitions.url,
          ),
          Severity.error,
        );
      }
      if (min > 0 && !populated) {
        results.addResult(
          node,
          withUrlIfExists(
            'Required element is not populated: $instancePath',
            definitions.url,
          ),
          Severity.error,
        );
      }
    }
  }

  /// How many values of a primitive HL7's JsonParser reads, which are the
  /// elements its checkCardinalities counts: none when the JSON shape is
  /// wrong, else every position [_positions] does not rule out.
  int _readCount(
    ObjectNode owner,
    Definitions definitions,
    ElementNode element,
    PropertyNode? valueProperty,
    PropertyNode? partner,
  ) {
    if (!_primitiveShaped(
      owner,
      element,
      definitions,
      valueProperty,
      partner,
      report: false,
    )) {
      return 0;
    }
    final (:count, inArray: _, :unread) = _positions(
      _isList(element),
      valueProperty?.value,
      partner?.value,
    );
    return count - unread.length;
  }

  // ---------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------

  void _error(Node node, String message, String? url) =>
      results.addResult(node, withUrlIfExists(message, url), Severity.error);

  /// The JSON value of property [name] of [node], when it is a literal.
  Object? _property(ObjectNode node, String name) {
    final value = _propertyNode(node, name);
    return value is LiteralNode ? value.value as Object? : null;
  }

  /// The value of property [name] of [node]: the first of that name, as
  /// HL7's JsonParser reads an element (getJsonPropertyByName), but the
  /// last for `resourceType` and `resourceDefinition`, which it reads with
  /// JsonObject.get ("last duplicate wins", JsonObject.addForParser;
  /// JsonParser.parse and parseResource).
  static Node? _propertyNode(ObjectNode node, String name) {
    if (name != 'resourceType' && name != 'resourceDefinition') {
      return node.getPropertyNode(name);
    }
    return node.children.lastWhereOrNull((p) => p.key?.value == name)?.value;
  }
}

/// How a code stands against a value set.
enum BindingOutcome {
  /// In the value set.
  inValueSet,

  /// Not in it.
  notInValueSet,

  /// From a code system the cache does not hold in full, so not checked.
  systemUnknown,
}

/// The codes of a value set, by code system, as far as the cache can tell.
class ValueSetContents {
  ValueSetContents._(
    this.codes,
    this.unknownSystems, {
    this.missingValueSets = const {},
  });

  /// The codes of each code system the value set includes, enumerated.
  final Map<String?, Set<String>> codes;

  /// The code systems the value set includes whole (or by filter) that the
  /// cache does not hold in full, so whose codes cannot be listed.
  final Set<String> unknownSystems;

  /// Imported value sets the cache does not hold. While any is missing,
  /// nothing can be ruled out: a code from any system may be in it.
  final Set<String> missingValueSets;

  bool get unknownAll => missingValueSets.isNotEmpty;

  bool _unknown(String? system) =>
      unknownAll || (system != null && unknownSystems.contains(system));

  Set<String?> get _systems => {...codes.keys, ...unknownSystems};

  /// Codes in either.
  ValueSetContents _union(ValueSetContents other) {
    final joined = <String?, Set<String>>{
      for (final MapEntry(:key, :value) in codes.entries) key: {...value},
    };
    for (final MapEntry(:key, :value) in other.codes.entries) {
      (joined[key] ??= {}).addAll(value);
    }
    return ValueSetContents._(
      joined,
      {...unknownSystems, ...other.unknownSystems},
      missingValueSets: {...missingValueSets, ...other.missingValueSets},
    );
  }

  /// Codes in both. Where either side cannot list a system that the other
  /// may hold, the system cannot be listed.
  ValueSetContents _intersect(ValueSetContents other) {
    final codes = <String?, Set<String>>{};
    final unknown = <String>{};
    for (final system in {..._systems, ...other._systems}) {
      final mine = this.codes[system];
      final theirs = other.codes[system];
      final mayMine = mine != null || _unknown(system);
      final mayTheirs = theirs != null || other._unknown(system);
      if (!mayMine || !mayTheirs) continue;
      if (_unknown(system) || other._unknown(system)) {
        if (system != null) unknown.add(system);
      } else {
        codes[system] = mine!.intersection(theirs!);
      }
    }
    return ValueSetContents._(
      codes,
      unknown,
      missingValueSets:
          unknownAll && other.unknownAll
              ? {...missingValueSets, ...other.missingValueSets}
              : const {},
    );
  }

  /// These codes less [other]'s. A system [other] cannot list cannot be
  /// listed here either, since any of its codes may be excluded.
  ValueSetContents _minus(ValueSetContents other) {
    final codes = <String?, Set<String>>{};
    final unknown = {...unknownSystems};
    for (final MapEntry(key: system, value: mine) in this.codes.entries) {
      if (other._unknown(system)) {
        if (system != null) unknown.add(system);
        continue;
      }
      codes[system] = mine.difference(other.codes[system] ?? const {});
    }
    return ValueSetContents._(
      codes,
      unknown,
      missingValueSets: other.unknownAll ? const {} : missingValueSets,
    );
  }

  /// How [code] (from [system], when known) stands against the value set.
  BindingOutcome check(String? system, String code) {
    if (system != null) {
      if (codes[system]?.contains(code) ?? false) {
        return BindingOutcome.inValueSet;
      }
      // Codes from an expansion carry their system; the compose's do too.
      if (_unknown(system)) {
        return BindingOutcome.systemUnknown;
      }
      return BindingOutcome.notInValueSet;
    }
    if (codes.values.any((s) => s.contains(code))) {
      return BindingOutcome.inValueSet;
    }
    if (unknownAll || unknownSystems.isNotEmpty) {
      return BindingOutcome.systemUnknown;
    }
    return BindingOutcome.notInValueSet;
  }
}

/// The contents of the value set at [url] (null when it is not in
/// [cache]), after HL7's ValueSetValidator.inComponent and codeInFilter
/// (hapifhir/org.hl7.fhir.core 89a4df6d). ValueSet.compose.include
/// (StructureDefinition-ValueSet.json, hl7.fhir.r4b.core#4.3.0): "If one
/// or more filters are listed, all of the filters must apply. If one or
/// more value sets are listed, the codes must be in all the value sets".
/// An include is its listed concepts, or every code of its system meeting
/// all its filters, intersected with each value set it imports; the
/// includes are joined and the excludes taken away. A system the cache
/// does not hold, holds with CodeSystem.content other than `complete`, or
/// whose filter cannot be evaluated, cannot be listed.
Future<ValueSetContents?> valueSetContents(
  String url,
  ResourceCache cache, [
  Set<String>? seen,
]) async {
  final visited = seen ?? <String>{};
  if (!visited.add(url)) return ValueSetContents._({}, {});
  final resource = await cache.getCanonicalResource(url);
  if (resource == null) return null;

  if (resource.fhirType == 'CodeSystem') {
    final system = resource.getChildByName('url')?.primitiveValue ?? url;
    return ValueSetContents._({system: _codeSystemCodes(resource)}, {});
  }

  final compose = resource.getChildByName('compose');
  var result = ValueSetContents._({}, {});
  for (final include
      in compose?.getChildrenByName('include') ?? const <FhirNode>[]) {
    result = result._union(await _component(include, cache, visited));
  }
  for (final exclude
      in compose?.getChildrenByName('exclude') ?? const <FhirNode>[]) {
    result = result._minus(await _component(exclude, cache, visited));
  }
  // An expansion's codes are added, as before.
  final expanded = <String?, Set<String>>{};
  for (final contains
      in resource.getChildByName('expansion')?.getChildrenByName('contains') ??
          const <FhirNode>[]) {
    _expansionCodes(contains, expanded);
  }
  return result._union(ValueSetContents._(expanded, {}));
}

/// The codes one include or exclude names (inComponent).
Future<ValueSetContents> _component(
  FhirNode component,
  ResourceCache cache,
  Set<String> visited,
) async {
  ValueSetContents? result;
  for (final vs in component.getChildrenByName('valueSet')) {
    final vsUrl = vs.primitiveValue;
    if (vsUrl == null) continue;
    // A value set the cache does not hold cannot be listed: nothing is
    // known to be in it, and no system can be ruled out.
    final imported =
        await valueSetContents(vsUrl, cache, {...visited}) ??
        ValueSetContents._({}, {}, missingValueSets: {vsUrl});
    result = result == null ? imported : result._intersect(imported);
  }
  final system = component.getChildByName('system')?.primitiveValue;
  if (system == null) {
    // Concepts with no system are kept by code alone, as before.
    final concepts = component.getChildrenByName('concept');
    if (concepts.isEmpty) return result ?? ValueSetContents._({}, {});
    final own = ValueSetContents._({null: _conceptCodes(concepts)}, {});
    return result == null ? own : result._intersect(own);
  }
  final own = await _systemPart(component, system, cache);
  return result == null ? own : result._intersect(own);
}

/// The codes of [system] an include names: its concepts, else every code
/// of the system meeting all its filters.
Future<ValueSetContents> _systemPart(
  FhirNode component,
  String system,
  ResourceCache cache,
) async {
  final concepts = component.getChildrenByName('concept');
  final filters = component.getChildrenByName('filter');
  if (concepts.isNotEmpty && filters.isEmpty) {
    return ValueSetContents._({system: _conceptCodes(concepts)}, {});
  }
  final codeSystem = await cache.getCanonicalResource(system);
  final content = codeSystem?.getChildByName('content')?.primitiveValue;
  if (codeSystem == null ||
      codeSystem.fhirType != 'CodeSystem' ||
      (content != null && content != 'complete')) {
    return ValueSetContents._({}, {system});
  }
  final index = ConceptIndex(codeSystem);
  final codes = <String>{};
  for (final code in index.codes) {
    var all = true;
    for (final filter in filters) {
      final holds = codeInFilter(index, filter, code);
      if (holds == null) return ValueSetContents._({}, {system});
      if (!holds) {
        all = false;
        break;
      }
    }
    if (all) codes.add(code);
  }
  if (concepts.isNotEmpty) {
    // vsd-3 forbids concepts and filters together; take both as written.
    codes.retainAll(_conceptCodes(concepts));
  }
  return ValueSetContents._({system: codes}, {});
}

Set<String> _conceptCodes(List<FhirNode> concepts) => {
  for (final concept in concepts)
    if (concept.getChildByName('code')?.primitiveValue case final String c) c,
};

void _expansionCodes(FhirNode contains, Map<String?, Set<String>> codes) {
  final code = contains.getChildByName('code')?.primitiveValue;
  if (code != null) {
    (codes[contains.getChildByName('system')?.primitiveValue] ??= {}).add(code);
  }
  for (final inner in contains.getChildrenByName('contains')) {
    _expansionCodes(inner, codes);
  }
}

Set<String> _codeSystemCodes(FhirNode codeSystem) {
  final codes = <String>{};
  void add(FhirNode concept) {
    if (concept.getChildByName('code')?.primitiveValue case final String c) {
      codes.add(c);
    }
    concept.getChildrenByName('concept').forEach(add);
  }

  codeSystem.getChildrenByName('concept').forEach(add);
  return codes;
}

/// Whether [node] holds something: a literal with a value, an object with
/// children, an array with items. R4B json.html, read 2026-10-04: "objects
/// are never empty".
bool _isPopulated(Node node) {
  if (node is LiteralNode) return node.value != null;
  if (node is ObjectNode) return node.children.isNotEmpty;
  if (node is ArrayNode) return node.children.any(_isPopulated);
  if (node is PropertyNode) {
    final value = node.value;
    return value != null && _isPopulated(value);
  }
  return true;
}

const _regexUrl = 'http://hl7.org/fhir/StructureDefinition/regex';

/// The canonical resources of R4B, as HL7's
/// VersionUtilities.getExtendedCanonicalResourceNames lists them for 4.3
/// (hapifhir/org.hl7.fhir.core 89a4df6d).
const _canonicalResourceNames = {
  'ActivityDefinition',
  'CapabilityStatement',
  'ChargeItemDefinition',
  'Citation',
  'CodeSystem',
  'CompartmentDefinition',
  'ConceptMap',
  'EventDefinition',
  'Evidence',
  'EvidenceReport',
  'EvidenceVariable',
  'ExampleScenario',
  'GraphDefinition',
  'ImplementationGuide',
  'Library',
  'Measure',
  'MessageDefinition',
  'NamingSystem',
  'OperationDefinition',
  'PlanDefinition',
  'Questionnaire',
  'ResearchDefinition',
  'ResearchElementDefinition',
  'SearchParameter',
  'SpecimenDefinition',
  'StructureDefinition',
  'StructureMap',
  'SubscriptionTopic',
  'TerminologyCapabilities',
  'TestScript',
  'ValueSet',
};

/// The FHIRPath system types the definitions use for the value of a
/// primitive and for ids and urls (`http://hl7.org/fhirpath/System.String`).
const _systemTypePrefix = 'http://hl7.org/fhirpath/System.';

bool _isPrimitive(String type) =>
    type.startsWith(_systemTypePrefix) ||
    (type.isNotEmpty &&
        type[0] == type[0].toLowerCase() &&
        type[0] != type[0].toUpperCase());

/// The FHIR primitive a type stands for: itself, or for a FHIRPath system
/// type the FHIR primitive of the same name.
/// The FHIR type [type] of [element] stands for: a FHIRPath system type
/// by its structuredefinition-fhir-type extension, else [_primitiveName].
String _fhirTypeOf(ElementNode element, String type) {
  if (!type.startsWith(_systemTypePrefix)) return type;
  for (final t in element.types) {
    if (t.code != type) continue;
    for (final extension in t.node.getChildrenByName('extension')) {
      if (extension.getChildByName('url')?.primitiveValue == _fhirTypeUrl) {
        final value = extension.getChildByName('value')?.primitiveValue;
        if (value != null) return value;
      }
    }
  }
  return _primitiveName(type);
}

const _fhirTypeUrl =
    'http://hl7.org/fhir/StructureDefinition/structuredefinition-fhir-type';

String _primitiveName(String type) {
  if (!type.startsWith(_systemTypePrefix)) return type;
  final name = type.substring(_systemTypePrefix.length);
  return name[0].toLowerCase() + name.substring(1);
}

bool _fullMatch(String regex, String value) =>
    RegExp('^(?:${_asciiWhitespace(regex)})\$').hasMatch(value);

/// [regex] with `\s` and `\S` meaning what they mean where HL7's
/// validator runs the regex, Java's java.util.regex.Pattern with no flags:
/// `\s` is "A whitespace character: [ \t\n\x0B\f\r]" (Pattern javadoc),
/// ASCII only. Dart's `\s` also takes Unicode spaces, so a no-break space
/// failed the string regex `[ \r\n\t\S]+` (R4B CodeSystem examples,
/// contract-status). R4B datatypes.html (read 2026-12-06): the regexes
/// "are informative, not normative", and "The string regex has problems
/// with unicode - specifically, it might or might not allow unicode
/// whitespace to some degree depending on unicode support in the regex
/// engine being used."
String _asciiWhitespace(String regex) {
  const space = r' \t\n\x0B\f\r';
  // Every UTF-16 code unit but those six, for use inside a class.
  const notSpaceRanges = r'\x00-\x08\x0E-\x1F\x21-￿';
  final out = StringBuffer();
  var inClass = false;
  for (var i = 0; i < regex.length; i++) {
    final c = regex[i];
    if (c == r'\' && i + 1 < regex.length) {
      final next = regex[i + 1];
      i++;
      if (next == 's') {
        out.write(inClass ? space : '[$space]');
      } else if (next == 'S') {
        out.write(inClass ? notSpaceRanges : '[^$space]');
      } else {
        out
          ..write(c)
          ..write(next);
      }
      continue;
    }
    if (c == '[') inClass = true;
    if (c == ']') inClass = false;
    out.write(c);
  }
  return out.toString();
}

/// The regular expressions R4B publishes for its date types
/// (StructureDefinition-date.json, -dateTime.json, -instant.json, -time.json,
/// hl7.fhir.r4b.core#4.3.0, the `regex` extension on `<type>.value`), used
/// when the type's definition is not in the cache.
/// The number types' regexes, from hl7.fhir.r4b.core#4.3.0
/// (StructureDefinition-integer.json and the others, on `<type>.value`),
/// for when the type's definition is not in the cache.
const _numberRegexes = {
  'integer': '-?([0]|([1-9][0-9]*))',
  'decimal': r'-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?',
  'unsignedInt': '[0]|([1-9][0-9]*)',
  'positiveInt': '[1-9][0-9]*',
};

const _dateRegexes = {
  'date':
      '([0-9]([0-9]([0-9][1-9]|[1-9]0)|[1-9]00)|[1-9]000)(-(0[1-9]|1[0-2])'
      '(-(0[1-9]|[1-2][0-9]|3[0-1]))?)?',
  'dateTime':
      '([0-9]([0-9]([0-9][1-9]|[1-9]0)|[1-9]00)|[1-9]000)(-(0[1-9]|1[0-2])'
      '(-(0[1-9]|[1-2][0-9]|3[0-1])(T([01][0-9]|2[0-3]):[0-5][0-9]:'
      r'([0-5][0-9]|60)(\.[0-9]+)?(Z|(\+|-)((0[0-9]|1[0-3]):[0-5][0-9]|'
      '14:00)))?)?)?',
  'instant':
      '([0-9]([0-9]([0-9][1-9]|[1-9]0)|[1-9]00)|[1-9]000)-(0[1-9]|1[0-2])-'
      '(0[1-9]|[1-2][0-9]|3[0-1])T([01][0-9]|2[0-3]):[0-5][0-9]:'
      r'([0-5][0-9]|60)(\.[0-9]+)?(Z|(\+|-)((0[0-9]|1[0-3]):[0-5][0-9]|'
      '14:00))',
  'time': r'([01][0-9]|2[0-3]):[0-5][0-9]:([0-5][0-9]|60)(\.[0-9]+)?',
};

/// A constraint arrives as the definition's text; the value as the JSON
/// scalar. Both are compared as numbers when both parse as one, else as
/// their text (dates and times sort as text in FHIR's formats).
int _compareValues(Object value1, Object value2) {
  final n1 = value1 is num ? value1 : num.tryParse(value1.toString());
  final n2 = value2 is num ? value2 : num.tryParse(value2.toString());
  if (n1 != null && n2 != null) return n1.compareTo(n2);
  return value1.toString().compareTo(value2.toString());
}

/// HL7's Utilities.isWhitespace (hapifhir/org.hl7.fhir.core master).
bool _isHl7Whitespace(int c) =>
    c == 0x20 ||
    (c >= 0x09 && c <= 0x0D) ||
    const {
      0x85, 0xA0, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, //
      0x2006, 0x2007, 0x2008, 0x2009, 0x200A, 0x2028, 0x2029, 0x202F, //
      0x205F, 0x3000,
    }.contains(c);

final _letterOrDigit = RegExp(r'[\p{L}\p{Nd}]', unicode: true);

/// Java's Character.isLetterOrDigit, which Base64Util uses.
bool _isLetterOrDigit(int c) {
  if (c < 0x80) {
    return (c >= 0x30 && c <= 0x39) ||
        (c >= 0x41 && c <= 0x5A) ||
        (c >= 0x61 && c <= 0x7A);
  }
  return _letterOrDigit.hasMatch(String.fromCharCode(c));
}

/// The urls HL7's validator accepts with no definition: BuildExtensions'
/// constants (BuildExtensions.allConsts, which adds ExtensionUtilities'
/// own, none at hapifhir/org.hl7.fhir.core 89a4df6d), copied from
/// org.hl7.fhir.r5/.../utils/BuildExtensions.java at that commit.
const _buildExtensions = {
  'http://hl7.org/fhir/build/StructureDefinition/description',
  'http://hl7.org/fhir/build/StructureDefinition/title',
  'http://hl7.org/fhir/build/CodeSystem/example-type',
  'http://hl7.org/fhir/build/StructureDefinition/registered',
  'http://hl7.org/fhir/build/StructureDefinition/ig',
  'http://hl7.org/fhir/build/StructureDefinition/example-for',
  'http://hl7.org/fhir/build/StructureDefinition/path',
  'http://hl7.org/fhir/build/StructureDefinition/footer',
  'http://hl7.org/fhir/build/StructureDefinition/footer2',
  'http://hl7.org/fhir/build/StructureDefinition/entered-in-error-status',
  'http://hl7.org/fhir/build/StructureDefinition/proposed-order',
  'http://hl7.org/fhir/build/StructureDefinition/hint',
  'http://hl7.org/fhir/build/StructureDefinition/layout',
  'http://hl7.org/fhir/build/StructureDefinition/todo',
  'http://hl7.org/fhir/build/StructureDefinition/committee-notes',
  'http://hl7.org/fhir/build/StructureDefinition/uml-dir',
  'http://hl7.org/fhir/build/StructureDefinition/uml-break',
  'http://hl7.org/fhir/build/StructureDefinition/svg',
  'http://hl7.org/fhir/build/StructureDefinition/ocl',
  'http://hl7.org/fhir/build/StructureDefinition/fixed-name',
  'http://hl7.org/fhir/build/StructureDefinition/turtle',
  'http://hl7.org/fhir/build/StructureDefinition/name',
  'http://hl7.org/fhir/build/StructureDefinition/v2-map',
  'http://hl7.org/fhir/build/StructureDefinition/v3-map',
  'http://hl7.org/fhir/build/StructureDefinition/uri',
  'http://hl7.org/fhir/build/StructureDefinition/website',
  'http://hl7.org/fhir/build/StructureDefinition/email',
  'http://hl7.org/fhir/build/StructureDefinition/copyright',
  'http://hl7.org/fhir/build/StructureDefinition/status',
  'http://hl7.org/fhir/build/StructureDefinition/introduction',
  'http://hl7.org/fhir/build/StructureDefinition/notes',
  'http://hl7.org/fhir/build/StructureDefinition/code',
  'http://hl7.org/fhir/build/StructureDefinition/type',
  'http://hl7.org/fhir/build/StructureDefinition/explanation',
  'http://hl7.org/fhir/build/StructureDefinition/no-binding',
  'http://hl7.org/fhir/build/StructureDefinition/example',
  'content',
  'comment',
  'response',
  'list',
  'http://hl7.org/fhir/build/StructureDefinition/template',
  'http://hl7.org/fhir/StructureDefinition/elementdefinition-bindingName',
};

/// The FHIRPath engine one run shares, once made.
class _Engine {
  Future<FHIRPathEngine>? engine;

  /// The conformsTo() questions being answered (url and item), so one
  /// asked again while it is answered is caught.
  final Set<String> asking = {};

  /// The question found asked again, while the ones around it unwind.
  ConformanceUncheckable? cycle;
}

/// Java's Character.isWhitespace, which commons-lang StringUtils.isBlank
/// reads (HL7's checkPrimitive): the Unicode space, line and paragraph
/// separators but the no-break spaces (U+00A0, U+2007, U+202F), and tab,
/// line feed, U+000B, form feed, carriage return and U+001C to U+001F.
bool _isJavaWhitespace(int c) =>
    (c >= 0x09 && c <= 0x0D) ||
    (c >= 0x1C && c <= 0x20) ||
    c == 0x1680 ||
    (c >= 0x2000 && c <= 0x2006) ||
    (c >= 0x2008 && c <= 0x200A) ||
    c == 0x2028 ||
    c == 0x2029 ||
    c == 0x205F ||
    c == 0x3000;

/// How many paths an extension-context message lists.
const int _listedPaths = 100000;

/// HL7's ExtensionDefinitions.EXT_ADDITIONAL_RESOURCE.
const _additionalResource =
    'http://hl7.org/fhir/tools/StructureDefinition/additional-resource';

/// The last step of an element path (`value[x]` of `Observation.value[x]`).
String _tail(String path) => path.substring(path.lastIndexOf('.') + 1);

/// Why HL7's parser does not read a position of a primitive.
enum _Unread {
  /// The value is not a JSON boolean, number or string.
  notSimple,

  /// The `_` partner is not a JSON object.
  partnerNotObject,

  /// Neither the value nor the partner is there.
  empty,

  /// An array's item is a string not in quotes (lenient parsing).
  unquoted,
}

/// How a resource is held in the one around it: HL7's SpecialElement, as
/// localResolve reads it.
enum _Held {
  none,
  contained,
  entry,
  outcome,
  issues,
  parameter,
  other;

  /// How a value of [element] (a resource) is held, by the element's base
  /// path.
  /// HL7's SpecialElement.toHuman (Element.java, org.hl7.fhir.core
  /// 7.0.2). LOGICAL, a resource in a logical model, is not told apart
  /// here.
  String get human => switch (this) {
    contained => 'contained',
    entry => 'entry',
    outcome => 'outcome',
    issues => 'issues',
    parameter => 'parameter',
    _ => '??',
  };

  static _Held of(ElementNode element) {
    final path =
        element.node
            .getChildByName('base')
            ?.getChildByName('path')
            ?.primitiveValue ??
        element.path;
    if (path.endsWith('.contained')) return contained;
    if (path == 'Bundle.entry.resource') return entry;
    // SpecialElement.fromProperty: Bundle's outcome and issues.
    if (path == 'Bundle.entry.response.outcome') return outcome;
    if (path == 'Bundle.issues') return issues;
    if (path == 'Parameters.parameter.resource') return parameter;
    return other;
  }
}
