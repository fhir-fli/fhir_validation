// Helpers over a StructureDefinition element (ElementDefinition) held as a
// JSON map, for snapshot generation. They read and write the JSON the
// way HL7's ElementDefinition accessors do (org.hl7.fhir.r5.model,
// hapifhir/org.hl7.fhir.core 0d7ce714).

/// A JSON object.
typedef Json = Map<String, dynamic>;

/// A deep copy of [value]: maps and lists copied, everything else shared.
T deepCopy<T>(T value) {
  final Object? v = value;
  if (v is Map) {
    return <String, dynamic>{
          for (final e in v.entries)
            e.key as String: deepCopy<Object?>(e.value),
        }
        as T;
  }
  // a typed list of elements stays one, so the copy can stand where the
  // original did
  if (v is List<Json>) return <Json>[for (final x in v) deepCopy(x)] as T;
  if (v is List) return [for (final x in v) deepCopy<Object?>(x)] as T;
  return value;
}

/// Whether two JSON values are equal, member by member.
bool deepEquals(Object? a, Object? b) {
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (!b.containsKey(e.key) || !deepEquals(e.value, b[e.key])) {
        return false;
      }
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// ElementDefinition accessors.
extension Ed on Json {
  String get path => this['path'] as String? ?? '';
  set path(String v) => this['path'] = v;

  String? get id => this['id'] as String?;
  set id(String? v) => v == null ? remove('id') : this['id'] = v;
  bool get hasId => id != null && id!.isNotEmpty;

  String? get sliceName => this['sliceName'] as String?;
  set sliceName(String? v) =>
      v == null ? remove('sliceName') : this['sliceName'] = v;
  bool get hasSliceName => sliceName != null && sliceName!.isNotEmpty;

  Json? get slicing => this['slicing'] as Json?;
  set slicing(Json? v) => v == null ? remove('slicing') : this['slicing'] = v;
  bool get hasSlicing => slicing != null;

  int? get minOrNull => switch (this['min']) {
    final int i => i,
    final String s => int.tryParse(s),
    _ => null,
  };
  int get min => minOrNull ?? 0;
  set min(int v) => this['min'] = v;
  bool get hasMin => this['min'] != null;

  // HL7's JSON parser reads a primitive written as a JSON number by its
  // text, so `"max": 0` (as in the validator suite's opdef-out-profile.json)
  // is "0"
  String? get max => switch (this['max']) {
    null => null,
    final String v => v,
    final Object v => '$v',
  };
  set max(String? v) => v == null ? remove('max') : this['max'] = v;
  bool get hasMax => max != null;

  /// HL7's getMaxAsInt: `*` is the largest int, a missing max is -1.
  int get maxAsInt => switch (max) {
    null => -1,
    '*' => 0x7fffffff,
    final String m => int.tryParse(m) ?? -1,
  };

  String? get contentReference => this['contentReference'] as String?;
  bool get hasContentReference => contentReference != null;

  List<Json> get types => [
    for (final t in this['type'] as List<dynamic>? ?? const []) t as Json,
  ];
  bool get hasType => types.isNotEmpty;
  set types(List<Json> v) => v.isEmpty ? remove('type') : this['type'] = v;

  /// The element's type list, created if absent, for adding to.
  List<dynamic> get typeList => (this['type'] ??= <dynamic>[]) as List<dynamic>;

  Json? get base => this['base'] as Json?;
  bool get hasBase => base != null;

  /// Whether the element has a fixed[x] or pattern[x].
  bool get hasFixed => keys.any((k) => k.startsWith('fixed'));
  bool get hasPattern => keys.any((k) => k.startsWith('pattern'));

  /// HL7's typeSummary: the working codes of the types that have a code,
  /// comma separated.
  String get typeSummary => [
    for (final t in types)
      if (t.code.isNotEmpty) t.workingCode,
  ].join(', ');

  /// Whether max is 0 (ElementDefinition.prohibited).
  bool get prohibited => max == '0';
}

/// ElementDefinition.type accessors.
extension TypeRef on Json {
  String get code => this['code'] as String? ?? '';

  /// HL7's getWorkingCode (ElementDefinition.TypeRefComponent): the type
  /// a structuredefinition-fhir-type extension on the type names, else the
  /// type an R2/R3 structuredefinition-xml-type extension on the code
  /// stands for, else the code.
  String get workingCode {
    const fhirType =
        'http://hl7.org/fhir/StructureDefinition/structuredefinition-fhir-type';
    const xmlType =
        'http://hl7.org/fhir/StructureDefinition/structuredefinition-xml-type';
    final ft = _extensionString(this, fhirType);
    if (ft != null) return ft;
    final ce = this['_code'];
    if (ce is Json) {
      final s = _extensionString(ce, xmlType);
      if (s != null) {
        final l = s.toLowerCase();
        if (l == 'xsd:gyear or xsd:gyearmonth or xsd:date or xsd:datetime') {
          return 'dateTime';
        }
        if (l == 'xsd:gyear or xsd:gyearmonth or xsd:date') return 'date';
        if (l == 'xsd:datetime') return 'instant';
        if (s == 'xsd:token') return 'code';
        if (s == 'xsd:boolean') return 'boolean';
        if (s == 'xsd:string') return 'string';
        if (s == 'xsd:time') return 'time';
        if (s == 'xsd:int') return 'integer';
        if (s == 'xsd:decimal OR xsd:double') return 'decimal';
        if (l == 'xsd:decimal') return 'decimal';
        if (l == 'xsd:base64binary') return 'base64Binary';
        if (l == 'xsd:positiveinteger') return 'positiveInt';
        if (l == 'xsd:nonnegativeinteger') return 'unsignedInt';
        if (l == 'xsd:anyuri') return 'uri';
        if (l == 'xhtml:div') return 'xhtml';
        throw StateError("Unknown xml type '$s'");
      }
    }
    return code;
  }

  List<String> get profiles => [
    for (final p in this['profile'] as List<dynamic>? ?? const []) p as String,
  ];
  bool get hasProfile => profiles.isNotEmpty;

  List<String> get targetProfiles => [
    for (final p in this['targetProfile'] as List<dynamic>? ?? const [])
      p as String,
  ];
}

/// The last part of a dotted path or id.
String tail(String path) =>
    path.contains('.') ? path.substring(path.lastIndexOf('.') + 1) : path;

/// HL7's Utilities.capitalize.
String capitalize(String s) =>
    s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

/// HL7's Utilities.uncapitalize.
String uncapitalize(String s) =>
    s.isEmpty ? s : s[0].toLowerCase() + s.substring(1);

/// Whether [e] has the primitive [name]: a value, or an element (`_name`)
/// with an id or extensions (HL7's hasXElement).
bool hasPrim(Json e, String name) => e[name] != null || e['_$name'] != null;

/// Whether [a] and [b] have the same primitive [name], value and element
/// both (HL7's Base.compareDeep on the primitive).
bool samePrim(Json a, Json b, String name) =>
    hasPrim(b, name) &&
    deepEquals(a[name], b[name]) &&
    deepEquals(a['_$name'], b['_$name']);

/// Removes the primitive [name], value and element.
void removePrim(Json e, String name) =>
    e
      ..remove(name)
      ..remove('_$name');

/// Sets the primitive [name] on [dest] to a copy of [src]'s.
void copyPrim(Json dest, Json src, String name) {
  removePrim(dest, name);
  if (src[name] != null) dest[name] = deepCopy(src[name]);
  if (src['_$name'] != null) dest['_$name'] = deepCopy(src['_$name']);
}

/// The key of the choice element [prefix] (`fixed`, `pattern`,
/// `minValue`…) on [e], or null.
String? choiceKey(Json e, String prefix) {
  for (final k in e.keys) {
    if (k.length > prefix.length &&
        k.startsWith(prefix) &&
        k.codeUnitAt(prefix.length) >= 0x41 &&
        k.codeUnitAt(prefix.length) <= 0x5A) {
      return k;
    }
  }
  return null;
}

/// Removes the choice element [prefix], value and element.
void removeChoice(Json e, String prefix) {
  final k = choiceKey(e, prefix);
  if (k != null) removePrim(e, k);
}

/// Sets the choice element [prefix] on [dest] to a copy of [src]'s.
void copyChoice(Json dest, Json src, String prefix) {
  removeChoice(dest, prefix);
  final k = choiceKey(src, prefix);
  if (k != null) copyPrim(dest, src, k);
}

/// Whether [a]'s and [b]'s choice element [prefix] are the same: type,
/// value and element.
bool sameChoice(Json a, Json b, String prefix) {
  final ka = choiceKey(a, prefix);
  final kb = choiceKey(b, prefix);
  if (ka == null || kb == null) return ka == kb;
  return ka == kb && samePrim(a, b, ka);
}

/// The objects in the list [name] of [e].
List<Json> listOf(Json e, String name) => [
  for (final x in e[name] as List<dynamic>? ?? const []) x as Json,
];

/// The list [name] of [e], created if absent, for adding to.
List<dynamic> listFor(Json e, String name) =>
    (e[name] ??= <dynamic>[]) as List<dynamic>;

/// Removes the list [name] from [e] when it is empty.
void dropEmpty(Json e, String name) {
  final l = e[name];
  if (l is List && l.isEmpty) e.remove(name);
  if (l is Map && l.isEmpty) e.remove(name);
}

/// The extensions on [e].
List<Json> extensionsOf(Json e) => listOf(e, 'extension');

/// Whether [e] has an extension [url].
bool hasExtension(Json e, String url) =>
    extensionsOf(e).any((x) => x['url'] == url);

/// The first extension [url] on [e].
Json? extensionByUrl(Json e, String url) {
  for (final x in extensionsOf(e)) {
    if (x['url'] == url) return x;
  }
  return null;
}

/// Adds an extension [url] with [value] (`{'valueCode': …}`) to [e].
void addExtension(Json e, String url, Json value) =>
    listFor(e, 'extension').add(<String, dynamic>{'url': url, ...value});

/// Removes the extensions on [e] that [test] picks.
void removeExtensions(Json e, bool Function(Json ext) test) {
  final l = e['extension'];
  if (l is List) {
    l.removeWhere((x) => x is Json && test(x));
    dropEmpty(e, 'extension');
  }
}

/// The primitive value of extension [ext], as a string.
String? extensionValue(Json? ext) {
  if (ext == null) return null;
  for (final k in ext.keys) {
    if (k.startsWith('value')) return ext[k]?.toString();
  }
  return null;
}

/// The element (`_profile[i]`) of the [i]th profile of type [tr].
Json? profileElement(Json tr, int i) {
  final ul = tr['_profile'];
  if (ul is! List || i >= ul.length) return null;
  return ul[i] as Json?;
}

/// The value of extension [url] on the [i]th profile of type [tr].
String? profileExtension(Json tr, int i, String url) {
  final pe = profileElement(tr, i);
  return pe == null ? null : extensionValue(extensionByUrl(pe, url));
}

/// Adds extension [url] with [value] to the [i]th profile of type [tr].
void addProfileExtension(Json tr, int i, String url, Json value) {
  final n = tr.profiles.length;
  final ul = (tr['_profile'] ??= <dynamic>[]) as List<dynamic>;
  while (ul.length < n) {
    ul.add(null);
  }
  final pe = (ul[i] ??= <String, dynamic>{}) as Json;
  addExtension(pe, url, value);
}

/// HL7's getExtensionString: the primitive value of the one extension
/// with [url] on [e], or null.
String? _extensionString(Json e, String url) {
  for (final x in e['extension'] as List<dynamic>? ?? const []) {
    if (x is Json && x['url'] == url) {
      for (final k in x.keys) {
        if (k.startsWith('value')) {
          final v = x[k];
          if (v is Map || v is List) {
            throw StateError(
              "Extension '$url' could not be converted to a string",
            );
          }
          return v?.toString();
        }
      }
      return null;
    }
  }
  return null;
}

/// HL7's TypeRefComponent.toString, as messages print a type: the code,
/// then `{profile|...}`, then `(targetProfile|...)`.
String typeRefString(Json tr) {
  final b = StringBuffer('${tr['code']}');
  final p = tr['profile'];
  if (p is List && p.isNotEmpty) b.write('{${p.join('|')}}');
  final t = tr['targetProfile'];
  if (t is List && t.isNotEmpty) b.write('(${t.join('|')})');
  return b.toString();
}

/// HL7's ElementDefinition.toString, as messages print an element: the id,
/// else path:sliceName, else the path.
String edString(Json e) =>
    e.hasId
        ? e.id!
        : e.sliceName != null
        ? '${e.path}:${e.sliceName}'
        : e.path;
