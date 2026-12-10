// A port of the snapshot half of HL7's ProfileUtilities
// (org.hl7.fhir.r5.conformance.profile, hapifhir/org.hl7.fhir.core
// 0d7ce714): generateSnapshot and the helpers ProfilePathProcessor calls.
// Method names follow the Java so each can be read against it. Rendering,
// and user data kept only for rendering are not ported. Checked by tool/snapshot_cases against
// HL7's snapshot-generation suite (240 tests) and against the snapshots
// HL7 publishes.
import 'package:fhir_path/fhir_path.dart'
    show ExpressionNode, ExpressionNodeKind, FHIRPathEngine, FpOperation;
import 'package:fhir_validation/src/snapshot/ed.dart';
import 'package:fhir_validation/src/snapshot/mapping_assistant.dart';
import 'package:fhir_validation/src/snapshot/messages.dart';
import 'package:fhir_validation/src/snapshot/path_processor.dart';
import 'package:fhir_validation/src/snapshot/preprocessor.dart';
import 'package:fhir_validation/src/snapshot/sort_differential.dart';
import 'package:fhir_validation/src/snapshot/type_profile_root_merger.dart';
import 'package:fhir_validation/src/snapshot/xver.dart';

/// HL7's ExtensionDefinitions.EXT_PROFILE_ELEMENT.
const extProfileElement =
    'http://hl7.org/fhir/StructureDefinition/elementdefinition-profile-element';

/// HL7's ExtensionDefinitions.EXT_TYPE_PROFILE_CONSTRAINTS.
const extTypeProfileConstraints =
    'http://hl7.org/fhir/tools/StructureDefinition/type-profile-constraints';

/// HL7's ExtensionDefinitions.EXT_IMPLIED_TYPE_SLICE.
const extImpliedTypeSlice =
    'http://hl7.org/fhir/tools/StructureDefinition/implied-type-slice';

const _extTranslatable =
    'http://hl7.org/fhir/StructureDefinition/elementdefinition-translatable';
const _extTranslation = 'http://hl7.org/fhir/StructureDefinition/translation';
const _extObligationCore = 'http://hl7.org/fhir/StructureDefinition/obligation';
const _extObligationTools =
    'http://hl7.org/fhir/tools/StructureDefinition/obligation';
const _extObligationSource =
    'http://hl7.org/fhir/tools/StructureDefinition/snapshot-source';
const _extObligationSourceShort = 'source';
const _extObligationInheritsNew =
    'http://hl7.org/fhir/StructureDefinition/inherit-obligations';
const _extObligationInheritsOld =
    'http://hl7.org/fhir/tools/StructureDefinition/inherit-obligations';
const _extObligationProfileFlagNew =
    'http://hl7.org/fhir/StructureDefinition/obligation-profile';
const _extObligationProfileFlagOld =
    'http://hl7.org/fhir/tools/StructureDefinition/obligation-profile';
const _extBindingAdditional =
    'http://hl7.org/fhir/tools/StructureDefinition/additional-binding';
const _extEdSuppress =
    'http://hl7.org/fhir/StructureDefinition/elementdefinition-suppress';
const _extMinLength = 'http://hl7.org/fhir/StructureDefinition/minLength';
const _extMaxDecimals =
    'http://hl7.org/fhir/StructureDefinition/maxDecimalPlaces';
const _extMaxSize = 'http://hl7.org/fhir/StructureDefinition/maxSize';
const _extBindingStyle =
    'http://hl7.org/fhir/tools/StructureDefinition/elementdefinition-binding-style';
const _extTypeCharacteristics =
    'http://hl7.org/fhir/StructureDefinition/structuredefinition-type-characteristics';
const _extVersionBase =
    'http://hl7.org/fhir/tools/StructureDefinition/snapshot-base-version';
const _extSnapshotBehavior =
    'http://hl7.org/fhir/tools/StructureDefinition/snapshot-behavior';
const _extTypeParameter =
    'http://hl7.org/fhir/tools/StructureDefinition/type-parameter';
const _extSdImposeProfile =
    'http://hl7.org/fhir/StructureDefinition/structuredefinition-imposeProfile';

/// HL7's ProfileUtilities.NON_INHERITED_ED_URLS.
const nonInheritedEdUrls = {
  'http://hl7.org/fhir/tools/StructureDefinition/binding-definition',
  'http://hl7.org/fhir/tools/StructureDefinition/no-binding',
  'http://hl7.org/fhir/StructureDefinition/elementdefinition-isCommonBinding',
  'http://hl7.org/fhir/StructureDefinition/structuredefinition-standards-status',
  'http://hl7.org/fhir/StructureDefinition/structuredefinition-category',
  'http://hl7.org/fhir/StructureDefinition/structuredefinition-fmm',
  'http://hl7.org/fhir/StructureDefinition/structuredefinition-implements',
  'http://hl7.org/fhir/StructureDefinition/structuredefinition-explicit-type-name',
  'http://hl7.org/fhir/StructureDefinition/structuredefinition-security-category',
  'http://hl7.org/fhir/StructureDefinition/structuredefinition-wg',
  'http://hl7.org/fhir/StructureDefinition/structuredefinition-normative-version',
  'http://hl7.org/fhir/tools/StructureDefinition/obligation-profile',
  'http://hl7.org/fhir/StructureDefinition/obligation-profile',
  'http://hl7.org/fhir/StructureDefinition/structuredefinition-standards-status-reason',
  'http://hl7.org/fhir/StructureDefinition/structuredefinition-summary',
};

/// HL7's ProfileUtilities.DEFAULT_INHERITED_ED_URLS.
const defaultInheritedEdUrls = {
  'http://hl7.org/fhir/StructureDefinition/questionnaire-optionRestriction',
  'http://hl7.org/fhir/StructureDefinition/questionnaire-referenceProfile',
  'http://hl7.org/fhir/StructureDefinition/questionnaire-referenceResource',
  'http://hl7.org/fhir/StructureDefinition/questionnaire-unitOption',
  'http://hl7.org/fhir/StructureDefinition/mimeType',
};

/// HL7's ProfileUtilities.NON_OVERRIDING_ED_URLS.
const nonOverridingEdUrls = {
  'http://hl7.org/fhir/StructureDefinition/elementdefinition-translatable',
  'http://hl7.org/fhir/tools/StructureDefinition/json-name',
  'http://hl7.org/fhir/tools/StructureDefinition/elementdefinition-json-name',
  'http://hl7.org/fhir/tools/StructureDefinition/implied-string-prefix',
  'http://hl7.org/fhir/tools/StructureDefinition/json-empty-behavior',
  'http://hl7.org/fhir/tools/StructureDefinition/json-nullable',
  'http://hl7.org/fhir/tools/StructureDefinition/json-primitive-choice',
  'http://hl7.org/fhir/tools/StructureDefinition/json-property-key',
  'http://hl7.org/fhir/tools/StructureDefinition/type-specifier',
  'http://hl7.org/fhir/tools/StructureDefinition/xml-choice-group',
  'http://hl7.org/fhir/tools/StructureDefinition/xml-namespace',
  'http://hl7.org/fhir/StructureDefinition/elementdefinition-namespace',
  'http://hl7.org/fhir/tools/StructureDefinition/xml-name',
  'http://hl7.org/fhir/StructureDefinition/elementdefinition-xml-name',
  'http://hl7.org/fhir/StructureDefinition/elementdefinition-defaulttype',
};

/// HL7's ProfileUtilities.OVERRIDING_ED_URLS.
const overridingEdUrls = {
  'http://hl7.org/fhir/tools/StructureDefinition/elementdefinition-date-format',
  'http://hl7.org/fhir/tools/StructureDefinition/elementdefinition-date-rules',
  'http://hl7.org/fhir/StructureDefinition/designNote',
  'http://hl7.org/fhir/StructureDefinition/elementdefinition-allowedUnits',
  'http://hl7.org/fhir/StructureDefinition/elementdefinition-question',
  'http://hl7.org/fhir/StructureDefinition/entryFormat',
  'http://hl7.org/fhir/StructureDefinition/maxDecimalPlaces',
  'http://hl7.org/fhir/StructureDefinition/maxSize',
  'http://hl7.org/fhir/StructureDefinition/minLength',
  'http://hl7.org/fhir/StructureDefinition/questionnaire-choiceOrientation',
  'http://hl7.org/fhir/StructureDefinition/questionnaire-displayCategory',
  'http://hl7.org/fhir/StructureDefinition/questionnaire-hidden',
  'http://hl7.org/fhir/StructureDefinition/questionnaire-itemControl',
  'http://hl7.org/fhir/StructureDefinition/questionnaire-signatureRequired',
  'http://hl7.org/fhir/StructureDefinition/questionnaire-sliderStepValue',
  'http://hl7.org/fhir/StructureDefinition/questionnaire-supportLink',
  'http://hl7.org/fhir/StructureDefinition/questionnaire-unit',
  'http://hl7.org/fhir/StructureDefinition/questionnaire-unitValueSet',
  'http://hl7.org/fhir/StructureDefinition/questionnaire-usageMode',
  'http://hl7.org/fhir/StructureDefinition/structuredefinition-display-hint',
  'http://hl7.org/fhir/StructureDefinition/structuredefinition-explicit-type-name',
};

/// HL7's ProfileUtilities.BASE_FILENAMES: the core specification's pages.
const _baseFilenames = {
  'async', 'ballot-intro', 'best-practices', 'bindings-list', //
  'biologically-derived-product-module', 'broken-link', 'cda-intro', 'change',
  'clinicalreasoning-cds-on-fhir',
  'clinicalreasoning-evidence-and-statistics',
  'clinicalreasoning-knowledge-artifact-distribution',
  'clinicalreasoning-knowledge-artifact-representation',
  'clinicalreasoning-module', 'clinicalreasoning-quality-reporting',
  'clinicalreasoning-topics-definitional-resources',
  'clinicalreasoning-topics-supporting-documentation',
  'clinicalreasoning-topics-template',
  'clinicalreasoning-topics-using-expressions', 'clinicalsummary-module',
  'codesystem', 'comparison', 'comparison-cda', 'comparison-other',
  'comparison-v2', 'comparison-v3', 'conformance-module', 'conformance-rules',
  'credits', 'datatypes', 'datatypes-definitions', 'datatypes-examples',
  'datatypes-mappings', 'datatypes-profiles', 'defining-extensions',
  'device-module', 'diagnostics-module', 'diff', 'diff-r4', 'diff-r4b',
  'diff-r5', 'documentation', 'documents', 'dosage', 'dosage-definitions',
  'dosage-examples', 'dosage-mappings', 'dosage-profiles', 'downloads',
  'ehr-fm', 'element-definitions', 'elementdefinition',
  'elementdefinition-definitions', 'elementdefinition-examples',
  'elementdefinition-mappings', 'elementdefinition-profiles',
  'exchange-module', 'exchanging', 'exchanging-messaging',
  'exchanging-operation', 'exchanging-polling', 'exchanging-request',
  'exchanging-rest', 'exchanging-search', 'exchanging-subscription',
  'extensibility', 'extensibility-definitions', 'extensibility-examples',
  'fhir-xquery', 'fhirpatch', 'fhirpath', 'financial-module', 'fmg',
  'formats', 'foundation-module', 'genomics', 'glossary', 'graphql', 'help',
  'history', 'http', 'identifier-registry', 'implsupport-module', 'index',
  'integrated-examples', 'json', 'languages', 'license', 'lifecycle',
  'logical', 'loinc', 'managing', 'mapping-language', 'mapping-tutorial',
  'mappings', 'marketingstatus', 'marketingstatus-definitions',
  'marketingstatus-examples', 'marketingstatus-mappings',
  'marketingstatus-profiles', 'medication-definition-module',
  'medications-module', 'messaging', 'metadatatypes',
  'metadatatypes-definitions', 'metadatatypes-examples',
  'metadatatypes-mappings', 'metadatatypes-profiles', 'modules',
  'modules-fragment', 'modules-list', 'narrative', 'narrative-definitions',
  'narrative-examples', 'narrative-version-maps', 'nd-json', 'ns',
  'nutrition-module', 'obligations', 'observation', 'oids',
  'op-example-request', 'operations', 'operations-for-large-resources',
  'operationslist', 'overview', 'overview-arch', 'overview-clinical',
  'overview-dev', 'overview-patient', 'packages', 'page',
  'patient-operation-match', 'patterns', 'population-profiles',
  'productshelflife', 'productshelflife-definitions',
  'productshelflife-examples', 'productshelflife-mappings',
  'productshelflife-profiles', 'profilelist', 'profiling',
  'profiling-examples', 'pushpull', 'qa', 'r2maps', 'r3maps', 'r4maps',
  'rdf', 'redirect', 'references', 'references-definitions',
  'references-profiles', 'resource', 'resource-definitions', 'ansi',
  'resource-formats', 'resourceguide', 'resourcelist',
  'resourcelist-examples', 'resources-definitions', 'resources-examples',
  'safety', 'sc', 'search', 'search-build', 'search_filter',
  'searchparameter-registry', 'secpriv-module', 'security',
  'security-labels', 'services', 'sid-icd-10', 'sid-icd-9', 'sid-us-ssn',
  'signatures', 'snomedct', 'snomedct-usage', 'storage', 'subscriptions',
  'summary', 'terminologies', 'terminologies-binding-examples',
  'terminologies-conceptmaps', 'terminologies-systems',
  'terminologies-valuesets', 'terminology-module', 'terminology-service',
  'toc', 'types', 'types-definitions', 'types-mappings', 'types-profiles',
  'uml', 'updates', 'usecases', 'validation', 'versioning', 'versions', 'w5',
  'wglist', 'workflow', 'workflow-ad-hoc', 'workflow-communications',
  'workflow-examples', 'workflow-management', 'workflow-module',
  'workflow-extensions', 'xml',
};

/// The StructureDefinition's snapshot elements: the live list, so adding to
/// it adds to the snapshot. Empty when there is no snapshot.
List<Json> snapshotOf(Json sd) {
  final snap = sd['snapshot'];
  if (snap is! Json) return <Json>[];
  final list = snap['element'];
  return list is List ? list.cast<Json>() : <Json>[];
}

/// Whether the StructureDefinition has snapshot elements.
bool hasSnapshot(Json sd) => snapshotOf(sd).isNotEmpty;

/// The StructureDefinition's differential elements (live list).
List<Json> differentialOf(Json sd) {
  final diff = sd['differential'];
  if (diff is! Json) return <Json>[];
  final list = diff['element'];
  return list is List ? list.cast<Json>() : <Json>[];
}

/// A definition the generator cannot make sense of (HL7's
/// DefinitionException and FHIRException).
class DefinitionException implements Exception {
  /// An exception.
  DefinitionException(this.message);

  /// What went wrong.
  final String message;

  @override
  String toString() => message;
}

/// The level of a [SnapshotMessage].
enum SnapshotSeverity {
  /// An error.
  error,

  /// A warning.
  warning,

  /// Information.
  information,
}

/// A message generation raised (HL7's ValidationMessage).
class SnapshotMessage {
  /// A message.
  SnapshotMessage(this.path, this.message, this.severity, {this.ignorable});

  /// Where.
  final String path;

  /// What.
  final String message;

  /// How bad.
  final SnapshotSeverity severity;

  /// Whether HL7 marks the error ignorable.
  final bool? ignorable;

  @override
  String toString() => '${severity.name} @ $path: $message';
}

/// Why the context's generation of a definition's snapshot failed (what
/// HL7 logs, BaseWorkerContext.generateSnapshot). A snapshot made before
/// the failure stays, as HL7's does.
final Expando<String> snapshotProblem = Expando('snapshotProblem');

// HL7's StructureDefinition.generatingSnapshot and generatedSnapshot:
// flags on the object, seen by every ProfileUtilities and the context
final Expando<bool> _generatingSnapshot = Expando('generatingSnapshot');
final Expando<bool> _generatedSnapshot = Expando('generatedSnapshot');
// UserDataNames.SNAPSHOT_regeneration_tracker
final Expando<bool> _regenerationTracker = Expando('regenerationTracker');

/// HL7's SourcedChildDefinitions: child elements and the definition they
/// come from.
class SourcedChildDefinitions {
  /// The children [list] from [source].
  SourcedChildDefinitions(this.source, this.list);

  /// The StructureDefinition the children are in.
  final Json? source;

  /// The child elements.
  final List<Json> list;
}

/// The definitions snapshot generation reads (HL7's IWorkerContext).
abstract class SnapshotContext {
  /// The FHIR version, e.g. `5.0.0`.
  String get version;

  /// The core specification's web address (HL7's getSpecUrl), e.g.
  /// `http://hl7.org/fhir/R5`.
  String get specUrl;

  /// The resource type names of the version.
  List<String> get resourceNames;

  /// The canonical resource [url] (with an optional `|version`), or null.
  /// The same map every time, so changes to it are kept.
  Future<Json?> fetchResource(String url);

  /// The core type definition for [typeName] (HL7's
  /// fetchTypeDefinitionRaw: no snapshot is generated).
  Future<Json?> fetchTypeDefinitionRaw(String typeName);

  /// The FHIRPath engine snapshot generation parses constraints with (HL7's
  /// ProfileUtilities fpe). One engine, kept: generation toggles its
  /// allowUnknownFunctions while it reads a constraint.
  Future<FHIRPathEngine> get fhirPathEngine;

  /// Every StructureDefinition loaded (HL7's
  /// fetchResourcesByType(StructureDefinition.class)).
  Future<Iterable<Json>> allStructureDefinitions();

  /// The web page path of [sd] (HL7's getWebPath), or null.
  String? webPath(Json sd);

  /// The web root of [sd]'s package (HL7's render_webroot), or null.
  String? webRoot(Json sd);

  /// The text of the package file [key] from a loaded package's `other`
  /// folder (HL7's getBinaryForKey), or null. The cross-version extension
  /// manager reads `xver-paths-<version>.json` through it.
  String? binaryForKey(String key) => null;
}

/// HL7's ElementDefinitionResolution: an element and its source.
class ElementDefinitionResolution {
  /// A resolution.
  ElementDefinitionResolution(this.source, this.element);

  /// The StructureDefinition.
  final Json source;

  /// The element.
  final Json element;
}

/// HL7's BaseTypeSlice: a type slice in the base.
class BaseTypeSlice {
  /// A base slice.
  BaseTypeSlice(this.defn, this.type, this.start, this.end);

  /// The slice element.
  final Json defn;

  /// Its type.
  final String? type;

  /// Its first index.
  final int start;

  /// Its last index.
  final int end;

  /// Whether the differential has dealt with it.
  bool handled = false;
}

class _ElementDefinitionCounter {
  _ElementDefinitionCounter(this.focus, this.index);

  int countMin = 0;
  int countMax = 0;
  final int index;
  final Json focus;
  final Set<String> names = {};

  static const _many = 0x7fffffff;

  int checkMin() => countMin > focus.min ? countMin : -1;

  int checkMax() => countMax > _max(focus.max) ? countMax : -1;

