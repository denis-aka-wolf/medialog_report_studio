class SqlQueryResult {
  const SqlQueryResult({
    required this.columns,
    required this.rows,
    required this.elapsed,
    this.truncated = false,
  });

  final List<String> columns;
  final List<Map<String, dynamic>> rows;
  final Duration elapsed;
  final bool truncated;

  factory SqlQueryResult.fromRows(
    List<Map<String, dynamic>> rows, {
    required Duration elapsed,
    bool truncated = false,
  }) {
    final columns = rows.isEmpty
        ? <String>[]
        : rows.first.keys.map((key) => key.toString()).toList();

    return SqlQueryResult(
      columns: columns,
      rows: rows,
      elapsed: elapsed,
      truncated: truncated,
    );
  }
}
