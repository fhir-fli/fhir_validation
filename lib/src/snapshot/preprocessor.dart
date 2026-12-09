// A port of HL7's SnapshotGenerationPreProcessor
// (org.hl7.fhir.r5.conformance.profile, hapifhir/org.hl7.fhir.core
// 0d7ce714): readies a differential for snapshot generation.
import 'package:fhir_validation/src/snapshot/ed.dart';
import 'package:fhir_validation/src/snapshot/profile_utilities.dart';

const _extAdditionalBase =
    'http://hl7.org/fhir/StructureDefinition/structuredefinition-additionalBase';

/// HL7's SnapshotGenerationPreProcessor.
class SnapshotGenerationPreProcessor {
  /// A preprocessor for [utils].
  SnapshotGenerationPreProcessor(this.utils);

  /// The utilities.
  final ProfileUtilities utils;

  /// HL7's process: marks the differential's extensions with their source
  /// and merges any additional bases (structuredefinition-additionalBase).
  Future<void> process(List<Json> diff, Json srcOriginal) async {
    for (final ed in diff) {
      utils.markExtensions(ed, false, srcOriginal);
    }
    if (hasExtension(srcOriginal, _extAdditionalBase)) {
      // HL7 merges each additional base's differential in here
      // (mergeElementsFromAdditionalBase, over DefinitionNavigator and
      // getChildMap); not ported yet
      throw DefinitionException(
        'structuredefinition-additionalBase is not supported yet',
      );
    }
  }

  /// HL7's insertMissingSparseElements: adds the parent elements a sparse
  /// differential leaves out.
  void insertMissingSparseElements(List<Json> list, String typeName) {
    if (list.isEmpty || list[0].path.contains('.')) {
      list.insert(0, <String, dynamic>{'path': typeName});
    }
    var i = 1;
    while (i < list.length) {
      final pathCurrent = list[i].path.split('.');
      final pathLast = list[i - 1].path.split('.');
      // the first entry must be a match
      var firstDiff = 0;
      while (firstDiff < pathCurrent.length &&
          firstDiff < pathLast.length &&
          pathCurrent[firstDiff] == pathLast[firstDiff]) {
        firstDiff++;
      }
      final isSibling =
          pathCurrent.length == pathLast.length &&
          firstDiff == pathCurrent.length - 1;
      final isChild =
          pathCurrent.length == pathLast.length + 1 &&
          firstDiff == pathLast.length;
      if (!(isSibling || isChild)) {
        final parent = _findParent(list, i, list[i].path);
        final parentDepth = '.'.allMatches(parent.path).length + 1;
        final childDepth = '.'.allMatches(list[i].path).length + 1;
        if (childDepth > parentDepth + 1) {
          final basePath = parent.path;
          final baseId = parent.id;
          for (var index = parentDepth; index >= firstDiff; index--) {
            final mtail = pathCurrent.sublist(parentDepth, index + 1).join('.');
            list.insert(i, <String, dynamic>{
              'id': '$baseId.$mtail',
              'path': '$basePath.$mtail',
            });
          }
        }
      }
      i++;
    }
  }

  Json _findParent(List<Json> list, int i, String path) {
    while (i > 0 && !path.startsWith('${list[i].path}.')) {
      i--;
    }
    return list[i];
  }
}
