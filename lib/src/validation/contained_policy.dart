/// How a resource held inside another (`contained`,
/// `Bundle.entry.resource`, `Parameters.parameter.resource`) is checked:
/// HL7's ContainedReferenceValidationPolicy, which its validator asks its
/// policy advisor for at each one (IValidationPolicyAdvisor
/// .policyForContained, InstanceValidator.validateContains; validator_cli
/// 7.0.10). HL7's own validator answers [checkValid] always
/// (ValidationEngine); its test runner answers what a test's
/// `validateContains` says (ValidationTests.java).
enum ContainedPolicy {
  /// Not checked: what HL7's JSON parser finds in it is still reported,
  /// nothing else, and the containing resource's contained resources are
  /// then not checked for being referenced (dom-3).
  ignore,

  /// Its type checked against the types the element allows, its content
  /// not (HL7 checks the type for this and [checkValid] alike; this
  /// validator does not yet).
  checkType,

  /// Checked against its own definitions, as any resource is.
  checkValid,
}
