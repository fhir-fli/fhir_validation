import 'package:collection/collection.dart';
import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_path/fhir_path.dart';
import 'package:fhir_validation/src/validation/validation_results.dart'
    show Severity;

/// Determines the appropriate FHIR type code for an element.
/// For polymorphic elements (ending in `[x]`), the code is derived
/// from the specific type indicated in the path.
String? findCode(ElementNode element, String path) {
  final types = element.types;
  if (types.length == 1) {
    // Return the single type code if the element is not polymorphic
    return types.first.code;
  } else if (types.length > 1) {
    // Handle polymorphic types
    final elementPath = element.path;
    if (elementPath.endsWith('[x]')) {
      final type =
          path
              .split('.')
              .last
              .replaceAll(elementPath.split('.').last.replaceAll('[x]', ''), '')
              .toLowerCase();
      return types.firstWhereOrNull((t) => t.code.toLowerCase() == type)?.code;
    }
  }
  return null;
}

/// Cleans and standardizes paths by replacing the `originalPath`
/// with `replacePath` and removing array indices (e.g., `[0]`).
String cleanLocalPath(
  String originalPath,
  String replacePath,
  String childPath,
) {
  return _stripIndexes(childPath.replaceAll(originalPath, replacePath));
}

/// Removes array indices (e.g., `[0]`) from the provided path.
String _stripIndexes(String path) {
  final regex = RegExp(r'\[\d+\]');
  return path.replaceAll(regex, '');
}

/// The ElementDefinitions of a StructureDefinition, keyed by path: its
/// snapshot, or its differential when it has no snapshot.
///
/// The definitions of the two, verbatim from
/// StructureDefinition-StructureDefinition.json (hl7.fhir.r4b.core#4.3.0,
/// read 2026-12-06):
/// - StructureDefinition.snapshot: "A snapshot view is expressed in a
///   standalone form that can be used and interpreted without considering
///   the base StructureDefinition."
/// - StructureDefinition.differential: "A differential view is expressed
///   relative to the base StructureDefinition - a statement of differences
///   that it applies."
/// The differential used to be laid over the snapshot, path by path, so an
/// element it repeats lost what only the snapshot holds: Observation's root
/// element kept obs-6 and obs-7 and lost the dom-2 to dom-6 it inherits.
Map<String, ElementNode> extractElements(FhirNode structureDefinition) {
  List<FhirNode> elementsOf(String part) =>
      structureDefinition.getChildByName(part)?.getChildrenByName('element') ??
      const <FhirNode>[];
  final snapshot = elementsOf('snapshot');
  final elements = <String, ElementNode>{};
  for (final element
      in snapshot.isNotEmpty ? snapshot : elementsOf('differential')) {
    // A slice, and everything inside one, shares its path with the element
    // it slices; its id names the slice. R4B elementdefinition.html
    // 2.30.0.3 ElementDefinition.id (read 2026-12-06): "For each token in
    // the path, use the syntax pathpart:slicename/reslicename"
    // (`Extension.extension:text.url`). Keyed by
    // path, the last slice used to stand for the element, so a complex
    // extension's last slice (max 1, a fixed url) was applied to every
    // sub-extension. The unsliced element is the one a path stands for.
    final id = element.getChildByName('id')?.primitiveValue;
    if (id != null && id.contains(':')) continue;
    final node = ElementNode(element);
    elements.putIfAbsent(node.path, () => node);
  }
  return elements;
}

/// The type codes of [element]. A definition's first element has no type
/// and names the type it defines by its path. The two constraints, verbatim
/// from StructureDefinition-StructureDefinition.json
/// (hl7.fhir.r4b.core#4.3.0, read 2026-12-06):
/// - sdf-15: "The first element in a snapshot has no type unless model is a
///   logical model".
/// - sdf-11: "If there's a type, its content must match the path name in
///   the first element of a snapshot".
///
/// An element with a contentReference (`Questionnaire.item.item`) has no
/// type of its own either: it takes the referenced element's, found in
/// [elements]. ElementDefinition.contentReference (same package, read
/// 2026-12-06): "ContentReferences bring across all the rules that are in
/// the ElementDefinition for the element".
List<String> typeCodesOf(
  ElementNode element, [
  Map<String, ElementNode>? elements,
]) {
  final codes = [for (final t in element.types) t.code];
  final path = element.path;
  if (codes.isNotEmpty) return codes;
  if (path.isNotEmpty && !path.contains('.')) return [path];
  final reference = element.contentReference;
  if (reference != null && elements != null) {
    // R4B: "#Questionnaire.item"; a canonical URL before the # in R5.
    final target = elements[reference.substring(reference.indexOf('#') + 1)];
    if (target != null && target.contentReference == null) {
      return typeCodesOf(target, elements);
    }
  }
  return codes;
}

/// The fully qualified URL of a StructureDefinition, with its version
/// appended (`url|version`) when it has one.
String? structureDefinitionUrl(FhirNode structureDefinition) {
  final url = structureDefinition.getChildByName('url')?.primitiveValue;
  if (url == null) return null;
  final version = structureDefinition.getChildByName('version')?.primitiveValue;
  return version == null ? url : '$url|$version';
}