  static int _max(String? max) => max == '*' ? _many : int.parse(max!);

  bool count(Json ed, String name) {
    countMin = countMin + ed.min;
    if (countMax < _many) {
      final m = _max(ed.max);
      countMax = m == _many ? m : countMax + m;
    }
    return names.add(name);
  }
}

/// HL7's ProfileUtilities, for snapshot generation.
class ProfileUtilities {
  /// Utilities over [context], adding to [messages]; with no list given,
  /// an error throws (HL7's constructor).
  ProfileUtilities(this.context, [List<SnapshotMessage>? messages])
    : messages = messages ?? [],
      wantThrowExceptions = messages == null;

  /// The definitions.
  final SnapshotContext context;

  /// The messages raised.
  List<SnapshotMessage> messages;

  /// HL7's setMessages: raise into [list] from now on, not throw.
  void setMessages(List<SnapshotMessage> list) {
    messages = list;
    wantThrowExceptions = false;
  }

  /// HL7's newSlicingProcessing.
  bool isNewSlicingProcessing = false;

  /// HL7's autoFixSliceNames.
  bool autoFixSliceNames = false;

  /// HL7's wantThrowExceptions.
  bool wantThrowExceptions;

  /// HL7's forPublication.
  bool forPublication = false;

  /// HL7's masterSourceFileNames: the pages of the core specification
  /// (the publisher sets them; the validator does not).
  Set<String>? masterSourceFileNames;

  /// HL7's localFileNames: the pages of the guide being published.
  Set<String>? localFileNames;

  /// HL7's setDefWebRoot: [v], ending in '/'.
  // ignore: avoid_setters_without_getters - the root is nullable until set, so a getter can't match this setter's non-null String type; callers (tool/snapshot_cases/published.dart) only write it.
  set defWebRoot(String v) => _defWebRoot = v.endsWith('/') ? v : '$v/';

  /// HL7's wantFixDifferentialFirstElementType.
  bool wantFixDifferentialFirstElementType = false;

  /// HL7's allowUnknownProfile: `none`, `non-extensions` or `all-types`
  /// (the default).
  String allowUnknownProfile = 'all-types';

  /// Elements whose slicing the generator added (SNAPSHOT_auto_added_slicing).
  final Set<Json> autoAddedSlicing = Set.identity();

  /// Differential elements already reported (SNAPSHOT_DIFF_ERROR_REPORTED).
  final Set<Json> diffErrorReported = Set.identity();

  /// Elements constraining an inherited slice
  /// (SNAPSHOT_INHERITED_INLINE_EXTENSION).
  final Set<Json> inheritedInlineExtension = Set.identity();

  /// The snapshot element each differential element produced
  /// (SNAPSHOT_GENERATED_IN_SNAPSHOT).
  final Expando<Json> generatedInSnapshot = Expando();

  /// The original of each differential copy (SNAPSHOT_diff_source).
  final Expando<Json> diffSource = Expando();

  /// Original markdown, before relative links were fixed
  /// (SNAPSHOT_ORIGINAL_MARKDOWN), by element and field.
  final Expando<Map<String, String>> originalMarkdown = Expando();

  final List<String?> _snapshotStack = [];
  final List<Json> _obligationProfiles = [];
  String? _defWebRoot;

  /// The mapping merger for the snapshot being generated.
  MappingAssistant? mappings;

  /// Mappings to leave out (HL7's suppressedMappings).
  List<String> suppressedMappings = [];

  /// Whether [sd]'s snapshot is being generated.
  bool isGenerating(Json sd) => _generatingSnapshot[sd] ?? false;

  /// HL7's addMessage: an error throws when [wantThrowExceptions].
  void addMessage(
    String path,
    String message,
    SnapshotSeverity severity, {
    bool? ignorable,
  }) {
    messages.add(
      SnapshotMessage(path, message, severity, ignorable: ignorable),
    );
    if (severity == SnapshotSeverity.error && wantThrowExceptions) {
      throw DefinitionException(message);
    }
  }

  void _handleError(String url, String msg) =>
      addMessage(url, msg, SnapshotSeverity.error);

  /// HL7's CanonicalResource.present.
  String present(Json sd) =>
      (sd['title'] ?? sd['name'] ?? sd['url'] ?? '') as String;

  /// HL7's getVersionedUrl.
  String versionedUrl(Json sd) =>
      sd['version'] != null
          ? '${sd['url']}|${sd['version']}'
          : (sd['url'] as String? ?? '');

  /// The StructureDefinition [ref] names, from the context only (HL7's
  /// context.fetchResource(StructureDefinition.class, ...)).
  Future<Json?> fetchStructureDefinition(String? ref) async {
    if (ref == null) return null;
    var url = ref;
    if (url.contains('#')) url = url.substring(0, url.indexOf('#'));
    final sd = await context.fetchResource(url);
    if (sd == null || sd['resourceType'] != 'StructureDefinition') {
      return null;
    }
    // SimpleWorkerContext.fetchResource: a StructureDefinition comes back
    // with its snapshot generated
    await ensureSnapshot(sd);
    return sd;
  }

  /// BaseWorkerContext.generateSnapshot(sd, breadcrumb): generates [sd]'s
  /// snapshot unless that was done; a failure is logged by HL7 and passed
  /// over, here too.
  /// Why generation failed is kept in [snapshotProblem].
  Future<void> ensureSnapshot(Json sd) async {
    if (_generatedSnapshot[sd] ?? false) return;
    if (isGenerating(sd)) {
      throw StateError(
        'Attempt to fetch the profile ${versionedUrl(sd)} while generating '
        'the snapshot for it',
      );
    }
    try {
      await contextGenerateSnapshot(sd);
    } on Object catch (e) {
      // HL7: "not sure what to do in this case?" - logged
      snapshotProblem[sd] = '$e';
    }
  }

  /// HL7's findProfile: the StructureDefinition [ref] names; failing that,
  /// a cross-version extension definition, its snapshot generated.
  Future<Json?> findProfile(String? ref) async {
    if (ref == null) return null;
    var sd = await fetchStructureDefinition(ref);
    if (sd == null) {
      var u = ref.contains('#') ? ref.substring(0, ref.indexOf('#')) : ref;
      if (u.contains('|')) u = u.substring(0, u.indexOf('|'));
      if (xver.status(u) == XVerExtensionStatus.valid) {
        sd = xver.getDefinition(u);
        if (sd != null && !hasSnapshot(sd)) {
          await contextGenerateSnapshot(sd);
        }
      }
    }
    return sd;
  }

  XVerExtensionManager? _xver;

  /// HL7's getXver: the cross-version extension manager, made on first use.
  XVerExtensionManager get xver => _xver ??= XVerExtensionManager(context);

  /// HL7's getWebPath on a StructureDefinition: the context's, or the one
  /// the cross-version manager gave a definition it made.
  String? webPathOf(Json sd) => xverWebPath[sd] ?? context.webPath(sd);

  /// HL7's switch over the cross-version status where a missing profile is
  /// an error: the definition when [url] is a valid cross-version
  /// extension, its snapshot generated against Extension, else null when
  /// [url] is not one; throws for a bad one.
  Future<Json?> xverDefinitionOrThrow(String url, String? webUrl) async {
    if (!xver.matchingUrl(url)) return null;
    switch (xver.status(url)) {
      case XVerExtensionStatus.badVersion:
        throw DefinitionException(
          'Reference to invalid version in extension url $url',
        );
      case XVerExtensionStatus.invalid:
        throw DefinitionException('Reference to invalid extension $url');
      case XVerExtensionStatus.unknown:
        throw DefinitionException('Reference to unknown extension $url');
      case XVerExtensionStatus.notAllowed:
        return null;
      case XVerExtensionStatus.valid:
        final sd = xver.getDefinition(url)!;
        await generateSnapshot(
          await fetchTypeDefinition('Extension'),
          sd,
          sd['url'] as String?,
          webUrl,
          sd['name'] as String?,
        );
        return sd;
    }
  }

  /// HL7's fetchTypeDefinition: the type's definition, its snapshot
  /// generated if it has none (BaseWorkerContext.generateSnapshot).
  Future<Json?> fetchTypeDefinition(String typeName) async {
    if (isAbsoluteUrl(typeName)) {
      final res = await fetchStructureDefinition(typeName);
      if (res != null) return res;
    }
    final sd = await context.fetchTypeDefinitionRaw(typeName);
    if (sd != null) await ensureSnapshot(sd);
    return sd;
  }

  final Map<String, SourcedChildDefinitions> _childMapCache = {};

  /// HL7's getChildMap: the children of [element] in [profile]; with
  /// [chaseTypes], when it has none inline, those of its type ([type]
  /// when given, which HL7 leaves out of its cache key, so neither does
  /// this).
  Future<SourcedChildDefinitions> getChildMap(
    Json profile,
    Json element,
    bool chaseTypes, [
    String? type,
  ]) async {
    final cacheKey =
        'cm.${versionedUrl(profile)}#'
        '${element.hasId ? element.id : element.path}.$chaseTypes';
    final cached = _childMapCache[cacheKey];
    if (cached != null) return cached;
    Json? src = profile;
    var res = <Json>[];
    final elements = snapshotOf(profile);
    final iOffs = elements.indexOf(element) + 1;
    final walksIntoElement =
        elements.length > iOffs &&
        elements[iOffs].path.startsWith(element.path);
    if (element.contentReference != null && !walksIntoElement) {
      List<Json> list;
      String id;
      final ref = element.contentReference!;
      if (ref.startsWith('#')) {
        // internal reference
        id = ref.substring(1);
        list = snapshotOf(profile);
      } else if (ref.contains('#')) {
        // external reference
        final sd = await findProfile(ref);
        if (sd == null) {
          throw DefinitionException(
            "unable to process contentReference '$ref' on element "
            "'${element.id}'",
          );
        }
        src = sd;
        list = snapshotOf(sd);
        id = ref.substring(ref.indexOf('#') + 1);
      } else {
        throw DefinitionException(
          "unable to process contentReference '$ref' on element "
          "'${element.id}'",
        );
      }
      for (final e in list) {
        if (id == e.id) return getChildMap(src, e, true);
      }
      throw DefinitionException(
        formatMessage('UNABLE_TO_RESOLVE_NAME_REFERENCE__AT_PATH_', [
          ref,
          element.path,
        ]),
      );
    }
    final path = element.path;
    for (
      var index = elements.indexOf(element) + 1;
      index < elements.length;
      index++
    ) {
      final e = elements[index];
      if (e.path.startsWith('$path.')) {
        // we only want direct children, not all descendants
        if (!e.path.substring(path.length + 1).contains('.')) res.add(e);
      } else {
        break;
      }
    }
    if (res.isEmpty && chaseTypes) {
      // no in-line children: walk into the type's
      src = null;
      final types = element.types;
      if (type != null) {
        src = await fetchTypeDefinition(type);
      } else if (types.isEmpty) {
        throw DefinitionException(
          'No defined children and no type information on element '
          "'${element.id}'",
        );
      } else if (types.length > 1) {
        // HL7 (since 2025-08-27): pretend it is an Element
        src = await fetchTypeDefinition('Element');
      } else if (types[0].profiles.length > 1) {
        throw DefinitionException(
          'No defined children and multiple possible type profiles '
          "'${element.typeSummary}' on element '${element.id}'",
        );
      } else if (types[0].hasProfile) {
        src = await findProfile(types[0].profiles[0]);
        if (src == null) {
          throw DefinitionException(
            "No defined children and unknown type profile '"
            "${element.typeSummary}' on element '${element.id}'",
          );
        }
      } else {
        src = await fetchTypeDefinition(types[0].workingCode);
        if (src == null) {
          throw DefinitionException(
            "No defined children and unknown type '${element.typeSummary}' "
            "on element '${element.id}'",
          );
        }
      }
      final scd = await getChildMap(src!, snapshotOf(src).first, false);
      res = scd.list;
    }
    final result = SourcedChildDefinitions(src, res);
    _childMapCache[cacheKey] = result;
    return result;
  }

  /// HL7's ContextUtilities.generateSnapshot: makes [p]'s snapshot from its
  /// base, as the worker context does for a profile that has none.
  Future<void> contextGenerateSnapshot(Json p) async {
    if (!hasSnapshot(p) || _isProfileNeedsRegenerate(p)) {
      final baseUrl = p['baseDefinition'] as String?;
      if (baseUrl == null) {
        throw DefinitionException(
          formatMessage('PROFILE___HAS_NO_BASE_AND_NO_SNAPSHOT', [
            p['name'],
            p['url'],
          ]),
        );
      }
      final sd = await fetchStructureDefinition(baseUrl);
      if (sd == null) {
        throw DefinitionException(
          formatMessage('PROFILE___BASE__COULD_NOT_BE_RESOLVED', [
            p['name'],
            p['url'],
            baseUrl,
          ]),
        );
      }
      final msgs = <SnapshotMessage>[];
      final errors = <String>[];
      final pu =
          ProfileUtilities(context, msgs)
            ..autoFixSliceNames = true
            ..wantThrowExceptions = false
            ..forPublication = forPublication
            ..suppressedMappings = suppressedMappings;
      if (sd['derivation'] == 'constraint') {
        await pu.sortDifferential(sd, p, p['url'] as String?, errors, true);
      }
      for (final err in errors) {
        msgs.add(
          SnapshotMessage(
            webPathOf(p) ?? '',
            'Error sorting Differential: $err',
            SnapshotSeverity.error,
          ),
        );
      }
      await pu.generateSnapshot(
        sd,
        p,
        p['url'] as String?,
        context.webRoot(sd),
        p['name'] as String?,
      );
      for (final msg in msgs) {
        if (msg.severity == SnapshotSeverity.error && msg.ignorable != true) {
          throw DefinitionException(
            formatMessage('PROFILE___ELEMENT__ERROR_GENERATING_SNAPSHOT_', [
              p['name'],
              p['url'],
              msg.path,
              msg.message,
            ]),
          );
        }
      }
      if (!hasSnapshot(p)) {
        throw DefinitionException(
          formatMessage('PROFILE___ERROR_GENERATING_SNAPSHOT', [
            p['name'],
            p['url'],
          ]),
        );
      }
    }
    _generatedSnapshot[p] = true;
  }

  /// HL7's isProfileNeedsRegenerate: SDC's QuestionnaireResponse profile
  /// is generated again, once.
  bool _isProfileNeedsRegenerate(Json p) {
    final needs =
        _regenerationTracker[p] == null &&
        p['url'] ==
            'http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaireresponse';
    if (needs) _regenerationTracker[p] = true;
    return needs;
  }

  /// Generates [sd]'s snapshot from its base, as ProfilePathProcessor does
  /// for a type profile that has none.
  Future<void> generateSnapshotFor(Json sd, String? webUrl) async {
    final base = await fetchStructureDefinition(
      sd['baseDefinition'] as String?,
    );
    if (base == null) {
      throw DefinitionException(
        formatMessage('UNABLE_TO_FIND_BASE__FOR_', [
          sd['baseDefinition'],
          sd['url'],
        ]),
      );
    }
    await generateSnapshot(
      base,
      sd,
      sd['url'] as String?,
      webUrl,
      sd['name'] as String?,
    );
  }

  void _checkNotGenerating(Json sd, String role) {
    if (isGenerating(sd)) {
      throw DefinitionException(
        formatMessage(
          'ATTEMPT_TO_USE_A_SNAPSHOT_ON_PROFILE__AS__BEFORE_IT_IS_GENERATED',
          [sd['url'], role],
        ),
      );
    }
  }

