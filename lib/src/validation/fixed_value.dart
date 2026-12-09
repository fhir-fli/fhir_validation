import 'package:fhir_node/fhir_node.dart';
import 'package:fhir_validation/fhir_validation.dart';

/// ElementDefinition.fixed[x] and pattern[x] checked against a value, as
/// HL7's InstanceValidator.checkFixedValue checks them
/// (hapifhir/org.hl7.fhir.core 89a4df6d), type by type, with its messages
/// (Messages.properties, same commit).
///
/// Where this differs from that code, on purpose:
/// - Address.postalCode is read from `postalCode`; HL7 reads a child named
///   `zip`, which no Address has, so a fixed postal code always failed.
/// - A pattern's Address.line that is not found is reported; HL7 writes that
///   message to a list it then drops.
/// - A fixed extension's value is compared with the instance extension's
///   own value[x]; HL7 looks for it under a nested `extension`.
/// - HumanName's family, given, prefix and suffix are counted apart. HL7
///   gathers them into one list it never clears (its Element.
///   getNamedChildren appends). Output read 2026-12-09 from HL7's
///   validator_cli.jar 7.0.2, for a name exactly equal to a fixed
///   `{family: Ng, given: [Ana]}`: "Expected 1 but found 2 given elements"
///   and "Expected 0 but found 2 prefix elements".
/// - The context a message names is the element that holds the fixed value
///   (`url#Observation.referenceRange.high`). For a complex type HL7 names
///   the element's parent there (`#Observation.referenceRange`), passing
///   the parent's id where its other call sites pass the element's.
/// - A pattern item not found lists its issues as `path: message`; HL7
///   prints its Java ValidationMessage objects.
/// - A fixed decimal held as a JSON number (a [JsonNode] over `jsonDecode`)
///   has lost its written text (`1.50` reads back `1.5`), so it compares by
///   number; given as text, it compares as text, as HL7 does.
///
/// A primitive's id and extensions come from its JSON partner (`_code`),
/// in the instance and in the fixed value alike, as HL7's element tree
/// joins them.
class FixedValues {
  /// Reports each error to [report].
  FixedValues(this.report);

  /// Where an error goes: the node it is on, and its message.
  final void Function(Node node, String message) report;

  /// Checks [value] (absent when null) against [fixed] (of FHIR type
  /// [type]), under [parent]. For a primitive, [partner] and
  /// [fixedPartner] are the `_name` objects that carry its id and
  /// extensions. [fixedSource] is the profile's url and [context] the url
  /// and element id (`url#Observation.code`).
  bool check(
    Node? value,
    FhirNode? fixed,
    String type, {
    required String fixedSource,
    required String propName,
    required bool pattern,
    required String context,
    Node? parent,
    Node? partner,
    FhirNode? fixedPartner,
  }) {
    final focus =
        value is LiteralNode && value.value == null && partner != null
            ? partner
            : value ?? partner;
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
    var ok = true;
    final fields = _fields[type];
    if (_primitives.contains(type)) {
      final expected = fixed?.primitiveValue;
      final actual = value == null ? null : _primitiveOf(value);
      if (!_same(fixed, expected, actual)) {
        // _DT_Fixed_Wrong.
        report(
          focus,
          "Value is '$actual' but is fixed to '$expected' in the profile "
          '$context',
        );
        ok = false;
      }
    } else if (focus is! ObjectNode) {
      report(focus, 'Unhandled fixed value type $type');
      return false;
    } else if (fields != null) {
      for (final (name, fieldType) in fields) {
        ok =
            check(
              _child(focus, name),
              _fixedChild(fixed!, name),
              fieldType,
              fixedSource: fixedSource,
              propName: name,
              pattern: pattern,
              context: context,
              parent: focus,
              partner: _child(focus, '_$name'),
              fixedPartner: _fixedChild(fixed, '_$name'),
            ) &&
            ok;
      }
      ok = _lists(focus, fixed!, type, fixedSource, pattern, context) && ok;
    } else {
      // Internal_INT_Bad_Type.
      report(focus, 'Unhandled fixed value type $type');
      return false;
    }
    final extensionsOf = _primitives.contains(type) ? partner : focus;
    final fixedExtensionsOf = _primitives.contains(type) ? fixedPartner : fixed;
    return _extensions(
          focus,
          extensionsOf,
          fixedExtensionsOf,
          fixedSource,
          pattern,
          context,
        ) &&
        ok;
  }

