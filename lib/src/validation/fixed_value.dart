import 'dart:convert';

import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_validation/fhir_validation.dart';

/// ElementDefinition.fixed[x] and pattern[x] checked against a value.
///
/// The rule is the specification's, read 2026-12-09 in
/// StructureDefinition-ElementDefinition.json (hl7.fhir.r4b.core#4.3.0):
/// fixed[x], "all values must be an exact match (case and accent
/// sensitive). Missing elements/attributes must also be missing"; pattern[x],
/// "any value in the pattern must be found in the instance. Other additional
/// values may be found too", where "each element provided in the pattern[x]
/// array must (recursively) match at least one element from the instance
/// array". It is applied to every element of the value, whatever its type,
/// and to a primitive's id and extensions, which JSON gives in its `_name`
/// partner.
///
/// The messages are HL7's (InstanceValidator.checkFixedValue,
/// hapifhir/org.hl7.fhir.core 89a4df6d; Messages.properties, same commit).
/// HL7 compares a fixed list of parts for 15 types, so where it reaches less
/// than the rule, this reports more:
/// - Parts HL7 leaves out are compared (Address.type, district and period;
///   ContactPoint.rank; Attachment.creation; Timing.code; R5 SampledData),
///   and the types it has no case for (Timing.repeat, Money, Annotation),
///   where HL7 says "Unhandled fixed value type".
/// - A pattern's repeating parts (HumanName.given, Timing.event, its
///   extensions) are each found among the instance's, as for coding; HL7
///   wants the same count and order there.
/// - HumanName's parts are counted apart. HL7 gathers them into one list
///   it never clears; on validator_cli 7.0.2, a name equal to a fixed
///   `{family: Ng, given: [Ana]}` gives "Expected 1 but found 2 given
///   elements" (output read 2026-12-09, tool/hl7_cases).
/// - Address.postalCode is read from `postalCode`; HL7 reads `zip`, which
///   no Address has.
/// - A pattern's Address.line that is not found is reported; HL7 writes it
///   to a list it drops.
/// - A fixed extension's value is compared with the instance extension's
///   own value[x]; HL7 looks for it under a nested `extension`.
/// - A message names the element that holds the fixed value
///   (`url#Observation.referenceRange.high`); for a complex type HL7 names
///   its parent there.
/// - A pattern item not found lists its issues as `path: message`; HL7
///   prints its Java message objects.
/// - A fixed decimal held as a JSON number (a [JsonNode] over `jsonDecode`)
///   has lost its written text (`1.50` reads back `1.5`), so it matches the
///   same number; given as text, as HL7 does, it must match the text.
class FixedValues {
  /// Reports each error to [report]. [repeating] names the repeating
  /// elements of typed fixed values (`CodeableConcept.coding`), which a
  /// typed value does not show (a list of one reads like a single value).
  FixedValues(this.report, {this.repeating = const {}});

  /// Where an error goes: the node it is on, and its message.
  final void Function(Node node, String message) report;

  /// `Type.element` for each element that repeats.
  final Set<String> repeating;

