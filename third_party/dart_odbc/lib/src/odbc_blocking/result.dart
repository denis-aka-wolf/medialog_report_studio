part of 'base.dart';

extension on DartOdbcBlockingClient {
  Future<List<Map<String, dynamic>>> _getResultBulk(SQLHSTMT hStmt) async {
    final rows = <Map<String, dynamic>>[];
    final cursor = _getResult(hStmt);

    try {
      while (true) {
        final row = await cursor.next();
        if (row is CursorDone) {
          break;
        }

        rows.add((row as CursorItem).value);
      }
    } finally {
      await cursor.close();
    }

    return rows;
  }

  OdbcCursor _getResult(SQLHSTMT hStmt) {
    return _OdbcCursorImpl(odbc: this, hStmt: hStmt);
  }
}

/// Implementation of the [OdbcCursor] interface.
class _OdbcCursorImpl implements OdbcCursor {
  /// Constructor
  /// This constructor can throw [ODBCException] if there is an error
  /// while fetching the result set metadata.
  _OdbcCursorImpl({required this.odbc, required this.hStmt})
      : sql = odbc._sql,
        tryOdbc = odbc._tryOdbc {
    _readResultSetInfo();
  }

  void _readResultSetInfo() {
    columnNames.clear();
    columnTypes.clear();
    pColumnCount.value = 0;
    tryOdbc(
      sql.SQLNumResultCols(hStmt, pColumnCount),
      handle: hStmt,
      onException: FetchException(),
      beforeThrow: _close,
    );

    final columnNameCharSize = defaultBufferSize ~/ sizeOf<Uint16>();
    final pColumnNameLength = calloc<SQLSMALLINT>();
    final pColumnName = calloc<Uint16>(columnNameCharSize);
    final pDataType = calloc<SQLSMALLINT>();
    try {
      for (var i = 1; i <= pColumnCount.value; i++) {
        tryOdbc(
          sql.SQLDescribeColW(
            hStmt,
            i,
            pColumnName.cast(),
            columnNameCharSize,
            pColumnNameLength,
            pDataType,
            nullptr,
            nullptr,
            nullptr,
          ),
          handle: hStmt,
          onException: FetchException(),
          beforeThrow: _close,
        );
        final columnName = pColumnName
            .cast<Utf16>()
            .toDartString(length: pColumnNameLength.value);
        columnNames.add(columnName);
        columnTypes[columnName] = pDataType.value;
      }
    } finally {
      calloc
        ..free(pColumnName)
        ..free(pColumnNameLength)
        ..free(pDataType);
    }

    final pRowCount = calloc<SQLLEN>();
    try {
      tryOdbc(
        sql.SQLRowCount(hStmt, pRowCount),
        handle: hStmt,
        onException: FetchException(),
        beforeThrow: _close,
      );
      _resultSetInfo = OdbcResultSetInfo(
        columns: List<String>.unmodifiable(columnNames),
        affectedRows: pRowCount.value < 0 ? null : pRowCount.value,
      );
    } finally {
      calloc.free(pRowCount);
    }
  }

  OdbcResultSetInfo _resultSetInfo = const OdbcResultSetInfo(columns: []);

  @override
  OdbcResultSetInfo get resultSetInfo => _resultSetInfo;

  @override
  Future<OdbcResultSetInfo?> nextResult() async {
    if (!_isOpen()) return null;
    final status = sql.SQLMoreResults(hStmt);
    if (status == SQL_NO_DATA) {
      _close();
      return null;
    }
    tryOdbc(
      status,
      handle: hStmt,
      onException: FetchException(),
      beforeThrow: _close,
    );
    _readResultSetInfo();
    return _resultSetInfo;
  }

  final DartOdbcBlockingClient odbc;
  SQLHSTMT hStmt;

  final LibOdbc sql;
  final int Function(
    int status, {
    SQLHANDLE? handle,
    int operationType,
    void Function()? beforeThrow,
    ODBCException? onException,
  }) tryOdbc;

  final columnNames = <String>[];
  final columnTypes = <String, int>{};

  // pointers
  Pointer<SQLSMALLINT> pColumnCount = calloc<SQLSMALLINT>();
  Pointer<SQLLEN> pColumnValueLength = calloc<SQLLEN>();
  Pointer<Void> buf = calloc.allocate(defaultBufferSize);

  int _readColumnData({
    required int columnIndex,
    required String columnName,
    required int? sqlType,
    required String cType,
    required int Function() read,
  }) {
    try {
      return read();
    } catch (error, stackTrace) {
      Error.throwWithStackTrace(
        Exception(
          'SQLGetData failed: column=$columnIndex name=$columnName '
          'sqlType=$sqlType cType=$cType; $error',
        ),
        stackTrace,
      );
    }
  }