  /// The repeating parts HL7 checks by count, or for a pattern by finding
  /// each fixed item among the instance's.
  bool _lists(
    ObjectNode focus,
    FhirNode fixed,
    String type,
    String fixedSource,
    bool pattern,
    String context,
  ) {
    var ok = true;
    switch (type) {
      case 'CodeableConcept':
        ok = _list(
          focus,
          fixed,
          'coding',
          'Coding',
          fixedSource,
          pattern,
          context,
          count:
              (want, have) => 'Expected $want but found $have coding elements',
          notFound: (item, issues) {
            final s = _fixedChild(item, 'system')?.primitiveValue;
            final c = _fixedChild(item, 'code')?.primitiveValue;
            final d = _fixedChild(item, 'display')?.primitiveValue;
            final us = _fixedChild(item, 'userSelected')?.primitiveValue;
            // TYPE_CHECKS_PATTERN_CC and _CC_US.
            return us == null
                ? "The pattern [system $s, code $c, and display '$d'] "
                    'defined in the profile $fixedSource not found. '
                    'Issues: $issues'
                : "The pattern [system $s, code $c, display '$d' and "
                    'userSelected $us] defined in the profile $fixedSource '
                    'not found. Issues: $issues';
          },
        );
      case 'Address':
        ok = _list(
          focus,
          fixed,
          'line',
          'string',
          fixedSource,
          pattern,
          context,
          count: (want, have) => 'Expected $want but found $have line elements',
          notFound:
              (item, issues) =>
                  // PATTERN_CHECK_STRING.
                  'The pattern [${item.primitiveValue}] defined in the profile '
                  '$fixedSource not found. Issues: $issues',
        );
      case 'HumanName':
        for (final part in const ['family', 'given', 'prefix', 'suffix']) {
          final fixedParts = fixed.getChildrenByName(part);
          if (pattern && fixedParts.isEmpty) continue;
          final parts = _children(focus, part);
          final partners = _children(focus, '_$part');
          final fixedPartners = fixed.getChildrenByName('_$part');
          final want = part == 'family' ? (fixedParts.isEmpty ? 0 : 1) : null;
          final countOk =
              want == null
                  ? parts.length == fixedParts.length
                  : (parts.isNotEmpty) == (want == 1);
          if (!countOk) {
            // Fixed_Type_Checks_DT_Name_Family/_Given/_Prefix/_Suffix.
            report(
              focus,
              'Expected ${want ?? fixedParts.length} but found '
              '${parts.length} $part elements',
            );
            ok = false;
            continue;
          }
          for (var i = 0; i < parts.length; i++) {
            ok =
                check(
                  parts[i],
                  fixedParts[i],
                  'string',
                  fixedSource: fixedSource,
                  propName: part,
                  pattern: pattern,
                  context: context,
                  parent: focus,
                  partner: _at(partners, i),
                  fixedPartner: _atFixed(fixedPartners, i),
                ) &&
                ok;
          }
        }
      case 'Timing':
        final repeat = _fixedChild(fixed, 'repeat');
        final focusRepeat = _child(focus, 'repeat');
        if (!_isEmpty(repeat) && focusRepeat != null) {
          // HL7 hands Timing.repeat to checkFixedValue, which has no case
          // for it: Internal_INT_Bad_Type.
          report(focusRepeat, 'Unhandled fixed value type Timing.repeat');
          ok = false;
        } else {
          ok =
              check(
                focusRepeat,
                repeat,
                'Timing.repeat',
                fixedSource: fixedSource,
                propName: 'value',
                pattern: pattern,
                context: context,
                parent: focus,
              ) &&
              ok;
        }
        final events = _children(focus, 'event');
        final partners = _children(focus, '_event');
        final fixedEvents = fixed.getChildrenByName('event');
        final fixedPartners = fixed.getChildrenByName('_event');
        if (events.length != fixedEvents.length) {
          // Bundle_MSG_Event_Count.
          report(
            focus,
            'Expected ${fixedEvents.length} but found ${events.length} event '
            'elements',
          );
          ok = false;
        } else {
          for (var i = 0; i < events.length; i++) {
            ok =
                check(
                  events[i],
                  fixedEvents[i],
                  'dateTime',
                  fixedSource: fixedSource,
                  propName: 'event',
                  pattern: pattern,
                  context: context,
                  parent: focus,
                  partner: _at(partners, i),
                  fixedPartner: _atFixed(fixedPartners, i),
                ) &&
                ok;
          }
        }
    }
    return ok;
  }

