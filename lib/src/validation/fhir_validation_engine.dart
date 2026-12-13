import 'dart:convert';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_path/fhir_path.dart' show typeCodeCanonical;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:fhir_validation/src/snapshot/snapshot_cache.dart';
import 'package:fhir_validation/src/utils/json_type_name.dart';
import 'package:http/http.dart';

/// A modular FHIR Validator over one version's [ValidationModel].
class FhirValidationEngine {
  /// Creates the validator over [model].
  const FhirValidationEngine(
    this.model, {
    this.allowExamples = false,
    this.allowComments = false,
    this.validateContains = ContainedPolicy.checkValid,
  });

  /// The version whose rules and definitions this validator applies.
  final ValidationModel<FhirNode> model;

  /// Whether example urls are let through unresolved, as HL7's validator
  /// setting allowExamples (ValidatorSettings; hapifhir/org.hl7.fhir.core
  /// InstanceValidator): an extension whose definition is not found is
  /// accepted when its url contains example.org or acme.com. HL7 also
  /// consults it when resolving references, canonicals and code systems,
  /// checks this validator does not make. Off by default,
  /// as in HL7's validator; HL7's own test runner turns it on unless a test
  /// says `"examples": false` (ValidationTests.java).
  final bool allowExamples;

  /// Whether `//` comments in a resource's JSON are let through, as HL7's
  /// validator setting allowComments (InstanceValidator.setAllowComments,
  /// which sets it on its JsonParser; hapifhir/org.hl7.fhir.core 89a4df6d).
  /// HL7's parser reads every resource leniently, comments included, and
  /// reports each one ("Comments are not allowed in JSON") unless this is
  /// on. Off by default, as in HL7's validator; HL7's own test runner turns
  /// it on when a test says `"allow-comments": true` (ValidationTests.java).
  final bool allowComments;

  /// How the resources held inside the one validated are checked, as
  /// HL7's policy advisor answers policyForContained (ContainedPolicy).
  /// [ContainedPolicy.checkValid] by default, as HL7's validator; HL7's
  /// own test runner uses what a test's `validateContains` says
  /// (ValidationTests.java).
  final ContainedPolicy validateContains;

  /// Validate a FHIR resource from a JSON string
  Future<ValidationResults> validateFhirString({
    required String structureToValidate,
    Client? client,
    FhirNode? structureDefinition,
    ResourceCache? resourceCache,
  }) async {
    // Only the parse belongs in the try. Validation itself used to sit in
    // here too, returned without await, so its exceptions escaped the catch
    // entirely — and awaiting it without moving it would have been worse,
    // reporting a genuine validation failure as 'Failed to parse resource
    // JSON'. The try now covers exactly what its message claims.
    //
    // Read as HL7's JsonParser reads it: leniently (comments, missing and
    // extra commas, words not in quotes; Settings.json5), what is not JSON
    // reported by the walk, and nested no deeper than MAX_JSON_DEPTH,
    // checked before the parse descends.
    final Node node;
    try {
      node = parse(
        structureToValidate,
        Settings(json5: true, maxDepth: _maxJsonDepth),
        '',
      );
    } on JSONASTException catch (e) {
      return ValidationResults()..addResult(
        null,
        'Failed to parse resource JSON: ${e.rawMessage}',
        Severity.error,
      );
    }
    if (node is! ObjectNode) {
      // HL7's JsonParser.parseSource: a resource is an object.
      return ValidationResults()..addResult(
        null,
        'Failed to parse resource JSON: Unexpected content at start of '
        'JSON: ${_tokenTypeName(node)}',
        Severity.error,
      );
    }
    // The string's own tree is what is walked: decoding and encoding it
    // again would lose a decimal's written text (`4.50` came back `4.5`,
    // so a value fixed to 4.5 matched) and the lines and columns results
    // give.
    return _validate(
      _jsonOf(node)! as Map<String, dynamic>,
      structureToValidate,
      parsed: node,
      structureDefinition: structureDefinition,
      resourceCache: resourceCache,
      client: client,
    );
  }