  @override
  Future<void> close() async {
    _close();
  }

  void _close() {
    // free memory
    calloc
      ..free(buf)
      ..free(pColumnCount)
      ..free(pColumnValueLength);

    buf = nullptr;
    pColumnCount = nullptr;
    pColumnValueLength = nullptr;

    if (hStmt != nullptr) {
      odbc._freeSqlStmtHandle(hStmt);
      hStmt = nullptr;
    }
  }

  bool _isOpen() =>
      buf != nullptr &&
      pColumnCount != nullptr &&
      pColumnValueLength != nullptr;

  @override
  Future<CursorResult> next() async {
    if (!_isOpen() || pColumnCount.value == 0) {
      return const CursorDone();
    }

    final rc = sql.SQLFetch(hStmt);
    if (rc == SQL_NO_DATA) return const CursorDone();
    tryOdbc(
      rc,
      handle: hStmt,
      onException: FetchException(),
      beforeThrow: _close,
    );

    final row = <String, dynamic>{};
    for (var i = 1; i <= pColumnCount.value; i++) {
      final columnName = columnNames[i - 1];
      final columnType = columnTypes[columnName];

      if (columnType == SQL_BIT) {
        _readColumnData(
          columnIndex: i,
          columnName: columnName,
          sqlType: columnType,
          cType: 'SQL_C_BIT',
          read: () => tryOdbc(
            sql.SQLGetData(
              hStmt,
              i,
              SQL_C_BIT,
              buf.cast(),
              sizeOf<Uint8>(),
              pColumnValueLength,
            ),
            handle: hStmt,
            onException: FetchException(),
            beforeThrow: _close,
          ),
        );

        if (pColumnValueLength.value == SQL_NULL_DATA) {
          row[columnName] = null;
        } else {
          row[columnName] = buf.cast<Uint8>().value.toString();
        }
      } else if (columnType != null && isSQLTypeBinary(columnType)) {
        // incremental read for binary data
        final collected = <int>[];

        while (true) {
          final status = _readColumnData(
            columnIndex: i,
            columnName: columnName,
            sqlType: columnType,
            cType: 'SQL_C_BINARY',
            read: () => tryOdbc(
              sql.SQLGetData(
                hStmt,
                i,
                SQL_C_BINARY,
                buf.cast(),
                defaultBufferSize,
                pColumnValueLength,
              ),
              handle: hStmt,
              onException: FetchException(),
              beforeThrow: _close,
            ),
          );

          if (pColumnValueLength.value == SQL_NULL_DATA) {
            // null column
            break;
          }

          final returnedBytes = pColumnValueLength.value;
          final unitsReturned = returnedBytes == SQL_NO_TOTAL
              ? defaultBufferSize
              : (returnedBytes ~/ sizeOf<Uint8>()).clamp(0, defaultBufferSize);

          if (unitsReturned > 0) {
            collected.addAll(buf.cast<Uint8>().asTypedList(unitsReturned));
          }

          if (status == SQL_SUCCESS) {
            break;
          }
        }

        if (collected.isEmpty) {
          row[columnName] = null;
        } else {
          row[columnName] = Uint8List.fromList(collected);
        }
      } else {
        final collectedUnits = <int>[];

        // incremental read for wide char (UTF-16) data
        final unitBuf = defaultBufferSize ~/ sizeOf<Uint16>();
        final bufBytes = unitBuf * sizeOf<Uint16>();

        while (true) {
          final status = _readColumnData(
            columnIndex: i,
            columnName: columnName,
            sqlType: columnType,
            cType: 'SQL_WCHAR',
            read: () => tryOdbc(
              sql.SQLGetData(
                hStmt,
                i,
                SQL_WCHAR,
                buf.cast(),
                bufBytes,
                pColumnValueLength,
              ),
              handle: hStmt,
              onException: FetchException(),
              beforeThrow: _close,
            ),
          );

          if (pColumnValueLength.value == SQL_NULL_DATA) {
            // null column
            break;
          }

          final returnedBytes = pColumnValueLength.value;
          final maxUnitsInBuffer = unitBuf;

          final unitsReturned = returnedBytes == SQL_NO_TOTAL
              ? maxUnitsInBuffer
              : (returnedBytes ~/ sizeOf<Uint16>()).clamp(0, maxUnitsInBuffer);

          if (unitsReturned > 0) {
            collectedUnits
                .addAll(buf.cast<Uint16>().asTypedList(unitsReturned));
          }

          if (status == SQL_SUCCESS) {
            break;
          }
        }

        if (collectedUnits.isEmpty) {
          row[columnName] = null;
        } else {
          collectedUnits.removeWhere((e) => e == 0);
          row[columnName] = String.fromCharCodes(collectedUnits);
        }
      }
    }

    return CursorItem(row);
  }
}