  /// Checks [value] (absent when null) against [fixed], under [parent].
  /// For a primitive, [partner] and [fixedPartner] are the `_name` objects
  /// that carry its id and extensions. [fixedSource] is the profile's url
  /// and [context] the url and element id (`url#Observation.code`).
  bool check(
    Node? value,
    FhirNode? fixed, {
    required String fixedSource,
    required String propName,
    required bool pattern,
    required String context,
    Node? parent,
    Node? partner,
    FhirNode? fixedPartner,
  }) {
    final hasValue =
        !(value == null || (value is LiteralNode && value.value == null));
    // A JSON null with no partner is no value: the structure check reports
    // it, and here it is absent.
    final focus = hasValue ? value : partner;
    final fixedEmpty = _isEmpty(fixed) && _isEmpty(fixedPartner);
    if (fixedEmpty && focus == null) return true;
    if (fixedEmpty) {
      if (pattern) return true;
      // Profile_VAL_NotAllowed.
      report(
        focus!,
        'The element ${_name(focus)} is present in the instance but not '
        'allowed in the applicable fixed value specified in profile',
      );
      return false;
    }
    if (focus == null) {
      // Profile_VAL_MissingElement, at the path the element would have, on
      // its parent's line, as HL7 places it.
      report(
        parent == null
            ? _nowhere
            : (Node('Missing', loc: parent.loc)
              ..path = '${parent.path}.$propName'),
        "Missing element '$propName' - required by fixed value assigned in "
        'profile $fixedSource',
      );
      return false;
    }
    final args = (fixedSource, pattern, context);
    if (fixed == null || fixed.isPrimitive) {
      var ok = true;
      final expected = fixed?.primitiveValue;
      final actual = hasValue ? _primitiveOf(value) : null;
      if (!_same(fixed, expected, actual)) {
        // _DT_Fixed_Wrong.
        report(
          focus,
          "Value is '$actual' but is fixed to '$expected' in the profile "
          '$context',
        );
        ok = false;
      }
      // The id and extensions: from the `_name` partners, and for a typed
      // fixed value from the primitive itself.
      final typed = fixed != null && fixed is! JsonNode ? fixed : null;
      ok =
          _parts(
            partner is ObjectNode ? partner : null,
            [if (fixedPartner != null) fixedPartner, if (typed != null) typed],
            const ['id'],
            focus,
            args,
          ) &&
          ok;
      return _extensions(
            focus,
            partner is ObjectNode ? _children(partner, 'extension') : const [],
            [
              ...?fixedPartner?.getChildrenByName('extension'),
              ...?typed?.getChildrenByName('extension'),
            ],
            args,
          ) &&
          ok;
    }
    if (focus is! ObjectNode) {
      // A primitive where the fixed value is complex (a choice whose type
      // list allows both): HL7 compares part by part and finds each fixed
      // part missing.
      return _parts(null, [fixed], _presentNames(fixed), focus, args);
    }
    final ok = _parts(focus, [fixed], _presentNames(fixed), focus, args);
    return _extensions(
          focus,
          _children(focus, 'extension'),
          fixed.getChildrenByName('extension'),
          args,
        ) &&
        ok;
  }

  /// The elements of [holder] against those of [fixeds] (one value, or a
  /// primitive's partner and the typed primitive), named [names]; for a
  /// fixed value, also every element [holder] has that they do not.
  bool _parts(
    ObjectNode? holder,
    List<FhirNode> fixeds,
    List<String> names,
    Node focus,
    (String, bool, String) args,
  ) {
    final (fixedSource, pattern, context) = args;
    var ok = true;
    final matched = <String>{};
    for (final name in names) {
      final values = [for (final f in fixeds) ...f.getChildrenByName(name)];
      final fixedPartners = [
        for (final f in fixeds)
          if (f is JsonNode) ...f.getChildrenByName('_$name'),
      ];
      // A part given by its `_name` partner alone stands as a value.
      final count =
          values.length > fixedPartners.length
              ? values.length
              : fixedPartners.length;
      if (count == 0) continue;
      final fixedItems = <FhirNode?>[
        ...values,
        for (var i = values.length; i < count; i++) null,
      ];
      final key = holder == null ? null : _keyFor(holder, name, values);
      if (key != null) matched.add(key);
      final instance =
          key == null || holder == null
              ? const <(Node?, Node?)>[]
              : _items(holder, key);
      final isList =
          count > 1 ||
          instance.length > 1 ||
          (key != null && holder?.getPropertyNode(key) is ArrayNode) ||
          fixeds.any(
            (f) =>
                (f is JsonNode &&
                    f.value is Map &&
                    (f.json[name] is List || f.json['_$name'] is List)) ||
                (f is! JsonNode && repeating.contains('${f.fhirType}.$name')),
          );
      final shownName = key ?? _missingName(fixeds, name, values);
      if (!isList) {
        final (v, p) = instance.isEmpty ? (null, null) : instance.single;
        ok =
            check(
              v,
              fixedItems.single,
              fixedSource: fixedSource,
              propName: shownName,
              pattern: pattern,
              context: context,
              parent: focus,
              partner: p,
              fixedPartner: _at(fixedPartners, 0),
            ) &&
            ok;
        continue;
      }
      ok =
          _list(focus, shownName, instance, fixedItems, fixedPartners, args) &&
          ok;
    }
    if (pattern || holder == null) return ok;
    for (final property in holder.children) {
      final key = property.key?.value;
      if (key == null ||
          key == 'extension' ||
          key == 'resourceType' ||
          key == 'fhir_comments') {
        continue;
      }
      final own = key.startsWith('_') ? key.substring(1) : key;
      if (matched.contains(own)) continue;
      // Only `id` is compared on a primitive's partner.
      if (!identical(holder, focus) && own != 'id') continue;
      if (key.startsWith('_') && holder.getPropertyNode(own) != null) continue;
      final items = _items(holder, own);
      if (holder.getPropertyNode(own) is ArrayNode ||
          holder.getPropertyNode('_$own') is ArrayNode) {
        // The count messages HL7 gives for its repeating parts.
        report(focus, 'Expected 0 but found ${items.length} $own elements');
        ok = false;
        continue;
      }
      for (final (v, p) in items) {
        ok =
            check(
              v,
              null,
              fixedSource: fixedSource,
              propName: own,
              pattern: false,
              context: context,
              parent: focus,
              partner: p,
            ) &&
            ok;
      }
    }
    return ok;
  }

