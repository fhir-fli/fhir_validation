// ignore_for_file: constant_identifier_names, avoid_dynamic_calls

import 'dart:math';

import 'package:characters/characters.dart';

/// Custom exception class for handling JSON AST parsing errors.
class JSONASTException implements Exception {
  /// Constructor for the [JSONASTException] class.
  ///
  /// * [rawMessage]: The raw error message describing the issue.
  /// * [input]: The input JSON string where the error occurred.
  /// * [source]: The source of the input, typically a file name or URL.
  /// * [line]: The line number where the error occurred.
  /// * [column]: The column number where the error occurred.
  JSONASTException(
    this.rawMessage,
    this.input,
    this.source,
    this.line,
    this.column,
  ) {
    if (input != null) {
      _message =
          line != 0
              ? '$rawMessage\n${codeErrorFragment(input!, line, column)}'
              : rawMessage;
    } else {
      _message = rawMessage;
    }
  }

  /// The raw error message describing the issue.
  final String rawMessage;

  /// The input JSON string where the error occurred.
  final String? input;

  /// The source of the input, typically a file name or URL.
  final String source;

  /// The line number where the error occurred.
  final int line;

  /// The column number where the error occurred.
  final int column;
  String? _message;

  /// Returns the error message associated with this exception.
  String? get message => _message;
}

/// Generates a fragment of code to display where an error occurred.
///
/// * [input]: The input string.
/// * [linePos]: The line number where the error occurred.
/// * [columnPos]: The column number where the error occurred.
/// * [settings]: Optional settings for adjusting the display.
String codeErrorFragment(
  String input,
  int linePos,
  int columnPos, [
  Settings? settings,
]) {
  final splitter = RegExp(r'\r\n?|\n|\f');
  final lines = input.split(splitter);
  settings ??= Settings();
  final startLinePos = max(1, linePos - settings.extraLines) - 1;
  final int endLinePos = min(linePos + settings.extraLines, lines.length);
  final maxNumLength = endLinePos.toString().length;
  final prevLines = printLines(
    lines,
    startLinePos,
    linePos,
    maxNumLength,
    settings,
  );
  final targetLineBeforeCursor = printLine(
    lines[linePos - 1].substring(0, columnPos - 1),
    linePos,
    maxNumLength,
    settings,
  );
  final cursorLine = '${repeatString(' ', targetLineBeforeCursor.length)}^';
  final nextLines = printLines(
    lines,
    linePos,
    endLinePos,
    maxNumLength,
    settings,
  );

  return <String>[
    prevLines,
    cursorLine,
    nextLines,
  ].where((c) => c != '0').join('\n');
}

/// Represents a basic location (line and column).
class Loc {
  /// Constructor for the [Loc] class.
  const Loc({required this.line, required this.column});

  /// The line number.
  final int line;

  /// The column number.
  final int column;
}

/// Represents a location segment with line, column, and offset.
class Segment extends Loc {
  /// Constructor for the [Segment] class.
  const Segment(int line, int column, this.offset)
    : super(line: line, column: column);

  /// The character offset.
  final int offset;

  @override
  // ignore: avoid_equals_and_hash_code_on_mutable_classes, hash_and_equals
  bool operator ==(Object other) =>
      other is Segment &&
      line == other.line &&
      column == other.column &&
      offset == other.offset;

  @override
  String toString() {
    return 'Segment($line, $column, $offset)';
  }
}

/// Represents a location within the input source, spanning from a start
/// segment to an end segment.
class ValidationLocation {
  /// Constructor for the [ValidationLocation] class.
  ValidationLocation(this.start, this.end, [this.source = '']);

  /// Creates a new location instance.
  factory ValidationLocation.create(
    int startLine,
    int startColumn,
    int startOffset,
    int endLine,
    int endColumn,
    int endOffset, [
    String source = '',
  ]) {
    final startSegment = Segment(startLine, startColumn, startOffset);
    final endSegment = Segment(endLine, endColumn, endOffset);
    return ValidationLocation(startSegment, endSegment, source);
  }

  /// The starting segment.
  final Segment start;

  /// The ending segment.
  final Segment end;

  /// The source of the input, typically a file name or URL.
  final String source;

  @override
  // ignore: avoid_equals_and_hash_code_on_mutable_classes, hash_and_equals
  bool operator ==(Object other) =>
      other is ValidationLocation &&
      start == other.start &&
      end == other.end &&
      source == other.source;

  @override
  String toString() {
    final src = source.isNotEmpty ? '($source)' : '';
    return 'ValidationLocation($start, $end$src)';
  }
}

/// Represents various token types used in parsing JSON.
enum TokenType {
  /// {
  LEFT_BRACE,

  /// }
  RIGHT_BRACE,

  /// [
  LEFT_BRACKET,

  /// ]
  RIGHT_BRACKET,

  /// :
  COLON,

  /// ,
  COMMA,

  /// A string value.
  STRING,

  /// A number value.
  NUMBER,

  /// true
  TRUE,

  /// false
  FALSE,

  /// null
  NULL,
}

/// Maps punctuators to their respective token types.
final Map<String, TokenType> punctuatorTokensMap = <String, TokenType>{
  '{': TokenType.LEFT_BRACE,
  '}': TokenType.RIGHT_BRACE,
  '[': TokenType.LEFT_BRACKET,
  ']': TokenType.RIGHT_BRACKET,
  ':': TokenType.COLON,
  ',': TokenType.COMMA,
};

/// Maps keywords to their respective token types.
final Map<String, TokenType> keywordTokensMap = <String, TokenType>{
  'true': TokenType.TRUE,
  'false': TokenType.FALSE,
  'null': TokenType.NULL,
};

/// Represents a single token with its type, line, column, and value.
class Token {
  /// Constructor for the [Token] class.
  Token(this.type, this.line, this.column, this.index, this.value);

  /// The token type.
  final TokenType? type;

  /// The line number.
  final int line;

  /// The column number.
  final int column;

  /// The character offset.
  final int index;

  /// The token value.
  final String? value;

  /// The location of the token within the input source.
  ValidationLocation? loc;

  /// Whether a string was written without quotes (lenient parsing,
  /// [Settings.json5]).
  bool unquoted = false;
}