  /// Validate a FHIR resource from a JSON map.
  ///
  /// [resourceCache] is where every StructureDefinition, ValueSet, CodeSystem
  /// and profile referenced by the resource is looked up. **Supply one.** The
  /// default is a [CanonicalResourceCache], which is an empty in-memory map
  /// that fetches nothing, so with the default this validates a resource of
  /// type X by reporting "No StructureDefinition found for resourceType: X",
  /// and a resource whose elements are bound to a value set throws
  /// "Resource not found at `<url>`". A caller with a store of canonicals — a
  /// server's own database, a package folder — passes a [ResourceCache] over
  /// it and validation works offline.
  ///
  /// A map holds numbers, not their text: a decimal written `4.50` is the
  /// number 4.5 here. [validateFhirString] keeps the text.
  Future<ValidationResults> validateFhirMap({
    required Map<String, dynamic> structureToValidate,
    Client? client,
    FhirNode? structureDefinition,
    ResourceCache? resourceCache,
  }) => _validate(
    structureToValidate,
    null,
    structureDefinition: structureDefinition,
    resourceCache: resourceCache,
    client: client,
  );

  /// Validates [structureToValidate], walked from [parsed] (the tree of
  /// [source]) when given, else from the map encoded.
  Future<ValidationResults> _validate(
    Map<String, dynamic> structureToValidate,
    String? source, {
    ObjectNode? parsed,
    Client? client,
    FhirNode? structureDefinition,
    ResourceCache? resourceCache,
  }) async {
    final results = ValidationResults();
    // HL7's JsonParser (org.hl7.fhir.utilities json.parser, MAX_JSON_DEPTH):
    // objects and arrays nested more than 500 deep are refused, "well above
    // any legitimate FHIR resource, but low enough to fail cleanly ...
    // rather than a StackOverflowError".
    if (_nestingDepth(structureToValidate) > _maxJsonDepth) {
      return results..addResult(
        null,
        'Failed to parse resource JSON: Exceeded maximum JSON nesting depth '
        'of $_maxJsonDepth',
        Severity.error,
      );
    }
    // Every StructureDefinition is read with its snapshot: one held as a
    // differential only gets one generated, as HL7's validator does
    // (snapshot_cache.dart).
    final cache = SnapshotResourceCache.over(
      resourceCache ?? CanonicalResourceCache(client: client),
      model,
    );
    final resourceType = structureToValidate['resourceType'];
    final resourceDefinition = structureToValidate['resourceDefinition'];
    // HL7's JsonParser.parse reads resourceDefinition before resourceType:
    // when the resourceType stops the walk, its problems are still told
    // (the walker tells them otherwise).
    Future<void> resourceDefinitionProblems() async {
      if (!structureToValidate.containsKey('resourceDefinition')) return;
      if (resourceDefinition is! String) {
        results.addResult(
          null,
          resourceDefinitionWrongType(jsonTypeName(resourceDefinition)),
          Severity.error,
        );
      } else if (await cache.getStructureDefinition(resourceDefinition) ==
          null) {
        results.addResult(
          null,
          resourceDefinitionUnknown(resourceDefinition),
          Severity.error,
        );
      }
    }

    // HL7's JsonParser: RESOURCETYPE_PROPERTY_WRONG_TYPE (fatal there) for
    // a resourceType present with any JSON type but a string, null
    // included: HL7's rt is then a JsonNull, not absent.
    if (structureToValidate.containsKey('resourceType') &&
        resourceType is! String) {
      await resourceDefinitionProblems();
      return results..addResult(
        null,
        resourceTypeWrongType(jsonTypeName(resourceType)),
        Severity.error,
      );
    }
    final type = resourceType as String?;
    if (type == null) {
      await resourceDefinitionProblems();
      return results
        ..addResult(null, 'ResourceType is missing', Severity.error);
    }

    // Fetch or use provided StructureDefinition, at the canonical the
    // resource type names (typeCodeCanonical has the spec rule).
    // HL7's JsonParser.parse: the definition a resourceDefinition names,
    // when it names one, else its resourceType's (the walker reports a
    // resourceDefinition it cannot use).
    final named =
        resourceDefinition is String
            ? await cache.getStructureDefinition(resourceDefinition)
            : null;
    final sd =
        structureDefinition == null
            ? named ??
                await cache.getStructureDefinition(typeCodeCanonical(type))
            : await cache.withSnapshot(structureDefinition);

    if (sd == null) {
      return results..addResult(
        null,
        'No StructureDefinition found for resourceType: $type',
        Severity.error,
      );
    }

    // Begin validation
    return _evaluateResource(
      source: source ?? jsonEncode(structureToValidate),
      parsed: parsed,
      structureDefinition: sd,
      // HL7's JsonParser.parse: the resource is read as the type of the
      // definition its resourceDefinition names, when it names one (name =
      // sd.getType()), whatever profile it is then checked against.
      type: switch (named?.getChildByName('type')?.primitiveValue) {
        final String t => t,
        _ => type,
      },
      resourceCache: cache,
    );
  }

