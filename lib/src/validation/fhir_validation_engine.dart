import 'dart:convert';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_path/fhir_path.dart' show typeCodeCanonical;
import 'package:fhir_validation/fhir_validation.dart';
import 'package:http/http.dart';

/// A modular FHIR Validator over one version's [ValidationModel].
class FhirValidationEngine {
  /// Creates the validator over [model].
  const FhirValidationEngine(this.model);

  /// The version whose rules and definitions this validator applies.
  final ValidationModel<FhirNode> model;

  /// Validate a FHIR resource from a JSON string
  Future<ValidationResults> validateFhirString({
    required String structureToValidate,
    Client? client,
    FhirNode? structureDefinition,
    ResourceCache? resourceCache,
  }) async {
    // Only the decode belongs in the try. Validation itself used to sit in
    // here too, returned without await, so its exceptions escaped the catch
    // entirely — and awaiting it without moving it would have been worse,
    // reporting a genuine validation failure as 'Failed to parse resource
    // JSON'. The try now covers exactly what its message claims.
    Map<String, dynamic> resourceMap;
    try {
      resourceMap = json.decode(structureToValidate) as Map<String, dynamic>;
    } on FormatException catch (e) {
      final results = ValidationResults();
      return results..addResult(
        null,
        'Failed to parse resource JSON: $e',
        Severity.error,
      );
    }
    return validateFhirMap(
      structureToValidate: resourceMap,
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
  Future<ValidationResults> validateFhirMap({
    required Map<String, dynamic> structureToValidate,
    Client? client,
    FhirNode? structureDefinition,
    ResourceCache? resourceCache,
  }) async {
    final type = structureToValidate['resourceType'] as String?;
    final results = ValidationResults();
    final cache = resourceCache ?? CanonicalResourceCache(client: client);

    if (type == null) {
      return results
        ..addResult(null, 'ResourceType is missing', Severity.error);
    }

    // Fetch or use provided StructureDefinition, at the canonical the
    // resource type names (typeCodeCanonical has the spec rule).
    structureDefinition ??= await cache.getStructureDefinition(
      typeCodeCanonical(type),
    );

    if (structureDefinition == null) {
      return results..addResult(
        null,
        'No StructureDefinition found for resourceType: $type',
        Severity.error,
      );
    }

    // Begin validation
    return _evaluateResource(
      structureToValidate: structureToValidate,
      structureDefinition: structureDefinition,
      type: type,
      resourceCache: cache,
    );
  }

  /// Evaluate a resource against its StructureDefinition
  Future<ValidationResults> _evaluateResource({
    required Map<String, dynamic> structureToValidate,
    required FhirNode structureDefinition,
    required String type,
    required ResourceCache resourceCache,
  }) async {
    final results = ValidationResults();
    Node node;
    try {
      node = parse(jsonEncode(structureToValidate), Settings(), type);
    } on Exception catch (e) {
      return results..addResult(
        null,
        'Failed to parse resource JSON: $e',
        Severity.error,
      );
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
    );
    return results;
  }
}
