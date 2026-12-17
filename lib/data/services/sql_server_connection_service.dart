import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:dart_odbc/dart_odbc.dart';

import '../models/sql_server_connection_profile.dart';
import '../models/sql_query_result.dart';

class SqlServerConnectionInfo {
  const SqlServerConnectionInfo({
    required this.serverName,
    required this.databaseName,
    required this.loginName,
    required this.version,
  });

  final String serverName;
  final String databaseName;
  final String loginName;
  final String version;
}

class SqlServerConnectionService {
  DartOdbc? _client;
  Future<void> _operationTail = Future<void>.value();
  int _pendingOperations = 0;
  final ValueNotifier<bool> busyListenable = ValueNotifier(false);

  bool get isConnected => _client != null;
  bool get isBusy => _pendingOperations > 0;

  /// Serializes every operation that touches the shared ODBC connection.
  /// A timeout returned to the caller does not release the queue while the
  /// native operation is still running, preventing unsafe concurrent access.
  Future<T> _runExclusive<T>(Future<T> Function() operation) {
    final previous = _operationTail;
    final release = Completer<void>();
    _operationTail = release.future;
    _pendingOperations++;
    _updateBusyState();

    return () async {
      await previous;
      try {
        return await operation();
      } finally {
        release.complete();
        _pendingOperations--;
        _updateBusyState();
      }
    }();
  }

  void _updateBusyState() {
    final busy = _pendingOperations > 0;
    if (busyListenable.value != busy) busyListenable.value = busy;
  }

  Future<SqlServerConnectionInfo> connect(
    SqlServerConnectionProfile profile, {
    String? password,
  }) {
    return _runExclusive(() async {
      await _disconnectRaw();
      final client = DartOdbc();
      try {
        await client.connectWithConnectionString(
          profile.toConnectionString(password: password),
        );

        final rows = await client.execute(
          'SELECT '
          'CAST(SERVERPROPERTY(\'ServerName\') AS nvarchar(256)) AS server_name, '
          'DB_NAME() AS database_name, '
          'SUSER_SNAME() AS login_name, '
          '@@VERSION AS server_version',
        );

        if (rows.isEmpty) {
          throw StateError('SQL Server не вернул сведения о подключении.');
        }

        final row = rows.first;
        _client = client;
        return SqlServerConnectionInfo(
          serverName: _stringValue(row['server_name']),
          databaseName: _stringValue(row['database_name']),
          loginName: _stringValue(row['login_name']),
          version: _stringValue(row['server_version']),
        );
      } catch (_) {
        try {
          await client.disconnect();
        } catch (_) {
          // Preserve the original connection error.
        }
        rethrow;
      }
    });
  }

  Future<List<Map<String, dynamic>>> execute(
    String sql, {
    List<dynamic>? parameters,
  }) {
    return _runExclusive(() => _executeRaw(sql, parameters: parameters));
  }

  Future<List<Map<String, dynamic>>> _executeRaw(
    String sql, {
    List<dynamic>? parameters,
  }) async {
    return _requireClient().execute(sql, params: parameters);
  }

  Future<SqlQueryResult> executePreview(
    String sql, {
    List<dynamic>? parameters,
    int maxRows = 500,
    Duration timeout = const Duration(minutes: 2),
  }) {
    if (maxRows < 1) {
      throw ArgumentError.value(maxRows, 'maxRows', 'Must be greater than 0.');
    }

    final operation = _runExclusive(() async {
      final stopwatch = Stopwatch()..start();
      final rows = <Map<String, dynamic>>[];
      OdbcCursor? cursor;
      var truncated = false;
      var stage = 'executeCursor';

      try {
        _traceOdbc('$stage: start');
        cursor = await _requireClient().executeCursor(
          sql,
          params: parameters,
        );
        _traceOdbc('$stage: completed');

        while (rows.length < maxRows) {
          stage = 'cursor.next row=${rows.length + 1}';
          _traceOdbc('$stage: start');
          final result = await cursor.next();
          _traceOdbc('$stage: returned ${result.runtimeType}');
          if (result is CursorDone) break;
          if (result is CursorItem) rows.add(result.value);
        }

        if (rows.length == maxRows) {
          stage = 'cursor.next truncation-check';
          _traceOdbc('$stage: start');
          final next = await cursor.next();
          _traceOdbc('$stage: returned ${next.runtimeType}');
          truncated = next is CursorItem;
        }
      } catch (error, stackTrace) {
        _traceOdbc('FAILED at $stage: $error');
        if (kDebugMode) debugPrintStack(stackTrace: stackTrace);
        rethrow;
      } finally {
        try {
          if (cursor != null) {
            _traceOdbc('cursor.close: start');
            await cursor.close();
            _traceOdbc('cursor.close: completed');
          }
        } catch (error, stackTrace) {
          _traceOdbc('cursor.close: FAILED: $error');
          if (kDebugMode) debugPrintStack(stackTrace: stackTrace);
          rethrow;
        } finally {
          stopwatch.stop();
        }
      }

      return SqlQueryResult.fromRows(
        rows,
        elapsed: stopwatch.elapsed,
        truncated: truncated,
      );
    });

    return operation.timeout(
      timeout,
      onTimeout: () => throw TimeoutException(
        'Запрос превысил таймаут ${timeout.inSeconds} сек. '
        'ODBC-операция продолжает выполняться в очереди до завершения.',
        timeout,
      ),
    );
  }

