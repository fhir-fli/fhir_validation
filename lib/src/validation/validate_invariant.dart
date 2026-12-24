import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_path/fhir_path.dart';
import 'package:fhir_validation/fhir_validation.dart';
import 'package:fhir_validation/src/utils/defined_json_node.dart';
import 'package:fhir_validation/src/validation/expression_fixer.dart';

/// Validates the invariants of a [Node] against the corresponding
/// [ElementNode].
Future<ValidationResults> validateInvariants({
  required ValidationModel<FhirNode> model,
  required Node node,
  required ElementNode element,
  required ValidationResults results,
  String? url,
  required ResourceCache resourceCache,
  ObjectNode? root,
  Map<String, ElementNode>? elements,
  PropertyNode? partner,
  Future<FHIRPathEngine>? engine,
  // Positions of a repeating primitive that HL7's parser did not read
  // (JsonParser.parseChildPrimitiveInstance): no element, so no context.
  Set<int> skip = const {},
}) async {
  final constraints = element.constraints;
  if (constraints.isEmpty) return results;
  // A primitive's `_name` part ([partner]: its id and extensions) is part
  // of the same element: HL7's JsonParser joins `name` and `_name`, and
  // InstanceValidator.checkInvariants runs on the joined element. [node]
  // is [partner] itself when the primitive has no value.
  final partnerOnly = identical(node, partner);

  // A choice of type, `value[x]`: the one type the property's name gives
  // (`valueString` is a string). Built as each of its types in turn, every
  // type but one failed, and each failure was reported.
  final typeCodes =
      element.path.endsWith('[x]')
          ? [
            if (findCode(
                  element,
                  _withoutUnderscore(
                    node.path,
                  ).replaceAll(RegExp(r'\[\d+\]$'), ''),
                )
                case final String code)
              code,
          ]
          : typeCodesOf(element, elements);
  if (typeCodes.isEmpty || element.path.isEmpty) {
    results.addResult(
      node,
      'Element type or path is missing for node: ${node.path}',
      Severity.error,
    );
    return results;
  }

  final value = partnerOnly ? null : _valueOf(node, element);
  final parts =
      partner == null
          ? null
          : (_nodeToMap(partner) as Map<String, dynamic>)[partner.key!.value];
  // A repeating element is constrained item by item: a constraint's
  // context is one instance of the element (ElementDefinition.constraint;
  // HL7's InstanceValidator checks the invariants of each element it
  // walks). A repeating primitive's two arrays line up by position, a null
  // holding the place of a missing value or `_name` part (R4B json.html
  // 2.6.2.3); a place with neither is no element.
  final items = <(Node, Object?, Map<String, dynamic>?)>[];
  if (value is List || parts is List) {
    final values = value is List ? value : const <Object?>[];
    final partList = parts is List ? parts : const <Object?>[];
    for (var i = 0; i < values.length || i < partList.length; i++) {
      final v = i < values.length ? values[i] : null;
      final p = i < partList.length ? _part(partList[i]) : null;
      // A null with no `_name` part beside it is not a value; the structure
      // checks report it.
      if (v == null && p == null) continue;
      if (skip.contains(i)) continue;
      final itemNode =
          v != null || partnerOnly
              ? _itemNode(node, i)
              : (partner == null ? null : _itemNode(partner, i));
      items.add((itemNode ?? node, v, p));
    }
  } else {
    final p = _part(parts);
    if (value != null || p != null) items.add((node, value, p));
  }

  for (final (itemNode, itemValue, part) in items) {
    // The value joined with its `_name` part, as the model builds a
    // primitive from JSON (`{'value': ..., '_value': {...}}`); a value the
    // model refuses that way is tried as the value alone, as before.
    var context =
        part == null
            ? null
            : _contextFor(
              model,
              itemNode,
              element,
              typeCodes,
              {'value': itemValue, '_value': part},
              itemValue == null ? results : ValidationResults(),
              elements,
            );
    if (context == null && (part == null || itemValue != null)) {
      context = _contextFor(
        model,
        itemNode,
        element,
        typeCodes,
        itemValue,
        results,
        elements,
      );
    }
    // A value that could not be built has had its problem reported; its
    // constraints cannot be evaluated, and saying so for each one only
    // repeats that problem.
    if (context == null) continue;
    final resources =
        root == null
            ? null
            : _resourcesOf(
              model,
              root,
              itemNode,
              ownDefinition: !element.path.contains('.'),
            );
    for (final constraint in constraints) {
      // HL7's checkInvariant never evaluates dom-3 ("it takes too long
      // (and is wrong)") and enforces it in code instead
      // (checkContainedReferences; instance_walker.dart _orphans).
      if (constraint.key == 'dom-3') continue;
      final published = constraint.expression;
      if (published != null) {
        // As HL7's validator evaluates it (expression_fixer.dart).
        final expression = fixedExpression(
          published,
          constraint.key,
          model.fhirVersion,
        );
        final bool holds;
        try {
          holds = await _evaluateConstraint(
            await (engine ?? engineFor(model, resourceCache)),
            context,
            expression,
            resource: resources?.resource,
            rootResource: resources?.rootResource,
          );
        } on Object catch (e) {
          // An expression the engine cannot evaluate is reported, not
          // thrown: one constraint must not end the whole validation.
          results.addResult(
            itemNode,
            withUrlIfExists(
              'Constraint ${constraint.key ?? expression} could not be '
              'evaluated: $e',
              url,
            ),
            Severity.error,
          );
          continue;
        }
        if (!holds) {
          results.addResult(
            itemNode,
            withUrlIfExists(_failed(constraint), url),
            _severity(constraint),
          );
        }
      } else {
        results.addResult(
          itemNode,
          withUrlIfExists('Invariant violation: ${constraint.human}', url),
          Severity.information,
        );
      }
    }
  }
  return results;
}