  /// HL7's generateSnapshot: makes [derived]'s snapshot from [base]'s and
  /// [derived]'s differential.
  Future<void> generateSnapshot(
    Json? base,
    Json? derived,
    String? url,
    String? webUrl,
    String? profileName,
  ) async {
    if (base == null) {
      throw DefinitionException(formatMessage('NO_BASE_PROFILE_PROVIDED'));
    }
    if (derived == null) {
      throw DefinitionException(formatMessage('NO_DERIVED_STRUCTURE_PROVIDED'));
    }
    _checkNotGenerating(
      base,
      'Base for generating a snapshot for the profile ${derived['url']}',
    );
    _checkNotGenerating(derived, 'Focus for generating a snapshot');
    if (base['type'] == null) {
      throw DefinitionException(
        formatMessage('BASE_PROFILE__HAS_NO_TYPE', [base['url']]),
      );
    }
    if (derived['type'] == null) {
      throw DefinitionException(
        formatMessage('DERIVED_PROFILE__HAS_NO_TYPE', [derived['url']]),
      );
    }
    if (derived['derivation'] == null) {
      throw DefinitionException(
        formatMessage(
          'DERIVED_PROFILE__HAS_NO_DERIVATION_VALUE_AND_SO_CANT_BE_PROCESSED',
          [derived['url']],
        ),
      );
    }
    if (base['type'] != derived['type'] &&
        derived['derivation'] == 'constraint') {
      throw DefinitionException(
        formatMessage('BASE__DERIVED_PROFILES_HAVE_DIFFERENT_TYPES____VS___', [
          base['url'],
          base['type'],
          derived['url'],
          derived['type'],
        ]),
      );
    }
    if (!hasSnapshot(base)) {
      final sdb = await findProfile(base['baseDefinition'] as String?);
      if (sdb == null) {
        throw DefinitionException(
          formatMessage('UNABLE_TO_FIND_BASE__FOR_', [
            base['baseDefinition'],
            base['url'],
          ]),
        );
      }
      _checkNotGenerating(sdb, 'an extension base');
      final wp = webPathOf(sdb);
      await generateSnapshot(
        sdb,
        base,
        base['url'] as String?,
        wp != null ? _extractBaseUrl(wp) : webUrl,
        base['name'] as String?,
      );
    }
    if (hasExtension(base, _extTypeParameter)) {
      await _checkTypeParameters(base, derived);
    }
    if (_snapshotStack.contains(derived['url'])) {
      throw DefinitionException(
        formatMessage(
          'CIRCULAR_SNAPSHOT_REFERENCES_DETECTED_CANNOT_GENERATE_SNAPSHOT_'
          'STACK__',
          ['[${_snapshotStack.join(', ')}]'],
        ),
      );
    }
    _generatingSnapshot[derived] = true;
    _snapshotStack.add(derived['url'] as String?);
    final oldMappings = mappings;
    var webRoot = webUrl;
    try {
      if (webRoot != null && webRoot.isNotEmpty && !webRoot.endsWith('/')) {
        webRoot = '$webRoot/';
      }
      _defWebRoot ??= webRoot;
      derived['snapshot'] = <String, dynamic>{'element': <dynamic>[]};
      try {
        final derivedDiff = differentialOf(derived);
        _checkDifferential(
          derivedDiff,
          _typeName(derived),
          derived['url'] as String?,
        );
        _checkDifferentialSliceNames(derivedDiff, derived['url'] as String?);
        await _checkDifferentialBaseType(derived);
        await _copyInheritedExtensions(base, derived, webRoot);
        await _findInheritedObligationProfiles(derived);
        for (final e in differentialOf(derived)) {
          generatedInSnapshot[e] = null;
          diffErrorReported.remove(e);
        }
        // we make a copy here because we're sometimes going to hack the
        // differential while processing it
        final diff = _cloneDiff(differentialOf(derived));
        await SnapshotGenerationPreProcessor(this).process(diff, derived);
        var baseSnapshot = snapshotOf(base);
        if (derived['derivation'] == 'specialization') {
          baseSnapshot = _cloneSnapshot(
            baseSnapshot,
            _typeName(base),
            _typeName(derived),
          );
        }
        mappings = MappingAssistant(
          base,
          derived,
          context.version,
          suppressedMappings,
        );
        final result = snapshotOf(derived);
        await ProfilePathProcessor.processPathsFrom(
          this,
          base,
          derived,
          url,
          webRoot,
          diff,
          baseSnapshot,
          result,
        );
        await _checkGroupConstraints(derived);
        _removeTargetProfilesForOtherVersions(derived);
        if (derived['derivation'] == 'specialization') {
          var i = 0;
          for (final e in diff) {
            if (generatedInSnapshot[e] == null && e.path.contains('.')) {
              final existing = _getElementInCurrentContext(e.path, result);
              if (existing != null) {
                generatedInSnapshot[e] = existing;
                await updateFromDefinition(
                  existing,
                  e,
                  profileName ?? '',
                  false,
                  url,
                  base,
                  derived,
                  'StructureDefinition.differential.element[$i]',
                  fromSlicer: false,
                );
              } else {
                final insertionPoint = _findLastChildForParent(e.path, result);
                final outcome = updateURLs(url, webRoot, deepCopy(e), true);
                generatedInSnapshot[e] = outcome;
                markExtensions(outcome, true, derived);
                result.insert(insertionPoint, outcome);
                if (_walksInto(diff, e)) {
                  if (e.types.length > 1) {
                    throw DefinitionException(
                      'Unsupported scenario: specialization walks into '
                      'multiple types at ${e.id}',
                    );
                  }
                  await _addInheritedElementsForSpecialization(
                    result,
                    outcome,
                    outcome.types.isEmpty ? '' : outcome.types[0].workingCode,
                    outcome.path,
                    url,
                    webRoot,
                  );
                }
              }
            }
            i++;
          }
        }
        for (var i = 0; i < result.length; i++) {
          final ed = result[i];
          if (ed.types.length > 1) {
            final keep = <Json>[];
            for (final tr in ed.types) {
              final typeSlice = _findTypeSlice(
                result,
                i,
                ed.path,
                tr.workingCode,
              );
              if (typeSlice == null || !typeSlice.prohibited) keep.add(tr);
            }
            ed.types = keep;
          }
        }
        if (derived['kind'] != 'logical' &&
            result.isNotEmpty &&
            result[0].types.isNotEmpty) {
          throw DefinitionException(
            formatMessage('TYPE_ON_FIRST_SNAPSHOT_ELEMENT_FOR__IN__FROM_', [
              result[0].path,
              derived['url'],
              base['url'],
            ]),
          );
        }
        mappings!.update();
        if (_typeName(derived) == 'Extension' &&
            listOf(derived, 'context').isEmpty) {
          for (final c in listOf(base, 'context')) {
            listFor(derived, 'context').add(deepCopy(c));
          }
        }
        setIds(derived, false);
        final missing = <String>[];
        var i = 0;
        for (final e in diff) {
          final src = diffSource[e];
          if (src != null && generatedInSnapshot[e] != null) {
            generatedInSnapshot[src] = generatedInSnapshot[e];
          }
          if (generatedInSnapshot[e] == null) {
            missing.add(e.hasId ? 'id: ${e.id}' : 'path: ${e.path}');
            if (e.hasId && !diffErrorReported.contains(e)) {
              addMessage(
                'StructureDefinition.differential.element[$i]',
                'No match found for ${e.id} in the generated snapshot: check '
                    'that the path and definitions are legal in the '
                    'differential (including order)',
                SnapshotSeverity.error,
              );
            }
          }
          i++;
        }
        if (missing.isNotEmpty) {
          final ce = missing.length;
          _handleError(
            url ?? '',
            'The profile ${derived['url']} has $ce '
            '${ce == 1 ? 'element' : 'elements'} in the differential '
            "(${missing.join(', ')}) that don't have a matching element in "
            'the snapshot: check that the path and definitions are legal in '
            'the differential (including order)',
          );
        }
        for (final ed in result) {
          for (final mm in listOf(ed, 'mapping')) {
            if (mm['map'] is String) mm['map'] = (mm['map'] as String).trim();
          }
          for (final s in listOf(ed, 'constraint')) {
            final ref = s['source'];
            if (ref is String && !isAbsoluteUrl(ref)) {
              s['source'] =
                  ref.contains('.')
                      ? 'http://hl7.org/fhir/StructureDefinition/'
                          '${ref.substring(0, ref.indexOf('.'))}#$ref'
                      : 'http://hl7.org/fhir/StructureDefinition/$ref';
            }
          }
        }
        if (derived['derivation'] == 'specialization') {
          for (final ed in result) {
            if (!ed.hasBase) {
              ed['base'] = <String, dynamic>{
                'path': ed.path,
                'min': ed.min,
                'max': ed.max,
              };
            }
          }
        }
        _prohibitExcludedTypeSlices(result);
        _checkSliceCardinalitySums(derived);
        i = 0;
        for (final ed in result) {
          for (final t in ed.types) {
            for (final u in t.profiles) {
              final sd = await findProfile(u);
              if (sd == null) {
                addMessage(
                  'StructureDefinition.snapshot.element[$i]',
                  'The type of profile $u cannot be checked as the profile '
                      'is not known',
                  SnapshotSeverity.warning,
                );
              } else {
                var wt = t.workingCode;
                if (ed.path == 'Bundle.entry.response.outcome') {
                  wt = 'OperationOutcome';
                }
                var tt = sd['type'] as String?;
                final pi = t.profiles.indexOf(u);
                final elementProfile = profileExtension(
                  t,
                  pi,
                  extProfileElement,
                );
                if (elementProfile != null) {
                  final edt = getById(snapshotOf(sd), elementProfile);
                  if (edt == null) {
                    _handleError(
                      url ?? '',
                      'The profile $u has type ${sd['type']} which is not '
                      'consistent with the stated type $wt',
                    );
                  } else {
                    tt = edt.typeSummary;
                  }
                }
                if (tt != wt) {
                  final ok =
                      elementProfile == null && await _isCompatibleType(wt, sd);
                  if (!ok) {
                    _handleError(
                      url ?? '',
                      'The profile $u has type ${sd['type']} which is not '
                      'consistent with the stated type $wt',
                    );
                  }
                }
              }
            }
          }
          i++;
        }
      } on Object {
        derived.remove('snapshot');
        rethrow;
      }
    } finally {
      mappings = oldMappings;
      _generatingSnapshot[derived] = false;
      _snapshotStack.remove(derived['url']);
    }
    if (base['version'] != null) {
      addExtension(derived['snapshot'] as Json, _extVersionBase, {
        'valueString': base['version'],
      });
    }
    _generatedSnapshot[derived] = true;
  }

  static String _extractBaseUrl(String url) {
    if (url.contains('/')) return url.substring(0, url.lastIndexOf('/'));
    return url;
  }

  String _typeName(Json sd) {
    final t = sd['type'] as String? ?? '';
    return t.contains('/') ? t.substring(t.lastIndexOf('/') + 1) : t;
  }

  int _findLastChildForParent(String path, List<Json> element) {
    final parentPath = path.substring(0, path.lastIndexOf('.'));
    var index = -1;
    for (var i = 0; i < element.length; i++) {
      if (element[i].path == parentPath) {
        index = i;
        break;
      }
    }
    if (index == -1) {
      throw DefinitionException(
        'Unable to find parent path $parentPath for element $path (internal '
        'code error)',
      );
    }
    while (index < element.length &&
        element[index].path.startsWith(parentPath)) {
      index++;
    }
    return index;
  }

  Json? _findTypeSlice(List<Json> list, int i, String path, String typeCode) {
    for (var j = i + 1; j < list.length; j++) {
      final ed = list[j];
      if (_pathMatchesEd(path, ed) &&
          ed.types.length == 1 &&
          typeCode == ed.types[0].workingCode) {
        return ed;
      }
    }
    return null;
  }

  bool _pathMatchesEd(String path, Json ed) {
    final p = ed.path;
    if (path == p) return true;
    if (path.endsWith('[x]')) {
      final stem = path.substring(0, path.length - 3);
      if (p.startsWith(stem) &&
          p.length > stem.length &&
          !p.substring(stem.length).contains('.')) {
        return true;
      }
    }
    return false;
  }

  void _prohibitExcludedTypeSlices(List<Json> snapshot) {
    final typeSlicers = <String, Json>{};
    for (final ed in snapshot) {
      if (!ed.hasSliceName) {
        if (isTypeSlicing(ed)) {
          typeSlicers[ed.path] = ed;
        } else {
          typeSlicers.remove(ed.path);
        }
      } else if (typeSlicers.containsKey(ed.path) &&
          ed.types.length == 1 &&
          ed.max != '0') {
        final slicer = typeSlicers[ed.path]!;
        final tc = ed.types[0].workingCode;
        var allowed = !slicer.hasType;
        for (final t in slicer.types) {
          if (t.workingCode == tc) allowed = true;
        }
        if (!allowed && ed.min == 0) ed.max = '0';
      }
    }
  }

  void _checkSliceCardinalitySums(Json derived) {
    var tn = derived['type'] as String? ?? '';
    if (tn.contains('/')) tn = tn.substring(tn.lastIndexOf('/') + 1);
    final slices = <String, _ElementDefinitionCounter>{};
    final reslices = <String, _ElementDefinitionCounter>{};
    final slicesByName = <String, _ElementDefinitionCounter>{};
    var i = 0;
    int dots(String s) => '.'.allMatches(s).length;
    for (final ed in snapshotOf(derived)) {
      if (ed.hasSlicing && !ed.hasSliceName) {
        slices[ed.path] = _ElementDefinitionCounter(ed, i);
      } else if (!ed.hasSlicing) {
        final toRemove = [
          for (final s in slices.keys)
            if (dots(s) >= dots(ed.path) && s != ed.path) s,
        ];
        for (final s in toRemove) {
          final slice = slices[s]!;
          _checkResliceCounts(s, slice, reslices);
          _checkSliceCounts(slice);
          slices.remove(s);
        }
      }
      if (ed.path.contains('.') && !ed.path.startsWith('$tn.')) {
        throw DefinitionException(
          "The element ${ed.id} in the profile '${versionedUrl(derived)} "
          "doesn't have the right path (should start with $tn.",
        );
      }
      if (ed.hasSliceName && !slices.containsKey(ed.path)) {
        addMessage(
          'StructureDefinition.snapshot.element[$i]',
          'The element ${ed.id} launches straight into slicing without the '
              'slicing being set up properly first',
          SnapshotSeverity.error,
          ignorable: true,
        );
      }
      final sn = ed.sliceName;
      if (sn != null &&
          ed.hasSliceName &&
          slices.containsKey(ed.path) &&
          sn.contains('/') &&
          slicesByName.containsKey(
            '${ed.path}:${sn.substring(0, sn.lastIndexOf('/'))}',
          )) {
        final key = '${ed.path}:${sn.substring(0, sn.lastIndexOf('/'))}';
        final resliced = slicesByName[key]!;
        reslices.putIfAbsent(
          key,
          () => _ElementDefinitionCounter(resliced.focus, resliced.index),
        );
        slicesByName['${ed.path}:$sn'] = _ElementDefinitionCounter(ed, i);
        if (!reslices[key]!.count(ed, sn)) {
          addMessage(
            'StructureDefinition.snapshot.element[$i]',
            formatMessage('SNAPSHOT_DUPLICATE_SLICE_NAME', [sn, ed.id, '$i']),
            SnapshotSeverity.error,
            ignorable: true,
          );
        }
      } else if (sn != null && ed.hasSliceName && slices.containsKey(ed.path)) {
        slicesByName['${ed.path}:$sn'] = _ElementDefinitionCounter(ed, i);
        if (!slices[ed.path]!.count(ed, sn)) {
          addMessage(
            'StructureDefinition.snapshot.element[$i]',
            formatMessage('SNAPSHOT_DUPLICATE_SLICE_NAME', [sn, ed.id, '$i']),
            SnapshotSeverity.error,
            ignorable: true,
          );
        }
      }
      i++;
    }
    for (final s in slices.keys) {
      final slice = slices[s]!;
      _checkResliceCounts(s, slice, reslices);
      _checkSliceCounts(slice);
    }
  }

  void _checkResliceCounts(
    String path,
    _ElementDefinitionCounter slicer,
    Map<String, _ElementDefinitionCounter> reslices,
  ) {
    int slashes(String s) => '/'.allMatches(s).length;
    final keys = [
      for (final key in reslices.keys)
        if (key.startsWith('$path:')) key,
    ]..sort((k1, k2) => slashes(k2).compareTo(slashes(k1)));
    for (final key in keys) {
      final resliced = reslices.remove(key)!;
      _checkSliceCounts(resliced);
      if (resliced.countMin > resliced.focus.min) {
        final sliceName = key.substring(path.length + 1);
        final parent =
            (sliceName.contains('/')
                ? reslices['$path:'
                    '${sliceName.substring(0, sliceName.lastIndexOf('/'))}']
                : null) ??
            slicer;
        parent.countMin =
            parent.countMin + resliced.countMin - resliced.focus.min;
      }
    }
  }

  void _checkSliceCounts(_ElementDefinitionCounter slice) {
    var count = slice.checkMin();
    // type slicing if repeats = 1
    final repeats = slice.focus.base?['max'] != '1';
    if (count > -1 && repeats) {
      if (autoAddedSlicing.contains(slice.focus)) {
        slice.focus.min = count;
      } else if (slice.focus.max == '*' ||
          !slice.focus.hasMax ||
          count <= int.parse(slice.focus.max!)) {
        addMessage(
          'StructureDefinition.snapshot.element[${slice.index}]',
          formatMessage('SD_SLICE_MIN_EXCEEDS_SLICER', [
            slice.focus.id,
            slice.focus.min,
            count,
          ]),
          forPublication
              ? SnapshotSeverity.error
              : SnapshotSeverity.information,
          ignorable: true,
        );
      }
    }
    count = slice.checkMax();
    if (count > -1 && repeats) {
      addMessage(
        'StructureDefinition.snapshot.element[${slice.index}]',
        formatMessage('SD_SLICE_MAX_EXCEEDS_SLICER', [
          slice.focus.id,
          slice.focus.max,
          count,
        ]),
        SnapshotSeverity.information,
      );
    }
  }

  Future<void> _checkTypeParameters(Json base, Json derived) async {
    String? sub(Json sd) {
      final ext = extensionByUrl(sd, _extTypeParameter);
      if (ext == null) return null;
      for (final s in listOf(ext, 'extension')) {
        if (s['url'] == 'type') return extensionValue(s);
      }
      return null;
    }

    final bt = sub(base);
    if (!hasExtension(derived, _extTypeParameter)) {
      throw DefinitionException(
        formatMessage('SD_TYPE_PARAMETER_MISSING', [
          versionedUrl(base),
          bt,
          versionedUrl(derived),
        ]),
      );
    }
    final dt = sub(derived);
    final bsd = bt == null ? null : await fetchTypeDefinition(bt);
    final dsd = dt == null ? null : await fetchTypeDefinition(dt);
    if (bsd == null) {
      throw DefinitionException(
        formatMessage('SD_TYPE_PARAMETER_UNKNOWN', [versionedUrl(base), bt]),
      );
    }
    if (dsd == null) {
      throw DefinitionException(
        formatMessage('SD_TYPE_PARAMETER_UNKNOWN', [versionedUrl(derived), dt]),
      );
    }
    Json? t = dsd;
    while (t != null && !identical(t, bsd)) {
      t = await findProfile(t['baseDefinition'] as String?);
    }
    if (t == null) {
      throw DefinitionException(
        formatMessage('SD_TYPE_PARAMETER_INVALID', [
          versionedUrl(base),
          bt,
          versionedUrl(derived),
          dt,
        ]),
      );
    }
  }

  Json? _getElementInCurrentContext(String path, List<Json> list) {
    String head(String p) =>
        p.contains('.') ? p.substring(0, p.lastIndexOf('.') + 1) : p;
    for (var i = list.length - 1; i >= 0; i--) {
      final t = list[i];
      if (t.path == path) return t;
      if (!path.startsWith(head(t.path))) return null;
    }
    return null;
  }

  Future<void> _findInheritedObligationProfiles(Json derived) async {
    for (final ext in extensionsOf(derived)) {
      if (ext['url'] != _extObligationInheritsNew &&
          ext['url'] != _extObligationInheritsOld) {
        continue;
      }
      final op = await findProfile(ext['valueCanonical'] as String?);
      if (op != null &&
          (extensionValue(extensionByUrl(op, _extObligationProfileFlagNew)) ==
                  'true' ||
              extensionValue(
                    extensionByUrl(op, _extObligationProfileFlagOld),
                  ) ==
                  'true')) {
        if (_noVersion(derived['baseDefinition'] as String?) ==
            _noVersion(op['baseDefinition'] as String?)) {
          _obligationProfiles.add(op);
        }
      }
    }
  }

  static String? _noVersion(String? url) =>
      url == null || !url.contains('|')
          ? url
          : url.substring(0, url.indexOf('|'));

  Future<void> _copyInheritedExtensions(
    Json base,
    Json derived,
    String? webUrl,
  ) async {
    for (final ext in extensionsOf(base)) {
      final u = ext['url'] as String?;
      if (nonInheritedEdUrls.contains(u)) continue;
      final action = await _getExtensionAction(u);
      if (action == 'ignore') continue;
      final exists = u != null && hasExtension(derived, u);
      if (action == 'add' || !exists) {
        final next = deepCopy(ext);
        if (next['valueMarkdown'] is String) {
          next['valueMarkdown'] = processRelativeUrls(
            next['valueMarkdown'] as String,
            webUrl,
            false,
          );
        }
        listFor(derived, 'extension').add(next);
      } else if (action == 'overwrite') {
        final oext = extensionByUrl(derived, u)!;
        final next = deepCopy(ext);
        if (next['valueMarkdown'] is String) {
          next['valueMarkdown'] = processRelativeUrls(
            next['valueMarkdown'] as String,
            webUrl,
            false,
          );
        }
        oext.removeWhere(
          (k, _) => k.startsWith('value') || k.startsWith('_value'),
        );
        for (final e in next.entries) {
          if (e.key.startsWith('value') || e.key.startsWith('_value')) {
            oext[e.key] = e.value;
          }
        }
      }
    }
  }

  Future<String> _getExtensionAction(String? url) async {
    if (url == null) return 'defer';
    // HL7: context.fetchResourceRaw - no snapshot is generated
    final sd = await context.fetchResource(url);
    if (sd != null && hasExtension(sd, _extSnapshotBehavior)) {
      return extensionValue(extensionByUrl(sd, _extSnapshotBehavior)) ??
          'defer';
    }
    return 'defer';
  }

