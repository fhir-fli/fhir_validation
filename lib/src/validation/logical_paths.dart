/// Where an object stands, as HL7's NodeStack.getLogicalPaths gives it
/// (hapifhir/org.hl7.fhir.core bb1f1d6b, NodeStack.pushInternal): its
/// path from each type it is inside, and its own type, without indexes
/// (`Patient.name`, `HumanName`). An extension's context is matched
/// against these.
///
/// HL7 holds them as a set of strings, each object's built from its
/// parent's: every parent path that isRealPath lets through with the
/// element's name added, and for a choice also with `name.ofType(T)` and
/// the typed name. A choice inside a choice so triples the set at each
/// level: an extension whose valueCodeableConcept holds an extension,
/// nested, gave 3^n paths, and HL7's validator_cli 7.0.10 ran out of
/// memory at 14 levels (this package at 16; 12 levels took 20 s). They are
/// held here as HL7 builds them, the parent's paths and the names added,
/// and only the paths a question can be answered by are spelled out.
class LogicalPaths {
  /// Paths that start here: [own].
  LogicalPaths(this.own) : parent = null, tail = '', steps = const [];

  /// The paths of an object under [parent], as an element whose path ends
  /// in [tail]: [own], and each of [parent]'s paths that isRealPath lets
  /// through, with each of [steps] added.
  LogicalPaths.under(
    this.parent, {
    required this.tail,
    required this.steps,
    required this.own,
  });

  /// The paths that start at this object.
  final Set<String> own;

  /// The paths of the object this one is a value in.
  final LogicalPaths? parent;

  /// The last part of the element's path, for isRealPath.
  final String tail;

  /// What each of [parent]'s paths has added: the element's name, and for
  /// a choice `name.ofType(T)` and the typed name.
  final List<String> steps;

  /// These paths with [path] among those that start here.
  LogicalPaths adding(String path) => LogicalPaths.under(
    parent,
    tail: tail,
    steps: steps,
    own: {...own, path},
  );

  /// HL7's NodeStack.isRealPath: the paths of the base types reach only
  /// their own elements.
  static bool isRealPath(String lp, String t) => switch (lp) {
    'Element' => t == 'id' || t == 'extension',
    'BackboneElement' || 'BackboneType' => t == 'modifierExtension',
    'Resource' => const {'id', 'meta', 'implicitRules', 'language'}.contains(t),
    'DomainResource' => const {
      'text',
      'contained',
      'extension',
      'modifierExtension',
    }.contains(t),
    _ => true,
  };

  /// Every path whose parts, at each length as it is built, [viable]
  /// accepts. [viable] may accept a start that leads nowhere; it must not
  /// refuse one that can be completed to a path the caller wants.
  Iterable<String> where(bool Function(List<String> parts) viable) sync* {
    final chain = <LogicalPaths>[];
    for (LogicalPaths? at = this; at != null; at = at.parent) {
      chain.add(at);
    }
    // Root first: chain[0] has no parent; this object is chain.last.
    final ordered = chain.reversed.toList();
    Iterable<String> extend(List<String> parts, int from) sync* {
      if (!viable(parts)) return;
      if (from == ordered.length) {
        yield parts.join('.');
        return;
      }
      final next = ordered[from];
      // A path that starts one level up is a single string, which
      // isRealPath reads whole.
      if (parts.length == 1 && !isRealPath(parts.single, next.tail)) return;
      for (final step in next.steps) {
        yield* extend([...parts, ...step.split('.')], from + 1);
      }
    }

    for (var i = 0; i < ordered.length; i++) {
      final starts = ordered[i].own.toList()..sort();
      for (final start in starts) {
        yield* extend(start.split('.'), i + 1);
      }
    }
  }

  /// Whether [path] is one of these.
  bool contains(String path) {
    final want = path.split('.');
    bool prefix(List<String> parts) {
      if (parts.length > want.length) return false;
      for (var i = 0; i < parts.length; i++) {
        if (parts[i] != want[i]) return false;
      }
      return true;
    }

    return where(prefix).any((p) => p == path);
  }

  /// Whether there are none.
  bool get isEmpty => where((_) => true).isEmpty;

  /// All of them, sorted, as HL7 lists them in its messages; null when
  /// there are more than [limit].
  List<String>? listed(int limit) {
    final all = <String>{};
    for (final p in where((_) => true)) {
      all.add(p);
      if (all.length > limit) return null;
    }
    return all.toList()..sort();
  }
}

/// Whether a path whose parts begin with those given can be one the
/// walker's hasElementName (HL7's InstanceValidator.hasElementName) finds
/// [elementName] in, the parts given being the whole path or not: it
/// reads the parts as it does, and a path it has
/// matched every name part of goes on only with parts that are the
/// element's last name (its recursive-element case). May accept a path
/// it does not find the name in; never refuses one it does.
bool Function(List<String>) couldBeElementName(String elementName) {
  final nameParts = elementName.split('.');
  final name = nameParts.last;
  return (pathParts) {
    var pi = 0;
    var ni = 0;
    while (pi < pathParts.length && ni < nameParts.length) {
      final pathPart = pathParts[pi];
      final namePart = nameParts[ni];
      if (pathPart != namePart) {
        if (!namePart.endsWith('[x]') ||
            pathPart != namePart.substring(0, namePart.length - 3)) {
          return false;
        }
        // Its ofType(...) part may be the next one added.
        if (pi == pathParts.length - 1) return true;
        if (!pathParts[pi + 1].startsWith('ofType(')) return false;
        pi++;
      }
      pi++;
      ni++;
    }
    if (ni == nameParts.length && pi < pathParts.length) {
      for (var i = nameParts.length; i < pathParts.length; i++) {
        if (pathParts[i] != name) return false;
      }
    }
    return true;
  };
}