/// What a binding's value set reference found in the cache: the codes to
/// check against, or the problem to report instead.
class BoundValueSet {
  const BoundValueSet._(this.codes, this.problem, this.severity);

  /// The allowed codes, or null when there is nothing to check against.
  final Set<String>? codes;

  /// Why the codes could not be checked, or null.
  final String? problem;

  /// The level [problem] is reported at.
  final Severity? severity;
}

/// The value set [url] a binding names, looked up as HL7's
/// InstanceValidator does (validateBindingCodeableConcept,
/// hapifhir/org.hl7.fhir.core master f6d3c306): not in the cache is a
/// warning, `Terminology_TX_ValueSet_NotFound`; a CodeSystem's url where the
/// value set belongs is an error, `Terminology_TX_ValueSet_NotFound_CS`.
/// Either way no code is checked.
Future<BoundValueSet> resolveBoundValueSet(
  String url,
  ResourceCache resourceCache,
) async {
  final resource = await resourceCache.getCanonicalResource(url);
  if (resource == null) {
    return BoundValueSet._(
      null,
      "ValueSet '$url' not found",
      Severity.warning,
    );
  }
  if (resource.fhirType == 'CodeSystem') {
    return BoundValueSet._(
      null,
      "Found a reference to a CodeSystem '$url' where a ValueSet belongs",
      Severity.error,
    );
  }
  return BoundValueSet._(
    await getValueSetCodes(url, resourceCache),
    null,
    null,
  );
}

/// Fetches and extracts all codes from a ValueSet or CodeSystem URL.
/// Handles recursive includes for ValueSets and hierarchical concepts
/// within CodeSystems.
Future<Set<String>> getValueSetCodes(
  String valueSetUrl,
  ResourceCache resourceCache,
) async {
  final resource = await resourceCache.getCanonicalResource(valueSetUrl);
  if (resource == null) {
    throw Exception('Resource not found at $valueSetUrl');
  }

  final codes = <String>{};

  if (resource.fhirType == 'ValueSet') {
    // Extract codes from ValueSet.compose.include
    for (final include in _includes(resource)) {
      // Process external ValueSets and CodeSystems
      for (final includedValueSet in include.getChildrenByName('valueSet')) {
        final url = includedValueSet.primitiveValue;
        if (url != null) {
          codes.addAll(await _fetchIncludedValueSetCodes(url, resourceCache));
        }
      }
      final system = include.getChildByName('system')?.primitiveValue;
      if (system != null) {
        codes.addAll(await _fetchIncludedValueSetCodes(system, resourceCache));
      }

      // Process directly defined concepts
      codes.addAll(_conceptCodes(include));
    }

    // Extract codes from ValueSet.expansion.contains
    codes.addAll(_expansionCodes(resource));
  } else if (resource.fhirType == 'CodeSystem') {
    // Extract codes and sub-concepts recursively
    for (final concept in resource.getChildrenByName('concept')) {
      codes.addAll(_extractCodesFromConcept(concept));
    }
  } else {
    throw Exception('Unexpected resource type: ${resource.fhirType}');
  }

  return codes;
}

/// Recursively fetches and extracts codes from an included ValueSet or
/// CodeSystem.
Future<Set<String>> _fetchIncludedValueSetCodes(
  String includedValueSetUrl,
  ResourceCache resourceCache,
) async {
  final resource = await resourceCache.getCanonicalResource(
    includedValueSetUrl,
  );
  if (resource == null) {
    return <String>{};
  }

  final includedCodes = <String>{};

  if (resource.fhirType == 'ValueSet') {
    // Process compose.include concepts
    for (final include in _includes(resource)) {
      includedCodes.addAll(_conceptCodes(include));
    }
    // Process expansion.contains concepts
    includedCodes.addAll(_expansionCodes(resource));
  } else if (resource.fhirType == 'CodeSystem') {
    for (final concept in resource.getChildrenByName('concept')) {
      includedCodes.addAll(_extractCodesFromConcept(concept));
    }
  }

  return includedCodes;
}

List<FhirNode> _includes(FhirNode valueSet) =>
    valueSet.getChildByName('compose')?.getChildrenByName('include') ??
    const <FhirNode>[];

/// The `code` of each `concept` directly under [include].
Iterable<String> _conceptCodes(FhirNode include) => [
  for (final concept in include.getChildrenByName('concept'))
    if (concept.getChildByName('code')?.primitiveValue case final String c) c,
];

/// The `code` of each `expansion.contains` of [valueSet].
Iterable<String> _expansionCodes(FhirNode valueSet) => [
  for (final contains
      in valueSet.getChildByName('expansion')?.getChildrenByName('contains') ??
          const <FhirNode>[])
    if (contains.getChildByName('code')?.primitiveValue case final String c) c,
];

/// Recursively extracts codes from a hierarchical CodeSystem concept.
Set<String> _extractCodesFromConcept(FhirNode concept) {
  final codes = <String>{};
  final code = concept.getChildByName('code')?.primitiveValue;
  if (code != null) codes.add(code);
  for (final subConcept in concept.getChildrenByName('concept')) {
    codes.addAll(_extractCodesFromConcept(subConcept));
  }
  return codes;
}

/// Appends the URL to a message if the URL is provided.
String withUrlIfExists(String string, String? url) {
  return url != null ? '$string (from $url)' : string;
}
