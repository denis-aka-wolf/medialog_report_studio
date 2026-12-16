class SqlQueryResult {
  const SqlQueryResult({
    required this.columns,
    required this.rows,
    required this.elapsed,
  });

  final List<String> columns;
  final List<Map<String, dynamic>> rows;
  final Duration elapsed;

  factory SqlQueryResult.fromRows(
    List<Map<String, dynamic>> rows, {
    required Duration elapsed,
  }) {
    final columns = rows.isEmpty
        ? <String>[]
        : rows.first.keys.map((key) => key.toString()).toList();

    return SqlQueryResult(
      columns: columns,
      rows: rows,
      elapsed: elapsed,
    );
  }
}
