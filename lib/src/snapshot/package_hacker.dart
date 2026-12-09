// A port of HL7's PackageHackerR5 (org.hl7.fhir.r5.utils,
// hapifhir/org.hl7.fhir.core 0d7ce714): fixes HL7 applies to every
// resource it loads from a package, for problems in published packages
// that cannot practically be fixed in the packages themselves. A snapshot
// generated over definitions without these fixes differs from HL7's (the
// SimpleQuantity fix adds sqty-1 to 30-odd elements of the R5 core).
// fixBindingDescriptions (rendering only) is not ported.
import 'package:fhir_validation/src/snapshot/ed.dart';

const _simpleQuantity =
    'http://hl7.org/fhir/StructureDefinition/SimpleQuantity';
const _extTypeProfileConstraints =
    'http://hl7.org/fhir/tools/StructureDefinition/type-profile-constraints';
const _extFhirType =
    'http://hl7.org/fhir/StructureDefinition/structuredefinition-fhir-type';
const _extBindingDefinition =
    'http://hl7.org/fhir/tools/StructureDefinition/binding-definition';
const _fhirPathString = 'http://hl7.org/fhirpath/System.String';

List<Json> _elements(Json sd, String part) {
  final p = sd[part];
  if (p is! Json) return const [];
  final e = p['element'];
  return e is List ? e.whereType<Json>().toList() : const [];
}

/// HL7's fixPackageResource: [fixRegisteredResource], then
/// [fixLoadedResource], for [r] loaded from the package [packageId].
Json fixPackageResource(Json r, String packageId) {
  fixRegisteredResource(r, packageId);
  return fixLoadedResource(r);
}

