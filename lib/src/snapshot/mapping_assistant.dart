// A port of HL7's MappingAssistant (org.hl7.fhir.r5.conformance.profile,
// hapifhir/org.hl7.fhir.core 0d7ce714): merges a profile's mappings with
// its base's while its snapshot is generated. Merge mode is HL7's default,
// APPEND.
import 'package:fhir_validation/src/snapshot/ed.dart';

const _extSuppressed =
    'http://hl7.org/fhir/StructureDefinition/elementdefinition-suppress';

/// HL7's MappingAssistant.
/// HL7's UserDataNames.mappings_inherited: set on a profile's own mapping
/// declarations when its snapshot is generated. It stays on the object, and
/// HL7 copies user data while generating (Base.setCopyUserData(true) in
/// generateSnapshot), so a profile built on this one inherits the mark with
/// the copied declaration and keeps it even when no element uses it.
final Expando<bool> _mappingsInherited = Expando('mappings_inherited');

class MappingAssistant {
  /// The mapping merger for generating [derived]'s snapshot from [base].
  MappingAssistant(
    Json base,
    this._derived,
    this._version,
    List<String>? suppressedMappings,
  ) : _suppressedMappings = suppressedMappings ?? [] {
    for (final m in listOf(_derived, 'mapping')) {
      _masterList.add(m);
      if (!_isSuppressed(m)) _mappingsInherited[m] = true;
    }
    for (final m in listOf(base, 'mapping')) {
      if (_notExcluded(m)) {
        final md = _findMatchInDerived(m);
        if (md == null) {
          final identity = m['identity'] as String?;
          if (_nameExists(identity)) {
            var i = 1;
            var n = '$identity$i';
            while (_nameExists(n)) {
              i++;
              n = '$identity$i';
            }
            _renames[identity!] = n;
            _masterList.add(_copy(m)..['identity'] = n);
          } else {
            _masterList.add(_copy(m));
          }
        } else {
          for (final f in const ['name', 'uri', 'comment']) {
            if (md[f] == null && m[f] != null) md[f] = m[f];
          }
          if (m['identity'] != null && m['identity'] != md['identity']) {
            _renames[m['identity'] as String] = md['identity'] as String;
          }
        }
      }
    }
  }

  final Json _derived;
  final String _version;
  final List<String> _suppressedMappings;
  final List<Json> _masterList = [];
  final Map<String, String> _renames = {};

  /// HL7's copy() with user data copied, as during generation.
  static Json _copy(Json m) {
    final c = deepCopy(m);
    if (_mappingsInherited[m] == true) _mappingsInherited[c] = true;
    return c;
  }

  bool _notExcluded(Json m) =>
      m['uri'] == null || !_suppressedMappings.contains(m['uri']);

  bool _nameExists(String? n) =>
      n != null && _masterList.any((md) => n == md['identity']);

  Json? _findMatchInDerived(Json m) {
    for (final md in listOf(_derived, 'mapping')) {
      if (md['uri'] != null && m['uri'] != null && md['uri'] == m['uri']) {
        return md;
      }
      if (md['identity'] != null &&
          m['identity'] != null &&
          md['identity'] == m['identity']) {
        if (md['name'] == null ||
            m['name'] == null ||
            md['name'] == m['name']) {
          return md;
        }
      }
    }
    return null;
  }

  /// HL7's update: the profile keeps the mappings its snapshot uses.
  void update() {
    final usedList = <Json>{};
    final snapshot = (_derived['snapshot'] as Json?)?['element'];
    for (final ed in snapshot is List ? snapshot.cast<Json>() : <Json>[]) {
      for (final m in listOf(ed, 'mapping')) {
        final def = _findDefinition(m['identity'] as String?);
        if (def != null && _notExcluded(def)) usedList.add(def);
      }
    }
    final list = [
      for (final t in _masterList)
        if (usedList.any((u) => identical(u, t)) ||
            _mappingsInherited[t] == true)
          t,
    ];
    if (list.isEmpty) {
      _derived.remove('mapping');
    } else {
      _derived['mapping'] = list;
    }
  }

