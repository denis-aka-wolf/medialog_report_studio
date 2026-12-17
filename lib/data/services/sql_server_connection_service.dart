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
  bool get isConnected => _client != null;

  Future<SqlServerConnectionInfo> connect(
    SqlServerConnectionProfile profile, {
    String? password,
  }) async {
    await disconnect();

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
  }

  Future<List<Map<String, dynamic>>> execute(
    String sql, {
    List<dynamic>? parameters,
  }) async {
    final client = _requireClient();
    return client.execute(sql, params: parameters);
  }

  Future<SqlQueryResult> executePreview(
    String sql, {
    List<dynamic>? parameters,
    int maxRows = 500,
  }) async {
    if (maxRows < 1) {
      throw ArgumentError.value(maxRows, 'maxRows', 'Must be greater than 0.');
    }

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
      if (kDebugMode) {
        debugPrintStack(stackTrace: stackTrace);
      }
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
        if (kDebugMode) {
          debugPrintStack(stackTrace: stackTrace);
        }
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
  }

  void _traceOdbc(String message) {
    if (kDebugMode) {
      debugPrint('[ODBC TRACE] $message');
    }
  }

  Future<String> getCurrentDatabase() async {
    final rows = await execute('SELECT DB_NAME() AS database_name');
    if (rows.isEmpty) return '';
    return _stringValue(rows.first['database_name']);
  }

  Future<List<Map<String, dynamic>>> getDatabases() async {
    return execute(
      'SELECT name, state_desc '
      'FROM sys.databases '
      'ORDER BY name',
    );
  }

  Future<void> switchDatabase(String database) async {
    final name = database.trim();
    if (name.isEmpty) {
      throw ArgumentError.value(
        database,
        'database',
        'Database name is empty.',
      );
    }

    // SQL identifiers cannot be passed as ODBC parameters. Escape closing
    // brackets before composing the USE statement.
    final escapedName = name.replaceAll(']', ']]');
    await execute('USE [$escapedName]');
  }

  Future<List<Map<String, dynamic>>> getTables({
    String? schema,
    String? tableName,
  }) async {
    final filters = <String>[];
    final params = <dynamic>[];

    if (schema != null && schema.isNotEmpty) {
      filters.add('TABLE_SCHEMA = ?');
      params.add(schema);
    }
    if (tableName != null && tableName.isNotEmpty) {
      filters.add('TABLE_NAME LIKE ?');
      params.add('%$tableName%');
    }

    final whereClause =
        filters.isEmpty ? '' : 'WHERE ${filters.join(' AND ')} ';

    // Read user tables and views directly from the SQL Server catalog.
    // INFORMATION_SCHEMA can hide objects depending on metadata visibility.
    return execute(
      'SELECT '
      'DB_NAME() AS TABLE_CATALOG, '
      's.name AS TABLE_SCHEMA, '
      'o.name AS TABLE_NAME, '
      "CASE WHEN o.type = 'V' THEN 'VIEW' ELSE 'BASE TABLE' END AS TABLE_TYPE "
      'FROM sys.objects AS o '
      'INNER JOIN sys.schemas AS s ON s.schema_id = o.schema_id '
      "WHERE o.type IN ('U', 'V') "
      '$whereClause'
      'ORDER BY s.name, o.name',
      parameters: params.isEmpty ? null : params,
    );
  }

  Future<List<Map<String, dynamic>>> getColumns({
    required String schema,
    required String table,
  }) async {
    // Keep this metadata result minimal and non-nullable. The explorer only
    // displays the column name, SQL type and nullability; omitting unused
    // nullable metadata avoids unnecessary ODBC data-fetch operations.
    final schemaLiteral = _sqlStringLiteral(schema);
    final tableLiteral = _sqlStringLiteral(table);

    return execute(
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
  }

  Future<void> disconnect() async {
    final client = _client;
    _client = null;
    if (client != null) {
      await client.disconnect();
    }
  }

  DartOdbc _requireClient() {
    final client = _client;
    if (client == null) {
      throw StateError('Нет активного подключения к SQL Server.');
    }
    return client;
  }

  String _sqlStringLiteral(String value) => "N'${value.replaceAll("'", "''")}'";

  String _stringValue(dynamic value) => value?.toString() ?? '';
}