/// HL7's fixRegisteredResource.
void fixRegisteredResource(Json r, String packageId) {
  final url = r['url'] as String?;
  final version = r['version'] as String?;
  final type = r['resourceType'] as String?;
  const v2 = {
    'http://terminology.hl7.org/CodeSystem/v2-0391|2.6': '2.6',
    'http://terminology.hl7.org/CodeSystem/v2-0391|2.4': '2.4',
    'http://terminology.hl7.org/CodeSystem/v2-0360|2.7': '2.7',
    'http://terminology.hl7.org/CodeSystem/v2-0006|2.1': '2.1',
    'http://terminology.hl7.org/CodeSystem/v2-0006|2.4': '2.4',
    'http://terminology.hl7.org/CodeSystem/v2-0360|2.3.1': '2.3.1',
  };
  // some published v2 code systems carry the version inside their url
  if (url != null && v2.containsKey(url)) {
    final v = v2[url]!;
    r
      ..['url'] = '${url.substring(0, url.indexOf('|'))}-$v'
      ..['version'] = v;
  }
  if (url == 'http://hl7.org/fhir/ValueSet/languages') {
    r['experimental'] = false;
  }
  if (url == 'http://hl7.org/fhir/StructureDefinition/iso21090-nullFlavor' &&
      version == '4.0.1') {
    for (final ed in [
      ..._elements(r, 'snapshot'),
      ..._elements(r, 'differential'),
    ]) {
      final b = ed['binding'];
      if (b is Json &&
          b['valueSet'] ==
              'http://terminology.hl7.org/ValueSet/v3-NullFlavor|4.0.1') {
        b['valueSet'] = 'http://terminology.hl7.org/ValueSet/v3-NullFlavor';
      }
    }
  }
  if (url == 'http://hl7.org/fhir/StructureDefinition/DeviceUseStatement' &&
      version == '4.0.1') {
    for (final ed in [
      ..._elements(r, 'snapshot'),
      ..._elements(r, 'differential'),
    ]) {
      final req = ed['requirements'];
      if (req is String) {
        ed['requirements'] = req.replaceAll(
          '[http://hl7.org/fhir/StructureDefinition/bodySite](null.html)',
          '[http://hl7.org/fhir/StructureDefinition/bodySite]'
              '(http://hl7.org/fhir/extension-bodysite.html)',
        );
      }
    }
  }
  if (url == 'http://hl7.org/fhir/StructureDefinition/ServiceRequest' &&
      version == '4.0.1') {
    const before =
        'Codes for tests or services that can be carried out by a designated '
        'individual, organization or healthcare service.  For laboratory, '
        'LOINC is  (preferred)[http://build.fhir.org/terminologies.html#'
        'preferred] and a valueset using LOINC Order codes is available '
        '[here](valueset-diagnostic-requests.html).';
    const after =
        'Codes for tests or services that can be carried out by a designated '
        'individual, organization or healthcare service.  For laboratory, '
        'LOINC is  (preferred)[http://build.fhir.org/terminologies.html#'
        'preferred].';
    for (final ed in [
      ..._elements(r, 'snapshot'),
      ..._elements(r, 'differential'),
    ]) {
      final b = ed['binding'];
      if (b is Json && b['description'] == before) b['description'] = after;
    }
  }
  if (url != null &&
      url.startsWith('http://hl7.org/fhir/StructureDefinition/') &&
      type == 'StructureDefinition' &&
      version == '4.0.1') {
    // the R4 profile wrongly applies this value set to all types
    const vitals = 'http://hl7.org/fhir/StructureDefinition/vitalsigns';
    if (r['type'] == 'Observation' &&
        (url == vitals || r['baseDefinition'] == vitals)) {
      for (final ed in [
        ..._elements(r, 'snapshot'),
        ..._elements(r, 'differential'),
      ]) {
        final b = ed['binding'];
        if (ed.path == 'Observation.component.value[x]' &&
            b is Json &&
            b['valueSet'] ==
                'http://hl7.org/fhir/ValueSet/ucum-vitals-common|4.0.1') {
          b['strength'] = 'extensible';
        }
      }
    }
  }
  // an r2b issue
  if (packageId == 'hl7.fhir.r2b.core' && type == 'StructureDefinition') {
    for (final ed in _elements(r, 'snapshot')) {
      if (ed.path == '${r['type']}.id') {
        final base = ed['base'];
        if (base is Json) {
          base['max'] = '1';
        } else {
          ed['base'] = <String, dynamic>{'max': '1'};
        }
      }
    }
  }
  // an r4 version of extension pack issue
  if (packageId == 'hl7.fhir.uv.extensions.r4' &&
      type == 'StructureDefinition') {
    const drop = {
      'integer64',
      'CodeableReference',
      'RatioRange',
      'Availability',
      'ExtendedContactDetail',
    };
    for (final ed in [
      ..._elements(r, 'snapshot'),
      ..._elements(r, 'differential'),
    ]) {
      final t = ed['type'];
      if (t is List) {
        t.removeWhere((tr) => tr is Json && drop.contains(tr['code']));
        if (t.isEmpty) ed.remove('type');
      }
    }
  }
  // quantity-confidenceInterval doesn't fix the url of its sub-extensions
  if (url ==
          'http://hl7.org/fhir/StructureDefinition/quantity-confidenceInterval' &&
      packageId.startsWith('hl7.fhir.uv.extensions')) {
    _fixSubExtensionUrl(r, 'confidence');
    _fixSubExtensionUrl(r, 'interval');
  }
  // pre-adopt FHIR-59812: textLink repeats on Narrative
  if (url == 'http://hl7.org/fhir/StructureDefinition/textLink' &&
      type == 'StructureDefinition') {
    final root = r['type'];
    for (final ed in [
      ..._elements(r, 'differential'),
      ..._elements(r, 'snapshot'),
    ]) {
      if (ed.path == root) ed['max'] = '*';
    }
  }
}

