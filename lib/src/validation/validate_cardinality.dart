import 'package:fhir_path/fhir_path.dart' show typeCodeCanonical;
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
  await _checkObject(
    _Definitions(elements, url),
    node,
    cleanLocalPath(originalPath, replacePath, node.path),
    resourceCache,
    newResults,
  );
  return newResults;
}

/// One StructureDefinition's elements, with the children of each path.
class _Definitions {
  _Definitions(this.elements, this.url) {
    for (final element in elements.values) {
      final path = element.path;
      final dot = path.lastIndexOf('.');
      if (dot < 0) continue;
      (_children[path.substring(0, dot)] ??= []).add(element);
    }
  }

  final Map<String, ElementNode> elements;
  final String? url;
  final Map<String, List<ElementNode>> _children = {};

  List<ElementNode> childrenOf(String path) => _children[path] ?? const [];
}

/// Checks the children [object] has against the definitions of the
/// children of [definitionPath], then goes into each.
Future<void> _checkObject(
  _Definitions definitions,
  ObjectNode object,
  String definitionPath,
  ResourceCache resourceCache,
  ValidationResults results,
) async {
  for (final element in definitions.childrenOf(definitionPath)) {
    final name = element.path.substring(element.path.lastIndexOf('.') + 1);
    final found = _occurrences(object, name, element);
    final instancePath = '${object.path}.$name';
    final count = found.fold<int>(0, (n, o) => n + o.count);
    final min = element.min ?? 0;

    if (found.isEmpty || (count == 0 && !found.any((o) => o.extended))) {
      if (min > 0) {
        results.addMissingResult(
          instancePath,
          withUrlIfExists(
            '$instancePath: minimum required = $min, but only found 0',
            definitions.url,
          ),
          Severity.error,
        );
      }
      continue;
    }

    final max =
        element.max == null || element.max == '*'
            ? null
            : int.tryParse(element.max!);
    if (max != null && count > max) {
      results.addResult(
        found.first.property,
        withUrlIfExists(
          'Too many elements for: $instancePath. maximum allowed is $max.',
          definitions.url,
        ),
        Severity.error,
      );
    }

    if (min > 0 &&
        !found.any((o) => o.extended || _isNodePopulated(o.property))) {
      results.addResult(
        object,
        withUrlIfExists(
          'Required element is not populated: $instancePath',
          definitions.url,
        ),
        Severity.error,
      );
    }

    for (final occurrence in found) {
      for (final item in occurrence.objects) {
        await _checkInside(
          definitions,
          element,
          occurrence.typeCode,
          item,
          resourceCache,
          results,
        );
      }
    }
  }
}

/// Goes into [item], an occurrence of [element] whose type is [typeCode]:
/// against the same definitions for a structure defined inline
/// (BackboneElement, Element) or by a contentReference, against its type's
/// own definitions for a complex data type. A primitive has no children
/// here; a resource (contained, or a Bundle entry's) is a resource of its
/// own, not an element of this one.
Future<void> _checkInside(
  _Definitions definitions,
  ElementNode element,
  String? typeCode,
  ObjectNode item,
  ResourceCache resourceCache,
  ValidationResults results,
) async {
  final reference = element.contentReference;
  if (reference != null) {
    // R4B: "#Questionnaire.item"; a canonical URL before the # in R5.
    final hash = reference.indexOf('#');
    final path = hash < 0 ? reference : reference.substring(hash + 1);
    await _checkObject(definitions, item, path, resourceCache, results);
    return;
  }
  if (typeCode == null) return;
  if (typeCode == 'BackboneElement' || typeCode == 'Element') {
    await _checkObject(definitions, item, element.path, resourceCache, results);
    return;
  }
  if (isPrimitiveType(typeCode) || typeCode == 'Resource') return;
  if (item.children.any((p) => p.key?.value == 'resourceType')) return;
  final structureDefinition = await resourceCache.getStructureDefinition(
    typeCodeCanonical(typeCode),
  );
  // No definition: the structure check reports it.
  if (structureDefinition == null) return;
  await _checkObject(
    _Definitions(
      extractElements(structureDefinition),
      structureDefinitionUrl(structureDefinition),
    ),
    item,
    typeCode,
    resourceCache,
    results,
  );
}

