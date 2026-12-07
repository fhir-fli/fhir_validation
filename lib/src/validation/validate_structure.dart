import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_validation/fhir_validation.dart';

/// Validates the structure of [node] against [elements], the element
/// definitions of [type]: every property is an element of its definition,
/// every primitive value is one its type allows (its regular expression,
/// fixed or pattern value, and range), every coded value is in the value
/// set it is bound to, and every element's constraints hold, all the way
/// down: inline structures, data types, and resources held inside it
/// against their own definitions (instance_walker.dart).
Future<ValidationResults> validateStructure({
  required ValidationModel<FhirNode> model,
  required ObjectNode node,
  required Map<String, ElementNode> elements,
  required String type,
  String? url,
  required ResourceCache resourceCache,
}) async {
  final results = ValidationResults();
  final type_ = node.getPropertyNode('resourceType');
  await walkInstance(
    model: model,
    resourceCache: resourceCache,
    root: node,
    node: node,
    definitions: Definitions(elements, url),
    definitionPath: type,
    results: results,
    checks: const {
      InstanceCheck.structure,
      InstanceCheck.bindings,
      InstanceCheck.invariants,
    },
    isResource: type_ is LiteralNode && type_.value == type,
  );
  return results;
}