  Future<void> _addInheritedElementsForSpecialization(
    List<Json> snapshot,
    Json focus,
    String type,
    String path,
    String? url,
    String? weburl,
  ) async {
    final sd = await fetchTypeDefinition(type);
    if (sd != null) {
      for (final ed in snapshotOf(sd)) {
        if (ed.path.contains('.')) {
          final outcome = updateURLs(url, weburl, deepCopy(ed), true);
          outcome.path = outcome.path.replaceAll(_typeName(sd), path);
          markExtensions(outcome, false, sd);
          snapshot.add(outcome);
        } else {
          listFor(focus, 'constraint').addAll(
            deepCopy(listOf(ed, 'constraint')),
          );
          dropEmpty(focus, 'constraint');
          for (final ext in extensionsOf(ed)) {
            final u = ext['url'] as String?;
            if (!nonInheritedEdUrls.contains(u) &&
                (u == null || !hasExtension(focus, u))) {
              listFor(focus, 'extension').add(
                _markExtensionSource(deepCopy(ext), false, sd),
              );
            }
          }
        }
      }
    }
  }

  bool _walksInto(List<Json> list, Json ed) {
    final i = list.indexOf(ed);
    return i < list.length - 1 && list[i + 1].path.startsWith('${ed.path}.');
  }

  Future<void> _checkDifferentialBaseType(Json derived) async {
    final diff = differentialOf(derived);
    if (diff.isNotEmpty && !diff[0].path.contains('.') && diff[0].hasType) {
      if (wantFixDifferentialFirstElementType &&
          await _typeMatchesAncestor(
            diff[0].types,
            derived['baseDefinition'] as String?,
          )) {
        diff[0].remove('type');
      } else if (derived['kind'] != 'logical') {
        throw DefinitionException(
          formatMessage('TYPE_ON_FIRST_DIFFERENTIAL_ELEMENT'),
        );
      }
    }
  }

  Future<bool> _typeMatchesAncestor(List<Json> type, String? baseDef) async {
    final sd = await findProfile(baseDef);
    return sd != null && type.length == 1 && sd['type'] == type[0].code;
  }

  Future<void> _checkGroupConstraints(Json derived) async {
    final toRemove = <Json>[];
    final snapshot = snapshotOf(derived);
    for (final element in snapshot) {
      if (!toRemove.contains(element) &&
          !element.hasSlicing &&
          element.max != '0') {
        await _checkForChildrenInGroup(derived, toRemove, element);
      }
    }
    snapshot.removeWhere(toRemove.contains);
  }

  Future<void> _checkForChildrenInGroup(
    Json derived,
    List<Json> toRemove,
    Json element,
  ) async {
    final children = _getChildren(derived, element);
    final groups = await _readChoices(element, children);
    for (final group in groups) {
      String? mandated;
      final names = <String>{};
      for (final ed in children) {
        final name = tail(ed.path);
        if (!names.add(name)) throw DefinitionException('huh?');
        if (group.contains(name) && ed.min == 1) {
          if (mandated == null) {
            mandated = name;
          } else {
            throw DefinitionException(
              'Error: there are two mandatory elements in ${derived['url']} '
              'when there can only be one: $mandated and $name',
            );
          }
        }
      }
      if (mandated != null) {
        for (final ed in children) {
          final name = tail(ed.path);
          if (group.contains(name) && mandated != name) {
            ed.max = '0';
            _addAllChildren(derived, ed, toRemove);
          }
        }
      }
    }
  }

  /// HL7's readChoices: the choice groups [element]'s constraints define
  /// over [children].
  Future<List<List<String>>> _readChoices(
    Json element,
    List<Json> children,
  ) async {
    final result = <List<String>>[];
    for (final c in listOf(element, 'constraint')) {
      final grp = await processConstraint(children, c);
      if (grp != null) result.add(grp);
    }
    return result;
  }

  /// HL7's processConstraint: when [c] reads `(a | b | ...).count() = 1`
  /// (or `<= 1`) over names that are all children, at least two of them
  /// allowed, the names; otherwise null. The FHIRPath is parsed with
  /// unknown functions allowed, as HL7 does.
  Future<List<String>?> processConstraint(List<Json> children, Json c) async {
    final expression = c['expression'];
    if (expression is! String) return null;
    final fpe = await context.fhirPathEngine;
    fpe.allowUnknownFunctions = true;
    ExpressionNode expr;
    try {
      expr = fpe.parse(expression);
    } on Object {
      fpe.allowUnknownFunctions = false;
      return null;
    }
    fpe.allowUnknownFunctions = false;
    if (expr.kind != ExpressionNodeKind.group ||
        expr.opNext == null ||
        !(expr.operation == FpOperation.Equals ||
            expr.operation == FpOperation.LessOrEqual)) {
      return null;
    }
    var n1 = expr.group;
    final n2 = expr.opNext!;
    if (n2.kind != ExpressionNodeKind.constant ||
        n2.inner != null ||
        n2.opNext != null ||
        n2.constant?.primitiveValue != '1') {
      return null;
    }
    final elements = <String>[];
    while (n1 != null) {
      if (n1.kind != ExpressionNodeKind.name || n1.inner != null) return null;
      elements.add(n1.name!);
      if (n1.operation == null || n1.operation == FpOperation.Union) {
        n1 = n1.opNext;
      } else {
        return null;
      }
    }
    var total = 0;
    for (final n in elements) {
      var found = false;
      for (final child in children) {
        if (n == tail(child.path)) {
          found = true;
          if (child.max != '0') total++;
        }
      }
      if (!found) return null;
    }
    if (total <= 1) return null;
    return elements;
  }

  List<Json> _getChildren(Json derived, Json element) {
    final elements = snapshotOf(derived);
    var index = elements.indexOf(element) + 1;
    final path = '${element.path}.';
    final list = <Json>[];
    while (index < elements.length) {
      final e = elements[index];
      final p = e.path;
      if (p.startsWith(path) && !e.hasSliceName) {
        if (!p.substring(path.length).contains('.')) list.add(e);
        index++;
      } else {
        break;
      }
    }
    return list;
  }

  void _addAllChildren(Json derived, Json element, List<Json> toRemove) {
    final elements = snapshotOf(derived);
    var index = elements.indexOf(element) + 1;
    final path = '${element.path}.';
    while (index < elements.length && elements[index].path.startsWith(path)) {
      final child = elements[index];
      if (!child.path.substring(path.length).contains('.')) {
        toRemove.add(child);
        _addAllChildren(derived, child, toRemove);
      }
      index++;
    }
  }

  void _checkDifferentialSliceNames(List<Json> elements, String? url) {
    final seen = <String>{};
    final stack = <List<String>>[];
    for (final ed in elements) {
      final p = ed.path;
      while (stack.isNotEmpty && !p.startsWith('${stack.last[0]}.')) {
        stack.removeLast();
      }
      final key =
          (stack.isEmpty
              ? p
              : stack.last[1] + p.substring(stack.last[0].length)) +
          (ed.hasSliceName ? ':${ed.sliceName}' : '');
      if (ed.hasSliceName && !seen.add(key)) {
        throw DefinitionException(
          formatMessage('SNAPSHOT_DIFF_DUPLICATE_SLICE_NAME', [
            ed.sliceName,
            p,
            url,
          ]),
        );
      }
      stack.add([p, key]);
    }
  }

  void _checkDifferential(List<Json> elements, String type, String? url) {
    const first = true;
    final t =
        type.contains('/') ? type.substring(type.lastIndexOf('/') + 1) : type;
    for (final ed in elements) {
      if (ed['path'] == null) {
        throw DefinitionException(
          formatMessage('NO_PATH_ON_ELEMENT_IN_DIFFERENTIAL_IN_', [url]),
        );
      }
      final p = ed.path;
      // HL7 never clears `first`, so the root may appear anywhere
      if (!((first && t == p) || p.startsWith('$t.'))) {
        throw DefinitionException(
          formatMessage('ILLEGAL_PATH__IN_DIFFERENTIAL_IN__MUST_START_WITH_', [
            p,
            url,
            t,
            " (or be '$t')",
          ]),
        );
      }
      if (p.contains('.')) {
        for (final pp in p.split('.')) {
          if (pp.isEmpty) {
            throw DefinitionException(
              formatMessage(
                'ILLEGAL_PATH__IN_DIFFERENTIAL_IN__NAME_PORTION_MISING_',
                [p, url],
              ),
            );
          }
          if (pp.length > 64) {
            throw DefinitionException(
              formatMessage(
                'ILLEGAL_PATH__IN_DIFFERENTIAL_IN__NAME_PORTION_EXCEEDS_64_'
                'CHARS_IN_LENGTH',
                [p, url],
              ),
            );
          }
          for (final ch in pp.runes) {
            final c = String.fromCharCode(ch);
            if (RegExp(r'\s', unicode: true).hasMatch(c)) {
              throw DefinitionException(
                formatMessage(
                  'ILLEGAL_PATH__IN_DIFFERENTIAL_IN__NO_UNICODE_WHITESPACE',
                  [p, url],
                ),
              );
            }
            if (',:;\'"/|?!@#\$%^&*(){}'.contains(c) ||
                ch < 0x20 ||
                ch > 0x7a) {
              throw DefinitionException(
                formatMessage(
                  'ILLEGAL_PATH__IN_DIFFERENTIAL_IN__ILLEGAL_CHARACTER_',
                  [p, url, c],
                ),
              );
            }
          }
          if (pp.contains('[') || pp.contains(']')) {
            final stem = pp.length >= 3 ? pp.substring(0, pp.length - 3) : pp;
            if (!pp.endsWith('[x]') ||
                stem.contains('[') ||
                stem.contains(']')) {
              throw DefinitionException(
                formatMessage(
                  'ILLEGAL_PATH__IN_DIFFERENTIAL_IN__ILLEGAL_CHARACTERS_',
                  [p, url],
                ),
              );
            }
          }
        }
      }
    }
  }

  Future<bool> _isCompatibleType(String base, Json sdt) async {
    final sdb = await context.fetchTypeDefinitionRaw(base);
    if (sdb == null) return false;
    if (sdb['type'] == sdt['type']) return true;
    var sd = await context.fetchTypeDefinitionRaw(sdt['type'] as String? ?? '');
    while (sd != null) {
      if (sd['type'] == sdb['type']) return true;
      if (sd['url'] == sdb['url']) return true;
      sd = await findProfile(sd['baseDefinition'] as String?);
    }
    return false;
  }

  /// HL7's ElementDefinition.copy() while a snapshot is generated, which
  /// copies user data too (Base.setCopyUserData(true)): the copy keeps the
  /// differential element it came from.
  Json copyElement(Json e) {
    final c = deepCopy(e);
    final src = diffSource[e];
    if (src != null) diffSource[c] = src;
    return c;
  }

  List<Json> _cloneDiff(List<Json> source) {
    final diff = <Json>[];
    for (final sed in source) {
      final ted = deepCopy(sed);
      diff.add(ted);
      diffSource[ted] = sed;
    }
    return diff;
  }

  List<Json> _cloneSnapshot(
    List<Json> source,
    String baseType,
    String derivedType,
  ) => [
    for (final sed in source)
      deepCopy(sed)
        ..id = sed.id?.replaceFirst(RegExp(baseType), derivedType)
        ..path = sed.path.replaceFirst(RegExp(baseType), derivedType),
  ];

  /// HL7's getById.
  Json? getById(List<Json> list, String baseId) {
    for (final t in list) {
      if (baseId == t.id) return t;
    }
    return null;
  }

  /// HL7's updateConstraintSources.
  void updateConstraintSources(Json ed, String? url) {
    for (final c in listOf(ed, 'constraint')) {
      if (c['source'] == null && url != null) c['source'] = url;
    }
  }

  /// HL7's getListOfTypes.
  Set<String> getListOfTypes(Json e) => {for (final t in e.types) t.code};

  /// HL7's getTypeForElement.
  Future<Json> getTypeForElement(
    List<Json> differential,
    int diffCursor,
    String profileName,
    List<Json> diffMatches,
    Json outcome,
    String? webUrl,
    Json? srcSD,
  ) async {
    if (outcome.types.isEmpty) {
      if (outcome.hasContentReference) {
        throw DefinitionException(
          formatMessage('UNABLE_TO_RESOLVE_CONTENT_REFERENCE_IN_THIS_CONTEXT', [
            outcome.contentReference,
            outcome.id,
            outcome.path,
          ]),
        );
      }
      throw DefinitionException(
        formatMessage('_HAS_NO_CHILDREN__AND_NO_TYPES_IN_PROFILE_', [
          diffMatches[0].path,
          differential[diffCursor].path,
          profileName,
        ]),
      );
    }
    if (outcome.types.length > 1) {
      for (final t in outcome.types) {
        if (t.workingCode != 'Reference') {
          throw DefinitionException(
            formatMessage('_HAS_CHILDREN__AND_MULTIPLE_TYPES__IN_PROFILE_', [
              diffMatches[0].path,
              differential[diffCursor].path,
              typeCode(outcome.types),
              profileName,
            ]),
          );
        }
      }
    }
    final dt = await getProfileForDataType(outcome.types[0], webUrl, srcSD);
    if (dt == null) {
      throw DefinitionException(
        formatMessage('UNKNOWN_TYPE__AT_', [
          typeRefString(outcome.types[0]),
          diffMatches[0].path,
        ]),
      );
    }
    return dt;
  }

  /// HL7's sliceNames.
  String sliceNames(List<Json> diffMatches) => [
    for (final ed in diffMatches)
      if (ed.hasSliceName) ed.sliceName,
  ].join(', ');

  /// HL7's isMatchingType: whether profile [sd] (or the element [inner] in
  /// it) has one of [types].
  Future<bool> isMatchingType(
    Json sd,
    List<Json> types,
    String? inner,
  ) async {
    Json? tsd = sd;
    while (tsd != null) {
      for (final tr in types) {
        final tu = tsd['url'] as String? ?? '';
        if (tu.startsWith('http://hl7.org/fhir/StructureDefinition') &&
            tsd['type'] == tr.code) {
          return true;
        }
        if (inner == null && tu == tr.code) return true;
        if (inner != null) {
          Json? ed;
          for (final t in snapshotOf(tsd)) {
            if (inner == t.id) ed = t;
          }
          if (ed != null) return _isMatchingTypes(ed.types, types);
        }
      }
      tsd = await findProfile(tsd['baseDefinition'] as String?);
    }
    return false;
  }

  bool _isMatchingTypes(List<Json> test, List<Json> desired) {
    for (final t in test) {
      for (final d in desired) {
        if (t.code == d.code) return true;
      }
    }
    return false;
  }

  /// HL7's isValidType.
  Future<bool> isValidType(Json t, Json base) async {
    for (final tr in base.types) {
      if (tr.code == t.code) return true;
      // HL7 logs a type error and accepts it
      if (tr.workingCode == t.code) return true;
    }
    return false;
  }

  /// HL7's isBaseResource (it answers true unless a type is Resource).
  bool isBaseResource(List<Json> types) {
    if (types.isEmpty) return false;
    for (final type in types) {
      if (type.workingCode == 'Resource') return false;
    }
    return true;
  }

  /// HL7's determineFixedType.
  Future<String?> determineFixedType(
    List<Json> diffMatches,
    String? fixedType,
    int i,
  ) async {
    final d = diffMatches[i];
    if (d.types.isEmpty && d.hasSliceName) {
      final n = tail(d.path).replaceAll('[x]', '');
      final t = d.sliceName!.substring(n.length);
      if (await isDataTypeName(t)) {
        return t;
      } else if (await isPrimitive(uncapitalize(t))) {
        return uncapitalize(t);
      }
      throw DefinitionException(
        formatMessage(
          'UNEXPECTED_CONDITION_IN_DIFFERENTIAL_TYPESLICETYPELISTSIZE__10_AND_'
          'IMPLICIT_SLICE_NAME_DOES_NOT_CONTAIN_A_VALID_TYPE__AT_',
          [t, d.path, d.sliceName],
        ),
      );
    } else if (d.types.length == 1) {
      return d.types[0].code;
    }
    throw DefinitionException(
      formatMessage(
        'UNEXPECTED_CONDITION_IN_DIFFERENTIAL_TYPESLICETYPELISTSIZE__1_AT_',
        [d.path, d.sliceName],
      ),
    );
  }

  /// HL7's chooseMatchingBaseSlice.
  BaseTypeSlice? chooseMatchingBaseSlice(
    List<BaseTypeSlice> baseSlices,
    String? type,
  ) {
    for (final bs in baseSlices) {
      // a base slice with no type matches nothing
      if (type != null && type == bs.type) return bs;
    }
    return null;
  }

  /// HL7's findBaseSlices.
  List<BaseTypeSlice> findBaseSlices(List<Json> list, int start) {
    final res = <BaseTypeSlice>[];
    final base = list[start];
    var i = start + 1;
    while (i < list.length && list[i].path.startsWith('${base.path}.')) {
      i++;
    }
    while (i < list.length &&
        list[i].path == base.path &&
        list[i].hasSliceName) {
      final s = i;
      i++;
      while (i < list.length && list[i].path.startsWith('${base.path}.')) {
        i++;
      }
      final slice = list[s];
      res.add(
        BaseTypeSlice(
          slice,
          slice.hasType ? slice.types[0].code : null,
          s,
          i - 1,
        ),
      );
    }
    return res;
  }

  /// HL7's getWebUrl.
  String? getWebUrl(Json dt, String? webUrl) {
    final url = webPathOf(dt);
    if (url != null) {
      final i = url.lastIndexOf('/');
      return i < 1 ? _defWebRoot : url.substring(0, i + 1);
    }
    return webUrl;
  }

  /// HL7's rootName.
  String rootName(String cpath) => tail(cpath).replaceAll('[x]', '');

  /// HL7's determineTypeSlicePath.
  String determineTypeSlicePath(String path, String cpath) =>
      '${path.substring(0, path.lastIndexOf('.'))}.'
      '${cpath.substring(cpath.lastIndexOf('.') + 1)}';

  /// HL7's isImplicitSlicing.
  bool isImplicitSlicing(Json? ed, String? path) {
    if (ed == null || ed['path'] == null || path == null) return false;
    if (path == ed.path) return false;
    return path.endsWith('[x]') &&
        ed.path.startsWith(path.substring(0, path.length - 3));
  }