  /// A repeating element: for a fixed value, the same number of items, each
  /// matching in order; for a pattern, at least as many, each pattern item
  /// matching one of the instance's.
  bool _list(
    Node focus,
    String name,
    List<(Node?, Node?)> items,
    List<FhirNode?> fixedItems,
    List<FhirNode> fixedPartners,
    (String, bool, String) args,
  ) {
    final (fixedSource, pattern, context) = args;
    if (pattern
        ? items.length < fixedItems.length
        : items.length != fixedItems.length) {
      // Terminology_TX_Coding_Count, Fixed_Type_Checks_DT_Address_Line,
      // _Name_Given and the like: one message, its element named.
      report(
        focus,
        'Expected ${fixedItems.length} but found ${items.length} $name '
        'elements',
      );
      return false;
    }
    var ok = true;
    if (!pattern) {
      for (var i = 0; i < items.length; i++) {
        ok =
            check(
              items[i].$1,
              fixedItems[i],
              fixedSource: fixedSource,
              propName: name,
              pattern: false,
              context: context,
              parent: focus,
              partner: items[i].$2,
              fixedPartner: _at(fixedPartners, i),
            ) &&
            ok;
      }
      return ok;
    }
    for (var f = 0; f < fixedItems.length; f++) {
      final fixedItem = fixedItems[f];
      final issues = <String>[];
      var found = false;
      for (final (v, p) in items) {
        final errors = <String>[];
        FixedValues(
          (n, m) => errors.add('${n.path}: $m'),
          repeating: repeating,
        ).check(
          v,
          fixedItem,
          fixedSource: fixedSource,
          propName: name,
          pattern: true,
          context: context,
          parent: focus,
          partner: p,
          fixedPartner: _at(fixedPartners, f),
        );
        if (errors.isEmpty) {
          found = true;
          break;
        }
        issues.addAll(errors);
      }
      if (!found) {
        final shown = fixedItem ?? _at(fixedPartners, f);
        report(
          focus,
          _notFound(name, shown, fixedSource, issues),
        );
        ok = false;
      }
    }
    return ok;
  }