/// A `//` comment in JSON read leniently ([Settings.json5]), as HL7's
/// JsonLexer reads one (org.hl7.fhir.utilities json.parser, 89a4df6d): from
/// the two slashes to the end of the line. Its position is the first
/// slash's.
class JsonComment {
  /// A comment at [line] and [column], [offset] characters in.
  const JsonComment(this.line, this.column, this.offset, this.text);

  /// The line the comment starts on.
  final int line;

  /// The column of its first slash.
  final int column;

  /// The character offset of its first slash.
  final int offset;

  /// Its text, without the slashes, trimmed.
  final String text;
}

/// Base class representing a node in the abstract syntax tree (AST).
class Node {
  /// Constructor for the [Node] class.
  Node(this.type, {this.loc, this.parent});

  /// The node type.
  final String type;

  /// The location of the node within the input source.
  ValidationLocation? loc;

  /// Reference to the parent node, useful for traversing the AST.
  Node? parent;

  /// The path to the node in the AST.
  String path = '';

  /// The comments HL7's JSON parser would give this value: those read
  /// since the value before it was made (JsonLexer.takeComments). Only
  /// lenient parsing ([Settings.json5]) reads comments.
  final List<JsonComment> comments = <JsonComment>[];

  /// Gets a child node associated with a given property name in an object.
  Node? getPropertyNode(String propertyName) {
    if (this is ObjectNode) {
      for (final property in (this as ObjectNode).children) {
        if (property.key?.value == propertyName) {
          return property.value;
        }
      }
    }
    return null;
  }

  /// Extracts "profile" nodes from the meta section of the AST.
  List<LiteralNode> extractProfileNodes() {
    final profileNodes = <LiteralNode>[];

    void traverse(Node node, String path) {
      if (node is ObjectNode) {
        for (final property in node.children) {
          final newPath =
              path.isEmpty
                  ? property.key?.value
                  : '$path.${property.key?.value}';
          if (newPath == 'meta.profile' && property.value is ArrayNode) {
            for (final item in (property.value! as ArrayNode).children) {
              if (item is LiteralNode) {
                profileNodes.add(item);
              }
            }
          } else if (newPath != null) {
            traverse(property.value!, newPath);
          }
        }
      } else if (node is ArrayNode) {
        for (var i = 0; i < node.children.length; i++) {
          final newPath = '$path[$i]';
          traverse(node.children[i], newPath);
        }
      }
    }

    traverse(this, '');
    return profileNodes;
  }

  @override
  String toString() {
    return '$type($loc)';
  }

  /// Prints the node and its children in a hierarchical format.
  String printNode({int depth = 0}) {
    final stringBuffer = StringBuffer();
    final indent = '  ' * depth;

    // Print the current node's basic details
    // ignore: no_runtimetype_tostring
    stringBuffer.writeln('$indent$runtimeType - Type: $type, Path: $path');

    // Handle specific node types
    switch (this) {
      case LiteralNode _:
        final value = (this as LiteralNode).value;
        stringBuffer.writeln('$indent  Value: $value');
      case PropertyNode _:
        final propertyNode = this as PropertyNode;
        stringBuffer.writeln('$indent  Key: ${propertyNode.key?.value}');
        if (propertyNode.value != null) {
          stringBuffer.write(propertyNode.value!.printNode(depth: depth + 1));
        }
      case ObjectNode _:
        for (final property in (this as ObjectNode).children) {
          stringBuffer.write(property.printNode(depth: depth + 1));
        }
      case ArrayNode _:
        for (final child in (this as ArrayNode).children) {
          stringBuffer.write(child.printNode(depth: depth + 1));
        }
      default:
        stringBuffer.writeln('$indent  [Unhandled node type]');
    }

    return stringBuffer.toString();
  }
}

/// Generates a path for the given node in the AST.
String getNodePath(Node node) {
  var segments = <String>[];
  Node? current = node;

  while (current != null) {
    if (current is PropertyNode && current.key != null) {
      segments.add(current.key!.value);
    } else if (current.parent is ArrayNode) {
      final arrayNode = current.parent! as ArrayNode;
      final index = arrayNode.children.indexOf(current);
      segments.add('[$index]');
    }
    current = current.parent;
  }

  segments = segments.reversed.toList();
  return segments.join('.');
}

/// Represents a value node in the AST.
class ValueNode extends Node {
  /// Constructor for the [ValueNode] class.
  ValueNode(this.value, this.raw) : super('Identifier');

  /// The value of the node.
  final String value;

  /// The raw value of the node.
  final String? raw;

  @override
  // ignore: avoid_equals_and_hash_code_on_mutable_classes, hash_and_equals
  bool operator ==(Object other) =>
      other is ValueNode &&
      type == other.type &&
      loc == other.loc &&
      value == other.value &&
      raw == other.raw;

  @override
  String toString() {
    return 'ValueNode($value, $raw)';
  }
}

/// Represents an object node in the AST.
class ObjectNode extends Node {
  /// Constructor for the [ObjectNode] class.
  ObjectNode({String path = ''}) : super('Object') {
    this.path = path;
  }

  /// The children nodes of the object.
  final List<PropertyNode> children = <PropertyNode>[];

  /// Where the comma after its last property is, when one is there
  /// (lenient parsing, [Settings.json5]; HL7's JsonObject.isExtraComma).
  Loc? extraComma;

  @override
  // ignore: avoid_equals_and_hash_code_on_mutable_classes, hash_and_equals
  bool operator ==(Object other) =>
      other is ObjectNode &&
      type == other.type &&
      loc == other.loc &&
      _compareDynamicList(children, other.children);
}

/// Helper function to compare lists of dynamic types.
bool _compareDynamicList(List<dynamic>? l, List<dynamic>? other) {
  if (l != null && other != null) {
    final len = l.length;
    if (len != other.length) {
      return false;
    }
    for (var i = 0; i < len; i++) {
      final dynamic el = l.elementAt(i);
      final dynamic otherEl = other.elementAt(i);
      if (el != otherEl) {
        return false;
      }
    }
  } else if (l == null && other != null || l != null && other == null) {
    return false;
  }
  return true;
}

/// Represents an array node in the AST.
class ArrayNode extends Node {
  /// Constructor for the [ArrayNode] class.
  ArrayNode({String path = ''}) : super('Array') {
    this.path = path;
  }

  /// The children nodes of the array.
  final List<Node> children = <Node>[];

  /// Where the comma after its last item is, when one is there (lenient
  /// parsing, [Settings.json5]; HL7's JsonArray.isExtraComma).
  Loc? extraComma;

