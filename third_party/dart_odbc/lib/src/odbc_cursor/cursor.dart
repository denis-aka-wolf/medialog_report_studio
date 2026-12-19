part 'cursor_result.dart';

/// Metadata reported by ODBC for one statement result.
///
/// `affectedRows` is null when the driver does not report a row count.
/// Represents a cursor that can pull items one at a time.
///
/// Usage example:
/// ```dart
/// try {
///   while (true) {
///     final CursorResult result = await cursor.next();
///       if (result.isDone) {
///         break;
///     }
///     final Map<String, dynamic> row = result.value!;
///     // Process row
///   }
/// } finally {
///   await cursor.close();
/// }
/// ```
/// Metadata reported by ODBC for the current statement result.
class OdbcResultSetInfo {
  const OdbcResultSetInfo({
    required this.columns,
    this.affectedRows,
  });

  final List<String> columns;
  final int? affectedRows;

  Map<String, dynamic> toMap() => {
        'columns': columns,
        'affectedRows': affectedRows,
      };

  factory OdbcResultSetInfo.fromMap(Map<String, dynamic> map) {
    return OdbcResultSetInfo(
      columns: (map['columns'] as List? ?? const []).cast<String>(),
      affectedRows: map['affectedRows'] as int?,
    );
  }
}

/// Represents a cursor that can pull items one at a time.
abstract interface class OdbcCursor {
  /// Metadata and row count for the current result.
  OdbcResultSetInfo get resultSetInfo;

  /// Advances to the next result set, or returns null when execution is done.
  /// Call this after [next] returns [CursorDone].
  Future<OdbcResultSetInfo?> nextResult();

  /// Pulls the next item.
  ///
  /// - Returns `CursorResult.item(value)` when data is available
  /// - Returns `CursorResult.done()` when exhausted
  /// - Throws on fatal errors
  Future<CursorResult> next();

  /// Cancels the cursor and releases resources.
  ///
  /// Idempotent: safe to call multiple times.
  Future<void> close();
}