  void _traceOdbc(String message) {
    if (kDebugMode) debugPrint('[ODBC TRACE] $message');
  }

  Future<String> getCurrentDatabase() {
    return _runExclusive(() async {
      final rows = await _executeRaw('SELECT DB_NAME() AS database_name');
      if (rows.isEmpty) return '';
      return _stringValue(rows.first['database_name']);
    });
  }

  Future<List<Map<String, dynamic>>> getDatabases() {
    return _runExclusive(
      () => _executeRaw(
        'SELECT name, state_desc FROM sys.databases ORDER BY name',
      ),
    );
  }

  Future<String> switchDatabase(String database) {
    return _runExclusive(() async {
      final name = database.trim();
      if (name.isEmpty) {
        throw ArgumentError.value(
          database,
          'database',
          'Database name is empty.',
        );
      }
      final escapedName = name.replaceAll(']', ']]');
      await _executeRaw('USE [$escapedName]');
      final rows = await _executeRaw('SELECT DB_NAME() AS database_name');
      return rows.isEmpty ? '' : _stringValue(rows.first['database_name']);
    });
  }

  Future<List<Map<String, dynamic>>> getTables({
    String? schema,
    String? tableName,
  }) {
    return _runExclusive(() async {
      final filters = <String>[];
      final params = <dynamic>[];
      if (schema != null && schema.isNotEmpty) {
        filters.add('s.name = ?');
        params.add(schema);
      }
      if (tableName != null && tableName.isNotEmpty) {
        filters.add('o.name LIKE ?');
        params.add('%$tableName%');
      }
      final whereClause =
          filters.isEmpty ? '' : 'AND ${filters.join(' AND ')} ';
      return _executeRaw(
        'SELECT DB_NAME() AS TABLE_CATALOG, '
        's.name AS TABLE_SCHEMA, o.name AS TABLE_NAME, '
        "CASE WHEN o.type = 'V' THEN 'VIEW' ELSE 'BASE TABLE' END AS TABLE_TYPE "
        'FROM sys.all_objects AS o '
        'INNER JOIN sys.schemas AS s ON s.schema_id = o.schema_id '
        "WHERE o.type IN ('U', 'V') $whereClause"
        'ORDER BY s.name, o.name',
        parameters: params.isEmpty ? null : params,
      );
    });
  }

  Future<List<Map<String, dynamic>>> getColumns({
    required String schema,
    required String table,
  }) {
    return _runExclusive(() async {
      final schemaLiteral = _sqlStringLiteral(schema);
      final tableLiteral = _sqlStringLiteral(table);
      return _executeRaw(
        'SELECT '
        'CAST(COLUMN_NAME AS nvarchar(128)) AS COLUMN_NAME, '
        'CAST(DATA_TYPE AS nvarchar(128)) AS DATA_TYPE, '
        'CAST(IS_NULLABLE AS nvarchar(3)) AS IS_NULLABLE, '
        'CAST(ORDINAL_POSITION AS nvarchar(20)) AS ORDINAL_POSITION '
        'FROM INFORMATION_SCHEMA.COLUMNS '
        'WHERE TABLE_SCHEMA = $schemaLiteral '
        'AND TABLE_NAME = $tableLiteral '
        'ORDER BY ORDINAL_POSITION',
      );
    });
  }

  Future<void> disconnect() => _runExclusive(_disconnectRaw);

  Future<void> _disconnectRaw() async {
    final client = _client;
    _client = null;
    if (client != null) await client.disconnect();
  }

  DartOdbc _requireClient() {
    final client = _client;
    if (client == null) {
      throw StateError('Нет активного подключения к SQL Server.');
    }
    return client;
  }

  String _sqlStringLiteral(String value) {
    final escaped = value.replaceAll("'", "''");
    return "N'$escaped'";
  }

  String _stringValue(dynamic value) => value?.toString() ?? '';
}
