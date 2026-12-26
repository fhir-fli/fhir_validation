# fhir_validation

## [0.13.31]

- A resource's own id is checked as HL7's InstanceValidator checks it
  (validateResource; org.hl7.fhir.core, read 2026-12-25): longer than 64
  characters is "Invalid Resource id: Too long (N chars)", otherwise one
  that breaks the id rule `[A-Za-z0-9\-\.]{1,64}` is "Invalid Resource id:
  Invalid Characters ('x')". Before, nothing reported it. fhir_r4/r5/r6
  0.18.0 read such an id without refusing it, as HL7's Java models do, so
  the validator is where it is reported.
- Tests require fhir_r4 / fhir_r4_validation / fhir_r5_validation 0.18.0.

## [0.13.30]

- conformsTo() works: requires fhir_path 0.16.0, whose host may answer it
  by validating. A constraint that asks `conformsTo(url)` during a
  validation is evaluated by validating the item against that profile, as
  HL7's InstanceValidator answers it (conformsToProfile, 7.0.10): it
  conforms when there are no errors. Before, every such constraint was
  reported as "could not be evaluated" (no host). An item of another type
  than the profile's does not conform (HL7 VALIDATION_VAL_PROFILE_WRONGTYPE).
- `ValidatorHostServices.validating(model:, resourceCache:)` gives the same
  answer to any FHIRPath engine outside a validation (for example
  `FHIRPathEngine.create(worker, host)`), and `profileConformance()` asks
  it directly. Profiles are found through the ResourceCache given: a
  CanonicalResourceCache holds only what was put in it, so it works
  offline; an OnlineResourceCache also fetches what it does not hold. A
  profile that cannot be found is never answered false: conformsTo() is
  an error before R5 and empty from R5 (fhir_path).
- The item is walked from its JSON as its own root (HL7: `new
  ValidationContext(appContext, e)`). A primitive is checked for its type
  and its value. When the profile was found but the item cannot be
  checked, conformsTo() throws `ConformanceUncheckable` (reported as
  "could not be evaluated" in a validation), never false: a part of plain
  JSON or a backbone element, which have no type with a definition; a
  primitive of plain JSON (JsonNode types it by its JSON value); a
  primitive that carries extensions, because out of its resource where
  each extension may be used cannot be judged; a primitive against a
  profile that constrains its type; and a profile whose constraints ask the same
  question of the same item again, which would never finish (HL7's
  validator has no guard; the spec says nothing).
- The host leaves everything else as with no host: constants, custom
  functions, resolve(), memberOf() value sets, trace(), and check()'s
  type checking.