  /// HL7's merge(base, derived), called with the differential element as
  /// [base] and the snapshot element as [derived].
  void merge(Json base, Json derived) {
    final suppressed = [
      for (final m in listOf(base, 'mapping'))
        if (_isSuppressed(m)) m,
    ];
    final list = <Json>[];
    _addMappings(list, listOf(base, 'mapping'), _renames);
    if (listOf(derived, 'mapping').isNotEmpty) {
      _addMappings(
        list,
        suppressed.isEmpty
            ? listOf(derived, 'mapping')
            : _removeSuppressed(listOf(derived, 'mapping'), suppressed),
        null,
      );
    }
    if (list.isEmpty) {
      derived.remove('mapping');
    } else {
      derived['mapping'] = list;
    }
    for (final m in listOf(base, 'mapping')) {
      if (m['map'] is String) m['map'] = (m['map'] as String).trim();
    }
  }

  List<Json> _removeSuppressed(List<Json> inherited, List<Json> suppressed) {
    final res = <Json>[];
    for (final m in inherited) {
      Json? r = m;
      for (final s in suppressed) {
        if (r != null &&
            s['map'] != null &&
            r['map'] != null &&
            s['identity'] == (_renames[r['identity']] ?? r['identity'])) {
          final sm = (s['map'] as String).trim();
          if (sm == (r['map'] as String).trim()) {
            r = null;
          } else {
            final parts = csvSplit(r['map'] as String);
            if (parts.length > 1 && parts.contains(sm)) {
              r = deepCopy(r)
                ..['map'] = [
                  for (final p in parts)
                    if (p != sm) p,
                ].join(',');
            }
          }
        }
      }
      if (r != null) res.add(r);
    }
    return res;
  }

  void _addMappings(
    List<Json> destination,
    List<Json> source,
    Map<String, String>? renames2,
  ) {
    for (final s in source) {
      if (_isSuppressed(s)) continue;
      var name = s['identity'] as String?;
      if (_isSuppressedName(name)) continue;
      if (renames2 != null && renames2.containsKey(name)) {
        name = renames2[name];
      }
      var found = false;
      for (final d in destination) {
        if (_compareMaps(name, s, d)) {
          found = true;
          break;
        }
      }
      if (!found) {
        // HL7 sets the identity on the source element itself
        s['identity'] = name;
        destination.add(s);
      }
    }
  }

  bool _isSuppressedName(String? name) {
    final m = _findDefinition(name);
    return m != null && _isSuppressed(m);
  }

  bool _isSuppressed(
    Json s,
  ) => (s['extension'] as List<dynamic>? ?? const []).any(
    (x) => x is Json && x['url'] == _extSuppressed && x['valueBoolean'] == true,
  );

  Json? _findDefinition(String? name) {
    for (final t in _masterList) {
      if (name != null && name == t['identity']) return t;
    }
    return null;
  }

  bool _isR5Plus() {
    final parts = _version.split('.');
    final major = int.tryParse(parts[0]) ?? 0;
    return major >= 5;
  }

  bool _compareMaps(String? name, Json s, Json d) {
    if (d['identity'] == name && d['map'] == s['map']) return true;
    if (_isR5Plus() && d['identity'] == name) {
      // APPEND
      final dm = d['map'] as String?;
      if (dm == null || !dm.split(',').contains(s['map'])) {
        d['map'] = _mergeMaps(dm, s['map'] as String?);
      }
      return true;
    }
    return false;
  }

  String _mergeMaps(String? map, String? map2) {
    final csv1 = csvSplit(map ?? '');
    final csv2 = csvSplit(map2 ?? '');
    return [
      ...csv1,
      for (final s in csv2)
        if (!csv1.contains(s)) s,
    ].join(',');
  }
}

/// HL7's CSVReader.splitString: the first line, split on commas outside
/// double quotes, each cell trimmed.
List<String> csvSplit(String text) {
  final res = <String>[];
  final b = StringBuffer();
  var inQuote = false;
  var i = 0;
  while (i < text.length) {
    final c = text[i];
    if (!inQuote && (c == '\r' || c == '\n')) break;
    i++;
    if (c == '"') {
      if (i < text.length && text[i] == '"') {
        b.write(c);
        i++;
      } else {
        inQuote = !inQuote;
      }
    } else if (!inQuote && c == ',') {
      res.add(b.toString().trim());
      b.clear();
    } else {
      b.write(c);
    }
  }
  res.add(b.toString().trim());
  return res;
}