  /// HL7's message for a pattern item not found: TYPE_CHECKS_PATTERN_CC
  /// (and _CC_US) for a coding, PATTERN_CHECK_STRING for anything else.
  static String _notFound(
    String name,
    FhirNode? item,
    String fixedSource,
    List<String> issues,
  ) {
    final listed = '[${issues.join(', ')}]';
    if (name == 'coding') {
      String? part(String n) =>
          item == null ? null : _first(item, n)?.primitiveValue;
      final s = part('system');
      final c = part('code');
      final d = part('display');
      final us = part('userSelected');
      return us == null
          ? "The pattern [system $s, code $c, and display '$d'] defined in "
              'the profile $fixedSource not found. Issues: $listed'
          : "The pattern [system $s, code $c, display '$d' and userSelected "
              '$us] defined in the profile $fixedSource not found. '
              'Issues: $listed';
    }
    return 'The pattern [${item == null ? '' : _render(item)}] defined in '
        'the profile '
        '$fixedSource not found. Issues: $listed';
  }

  /// The extensions of a value against a fixed or pattern value's: none
  /// when it has none (unless a pattern), Extension_EXT_Fixed_Banned; for a
  /// fixed value the same number, Extension_EXT_Count_Mismatch; each found
  /// by url with the same content, Extension_EXT_Count_NotFound.
  bool _extensions(
    Node focus,
    List<Node> extensions,
    List<FhirNode> fixedExtensions,
    (String, bool, String) args,
  ) {
    final (fixedSource, pattern, context) = args;
    if (fixedExtensions.isEmpty) {
      if (extensions.isNotEmpty && !pattern) {
        report(
          focus,
          "No extensions allowed, as the specified fixed value doesn't "
          'contain any extensions',
        );
        return false;
      }
      return true;
    }
    if (!pattern && extensions.length != fixedExtensions.length) {
      report(
        focus,
        'Extensions count mismatch: expected ${fixedExtensions.length} but '
        'found ${extensions.length}',
      );
      return false;
    }
    var ok = true;
    final used = <Node>{};
    for (final e in fixedExtensions) {
      final url = e.getChildByName('url')?.primitiveValue;
      final candidates = [
        for (final x in extensions.whereType<ObjectNode>())
          if (!used.contains(x) && _urlOf(x) == url) x,
      ];
      if (candidates.isEmpty) {
        report(
          focus,
          'Extension count mismatch: unable to find extension: $url',
        );
        ok = false;
        continue;
      }
      bool against(ObjectNode x, FixedValues checker) => checker.check(
        x,
        e,
        fixedSource: fixedSource,
        propName: 'extension',
        pattern: pattern,
        context: context,
        parent: focus,
      );
      final clean = candidates.firstWhere(
        (x) => against(x, FixedValues((_, _) {})),
        orElse: () => candidates.first,
      );
      used.add(clean);
      ok = against(clean, this) && ok;
    }
    return ok;
  }

  /// The key [holder] gives the element [name] under: the name itself, or
  /// a choice's typed name (`boundsDuration` for a typed fixed `bounds` of
  /// type Duration).
  static String? _keyFor(
    ObjectNode holder,
    String name,
    List<FhirNode> fixedItems,
  ) {
    if (holder.getPropertyNode(name) != null ||
        holder.getPropertyNode('_$name') != null) {
      return name;
    }
    if (fixedItems.isEmpty) return null;
    final type = fixedItems.first.fhirType;
    if (type.isEmpty) return null;
    final typed = '$name${type[0].toUpperCase()}${type.substring(1)}';
    if (holder.getPropertyNode(typed) != null ||
        holder.getPropertyNode('_$typed') != null) {
      return typed;
    }
    return null;
  }

  /// The values of [key] in [holder], each with its `_key` partner; a
  /// partner alone stands for a value.
  static List<(Node?, Node?)> _items(ObjectNode holder, String key) {
    final values = _children(holder, key);
    final partners = _children(holder, '_$key');
    final count =
        values.length > partners.length ? values.length : partners.length;
    return [
      for (var i = 0; i < count; i++)
        (
          i < values.length ? values[i] : null,
          i < partners.length && partners[i] is ObjectNode ? partners[i] : null,
        ),
    ];
  }

