/// Lightweight, token-aware formatter for common SQL Server statements.
/// It changes keyword casing and clause line breaks without rewriting literals,
/// quoted identifiers or comments.
class SqlFormatter {
  static const _keywords = <String>{
    'select', 'distinct', 'top', 'from', 'where', 'and', 'or', 'not',
    'null', 'is', 'like', 'in', 'between', 'exists', 'as', 'on', 'join',
    'inner', 'left', 'right', 'full', 'outer', 'cross', 'apply',
    'group', 'by', 'having', 'order', 'asc', 'desc', 'union', 'all',
    'except', 'intersect', 'with', 'recursive', 'insert', 'into', 'values',
    'update', 'set', 'delete', 'merge', 'using', 'when', 'matched',
    'then', 'else', 'end', 'case', 'begin', 'commit', 'rollback',
    'transaction', 'try', 'catch', 'throw', 'return', 'declare', 'exec',
    'execute', 'create', 'alter', 'drop', 'procedure', 'function',
    'view', 'table', 'index', 'primary', 'key', 'foreign', 'references',
    'constraint', 'default', 'check', 'unique', 'identity', 'nulls',
    'go', 'print', 'use', 'if', 'while', 'break', 'continue',
    'over', 'partition', 'rows', 'range', 'current', 'row', 'preceding',
    'following', 'unbounded', 'offset', 'fetch', 'next', 'only',
  };

  static const _clauseStarts = <String>{
    'select', 'from', 'where', 'having', 'group', 'order', 'union',
    'except', 'intersect', 'insert', 'update', 'delete', 'merge',
    'with', 'begin', 'commit', 'rollback', 'declare', 'create',
    'alter', 'drop', 'exec', 'execute', 'inner', 'left', 'right', 'full',
    'cross', 'and', 'or', 'on',
  };

  static String format(String source) {
    final output = StringBuffer();
    var index = 0;
    var state = 0;
    var blockDepth = 0;
    var parenDepth = 0;

    void trimSpaces() {
      final current = output.toString();
      if (current.endsWith(' ')) {
        // StringBuffer has no removeLast, so rebuild only the small tail.
        final trimmed = current.replaceFirst(RegExp(r' +$'), '');
        output.clear();
        output.write(trimmed);
      }
    }

    void clauseBreak() {
      trimSpaces();
      final current = output.toString();
      if (current.isNotEmpty && !current.endsWith('\n')) output.write('\n');
      output.write(List.filled(parenDepth, '    ').join());
    }

    while (index < source.length) {
      final char = source[index];
      final next = index + 1 < source.length ? source[index + 1] : '';

      if (state == 1) {
        output.write(char);
        if (char == "'" && next == "'") {
          output.write(next);
          index += 2;
          continue;
        }
        if (char == "'") state = 0;
        index++;
        continue;
      }
      if (state == 2) {
        output.write(char);
        if (char == '"' && next == '"') {
          output.write(next);
          index += 2;
          continue;
        }
        if (char == '"') state = 0;
        index++;
        continue;
      }
      if (state == 3) {
        output.write(char);
        if (char == ']' && next == ']') {
          output.write(next);
          index += 2;
          continue;
        }
        if (char == ']') state = 0;
        index++;
        continue;
      }
      if (state == 4) {
        output.write(char);
        if (char == '\n') state = 0;
        index++;
        continue;
      }
      if (state == 5) {
        output.write(char);
        if (char == '/' && next == '*') {
          output.write(next);
          blockDepth++;
          index += 2;
          continue;
        }
        if (char == '*' && next == '/') {
          output.write(next);
          blockDepth--;
          index += 2;
          if (blockDepth == 0) state = 0;
          continue;
        }
        index++;
        continue;
      }

      if (char == "'") {
        state = 1;
        output.write(char);
        index++;
        continue;
      }
      if (char == '"') {
        state = 2;
        output.write(char);
        index++;
        continue;
      }
      if (char == '[') {
        state = 3;
        output.write(char);
        index++;
        continue;
      }
      if (char == '-' && next == '-') {
        state = 4;
        output.write('--');
        index += 2;
        continue;
      }
      if (char == '/' && next == '*') {
        state = 5;
        blockDepth = 1;
        output.write('/*');
        index += 2;
        continue;
      }

      if (RegExp(r'[A-Za-z_]').hasMatch(char)) {
        var end = index + 1;
        while (end < source.length &&
            RegExp(r'[A-Za-z0-9_]').hasMatch(source[end])) {
          end++;
        }
        final word = source.substring(index, end);
        final lower = word.toLowerCase();
        if (_clauseStarts.contains(lower) && output.isNotEmpty) {
          clauseBreak();
        }
        output.write(_keywords.contains(lower) ? word.toUpperCase() : word);
        index = end;
        continue;
      }

      if (char == '(') parenDepth++;
      if (char == ')') parenDepth = (parenDepth - 1).clamp(0, 1000).toInt();
      output.write(char);
      if (char == ';') {
        while (index + 1 < source.length &&
            (source[index + 1] == ' ' || source[index + 1] == '\t')) {
          index++;
        }
        if (index + 1 < source.length && source[index + 1] != '\n') {
          output.write('\n');
        }
      } else if (char == ',' && parenDepth == 0) {
        output.write('\n    ');
      }
      index++;
    }

    return output.toString().trim();
  }
}