  /// HL7's diffsConstrainTypes: whether the differential's matches are type
  /// slices of a choice element, collecting them in [typeList].
  Future<bool> diffsConstrainTypes(
    List<Json> diffMatches,
    String cPath,
    List<TypeSlice> typeList,
  ) async {
    final p = diffMatches[0].path;
    if (!p.endsWith('[x]') && !cPath.endsWith('[x]')) return false;
    typeList.clear();
    var rn = tail(cPath);
    rn = rn.substring(0, rn.length - 3);
    for (final ed in diffMatches) {
      final n = tail(ed.path);
      if (!n.startsWith(rn)) return false;
      final s = n.substring(rn.length);
      if (!s.contains('.')) {
        if (ed.hasSliceName && ed.types.length == 1) {
          typeList.add(TypeSlice(ed, ed.types[0].workingCode));
        } else if (ed.hasSliceName && ed.types.isEmpty) {
          if (await isDataTypeName(s)) {
            typeList.add(TypeSlice(ed, s));
          } else if (await isPrimitive(uncapitalize(s))) {
            typeList.add(TypeSlice(ed, uncapitalize(s)));
          } else {
            final tn =
                ed.sliceName!.startsWith(rn)
                    ? ed.sliceName!.substring(rn.length)
                    : ed.sliceName!;
            if (await isDataTypeName(tn)) {
              typeList.add(TypeSlice(ed, tn));
            } else if (await isPrimitive(uncapitalize(tn))) {
              typeList.add(TypeSlice(ed, uncapitalize(tn)));
            }
          }
        } else if (!ed.hasSliceName && s != '[x]') {
          if (await isDataTypeName(s)) {
            typeList.add(TypeSlice(ed, s));
          } else if (await _isConstrainedDataType(s)) {
            typeList.add(TypeSlice(ed, await _baseType(s)));
          } else if (await isPrimitive(uncapitalize(s))) {
            typeList.add(TypeSlice(ed, uncapitalize(s)));
          }
        } else if (!ed.hasSliceName && s == '[x]') {
          typeList.add(TypeSlice(ed, null));
        }
      }
    }
    return true;
  }

  /// HL7's redirectorStack.
  List<ElementRedirection> redirectorStack(
    List<ElementRedirection> redirector,
    Json outcome,
    String path,
  ) => [...redirector, ElementRedirection(outcome, path)];

  /// HL7's getByTypeName.
  List<Json> getByTypeName(List<Json> type, String t) => [
    for (final tr in type)
      if (t == tr.workingCode) tr,
  ];

  /// HL7's replaceFromContentReference.
  void replaceFromContentReference(Json outcome, Json tgt) {
    outcome
      ..remove('contentReference')
      ..remove('_contentReference')
      ..types = deepCopy(tgt.types);
    for (final inv in listOf(tgt, 'constraint')) {
      if (!_hasConstraint(outcome, inv['key'] as String?)) {
        listFor(outcome, 'constraint').add(deepCopy(inv));
      }
    }
  }

  bool _hasConstraint(Json ed, String? key) =>
      listOf(ed, 'constraint').any((c) => c['key'] == key);

  /// HL7's baseWalksInto.
  bool baseWalksInto(List<Json> elements, int cursor) {
    if (cursor >= elements.length) return false;
    final path = elements[cursor].path;
    final prevPath = elements[cursor - 1].path;
    return path.startsWith('$prevPath.');
  }

  /// HL7's getTypeCharacteristics.
  Future<Set<String>?> getTypeCharacteristics(String? type) async {
    if (type == null) return null;
    final res = <String>{};
    final sd = await context.fetchTypeDefinitionRaw(type);
    if (sd != null && hasExtension(sd, _extTypeCharacteristics)) {
      for (final ext in extensionsOf(sd)) {
        if (ext['url'] == _extTypeCharacteristics) {
          final v = extensionValue(ext);
          if (v != null) res.add(v);
        }
      }
      return res;
    }
    final known = _knownTypeCharacteristics[type];
    return known == null ? null : {...known};
  }

  static const _knownTypeCharacteristics = <String, List<String>>{
    'boolean': [],
    'integer': ['has-range', 'has-length'],
    'integer64': ['has-range', 'has-length'],
    'decimal': ['has-range', 'is-continuous', 'has-length'],
    'base64Binary': ['has-size'],
    'instant': ['has-range', 'is-continuous', 'has-length'],
    'string': ['has-length', 'do-translations', 'can-bind'],
    'uri': ['has-length', 'can-bind'],
    'date': ['has-range', 'has-length'],
    'dateTime': ['has-range', 'is-continuous', 'has-length'],
    'time': ['has-range', 'is-continuous', 'has-length'],
    'canonical': ['has-target', 'has-length'],
    'code': ['has-length', 'can-bind'],
    'id': ['has-length'],
    'markdown': ['do-translations', 'has-length'],
    'oid': ['has-length', 'can-bind'],
    'positiveInt': ['has-range', 'has-length'],
    'unsignedInt': ['has-range', 'has-length'],
    'url': ['has-length', 'can-bind'],
    'uuid': ['has-length', 'can-bind'],
    'xhtml': [],
    'Address': ['do-translations'],
    'Age': ['has-range', 'is-continuous', 'can-bind', 'has-units'],
    'Annotation': [],
    'Attachment': ['has-size', 'do-translations'],
    'CodeableConcept': ['can-bind', 'do-translations'],
    'CodeableReference': ['has-target', 'can-bind', 'do-translations'],
    'Coding': ['can-bind', 'do-translations'],
    'ContactPoint': [],
    'Count': ['has-range'],
    'Distance': ['has-range', 'is-continuous', 'can-bind', 'has-units'],
    'Duration': ['has-range', 'is-continuous', 'can-bind', 'has-units'],
    'HumanName': [],
    'Identifier': [],
    'Money': ['has-range', 'is-continuous'],
    'Period': [],
    'Quantity': ['has-range', 'is-continuous', 'can-bind', 'has-units'],
    'Range': ['has-units', 'can-bind'],
    'Ratio': ['has-units'],
    'RatioRange': ['has-units'],
    'Reference': ['has-target'],
    'SampledData': [],
    'Signature': [],
    'Timing': [],
    'ContactDetail': [],
    'Contributor': [],
    'DataRequirement': [],
    'Expression': [],
    'ParameterDefinition': [],
    'RelatedArtifact': [],
    'TriggerDefinition': [],
    'UsageContext': [],
    'Dosage': [],
    'Meta': [],
    'Resource': [],
    'Extension': ['can-bind'],
    'Narrative': [],
    'MoneyQuantity': ['has-range', 'is-continuous', 'can-bind', 'has-units'],
    'SimpleQuantity': ['has-range', 'is-continuous', 'can-bind', 'has-units'],
    'MarketingStatus': [],
    'ExtendedContactDetail': [],
    'VirtualServiceDetail': [],
    'Availability': [],
    'MonetaryComponent': [],
    'ElementDefinition': [],
    'BackboneElement': [],
    'Element': [],
    'Base': [],
  };

  /// HL7's removeInapplicableTypeConstraints.
  Future<void> removeInapplicableTypeConstraints(
    Json ed,
    bool typesRestricted,
  ) async {
    if (ed['binding'] != null && !await _hasBindableType(ed)) {
      ed.remove('binding');
    }
    if (!typesRestricted || !ed.hasType) return;
    final characteristics = <String>{};
    for (final tr in ed.types) {
      final tc = await getTypeCharacteristics(tr.workingCode);
      // don't know about this type, so don't know what makes sense
      if (tc == null) return;
      characteristics.addAll(tc);
    }
    if (!characteristics.contains('has-length')) {
      removePrim(ed, 'maxLength');
      removeExtensions(ed, (x) => x['url'] == _extMinLength);
    }
    if (!characteristics.contains('has-range')) {
      removeChoice(ed, 'minValue');
      removeChoice(ed, 'maxValue');
    }
    if (!characteristics.contains('is-continuous')) {
      removeExtensions(ed, (x) => x['url'] == _extMaxDecimals);
    }
    if (!characteristics.contains('has-size')) {
      removeExtensions(ed, (x) => x['url'] == _extMaxSize);
    }
  }

  Future<bool> _hasBindableType(Json ed) async {
    final codes = [
      for (final tr in ed.types) tr.workingCode,
    ];
    if (codes.isEmpty && ed['path'] != null && !ed.path.contains('.')) {
      codes.add(ed.path);
    }
    for (final code in codes) {
      if (const {
        'Coding',
        'CodeableConcept',
        'Quantity',
        'uri',
        'string',
        'code',
        'CodeableReference',
      }.contains(code)) {
        return true;
      }
      final sd = await context.fetchTypeDefinitionRaw(code);
      if (sd != null && hasExtension(sd, _extBindingStyle)) return true;
      final tc = await getTypeCharacteristics(code);
      if (tc != null && tc.contains('can-bind')) return true;
    }
    return false;
  }

  /// HL7's fillOutFromBase: [profile] with what it lacks taken from
  /// [usage].
  Json fillOutFromBase(Json profile, Json usage) {
    final res = deepCopy(profile);
    void prim(String n) {
      if (!hasPrim(res, n) && hasPrim(usage, n)) copyPrim(res, usage, n);
    }

    void choice(String n) {
      if (choiceKey(res, n) == null && choiceKey(usage, n) != null) {
        copyChoice(res, usage, n);
      }
    }

    if (!res.hasSliceName) res.sliceName = usage.sliceName;
    prim('label');
    for (final c in listOf(usage, 'code')) {
      if (!_hasCode(res, c)) listFor(res, 'code').add(c);
    }
    prim('definition');
    prim('short');
    prim('comment');
    prim('requirements');
    for (final a in usage['alias'] as List<dynamic>? ?? const []) {
      final aliases = res['alias'] as List<dynamic>? ?? const [];
      if (!aliases.contains(a)) listFor(res, 'alias').add(a);
    }
    prim('min');
    prim('max');
    choice('fixed');
    choice('pattern');
    if (res['example'] == null && usage['example'] != null) {
      res['example'] = usage['example'];
    }
    choice('minValue');
    choice('maxValue');
    prim('maxLength');
    prim('mustSupport');
    prim('isSummary');
    prim('isModifier');
    prim('isModifierReason');
    prim('mustHaveValue');
    if (res['binding'] == null && usage['binding'] != null) {
      res['binding'] = deepCopy(usage['binding']);
    }
    for (final c in listOf(usage, 'constraint')) {
      if (!_hasConstraint(res, c['key'] as String?)) {
        listFor(res, 'constraint').add(c);
      }
    }
    for (final e in extensionsOf(usage)) {
      final u = e['url'] as String?;
      if (u == null || !hasExtension(res, u)) {
        listFor(res, 'extension').add(deepCopy(e));
      }
    }
    return res;
  }

  bool _hasCode(Json ed, Json c) => listOf(ed, 'code').any(
    (t) => t['system'] == c['system'] && t['code'] == c['code'],
  );

  bool _hasTypeProfile(Json ed) => ed.types.any((tr) => tr.hasProfile);

  /// HL7's checkExtensionDoco: an extension element gets the generic
  /// extension documentation.
  bool checkExtensionDoco(Json base) {
    final isExtension =
        (base.path == 'Extension' ||
            base.path.endsWith('.extension') ||
            base.path.endsWith('.modifierExtension')) &&
        (!base.hasBase || base.base!['path'] != 'II.extension');
    if (isExtension &&
        !(inheritedInlineExtension.contains(base) && !_hasTypeProfile(base))) {
      base['definition'] = 'An Extension';
      base['short'] = 'Extension';
      removePrim(base, 'comment');
      removePrim(base, 'requirements');
      base
        ..remove('alias')
        ..remove('_alias')
        ..remove('mapping');
    }
    return isExtension;
  }

  /// HL7's pathTail.
  String pathTail(List<Json> diffMatches, int i) {
    final d = diffMatches[i];
    final s =
        d.path.contains('.')
            ? d.path.substring(d.path.lastIndexOf('.') + 1)
            : d.path;
    final profiles =
        d.hasType && d.types[0].hasProfile ? '[${d.types[0].profiles}]' : '';
    return '.$s$profiles';
  }

  /// HL7's markDerived marks constraints as derived for rendering only.
  void markDerived(Json outcome) {}

  /// HL7's summarizeSlicing.
  String summarizeSlicing(Json slice) {
    final b =
        StringBuffer()
          ..write(
            [
              for (final d in listOf(slice, 'discriminator'))
                '${d['type']}:${d['path']}',
            ].join(', '),
          )
          ..write(' (');
    if (slice['ordered'] != null) {
      b.write(slice['ordered'] == true ? 'ordered' : 'unordered');
    }
    b.write('/');
    if (slice['rules'] != null) b.write(slice['rules']);
    b.write(')');
    if (slice['description'] != null) b.write(' "${slice['description']}"');
    return b.toString();
  }

  /// HL7's updateFromBase: [derived]'s base is [base]'s base (or [base]).
  void updateFromBase(Json derived, Json base, String? baseProfileUrl) {
    final src = base.hasBase ? base.base! : base;
    final b = (derived['base'] ??= <String, dynamic>{}) as Json;
    b['path'] = src['path'];
    b['min'] = src['min'] ?? 0;
    if (src['max'] != null) {
      b['max'] = src['max'];
    } else {
      b.remove('max');
    }
  }

  /// HL7's pathStartsWith.
  bool pathStartsWith(String p1, String p2) =>
      p1.startsWith(p2) ||
      (p2.endsWith('[x].') && p1.startsWith(p2.substring(0, p2.length - 4)));

  bool _pathMatches(String p1, String p2) =>
      p1 == p2 ||
      (p2.endsWith('[x]') &&
          p1.startsWith(p2.substring(0, p2.length - 3)) &&
          !p1.substring(p2.length - 3).contains('.'));

  /// HL7's fixedPathSource.
  String fixedPathSource(
    String? contextPath,
    String pathSimple,
    List<ElementRedirection>? redirector,
  ) {
    if (contextPath == null) return pathSimple;
    if (redirector != null && redirector.isNotEmpty) {
      final ptail =
          contextPath.length >= pathSimple.length
              ? pathSimple.substring(pathSimple.indexOf('.') + 1)
              : pathSimple.substring(contextPath.length + 1);
      return '${redirector.last.path}.$ptail';
    }
    return '$contextPath.${pathSimple.substring(pathSimple.indexOf('.') + 1)}';
  }

  /// HL7's fixedPathDest.
  String fixedPathDest(
    String? contextPath,
    String pathSimple,
    List<ElementRedirection>? redirector,
    String? redirectSource,
  ) {
    if (contextPath == null) return pathSimple;
    if (redirector != null && redirector.isNotEmpty) {
      final ptail =
          redirectSource!.length >= pathSimple.length
              ? pathSimple.substring(pathSimple.indexOf('.') + 1)
              : pathSimple.substring(redirectSource.length + 1);
      return '$contextPath.$ptail';
    }
    return '$contextPath.${pathSimple.substring(pathSimple.indexOf('.') + 1)}';
  }

  /// HL7's getProfileForDataType: the type's profile, or its definition.
  Future<Json?> getProfileForDataType(
    Json type,
    String? webUrl,
    Json? src,
  ) async {
    Json? sd;
    if (type.hasProfile) sd = await findProfile(type.profiles[0]);
    return sd ?? await fetchTypeDefinition(type.workingCode);
  }

  /// HL7's getProfileForDataType(String).
  Future<Json?> getProfileForDataTypeCode(String type) =>
      fetchTypeDefinition(type);

  /// HL7's typeCode.
  String typeCode(List<Json> types) => [
    for (final type in types)
      type.workingCode +
          (type.targetProfiles.isNotEmpty
              ? '{${type.targetProfiles}}'
              : type.hasProfile
              ? '{${type.profiles}}'
              : ''),
  ].join(', ');

  /// HL7's isDataType(List): every type is a data type or a primitive.
  Future<bool> isDataType(List<Json> types) async {
    if (types.isEmpty) return false;
    for (final type in types) {
      final t = type.workingCode;
      if (!await isDataTypeName(t) && !await isPrimitive(t)) return false;
    }
    return true;
  }

  /// HL7's isDataType(String).
  Future<bool> isDataTypeName(String value) async {
    final sd = await context.fetchTypeDefinitionRaw(value);
    if (sd == null) {
      // might be running before all SDs are available
      return const {
        'Address', 'Age', 'Annotation', 'Attachment', 'CodeableConcept', //
        'Coding', 'ContactPoint', 'Count', 'Distance', 'Duration',
        'HumanName', 'Identifier', 'Money', 'Period', 'Quantity', 'Range',
        'Ratio', 'Reference', 'SampledData', 'Signature', 'Timing',
        'ContactDetail', 'Contributor', 'DataRequirement', 'Expression',
        'ParameterDefinition', 'RelatedArtifact', 'TriggerDefinition',
        'UsageContext',
      }.contains(value);
    }
    return sd['kind'] == 'complex-type' && sd['derivation'] == 'specialization';
  }

  Future<bool> _isConstrainedDataType(String value) async {
    final sd = await context.fetchTypeDefinitionRaw(value);
    if (sd == null) {
      return const {'SimpleQuantity', 'MoneyQuantity'}.contains(value);
    }
    return sd['kind'] == 'complex-type' && sd['derivation'] == 'constraint';
  }

  Future<String> _baseType(String value) async {
    final sd = await context.fetchTypeDefinitionRaw(value);
    if (sd != null) return _typeName(sd);
    if (const {'SimpleQuantity', 'MoneyQuantity'}.contains(value)) {
      return 'Quantity';
    }
    throw DefinitionException(
      formatMessage('INTERNAL_ERROR___TYPE_NOT_KNOWN_', [value]),
    );
  }

  /// HL7's isPrimitive.
  Future<bool> isPrimitive(String value) async {
    final sd = await context.fetchTypeDefinitionRaw(value);
    if (sd == null) {
      return const {
        'base64Binary', 'boolean', 'canonical', 'code', 'date', 'dateTime', //
        'decimal', 'id', 'instant', 'integer', 'integer64', 'markdown', 'oid',
        'positiveInt', 'string', 'time', 'unsignedInt', 'uri', 'url', 'uuid',
      }.contains(value);
    }
    return sd['kind'] == 'primitive-type';
  }

  void _keepOriginalMarkdown(Json ed, String field, String? original) {
    final now = ed[field];
    if (original != null && original != now) {
      (originalMarkdown[ed] ??= {}).putIfAbsent(field, () => original);
    }
  }

  bool _sameMarkdown(Json derived, Json base, String field) {
    if (samePrim(derived, base, field)) return true;
    final orig = originalMarkdown[base]?[field];
    return derived[field] != null && orig != null && derived[field] == orig;
  }

