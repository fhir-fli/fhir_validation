import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_path/fhir_path.dart';
import 'package:fhir_validation/fhir_validation.dart';

/// Answers a profile check: whether the item conforms to the
/// StructureDefinition at the url, or null when that profile cannot be
/// found.
typedef ProfileCheck = Future<bool?> Function(FhirNode item, String url);

/// A FHIRPath host that answers conformsTo() by validating, as HL7's
/// InstanceValidator answers it for its FHIRPath engine
/// (InstanceValidator.conformsToProfile, 7.0.10), and leaves everything
/// else as the engine does with no host: no constants or functions of its
/// own, resolve() finds what the engine finds, value sets come from the
/// engine's worker, trace() goes to the engine's log.
///
/// Profiles are found through the ResourceCache given, so the caller
/// decides where they come from: a CanonicalResourceCache holds only what
/// was put in it (works offline), an OnlineResourceCache also fetches what
/// it does not hold. A profile neither finds makes conformsTo() an error
/// before R5 and empty from R5, never false (fhir_path funcConformsTo).
///
/// ```dart
/// final engine = await FHIRPathEngine.create(
///   worker,
///   ValidatorHostServices.validating(model: model, resourceCache: cache),
/// );
/// ```
class ValidatorHostServices implements IEvaluationContext {
  /// A host whose conformsTo() is [check].
  ValidatorHostServices(this.check);

  /// A host whose conformsTo() validates the item against the profile with
  /// [model], finding profiles in [resourceCache].
  factory ValidatorHostServices.validating({
    required ValidationModel<FhirNode> model,
    required ResourceCache resourceCache,
  }) => ValidatorHostServices(
    (item, url) => profileConformance(
      model: model,
      resourceCache: resourceCache,
      item: item,
      url: url,
    ),
  );

  /// The profile check conformsTo() asks.
  final ProfileCheck check;

  @override
  Future<bool?> conformsToProfile(
    FHIRPathEngine engine,
    Object? appContext,
    FhirNode item,
    String url,
  ) => check(item, url);

  // No constant of its own: null, and the engine answers as with no host
  // (an explicit %name it does not know is an unknown constant).
  @override
  List<FhirNode>? resolveConstant(
    FHIRPathEngine? engine,
    Object? appContext,
    String? name,
    bool beforeContext,
    bool explicitConstant,
  ) => null;

  @override
  TypeDetails? resolveConstantType(
    FHIRPathEngine engine,
    Object appContext,
    String name,
    bool explicitConstant,
  ) => null;

  // Not handled: the engine's own log.
  @override
  bool fpLog(String argument, List<FhirNode> focus) => false;

  // No function of its own: an unknown name stays unknown.
  @override
  FunctionDetails? resolveFunction(
    FHIRPathEngine engine,
    String functionName,
  ) => null;

  // Null: the engine answers as with no host.
  @override
  TypeDetails? checkFunction(
    FHIRPathEngine engine,
    Object appContext,
    String functionName,
    TypeDetails focus,
    List<TypeDetails> parameters,
  ) => null;

  @override
  List<FhirNode>? executeFunction(
    FHIRPathEngine engine,
    Object? appContext,
    List<FhirNode> focus,
    String? functionName,
    List<List<FhirNode>> parameters,
  ) => null;

  // Nothing beyond what the engine finds itself (contained resources, the
  // Bundle's entries).
  @override
  FhirNode? resolveReference(
    FHIRPathEngine engine,
    Object appContext,
    String url,
    FhirNode refContext,
  ) => null;

  // The engine's worker, as with no host.
  @override
  Future<FhirNode?> resolveValueSet(
    FHIRPathEngine engine,
    Object? appContext,
    String url,
  ) => engine.fpContext.worker.fetchValueSet(url);
}

/// The profile conformsTo() names was found, but the item cannot be checked
/// against it: a question with no answer, which is not the same as failing.
/// The engine reports the expression as not evaluated.
class ConformanceUncheckable implements Exception {
  /// Why the item cannot be checked.
  ConformanceUncheckable(this.message);

  /// Why the item cannot be checked.
  final String message;

  @override
  String toString() => 'ConformanceUncheckable: $message';
}