  @override
  // ignore: avoid_equals_and_hash_code_on_mutable_classes, hash_and_equals
  bool operator ==(Object other) =>
      other is ArrayNode &&
      type == other.type &&
      loc == other.loc &&
      _compareDynamicList(children, other.children);
}

/// Represents a property node in the AST.
class PropertyNode extends Node {
  /// Constructor for the [PropertyNode] class.
  PropertyNode({String path = ''}) : super('Property') {
    this.path = path;
  }

  /// The index of the property.
  final List<Node> children = <Node>[];

  /// The index of the property.
  int? index;

  /// The key of the property.
  ValueNode? key;

  /// The value of the property.
  Node? value;

  /// Whether its name was written without quotes (lenient parsing,
  /// [Settings.json5]; HL7's JsonProperty.isUnquotedName).
  bool unquotedName = false;

  /// Whether no comma came between it and the property before it (lenient
  /// parsing, [Settings.json5]; HL7's JsonProperty.isNoComma).
  bool noComma = false;

  @override
  // ignore: avoid_equals_and_hash_code_on_mutable_classes, hash_and_equals
  bool operator ==(Object other) =>
      other is PropertyNode &&
      type == other.type &&
      index == other.index &&
      loc == other.loc &&
      key == other.key &&
      value == other.value &&
      _compareDynamicList(children, other.children);
}

/// Tokenizes a JSON string into a list of tokens.
class LiteralNode extends Node {
  /// Constructor for the [LiteralNode] class.
  LiteralNode(this.value, this.raw, {String path = ''}) : super('Literal') {
    this.path = path;
  }

  /// The value of the node.
  final dynamic value;

  /// The raw value of the node.
  final String? raw;

  /// Whether a string was written without quotes (lenient parsing,
  /// [Settings.json5]; HL7's isUnquotedValue).
  bool unquoted = false;

  @override
  // ignore: avoid_equals_and_hash_code_on_mutable_classes, hash_and_equals
  bool operator ==(Object other) =>
      other is LiteralNode &&
      type == other.type &&
      loc == other.loc &&
      value == other.value &&
      raw == other.raw;

  @override
  String toString() {
    return 'LiteralNode($value, $raw)';
  }
}

/// Tokenizes a JSON string into a list of tokens.
class ValueIndex<T> {
  /// Constructor for the [ValueIndex] class.
  ValueIndex(this.value, this.index);

  /// The value of the node.
  final T value;

  /// The index of the node.
  final int index;

  @override
  // ignore: avoid_equals_and_hash_code_on_mutable_classes, hash_and_equals
  bool operator ==(Object other) =>
      other is ValueIndex<T> && value == other.value && index == other.index;
}

enum _ObjectState { _START_, OPEN_OBJECT, PROPERTY, COMMA }

enum _PropertyState { _START_, KEY, COLON }

enum _ArrayState { _START_, OPEN_ARRAY, VALUE, COMMA }

enum _StringState { _START_, START_QUOTE_OR_CHAR, ESCAPE }

enum _NumberState {
  _START_,
  MINUS,
  ZERO,
  DIGIT,
  POINT,
  DIGIT_FRACTION,
  EXP,
  EXP_DIGIT_OR_SIGN,
}

/// Tokenizes a JSON string into a list of tokens.
class Settings {
  /// Constructor for the [Settings] class.
  Settings({
    this.extraLines = 2,
    this.tabSize = 4,
    this.loc = true,
    this.source,
    this.json5 = false,
    this.maxDepth,
  });

  /// Whether JSON is read as HL7's validator reads it, which parses every
  /// resource leniently (org.hl7.fhir.r5 elementmodel.JsonParser calls
  /// org.hl7.fhir.utilities json.parser.JsonParser.parseObject with
  /// isJson5 true, 89a4df6d) and reports afterwards what was not JSON:
  /// `//` comments are read ([Node.comments]); a property or array item
  /// may follow the one before it with no comma ([PropertyNode.noComma]);
  /// a comma may follow the last of an object or array
  /// ([ObjectNode.extraComma], [ArrayNode.extraComma]); a name or string
  /// may be written without quotes when it is a word of letters, digits,
  /// `_`, `.` and `-` starting with a letter or `_` ([PropertyNode.
  /// unquotedName], [LiteralNode.unquoted]).
  final bool json5;

  /// How deeply objects and arrays may nest, the outermost counting 1; a
  /// document nested deeper is refused when the parse reaches the level
  /// past it, so that it fails with a [JSONASTException], not a stack
  /// overflow. Null for no limit.
  final int? maxDepth;

  /// How many objects and arrays the parse is inside.
  int _depth = 0;

  /// The number of extra lines to display around an error.
  final int extraLines;

  /// The number of spaces to use for tab characters.
  final int tabSize;

  /// Whether to include location information in the AST.
  final bool loc;

  /// The source of the input, typically a file name or URL.
  final String? source;
}

/// Tokenizes a JSON string into a list of tokens.
String repeatString(String str, int n) {
  if (n == 0) {
    return '';
  } else if (n == 1) {
    return str;
  }
  final strBuf = StringBuffer();
  for (var i = 0; i < n; i++) {
    strBuf.write(str);
  }
  return strBuf.toString();
}

/// Tokenizes a JSON string into a list of tokens.
String printLine(
  String line,
  int position,
  int maxNumLength,
  Settings settings,
) {
  final n = position.toString();
  final formattedNum = n.padLeft(maxNumLength);
  final tabReplacement = repeatString(' ', settings.tabSize);
  return '$formattedNum | ${line.replaceAll('\t', tabReplacement)}';
}

/// Tokenizes a JSON string into a list of tokens.
String printLines(
  List<String> lines,
  int start,
  int end,
  int maxNumLength,
  Settings settings,
) {
  return lines
      .sublist(start, end)
      .asMap()
      .map(
        (i, line) => MapEntry<int, String>(
          i,
          printLine(line, start + i + 1, maxNumLength, settings),
        ),
      )
      .values
      .join('\n');
}

/// Tokenizes a JSON string into a list of tokens.
String astSubstring(String str, int start, [int? end]) {
  end ??= start + 1;
  // Grapheme clusters, so a column counts what a reader sees as one
  // character (package:characters, Unicode 16; the copy of
  // grapheme_splitter this replaced implemented Unicode 10).
  return str.substring(start).characters.take(end - start).toString();
}