  /// HL7's updateURLs: makes local references absolute and fixes relative
  /// links in the documentation.
  Json updateURLs(
    String? url,
    String? webUrl,
    Json element,
    bool processRelatives,
  ) {
    final binding = element['binding'];
    if (binding is Json &&
        binding['valueSet'] is String &&
        (binding['valueSet'] as String).startsWith('#')) {
      binding['valueSet'] = '$url${binding['valueSet']}';
    }
    for (final t in element.types) {
      for (final key in const ['profile', 'targetProfile']) {
        final l = t[key];
        if (l is List) {
          for (var i = 0; i < l.length; i++) {
            // HL7 appends the list's text here (url + t.getProfile());
            // the value is what that text is meant to carry
            if (l[i] is String && (l[i] as String).startsWith('#')) {
              l[i] = '$url${l[i]}';
            }
          }
        }
      }
    }
    if (webUrl != null) {
      for (final f in const ['definition', 'comment', 'requirements']) {
        if (element[f] is String) {
          final original = element[f] as String;
          element[f] = processRelativeUrls(original, webUrl, processRelatives);
          _keepOriginalMarkdown(element, f, original);
        }
      }
      if (element['meaningWhenMissing'] is String) {
        element['meaningWhenMissing'] = processRelativeUrls(
          element['meaningWhenMissing'] as String,
          webUrl,
          processRelatives,
        );
      }
      if (binding is Json && binding['description'] is String) {
        binding['description'] = processRelativeUrls(
          binding['description'] as String,
          webUrl,
          processRelatives,
        );
      }
      for (final ext in extensionsOf(element)) {
        if (ext['valueMarkdown'] is String) {
          ext['valueMarkdown'] = processRelativeUrls(
            ext['valueMarkdown'] as String,
            webUrl,
            processRelatives,
          );
        }
      }
    }
    return element;
  }

  /// HL7's processRelativeUrls, with this context's spec url and resource
  /// names and no local or master file names.
  String processRelativeUrls(
    String? markdown,
    String? webUrl,
    bool processRelatives,
  ) => processRelativeUrlsWith(
    markdown,
    webUrl,
    context.specUrl,
    context.resourceNames,
    masterSourceFileNames,
    localFileNames,
    processRelatives,
  );

  /// HL7's static processRelativeUrls.
  static String processRelativeUrlsWith(
    String? markdown,
    String? webUrl,
    String? basePath,
    List<String>? resourceNames,
    Set<String>? baseFilenames,
    Set<String>? localFilenames,
    bool processRelatives,
  ) {
    if (markdown == null) return '';
    final anchorRefs = <String>{};
    final md = '$markdown ';
    final b = StringBuffer();
    var i = 0;
    const maxInt = 0x7fffffff;
    var left = -1;
    var processingLink = false;
    var linkLeft = -1;
    bool isWs(String c) => RegExp(r'\s').hasMatch(c);
    void appendBase() {
      b.write(basePath ?? 'null');
      if (basePath != null && basePath.isNotEmpty && !basePath.endsWith('/')) {
        b.write('/');
      }
    }

    while (i < md.length) {
      if (md[i] == '[') {
        left = left == -1 ? i : maxInt;
      }
      if (md[i] == ']') {
        if (left != -1 && left != maxInt && md.length > i && md[i + 1] != '(') {
          final n = md.substring(left + 1, i);
          if (anchorRefs.contains(n) && md.length > i && md[i + 1] == ':') {
            processingLink = true;
          } else {
            anchorRefs.add(n);
          }
        }
        left = -1;
      }
      if (processingLink) {
        final ch = md[i];
        if (linkLeft == -1) {
          if (ch != ']' && ch != ':' && !isWs(ch)) {
            linkLeft = i;
          } else {
            b.write(ch);
          }
        } else if (isWs(ch)) {
          final url = md.substring(linkLeft, i);
          if (_isLikelySourceURLReference(
            url,
            resourceNames,
            baseFilenames,
            localFilenames,
            webUrl,
          )) {
            appendBase();
          }
          b
            ..write(url)
            ..write(ch);
          linkLeft = -1;
        }
      } else {
        if (i < md.length - 3 && md.substring(i, i + 2) == '](') {
          var j = i + 2;
          while (j < md.length && md[j] != ')') {
            j++;
          }
          if (j < md.length) {
            final url = md.substring(i + 2, j);
            if (!isAbsoluteUrl(url) && !url.startsWith('..')) {
              if (_isLikelySourceURLReference(
                url,
                resourceNames,
                baseFilenames,
                localFilenames,
                webUrl,
              )) {
                b.write('](');
                appendBase();
                i = i + 1;
              } else {
                b.write('](');
                if (processRelatives &&
                    webUrl != null &&
                    !_isLocalFileName(url, localFilenames)) {
                  b.write(webUrl);
                  if (webUrl.isNotEmpty && !webUrl.endsWith('/')) b.write('/');
                }
                i = i + 1;
              }
            } else {
              b.write(md[i]);
            }
          } else {
            b.write(md[i]);
          }
        } else {
          b.write(md[i]);
        }
      }
      i++;
    }
    return _rightTrim(b.toString());
  }

  // HL7's Utilities.rightTrim, which answers "" for a one-character text
  static String _rightTrim(String s) {
    var i = s.length - 1;
    while (i > 0 && RegExp(r'\s').hasMatch(s[i])) {
      i--;
    }
    return i <= 0 ? '' : s.substring(0, i + 1);
  }

  static bool _isLocalFileName(String url, Set<String>? localFilenames) {
    if (localFilenames != null) {
      for (final n in localFilenames) {
        if (url.startsWith(n.toLowerCase())) return true;
      }
    }
    return false;
  }

  static bool _isLikelySourceURLReference(
    String? url,
    List<String>? resourceNames,
    Set<String>? baseFilenames,
    Set<String>? localFilenames,
    String? baseUrl,
  ) {
    if (url == null) return false;
    if (baseUrl != null && !baseUrl.startsWith('http://hl7.org/fhir/R')) {
      if (resourceNames != null) {
        for (final n in resourceNames) {
          if (url.startsWith('${n.toLowerCase()}.html')) return true;
          if (url.startsWith('${n.toLowerCase()}-definitions.html')) {
            return true;
          }
        }
      }
      if (localFilenames != null) {
        for (final n in localFilenames) {
          if (url.startsWith(n.toLowerCase())) return false;
        }
      }
      if (baseFilenames != null) {
        for (final n in baseFilenames) {
          if (url.startsWith(n.toLowerCase())) return true;
        }
      }
    }
    if (url.contains('.html')) {
      final base = url.substring(0, url.indexOf('.html'));
      return _baseFilenames.contains(base) || url.startsWith('extension-');
    }
    return false;
  }

  /// HL7's getSiblings.
  List<Json> getSiblings(List<Json> list, Json current) {
    final result = <Json>[];
    final path = current.path;
    var cursor = list.indexOf(current) + 1;
    while (cursor < list.length && list[cursor].path.length >= path.length) {
      if (_pathMatches(list[cursor].path, path)) result.add(list[cursor]);
      cursor++;
    }
    return result;
  }

  /// HL7's updateFromSlicing.
  void updateFromSlicing(Json? dst, Json? src) {
    if (dst == null || src == null) return;
    if (hasPrim(src, 'ordered')) copyPrim(dst, src, 'ordered');
    final sd = listOf(src, 'discriminator');
    if (sd.isNotEmpty) {
      for (final s in sd) {
        var found = false;
        for (final d in listOf(dst, 'discriminator')) {
          if (_discriminatorMatch(d, s)) {
            found = true;
            break;
          }
        }
        if (!found) listFor(dst, 'discriminator').add(s);
      }
    }
    if (hasPrim(src, 'rules')) copyPrim(dst, src, 'rules');
  }

  /// HL7's orderMatches.
  bool orderMatches(Object? diff, Object? base) =>
      diff == null || base == null || diff == base;

  /// HL7's discriminatorMatches.
  bool discriminatorMatches(List<dynamic>? diff, List<dynamic>? base) {
    if (diff == null || diff.isEmpty || base == null || base.isEmpty) {
      return true;
    }
    if (diff.length < base.length) return false;
    for (var i = 0; i < base.length; i++) {
      if (!_discriminatorMatch(diff[i] as Json, base[i] as Json)) return false;
    }
    return true;
  }

  bool _discriminatorMatch(Json c1, Json c2) =>
      c1['type'] == c2['type'] && c1['path'] == c2['path'];

  /// HL7's ruleMatches.
  bool ruleMatches(String? diff, String? base) =>
      diff == null ||
      base == null ||
      diff == base ||
      base == 'open' ||
      (diff == 'openAtEnd' && base == 'closed');

  /// HL7's isSlicedToOneOnly.
  bool isSlicedToOneOnly(Json e) => e.hasSlicing && e.max == '1';

  /// HL7's isTypeSlicing.
  bool isTypeSlicing(Json e) {
    if (!e.hasSlicing) return false;
    final d = listOf(e.slicing!, 'discriminator');
    return d.length == 1 && d[0]['type'] == 'type' && d[0]['path'] == r'$this';
  }

  /// HL7's makeExtensionSlicing.
  Json makeExtensionSlicing() => <String, dynamic>{
    'discriminator': <dynamic>[
      <String, dynamic>{'type': 'value', 'path': 'url'},
    ],
    'ordered': false,
    'rules': 'open',
  };

  /// HL7's isExtension.
  bool isExtension(Json currentBase) =>
      currentBase.path.endsWith('.extension') ||
      currentBase.path.endsWith('.modifierExtension');

  /// HL7's hasInnerDiffMatches.
  bool hasInnerDiffMatches(
    List<Json> differential,
    String path,
    int start,
    int end,
    List<Json> base, {
    required bool allowSlices,
  }) {
    final last = end < differential.length ? end : differential.length;
    final first = start < 0 ? 0 : start;
    for (var i = first; i <= last; i++) {
      final ed = differential[i];
      final statedPath = ed.path;
      if (!allowSlices && statedPath == path && ed.hasSliceName) {
        return false;
      } else if (statedPath.startsWith('$path.')) {
        return true;
      } else if (path.endsWith('[x]') &&
          statedPath.startsWith(path.substring(0, path.length - 3))) {
        return true;
      } else if (i != first &&
          !allowSlices &&
          !statedPath.startsWith('$path.')) {
        return false;
      } else if (i != first && allowSlices && !statedPath.startsWith(path)) {
        return false;
      }
    }
    return false;
  }

  /// HL7's getDiffMatches: the differential elements in [start]..[end] on
  /// [path].
  List<Json> getDiffMatches(
    List<Json> differential,
    String path,
    int start,
    int end,
    String profileName,
  ) {
    final result = <Json>[];
    final p = path.split('.');
    for (var i = start; i <= end; i++) {
      final sp = differential[i].path.split('.');
      var ok = sp.length == p.length;
      for (var j = 0; j < p.length; j++) {
        ok = ok && sp.length > j && (p[j] == sp[j] || _isSameBase(p[j], sp[j]));
      }
      if (ok) result.add(differential[i]);
    }
    return result;
  }

  bool _isSameBase(String p, String sp) =>
      (p.endsWith('[x]') && sp.startsWith(p.substring(0, p.length - 3))) ||
      (sp.endsWith('[x]') && p.startsWith(sp.substring(0, sp.length - 3)));

  /// HL7's findEndOfElement.
  int findEndOfElement(List<Json> context, int cursor) {
    var result = cursor;
    if (cursor >= context.length) return result;
    final path = '${context[cursor].path}.';
    while (result < context.length - 1 &&
        context[result + 1].path.startsWith(path)) {
      result++;
    }
    return result;
  }

  /// HL7's findEndOfElementNoSlices.
  int findEndOfElementNoSlices(List<Json> context, int cursor) {
    var result = cursor;
    final path = '${context[cursor].path}.';
    while (result < context.length - 1 &&
        context[result + 1].path.startsWith(path) &&
        !context[result + 1].hasSliceName) {
      result++;
    }
    return result;
  }

  /// HL7's unbounded: whether the element's max is more than one.
  bool repeats(Json definition) {
    final max = definition.max;
    if (max == null) return false; // this is not valid
    return max != '1' && max != '0';
  }

  /// HL7's ElementDefinition.repeats.
  bool elementRepeats(Json ed) => ed.max != '0' && ed.max != '1';

  /// HL7's updateFromObligationProfiles.
  Future<void> updateFromObligationProfiles(Json base) async {
    final elements = _obligationProfileElements(base);
    for (final ed in elements) {
      for (final ext in extensionsOf(ed)) {
        if (ext['url'] == _extObligationCore ||
            ext['url'] == _extObligationTools) {
          listFor(base, 'extension').add(deepCopy(ext));
        }
      }
    }
    var hasMustSupport = false;
    for (final ed in elements) {
      hasMustSupport = hasMustSupport || hasPrim(ed, 'mustSupport');
    }
    if (hasMustSupport) {
      for (final ed in elements) {
        _mergeExtensions(base, ed, 'mustSupport');
        if (ed['mustSupport'] == true) base['mustSupport'] = true;
      }
    }
    var hasBinding = false;
    for (final ed in elements) {
      hasBinding = hasBinding || ed['binding'] != null;
    }
    if (hasBinding) {
      final binding = (base['binding'] ??= <String, dynamic>{}) as Json;
      _addObligationBindings(binding, elements);
    }
  }

  void _addObligationBindings(Json binding, List<Json> elements) {
    for (final ed in elements) {
      final eb = ed['binding'] as Json? ?? const <String, dynamic>{};
      for (final ext in extensionsOf(eb)) {
        if (ext['url'] == _extBindingAdditional) {
          String? p;
          for (final s in listOf(ext, 'extension')) {
            if (s['url'] == 'purpose') p = extensionValue(s);
          }
          if (!const {'maximum', 'required', 'extensible'}.contains(p)) {
            if (!extensionsOf(binding).any((x) => deepEquals(x, ext))) {
              listFor(binding, 'extension').add(deepCopy(ext));
            }
          }
        }
      }
      for (final ab in listOf(eb, 'additional')) {
        if (!const {
          'maximum',
          'required',
          'extensible',
        }.contains(ab['purpose'])) {
          if (!listOf(binding, 'additional').any((x) => deepEquals(x, ab))) {
            listFor(binding, 'additional').add(deepCopy(ab));
          }
        }
      }
    }
  }

  List<Json> _obligationProfileElements(Json base) => [
    for (final sd in _obligationProfiles)
      if (getById(snapshotOf(sd), base.id ?? '') case final ed?) ed,
  ];

  // HL7's mergeExtensions on a primitive: the extensions of src's element
  // added to tgt's
  void _mergeExtensions(Json tgt, Json src, String field) {
    final se = src['_$field'];
    if (se is Json && se['extension'] is List) {
      final te = (tgt['_$field'] ??= <String, dynamic>{}) as Json;
      listFor(te, 'extension').addAll(se['extension'] as List);
    }
  }

  void _checkFixedOrPatternAgainstBase(Json derived, Json base, String pn) {
    final dk = choiceKey(derived, 'fixed') ?? choiceKey(derived, 'pattern');
    if (dk == null) return;
    final value = derived[dk];
    final kind = dk.startsWith('fixed') ? 'fixed' : 'pattern';
    final bf = choiceKey(base, 'fixed');
    final bp = choiceKey(base, 'pattern');
    if (bf != null) {
      final ok =
          kind == 'fixed'
              ? _sameValue(base[bf], value)
              : _meetsPattern(base[bf], value);
      if (!ok) {
        addMessage(
          '$pn.${derived.path}',
          formatMessage('SNAPSHOT_DIFF_FIXED_CONFLICT', [
            kind,
            derived.id ?? derived.path,
            _describeValue(value),
            _describeValue(base[bf]),
          ]),
          SnapshotSeverity.error,
        );
      }
    } else if (bp != null) {
      if (!_meetsPattern(value, base[bp])) {
        addMessage(
          '$pn.${derived.path}',
          formatMessage('SNAPSHOT_DIFF_PATTERN_CONFLICT', [
            kind,
            derived.id ?? derived.path,
            _describeValue(value),
            _describeValue(base[bp]),
          ]),
          SnapshotSeverity.error,
        );
      }
    }
  }

  String _describeValue(Object? value) {
    if (value == null) return '(none)';
    if (value is! Map && value is! List) return '$value';
    if (value is List) return '[${value.map(_describeValue).join(', ')}]';
    final m = value as Json;
    final entries = [
      for (final e in m.entries) '${e.key}: ${_describeValue(e.value)}',
    ];
    return '{${entries.join(', ')}}';
  }

  bool _sameValue(Object? v1, Object? v2) => deepEquals(v1, v2);

  bool _meetsPattern(Object? value, Object? pattern) {
    if (value == null) return false;
    if (pattern is! Map) {
      if (pattern is List) {
        if (value is! List) return false;
        for (final pv in pattern) {
          if (!value.any((vv) => _meetsPattern(vv, pv))) return false;
        }
        return true;
      }
      return value is! Map && value is! List && '$pattern' == '$value';
    }
    if (value is! Map) return false;
    for (final e in pattern.entries) {
      final vp = value[e.key];
      if (vp == null) return false;
      final pvs = e.value is List ? e.value as List : [e.value];
      final vvs = vp is List ? vp : [vp];
      for (final pv in pvs) {
        if (!vvs.any((vv) => _meetsPattern(vv, pv))) return false;
      }
    }
    return true;
  }