  /// The element names [fixed] has a value for, partners and extensions
  /// apart (each is compared with its own). A typed value names a choice
  /// `valueX`; it is looked up as `value`, which [_keyFor] types.
  static List<String> _presentNames(FhirNode fixed) {
    final listed = fixed.listChildrenNames();
    return [
      for (final l in listed)
        if (_choiceBase(fixed, l) case final name
            when name != 'extension' &&
                name != 'resourceType' &&
                name != 'fhir_comments' &&
                (name.startsWith('_')
                    // A part given by its partner alone.
                    ? !listed.contains(name.substring(1)) &&
                        fixed.getChildrenByName(name).isNotEmpty
                    : fixed.getChildrenByName(name).isNotEmpty))
          name.replaceFirst(RegExp('^_'), ''),
    ];
  }

  /// The name a missing part is reported by: a typed choice by its typed
  /// name (`boundsDuration`), as JSON gives it.
  static String _missingName(
    List<FhirNode> fixeds,
    String name,
    List<FhirNode> values,
  ) {
    final typed = fixeds.any(
      (f) => f is! JsonNode && f.listChildrenNames().contains('${name}X'),
    );
    if (!typed || values.isEmpty) return name;
    final type = values.first.fhirType;
    return type.isEmpty
        ? name
        : '$name${type[0].toUpperCase()}${type.substring(1)}';
  }

  static String _choiceBase(FhirNode fixed, String name) =>
      fixed is! JsonNode && name.length > 1 && name.endsWith('X')
          ? name.substring(0, name.length - 1)
          : name;

  static bool _isEmpty(FhirNode? node) {
    if (node == null) return true;
    if (node.isPrimitive) {
      if (node.primitiveValue != null) return false;
      if (node is JsonNode) return true;
      return node.getChildrenByName('extension').isEmpty &&
          node.getChildrenByName('id').isEmpty;
    }
    return node.listChildrenNames().every(
      (n) => node.getChildrenByName(n).isEmpty,
    );
  }

  static FhirNode? _first(FhirNode fixed, String name) {
    final all = fixed.getChildrenByName(name);
    return all.isEmpty ? null : all.first;
  }

  static FhirNode? _at(List<FhirNode> partners, int i) {
    if (i >= partners.length) return null;
    final p = partners[i];
    return p.isPrimitive ? null : p;
  }

  static String? _urlOf(ObjectNode extension) {
    final url = extension.getPropertyNode('url');
    return url is LiteralNode && url.value is String
        ? url.value as String
        : null;
  }

  static List<Node> _children(ObjectNode node, String name) {
    final value = node.getPropertyNode(name);
    if (value == null) return const [];
    if (value is ArrayNode) return value.children;
    return [value];
  }

  static String? _primitiveOf(Node? node) {
    if (node is! LiteralNode) return null;
    final value = node.value;
    if (value == null) return null;
    return value is String ? value : (node.raw ?? '$value');
  }

  /// HL7's check(v1, v2): no fixed value matches anything; else equal
  /// text. A fixed decimal held as a JSON double has lost its text, so
  /// there the same number matches.
  static bool _same(FhirNode? fixed, String? expected, String? actual) {
    if (expected == null || expected.isEmpty) return true;
    if (expected == actual) return true;
    if (fixed is JsonNode && fixed.value is double && actual != null) {
      final b = num.tryParse(actual);
      return b != null && b == fixed.value;
    }
    return false;
  }

  /// A fixed item as text, for a pattern item not found: a primitive as
  /// its value (HL7's PATTERN_CHECK_STRING gives the string itself), else
  /// JSON-like.
  static String _render(FhirNode node) {
    if (node.isPrimitive) return node.primitiveValue ?? '';
    if (node is JsonNode) return jsonEncode(node.value);
    final parts = [
      for (final name in node.listChildrenNames())
        for (final child in node.getChildrenByName(name))
          '$name: ${_render(child)}',
    ];
    return '{${parts.join(', ')}}';
  }

  static String _name(Node node) {
    final path = node.path;
    final last = path.substring(path.lastIndexOf('.') + 1);
    // A primitive known only by its `_name` partner is named as HL7 names
    // it, without the underscore.
    return last
        .replaceAll(RegExp(r'\[\d+\]$'), '')
        .replaceFirst(RegExp('^_'), '');
  }

  static final Node _nowhere = ObjectNode();
}