/// Tokenizes a JSON string into a list of tokens.
String safeSubstring(String str, int start, int end) {
  final len = str.length;
  if (len > start) {
    final int lastIndex = min(len, end);
    return str.substring(start, lastIndex);
  }
  return '';
}

/// Tokenizes a JSON string into a list of tokens.
String unexpectedSymbol(String symbol, String source, int line, int column) {
  final sourceOrEmpty = source != '' ? '$source:' : '';
  final positionStr = '$sourceOrEmpty$line:$column';
  return 'Unexpected symbol <$symbol> at $positionStr';
}

/// Tokenizes a JSON string into a list of tokens.
String unexpectedEnd() => 'Unexpected end of input';

/// Tokenizes a JSON string into a list of tokens.
String unexpectedToken(String token, String source, int line, int column) {
  final sourceOrEmpty = source != '' ? '$source:' : '';
  final positionStr = '$sourceOrEmpty$line:$column';
  return 'Unexpected token <$token> at $positionStr';
}

/// Tokenizes a JSON string into a list of tokens.
ValueIndex<ObjectNode>? parseObject(
  String input,
  List<Token> tokenList,
  int oldIndex,
  Settings settings,
  String path,
) {
  if (oldIndex >= tokenList.length ||
      tokenList[oldIndex].type != TokenType.LEFT_BRACE) {
    return null;
  }
  _enter(input, tokenList[oldIndex], settings);
  try {
    return _parseObject(input, tokenList, oldIndex, settings, path);
  } finally {
    settings._depth--;
  }
}

ValueIndex<ObjectNode>? _parseObject(
  String input,
  List<Token> tokenList,
  int oldIndex,
  Settings settings,
  String path,
) {
  var index = oldIndex;
  late Token startToken;
  final object = ObjectNode(path: path);
  var state = _ObjectState._START_;

  while (index < tokenList.length) {
    final token = tokenList[index];

    switch (state) {
      case _ObjectState._START_:
        if (token.type == TokenType.LEFT_BRACE) {
          startToken = token;
          state = _ObjectState.OPEN_OBJECT;
          index++;
        } else {
          return null;
        }

      case _ObjectState.OPEN_OBJECT:
        if (token.type == TokenType.RIGHT_BRACE) {
          if (settings.loc) {
            final src = settings.source ?? '';
            object.loc = ValidationLocation.create(
              startToken.loc!.start.line,
              startToken.loc!.start.column,
              startToken.loc!.start.offset,
              token.loc!.end.line,
              token.loc!.end.column,
              token.loc!.end.offset,
              src,
            );
          }
          return ValueIndex<ObjectNode>(object, index + 1);
        } else {
          final property = parseProperty(
            input,
            tokenList,
            index,
            settings,
            '$path.',
          );
          if (property != null) {
            property.value.parent = object;
            object.children.add(property.value);
            state = _ObjectState.PROPERTY;
            index = property.index;
          } else {
            final src = settings.source ?? '';
            final msg = unexpectedToken(
              astSubstring(
                input,
                token.loc!.start.offset,
                token.loc!.end.offset,
              ),
              src,
              token.loc!.start.line,
              token.loc!.start.column,
            );
            throw JSONASTException(
              msg,
              input,
              src,
              token.loc!.start.line,
              token.loc!.start.column,
            );
          }
        }

      case _ObjectState.PROPERTY:
        if (token.type == TokenType.RIGHT_BRACE) {
          final src = settings.source ?? '';
          object.loc = ValidationLocation.create(
            startToken.loc!.start.line,
            startToken.loc!.start.column,
            startToken.loc!.start.offset,
            token.loc!.end.line,
            token.loc!.end.column,
            token.loc!.end.offset,
            src,
          );
          return ValueIndex<ObjectNode>(object, index + 1);
        } else if (token.type == TokenType.COMMA) {
          state = _ObjectState.COMMA;
          index++;
        } else if (settings.json5 && token.type == TokenType.STRING) {
          // HL7's JsonParser.next: with allowNoComma, a name where the
          // comma belongs starts the next property.
          final property = parseProperty(
            input,
            tokenList,
            index,
            settings,
            '$path.',
          );
          if (property == null) {
            throw _unexpected(input, token, settings);
          }
          property.value
            ..parent = object
            ..noComma = true;
          _inheritNoComma(property.value.value);
          index = property.index;
          object.children.add(property.value);
        } else {
          final src = settings.source ?? '';
          final msg = unexpectedToken(
            astSubstring(input, token.loc!.start.offset, token.loc!.end.offset),
            src,
            token.loc!.start.line,
            token.loc!.start.column,
          );
          throw JSONASTException(
            msg,
            input,
            src,
            token.loc!.start.line,
            token.loc!.start.column,
          );
        }

      case _ObjectState.COMMA:
        if (settings.json5 && token.type == TokenType.RIGHT_BRACE) {
          // HL7's JsonParser.next: with allowNoComma, a close after the
          // comma ends the object, which records the comma.
          final comma = tokenList[index - 1].loc!.start;
          object
            ..extraComma = Loc(line: comma.line, column: comma.column)
            ..loc = ValidationLocation.create(
              startToken.loc!.start.line,
              startToken.loc!.start.column,
              startToken.loc!.start.offset,
              token.loc!.end.line,
              token.loc!.end.column,
              token.loc!.end.offset,
              settings.source ?? '',
            );
          return ValueIndex<ObjectNode>(object, index + 1);
        }
        final property = parseProperty(
          input,
          tokenList,
          index,
          settings,
          '$path.',
        );
        if (property != null) {
          property.value.parent = object; // Set parent reference
          index = property.index;
          object.children.add(property.value);
          state = _ObjectState.PROPERTY;
        } else {
          final src = settings.source ?? '';
          final msg = unexpectedToken(
            astSubstring(input, token.loc!.start.offset, token.loc!.end.offset),
            src,
            token.loc!.start.line,
            token.loc!.start.column,
          );
          throw JSONASTException(
            msg,
            input,
            src,
            token.loc!.start.line,
            token.loc!.start.column,
          );
        }
    }
  }
  throw errorEof(input, tokenList, settings);
}