- Not done: HL7's conformsToProfile also takes an ImplementationGuide url
  or package id ("an extension to conformsTo() in the FHIR
  specification"). HL7's validator suite case conformsto-ig uses only
  that form: its 14 constraints are still not evaluated, now reported as
  a profile that cannot be found; no verdict in the suite's 1,473 steps
  changed.

## [0.13.29]

- An extension used on one element more often than its own definition's
  root element allows is an error: R4B defining-extensions.html 2.5.1.3,
  "The cardinality constraints asserted by the extension definition itself
  apply to any contexts where the extension is used", and "If the
  Extension maximum cardinality is 1, then the extension is only allowed
  once on any element on which it appears". It holds with no profile in
  play, unlike the minimum. Counted per element and per url (version
  left out), for `extension` and `modifierExtension` each, over the
  extensions whose definition was found. The message is HL7's
  Validation_VAL_Profile_Maximum wording, naming the element, the
  extension and the definition. HL7's validator_cli (7.0.2 and 7.0.10)
  does not make this check (fhir-fli/fhir_validation#35;
  hapifhir/org.hl7.fhir.core#1602, closed stale).
- A definition whose root allows 0 is broken by a single use. A profile
  slice that also limits the extension is reported in its own words as
  before; both maximums are said.
- HL7's own content breaks the rule, and is now reported: in the 3,022
  R4B examples, 228 elements of 28 profiles give
  elementdefinition-translatable twice; in HL7's validator test suite
  (876e36e), 4 cases change verdict (ips-link, textLink twice on one
  Narrative; three content-reference-profile profiles, translatable
  twice). Both extensions are 0..1 in hl7.fhir.uv.extensions.r4 5.3.0 and
  5.4.1. Reported as an error, the spec's rule, by the project's
  decision (2026-12-16).

## [0.13.28]

- A discriminator is read through a profile's elements as HL7's
  ProfileUtilities.getChildMap (org.hl7.fhir.core 7.0.2 and 7.0.10) finds their
  children: kept by element id for the run, once with types chased and
  once without, so where a snapshot repeats an id the first element
  looked up gives the others its children. In colonoscopyreport.no#0.7.4
  KRGLesion the code of four component slices (Morphology,
  TissueRemovingMethod, EndoscopicalRemoved, SentToPathologist) carries
  the id Observation.component.code, and HL7 reads all four with the
  first one's (Morphology's) coding pattern. Measured with validator_cli
  7.0.2 on KRGLesion: a component coded for TissueRemovingMethod matches
  no slice (before, this validator matched it and reported its
  valueString as "Element not found"); one coded for Morphology matches
  four slices and gets three "matches more than one slice" errors; one
  coded for Size, whose code has its own id, matches Size. Nothing is
  kept under the id of an element whose contentReference is followed,
  and what is kept under an id, an empty list too, is used before any
  contentReference is looked at.
- getChildMap is ported whole for discriminators: a contentReference is
  followed only when the next snapshot element does not walk into the
  element (a slice of a contentReference element followed by another
  slice of it has no children and no type); a followed one gives its
  target's children with the target's type chased, kept under the
  target's id, the target looked up in this profile or, for `url#id`,
  in the one named; a missing target, a type profile or type that
  cannot be found, and several type profiles are errors in HL7's words.
  A contentReference that leads back to itself is an error here; HL7
  recurses until validator_cli dies with StackOverflowError.
- FHIRPathEngine.evaluateDefinition is ported for discriminators, with
  one known difference (below: a non-constant extension() url). The
  discriminator is parsed with the FHIRPath engine, after
  FHIRPathExpressionFixer, and walked node by node as HL7 walks it; one
  that does not parse is HL7's "Error processing path expression for
  discriminator" with the parser's message. Each step goes on in the
  structure evaluateDefinition carries (the profile, changed only where
  a name step fetches its type, resolve() reaches a target, or an
  extension slice with no children of its own is read in the
  extension's definition). resolve() with no type, several types, a type
  that is not a Reference (named by the element's first declared type),
  several target profiles or a target not found; ofType() with no type
  or a type with no code; a function other than resolve(), extension()
  and ofType() (where(), first(), as(), an indexer); an extension() that
  finds no slice; a group; a constant (a string, number, date, `true`,
  `{}`, `%resource`); and a name that finds nothing (which names the
  profile the step before was in and the one it looked in) are each
  HL7's error, ending with HL7's place in the discriminator,
  "(@char N)". ofType() keeps the choice element, typed, and a profile
  discriminator does not walk into Reference.reference. A Java list of
  profiles prints as Java prints it, `[CanonicalType[url]]`.
- A slice typed by a profile whose
  elementdefinition-profile-element extension names an element reads the
  discriminator from that element; one not in the profile is HL7's
  "Unable to resolve element X in profile CanonicalType[url]". The
  extension is read from the JSON `_profile` partner, which JsonNode does
  not merge into the primitive.
- resolve() on a Reference with no target profile is "0 possible target
  type profiles ... (can only be one)". HL7 reads the first of the empty
  list and stops the whole run (IndexOutOfBoundsException).
- Every error above is measured with validator_cli 7.0.2, on 24
  profiles built for them, besides the six of the last change; this
  validator gives HL7's text on each. Not measured: the
  pickMandatorySlice error (a well-formed resliced profile never reaches
  it in HL7) and Reference.reference (see below).
- validator_cli 7.0.2's jar is built on org.hl7.fhir.core 7.0.10 (its
  manifest lists the 7.0.10 jars), not core 7.0.2 as this changelog and
  the code's comments have said. The methods this release ports
  (evaluateDefinition, getChildMap, fetchStructureByType,
  pickMandatorySlice, tailMatches, getSliceList) are the same in both;
  getCriteriaForDiscriminator only caches its parse in 7.0.10.
- Needs fhir_path 0.15.16, whose parser is org.hl7.fhir.core 7.0.10's:
  it places each step and names an unknown function as HL7's does, and
  groups and prints a discriminator as HL7's does. Measured with
  validator_cli on five more profiles, each a test that fails with
  fhir_path 0.15.15: a group of two comparisons is reported with no
  place; a step on a second line is "(@line 2 char 2)"; `-1 + 2` is the
  group '(-1) + 2'; `nosuch = -1` is a name that finds nothing,
  printed 'nosuch = (-1)'; a wrong parameter count is placed where the
  function starts (Error @1, 11).
- `extension(url).value`, whose url is not a string constant, is here
  "the extension 'null' wasn't found in the profile"; validator_cli 7.0.2
  stops the whole run with a NullPointerException.
- Known, not changed: a profile discriminator whose path has a function
  (`$this.reference.resolve()`) is "not supported" here; HL7 evaluates
  it and, with the target not found, reports only that no slice
  matched. A profile that puts a reslice before the sliced element's
  children is HL7's "Slice encountered midway through set" and stops
  its run; here it is read.
- "Could not match discriminator" with one discriminator prints it in
  brackets, as HL7 passes its set of discriminators.
- HL7 validator suite (fhir-test-cases 876e36e): every step and count
  as in 0.13.27. Texts that change, all in messages HL7 does not report:
  sdc-inv-1's two "Problem with use of resolve()" slicing errors list
  the profile as `[CanonicalType[...]]` and end with "(@char 1)"; and,
  from fhir_path 0.15.15, constraints and slicing expressions that
  cannot be evaluated give the place in the expression where the
  problem is, not "(@char 1)", and an unknown function is "not a known
  function name".

## [0.13.27]

- A slice picked by profile (a `profile` discriminator) holds a
  resource only when the resource conforms as HL7's conformsTo checks
  it: conformsToProfile (InstanceValidator 7.0.2) validates the resource
  with validateResource, so a resource of another type than the
  profile's does not conform (VALIDATION_VAL_PROFILE_WRONGTYPE), and the
  profiles the resource itself claims in meta.profile are checked too.
  Before, a Patient conformed to a Practitioner profile whose rules it
  happened to meet, and each Bundle entry matched every slice.
- That check counts only what HL7's validateResource reports: what
  HL7's JSON parser reports (an unrecognized property) is not counted,
  and a Bundle checked against a profile for its first entry's type is
  judged by that entry alone, as validator_cli 7.0.2 judges both.
- A snapshot element's children are found by place, as HL7's
  ProfileUtilities.getChildMap finds them: the elements after it one
  step inside its path. A published snapshot whose slice children carry
  the unsliced element's ids (colonoscopyreport.no#0.7.4
  GastronetBundle) no longer makes each entry's fullUrl, id and meta
  "Element not found". Each element has its own children, also where
  a snapshot repeats an id (KRGLesion gives each component slice's code
  the unsliced code's id). That rests on a measurement, not on HL7's
  code: on a profile built that way, validator_cli 7.0.2 checks slice
  A's code children on the component in slice A only, in either order
  of the components, though getChildMap caches children by id. An id
  looked up as such (a contentReference) gives the first element with
  it, as getChildMap's contentReference loop does; before, it gave the
  last.
- A problem HL7's JSON parser reports is reported once at its node, not
  once per definition the node is walked against: an unknown property,
  or an object where a simple value belongs, in a resource claiming a
  profile was reported twice, from the type and from the profile;
  validator_cli 7.0.2 reports each once.
- HL7 validator suite (fhir-test-cases 876e36e), against 0.13.26: R4
  agrees 517 → 516, missed 171 → 173, false flags 8 → 7.
  profile-slicing-multiple now agrees; profile-slicing-multipleb reports
  HL7's one error, not 9. no.gastronet and no.gastronet.message-limit
  move from agree to missed. Our 26 errors there are gone: 22 came from
  the snapshot ids, and of our 4 slice errors HL7 also reports 2
  (Colonoscopy, DiagnosticReport). Of HL7's 27 errors on no.gastronet,
  18 come from its terminology server (8 unknown Norwegian SNOMED codes,
  a wrong display, 9 value sets it calls not valid), 3 are codings not
  in the value set they are bound to, 4 are profile matches it could not
  find, and 2 are those slices. With no terminology server,
  validator_cli 7.0.2 reports 4 errors, none of which we report: in the
  Procedure, a NullFlavor code system version it cannot find, and
  NullFlavor#NA not in a required value set; the Colonoscopy slice not
  found; and one error for the two MedicationStatements in a slice that
  allows none. Our check of those two against the slice's profile
  fails on their SNOMED codes, judged against its value set locally (a
  debug print of the check).
  No other row changes. R4B and R5 unchanged.

## [0.13.26]

- A resource element narrowed to several resource types (a profile's
  `Bundle.entry.resource` typed Practitioner | PractitionerRole) is read
  as the resource it holds, as HL7's checkChildByDefinition reads it
  (InstanceValidator 7.0.2), not as an unknown type.
- A held resource (contained, a Bundle entry's, an outcome, a
  parameter's) is checked as HL7's validateContains checks it: a type
  none of the element's types allows ("The type 'X' is not valid - no
  resources allowed here"), a type a single type is not, the profile an
  allowed type names (one, or each of several, with HL7's no-match and
  several-matches messages), and a type's profile that cannot be found.
  HL7's names for where a resource is held (entry, contained, outcome,
  issues, parameter) are used in its messages.
- Requires fhir_path 0.15.14, whose `value` on a primitive is its text,
  as in HL7's element model; a slice picked by a primitive pattern
  (`where(value = '…')`) now matches.
- HL7 validator suite (fhir-test-cases 876e36e), against 0.13.25: R4
  agrees 513 → 517, missed 174 → 171, false flags 9 → 8.
  type-slicing-multiple now agrees; parameters-profiled-resource-invalid,
  res-inv-example-good and res-inv-example-bad now report HL7's errors.
  R4B and R5 unchanged.

## [0.13.25]

- Requires fhir_path 0.15.13, whose `resolve()` of a `#id` reference
  looks in the resource holding the reference, as HL7's FHIRPathEngine
  does (findContainingResource), not only in `%rootResource`. A rule on
  a Bundle resolving an entry's contained resource now holds.
- HL7 validator suite (fhir-test-cases 876e36e): bundle-resolve-deep
  agrees with HL7 (R4 false flags 10 → 9); no other verdict changes.

## [0.13.24]

- dom-3 is checked as HL7's validator checks it, in code, never by its
  expression (InstanceValidator.checkInvariant skips dom-3;
  checkContainedReferences). The references to `#id` a resource makes
  are collected as it is walked: a Reference's reference; a uri, url,
  canonical, oid or uuid other than a canonical resource's own url and
  Bundle.entry.fullUrl; links and images in its narrative. `#` alone
  refers to the container. A typed reference to a contained resource
  validates it against each matching target profile in the container's
  context (checkReference, forLocalReference), so what it refers to
  counts as referred to from the container; a resource is validated
  against a definition once (ResourceValidationTracker), the first walk
  collecting its references. A number for an id is its text; a held
  resource with no or an unknown type has no id. Once every contained resource has been
  validated, each must be referred to from the container, refer to it,
  or be referred to by one that is. HL7's message, at the contained
  resource: "The contained resource 'x' is not referenced to from
  elsewhere in the containing resource nor does it refer to the
  containing resource (dom-3)"; 'null' for one with no id.
- `FhirValidationEngine.validateContains` (ContainedPolicy: ignore,
  checkType, checkValid), HL7's policyForContained. checkValid by
  default, as HL7's validator. Under ignore or checkType a held resource
  is read (its parse errors reported) but not validated, so dom-3 is not
  checked. HL7 also checks the held resource's type under both; this
  validator does not yet.
- New dependency: xml, to read narrative for its references.
- HL7 validator suite (fhir-test-cases 876e36e): contained-resource-bad-id-
  ignore now agrees (R4 false flags 11 → 10); patient-duplicate-contained
  and contained-canonical-bad now fail as HL7's do (R5 misses 80 → 78);
  contained-resource-bad-id gives HL7's message
  (tool/hl7_test_cases/run-876e36e-0.13.24.tsv).

## [0.13.23]

- Depends on fhir_r4 ^0.15.3, whose primitives given only by their
  `_name` part (extensions, no value) are values (PrimitiveType.isEmpty,
  as HL7's model). ext-1 now holds for an extension whose value is only
  extensions: HL7's valueset-parameter-extension-name-no-value case (a
  false error). In the suite run, us-docref.json loses two errors HL7
  does not report (att-1, us-core-6) and now has none, while HL7 reports
  two ("No code provided"); run-876e36e-0.13.23.tsv lists both.

## [0.13.22]

- A constraint on the element that holds a resource (`Patient.contained`,
  `Bundle.entry.resource`) has the resource around it as `%resource`, as
  HL7 evaluates it; one inside the held resource keeps that resource.
  Fixes HL7's contained-invariant and bundle-invariant cases (false
  errors).
- A profile's children of such an element (`Patient.contained.name`) are
  checked against the held resource too: their minimums, maximums,
  constraints, fixed and pattern values, maxLength and minValue (HL7's
  checkChildByDefinition, after validateContains), except when the last
  profile the type names cannot be found, as HL7 does. Each measured with
  validator_cli 7.0.10.
- The extensions HL7's validator knows with no definition loaded
  (SpecialExtensions: instance-name, instance-description and four more,
  with HL7's own definitions; three urls with none) are checked as HL7
  checks them, not reported as unknown. Matched by the url as written, as
  HL7 does: a version makes one unknown, as it now does for HL7's build
  urls too. Fixes the dsig
  signatures-parameters-example case.

## [0.13.21]

A resource's JSON is read as HL7's validator reads it: leniently, then
reporting what is not JSON (org.hl7.fhir.r5 elementmodel.JsonParser over
the JSON5 reading of org.hl7.fhir.utilities json.parser.JsonParser,
hapifhir/org.hl7.fhir.core 89a4df6d), each case checked against
validator_cli 7.0.10 (-version 4.3.0):

- `//` comments: "Comments are not allowed in JSON", at the value HL7
  gives each comment to, unless the new `FhirValidationEngine.allowComments`
  is on (HL7's allowComments; the HL7 test runner's `allow-comments`).
- A missing comma ("A Comma is missing in the JSON", also on the first
  property of the value after it), a comma after the last item ("There is
  an extra comma at the end of the Object/Array in the JSON"), and names or
  string values without quotes ("The JSON property ... has no quotes
  around the name/value of the property ..."). These used to fail the
  whole parse.
- Paths as HL7's parser gives them: a choice by its definition's name
  (`Observation.value[x]`), one message per path, the first in definition
  order.
- `json_to_ast`: `Settings(json5: true)` reads this way and
  `Settings(maxDepth:)` refuses deeper nesting when the parse reaches it;
  a line break written inside a string now counts toward later lines.
  Default `Settings()` parses as before.
- A JSON syntax error is reported as the parser's message ("Unexpected
  token <]> at 15:11") in place of dart:convert's.
- A property name given twice: the first is read and the later one
  reported, "The JSON property 'X' is a duplicate and will be ignored"
  (JsonParser.getJsonPropertyByName, DUPLICATE_JSON_PROPERTY_KEY), where the
  last used to be read and counted ("Too many elements"). Constraints see
  the first too. `resourceType` and `resourceDefinition` are the exception:
  HL7 reads the last of those (JsonObject.get).
- `getNodePath` no longer stops short at an object's first property (its
  parent link was not set).

HL7 test suite (fhir-test-cases 876e36e): R4 false flags 17 to 15 (both
`json-comments-*-yes`); the json5 suite agrees 8 of 8, with HL7's lines
and texts, as do `mcode-pat-bad`, `list-bad-syntax-json` and
`patient-duplicate`.

## [0.13.20]

The JSON is read as HL7's elementmodel JsonParser reads it (hapifhir/
org.hl7.fhir.core), each change checked against validator_cli 7.0.10
(-version 4.3.0):

- Where a profile for another type stops the walk (or the Bundle
  first-entry case), the parser's problems are still reported: unknown
  properties, wrong JSON types and shapes everywhere else.
- A primitive is read per position (parseChildPrimitiveInstance): a value
  that is no JSON boolean, number or string, or a `_` partner that is no
  object, is reported by the element's name and path and not read; such a
  position is not counted toward the minimum and has no constraints
  checked. A partner that is no array beside an array value gets
  THIS_BASE_PROPERTY_MUST_BE_AN_ARRAY_NOT_; a null with nothing beside it
  JSON_PROPERTY_INVALID_ARRAY.
- A `_name` partner's findings are reported where the element is
  (`Patient.birthDate`, not `Patient._birthDate`; Resource.id extensions at
  `Patient.id`), the parser's at the definition's name (`value[x]`) with no
  index.
- A choice with keys of several types is read by the base definition's
  first type with a key (parseChildItem); the others are unknown.
- Validation_VAL_Profile_Minimum names the element's id and is reported at
  the parent with its line; a minimum partly met (2 required, 1 found) is
  reported; a complex element counts only the objects HL7 reads.
- Extension_EXT_Url_NotFound for an extension whose url is missing, empty,
  null, an object or an array.
- "Type conversion failed ... Null check" is no longer added beside a
  required part already reported missing.
- Needs fhir_node ^0.6.3 (choice elements from the published definitions).
- HL7 validator suite (fhir-test-cases 876e36e): verdicts unchanged (4.0
  506/173/17, 4.3 6/3/0, 5.0 230/80/2); messages and lines now match HL7's
  in more rows (tool/hl7_test_cases/run-876e36e-0.13.20.tsv).

## [0.13.19]

- Additional resources (resources FHIR does not define, such as
  SQL on FHIR's ViewDefinition) are read as HL7's JsonParser and
  InstanceValidator.start read them: a resourceDefinition names the
  definition the resource is read with and is not an unknown element; a
  resource whose definition (followed back through the profiles it
  constrains) carries the tools extension additional-resource must have
  that definition's versioned url as its resourceDefinition, and any other
  resource should have none. As in HL7, only the resource validated is
  read this way: one inside it (contained, a Bundle entry) has its
  resourceDefinition ignored. The resource is read as the type of the
  definition named (its paths and its invariants). A resourceDefinition that
  is not a string is still compared, as its text, and its problems are told
  even when the resourceType is missing. HL7's messages:
  VALIDATION_ADDITIONAL_RESOURCE_ABSENT, _WRONG, _NO_WRONG, _NO (a
  warning), RESOURCEDEFINITION_PROPERTY_WRONG_TYPE and _UNKNOWN.
- A profile for another type than the resource is read as is reported as
  HL7 reports it (VALIDATION_VAL_PROFILE_WRONGTYPE, "Specified profile
  type was ...") and nothing else is checked against it; before, the
  resource was walked against the profile and every element came out
  wrong. HL7's special case is kept: a Bundle checked against a profile
  for the type of its first entry's resource has that resource checked
  instead.
- HL7 validator suite (fhir-test-cases 876e36e): 4 fewer valid resources
  called invalid (viewdefinition-profile-definition and -derived, each
  base and profile step; 23 to 19), and 2 invalid ones now caught
  (viewdefinition-profile-definition-absent); every HL7 error line in the
  viewdefinition and patient-resourcedefinition cases now flagged, and
  PulseOxBundle_25Oct2022's profile step now finds vs-1 on the first
  entry, as HL7 does, in place of 6 false errors on the Bundle
  (tool/hl7_test_cases/run-876e36e-additional-resources.tsv).

## [0.13.18]

- An extension inside an extension's choice value, nested, no longer
  runs the validator out of memory. HL7's NodeStack adds three spellings
  of a choice (`value[x]`, `value.ofType(T)`, `valueT`) to each path an
  extension context is matched against, so the set triples per level:
  HL7's validator_cli 7.0.10 ran out of memory at 14 levels, this package
  took 20 s at 12 and ran out of memory at 16. The paths are now held as
  HL7 builds them (lib/src/validation/logical_paths.dart) and only those
  a context could match are spelled out. Compared with 0.13.17 on 20
  contexts at 1 to 6 levels, every message and every count of errors is
  the same, and a second reviewer's differential test of the paths found
  no difference in about a million checks. An element with more than
  100,000 paths has "more than 100000 paths" in its message where HL7
  would list them all; that limit is this package's. 30 levels take about
  30 ms. HL7 validator suite (fhir-test-cases 876e36e): unchanged.
- Known, not fixed here: HL7's own 20 MB example Bundle-dataelements.json
  takes 131 s here and 29 s in HL7's validator.

## [0.13.17]

- Malformed input is reported, never thrown. Found by a new mutation
  fuzzer, tool/fuzz/fuzz_validator.dart (HL7's R4 examples mutated, against
  hl7.fhir.r4b.core#4.3.0; tool/fuzz/fuzz.sh restarts it when the process
  dies inside a case and records that case), each with a test in
  test/malformed_input_test.dart that fails without its fix, in HL7's
  JsonParser words (hapifhir/org.hl7.fhir.core bb1f1d6b):
  - a resourceType that is not a string, JSON null included: "The JSON
    element 'resourceType' has the wrong JSON type: Number" (and Object,
    Array, Boolean, Null), for the resource and for each resource inside
    it (parseResource); it threw a TypeError;
  - JSON that is not an object: "Unexpected content at start of JSON:
    OpenArray"; it threw a TypeError;
  - objects and arrays nested more than 500 deep: "Exceeded maximum JSON
    nesting depth of 500" (HL7's MAX_JSON_DEPTH); it overflowed the stack;
  - a Coding.system, or an extension url under a fixed or pattern value,
    that is not a string; it threw a TypeError.
- A primitive's JSON type is checked as HL7's JsonParser checks it: a
  boolean is a JSON boolean, integer, unsignedInt, positiveInt and decimal
  a JSON number, any other a JSON string ("Error parsing JSON: the
  primitive value must be a string"); the value is then checked as its
  text. A boolean that is not true or false gets HL7's "Boolean values
  must be 'true' or 'false'" in place of "Invalid value for primitive
  type: boolean". Quoted text is read back as a number only in the
  number type's own form (its regex), so " 5" or "0x10" is still reported.
- A blank primitive is checked as HL7's checkPrimitive checks it: empty is
  "value cannot be empty", only whitespace an information message, either
  allowed with an id or extensions; a required binding adds "No code
  provided, and a code is required from the value set"; nothing else of
  the value is checked. Tests from validator_cli 7.0.10's own output.
- HL7 validator suite (fhir-test-cases 876e36e): four cases now give
  HL7's messages exactly (group-choice-bad3-json, cs-order-prop-r4,
  cs-order-prop-r5, bundle-bad-empty); verdicts unchanged
  (tool/hl7_test_cases/run-876e36e-malformed.tsv).
- Fuzzing after the fixes: 10,931 and 7,144 mutated cases with nothing
  thrown. A case that ends the process was not recorded by those runs.
- Known, not fixed here: an extension whose valueCodeableConcept holds an
  extension, nested, grows the paths an extension context is matched
  against threefold per level (fixed in 0.13.18). HL7's own 20 MB example
  Bundle-dataelements.json takes 131 s here and 29 s in HL7's validator.

## [0.13.16]

- A slicing discriminator is read through the definitions as HL7's
  FHIRPathEngine.evaluateDefinition reads it: a name step takes the
  first matching child that is not itself sliced (so a sliced child
  gives its first slice); a sliced starting element goes on from its
  first slice with min > 0 (pickMandatorySlice over getSliceList,
  reslices included); an element with no children of its own goes on
  through its type's profile (fetchStructureByType, with HL7's errors
  when it has no type, several types or several profiles); `ofType(T)`
  on an element without type T reaches nothing, and is no error; on an
  element of several types it keeps T for the next step
  (TypedElementDefinition).
- An element whose profile spells out children but leaves a choice of
  types open also takes the children of the value's own type, reported
  from the profile (InstanceValidator.validateElement, mergeChildLists).
- Measured on HL7's validator suite (run-876e36e-discriminators.tsv):
  valid resources reported invalid 31 to 23; agreement 727 to 735;
  missed unchanged at 259.

## [0.13.15]

- `FhirValidationEngine(model, allowExamples: true)`: an extension whose
  definition is not found is accepted when its url contains example.org
  or acme.com, as HL7's validator setting allowExamples does
  (InstanceValidator.allowUnknownExtension). Off by default, as in HL7's
  validator.
- HL7 test-suite runner: honours a test's "examples" (default on, as
  HL7's ValidationTests), reads "supporting5" files as FHIR 5.0.0, and
  reads XML definition files converted by tool/hl7_test_cases/convert_xml.py
  (--converted). Measured (run-876e36e-converted.tsv): agreement with HL7
  714 to 727; valid resources reported invalid 33 to 31 (7 fixed, 5 newly
  visible in 14 steps that now run); missed 256 to 259 (two R5
  version-range tests agreed before only because the extension was not
  loaded; version-specific use is not checked).

## [0.13.14]

- A StructureDefinition held without a snapshot now gets one, generated by
  a port of HL7's ProfileUtilities.generateSnapshot (hapifhir/org.hl7.fhir.core),
  as HL7's validator does on fetch (BaseWorkerContext.generateSnapshot).
  A definition whose snapshot cannot be generated is reported with HL7's
  Validation_VAL_Profile_NoSnapshot; a type profile with an empty snapshot
  with SNAPSHOT_IS_EMPTY. A failed generation is retried on the next fetch.
- Measured on HL7's validator test suite (tool/hl7_test_cases,
  run-876e36e-snapshots.tsv): valid resources reported invalid went from
  65 to 33; cases agreeing with HL7 from 702 to 714; errors HL7 reports
  that we do not, 233 to 256 (the 23 were matched before only by
  "element not found" errors on definitions without a snapshot).