  /// A repeating part: for a fixed value, the same number of items, each
  /// matching in order; for a pattern, at least as many, each fixed item
  /// matching one of the instance's.
  bool _list(
    ObjectNode focus,
    FhirNode fixed,
    String name,
    String itemType,
    String fixedSource,
    bool pattern,
    String context, {
    required String Function(int want, int have) count,
    required String Function(FhirNode item, String issues) notFound,
  }) {
    final items = _children(focus, name);
    final partners = _children(focus, '_$name');
    final fixedItems = fixed.getChildrenByName(name);
    final fixedPartners = fixed.getChildrenByName('_$name');
    if (pattern
        ? items.length < fixedItems.length
        : items.length != fixedItems.length) {
      report(focus, count(fixedItems.length, items.length));
      return false;
    }
    var ok = true;
    if (!pattern) {
      for (var i = 0; i < items.length; i++) {
        ok =
            check(
              items[i],
              fixedItems[i],
              itemType,
              fixedSource: fixedSource,
              propName: name,
              pattern: false,
              context: context,
              parent: focus,
              partner: _at(partners, i),
              fixedPartner: _atFixed(fixedPartners, i),
            ) &&
            ok;
      }
      return ok;
    }
    for (var f = 0; f < fixedItems.length; f++) {
      final fixedItem = fixedItems[f];
      final issues = <String>[];
      var found = false;
      for (var i = 0; i < items.length; i++) {
        final errors = <String>[];
        FixedValues((n, m) => errors.add('${n.path}: $m')).check(
          items[i],
          fixedItem,
          itemType,
          fixedSource: fixedSource,
          propName: name,
          pattern: true,
          context: context,
          parent: focus,
          partner: _at(partners, i),
          fixedPartner: _atFixed(fixedPartners, f),
        );
        if (errors.isEmpty) {
          found = true;
          break;
        }
        issues.addAll(errors);
      }
      if (!found) {
        report(focus, notFound(fixedItem, '[${issues.join(', ')}]'));
        ok = false;
      }
    }
    return ok;
  }

  /// The extensions of a fixed value: none in the instance when the fixed
  /// value has none (unless a pattern, Extension_EXT_Fixed_Banned), else
  /// the same number, each found by url with the same value
  /// (Extension_EXT_Count_Mismatch, _Count_NotFound).
  bool _extensions(
    Node focus,
    Node? holder,
    FhirNode? fixedHolder,
    String fixedSource,
    bool pattern,
    String context,
  ) {
    final extensions =
        holder is ObjectNode ? _children(holder, 'extension') : const <Node>[];
    final fixedExtensions =
        fixedHolder?.getChildrenByName('extension') ?? const <FhirNode>[];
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
    if (extensions.length != fixedExtensions.length) {
      report(
        focus,
        'Extensions count mismatch: expected ${fixedExtensions.length} but '
        'found ${extensions.length}',
      );
      return false;
    }
    var ok = true;
    for (final e in fixedExtensions) {
      final url = e.getChildByName('url')?.primitiveValue;
      final ex =
          extensions.whereType<ObjectNode>().where((x) {
            final u = x.getPropertyNode('url');
            return u is LiteralNode && u.value == url;
          }).firstOrNull;
      if (ex == null) {
        report(
          focus,
          'Extension count mismatch: unable to find extension: $url',
        );
        ok = false;
        continue;
      }
      final value = e.getChildByName('value');
      final valueKey =
          ex.children
              .map((p) => p.key?.value)
              .whereType<String>()
              .where((k) => k.startsWith('value'))
              .firstOrNull;
      ok =
          check(
            valueKey == null ? null : ex.getPropertyNode(valueKey),
            value,
            value?.fhirType ?? 'string',
            partner: valueKey == null ? null : ex.getPropertyNode('_$valueKey'),
            fixedSource: fixedSource,
            propName: 'extension.value',
            pattern: false,
            context: context,
            parent: ex,
          ) &&
          ok;
    }
    return ok;
  }