/// Tokenizes a JSON string into a list of tokens.
ValueIndex<PropertyNode>? parseProperty(
  String input,
  List<Token> tokenList,
  int oldIndex,
  Settings settings,
  String path,
) {
  var index = oldIndex;
  late Token startToken;
  final property = PropertyNode(path: path);
  var state = _PropertyState._START_;

  while (index < tokenList.length) {
    final token = tokenList[index];

    switch (state) {
      case _PropertyState._START_:
        if (token.type == TokenType.STRING) {
          final value = token.value; // Use token.value directly
          if (value == null) {
            return null;
          }
          final key =
              ValueNode(value, token.value)
                ..loc = token.loc
                ..parent = property;
          startToken = token;
          property
            ..key = key
            ..path = '$path$value'
            ..unquotedName = token.unquoted;
          state = _PropertyState.KEY;
          index++;
        } else {
          return null;
        }

      case _PropertyState.KEY:
        if (token.type == TokenType.COLON) {
          state = _PropertyState.COLON;
          index++;
        } else {
          final src = settings.source ?? '';
          final msg = unexpectedToken(
            astSubstring(input, token.loc!.start.offset, token.loc!.end.offset),
            src,
            token.loc!.start.line,
            token.loc!.start.column,
          );
          throw JSONASTException(
            msg,
            input,
            src,
            token.loc!.start.line,
            token.loc!.start.column,
          );
        }

      case _PropertyState.COLON:
        final value = _parseValue(
          input,
          tokenList,
          index,
          settings,
          property.path,
        );
        value.value.parent = property; // Set parent reference
        property.value = value.value as Node?;
        final src = settings.source ?? '';
        property.loc = ValidationLocation.create(
          startToken.loc!.start.line,
          startToken.loc!.start.column,
          startToken.loc!.start.offset,
          value.value.loc.end.line as int,
          value.value.loc.end.column as int,
          value.value.loc.end.offset as int,
          src,
        );
        return ValueIndex<PropertyNode>(property, value.index);
    }
  }
  return null;
}

/// Tokenizes a JSON string into a list of tokens.
ValueIndex<ArrayNode>? parseArray(
  String input,
  List<Token> tokenList,
  int oldIndex,
  Settings settings,
  String path,
) {
  if (oldIndex >= tokenList.length ||
      tokenList[oldIndex].type != TokenType.LEFT_BRACKET) {
    return null;
  }
  _enter(input, tokenList[oldIndex], settings);
  try {
    return _parseArray(input, tokenList, oldIndex, settings, path);
  } finally {
    settings._depth--;
  }
}

ValueIndex<ArrayNode>? _parseArray(
  String input,
  List<Token> tokenList,
  int oldIndex,
  Settings settings,
  String path,
) {
  var index = oldIndex;
  late Token startToken;
  final array = ArrayNode(path: path);
  var state = _ArrayState._START_;
  Token token;
  while (index < tokenList.length) {
    token = tokenList[index];
    switch (state) {
      case _ArrayState._START_:
        if (token.type == TokenType.LEFT_BRACKET) {
          startToken = token;
          state = _ArrayState.OPEN_ARRAY;
          index++;
        } else {
          return null;
        }

      case _ArrayState.OPEN_ARRAY:
        if (token.type == TokenType.RIGHT_BRACKET) {
          final src = settings.source ?? '';
          array.loc = ValidationLocation.create(
            startToken.loc!.start.line,
            startToken.loc!.start.column,
            startToken.loc!.start.offset,
            token.loc!.end.line,
            token.loc!.end.column,
            token.loc!.end.offset,
            src,
          );
          return ValueIndex<ArrayNode>(array, index + 1);
        } else {
          final value = _parseValue(
            input,
            tokenList,
            index,
            settings,
            '$path[${array.children.length}]',
          );
          value.value.parent = array; // Set parent reference
          index = value.index;
          array.children.add(value.value as Node);
          state = _ArrayState.VALUE;
        }

      case _ArrayState.VALUE:
        if (token.type == TokenType.RIGHT_BRACKET) {
          final src = settings.source ?? '';
          array.loc = ValidationLocation.create(
            startToken.loc!.start.line,
            startToken.loc!.start.column,
            startToken.loc!.start.offset,
            token.loc!.end.line,
            token.loc!.end.column,
            token.loc!.end.offset,
            src,
          );
          return ValueIndex<ArrayNode>(array, index + 1);
        } else if (token.type == TokenType.COMMA) {
          state = _ArrayState.COMMA;
          index++;
        } else if (settings.json5 && _startsValue(token.type)) {
          // HL7's JsonParser.next: with allowNoComma, a value where the
          // comma belongs is the next item (which HL7 does not report).
          final value = _parseValue(
            input,
            tokenList,
            index,
            settings,
            '$path[${array.children.length}]',
          );
          value.value.parent = array;
          index = value.index;
          array.children.add(value.value as Node);
          _inheritNoComma(value.value as Node);
        } else {
          final src = settings.source ?? '';
          final msg = unexpectedToken(
            astSubstring(input, token.loc!.start.offset, token.loc!.end.offset),
            src,
            token.loc!.start.line,
            token.loc!.start.column,
          );
          throw JSONASTException(
            msg,
            input,
            src,
            token.loc!.start.line,
            token.loc!.start.column,
          );
        }

      case _ArrayState.COMMA:
        if (settings.json5 && token.type == TokenType.RIGHT_BRACKET) {
          // HL7's JsonParser.next: a close after the comma ends the array,
          // which records the comma.
          final comma = tokenList[index - 1].loc!.start;
          array
            ..extraComma = Loc(line: comma.line, column: comma.column)
            ..loc = ValidationLocation.create(
              startToken.loc!.start.line,
              startToken.loc!.start.column,
              startToken.loc!.start.offset,
              token.loc!.end.line,
              token.loc!.end.column,
              token.loc!.end.offset,
              settings.source ?? '',
            );
          return ValueIndex<ArrayNode>(array, index + 1);
        }
        final value = _parseValue(
          input,
          tokenList,
          index,
          settings,
          '$path[${array.children.length}]',
        );
        value.value.parent = array; // Set parent reference
        index = value.index;
        array.children.add(value.value as Node);
        state = _ArrayState.VALUE;
    }
  }
  throw errorEof(input, tokenList, settings);
}

