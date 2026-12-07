import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_path/fhir_path.dart';
import 'package:fhir_validation/src/utils/definitions.dart';

/// JSON for a section an element defines inline (Element or
/// BackboneElement: `TestScript.setup.action.assert`,
/// `DataRequirement.codeFilter`), whose children are found and typed by
/// the definition's elements, as HL7's validator finds them over its own
/// element tree.
///
/// [JsonNode] has no definitions, so it guesses a choice of type from the
/// names: `response` found `responseCode`, and tst-5 ("Only a single
/// assertion SHALL be present within setup action assert element", which
/// counts `response` and `responseCode` apart) failed on every assert that
/// checks a response code (4 R4B TestScript examples). Here a name is a
/// choice only where the definition has `name[x]`, and its suffix must be
/// one of the types the definition allows.
class DefinedJsonNode extends JsonNode {
  /// [value] is the section's JSON, [path] the path of the element that
  /// defines it, [elements] the elements of that definition by path.
  DefinedJsonNode(
    super.value,
    super.fhirType, {
    required this.path,
    required this.elements,
  });

  /// The path of the element that defines this section.
  final String path;

  /// The elements of the definition, by path.
  final Map<String, ElementNode> elements;

  @override
  List<FhirNode> getChildrenByName(String name, [bool checkValid = false]) {
    if (value is! Map) return const [];
    final element = elements['$path.$name'];
    if (element != null) return _children(name, element, null);
    final choice = elements['$path.$name[x]'];
    if (choice != null) {
      for (final type in choice.types) {
        final code = type.code;
        if (code.isEmpty) continue;
        final key = '$name${code[0].toUpperCase()}${code.substring(1)}';
        if (json.containsKey(key)) return _children(key, choice, code);
      }
      return const [];
    }
    // A name the definition does not have: as written, never a guessed
    // choice. The structure check reports it.
    final v = json[name];
    if (v == null) return const [];
    return [
      for (final e in v is List ? v : [v]) JsonNode(e, _jsonType(e) ?? name),
    ];
  }

  List<FhirNode> _children(String key, ElementNode element, String? code) {
    final v = json[key];
    if (v == null) return const [];
    var defining = element;
    final reference = element.contentReference;
    if (reference != null) {
      defining =
          elements[reference.substring(reference.indexOf('#') + 1)] ?? element;
    }
    final codes = code != null ? [code] : typeCodesOf(defining, elements);
    final single = codes.length == 1 ? codes.first : null;
    FhirNode node(Object? e) {
      if (e is Map<String, dynamic> && e['resourceType'] is String) {
        return JsonNode(e, e['resourceType'] as String);
      }
      if (single == 'Element' || single == 'BackboneElement') {
        return DefinedJsonNode(
          e,
          single!,
          path: defining.path,
          elements: elements,
        );
      }
      return JsonNode(e, single ?? _jsonType(e) ?? key);
    }

    return [
      for (final e in v is List ? v : [v]) node(e),
    ];
  }

  static String? _jsonType(Object? e) => switch (e) {
    bool _ => 'boolean',
    int _ => 'integer',
    num _ => 'decimal',
    String _ => 'string',
    _ => null,
  };
}