  /// Evaluate a resource against its StructureDefinition
  Future<ValidationResults> _evaluateResource({
    required String source,
    ObjectNode? parsed,
    required FhirNode structureDefinition,
    required String type,
    required ResourceCache resourceCache,
  }) async {
    final results = ValidationResults();
    Node node;
    if (parsed != null) {
      node = _pathed(parsed, type);
    } else {
      try {
        node = parse(source, Settings(), type);
      } on JSONASTException catch (e) {
        return results..addResult(
          null,
          'Failed to parse resource JSON: ${e.rawMessage}',
          Severity.error,
        );
      }
    }
    if (node is! ObjectNode) {
      return results..addResult(
        null,
        'Root node must be an ObjectNode',
        Severity.error,
      );
    }

    // One walk makes every check, element by element, down through data
    // types and the resources held inside this one (instance_walker.dart).
    await walkResource(
      model: model,
      resourceCache: resourceCache,
      node: node,
      results: results,
      checks: InstanceCheck.values.toSet(),
      structureDefinition: structureDefinition,
      allowExamples: allowExamples,
      allowComments: allowComments,
      containedPolicy: validateContains,
    );
    return results;
  }
}

/// HL7's JsonParser.MAX_JSON_DEPTH.
const _maxJsonDepth = 500;

/// How deep objects and arrays are nested in [json], the outermost
/// counting 1, as HL7's parseDepth counts; walked without recursion.
int _nestingDepth(Object? json) {
  var deepest = 0;
  final stack = <(Object?, int)>[(json, 1)];
  while (stack.isNotEmpty) {
    final (node, depth) = stack.removeLast();
    final Iterable<Object?> children;
    if (node is Map) {
      children = node.values;
    } else if (node is List) {
      children = node;
    } else {
      continue;
    }
    if (depth > deepest) deepest = depth;
    if (deepest > _maxJsonDepth) return deepest;
    for (final c in children) {
      stack.add((c, depth + 1));
    }
  }
  return deepest;
}

/// The name HL7's JsonLexer.TokenType gives the first token of [node].
String _tokenTypeName(Node node) => switch (node) {
  ObjectNode() => 'Open',
  ArrayNode() => 'OpenArray',
  LiteralNode(value: null) => 'Null',
  LiteralNode(value: bool()) => 'Boolean',
  LiteralNode(value: num()) => 'Number',
  _ => 'String',
};

/// The JSON value [node] holds, a later property of the same name taking
/// the place of an earlier one, as `jsonDecode` has it. Its depth is
/// bounded by the parse's maxDepth.
Object? _jsonOf(Node? node) => switch (node) {
  ObjectNode(:final children) => <String, dynamic>{
    for (final p in children)
      if (p.key != null) p.key!.value: _jsonOf(p.value),
  },
  ArrayNode(:final children) => [for (final c in children) _jsonOf(c)],
  LiteralNode(:final value) => value,
  _ => null,
};

/// [node] with each value's path under [type], as parse names them: the
/// object itself [type], a property `type.name`, an array's items
/// `path[i]`. Walked without recursion.
ObjectNode _pathed(ObjectNode node, String type) {
  final stack = <(Node, String)>[(node, type)];
  while (stack.isNotEmpty) {
    final (n, path) = stack.removeLast();
    n.path = path;
    switch (n) {
      case ObjectNode(:final children):
        for (final p in children) {
          final key = p.key?.value;
          if (key == null) continue;
          p.path = '$path.$key';
          if (p.value case final Node v) stack.add((v, p.path));
        }
      case ArrayNode(:final children):
        for (var i = 0; i < children.length; i++) {
          stack.add((children[i], '$path[$i]'));
        }
      default:
    }
  }
  return node;
}