/// Tokenizes a JSON string into a list of tokens.
ValueIndex<LiteralNode>? parseLiteral(
  String input,
  List<Token> tokenList,
  int index,
  Settings settings,
  String path,
) {
  final token = tokenList[index];
  Object? value;

  switch (token.type) {
    case TokenType.STRING:
      value = token.value; // Use token.value directly
      if (value == null) {
        return null;
      }
    case TokenType.NUMBER:
      if (token.value != null) {
        value = int.tryParse(token.value!);
        value ??= double.tryParse(token.value!);
      }
    case TokenType.TRUE:
      value = true;
    case TokenType.FALSE:
      value = false;
    case TokenType.NULL:
      value = null;
    case TokenType.COLON:
    case TokenType.COMMA:
    case TokenType.LEFT_BRACE:
    case TokenType.RIGHT_BRACE:
    case TokenType.LEFT_BRACKET:
    case TokenType.RIGHT_BRACKET:
    case null:
      return null;
  }

  final literal =
      LiteralNode(value, token.value, path: path)
        ..loc = token.loc
        ..unquoted = token.unquoted;
  return ValueIndex<LiteralNode>(literal, index + 1);
}

// ignore: camel_case_types
typedef _parserFun =
    ValueIndex<dynamic>? Function(
      String input,
      List<Token> tokenList,
      int index,
      Settings settings,
      String path,
    );

List<_parserFun> _parsersList = <_parserFun>[
  parseLiteral,
  parseObject,
  parseArray,
];

ValueIndex<dynamic>? _findValueIndex(
  String input,
  List<Token> tokenList,
  int index,
  Settings settings,
  String path,
) {
  for (final parser in _parsersList) {
    final valueIndex = parser(input, tokenList, index, settings, path);
    if (valueIndex != null) {
      return valueIndex;
    }
  }
  return null;
}

ValueIndex<dynamic> _parseValue(
  String input,
  List<Token> tokenList,
  int index,
  Settings settings,
  String path,
) {
  final token = tokenList[index];
  final value = _findValueIndex(input, tokenList, index, settings, path);

  if (value != null) {
    return value;
  } else {
    final src = settings.source ?? '';
    final msg = unexpectedToken(
      astSubstring(input, token.loc!.start.offset, token.loc!.end.offset),
      src,
      token.loc!.start.line,
      token.loc!.start.column,
    );
    throw JSONASTException(
      msg,
      input,
      src,
      token.loc!.start.line,
      token.loc!.start.column,
    );
  }
}

/// Tokenizes a JSON string into a list of tokens.
Node parse(String input, Settings settings, String path) {
  final comments = <JsonComment>[];
  final tokenList = tokenize(input, settings, comments);

  if (tokenList.isEmpty) {
    throw errorEof(input, tokenList, settings);
  }
  settings._depth = 0;

  final value = _parseValue(input, tokenList, 0, settings, path);

  if (value.index == tokenList.length) {
    final node = value.value as Node;
    if (comments.isNotEmpty) {
      _giveComments(node, comments, tokenList, input.length);
    }
    return node;
  }

  final token = tokenList[value.index];
  final src = settings.source ?? '';
  final msg = unexpectedToken(
    astSubstring(input, token.loc!.start.offset, token.loc!.end.offset),
    src,
    token.loc!.start.line,
    token.loc!.start.column,
  );
  throw JSONASTException(
    msg,
    input,
    src,
    token.loc!.start.line,
    token.loc!.start.column,
  );
}

/// The error for an unexpected [token].
JSONASTException _unexpected(String input, Token token, Settings settings) {
  final src = settings.source ?? '';
  return JSONASTException(
    unexpectedToken(
      astSubstring(input, token.loc!.start.offset, token.loc!.end.offset),
      src,
      token.loc!.start.line,
      token.loc!.start.column,
    ),
    input,
    src,
    token.loc!.start.line,
    token.loc!.start.column,
  );
}

/// Marks the first property of [value] and of each first value inside it
/// as following no comma: HL7's JsonParser sets itemNoComma when the comma
/// is missing and clears it only once an item has been read, so the first
/// property of an object (or of the first object in an array) given where
/// the comma was missing is recorded as missing one too (validator_cli
/// 7.0.10: `"id": "x" "_id": {"extension": [{"url": ...` reports at
/// Patient, Patient.id and Patient.id.extension[0]).
void _inheritNoComma(Node? value) {
  var node = value;
  while (true) {
    switch (node) {
      case ObjectNode(:final children) when children.isNotEmpty:
        children.first.noComma = true;
        node = children.first.value;
      case ArrayNode(:final children) when children.isNotEmpty:
        node = children.first;
      default:
        return;
    }
  }
}

/// Whether a token of [type] starts a value (HL7's
/// JsonLexer.TokenType.isValueType).
bool _startsValue(TokenType? type) => switch (type) {
  TokenType.LEFT_BRACE ||
  TokenType.LEFT_BRACKET ||
  TokenType.STRING ||
  TokenType.NUMBER ||
  TokenType.TRUE ||
  TokenType.FALSE ||
  TokenType.NULL => true,
  _ => false,
};

/// Counts one more object or array open at [token], refusing it past
/// [Settings.maxDepth] as HL7's JsonParser refuses a readObject or
/// readArray past MAX_JSON_DEPTH: when the parse reaches it, so an earlier
/// syntax error is the one reported.
void _enter(String input, Token token, Settings settings) {
  settings._depth++;
  final max = settings.maxDepth;
  if (max != null && settings._depth > max) {
    settings._depth--;
    final src = settings.source ?? '';
    throw JSONASTException(
      'Exceeded maximum JSON nesting depth of $max',
      input,
      src,
      token.loc!.start.line,
      token.loc!.start.column,
    );
  }
}

