/// The name HL7's JsonElementType.toName gives the JSON type of [value], a
/// decoded JSON value (hapifhir/org.hl7.fhir.core bb1f1d6b,
/// org.hl7.fhir.utilities json.model.JsonElementType).
String jsonTypeName(Object? value) => switch (value) {
  null => 'Null',
  bool() => 'Boolean',
  num() => 'Number',
  String() => 'String',
  List<dynamic>() => 'Array',
  _ => 'Object',
};

/// HL7's RESOURCETYPE_PROPERTY_WRONG_TYPE (Messages.properties), for a
/// resourceType of JSON type [typeName]; HL7's JsonParser reports it for
/// the resource being validated and for each resource inside it
/// (org.hl7.fhir.r5 elementmodel.JsonParser, parse and parseResource).
String resourceTypeWrongType(String typeName) =>
    "The JSON element 'resourceType' has the wrong JSON type: $typeName";

/// HL7's RESOURCEDEFINITION_PROPERTY_WRONG_TYPE, for a resourceDefinition
/// of JSON type [typeName] (JsonParser.parse, the root resource only).
String resourceDefinitionWrongType(String typeName) =>
    "The JSON element for 'resourceDefinition' has the wrong JSON type: "
    '$typeName';

/// HL7's RESOURCEDEFINITION_PROPERTY_UNKNOWN, for a resourceDefinition
/// [url] that names no StructureDefinition known.
String resourceDefinitionUnknown(String url) =>
    "The 'resourceDefinition' is '$url', but no additional resource is "
    'known for that reference';
