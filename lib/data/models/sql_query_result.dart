class SqlResultSet {
  const SqlResultSet({
    required this.columns,
    required this.rows,
    this.affectedRows,
    this.truncated = false,
    this.batchNumber = 1,
    this.resultNumber = 1,
  });

  final List<String> columns;
  final List<Map<String, dynamic>> rows;
  final int? affectedRows;
  final bool truncated;
  final int batchNumber;
  final int resultNumber;

  int get rowCount => rows.length;
}

class SqlQueryResult {
  const SqlQueryResult({
    required this.columns,
    required this.rows,
    required this.elapsed,
    this.truncated = false,
    this.resultSets = const [],
    this.totalAffectedRows = 0,
    this.batchCount = 1,
  });

  /// Compatibility view of the first row-producing result set.
  final List<String> columns;
  final List<Map<String, dynamic>> rows;
  final Duration elapsed;
  final bool truncated;
  final List<SqlResultSet> resultSets;
  final int totalAffectedRows;
  final int batchCount;

  List<SqlResultSet> get allResultSets {
    if (resultSets.isNotEmpty) return resultSets;
    if (columns.isEmpty && rows.isEmpty) return const [];
    return [
      SqlResultSet(
        columns: columns,
        rows: rows,
        truncated: truncated,
      ),
    ];
  }

  int get totalRowCount =>
      allResultSets.fold<int>(0, (total, set) => total + set.rows.length);

  bool get hasTruncatedResults =>
      truncated || allResultSets.any((set) => set.truncated);

  factory SqlQueryResult.fromRows(
    List<Map<String, dynamic>> rows, {
    required Duration elapsed,
    bool truncated = false,
  }) {
    final columns = rows.isEmpty
        ? <String>[]
        : rows.first.keys.map((key) => key.toString()).toList();
    final resultSet = SqlResultSet(
      columns: columns,
      rows: rows,
      truncated: truncated,
    );

    return SqlQueryResult(
      columns: columns,
      rows: rows,
      elapsed: elapsed,
      truncated: truncated,
      resultSets: columns.isEmpty ? const [] : [resultSet],
    );
  }

  factory SqlQueryResult.fromResultSets(
    List<SqlResultSet> resultSets, {
    required Duration elapsed,
    required int totalAffectedRows,
    required int batchCount,
  }) {
    final first = resultSets.firstWhere(
      (set) => set.columns.isNotEmpty,
      orElse: () => const SqlResultSet(columns: [], rows: []),
    );
    return SqlQueryResult(
      columns: first.columns,
      rows: first.rows,
      elapsed: elapsed,
      truncated: resultSets.any((set) => set.truncated),
      resultSets: List.unmodifiable(resultSets),
      totalAffectedRows: totalAffectedRows,
      batchCount: batchCount,
    );
  }
}