  /// HL7's updateFromDefinition: lays differential element [source] over
  /// snapshot element [dest].
  Future<void> updateFromDefinition(
    Json dest,
    Json source,
    String pn,
    bool trimDifferential,
    String? purl,
    Json srcSD,
    Json derivedSrc,
    String path, {
    required bool fromSlicer,
  }) async {
    generatedInSnapshot[source] = dest;
    final base = dest;
    final derived = source;
    // see removeInapplicableTypeConstraints below
    final baseTypeCount = base.types.length;
    final isExtension = checkExtensionDoco(base);
    final obligationProfileElements = _obligationProfileElements(base);
    final elist = [
      for (final x in extensionsOf(dest))
        if (x['url'] == _extTranslatable) x,
    ];
    if (elist.length == 2) {
      (dest['extension'] as List).remove(elist[1]);
    }
    _updateExtensionsFromDefinition(dest, source, derivedSrc, srcSD);
    for (final ed in obligationProfileElements) {
      for (final ext in extensionsOf(ed)) {
        if (ext['url'] == _extObligationCore ||
            ext['url'] == _extObligationTools) {
          listFor(dest, 'extension').add(
            deepCopy(ext)..['url'] = _extObligationCore,
          );
        }
      }
    }
    Json? profile;
    var msg = true;
    if (base.hasSliceName) {
      profile =
          base.types.length == 1 && base.types[0].hasProfile
              ? await findProfile(base.types[0].profiles[0])
              : null;
    }
    final st = source.types;
    if (profile == null && st.isNotEmpty && st[0].hasProfile) {
      final pu = st[0].profiles[0];
      profile = await findProfile(pu);
      profile ??= await xverDefinitionOrThrow(pu, context.specUrl);
      if (profile != null &&
          profile['type'] != 'Extension' &&
          profile['kind'] != 'resource' &&
          profile['kind'] != 'logical') {
        profile = null;
        msg = false;
      }
    }
    if (profile != null &&
        (profile['kind'] == 'resource' || profile['type'] == 'Extension')) {
      final snap = snapshotOf(profile);
      if (snap.isEmpty) {
        throw DefinitionException(
          formatMessage('SNAPSHOT_IS_EMPTY', [versionedUrl(profile)]),
        );
      }
      final e = snap[0];
      final webroot = context.webRoot(profile);
      if (e['definition'] != null) {
        base['definition'] = processRelativeUrls(
          e['definition'] as String?,
          webroot,
          true,
        );
      }
      final eb = e['binding'];
      if (eb is Json && eb['description'] != null) {
        ((base['binding'] ??= <String, dynamic>{}) as Json)['description'] =
            processRelativeUrls(eb['description'] as String?, webroot, true);
      }
      copyPrim(base, e, 'short');
      if (hasPrim(e, 'comment')) copyPrim(base, e, 'comment');
      if (hasPrim(e, 'requirements')) copyPrim(base, e, 'requirements');
      copyPrim(base, e, 'alias');
      base.remove('mapping');
      if (e['mapping'] != null) base['mapping'] = deepCopy(e['mapping']);
    } else if (st.length == 1 &&
        st[0].hasProfile &&
        profileExtension(st[0], 0, extProfileElement) == null) {
      final type = st[0].workingCode;
      if (msg) {
        if (type == 'Extension') {
          if (allowUnknownProfile != 'all-types') {
            throw DefinitionException(
              'Unable to find Extension definition for ${st[0].profiles[0]}',
            );
          }
        } else if (allowUnknownProfile == 'none') {
          throw DefinitionException(
            'Unable to find $type profile ${st[0].profiles[0]}',
          );
        }
      }
    }
    if (derived.hasSliceName) base.sliceName = derived.sliceName;
    if (hasPrim(derived, 'short')) {
      if (!samePrim(derived, base, 'short')) {
        copyPrim(base, derived, 'short');
      } else if (trimDifferential) {
        removePrim(derived, 'short');
      }
    }
    if (hasPrim(derived, 'definition')) {
      if (!_sameMarkdown(derived, base, 'definition')) {
        _mergeMarkdown(base, derived, 'definition');
      } else if (trimDifferential) {
        removePrim(derived, 'definition');
      }
    }
    if (hasPrim(derived, 'comment')) {
      if (!_sameMarkdown(derived, base, 'comment')) {
        _mergeMarkdown(base, derived, 'comment');
      } else if (trimDifferential) {
        copyPrim(base, derived, 'comment');
      }
    }
    if (hasPrim(derived, 'label')) {
      if (!hasPrim(base, 'label') || !samePrim(derived, base, 'label')) {
        _mergeStrings(base, derived, 'label');
      } else if (trimDifferential) {
        copyPrim(base, derived, 'label');
      }
    }
    if (hasPrim(derived, 'requirements')) {
      if (!hasPrim(base, 'requirements') ||
          !_sameMarkdown(derived, base, 'requirements')) {
        _mergeMarkdown(base, derived, 'requirements');
      } else if (trimDifferential) {
        copyPrim(base, derived, 'requirements');
      }
    }
    // HL7: the root element's requirements are not kept
    if (derived['requirements'] != null && !base.path.contains('.')) {
      derived.remove('requirements');
    }
    if (base['requirements'] != null && !base.path.contains('.')) {
      base.remove('requirements');
    }
    if (hasPrim(derived, 'alias')) {
      if (!samePrim(derived, base, 'alias')) {
        final da = derived['alias'] as List<dynamic>? ?? const [];
        final dae = derived['_alias'] as List<dynamic>?;
        for (var i = 0; i < da.length; i++) {
          final ba = base['alias'] as List<dynamic>? ?? const [];
          if (!ba.contains(da[i])) {
            _addListPrim(
              base,
              'alias',
              da[i],
              dae != null && i < dae.length ? dae[i] : null,
            );
          }
        }
      } else if (trimDifferential) {
        removePrim(derived, 'alias');
      }
    }
    if (hasPrim(derived, 'min')) {
      if (!samePrim(derived, base, 'min')) {
        // in a slice, minimum cardinality rules do not apply
        if (derived.min < base.min && !derived.hasSliceName) {
          addMessage(
            '$pn.${source.path}',
            'Element ${base.path}: derived min (${derived.min}) cannot be '
                'less than the base min (${base.min}) in '
                '${versionedUrl(srcSD)}',
            SnapshotSeverity.error,
          );
        }
        copyPrim(base, derived, 'min');
      } else if (trimDifferential) {
        removePrim(derived, 'min');
      }
    }
    if (hasPrim(derived, 'max')) {
      if (!samePrim(derived, base, 'max')) {
        if (_isLargerMax(derived.max, base.max)) {
          addMessage(
            '$pn.${source.path}',
            'Element ${base.path}: derived max (${derived.max}) cannot be '
                'greater than the base max (${base.max})',
            SnapshotSeverity.error,
          );
        }
        copyPrim(base, derived, 'max');
      } else if (trimDifferential) {
        removePrim(derived, 'max');
      }
    }
    if (derived.hasFixed || derived.hasPattern) {
      _checkFixedOrPatternAgainstBase(derived, base, pn);
    }
    if (choiceKey(derived, 'fixed') != null) {
      if (!sameChoice(derived, base, 'fixed')) {
        copyChoice(base, derived, 'fixed');
      } else if (trimDifferential) {
        removeChoice(derived, 'fixed');
      }
    }
    if (choiceKey(derived, 'pattern') != null) {
      if (!sameChoice(derived, base, 'pattern')) {
        copyChoice(base, derived, 'pattern');
      } else if (trimDifferential) {
        removeChoice(derived, 'pattern');
      }
    }
    final toDelB = <Json>[];
    final toDelD = <Json>[];
    for (final ex in listOf(derived, 'example')) {
      final delete = hasExtension(ex, _extEdSuppress);
      if (delete && ex['label'] == r'$all') {
        toDelB.addAll(listOf(base, 'example'));
      } else {
        var found = false;
        for (final exS in listOf(base, 'example')) {
          if (samePrim(ex, exS, 'label') && sameChoice(ex, exS, 'value')) {
            if (delete) {
              toDelB.add(exS);
            } else {
              found = true;
            }
          }
        }
        if (delete) {
          toDelD.add(ex);
        } else if (!found) {
          listFor(base, 'example').add(deepCopy(ex));
        } else if (trimDifferential) {
          (derived['example'] as List).remove(ex);
        }
      }
    }
    (base['example'] as List?)?.removeWhere(
      (x) => toDelB.any((d) => identical(d, x)),
    );
    dropEmpty(base, 'example');
    (derived['example'] as List?)?.removeWhere(
      (x) => toDelD.any((d) => identical(d, x)),
    );
    dropEmpty(derived, 'example');
    if (hasPrim(derived, 'maxLength')) {
      if (base['maxLength'] != null &&
          derived['maxLength'] != null &&
          (derived['maxLength'] as num) > (base['maxLength'] as num)) {
        addMessage(
          '$pn.${derived.path}',
          formatMessage('SNAPSHOT_DIFF_LOOSENS', [
            derived.path,
            'maxLength',
            '${derived['maxLength']}',
            '${base['maxLength']}',
          ]),
          SnapshotSeverity.warning,
        );
      } else if (!samePrim(derived, base, 'maxLength')) {
        copyPrim(base, derived, 'maxLength');
      } else if (trimDifferential) {
        removePrim(derived, 'maxLength');
      }
    }
    for (final (field, loosens) in const [
      ('maxValue', 1),
      ('minValue', -1),
    ]) {
      final dk = choiceKey(derived, field);
      if (dk == null) continue;
      final bk = choiceKey(base, field);
      final c =
          bk != null
              ? TypeProfileRootMerger.compareValues(
                dk,
                derived[dk],
                bk,
                base[bk],
              )
              : null;
      if (c != null && (loosens > 0 ? c > 0 : c < 0)) {
        addMessage(
          '$pn.${derived.path}',
          formatMessage('SNAPSHOT_DIFF_LOOSENS', [
            derived.path,
            field,
            // HL7 prints primitiveValue(): null for a Quantity
            if (derived[dk] is Map) null else derived[dk],
            if (base[bk] is Map) null else base[bk],
          ]),
          SnapshotSeverity.warning,
        );
      } else if (!sameChoice(derived, base, field)) {
        copyChoice(base, derived, field);
      } else if (trimDifferential) {
        removeChoice(derived, field);
      }
    }
    var hasMustSupport = hasPrim(derived, 'mustSupport');
    for (final ed in obligationProfileElements) {
      hasMustSupport = hasMustSupport || hasPrim(ed, 'mustSupport');
    }
    if (hasMustSupport) {
      final mse = <String, dynamic>{};
      copyPrim(mse, derived, 'mustSupport');
      for (final ed in obligationProfileElements) {
        _mergeExtensions(mse, ed, 'mustSupport');
        if (ed['mustSupport'] == true) mse['mustSupport'] = true;
      }
      if (!(hasPrim(base, 'mustSupport') &&
          samePrim(base, mse, 'mustSupport'))) {
        if (base['mustSupport'] == true &&
            derived['mustSupport'] != true &&
            !fromSlicer) {
          addMessage(
            '$pn.${derived.path}',
            'Illegal constraint [must-support = false] when [must-support = '
                'true] in the base profile',
            SnapshotSeverity.error,
          );
        }
        copyPrim(base, mse, 'mustSupport');
      } else if (trimDifferential) {
        removePrim(derived, 'mustSupport');
      }
    }
    if (hasPrim(derived, 'mustHaveValue')) {
      if (!(hasPrim(base, 'mustHaveValue') &&
          samePrim(derived, base, 'mustHaveValue'))) {
        if (base['mustHaveValue'] == true &&
            derived['mustHaveValue'] != true &&
            !fromSlicer) {
          addMessage(
            '$pn.${derived.path}',
            'Illegal constraint [must-have-value = false] when '
                '[must-have-value = true] in the base profile',
            SnapshotSeverity.error,
          );
        }
        copyPrim(base, derived, 'mustHaveValue');
      } else if (trimDifferential) {
        removePrim(derived, 'mustHaveValue');
      }
    }
    if (hasPrim(derived, 'valueAlternatives')) {
      if (!samePrim(derived, base, 'valueAlternatives')) {
        final dv = derived['valueAlternatives'] as List<dynamic>? ?? const [];
        final dve = derived['_valueAlternatives'] as List<dynamic>?;
        for (var i = 0; i < dv.length; i++) {
          final bv = base['valueAlternatives'] as List<dynamic>? ?? const [];
          if (!bv.contains(dv[i])) {
            _addListPrim(
              base,
              'valueAlternatives',
              dv[i],
              dve != null && i < dve.length ? dve[i] : null,
            );
          }
        }
      } else if (trimDifferential) {
        removePrim(derived, 'valueAlternatives');
      }
    }
    if (isExtension) {
      if (hasPrim(derived, 'isModifier') &&
          !(hasPrim(base, 'isModifier') &&
              samePrim(derived, base, 'isModifier'))) {
        copyPrim(base, derived, 'isModifier');
      } else if (trimDifferential) {
        removePrim(derived, 'isModifier');
      }
      if (hasPrim(derived, 'isModifierReason') &&
          !(hasPrim(base, 'isModifierReason') &&
              samePrim(derived, base, 'isModifierReason'))) {
        copyPrim(base, derived, 'isModifierReason');
      } else if (trimDifferential) {
        removePrim(derived, 'isModifierReason');
      }
      if (base['isModifier'] == true && base['isModifierReason'] == null) {
        base['isModifierReason'] =
            'Modifier extensions are labelled as such because they modify '
            'the meaning or interpretation of the resource or element that '
            'contains them';
      }
    }
    var hasBinding = derived['binding'] != null;
    for (final ed in obligationProfileElements) {
      hasBinding = hasBinding || ed['binding'] != null;
    }
    if (hasBinding) {
      final destBinding = (dest['binding'] ??= <String, dynamic>{}) as Json;
      final binding = (derived['binding'] ??= <String, dynamic>{}) as Json;
      _updateExtensionsFromDefinition(destBinding, binding, derivedSrc, srcSD);
      _addObligationBindings(binding, obligationProfileElements);
      final bb = base['binding'] as Json?;
      if (bb == null || bb.isEmpty || !deepEquals(binding, bb)) {
        if (bb != null &&
            bb['strength'] == 'required' &&
            binding['strength'] != 'required') {
          addMessage(
            '$pn.${derived.path}',
            'illegal attempt to change the binding on ${derived.path} from '
                '${bb['strength'] ?? '(none)'} to '
                '${binding['strength'] ?? '(none)'}',
            SnapshotSeverity.error,
          );
        }
        // HL7 also checks here, by expanding both value sets, that a
        // narrowed required binding is a subset of the base's; that check
        // only raises messages and needs a terminology service, and is not
        // ported.
        final d = binding;
        final nb =
            deepCopy(bb ?? <String, dynamic>{})
              ..remove('extension')
              ..remove('description')
              ..remove('_description');
        for (final dex in extensionsOf(d)) {
          listFor(nb, 'extension').add(
            _markExtensionSource(deepCopy(dex), false, srcSD),
          );
        }
        if (d['strength'] != null) copyPrim(nb, d, 'strength');
        if (d['description'] != null) copyPrim(nb, d, 'description');
        if (hasPrim(d, 'valueSet')) copyPrim(nb, d, 'valueSet');
        for (final ab in listOf(d, 'additional')) {
          final eab = _getMatchingAdditionalBinding(nb, ab);
          if (eab != null) {
            _mergeAdditionalBinding(eab, ab);
          } else {
            listFor(nb, 'additional').add(ab);
          }
        }
        base['binding'] = nb;
      } else if (trimDifferential) {
        derived.remove('binding');
      }
      if ((dest['binding'] as Json?)?.isEmpty ?? false) dest.remove('binding');
    } else if (base['binding'] is Json) {
      final bb = base['binding'] as Json;
      removeExtensions(bb, (x) => nonInheritedEdUrls.contains(x['url']));
      for (final ex in extensionsOf(bb)) {
        _markExtensionSource(ex, false, srcSD);
      }
    }
    if (derived['binding'] is Json && (derived['binding'] as Json).isEmpty) {
      derived.remove('binding');
    }
    if (hasPrim(derived, 'isSummary')) {
      if (!samePrim(derived, base, 'isSummary')) {
        if (base['isSummary'] != null && context.version != '1.4.0') {
          throw DefinitionException(
            formatMessage(
              'ERROR_IN_PROFILE__AT__BASE_ISSUMMARY___DERIVED_ISSUMMARY__',
              [purl, derived.path, base['isSummary'], derived['isSummary']],
            ),
          );
        }
        copyPrim(base, derived, 'isSummary');
      } else if (trimDifferential) {
        removePrim(derived, 'isSummary');
      }
    }
    if (derived.hasType) {
      if (!deepEquals(derived['type'], base['type'])) {
        if (base.hasType) {
          for (final ts in derived.types) {
            await _checkTypeDerivation(
              purl,
              srcSD,
              base,
              derived,
              ts,
              path,
              derivedSrc['derivation'] == 'specialization',
            );
          }
        }
        final inheritedTypes = base.types;
        final newTypes = <Json>[];
        for (final t in derived.types) {
          final tt = deepCopy(t);
          if (derivedSrc['derivation'] != 'specialization') {
            _inheritTypeRules(tt, inheritedTypes);
          }
          newTypes.add(tt);
          for (final ex in extensionsOf(tt)) {
            _markExtensionSource(ex, false, srcSD);
          }
        }
        base.types = newTypes;
      } else if (trimDifferential) {
        derived.remove('type');
      } else {
        for (final t in derived.types) {
          for (final ex in extensionsOf(t)) {
            _markExtensionSource(ex, true, derivedSrc);
          }
        }
      }
    }
    // note reversal of names to be correct in .merge()
    mappings?.merge(derived, base);
    for (final s in listOf(base, 'constraint')) {
      if (s['source'] == null) s['source'] = srcSD['url'];
    }
    for (final s in listOf(derived, 'constraint')) {
      if (!_hasConstraint(base, s['key'] as String?)) {
        listFor(base, 'constraint').add(deepCopy(s));
      } else {
        for (final bc in listOf(base, 'constraint')) {
          if (s['key'] == bc['key'] &&
              s['expression'] is String &&
              bc['expression'] is String &&
              (s['expression'] as String).trim() !=
                  (bc['expression'] as String).trim()) {
            addMessage(
              '$pn.${derived.path}',
              formatMessage('SNAPSHOT_CONSTRAINT_KEY_CONFLICT', [
                s['key'],
                derived.path,
                s['expression'],
                bc['expression'],
              ]),
              SnapshotSeverity.error,
            );
          }
        }
      }
    }
    final conditions = derived['condition'] as List<dynamic>? ?? const [];
    for (final id in conditions) {
      final bc = base['condition'] as List<dynamic>? ?? const [];
      if (!bc.contains(id)) listFor(base, 'condition').add(id);
    }
    await removeInapplicableTypeConstraints(
      dest,
      derived.hasType && dest.types.length < baseTypeCount,
    );
    final fk = choiceKey(dest, 'fixed');
    if (fk != null) {
      _checkTypeOk(dest, await _choiceType(fk, 'fixed'), srcSD, 'fixed');
    }
    final pk = choiceKey(dest, 'pattern');
    if (pk != null) {
      _checkTypeOk(dest, await _choiceType(pk, 'pattern'), srcSD, 'pattern');
    }
  }

  // The FHIR type of a choice key: fixedCodeableConcept -> CodeableConcept,
  // fixedString -> string
  Future<String> _choiceType(String key, String prefix) async {
    final t = key.substring(prefix.length);
    final lower = uncapitalize(t);
    return await isPrimitive(lower) ? lower : t;
  }

  void _addListPrim(Json e, String name, Object? value, Object? element) {
    final values = listFor(e, name);
    final elements = e['_$name'] as List<dynamic>?;
    if (element != null || elements != null) {
      final el = (e['_$name'] ??= <dynamic>[]) as List<dynamic>;
      while (el.length < values.length) {
        el.add(null);
      }
      el.add(deepCopy(element));
    }
    values.add(value);
  }

  void _mergeMarkdown(Json base, Json derived, String field) {
    // dest is the differential's value, source the base's
    final merged = <String, dynamic>{};
    copyPrim(merged, derived, field);
    final sv = base[field];
    if (merged[field] == null && sv != null) {
      merged[field] = sv;
    } else if (merged[field] is String &&
        sv is String &&
        (merged[field] as String).startsWith('...')) {
      merged[field] = '$sv\r\n${(merged[field] as String).substring(3)}';
    }
    _mergeElementExtensions(merged, base, field);
    copyPrim(base, merged, field);
  }

  void _mergeStrings(Json base, Json derived, String field) {
    final res = <String, dynamic>{};
    copyPrim(res, derived, field);
    final sv = base[field];
    if (res[field] == null && sv != null) {
      res[field] = sv;
    } else if (res[field] is String &&
        sv is String &&
        (res[field] as String).startsWith('...')) {
      res[field] = '$sv ${(res[field] as String).substring(3).trim()}';
    }
    _mergeElementExtensions(res, base, field);
    copyPrim(base, res, field);
  }