/// Whether [expression] gives one boolean true when evaluated on [node], a
/// value of [element], with `%resource` and `%rootResource` set as for
/// constraints. Used to test a value against a slice
/// (slicing.dart), as HL7's InstanceValidator.evaluateSlicingExpression
/// does with fpe.evaluateToBoolean. A value the model cannot build is no
/// match; the problem with it is reported where the walk finds it.
Future<bool> evaluatesTrue({
  required ValidationModel<FhirNode> model,
  required ResourceCache resourceCache,
  required Node node,
  required ElementNode element,
  required String expression,
  ObjectNode? root,
  Map<String, ElementNode>? elements,
  Future<FHIRPathEngine>? engine,
}) async {
  // A primitive given only by its `_name` part (an id or extensions, no
  // value) is still a value of its type, as HL7's JsonParser joins `name`
  // and `_name` into one element: it is that primitive with no value.
  final partnerOnly = node.path.split('.').last.startsWith('_');
  final path = _withoutUnderscore(node.path);
  final typeCodes =
      element.path.endsWith('[x]')
          ? [
            if (findCode(element, path.replaceAll(RegExp(r'\[\d+\]$'), ''))
                case final String code)
              code,
          ]
          : typeCodesOf(element, elements);
  final context = _contextFor(
    model,
    node,
    element,
    typeCodes,
    partnerOnly ? {'_value': _nodeToMap(node)} : _valueOf(node, element),
    ValidationResults(),
    elements,
  );
  if (context == null) return false;
  final resources =
      root == null
          ? null
          : _resourcesOf(
            model,
            root,
            node,
            ownDefinition: !element.path.contains('.'),
          );
  return _evaluateConstraint(
    await (engine ?? engineFor(model, resourceCache)),
    context,
    expression,
    resource: resources?.resource,
    rootResource: resources?.rootResource,
  );
}

/// A failed constraint's message: its text, and its key as HL7 names it
/// (`Constraint failed: <key>: '<human>'`, Messages.properties INV_FAILED).
String _failed(ElementConstraint constraint) {
  final key = constraint.key;
  return 'Invariant violation: ${constraint.human}'
      '${key == null ? '' : ' ($key)'}';
}

/// The level a failed constraint is reported at, as HL7's
/// InstanceValidator.checkInvariant (hapifhir/org.hl7.fhir.core master
/// f6d3c306): a best-practice constraint at the bpWarnings setting, whose
/// default (ValidatorSettings) is a warning; otherwise `error` is an error
/// and `warning` a warning. A constraint with neither keeps the old level.
Severity _severity(ElementConstraint constraint) {
  if (constraint.isBestPractice) return Severity.warning;
  return switch (constraint.severity) {
    'error' => Severity.error,
    'warning' => Severity.warning,
    _ => Severity.information,
  };
}