void _fixSubExtensionUrl(Json sd, String name) {
  final sliceId = 'Extension.extension:$name';
  final urlId = '$sliceId.url';
  final diffPart = sd['differential'];
  final diff =
      diffPart is Json && diffPart['element'] is List
          ? diffPart['element'] as List<dynamic>
          : null;
  if (diff != null) {
    var slice = -1;
    Json? url;
    for (var i = 0; i < diff.length; i++) {
      final e = diff[i];
      if (e is! Json) continue;
      if (e['id'] == sliceId) slice = i;
      if (e['id'] == urlId) url = e;
    }
    if (slice > -1) {
      if (url == null) {
        url = <String, dynamic>{'id': urlId, 'path': 'Extension.extension.url'};
        diff.insert(slice + 1, url);
      }
      if (choiceKey(url, 'fixed') == null) url['fixedUri'] = name;
    }
  }
  for (final ed in _elements(sd, 'snapshot')) {
    if (ed['id'] == urlId && choiceKey(ed, 'fixed') == null) {
      ed['fixedUri'] = name;
    }
  }
}

/// HL7's fixLoadedResource.
Json fixLoadedResource(Json r) {
  if (r['resourceType'] == 'StructureDefinition') {
    for (final ed in _elements(r, 'differential')) {
      _fixLoadedElement(ed);
    }
    for (final ed in _elements(r, 'snapshot')) {
      _fixLoadedElement(ed);
      _fixSimpleQuantity(ed);
    }
  }
  return r;
}

/// Snapshots generated before the root of a data type profile was merged
/// into the element that uses it lack sqty-1, the one constraint
/// SimpleQuantity's root adds over Quantity; HL7 adds it at load and marks
/// the profile fully merged.
void _fixSimpleQuantity(Json ed) {
  final types = ed['type'];
  if (types is! List || types.length != 1 || types[0] is! Json) return;
  final t = types[0] as Json;
  if (t['code'] != 'Quantity') return;
  final profiles = t['profile'];
  if (profiles is! List || profiles.length != 1) return;
  final url = profiles[0];
  if (url is! String ||
      !(url == _simpleQuantity || url.startsWith('$_simpleQuantity|'))) {
    return;
  }
  if (profileExtension(t, 0, _extTypeProfileConstraints) != null) return;
  final constraints = ed['constraint'];
  final found =
      constraints is List &&
      constraints.any((c) => c is Json && c['key'] == 'sqty-1');
  if (!found) {
    listFor(ed, 'constraint').add(<String, dynamic>{
      'key': 'sqty-1',
      'severity': 'error',
      'human': 'The comparator is not used on a SimpleQuantity',
      'expression': 'comparator.empty()',
      'source': _simpleQuantity,
    });
  }
  addProfileExtension(t, 0, _extTypeProfileConstraints, <String, dynamic>{
    'valueCode': 'full',
  });
}

void _fixLoadedElement(Json ed) {
  final d = ed['definition'];
  if (d is String) {
    ed['definition'] = d.replaceAll(
      'http://hl7.org/fhir/5.0.0-snapshot3/',
      'http://hl7.org/fhir/R5/',
    );
  }
  final b = ed['binding'];
  if (b is Json) {
    final ext = extensionByUrl(b, _extBindingDefinition);
    if (ext != null) {
      final k = ext.keys.where((k) => k.startsWith('value')).firstOrNull;
      if (k != null && k != 'valueMarkdown') {
        ext['valueMarkdown'] = ext.remove(k).toString();
      }
    }
  }
  _fixResourceIdType(ed);
}

/// Resource.id is an id, but R4 says its fhir-type is 'string'.
void _fixResourceIdType(Json ed) {
  final base = ed['base'];
  final types = ed['type'];
  if (base is Json &&
      base['path'] == 'Resource.id' &&
      types is List &&
      types.length == 1 &&
      types[0] is Json &&
      (types[0] as Json)['code'] == _fhirPathString) {
    final t = types[0] as Json;
    if (extensionValue(extensionByUrl(t, _extFhirType)) != 'id') {
      removeExtensions(t, (x) => x['url'] == _extFhirType);
      addExtension(t, _extFhirType, <String, dynamic>{'valueUrl': 'id'});
    }
  }
}