  // the source's (base's) extensions on the primitive, matched into res's
  void _mergeElementExtensions(Json res, Json source, String field) {
    final se = source['_$field'];
    if (se is! Json) return;
    for (final sourceExtension in extensionsOf(se)) {
      final re = (res['_$field'] ??= <String, dynamic>{}) as Json;
      final matching = _findMatchingExtension(re, sourceExtension);
      if (matching == null) {
        listFor(re, 'extension').add(deepCopy(sourceExtension));
      } else {
        matching.removeWhere((k, _) => k.startsWith('value'));
        for (final e in sourceExtension.entries) {
          if (e.key.startsWith('value')) matching[e.key] = deepCopy(e.value);
        }
      }
    }
  }

  Json? _findMatchingExtension(Json res, Json extensionToMatch) {
    for (final ee in extensionsOf(res)) {
      if (ee['url'] != extensionToMatch['url']) continue;
      if (ee['url'] == _extTranslation) {
        String? lang(Json x) {
          for (final s in listOf(x, 'extension')) {
            if (s['url'] == 'lang') return extensionValue(s);
          }
          return null;
        }

        if (lang(extensionToMatch) == lang(ee)) return ee;
      } else {
        return ee;
      }
    }
    return null;
  }

  Json _markExtensionSource(Json extension, bool overrideSource, Json? srcSD) {
    final u = extension['url'];
    if (u == _extObligationCore || u == _extObligationTools) {
      Json? sub;
      for (final s in listOf(extension, 'extension')) {
        if (s['url'] == _extObligationSource ||
            s['url'] == _extObligationSourceShort) {
          sub = s;
          break;
        }
      }
      if (sub == null || overrideSource) {
        // HL7's setCanonicalExtension: replace or add
        removeExtensions(extension, (x) => x['url'] == _extObligationSource);
        addExtension(extension, _extObligationSource, {
          'valueCanonical': srcSD == null ? null : versionedUrl(srcSD),
        });
      }
    }
    return extension;
  }

  /// HL7's markExtensions: records where each extension came from (for
  /// rendering) and stamps obligations with their source.
  void markExtensions(Json ed, bool overrideSource, Json? src) {
    for (final ex in extensionsOf(ed)) {
      _markExtensionSource(ex, overrideSource, src);
    }
    final b = ed['binding'];
    if (b is Json) {
      for (final ex in extensionsOf(b)) {
        _markExtensionSource(ex, overrideSource, src);
      }
    }
    for (final t in ed.types) {
      for (final ex in extensionsOf(t)) {
        _markExtensionSource(ex, overrideSource, src);
      }
    }
  }

  /// HL7's checkExtensions: drops the extensions that are not inherited.
  void checkExtensions(Json outcome) {
    removeExtensions(outcome, (x) => nonInheritedEdUrls.contains(x['url']));
    final b = outcome['binding'];
    if (b is Json) {
      removeExtensions(b, (x) => nonInheritedEdUrls.contains(x['url']));
    }
  }

  void _updateExtensionsFromDefinition(
    Json dest,
    Json source,
    Json? destSD,
    Json? srcSD,
  ) {
    removeExtensions(
      dest,
      (x) =>
          nonInheritedEdUrls.contains(x['url']) ||
          (defaultInheritedEdUrls.contains(x['url']) &&
              hasExtension(source, x['url'] as String)),
    );
    for (final ext in extensionsOf(source)) {
      final u = ext['url'] as String?;
      if (u == null || !hasExtension(dest, u)) {
        listFor(dest, 'extension').add(
          _markExtensionSource(deepCopy(ext), false, srcSD),
        );
      } else if (nonOverridingEdUrls.contains(u)) {
        for (final ex2 in extensionsOf(dest)) {
          if (ex2['url'] == u) _markExtensionSource(ex2, true, destSD);
        }
      } else if (overridingEdUrls.contains(u)) {
        final de =
            extensionByUrl(dest, u)!..removeWhere(
              (k, _) => k.startsWith('value') || k.startsWith('_value'),
            );
        for (final e in ext.entries) {
          if (e.key.startsWith('value') || e.key.startsWith('_value')) {
            de[e.key] = deepCopy(e.value);
          }
        }
        _markExtensionSource(de, false, srcSD);
      } else {
        listFor(dest, 'extension').add(
          _markExtensionSource(deepCopy(ext), false, srcSD),
        );
      }
    }
  }

  void _mergeAdditionalBinding(Json dest, Json source) {
    for (final t in listOf(source, 'usage')) {
      if (!_hasUsage(dest, t)) listFor(dest, 'usage').add(t);
    }
    for (final f in const ['any', 'shortDoco', 'documentation']) {
      if (hasPrim(source, f)) copyPrim(dest, source, f);
    }
  }

  bool _hasUsage(Json dest, Json tgt) {
    for (final t in listOf(dest, 'usage')) {
      final codeMatches =
          t['code'] != null && deepEquals(t['code'], tgt['code']);
      final tv = choiceKey(t, 'value');
      if (codeMatches && tv != null && sameChoice(t, tgt, 'value')) return true;
    }
    return false;
  }

  Json? _getMatchingAdditionalBinding(Json nb, Json ab) {
    for (final t in listOf(nb, 'additional')) {
      if (t['valueSet'] != null &&
          t['valueSet'] == ab['valueSet'] &&
          t['purpose'] == ab['purpose'] &&
          listOf(ab, 'usage').isEmpty) {
        return t;
      }
    }
    return null;
  }

  void _inheritTypeRules(Json tt, List<Json> inheritedTypes) {
    for (final bt in inheritedTypes) {
      if (bt.code.isNotEmpty &&
          tt.code.isNotEmpty &&
          bt.workingCode == tt.workingCode) {
        if (tt['aggregation'] == null && bt['aggregation'] != null) {
          tt['aggregation'] = deepCopy(bt['aggregation']);
          if (bt['_aggregation'] != null) {
            tt['_aggregation'] = deepCopy(bt['_aggregation']);
          }
        }
        if (!hasPrim(tt, 'versioning') && hasPrim(bt, 'versioning')) {
          copyPrim(tt, bt, 'versioning');
        }
        return;
      }
    }
  }

  Future<void> _checkTypeDerivation(
    String? purl,
    Json srcSD,
    Json base,
    Json derived,
    Json ts,
    String path,
    bool specialising,
  ) async {
    var ok = false;
    final b = <String>[];
    final t = ts.workingCode;
    final tDesc = typeRefString(ts);
    for (final td in base.types) {
      var matchType = false;
      final tt = td.workingCode;
      b.add(typeRefString(td));
      if (td.code.isNotEmpty && tt == t) matchType = true;
      if (!matchType) {
        final sdt = await context.fetchTypeDefinitionRaw(tt);
        if (sdt != null &&
            (sdt['abstract'] == true || sdt['kind'] == 'logical')) {
          var sdb = await context.fetchTypeDefinitionRaw(t);
          while (sdb != null && !matchType) {
            matchType = sdb['type'] == sdt['type'];
            sdb = await findProfile(sdb['baseDefinition'] as String?);
          }
        }
      }
      if (matchType) {
        // HL7's copyNewExtensions and copyExtensions
        for (final e in extensionsOf(td)) {
          if (e['url'] ==
                  'http://hl7.org/fhir/StructureDefinition/elementdefinition-type-must-support' &&
              !hasExtension(ts, e['url'] as String)) {
            listFor(ts, 'extension').add(deepCopy(e));
          }
        }
        for (final e in extensionsOf(td)) {
          if (const {
            'http://hl7.org/fhir/StructureDefinition/elementdefinition-pattern',
            'http://hl7.org/fhir/StructureDefinition/obligation',
            'http://hl7.org/fhir/tools/StructureDefinition/obligation',
          }.contains(e['url'])) {
            listFor(ts, 'extension').add(deepCopy(e));
          }
        }
        if (ts.targetProfiles.isNotEmpty) {
          for (final u in ts.targetProfiles) {
            final tgtOk =
                td.targetProfiles.isEmpty ||
                await _sdConformsToTargets(path, derived.path, u, td);
            if (tgtOk || specialising) {
              ok = true;
            } else {
              addMessage(
                derived.path,
                formatMessage(
                  'ERROR_AT__THE_TARGET_PROFILE__IS_NOT__VALID_CONSTRAINT_ON_'
                  'THE_BASE_',
                  [
                    purl,
                    derived.path,
                    u,
                    '[${td.targetProfiles.map(
                      (x) => 'CanonicalType[$x]',
                    ).join(', ')}]',
                  ],
                ),
                SnapshotSeverity.error,
              );
            }
          }
        } else {
          ok = true;
        }
      }
    }
    if (!ok) {
      throw DefinitionException(
        formatMessage(
          'STRUCTUREDEFINITION__AT__ILLEGAL_CONSTRAINED_TYPE__FROM__IN_',
          [purl, derived.path, tDesc, b.join(', '), srcSD['url']],
        ),
      );
    }
  }

  Future<bool> _sdConformsToTargets(
    String path,
    String dPath,
    String? url,
    Json td,
  ) async {
    if (url == null) return false;
    // TypeRefComponent.hasTargetProfile(String): equal, or the same
    // canonical with a version
    bool hasTargetProfile(String value) => td.targetProfiles.any(
      (v) => v == value || v.startsWith('$value|'),
    );
    if (hasTargetProfile(url)) return true;
    if (url.contains('|') &&
        hasTargetProfile(url.substring(0, url.indexOf('|')))) {
      return true;
    }
    // HL7: context.fetchResourceRaw - no snapshot is generated (a target
    // profile can be the definition being generated: vitalsigns'
    // hasMember targets vitalsigns)
    final sd = await context.fetchResource(url);
    if (sd == null) {
      messages.add(
        SnapshotMessage(
          path,
          'Cannot check whether the target profile $url on $dPath is valid '
          'constraint on the base because it is not known',
          SnapshotSeverity.warning,
        ),
      );
      return true;
    }
    if (sd['baseDefinition'] != null &&
        await _sdConformsToTargets(
          path,
          dPath,
          sd['baseDefinition'] as String?,
          td,
        )) {
      return true;
    }
    for (final ext in extensionsOf(sd)) {
      if (ext['url'] == _extSdImposeProfile &&
          await _sdConformsToTargets(
            path,
            dPath,
            ext['valueCanonical'] as String?,
            td,
          )) {
        return true;
      }
    }
    return false;
  }

  // HL7's removeTargetProfilesForOtherVersions, from the services module
  // (org.hl7.fhir.services ProfileUtilities, master, read 2026-12-09; the
  // r5 module ported here lacks it): a target profile marked for some
  // FHIR versions only (version-specific-use, e.g. Media, R4/R4B only)
  // stays in the differential but is left out of the snapshot for this
  // version.
  void _removeTargetProfilesForOtherVersions(Json derived) {
    final version = context.version;
    for (final ed in snapshotOf(derived)) {
      for (final tr in ed.types) {
        final values = tr['targetProfile'];
        if (values is! List) continue;
        final elements = tr['_targetProfile'] as List?;
        final keep = <int>[
          for (var i = 0; i < values.length; i++)
            if (isApplicableToVersion(
              elements != null && i < elements.length ? elements[i] : null,
              version,
            ))
              i,
        ];
        if (keep.length == values.length) continue;
        tr['targetProfile'] = [for (final i in keep) values[i]];
        if (elements != null) {
          final kept = [
            for (final i in keep)
              if (i < elements.length) elements[i] else null,
          ];
          if (kept.every((e) => e == null)) {
            tr.remove('_targetProfile');
          } else {
            tr['_targetProfile'] = kept;
          }
        }
      }
    }
  }

  /// HL7's isApplicableToVersion: whether a primitive whose element is
  /// [element] applies to FHIR [version], by its version-specific-use
  /// extension (absent: every version; start and end inclusive, compared
  /// at major.minor).
  static bool isApplicableToVersion(Object? element, String? version) {
    if (element is! Map || version == null) return true;
    final ext = (element['extension'] as List? ?? const []).firstWhere(
      (e) =>
          e is Map &&
          e['url'] ==
              'http://hl7.org/fhir/StructureDefinition/version-specific-use',
      orElse: () => null,
    );
    if (ext is! Map) return true;
    String? part(String url) {
      for (final e in ext['extension'] as List? ?? const []) {
        if (e is Map && e['url'] == url) {
          final v =
              e.entries
                  .where((x) => (x.key as String).startsWith('value'))
                  .map((x) => x.value)
                  .firstOrNull;
          return v?.toString();
        }
      }
      return null;
    }

    final start = part('startFhirVersion');
    if (start != null &&
        start.isNotEmpty &&
        !_isThisOrLaterMinor(start, version)) {
      return false;
    }
    final end = part('endFhirVersion');
    if (end != null && end.isNotEmpty && !_isThisOrLaterMinor(version, end)) {
      return false;
    }
    return true;
  }

  // VersionUtilities.isThisOrLater(criteria, candidate, MINOR): candidate
  // is criteria or later, comparing major then minor (partIsThisOrLater,
  // with x allowed)
  static bool _isThisOrLaterMinor(String criteria, String candidate) {
    int part(String? c, String? d) {
      if (c == null) return d == null ? 0 : -1;
      if (d == null) return 1;
      if (const {'*', 'x', 'X'}.contains(c)) return -1;
      final ci = int.tryParse(c);
      final di = int.tryParse(d);
      if (ci != null && di != null) return ci - di;
      return c.compareTo(d);
    }

    List<String> parts(String v) => v.split('-').first.split('.');
    final c = parts(criteria);
    final d = parts(candidate);
    for (var i = 0; i < 2; i++) {
      final r = part(i < c.length ? c[i] : null, i < d.length ? d[i] : null);
      if (r != 0) return r < 0;
    }
    return true;
  }

  void _checkTypeOk(Json dest, String ft, Json sd, String fieldName) {
    var ok = false;
    final types = <String>{};
    if (dest.path.contains('.')) {
      for (final t in dest.types) {
        if (t.code.isNotEmpty) types.add(t.workingCode);
        ok = ok || ft == t.workingCode;
      }
    } else {
      types.add(sd['type'] as String? ?? '');
      ok = ok || ft == sd['type'];
    }
    if (!ok) {
      addMessage(
        dest.id ?? '',
        "The $fieldName value has type '$ft' which is not valid (valid "
        "${dest.types.length == 1 ? 'type' : 'types'}: [${types.join(', ')}])",
        SnapshotSeverity.error,
      );
    }
  }

  bool _isLargerMax(String? derived, String? base) {
    if (base == '*') return false;
    if (derived == '*') return true;
    return int.parse(derived!) > int.parse(base!);
  }

  /// HL7's getElementById: the element a content reference names.
  Future<ElementDefinitionResolution?> getElementById(
    Json source,
    List<Json> elements,
    String contentRef,
  ) async {
    var contentReference = contentRef;
    var src = source;
    var els = elements;
    if (!contentReference.startsWith('#') && contentReference.contains('#')) {
      final url = contentReference.substring(0, contentReference.indexOf('#'));
      contentReference = contentReference.substring(
        contentReference.indexOf('#'),
      );
      if (url != src['url']) {
        final found = await findProfile(contentRef);
        if (found == null) return null;
        src = found;
        els = snapshotOf(src);
      }
    }
    for (final ed in els) {
      if (ed.hasId && '#${ed.id}' == contentReference) {
        return ElementDefinitionResolution(src, ed);
      }
    }
    return null;
  }

  /// HL7's setIds: (re)makes the element ids of [sd]'s differential and
  /// snapshot.
  void setIds(Json sd, bool checkFirst) {
    bool missing(List<Json> l) => l.any((ed) => !ed.hasId);
    if (!checkFirst ||
        differentialOf(sd).isEmpty ||
        missing(differentialOf(sd))) {
      sd['differential'] ??= <String, dynamic>{'element': <dynamic>[]};
      generateIds(
        differentialOf(sd),
        sd['url'] as String?,
        sd['type'] as String?,
        sd,
      );
    }
    if (!checkFirst || !hasSnapshot(sd) || missing(snapshotOf(sd))) {
      sd['snapshot'] ??= <String, dynamic>{'element': <dynamic>[]};
      generateIds(
        snapshotOf(sd),
        sd['url'] as String?,
        sd['type'] as String?,
        sd,
      );
    }
  }

  /// HL7's generateIds.
  void generateIds(List<Json> list, String? name, String? type, Json srcSD) {
    if (list.isEmpty) return;
    final idList = <String, String>{};
    final slices = <String, String>{};
    for (final ed in list) {
      if (ed['path'] == null) {
        throw DefinitionException(
          formatMessage('NO_PATH_ON_ELEMENT_DEFINITION__IN_', [
            '${list.indexOf(ed)}',
            name,
          ]),
        );
      }
      // HL7's SliceList.seeElement
      slices.removeWhere(
        (k, _) => k.length > ed.path.length || k == ed.path,
      );
      if (ed.hasSliceName) slices[ed.path] = ed.sliceName!;
      final paths = ed.path.split('.');
      final b = StringBuffer(paths[0]);
      final sb = StringBuffer(paths[0]);
      for (var i = 1; i < paths.length; i++) {
        sb
          ..write('.')
          ..write(paths[i]);
        final s = sb.toString();
        b
          ..write('.')
          ..write(paths[i].replaceAll('_', '-'));
        final p = slices[s];
        if (p != null) {
          b
            ..write(':')
            ..write(p);
        }
      }
      final bs = b.toString();
      ed.id = bs;
      if (idList.containsKey(bs)) {
        addMessage(
          '$name.$bs',
          formatMessage('SAME_ID_ON_MULTIPLE_ELEMENTS__IN_', [
            bs,
            idList[bs],
            ed.path,
            name,
          ]),
          SnapshotSeverity.error,
        );
      }
      idList[bs] = ed.path;
      final cr = ed.contentReference;
      if (cr != null && cr.startsWith('#')) {
        final typeUrl =
            srcSD['kind'] == 'logical'
                ? srcSD['url'] as String?
                : 'http://hl7.org/fhir/StructureDefinition/$type';
        ed['contentReference'] = '$typeUrl$cr';
      }
    }
  }

  /// HL7's Utilities.isAbsoluteUrl.
  static bool isAbsoluteUrl(String? ref) {
    if (ref != null && ref.contains(':')) {
      final scheme = ref.substring(0, ref.indexOf(':'));
      final details = ref.substring(ref.indexOf(':') + 1);
      return (const {'http', 'https', 'urn', 'file:'}.contains(scheme) ||
              (_isToken(scheme) && scheme == scheme.toLowerCase()) ||
              const [
                'urn:iso:',
                'urn:iso-iec:',
                'urn:iso-cie:',
                'urn:iso-astm:',
                'urn:iso-ieee:',
                'urn:iec:',
              ].any(ref.startsWith)) &&
          details.isNotEmpty &&
          !details.contains(' ');
    }
    return false;
  }

  static bool _isToken(String s) {
    if (s.isEmpty) return false;
    bool alpha(String c) => RegExp('[A-Za-z]').hasMatch(c);
    var result = alpha(s[0]);
    for (var i = 1; i < s.length; i++) {
      final c = s[i];
      result =
          result &&
          (alpha(c) || RegExp('[0-9]').hasMatch(c) || '_[]'.contains(c));
    }
    return result;
  }
}