/// [path] with the `_` of a primitive's `_name` part taken off its last
/// segment (`Patient._birthDate` is `Patient.birthDate`).
String _withoutUnderscore(String path) {
  final dot = path.lastIndexOf('.');
  return path.startsWith('_', dot + 1)
      ? '${path.substring(0, dot + 1)}${path.substring(dot + 2)}'
      : path;
}

/// One item of a `_name` part: its id and extensions, or null when it
/// holds nothing (a placeholder null, or an empty object, which the
/// structure checks report).
Map<String, dynamic>? _part(Object? item) =>
    item is Map<String, dynamic> && item.isNotEmpty ? item : null;

/// The JSON value [node] holds for [element]: a property's value, or the
/// node itself.
Object? _valueOf(Node node, ElementNode element) {
  final dynamic raw = _nodeToMap(node);
  // A choice of type is held under its typed name (`valueString`), never
  // under `value[x]`.
  var key = element.path.split('.').last;
  if (key.endsWith('[x]')) {
    key = node.path.split('.').last.replaceAll(RegExp(r'\[\d+\]$'), '');
  }
  return raw is Map<String, dynamic> ? raw[key] ?? raw : raw;
}

/// The node of item [index] of a repeating [node], when it has one.
Node? _itemNode(Node node, int index) {
  final list = node is PropertyNode ? node.value : node;
  return list is ArrayNode && index < list.children.length
      ? list.children[index]
      : null;
}

/// [extractedContext] as a FHIRPath context of [element]'s type, or null
/// after reporting why it cannot be one.
FhirNode? _contextFor(
  ValidationModel<FhirNode> model,
  Node node,
  ElementNode element,
  List<String> typeCodes,
  Object? extractedContext,
  ValidationResults results,
  Map<String, ElementNode>? elements,
) {
  if (extractedContext is Map<String, dynamic>) {
    // An element typed Element or BackboneElement is a structure defined
    // inline by this element (DataRequirement.codeFilter,
    // Questionnaire.item). Built as that base type it keeps only id and
    // extensions, so its constraints would see none of its own children
    // (measured: drq-1 failed on every codeFilter that has a path). Its
    // constraints are evaluated over the JSON as written, as HL7's
    // validator evaluates them over its own element tree. Such a structure
    // may have a property named resourceType of its own
    // (ExampleScenario.instance) and is still not a resource.
    for (final code in typeCodes) {
      if (code == 'Element' || code == 'BackboneElement') {
        final reference = element.contentReference;
        final defining =
            reference == null
                ? element
                : elements?[reference.substring(reference.indexOf('#') + 1)] ??
                    element;
        return elements == null
            ? JsonNode(extractedContext, code)
            : DefinedJsonNode(
              extractedContext,
              code,
              path: defining.path,
              elements: elements,
            );
      }
    }
    // A resource: the one being validated, a contained one, a Bundle
    // entry's. It is the same object as %resource and %rootResource, so
    // `%rootResource != $this` (dom-6, as HL7 evaluates it) compares a
    // resource with itself. Built twice, the two copies were compared
    // field by field, and fhir_r4 0.14 throws comparing a dateTime that has
    // only an extension (ActivityDefinition example, timingTiming.event).
    // A resource the model refuses is evaluated over its JSON; its problem
    // is reported where the structure checks find it.
    if (extractedContext['resourceType'] is String) {
      final value = node is PropertyNode ? node.value : node;
      return _asResource(model, value ?? node);
    }
  }

  var reported = false;
  for (final code in typeCodes) {
    try {
      final context = model.fromType(extractedContext, code);
      if (context != null) {
        return context;
      }
    } on Object catch (e) {
      // A complex value the model refuses because one of its parts is
      // invalid: that part was validated first and its problem reported.
      if (_aPartWasReported(node, results)) return null;
      // Whatever the model throws for a value it cannot build.
      results.addResult(
        node,
        'Type conversion failed: Unable to convert '
        '${extractedContext.runtimeType} '
        'to FHIR type "$code". Error: $e',
        Severity.error,
      );
      reported = true;
    }
  }

  // A primitive the model will not build (a narrative it refuses, a date it
  // cannot parse) is still its JSON value and its type, so its constraints
  // are evaluated over the value as written, as HL7's validator evaluates
  // them over its own element tree whatever a model makes of the value
  // (txt-1 on a narrative with a javascript: link). Whether the value
  // itself is valid is the primitive checks' question.
  for (final code in typeCodes) {
    if (_isPrimitiveType(code) && _isJsonScalar(extractedContext)) {
      return JsonNode(extractedContext, code);
    }
  }

  if (!reported) {
    results.addResult(
      node,
      withUrlIfExists(
        'Unable to determine context type for node: ${node.path}',
        element.contentReference,
      ),
      Severity.warning,
    );
  }
  return null;
}