- Generated snapshots compared with HL7 validator 7.0.10 on 218
  definitions: 196 identical, 19 that HL7's command line did not generate,
  3 that differ (ele-1 on the root of three v2 logical models).
- Requires fhir_path ^0.15.12 (function parameters evaluated on `$this`).

## [0.13.13]

- A profile on an element's type is applied, after HL7's
  InstanceValidator.checkChildByDefinition (hapifhir/org.hl7.fhir.core
  89a4df6d): R4B Observation.referenceRange.low is a SimpleQuantity, so a
  comparator there is now an error (its max 0 and sqty-1), as HL7 reports.
  A choice takes the first profile of the type the value has, never a
  Reference's. A profile that cannot be found is
  Validation_VAL_Unknown_Profile. Several profiles: one that holds gives its
  messages; several, Validation_VAL_Profile_MultipleMatches (a warning);
  none, Validation_VAL_Profile_NoMatch with each profile's errors marked
  as HL7 marks them. The binding is checked either way, and a profile
  that also spells out the value's children applies as well. Before, the
  value was checked against its base type only.
- Not done: type profiles on primitives, and on Element or
  BackboneElement (with HL7's profile-element extension). No package on
  hand uses them (42 checked); R4B core's 96 type profiles are all
  Quantity to SimpleQuantity.
- HL7 prints a failed invariant once when several profiles share it; we
  print it for the base walk and each profile.
- Measured: tool/hl7_cases gains 7 type-profile cases; HL7's
  validator_cli 7.0.2 gives the same verdicts. A fresh review's findings
  are fixed, each with a test that failed before.

## [0.13.12]

- fixed[x] and pattern[x] are checked on every type, by the rule
  ElementDefinition gives (fixed: "an exact match"; pattern: "each element
  provided in the pattern[x] array must (recursively) match at least one
  element from the instance array"), with HL7's messages
  (InstanceValidator.checkFixedValue, hapifhir/org.hl7.fhir.core
  89a4df6d). Only primitive values were checked before. A primitive's id
  and extensions count too, from its `_x` partner or, in a typed
  definition, the primitive itself.
- The primitive message is now HL7's (`Value is 'x' but is fixed to 'y' in
  the profile url#id`) for fixed and pattern alike, in place of our two.
- `validateFhirString` walks the text it is given. It used to decode and
  re-encode it, so `4.50` reached the checks as `4.5`, and lines and
  columns pointed into the re-encoded text. `validateFhirMap` still has
  only numbers.
- Where HL7 reports differently, on purpose (each in fixed_value.dart):
  HL7 compares a fixed list of parts for 15 types, so it skips
  Address.type, ContactPoint.rank, Timing.code and more, and says
  "Unhandled fixed value type" for Timing.repeat; it wants a pattern's
  given names, events and extensions in the same count and order; its
  HumanName check shares one list among the parts, so a name equal to the
  fixed one fails; it reads postal codes from `zip`; it drops a pattern
  address line not found; it names the parent element in the message.
- A fixed decimal is compared as written, as HL7 does (`4.50` is not
  `4.5`; `4` is not `4.0`), when the definition keeps its text: read with
  fhir_node's `fhirJsonDecode`, or typed. Read with `jsonDecode` it is a
  Dart double whose text is gone, so the same number matches. The tools
  and tests now read definitions with `fhirJsonDecode`.
- Measured: tool/hl7_cases (21 cases, validator_cli 7.0.2 output beside
  ours) differ only as listed above. Two fresh reviews; every finding is
  fixed with a test that failed before. A fresh review's mutations of each
  rule each fail a test. The 3,022 R4B examples (2,510 clean, 512 with
  errors) and 82 US Core 3.1.0 examples (42 claim a profile with a
  complex fixed or pattern value) give the same results as 0.13.11.
- `tool/validate_examples.dart` and `tool/time_examples.dart` validate
  each file's text and read definitions with `fhirJsonDecode`. fhir_node
  ^0.6.2.

## [0.13.11]

- ElementDefinition.maxLength is checked, as HL7's
  InstanceValidator.checkPrimitive checks it (hapifhir/org.hl7.fhir.core
  89a4df6d): on string, uri, oid, uuid, url, canonical, dateTime, date and
  code values, 0 meaning no limit, with its message
  Type_Specific_Checks_DT_Primitive_Length ("value is longer than permitted
  maximum length of {0}"). A string over 1 MB is
  Type_Specific_Checks_DT_String_Length instead. Neither was checked
  before. The R4B core and extensions packages set maxLength on no element
  an instance holds, so their 3,022 examples give the same results (2,510
  clean, 512 with errors, with hl7.fhir.uv.extensions.r4#5.4.1 loaded);
  it applies to profiles that set it.
- `tool/time_examples.dart` times validation per example.

## [0.13.10]

- An extension is checked against its context: where its definition says
  it may be used, after HL7's InstanceValidator.checkExtensionContext
  (hapifhir/org.hl7.fhir.core 89a4df6d). Element contexts are matched to
  the paths the extension's parent stands at, as NodeStack gives them (its
  path from each type it is inside, and its own type, with base types and
  choice names), and extension contexts to the parent extension's url,
  with HL7's adjustments for the fhir-type, regex, normative-version and
  capabilitystatement-expectation/-prohibited extensions. The error is
  HL7's Extension_EXTP_Context_Wrong ("The extension {0} is not allowed to
  be used at this point (this element is {2}; allowed for this version =
  {1})"), or the _EXTM_ form for a modifier; extensions on Resource.id are
  FHIR_RESOURCE_ID_CANT_BE_EXTENDED. Not yet checked: fhirpath contexts
  (taken as met) and contextInvariant.
- The `_name` part of a FHIRPath system-typed element (Resource.id,
  Element.id, Extension.url) is walked as the FHIR type its
  structuredefinition-fhir-type extension names; its extensions were not
  checked at all.
- Over the 3,022 R4B core examples with hl7.fhir.uv.extensions.r4#5.4.1
  loaded (as HL7's validator loads it), against 0.13.9: 8 examples gain
  context errors, 17 in all, and HL7's validator 7.0.2 gives the same
  ones (checked on codesystem-dicom-dcim, plandefinition-example and
  plandefinition-opioidcds-04): valueset-concept-comments on
  CodeSystem.concept, cqf-strengthOfRecommendation and
  cqf-qualityOfEvidence on RelatedArtifact.document. Nothing else changed.

## [0.13.9]

- A bound value set's filters, imports and excludes are applied, after
  HL7's ValueSetValidator.inComponent (hapifhir/org.hl7.fhir.core
  89a4df6d). Before, a filtered include took every code of its system,
  imported value sets were joined instead of intersected, and excludes
  were ignored, so a binding accepted codes outside its value set. A
  filter that cannot be evaluated, or a code system that cannot be
  listed, still gives "cannot be validated", never "not valid".
- An imported value set that cannot be found is named in the warning
  (HL7 UNABLE_TO_RESOLVE_VALUE_SET_: "A definition for the value Set
  '{0}' could not be found"); before, its codes were "not valid".
- Over the 3,022 R4B core examples with hl7.terminology.r4b#6.0.2 also
  loaded, warnings included, against 0.13.8: no error changed; 5 false
  warnings went (security labels N and V reported as not in
  security-labels, whose import v3-ConfidentialityClassification that
  package lacks; now that is said instead, 5 warnings); 1 warning came:
  consent-example-Emergency's category EMRGONLY, which is under
  _ActConsentDirective, not _ActConsentType, in that package's v3-ActCode,
  so not in consent-category. Errors alone, without the terminology
  package, were unchanged (2,526 clean, 496 with errors).
- `tool/validate_examples.dart` lists warnings too when
  VALIDATE_WARNINGS=1.
- Requires fhir_path ^0.15.9 (parent property found by its uri).

## [0.13.8]

- One FHIRPath engine per validation, not one per constraint, as HL7's
  InstanceValidator holds one `fpe` made in its constructor
  (hapifhir/org.hl7.fhir.core 89a4df6d). Each constraint built a new
  FHIRPath context before, which reread the StructureDefinitions. On 60
  R4B examples the run took 45.1 and 44.7 s before, 18.0 and 18.0 s
  after, with byte-identical output; over all 3,022 R4B core examples no
  error was added or removed (2,526 clean, 496 with errors).
- Requires fhir_path ^0.15.8: 0.15.7 keeps its list of StructureDefinitions,
  and 0.15.8 applies value set filters to `memberOf` (the same 3,022
  examples gave the same results on 0.15.7 and 0.15.8).

## [0.13.7]

- A primitive's value and its `_name` part are checked as one element,
  as HL7's JsonParser joins them and InstanceValidator runs
  checkInvariants on every element it walks (hapifhir/org.hl7.fhir.core
  89a4df6d): ele-1 now fails on `_birthDate: {"id": "x"}` and holds on a
  value given only by extensions. In a list (`given: ["a", null]`,
  `_given: [null, {...}]`) the two arrays line up by position; the null
  placeholder no longer gives "Unable to determine context type". With
  fhir_r4/r5/r6 before 0.15.2, ele-1 fails falsely on an extension-only
  value, as those models' primitives listed no children.
- Run over all 3,022 R4B core examples, with fhir_r4 0.15.2 both before
  and after: 2,526 clean, 496 with errors, none thrown, in both runs; no
  error added or removed. fhir_r4 0.15.2 alone (0.13.6 on 0.15.1 against
  0.13.6 on 0.15.2) changed nothing either.

## [0.13.6]

- A required slice of an element that has no value at all is reported, as
  HL7's checkCardinalities counts every child definition, slices included,
  whether anything matched it or not (InstanceValidator 89a4df6d): an
  Observation claiming vitalsigns with no category now gets VSCat's
  "a matching slice is required" as well as category's minimum.
- A primitive given only by its `_name` part (an extension, no value) is in
  the slice its type puts it in, as HL7's JsonParser joins `name` and
  `_name` into one element: `_effectiveDateTime` with a data-absent-reason
  is in devicemetricobservation's effectiveDateTime slice.
- A slice discriminator through `resolve()` whose slice has a required
  binding (lipidprofile's LDL result) no longer fails with "Slicing cannot
  be evaluated: ... 'JsonNode' is not a subtype of type 'FhirBase'":
  fhir_path 0.15.6 reads a value set loaded as plain JSON. Needs fhir_path
  ^0.15.6.
- Run over all 3,022 R4B core examples, before and after each change (the
  slice fixes alone, then with fhir_path 0.15.6): 2,526 clean, 496 with
  errors, none thrown, in every run; no message added or removed. No core
  example claims lipidprofile, and those claiming vitalsigns or
  devicemetricobservation carry what the new checks look for; the new tests
  in test/slicing_test.dart cover the three cases.

## [0.13.5]

A resource is now checked against the profiles it claims in `meta.profile`,
and a profile's slices are checked, as HL7's InstanceValidator checks them
(hapifhir/org.hl7.fhir.core 89a4df6d: the meta.profile loop, assignChildren,
matchSlice, sliceMatches, checkCardinalities), in its words
(Messages.properties, same commit).
- A profile that cannot be found is a warning ("Profile reference '...' has
  not been checked because it could not be found"); one equal to the
  resource's own type is skipped.
- Each value of a sliced element is matched to its slices by HL7's
  discriminator expressions (value, pattern, exists, type, profile,
  position; `slicing.dart`, new). A value in no slice is information when
  the slicing is open and an error when it is closed; a value in two slices
  is an error; a value out of order in ordered slicing is an error.
- Each slice's min and max are checked, with HL7's messages for a required
  slice, an extension slice and a base profile's LOINC code.
- A value in a slice is checked against that slice's own definitions: its
  children, fixed values, bindings and invariants.

Measured on all 3,022 R4B examples against hl7.fhir.r4b.core#4.3.0, compared
with 0.13.4 by `tool/compare_examples.py`: no message removed, none threw;
189 messages added, all from shareable profiles the examples claim: 139
CodeSystems and 6 ValueSets have no publisher, 39 CodeSystems have no
description (both min 1 in shareablecodesystem and shareablevalueset), and
csd-1 is now reported once more on 2 CodeSystems, from the profile. The 12
examples that claim vitalsigns are in its slices. On US Core 3.1.0's 82
examples nothing changed.

Not checked yet: slices of a primitive list, a profile discriminator that
uses resolve(), ele-1 on a primitive given only by its `_name` part, value
set filters, an extension's context, maxLength, a complex fixed[x] or
pattern[x], and a type's profile (SimpleQuantity).

## [0.13.4]

The structure, cardinality, binding and extension checks are one walk over
the JSON, led by the definitions (`instance_walker.dart`, new), as HL7's
InstanceValidator walks it (hapifhir/org.hl7.fhir.core 89a4df6d). Measured
on all 3,022 R4B examples with `tool/validate_examples.dart` against
hl7.fhir.r4b.core#4.3.0, compared with the 0.13.3 baseline by
`tool/compare_examples.py`: examples with no error went from 511 to 2,687;
errors from 283,474 to 2,289; none threw, before or after. Every error left
was checked against the example files and is in them:
- 162 generated Questionnaires use the extension questionnaire-allowedResource,
  which no package defines, and 129 examples use HL7 build extensions
  (binding-definition, definition, summary) that HL7's validator does not
  list either; 15 examples use example.org extensions. Each is an error,
  as HL7 reports an unknown extension by default.
- que-2 on 129 Questionnaires that reuse a linkId; cmd-1 on 4 ConceptMaps;
  sdf-10 on 3 and sdf-4 on 4 StructureDefinitions; csd-1 on 2 CodeSystems;
  SearchParameter.base missing on 10; CodeSystem.status missing on 1.
With hl7.terminology.r4 and hl7.fhir.uv.extensions.r4#5.4.1 loaded too, as
HL7's ValidationEngine loads them for R4B, 2,679 have no error: 180 of the
generated Questionnaires give questionnaire-maxOccurs a value below 2, its
minValueInteger in 5.4.1.

Not checked yet: slices of a profile, ele-1 on a primitive given only by
its `_name` part, value set filters, an extension's context, maxLength,
and a complex fixed[x] or pattern[x].

- An element is found by its definition: by its exact name, or as a
  choice `name[x]` with the type's suffix, matched case-sensitively; an
  element by contentReference takes the definition it names. A name no
  definition has is reported as written, never guessed as a choice: tst-5
  read `response` as `responseCode`.
- A datatype's own backbone elements (`Timing.repeat`), a Bundle entry's
  resource and a contained resource are validated against their own
  definitions. They were reported as not found.
- The JSON shape is checked as HL7's JsonParser checks it, in its words:
  an array where one value is allowed, a single value where an array is
  required, an object where a primitive is, an empty array, an empty
  object. "Extension must be an ObjectNode" is now "This property must be
  an object, not a Primitive property".
- A primitive's `_name` partner, alone or beside a null, counts as the
  element, and its extensions are validated (`_valueCode` included).
- An extension not in the cache is an error, except the 42 build
  extensions HL7 lists (BuildExtensions) and the urls HL7 lets through by default (nema.org,
  `http://hl7.org/fhir/tools/StructureDefinition/`,
  structuredefinition-expression). A relative url is checked only inside
  a known extension.
- base64Binary and markdown skip the type's regex, as HL7 does. base64 is
  checked as HL7's Base64Util checks it; whitespace in it is a warning. A
  4.8 MB attachment overflowed the stack.
- A regex `\s` is Java's: space, tab, newline, vertical tab, form feed,
  return. A no-break space is not whitespace.
- A pattern on a primitive is its exact value, not a regex
  (ElementDefinition.pattern[x]).
- `%resource` and `%rootResource` follow HL7's ValidationContext: a Bundle
  entry's resource, a Parameters resource and an OperationOutcome are each
  both; a contained resource is `%resource` and its container
  `%rootResource`. sdf-8 and dom-3 failed inside Bundles.
- A code from a code system the cache cannot list is a warning that it
  could not be checked, not an invalid code.
- The JSON reader decodes escapes (RFC 8259 section 7): `\n` was read as
  the letter n, `\f` as f, `é` as u00e9.
- Element definitions with a slice name (`:` in the id) no longer replace
  the base element of the same path.
- Needs fhir_path 0.15.5: `hasValue()` on a complex element is false, so
  ele-1 fails on an element with only an id.
- Test changes: the structure test's `given` is now an array, because
  HumanName.given repeats and HL7's parser rejects a bare string; the
  extension test expects HL7's wording above; the binding test expects
  the binding message the walker gives.

## [0.13.3]

Whole resources validated against the published R4B definitions
(hl7.fhir.r4b.core#4.3.0), as a server validates them. Measured on all
3,022 R4B examples with `tool/validate_examples.dart`, before and after
(`tool/compare_examples.py`): examples that threw went from 1,593 to 0;
examples with no error from 28 to 511; no example with no error before has
one now. The only new findings on examples that did not throw before are
real: que-2 on 129 Questionnaires that use a linkId twice, and csd-1 on one
CodeSystem that uses a code twice (both checked against the files).
Still wrong, not fixed here: elements inside ElementDefinition and some
extensions are reported as not found, and codes from code systems the
cache cannot expand (currencies, mime types) are reported invalid.

- An element that occurs once and is its own section (`AuditEvent.source`,
  BackboneElement, max 1) is validated. It threw "Primitive element is not
  a Primitive or a List".
- A definition's elements are its snapshot, or its differential only when
  it has no snapshot. The differential was laid over the snapshot, and
  replaced the root element's constraints with its own few (on
  Observation, dom-2 to dom-6 were lost).
- A type's or resource's root element, which has no type (sdf-15), takes
  the type its path names, and an element defined by contentReference
  (`Questionnaire.item.item`) takes the type of the element it names. Both
  were reported as "Element type or path is missing", and their
  constraints never evaluated.
- Constraints are evaluated as HL7's validator evaluates them: the
  expressions it corrects (FHIRPathExpressionFixer, hapifhir/org.hl7.fhir.core
  f6d3c306, 39 rules) are corrected here too, generated by
  `tool/gen_expression_fixer.py`. ref-1 as published fails on a Reference
  with only an identifier; corrected it holds. The one-off that skipped
  ref-1 on Observation.subject is gone.
- Cardinality is checked in each occurrence of a section, not once per
  path anywhere in the resource: a required element missing from the
  second of two agents is reported. A choice of type (`value[x]`) is found
  inside a repeating section, and a primitive given only by its `_name`
  extension counts as present (json.html 2.6.2.3).
- A choice of type's constraints are evaluated as the one type its name
  gives. Built as each of its types in turn, every type but one failed.
- A resource's constraints see the same object as `%resource` and
  `%rootResource`. Built twice, dom-6 compared the two copies field by
  field, and fhir_r4 throws comparing a dateTime that has only an
  extension.
- `resourceType` is allowed only on a resource. A section with a property
  of that name (`ExampleScenario.instance`) was taken for a resource.
- `hasErrors` counts missing required elements. A resource missing
  `AuditEvent.recorded` had errors and `hasErrors` false.
- Tests run on fhir_r4_validation 0.15.0 (dev dependency).

## [0.13.2]

Checked against HL7's Java validator (hapifhir/org.hl7.fhir.core master
f6d3c306, InstanceValidator.java) and measured on all 3,022 R4B examples,
before and after: 24,907 constraint "violations" at information level and
their "Context is null" errors are gone (none had evaluated the
constraint); 165 examples that stopped on a missing value set now
validate; no example that validated before now stops; the one new finding
is cmd-1 on 7 ConceptMap targets that are narrower with no comment, which
the examples really do lack.

- A failed constraint is reported at its own severity: `error` as an
  error, `warning` as a warning, a best-practice constraint as a warning
  (HL7's default). It was information for every constraint. The message
  names the key. Needs fhir_path 0.15.3 (`ElementConstraint.severity`).
- A binding's value set is looked up only for an element the resource
  has. Not in the cache is a warning, "ValueSet '<url>' not found"; a
  CodeSystem's url in its place is an error. It threw for every binding in
  the profile, present or not (`resolveBoundValueSet`, new).
- A repeating element's constraints are evaluated item by item, and
  reported at the item. They were never evaluated.
- An element typed Element or BackboneElement (`DataRequirement.codeFilter`,
  `Questionnaire.item`) is evaluated over its JSON. Built as the base type
  it kept only id and extensions, so drq-1 failed on every codeFilter with
  a path. A contained resource is read as the resource it names.
- A primitive the model will not build (a narrative it refuses) is still
  checked by its constraints, over its JSON value: a `javascript:` link
  fails txt-1 as an error.
- `%resource` and `%rootResource` are set for constraints: the resource
  being validated, or the contained resource an element sits inside.
  que-1a (`%resource.status`) stopped the validation without them.
- A constraint the engine cannot evaluate is reported as an error naming
  it, not thrown.

## [0.13.1]

- A complex element's type is found from its type code. The nested lookups
  (validate_structure, validate_cardinality) asked the cache for the bare
  code, `HumanName`; a cache keyed by canonical URL holds it at
  `http://hl7.org/fhir/StructureDefinition/HumanName`, so every complex
  element was reported "No StructureDefinition or Profile found". All three
  type lookups now use fhir_path's `typeCodeCanonical` (needs fhir_path
  0.15.1). On HL7's 138 R4B examples of seven types this message went from
  128 of 192 errors (first 13 examples) to none.

## [0.13.0]

- One validation package for every FHIR version, revived from the 2024
  `fhir_validation` (which carried a copy per version over the old `fhir`
  package). The code is fhir_r4_validation 0.12.0's, which was identical in
  fhir_r5_validation and fhir_r6_validation but for names and one unguarded
  read; those three become bindings over this package.
- A binding supplies one `ValidationModel<R>` (fhir_node's `ResourceModel`
  plus the version's primitive-value rules, a typed FHIRPath context from a
  JSON value, and its fhir_path binding). Definitions are read by element
  name: `ElementNode` views an ElementDefinition (path, types, min/max,
  binding, pattern, min/max value, constraints, extension urls),
  `extractElements` takes any StructureDefinition node, `getValueSetCodes`
  any ValueSet or CodeSystem node, `validateQuestionnaireResponse` any
  QuestionnaireResponse node. `validateStructure`, `validateExtensions`
  and `validateInvariants` take the model; `ValidationResults` gives its
  OperationOutcome as JSON (`toOperationOutcomeJson`), a binding parses it.
- Three findings, each with a test that failed on the typed code:
  - `validateBindings` never checked a binding. It looked an element path's
    first segment (the resource type) up as a property of the root, found
    nothing, and stopped; and the value it would have found is a
    LiteralNode, which it did not handle. The type segment is skipped, a
    found literal is checked, and a repeating coded element is checked
    item by item. A required binding violation on a literal is now reported
    twice, once by the structure pass and once here, in different words.
  - A required element present as an empty object (`"name": {}`) counted
    as populated. R4B json.html: "objects are never empty".
  - `isValidPrimitive`, `fromType` and the resource type names come from
    the model, so the R5 copy's unguarded `questionnaire` read is gone.
- The 2,300-line copy of `grapheme_splitter` (Unicode 10.0.0 rules, one
  caller) is replaced by the Dart team's `characters` (Unicode 16.0.0).
- Known limit, as before: `validateBindings` reaches an element path only
  through objects and indexed segments; a binding under a repeating element
  (`Observation.category.coding.code`) is not walked.
- No dependency on any fhir_r* package. `ElementNode` is fhir_path
  0.15.0's, re-exported here.