  static bool _isEmpty(FhirNode? node) {
    if (node == null) return true;
    if (node.isPrimitive) return node.primitiveValue == null;
    return node.listChildrenNames().isEmpty;
  }

  /// A child of a fixed value; a choice child by its prefix.
  static FhirNode? _fixedChild(FhirNode fixed, String name) {
    final all = fixed.getChildrenByName(name);
    return all.isEmpty ? null : all.first;
  }

  static Node? _child(ObjectNode node, String name) {
    final children = _children(node, name);
    return children.isEmpty ? null : children.first;
  }

  static List<Node> _children(ObjectNode node, String name) {
    final value = node.getPropertyNode(name);
    if (value == null) return const [];
    if (value is ArrayNode) return value.children;
    return [value];
  }

  static String? _primitiveOf(Node node) {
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

  /// The [i]th `_name` partner, if it holds anything.
  static Node? _at(List<Node> partners, int i) {
    if (i >= partners.length) return null;
    final p = partners[i];
    return p is ObjectNode ? p : null;
  }

  static FhirNode? _atFixed(List<FhirNode> partners, int i) {
    if (i >= partners.length) return null;
    final p = partners[i];
    return p.isPrimitive ? null : p;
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

  static const _primitives = {
    'base64Binary',
    'boolean',
    'canonical',
    'code',
    'date',
    'dateTime',
    'decimal',
    'id',
    'instant',
    'integer',
    'integer64',
    'markdown',
    'oid',
    'positiveInt',
    'string',
    'time',
    'unsignedInt',
    'uri',
    'url',
    'uuid',
  };

  static const _quantity = [
    ('value', 'decimal'),
    ('comparator', 'code'),
    ('unit', 'string'),
    ('system', 'uri'),
    ('code', 'code'),
  ];

  /// Each type's parts HL7 compares one by one, in its order; the
  /// repeating parts are in [_lists]. Quantity's profiles (Age, Count,
  /// Distance, Duration, SimpleQuantity, MoneyQuantity) are Quantity there.
  static const _fields = <String, List<(String, String)>>{
    'Quantity': _quantity,
    'Age': _quantity,
    'Count': _quantity,
    'Distance': _quantity,
    'Duration': _quantity,
    'SimpleQuantity': _quantity,
    'MoneyQuantity': _quantity,
    'Address': [
      ('use', 'code'),
      ('text', 'string'),
      ('city', 'string'),
      ('state', 'string'),
      ('country', 'string'),
      ('postalCode', 'string'),
    ],
    'ContactPoint': [
      ('system', 'code'),
      ('value', 'string'),
      ('use', 'code'),
      ('period', 'Period'),
    ],
    'Attachment': [
      ('contentType', 'code'),
      ('language', 'code'),
      ('data', 'base64Binary'),
      ('url', 'url'),
      ('size', 'unsignedInt'),
      ('hash', 'base64Binary'),
      ('title', 'string'),
    ],
    'Identifier': [
      ('use', 'code'),
      ('type', 'CodeableConcept'),
      ('system', 'uri'),
      ('value', 'string'),
      ('period', 'Period'),
      ('assigner', 'Reference'),
    ],
    'Coding': [
      ('system', 'uri'),
      ('version', 'string'),
      ('code', 'code'),
      ('display', 'string'),
      ('userSelected', 'boolean'),
    ],
    'HumanName': [
      ('use', 'code'),
      ('text', 'string'),
      ('period', 'Period'),
    ],
    'CodeableConcept': [('text', 'string')],
    'Timing': [],
    'Period': [
      ('start', 'dateTime'),
      ('end', 'dateTime'),
    ],
    'Range': [
      ('low', 'Quantity'),
      ('high', 'Quantity'),
    ],
    'Ratio': [
      ('numerator', 'Quantity'),
      ('denominator', 'Quantity'),
    ],
    'SampledData': [
      ('origin', 'Quantity'),
      ('period', 'decimal'),
      ('factor', 'decimal'),
      ('lowerLimit', 'decimal'),
      ('upperLimit', 'decimal'),
      ('dimensions', 'positiveInt'),
      ('data', 'string'),
    ],
    'Reference': [
      ('reference', 'string'),
      ('type', 'uri'),
      ('identifier', 'Identifier'),
      ('display', 'string'),
    ],
  };
}