/// FHIR names its primitive types in lower case (`string`, `xhtml`) and
/// its complex types and resources with a capital (`Narrative`).
bool _isPrimitiveType(String code) =>
    code.isNotEmpty &&
    code[0] == code[0].toLowerCase() &&
    code[0] != code[0].toUpperCase();

bool _isJsonScalar(Object? value) =>
    value is String || value is num || value is bool;

/// Whether a result is already recorded inside [node].
bool _aPartWasReported(Node node, ValidationResults results) {
  final prefix = '${node.path}.';
  // A required part that is missing is reported at the node itself.
  return results.results.any((r) => r.path.startsWith(prefix)) ||
      results.missingResults.any((r) => r.path == node.path);
}

/// A FHIRPath engine over the version's binding and the same cache the rest
/// of the validation reads. One validation makes one and evaluates every
/// constraint with it, as HL7's InstanceValidator keeps one FHIRPathEngine
/// (its `fpe`) for the whole validation; one was built for every
/// constraint.
///
/// [host] answers conformsTo() (ValidatorHostServices); without one the
/// engine cannot evaluate it.
Future<FHIRPathEngine> engineFor(
  ValidationModel<FhirNode> model,
  ResourceCache resourceCache, {
  IEvaluationContext? host,
}) => FHIRPathEngine.create(
  FhirWorkerContext(binding: model.pathBinding, resourceCache: resourceCache),
  host,
);

Future<bool> _evaluateConstraint(
  FHIRPathEngine engine,
  FhirNode context,
  String expression, {
  FhirNode? resource,
  FhirNode? rootResource,
}) async {
  // Evaluate the FHIRPath expression using the context, with %resource and
  // %rootResource set as the FHIRPath spec defines them for invariants:
  // the resource that contains the element (a contained resource for its
  // own elements) and the resource being validated.
  final result = await engine.evaluateWithContext(
    null,
    resource ?? (context.isResource ? context : null),
    rootResource ?? resource ?? (context.isResource ? context : null),
    context,
    engine.parse(expression),
  );

  // Check if the result satisfies the constraint: one boolean true.
  return result.length == 1 &&
      result.first.isPrimitive &&
      result.first.primitiveValue == 'true';
}

/// Converts a [Node] to a [Map] for use as a FHIRPath context.
dynamic _nodeToMap(Node node) {
  if (node is LiteralNode) {
    return node.value;
  } else if (node is ObjectNode) {
    return _objectNodeToMap(node);
  } else if (node is ArrayNode) {
    return _arrayNodeToList(node);
  } else if (node is PropertyNode) {
    if (node.key?.value == null) {
      throw Exception('PropertyNode key is null');
    }
    return <String, dynamic>{node.key!.value: _nodeToMap(node.value!)};
  }
  throw Exception('Unknown node type: ${node.runtimeType}');
}

Map<String, dynamic> _objectNodeToMap(ObjectNode node) {
  final map = <String, dynamic>{};
  for (final property in node.children) {
    if (property.key?.value == null) {
      throw Exception('PropertyNode key is null');
    }
    // HL7's element tree holds the first property of a name only
    // (JsonParser.getJsonPropertyByName); later ones are not read. Its
    // resourceType is the last (JsonObject.get, last duplicate wins).
    final key = property.key!.value;
    if (key == 'resourceType') {
      map[key] = _nodeToMap(property.value!);
    } else {
      map.putIfAbsent(key, () => _nodeToMap(property.value!));
    }
  }
  return map;
}

List<dynamic> _arrayNodeToList(ArrayNode node) {
  return node.children.map(_nodeToMap).toList();
}