/// Gives each of [comments] to the value HL7's JSON parser gives it
/// (JsonLexer.takeComments, called as each JsonElement is made): values
/// are made in document order, each taking the comments read so far. Its
/// lexer reads one token ahead of an object or array (made at its `{` or
/// `[`) and two ahead of a primitive (made once the token after it is
/// read), so a comment just after a primitive is that primitive's. A
/// comment no value is made after (before the last `}`, or after it) is
/// no value's.
void _giveComments(
  Node root,
  List<JsonComment> comments,
  List<Token> tokenList,
  int length,
) {
  // Where the token after the one at [offset] starts.
  int afterToken(int endOffset) {
    var lo = 0;
    var hi = tokenList.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (tokenList[mid].loc!.start.offset < endOffset) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo < tokenList.length ? tokenList[lo].loc!.start.offset : length;
  }

  var next = 0;
  final stack = <Node>[root];
  while (stack.isNotEmpty && next < comments.length) {
    final node = stack.removeLast();
    final loc = node.loc;
    if (loc == null) continue;
    final horizon =
        node is LiteralNode ? afterToken(loc.end.offset) : loc.start.offset;
    while (next < comments.length && comments[next].offset < horizon) {
      node.comments.add(comments[next++]);
    }
    switch (node) {
      case ObjectNode(:final children):
        for (var i = children.length - 1; i >= 0; i--) {
          final value = children[i].value;
          if (value != null) stack.add(value);
        }
      case ArrayNode(:final children):
        for (var i = children.length - 1; i >= 0; i--) {
          stack.add(children[i]);
        }
      default:
    }
  }
}

/// Tokenizes a JSON string into a list of tokens.
JSONASTException errorEof(
  String input,
  List<dynamic> tokenList,
  Settings settings,
) {
  final loc =
      tokenList.isNotEmpty
          ? tokenList.last.loc.end as Loc
          : const Loc(line: 1, column: 1);
  final src = settings.source ?? '';
  return JSONASTException(unexpectedEnd(), input, src, loc.line, loc.column);
}

// ignore: camel_case_types
typedef _tokenParser =
    Token? Function(
      String input,
      int index,
      int line,
      int column,
    );

List<_tokenParser> _parsers = <_tokenParser>[
  parseChar,
  parseKeyword,
  parseString,
  parseNumber,
];

Token? _parseToken(String input, int index, int line, int column) {
  for (final parser in _parsers) {
    final token = parser(input, index, line, column);
    if (token != null) {
      return token;
    }
  }
  return null;
}

/// Tokenizes a JSON string into a list of tokens.
class Position {
  /// Constructor for the [Position] class.
  Position(this.index, this.line, this.column);

  /// The character offset.
  final int index;

  /// The line number.
  final int line;

  /// The column number.
  final int column;
}

/// Tokenizes a JSON string into a list of tokens.
Position? parseWhitespace(
  String input,
  int oldIndex,
  int oldLine,
  int oldColumn,
) {
  var index = oldIndex;
  var line = oldLine;
  var column = oldColumn;
  final char = input[index];

  if (char == '\r') {
    // CR (Unix)
    index++;
    line++;
    column = 1;
    if (input.length > index && input[index] == '\n') {
      // CRLF (Windows)
      index++;
    }
  } else if (char == '\n') {
    // LF (MacOS)
    index++;
    line++;
    column = 1;
  } else if (char == '\t' || char == ' ') {
    index++;
    column++;
  } else {
    return null;
  }

  return Position(index, line, column);
}

/// Tokenizes a JSON string into a list of tokens.
Token? parseChar(String input, int index, int line, int column) {
  final char = input[index];
  if (punctuatorTokensMap.containsKey(char)) {
    final tokenType = punctuatorTokensMap[char];
    return Token(tokenType, line, column + 1, index + 1, null);
  }

  return null;
}

/// A word HL7's JsonLexer reads without quotes (lenient parsing,
/// [Settings.json5]): a letter (A-Z, a-z, its Utilities.isAlphabetic) or
/// `_`, then letters, digits, `_`, `.` and `-`. `true`, `false` and `null`
/// are those values; any other word is a string not in quotes.
Token? parseWord(String input, int index, int line, int column) {
  bool letter(int c) =>
      (c >= 0x61 && c <= 0x7a) || (c >= 0x41 && c <= 0x5a) || c == 0x5f;
  bool digit(int c) => c >= 0x30 && c <= 0x39;
  if (!letter(input.codeUnitAt(index))) return null;
  var end = index + 1;
  while (end < input.length) {
    final c = input.codeUnitAt(end);
    if (!(letter(c) || digit(c) || c == 0x2e || c == 0x2d)) break;
    end++;
  }
  final word = input.substring(index, end);
  final keyword = keywordTokensMap[word];
  return Token(
    keyword ?? TokenType.STRING,
    line,
    column + (end - index),
    end,
    word,
  )..unquoted = keyword == null;
}

/// Tokenizes a JSON string into a list of tokens.
Token? parseKeyword(String input, int index, int line, int column) {
  final entries = keywordTokensMap.entries;
  for (final entry in entries) {
    final keyLen = entry.key.length;
    final nextLen = index + keyLen;
    final lastIndex = nextLen > input.length ? input.length : nextLen;
    if (safeSubstring(input, index, lastIndex) == entry.key) {
      return Token(entry.value, line, column + keyLen, lastIndex, entry.key);
    }
  }

  return null;
}

/// Tokenizes a JSON string into a list of tokens.
Token? parseString(String input, int oldIndex, int line, int column) {
  var index = oldIndex;
  final startIndex = index;
  var state = _StringState._START_;
  final stringBuffer = StringBuffer();

  while (index < input.length) {
    final char = input[index];

    switch (state) {
      case _StringState._START_:
        if (char == '"') {
          index++;
          state = _StringState.START_QUOTE_OR_CHAR;
        } else {
          return null;
        }

      case _StringState.START_QUOTE_OR_CHAR:
        if (char == r'\') {
          index++;
          state = _StringState.ESCAPE;
        } else if (char == '"') {
          index++;
          // A line break written raw inside the string starts a new line,
          // as HL7's JsonLexer counts each '\n' (getNextChar).
          final lastBreak = input.lastIndexOf('\n', index - 1);
          final breaks =
              lastBreak < startIndex
                  ? 0
                  : '\n'.allMatches(input.substring(startIndex, index)).length;
          return Token(
            TokenType.STRING,
            line + breaks,
            breaks == 0 ? column + (index - startIndex) : index - lastBreak,
            index,
            stringBuffer.toString(),
          );
        } else {
          stringBuffer.write(char);
          index++;
        }

      case _StringState.ESCAPE:
        // RFC 8259 section 7: an escape stands for the character it names.
        // The letter itself was written (`\n` read as "n", `\u00e9` as
        // "00e9"), so a narrative's line breaks and every escaped
        // character reached the checks as other text.
        if (escapes.containsKey(char)) {
          index++;
          if (char == 'u') {
            if (index + 4 > input.length) return null;
            final hex = input.substring(index, index + 4);
            if (!hex.split('').every(isHex)) return null;
            stringBuffer.writeCharCode(int.parse(hex, radix: 16));
            index += 4;
          } else {
            stringBuffer.write(switch (char) {
              'b' => '\b',
              'f' => '\f',
              'n' => '\n',
              'r' => '\r',
              't' => '\t',
              _ => char,
            });
          }
          state = _StringState.START_QUOTE_OR_CHAR;
        } else {
          return null;
        }
    }
  }
  return null;
}