/// The properties of [object] that are [element] (named [name]): the one
/// of that name, or for a choice of type `x[x]`, each `xType` whose type is
/// one of the element's. A primitive's `_name` partner makes it present
/// without a value: R4B json.html 2.6.2.3 (read 2026-12-06), "a JSON
/// property with _ prepended to the name of the element, which, if present,
/// contains the value's id and/or extensions".
List<_Occurrence> _occurrences(
  ObjectNode object,
  String name,
  ElementNode element,
) {
  final choice = name.endsWith('[x]');
  final base = choice ? name.substring(0, name.length - 3) : name;
  final found = <_Occurrence>[];
  final extendedKeys = <String>{
    for (final p in object.children)
      if (p.key?.value case final String k when k.startsWith('_'))
        k.substring(1),
  };
  for (final property in object.children) {
    final key = property.key?.value;
    if (key == null || key.startsWith('_')) continue;
    String? typeCode;
    if (choice) {
      if (!key.startsWith(base) || key.length == base.length) continue;
      final suffix = key.substring(base.length);
      typeCode =
          element.types
              .map((t) => t.code)
              .where((c) => c.toLowerCase() == suffix.toLowerCase())
              .firstOrNull;
      if (typeCode == null) continue;
    } else {
      if (key != name) continue;
      typeCode = element.types.length == 1 ? element.types.first.code : null;
    }
    found.add(_Occurrence(property, typeCode, extendedKeys.contains(key)));
  }
  // Only the extension half of a primitive: present, with no value.
  for (final key in extendedKeys) {
    final matches =
        choice ? key.startsWith(base) && key.length > base.length : key == name;
    if (matches && !found.any((o) => o.property.key?.value == key)) {
      final partner = object.children.firstWhere(
        (p) => p.key?.value == '_$key',
      );
      found.add(_Occurrence(partner, null, true, count: 1));
    }
  }
  return found;
}

/// One property of an object that is an occurrence of an element.
class _Occurrence {
  _Occurrence(this.property, this.typeCode, this.extended, {int? count})
    : count = count ?? _countOf(property);

  final PropertyNode property;

  /// The type this occurrence is, when it can be told: the element's one
  /// type, or the one a choice's property name names.
  final String? typeCode;

  /// Whether a `_name` partner carries an id or extensions for it.
  final bool extended;

  /// How many values it holds: an array's items, or one.
  final int count;

  /// The objects among its values, to check inside.
  List<ObjectNode> get objects {
    final value = property.value;
    if (value is ObjectNode) return [value];
    if (value is ArrayNode) {
      return value.children.whereType<ObjectNode>().toList();
    }
    return const [];
  }

  static int _countOf(PropertyNode property) {
    final value = property.value;
    return value is ArrayNode ? value.children.length : 1;
  }
}

/// Checks if a [Node] is populated or not: a literal with a value, an
/// object with children, an array with items, or a property whose value is
/// one of those. The typed validator took any property with a value as
/// populated, so `"name": {}` satisfied a required element (measured
/// 2026-10-04). R4B json.html, read 2026-10-04: "objects are never empty".
bool _isNodePopulated(Node foundNode) {
  if (foundNode is LiteralNode) return foundNode.value != null;
  if (foundNode is ObjectNode) return foundNode.children.isNotEmpty;
  if (foundNode is ArrayNode) return foundNode.children.isNotEmpty;
  if (foundNode is PropertyNode) {
    final value = foundNode.value;
    return value != null && _isNodePopulated(value);
  }
  return true;
}
