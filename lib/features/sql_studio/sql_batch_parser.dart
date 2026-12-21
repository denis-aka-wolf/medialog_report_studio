/// SQL Server Management Studio-style batch separator parser.
///
/// GO is a client-side directive, not a Transact-SQL statement. A directive
/// must occupy its own line and may optionally specify a repeat count.
class SqlBatch {
  const SqlBatch({required this.sql, this.repeatCount = 1});

  final String sql;
  final int repeatCount;
}

class SqlBatchParser {
  static final RegExp _goDirective = RegExp(
    r'^GO(?:[ \t]+([0-9]+))?[ \t]*(?:(?:--.*)|(?:/\*.*\*/[ \t]*))?$',
    caseSensitive: false,
  );

  static List<SqlBatch> split(String source) {
    final batches = <SqlBatch>[];
    final buffer = StringBuffer();
    var state = _LexicalState.normal;
    var blockCommentDepth = 0;

    final lines = source.split(RegExp(r'\r?\n'));
    for (final line in lines) {
      final canRecognizeDirective =
          state == _LexicalState.normal && blockCommentDepth == 0;
      final directive =
          canRecognizeDirective ? _goDirective.firstMatch(line.trim()) : null;

      if (directive != null) {
        final repeatText = directive.group(1);
        final repeatCount = repeatText == null ? 1 : int.parse(repeatText);
        if (repeatCount < 1) {
          throw const FormatException(
            'GO repeat count must be greater than zero.',
          );
        }
        final sql = buffer.toString().trim();
        if (sql.isNotEmpty) {
          batches.add(SqlBatch(sql: sql, repeatCount: repeatCount));
        }
        buffer.clear();
        continue;
      }

      buffer.writeln(line);
      for (var index = 0; index < line.length; index++) {
        final char = line[index];
        final next = index + 1 < line.length ? line[index + 1] : '';

        switch (state) {
          case _LexicalState.normal:
            if (char == "'") {
              state = _LexicalState.singleQuotedString;
            } else if (char == '"') {
              state = _LexicalState.doubleQuotedIdentifier;
            } else if (char == '[') {
              state = _LexicalState.bracketIdentifier;
            } else if (char == '-' && next == '-') {
              state = _LexicalState.lineComment;
              index++;
            } else if (char == '/' && next == '*') {
              state = _LexicalState.blockComment;
              blockCommentDepth = 1;
              index++;
            }
            break;
          case _LexicalState.singleQuotedString:
            if (char == "'" && next == "'") {
              index++;
            } else if (char == "'") {
              state = _LexicalState.normal;
            }
            break;
          case _LexicalState.doubleQuotedIdentifier:
            if (char == '"' && next == '"') {
              index++;
            } else if (char == '"') {
              state = _LexicalState.normal;
            }
            break;
          case _LexicalState.bracketIdentifier:
            if (char == ']' && next == ']') {
              index++;
            } else if (char == ']') {
              state = _LexicalState.normal;
            }
            break;
          case _LexicalState.lineComment:
            break;
          case _LexicalState.blockComment:
            if (char == '/' && next == '*') {
              blockCommentDepth++;
              index++;
            } else if (char == '*' && next == '/') {
              blockCommentDepth--;
              index++;
              if (blockCommentDepth == 0) {
                state = _LexicalState.normal;
              }
            }
            break;
        }
      }
      if (state == _LexicalState.lineComment) {
        state = _LexicalState.normal;
      }
    }

    final trailingSql = buffer.toString().trim();
    if (trailingSql.isNotEmpty) {
      batches.add(SqlBatch(sql: trailingSql));
    }
    return batches;
  }
}

enum _LexicalState {
  normal,
  singleQuotedString,
  doubleQuotedIdentifier,
  bracketIdentifier,
  lineComment,
  blockComment,
}
