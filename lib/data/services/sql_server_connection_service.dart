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
  String _serverName = '';
  String _activeDatabaseName = '';

  String get serverName => _serverName;
  String get activeDatabaseName => _activeDatabaseName;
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
        _serverName = _stringValue(row['server_name']);
        _activeDatabaseName = _stringValue(row['database_name']);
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


  Future<List<Map<String, dynamic>>> getExplorerOverview() {
    return _runExclusive(
      () => _executeRaw(
        "SELECT CAST(SERVERPROPERTY('ServerName') AS nvarchar(256)) AS server_name, "
        'DB_NAME() AS database_name, d.name, d.state_desc '
        'FROM sys.databases d ORDER BY d.name',
      ),
    );
  }

  Future<String> getServerName() {
    return _runExclusive(() async {
      final rows = await _executeRaw(
        'SELECT CAST(SERVERPROPERTY(\'ServerName\') AS nvarchar(256)) AS server_name',
      );
      return rows.isEmpty ? '' : _stringValue(rows.first['server_name']);
    });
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
      _activeDatabaseName = name;
      return name;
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
    return _runExclusive(() => _executeRaw(
      'SELECT c.name AS COLUMN_NAME, t.name AS DATA_TYPE, '
      'CASE WHEN c.is_nullable = 1 THEN N\'YES\' ELSE N\'NO\' END AS IS_NULLABLE, '
      'c.column_id AS ORDINAL_POSITION, c.is_identity, c.is_computed '
      'FROM sys.columns c '
      'INNER JOIN sys.all_objects o ON o.object_id = c.object_id '
      'INNER JOIN sys.schemas s ON s.schema_id = o.schema_id '
      'INNER JOIN sys.types t ON t.user_type_id = c.user_type_id '
      'WHERE s.name = ? AND o.name = ? '
      'ORDER BY c.column_id',
      parameters: [schema, table],
      ),
    );
  }


  /// Returns schemas and all user-visible object types in the active database.
  Future<List<Map<String, dynamic>>> getDatabaseObjects({String? search}) {
    return _runExclusive(() async {
      final filter = search?.trim() ?? '';
      return _executeRaw(
        'SELECT s.name AS schema_name, o.name AS object_name, '
        'o.type AS object_type, o.type_desc AS object_type_desc, '
        'o.create_date, o.modify_date '
        'FROM sys.all_objects o INNER JOIN sys.schemas s ON s.schema_id = o.schema_id '
        "WHERE o.type IN ('U','S','V','P','PC','FN','IF','TF','TR','FS','FT') "
        'AND (? = N\'\' OR o.name LIKE ? OR s.name LIKE ?) '
        'ORDER BY s.name, o.type_desc, o.name',
        parameters: [filter, '%$filter%', '%$filter%'],
      );
    });
  }

  Future<List<Map<String, dynamic>>> getSchemas() {
    return _runExclusive(() => _executeRaw(
      'SELECT s.name AS schema_name, s.schema_id '
      'FROM sys.schemas s WHERE s.name NOT IN (N\'sys\', N\'INFORMATION_SCHEMA\') '
      'ORDER BY s.name',
      ),
    );
  }

  Future<List<Map<String, dynamic>>> getIndexes({
    required String schema, required String objectName,
  }) {
    return _runExclusive(() => _executeRaw(
      'SELECT i.name AS index_name, i.type_desc AS index_type, '
      'i.is_primary_key, i.is_unique, i.is_disabled, '
      'c.name AS column_name, ic.key_ordinal, ic.is_included_column '
      'FROM sys.indexes i '
      'INNER JOIN sys.objects o ON o.object_id = i.object_id '
      'INNER JOIN sys.schemas s ON s.schema_id = o.schema_id '
      'LEFT JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id '
      'LEFT JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id '
      'WHERE s.name = ? AND o.name = ? AND i.name IS NOT NULL '
      'ORDER BY i.name, ic.key_ordinal, ic.index_column_id',
      parameters: [schema, objectName],
      ),
    );
  }

  Future<List<Map<String, dynamic>>> getConstraints({
    required String schema, required String objectName,
  }) {
    return _runExclusive(() => _executeRaw(
      'SELECT kc.name AS constraint_name, kc.type_desc AS constraint_type, '
      'c.name AS column_name '
      'FROM sys.key_constraints kc '
      'INNER JOIN sys.objects o ON o.object_id = kc.parent_object_id '
      'INNER JOIN sys.schemas s ON s.schema_id = o.schema_id '
      'LEFT JOIN sys.index_columns ic ON ic.object_id = kc.parent_object_id '
      'AND ic.index_id = kc.unique_index_id AND ic.key_ordinal > 0 '
      'LEFT JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id '
      'WHERE s.name = ? AND o.name = ? '
      'UNION ALL '
      'SELECT cc.name, N\'CHECK_CONSTRAINT\', NULL '
      'FROM sys.check_constraints cc '
      'INNER JOIN sys.objects o ON o.object_id = cc.parent_object_id '
      'INNER JOIN sys.schemas s ON s.schema_id = o.schema_id '
      'WHERE s.name = ? AND o.name = ? '
      'ORDER BY constraint_type, constraint_name',
      parameters: [schema, objectName, schema, objectName],
      ),
    );
  }

  Future<List<Map<String, dynamic>>> getForeignKeys({
    required String schema, required String objectName,
  }) {
    return _runExclusive(() => _executeRaw(
      'SELECT fk.name AS foreign_key_name, pc.name AS column_name, '
      'rs.name AS referenced_schema, ro.name AS referenced_object, '
      'rc.name AS referenced_column, fk.delete_referential_action_desc, '
      'fk.update_referential_action_desc '
      'FROM sys.foreign_keys fk '
      'INNER JOIN sys.foreign_key_columns fkc ON fkc.constraint_object_id = fk.object_id '
      'INNER JOIN sys.tables pt ON pt.object_id = fk.parent_object_id '
      'INNER JOIN sys.schemas ps ON ps.schema_id = pt.schema_id '
      'INNER JOIN sys.columns pc ON pc.object_id = pt.object_id AND pc.column_id = fkc.parent_column_id '
      'INNER JOIN sys.tables ro ON ro.object_id = fk.referenced_object_id '
      'INNER JOIN sys.schemas rs ON rs.schema_id = ro.schema_id '
      'INNER JOIN sys.columns rc ON rc.object_id = ro.object_id AND rc.column_id = fkc.referenced_column_id '
      'WHERE ps.name = ? AND pt.name = ? ORDER BY fk.name, fkc.constraint_column_id',
      parameters: [schema, objectName],
      ),
    );
  }

  Future<List<Map<String, dynamic>>> getDependencies({
    required String schema, required String objectName,
  }) {
    return _runExclusive(() => _executeRaw(
      'DECLARE @id int = OBJECT_ID(QUOTENAME(?) + N\'.\' + QUOTENAME(?)); '
      'SELECT DISTINCT referenced_schema_name AS referenced_schema, '
      'referenced_entity_name AS referenced_object, referenced_class_desc '
      'FROM sys.dm_sql_referenced_entities(QUOTENAME(?) + N\'.\' + QUOTENAME(?), N\'OBJECT\') '
      'WHERE referenced_entity_name IS NOT NULL '
      'ORDER BY referenced_schema, referenced_object',
      parameters: [schema, objectName, schema, objectName],
      ),
    );
  }

  Future<String?> getObjectDefinition({
    required String schema, required String objectName,
  }) {
    return _runExclusive(() async {
      final rows = await _executeRaw(
        'SELECT sm.definition FROM sys.sql_modules sm '
        'INNER JOIN sys.objects o ON o.object_id = sm.object_id '
        'INNER JOIN sys.schemas s ON s.schema_id = o.schema_id '
        'WHERE s.name = ? AND o.name = ?',
        parameters: [schema, objectName],
      );
      return rows.isEmpty ? null : rows.first['definition']?.toString();
    });
  }

  Future<List<Map<String, dynamic>>> searchDatabaseObjects(String search) =>
      getDatabaseObjects(search: search);

  Future<void> disconnect() => _runExclusive(_disconnectRaw);

  Future<void> _disconnectRaw() async {
    final client = _client;
    _client = null;
    _serverName = '';
    _activeDatabaseName = '';
    if (client != null) await client.disconnect();
  }

  DartOdbc _requireClient() {
    final client = _client;
    if (client == null) {
      throw StateError('Нет активного подключения к SQL Server.');
    }
    return client;
  }

  String _stringValue(dynamic value) => value?.toString() ?? '';
}
