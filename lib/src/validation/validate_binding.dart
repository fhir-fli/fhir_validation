import 'package:fhir_validation/fhir_validation.dart';

/// Validates the coded values of [node] against the value sets their
/// elements are bound to ([elements]): a code, string, uri, url or
/// canonical by its value, a Coding by its code, a CodeableConcept by any
/// one of its codings, wherever each occurs (instance_walker.dart, after
/// HL7's InstanceValidator.checkPrimitiveBinding and
/// validateBindingCodeableConcept). A required binding that fails is an
/// error, an extensible one a warning, a preferred one information; a code
/// from a code system the cache cannot list is a warning that it could not
/// be checked.
Future<ValidationResults> validateBindings({
  required Node node,
  required Map<String, ElementNode> elements,
  required ValidationResults results,
  required ResourceCache resourceCache,
}) async {
  final newResults = results.copyWith();
  if (node is! ObjectNode) return newResults;
  await walkInstance(
    resourceCache: resourceCache,
    root: node,
    node: node,
    definitions: Definitions(elements, null),
    definitionPath: node.path.replaceAll(RegExp(r'\[\d+\]'), ''),
    results: newResults,
    checks: const {InstanceCheck.bindings},
    isResource: node.getPropertyNode('resourceType') is LiteralNode,
  );
  return newResults;
}