/// The resources built for one validation run, by the AST node they came
/// from, so each is built once.
final Expando<FhirNode> _built = Expando('resource');

/// [json] as the model's resource, or as plain JSON when the model refuses
/// it (the problem is reported where the structure check finds it).
FhirNode _asResource(ValidationModel<FhirNode> model, Node node) {
  final cached = _built[node];
  if (cached != null) return cached;
  final json = _nodeToMap(node) as Map<String, dynamic>;
  // The resource validated is read as the type of its definition (its
  // path, set by the engine's parse), which a resourceDefinition may make
  // another than its resourceType's (HL7's JsonParser.parse, name =
  // sd.getType()).
  if (node.parent == null &&
      json['resourceType'] is String &&
      json['resourceType'] != node.path) {
    json['resourceType'] = node.path;
  }
  FhirNode built;
  try {
    built = model.fromJson(json);
  } on Object {
    // Without a resourceType (an AST built by hand) the node's own path
    // names the type: the root's path is its resource type.
    final type = json['resourceType'];
    built = JsonNode(json, type is String ? type : node.path);
  }
  return _built[node] = built;
}

/// `%resource` and `%rootResource` for [node]. R4B fhirpath.html 2.9.1.4
/// (read 2026-12-06): "%resource // the resource that contains the
/// original node that is in %context", "%rootResource // the container
/// resource for the resource identified by %resource".
///
/// As HL7's validator sets them (ValidationContext, hapifhir/
/// org.hl7.fhir.core master): a resource in a Bundle entry, response
/// outcome or issues, or in a Parameters parameter, starts afresh, both
/// variables being that resource (forEntry; SpecialElement.fromProperty
/// names these); a contained resource is %resource and the resource it is
/// contained in is %rootResource (forContained). Read as the Bundle,
/// every StructureDefinition in a Bundle failed sdf-8 and sdf-8a, which
/// compare its elements with %resource.type.
///
/// A contained resource is %resource for its own constraints too: HL7
/// validates it with forContained(element) (InstanceValidator), so obs-7,
/// which compares `component.code` with `%resource.code`, is checked
/// against the contained Observation, not the resource around it.
///
/// A constraint on the element that holds a resource (`Patient.contained`,
/// `Bundle.entry.resource`) is checked while the walk is still in the
/// resource around it, so that resource is %resource and the held one is
/// only %context ([ownDefinition] false). HL7's contained-invariant and
/// bundle-invariant cases (fhir-test-cases validator suite, both valid)
/// assert exactly this: cont-1 on Patient.contained wants %resource and
/// %rootResource Patient, variables-test on Bundle.entry.resource wants
/// both Bundle, while cont-2 on Patient.contained.name wants %resource
/// Practitioner.
({FhirNode resource, FhirNode rootResource}) _resourcesOf(
  ValidationModel<FhirNode> model,
  ObjectNode root,
  Node node, {
  bool ownDefinition = true,
}) {
  Node resource = root;
  Node rootResource = root;
  final path = node.path;
  for (final m in RegExp(
    r'\.(contained|resource|outcome|issues)(\[\d+\])?',
  ).allMatches(path)) {
    if (m.end < path.length && path[m.end] != '.') continue;
    if (m.end == path.length && !ownDefinition) continue;
    final contained = m.group(1) == 'contained';
    final found = _nodeAt(root, path.substring(0, m.end));
    final value = found is PropertyNode ? found.value : found;
    if (value is! ObjectNode ||
        !value.children.any((c) => c.key?.value == 'resourceType')) {
      continue;
    }
    if (contained) {
      rootResource = resource;
    } else {
      rootResource = value;
    }
    resource = value;
  }
  return (
    resource: _asResource(model, resource),
    rootResource: _asResource(model, rootResource),
  );
}

/// The node of [root]'s tree whose path is [path], or null.
Node? _nodeAt(Node root, String path) {
  if (root.path == path) return root;
  final children = switch (root) {
    ObjectNode() => root.children,
    ArrayNode() => root.children,
    PropertyNode() => [if (root.value != null) root.value!],
    _ => const <Node>[],
  };
  for (final child in children) {
    if (path == child.path || path.startsWith(child.path)) {
      final found = _nodeAt(child, path);
      if (found != null) return found;
    }
  }
  return null;
}
