import 'package:xml/xml.dart';

/// The `#id` references a narrative makes, as HL7's InstanceValidator
/// collects them while it checks one (checkReferences: an `a` whose href
/// starts with `#` and is not `#` alone; checkImageSources: an `img` whose
/// src starts with `#`), each without its `#`. A div that does not parse
/// gives none: HL7 reports it unparsed and checks nothing in it.
Set<String> narrativeReferences(String div) {
  final XmlDocument document;
  try {
    document = XmlDocument.parse(
      div,
      entityMapping: const XmlDefaultEntityMapping.html5(),
    );
  } on XmlException {
    return const {};
  }
  final found = <String>{};
  for (final e in document.descendantElements) {
    final name = e.name.local;
    if (name == 'a') {
      final href = e.getAttribute('href');
      if (href != null && href.startsWith('#') && href != '#') {
        found.add(href.substring(1));
      }
    } else if (name == 'img') {
      final src = e.getAttribute('src');
      if (src != null && src.startsWith('#')) found.add(src.substring(1));
    }
  }
  return found;
}

/// The canonical resources of a FHIR version, as HL7's
/// VersionUtilities.getCanonicalResourceNames lists them (validator_cli
/// 7.0.10, read from its bytecode), by the version's first two numbers.
const canonicalResourceNames = <String, Set<String>>{
  '4.0': {
    'ActivityDefinition',
    'CapabilityStatement',
    'ChargeItemDefinition',
    'CodeSystem',
    'CompartmentDefinition',
    'ConceptMap',
    'EffectEvidenceSynthesis',
    'EventDefinition',
    'Evidence',
    'EvidenceVariable',
    'ExampleScenario',
    'GraphDefinition',
    'ImplementationGuide',
    'Library',
    'Measure',
    'MessageDefinition',
    'NamingSystem',
    'OperationDefinition',
    'PlanDefinition',
    'Questionnaire',
    'ResearchDefinition',
    'ResearchElementDefinition',
    'RiskEvidenceSynthesis',
    'SearchParameter',
    'StructureDefinition',
    'StructureMap',
    'TerminologyCapabilities',
    'TestScript',
    'ValueSet',
  },
  '4.3': {
    'ActivityDefinition',
    'CapabilityStatement',
    'ChargeItemDefinition',
    'Citation',
    'CodeSystem',
    'CompartmentDefinition',
    'ConceptMap',
    'EventDefinition',
    'Evidence',
    'EvidenceReport',
    'EvidenceVariable',
    'ExampleScenario',
    'GraphDefinition',
    'ImplementationGuide',
    'Library',
    'Measure',
    'MessageDefinition',
    'NamingSystem',
    'OperationDefinition',
    'PlanDefinition',
    'Questionnaire',
    'ResearchDefinition',
    'ResearchElementDefinition',
    'SearchParameter',
    'SpecimenDefinition',
    'StructureDefinition',
    'StructureMap',
    'SubscriptionTopic',
    'TerminologyCapabilities',
    'TestScript',
    'ValueSet',
  },
  '5.0': {
    'ActorDefinition',
    'ActivityDefinition',
    'CapabilityStatement',
    'ChargeItemDefinition',
    'Citation',
    'CodeSystem',
    'CompartmentDefinition',
    'ConceptMap',
    'ConditionDefinition',
    'EventDefinition',
    'Evidence',
    'EvidenceReport',
    'EvidenceVariable',
    'ExampleScenario',
    'GraphDefinition',
    'ImplementationGuide',
    'Library',
    'Measure',
    'MessageDefinition',
    'NamingSystem',
    'ObservationDefinition',
    'OperationDefinition',
    'PlanDefinition',
    'Questionnaire',
    'Requirements',
    'SearchParameter',
    'SpecimenDefinition',
    'StructureDefinition',
    'StructureMap',
    'SubscriptionTopic',
    'TerminologyCapabilities',
    'TestPlan',
    'TestScript',
    'ValueSet',
  },
  '6.0': {
    'ActorDefinition',
    'ActivityDefinition',
    'CapabilityStatement',
    'ChargeItemDefinition',
    'Citation',
    'CodeSystem',
    'CompartmentDefinition',
    'ConceptMap',
    'ConditionDefinition',
    'DeviceDefinition',
    'EventDefinition',
    'Evidence',
    'EvidenceVariable',
    'ExampleScenario',
    'Group',
    'ImplementationGuide',
    'Library',
    'Measure',
    'MessageDefinition',
    'NamingSystem',
    'ObservationDefinition',
    'OperationDefinition',
    'PlanDefinition',
    'Questionnaire',
    'Requirements',
    'SearchParameter',
    'SpecimenDefinition',
    'StructureDefinition',
    'StructureMap',
    'SubscriptionTopic',
    'TerminologyCapabilities',
    'ValueSet',
  },
};

/// HL7's ExtensionDefinitions.EXT_RESOURCE_IMPLEMENTS.
const resourceImplementsExtension =
    'http://hl7.org/fhir/StructureDefinition/structuredefinition-implements';
