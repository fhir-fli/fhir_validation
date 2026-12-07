import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_validation/fhir_validation.dart';

/// Validates every extension in [node] (whose element definitions are
/// [elements]) against the definition its url names: known, used as a
/// modifier exactly when defined as one, and holding a value of a type the
/// definition allows (instance_walker.dart, after HL7's
/// InstanceValidator.checkExtension). Each extension is found where it is,
/// at any depth, as an element of type Extension; the check looked only at
/// the top level, and reported every `extension` array as an error
/// ("Extension must be an ObjectNode").
Future<ValidationResults> validateExtensions({
  required ValidationModel<FhirNode> model,
  required Node node,
  required Map<String, ElementNode> elements,
  required ValidationResults results,
  required ResourceCache resourceCache,
}) async {
  final newResults = results.copyWith();
  if (node is! ObjectNode) return newResults;
  await walkInstance(
    model: model,
    resourceCache: resourceCache,
    root: node,
    node: node,
    definitions: Definitions(elements, null),
    definitionPath: node.path.replaceAll(RegExp(r'\[\d+\]'), ''),
    results: newResults,
    checks: const {InstanceCheck.extensions},
    isResource: node.getPropertyNode('resourceType') is LiteralNode,
  );
  return newResults;
}
