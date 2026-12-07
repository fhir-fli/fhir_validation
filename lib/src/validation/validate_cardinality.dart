import 'package:fhir_validation/fhir_validation.dart';

/// Validates the cardinality of [node] and of everything inside it against
/// [elements], the element definitions of its type.
///
/// Cardinality belongs to each occurrence of an element, not to its path:
/// ElementDefinition.min (StructureDefinition-ElementDefinition.json,
/// hl7.fhir.r4b.core#4.3.0, read 2026-12-06) is "The minimum number of
/// times this element SHALL appear in the instance", and an element inside
/// a repeating section appears in each repetition. So each object in the
/// instance is checked against the definitions of its own children, and
/// then each child that is itself an object, down the tree. The check used
/// to look each definition's path up once anywhere in the resource: a
/// required element present in one repetition satisfied it for all, and a
/// choice of type, `value[x]`, was looked for at the top level only, so
/// AuditEvent.entity.detail.value[x] was reported missing when it was
/// there.
///
/// [originalPath] and [replacePath] turn [node]'s path into the path its
/// definitions use (`AuditEvent.source` stays itself; inside a Reference,
/// `AuditEvent.source.observer` becomes `Reference`).
Future<ValidationResults> validateCardinality({
  required ObjectNode node,
  required Map<String, ElementNode> elements,
  String? url,
  required String originalPath,
  required String replacePath,
  required ValidationResults results,
  required ResourceCache resourceCache,
}) async {
  final newResults = results.copyWith();
  await walkInstance(
    resourceCache: resourceCache,
    root: node,
    node: node,
    definitions: Definitions(elements, url),
    definitionPath: cleanLocalPath(originalPath, replacePath, node.path),
    results: newResults,
    checks: const {InstanceCheck.cardinality},
    isResource: node.getPropertyNode('resourceType') is LiteralNode,
  );
  return newResults;
}