/// Tokenizes a JSON string into a list of tokens.
Token? parseNumber(String input, int oldIndex, int line, int column) {
  var index = oldIndex;
  final startIndex = index;
  var passedValueIndex = index;
  var state = _NumberState._START_;

  iterator:
  while (index < input.length) {
    final char = input[index];

    switch (state) {
      case _NumberState._START_:
        if (char == '-') {
          state = _NumberState.MINUS;
        } else if (char == '0') {
          passedValueIndex = index + 1;
          state = _NumberState.ZERO;
        } else if (isDigit1to9(char)) {
          passedValueIndex = index + 1;
          state = _NumberState.DIGIT;
        } else {
          return null;
        }

      case _NumberState.MINUS:
        if (char == '0') {
          passedValueIndex = index + 1;
          state = _NumberState.ZERO;
        } else if (isDigit1to9(char)) {
          passedValueIndex = index + 1;
          state = _NumberState.DIGIT;
        } else {
          return null;
        }

      case _NumberState.ZERO:
        if (char == '.') {
          state = _NumberState.POINT;
        } else if (isExp(char)) {
          state = _NumberState.EXP;
        } else {
          break iterator;
        }

      case _NumberState.DIGIT:
        if (isDigit(char)) {
          passedValueIndex = index + 1;
        } else if (char == '.') {
          state = _NumberState.POINT;
        } else if (isExp(char)) {
          state = _NumberState.EXP;
        } else {
          break iterator;
        }

      case _NumberState.POINT:
        if (isDigit(char)) {
          passedValueIndex = index + 1;
          state = _NumberState.DIGIT_FRACTION;
        } else {
          break iterator;
        }

      case _NumberState.DIGIT_FRACTION:
        if (isDigit(char)) {
          passedValueIndex = index + 1;
        } else if (isExp(char)) {
          state = _NumberState.EXP;
        } else {
          break iterator;
        }

      case _NumberState.EXP:
        if (char == '+' || char == '-') {
          state = _NumberState.EXP_DIGIT_OR_SIGN;
        } else if (isDigit(char)) {
          passedValueIndex = index + 1;
          state = _NumberState.EXP_DIGIT_OR_SIGN;
        } else {
          break iterator;
        }

      case _NumberState.EXP_DIGIT_OR_SIGN:
        if (isDigit(char)) {
          passedValueIndex = index + 1;
        } else {
          break iterator;
        }
    }

    index++;
  }

  if (passedValueIndex > 0) {
    return Token(
      TokenType.NUMBER,
      line,
      column + (passedValueIndex - startIndex),
      passedValueIndex,
      safeSubstring(input, startIndex, passedValueIndex),
    );
  }

  return null;
}

/// Tokenizes a JSON string into a list of tokens.
///
/// Read leniently ([Settings.json5]), `//` comments are skipped, each added
/// to [comments] when given, and a word not in quotes is a string.
List<Token> tokenize(
  String input,
  Settings settings, [
  List<JsonComment>? comments,
]) {
  var line = 1;
  var column = 1;
  var index = 0;
  final tokens = <Token>[];

  while (index < input.length) {
    final whitespace = parseWhitespace(input, index, line, column);
    if (whitespace != null) {
      index = whitespace.index;
      line = whitespace.line;
      column = whitespace.column;
      continue;
    }

    // HL7's JsonLexer.next: a comment runs from `//` to the end of the
    // line, which is then read as whitespace.
    if (settings.json5 && input.startsWith('//', index)) {
      var end = index + 2;
      while (end < input.length && input[end] != '\r' && input[end] != '\n') {
        end++;
      }
      comments?.add(
        JsonComment(
          line,
          column,
          index,
          input.substring(index + 2, end).trim(),
        ),
      );
      column += end - index;
      index = end;
      continue;
    }

    final token =
        (settings.json5 ? parseWord(input, index, line, column) : null) ??
        _parseToken(input, index, line, column);

    if (token != null) {
      final src = settings.source ?? '';
      token.loc = ValidationLocation.create(
        line,
        column,
        index,
        token.line,
        token.column,
        token.index,
        src,
      );
      tokens.add(token);
      index = token.index;
      line = token.line;
      column = token.column;
    } else {
      final src = settings.source ?? '';
      final msg = unexpectedSymbol(
        astSubstring(input, index, index + 1),
        src,
        line,
        column,
      );
      throw JSONASTException(msg, input, src, line, column);
    }
  }
  return tokens;
}

// HELPERS

/// Tokenizes a JSON string into a list of tokens.
bool isDigit1to9(String char) {
  final charCode = char.codeUnitAt(0);
  return charCode >= '1'.codeUnitAt(0) && charCode <= '9'.codeUnitAt(0);
}

/// Tokenizes a JSON string into a list of tokens.
bool isDigit(String char) {
  final charCode = char.codeUnitAt(0);
  return charCode >= '0'.codeUnitAt(0) && charCode <= '9'.codeUnitAt(0);
}

/// Tokenizes a JSON string into a list of tokens.
bool isHex(String char) {
  final charCode = char.codeUnitAt(0);
  return isDigit(char) ||
      (charCode >= 'a'.codeUnitAt(0) && charCode <= 'f'.codeUnitAt(0)) ||
      (charCode >= 'A'.codeUnitAt(0) && charCode <= 'F'.codeUnitAt(0));
}

/// Tokenizes a JSON string into a list of tokens.
bool isExp(String char) {
  return char == 'e' || char == 'E';
}

/// Tokenizes a JSON string into a list of tokens.
final Map<String, int> escapes = <String, int>{
  '"': 0, // Quotation mask
  r'\': 1, // Reverse solidus
  '/': 2, // Solidus
  'b': 3, // Backspace
  'f': 4, // Form feed
  'n': 5, // New line
  'r': 6, // Carriage return
  't': 7, // Horizontal tab
  'u': 8, // 4 hexadecimal digits
};
