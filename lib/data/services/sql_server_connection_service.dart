import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:dart_odbc/dart_odbc.dart';

import '../models/sql_server_connection_profile.dart';
import '../models/sql_query_result.dart';
import '../../features/sql_studio/sql_batch_parser.dart';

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
    return executeScript(
      sql,
      parameters: parameters,
      maxRowsPerResultSet: maxRows,
      timeout: timeout,
    );
  }

  /// Executes a SQL Server script, respecting client-side GO batch separators
  /// and collecting every ODBC result set and affected-row count.
  Future<SqlQueryResult> executeScript(
    String sql, {
    List<dynamic>? parameters,
    int maxRowsPerResultSet = 500,
    Duration timeout = const Duration(minutes: 2),
  }) {
    if (maxRowsPerResultSet < 1) {
      throw ArgumentError.value(
        maxRowsPerResultSet,
        'maxRowsPerResultSet',
        'Must be greater than 0.',
      );
    }

    final batches = SqlBatchParser.split(sql);
    if (parameters != null &&
        (batches.length != 1 || batches.any((batch) => batch.repeatCount != 1))) {
      throw ArgumentError(
        'Параметризованный SQL пока должен содержать один пакет без GO N.',
      );
    }

    final operation = _runExclusive(() async {
      final stopwatch = Stopwatch()..start();
      final resultSets = <SqlResultSet>[];
      var totalAffectedRows = 0;
      var executionNumber = 0;

      try {
        for (var batchIndex = 0; batchIndex < batches.length; batchIndex++) {
          final batch = batches[batchIndex];
          for (var repeatIndex = 0;
              repeatIndex < batch.repeatCount;
              repeatIndex++) {
            executionNumber++;
            OdbcCursor? cursor;
            var resultNumber = 0;
            try {
              cursor = await _requireClient().executeCursor(
                batch.sql,
                params: parameters,
              );
              var info = cursor.resultSetInfo;

              while (true) {
                resultNumber++;
                final rows = <Map<String, dynamic>>[];
                var truncated = false;

                if (info.columns.isNotEmpty) {
                  while (true) {
                    final item = await cursor.next();
                    if (item is CursorDone) break;
                    if (item is CursorItem) {
                      if (rows.length < maxRowsPerResultSet) {
                        rows.add(item.value);
                      } else {
                        truncated = true;
                      }
                    }
                  }
                } else {
                  // Statements such as INSERT/UPDATE/DDL have no rowset.
                  final done = await cursor.next();
                  if (done is CursorItem) {
                    rows.add(done.value);
                  }
                }

                if (info.affectedRows != null && info.affectedRows! > 0) {
                  totalAffectedRows += info.affectedRows!;
                }

                if (info.columns.isNotEmpty || info.affectedRows != null) {
                  resultSets.add(
                    SqlResultSet(
                      columns: info.columns,
                      rows: rows,
                      affectedRows: info.affectedRows,
                      truncated: truncated,
                      batchNumber: executionNumber,
                      resultNumber: resultNumber,
                    ),
                  );
                }

                final nextInfo = await cursor.nextResult();
                if (nextInfo == null) break;
                info = nextInfo;
              }
            } catch (error) {
              throw StateError(
                'Ошибка в пакете ${batchIndex + 1}, повторе '
                '${repeatIndex + 1}: $error',
              );
            } finally {
              await cursor?.close();
            }
          }
        }
      } finally {
        stopwatch.stop();
      }

      return SqlQueryResult.fromResultSets(
        resultSets,
        elapsed: stopwatch.elapsed,
        totalAffectedRows: totalAffectedRows,
        batchCount: executionNumber,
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
    },);
  }

  Future<String> getCurrentDatabase() {
    return _runExclusive(() async {
      final rows = await _executeRaw('SELECT DB_NAME() AS database_name');
      if (rows.isEmpty) return '';
      return _stringValue(rows.first['database_name']);
    },);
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
    },);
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
    },);
  }

  Future<List<Map<String, dynamic>>> getColumns({
    required String schema,
    required String table,
  }) {
    return _runExclusive(
      () => _executeRaw(
        'SELECT c.name AS COLUMN_NAME, t.name AS DATA_TYPE, '
        'CASE WHEN c.is_nullable = 1 THEN N\'YES\' ELSE N\'NO\' END AS IS_NULLABLE, '
        'c.column_id AS ORDINAL_POSITION, c.is_identity, c.is_computed, '
        'c.max_length, c.precision, c.scale, c.collation_name, '
        'CONVERT(nvarchar(128), IDENT_SEED(QUOTENAME(s.name) + N\'.\' + QUOTENAME(o.name))) AS identity_seed, '
        'CONVERT(nvarchar(128), IDENT_INCR(QUOTENAME(s.name) + N\'.\' + QUOTENAME(o.name))) AS identity_increment, '
        'dc.definition AS default_definition, cc.definition AS computed_definition, cc.is_persisted, '
        'CONVERT(nvarchar(max), ep.value) AS description '
        'FROM sys.columns c '
        'INNER JOIN sys.all_objects o ON o.object_id = c.object_id '
        'INNER JOIN sys.schemas s ON s.schema_id = o.schema_id '
        'INNER JOIN sys.types t ON t.user_type_id = c.user_type_id '
        'LEFT JOIN sys.default_constraints dc ON dc.object_id = c.default_object_id '
        'LEFT JOIN sys.computed_columns cc ON cc.object_id = c.object_id AND cc.column_id = c.column_id '
        'LEFT JOIN sys.extended_properties ep ON ep.class = 1 AND ep.major_id = c.object_id '
        'AND ep.minor_id = c.column_id AND ep.name = N\'MS_Description\' '
        'WHERE s.name = ? AND o.name = ? '
        'ORDER BY c.column_id',
        parameters: [schema, table],
      ),
    );
  }

  /// Loads a bounded batch of object metadata using set-based catalog queries.
  /// The implementation deliberately avoids FOR JSON so it also works with
  /// SQL Server versions/compatibility levels that do not support JSON queries.
  Future<List<Map<String, dynamic>>> getObjectMetadataBatch({
    required List<int> objectIds,
  }) {
    if (objectIds.isEmpty) return Future.value(<Map<String, dynamic>>[]);
    return _runExclusive(() async {
      final placeholders = List.filled(objectIds.length, '?').join(', ');
      final parameters = objectIds.cast<dynamic>();
      final objects = await _executeRaw(
        'SELECT o.object_id, s.name AS schema_name, o.name AS object_name '
        'FROM sys.all_objects o INNER JOIN sys.schemas s ON s.schema_id = o.schema_id '
        'WHERE o.object_id IN ($placeholders) ORDER BY o.object_id',
        parameters: parameters,
      );
      final result = <int, Map<String, dynamic>>{};
      for (final row in objects) {
        final id = int.tryParse((row['object_id'] ?? '').toString());
        if (id == null) continue;
        result[id] = <String, dynamic>{
          'object_id': id,
          'schema_name': row['schema_name'],
          'object_name': row['object_name'],
          'columns_json': '[]',
          'indexes_json': '[]',
          'constraints_json': '[]',
          'foreign_keys_json': '[]',
          'permissions_json': '[]',
          'parameters_json': '[]',
          'triggers_json': '[]',
          'dependencies_json': '[]',
          'events_json': '[]',
          'properties_json': null,
          'sql_json': null,
          'synonym_json': null,
          'sequence_json': null,
        };
      }
      if (result.isEmpty) return <Map<String, dynamic>>[];

      Future<void> collect(
        String key,
        String sql, {
        bool single = false,
        int parameterMultiplier = 1,
      }) async {
        final rows = await _executeRaw(sql.replaceAll('__IDS__', placeholders),
            parameters: List<dynamic>.filled(parameterMultiplier, parameters)
                .expand((values) => values)
                .toList(),);
        final grouped = <int, List<Map<String, dynamic>>>{};
        for (final row in rows) {
          final id = int.tryParse(
              (row['object_id'] ?? row['OBJECT_ID'] ?? '').toString(),);
          if (id == null || !result.containsKey(id)) continue;
          final value = Map<String, dynamic>.from(row)
            ..removeWhere((name, _) => name.toLowerCase() == 'object_id');
          grouped.putIfAbsent(id, () => <Map<String, dynamic>>[]).add(value);
        }
        for (final entry in grouped.entries) {
          final target = result[entry.key];
          if (target == null) continue;
          target['${key}_json'] = single
              ? (entry.value.isEmpty ? null : jsonEncode(entry.value.first))
              : jsonEncode(entry.value);
        }
      }

      await collect(
        'columns',
        '''SELECT c.object_id, c.name AS COLUMN_NAME, t.name AS DATA_TYPE,
          CASE WHEN c.is_nullable = 1 THEN N'YES' ELSE N'NO' END AS IS_NULLABLE,
          c.column_id AS ORDINAL_POSITION, c.is_identity, c.is_computed,
          c.max_length, c.precision, c.scale, c.collation_name,
          CONVERT(nvarchar(128), IDENT_SEED(CONCAT(
            QUOTENAME(OBJECT_SCHEMA_NAME(c.object_id)), N'.',
            QUOTENAME(OBJECT_NAME(c.object_id))
          ))) AS identity_seed,
          CONVERT(nvarchar(128), IDENT_INCR(CONCAT(
            QUOTENAME(OBJECT_SCHEMA_NAME(c.object_id)), N'.',
            QUOTENAME(OBJECT_NAME(c.object_id))
          ))) AS identity_increment,
          dc.definition AS default_definition,
          cc.definition AS computed_definition,
          cc.is_persisted,
          CONVERT(nvarchar(max), ep.value) AS description
          FROM sys.columns c
          INNER JOIN sys.types t ON t.user_type_id = c.user_type_id
          LEFT JOIN sys.default_constraints dc ON dc.object_id = c.default_object_id
          LEFT JOIN sys.computed_columns cc
            ON cc.object_id = c.object_id AND cc.column_id = c.column_id
          LEFT JOIN sys.extended_properties ep
            ON ep.class = 1 AND ep.major_id = c.object_id
            AND ep.minor_id = c.column_id AND ep.name = N'MS_Description'
          WHERE c.object_id IN (__IDS__)
          ORDER BY c.object_id, c.column_id''',
      );
      await collect(
          'indexes',
          'SELECT i.object_id, i.name AS index_name, i.type_desc AS index_type, '
              'i.is_primary_key, i.is_unique, i.is_unique_constraint, i.is_disabled, i.filter_definition, '
              'c.name AS column_name, ic.key_ordinal, ic.is_included_column '
              'FROM sys.indexes i LEFT JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id '
              'LEFT JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id '
              'WHERE i.object_id IN (__IDS__) AND i.name IS NOT NULL '
              'ORDER BY i.object_id, i.name, ic.key_ordinal, ic.index_column_id',);
      await collect(
        'constraints',
        '''SELECT kc.parent_object_id AS object_id,
          kc.name AS constraint_name, kc.type_desc AS constraint_type,
          c.name AS column_name, CAST(NULL AS nvarchar(max)) AS definition,
          ic.key_ordinal AS ordinal
          FROM sys.key_constraints kc
          LEFT JOIN sys.index_columns ic
            ON ic.object_id = kc.parent_object_id
            AND ic.index_id = kc.unique_index_id AND ic.key_ordinal > 0
          LEFT JOIN sys.columns c
            ON c.object_id = ic.object_id AND c.column_id = ic.column_id
          WHERE kc.parent_object_id IN (__IDS__)
          UNION ALL
          SELECT cc.parent_object_id, cc.name, N'CHECK_CONSTRAINT',
            NULL, cc.definition, NULL
          FROM sys.check_constraints cc
          WHERE cc.parent_object_id IN (__IDS__)
          UNION ALL
          SELECT dc.parent_object_id, dc.name, N'DEFAULT_CONSTRAINT',
            col.name, dc.definition, NULL
          FROM sys.default_constraints dc
          INNER JOIN sys.columns col
            ON col.object_id = dc.parent_object_id
            AND col.column_id = dc.parent_column_id
          WHERE dc.parent_object_id IN (__IDS__)''',
        parameterMultiplier: 3,
      );
      await collect(
          'foreign_keys',
          'SELECT fk.parent_object_id AS object_id, fk.name AS foreign_key_name, pc.name AS column_name, '
              'rs.name AS referenced_schema, ro.name AS referenced_object, rc.name AS referenced_column, '
              'fkc.constraint_column_id, fk.delete_referential_action_desc, fk.update_referential_action_desc '
              'FROM sys.foreign_keys fk INNER JOIN sys.foreign_key_columns fkc ON fkc.constraint_object_id = fk.object_id '
              'INNER JOIN sys.columns pc ON pc.object_id = fkc.parent_object_id AND pc.column_id = fkc.parent_column_id '
              'INNER JOIN sys.objects ro ON ro.object_id = fkc.referenced_object_id '
              'INNER JOIN sys.schemas rs ON rs.schema_id = ro.schema_id '
              'INNER JOIN sys.columns rc ON rc.object_id = fkc.referenced_object_id AND rc.column_id = fkc.referenced_column_id '
              'WHERE fk.parent_object_id IN (__IDS__) ORDER BY fk.parent_object_id, fk.name, fkc.constraint_column_id',);
      await collect(
          'permissions',
          'SELECT dp.major_id AS object_id, dp.state_desc, dp.permission_name, dp.class_desc, '
              'grantee.name AS grantee_name, grantor.name AS grantor_name FROM sys.database_permissions dp '
              'INNER JOIN sys.database_principals grantee ON grantee.principal_id = dp.grantee_principal_id '
              'LEFT JOIN sys.database_principals grantor ON grantor.principal_id = dp.grantor_principal_id '
              'WHERE dp.class = 1 AND dp.major_id IN (__IDS__) ORDER BY dp.major_id, grantee.name, dp.permission_name',);
      await collect(
          'parameters',
          'SELECT p.object_id, p.parameter_id, p.name AS parameter_name, TYPE_NAME(p.user_type_id) AS data_type, '
              'p.max_length, p.precision, p.scale, p.is_output, p.has_default_value, '
              'CONVERT(nvarchar(max), p.default_value) AS default_value FROM sys.parameters p '
              'WHERE p.object_id IN (__IDS__) ORDER BY p.object_id, p.parameter_id',);
      await collect(
        'sql',
        'SELECT sm.object_id, sm.definition FROM sys.sql_modules sm WHERE sm.object_id IN (__IDS__)',
        single: true,
      );
      await collect(
          'triggers',
          'SELECT tr.parent_id AS object_id, tr.name AS trigger_name, tr.is_disabled, '
              'tr.is_instead_of_trigger, tr.create_date, tr.modify_date FROM sys.triggers tr '
              'WHERE tr.parent_id IN (__IDS__) ORDER BY tr.parent_id, tr.name',);
      await collect(
          'dependencies',
          'SELECT sed.referencing_id AS object_id, sed.referenced_schema_name AS referenced_schema, '
              'sed.referenced_entity_name AS referenced_object, sed.referenced_class_desc '
              'FROM sys.sql_expression_dependencies sed WHERE sed.referencing_id IN (__IDS__) '
              'AND sed.referenced_entity_name IS NOT NULL ORDER BY sed.referencing_id, sed.referenced_schema_name, sed.referenced_entity_name',);
      await collect(
          'properties',
          'SELECT op.object_id, op.type, op.type_desc, op.create_date, op.modify_date, op.is_ms_shipped, '
              'sm.uses_ansi_nulls, sm.uses_quoted_identifier, sm.is_schema_bound, sm.execute_as_principal_id, '
              'USER_NAME(sm.execute_as_principal_id) AS execute_as_user FROM sys.objects op '
              'LEFT JOIN sys.sql_modules sm ON sm.object_id = op.object_id WHERE op.object_id IN (__IDS__)',
          single: true,
      );
      await collect(
        'synonym',
        'SELECT sy.object_id, sy.base_object_name FROM sys.synonyms sy WHERE sy.object_id IN (__IDS__)',
        single: true,
      );
      await collect(
          'sequence',
          'SELECT seq.object_id, seq.name AS sequence_name, TYPE_NAME(seq.user_type_id) AS data_type, '
              'CONVERT(nvarchar(128), seq.start_value) AS start_value, CONVERT(nvarchar(128), seq.increment) AS increment, '
              'CONVERT(nvarchar(128), seq.minimum_value) AS minimum_value, CONVERT(nvarchar(128), seq.maximum_value) AS maximum_value, '
              'CONVERT(nvarchar(128), seq.current_value) AS current_value, seq.is_cycling, seq.is_cached, seq.cache_size '
              'FROM sys.sequences seq WHERE seq.object_id IN (__IDS__)',
          single: true,);
      await collect(
          'events',
          'SELECT te.object_id, te.type_desc AS event_type, te.event_group_type_desc '
              'FROM sys.trigger_events te WHERE te.object_id IN (__IDS__) ORDER BY te.object_id, te.type_desc',);

      return result.values.toList(growable: false);
    },);
  }

  /// Returns schemas and all user-visible object types in the active database.
  Future<List<Map<String, dynamic>>> getDatabaseObjects({String? search}) {
    return _runExclusive(() async {
      final filter = search?.trim() ?? '';
      return _executeRaw(
        'SELECT o.object_id, s.name AS schema_name, o.name AS object_name, '
        'o.type AS object_type, o.type_desc AS object_type_desc, '
        'o.create_date, o.modify_date, o.is_ms_shipped, sy.base_object_name, '
        'tr.parent_class_desc AS trigger_parent_class, '
        'ps.name AS trigger_parent_schema, po.name AS trigger_parent_name, '
        'CONVERT(nvarchar(max), ep.value) AS description '
        'FROM sys.all_objects o INNER JOIN sys.schemas s ON s.schema_id = o.schema_id '
        'LEFT JOIN sys.synonyms sy ON sy.object_id = o.object_id '
        'LEFT JOIN sys.triggers tr ON tr.object_id = o.object_id '
        'LEFT JOIN sys.objects po ON po.object_id = tr.parent_id '
        'LEFT JOIN sys.schemas ps ON ps.schema_id = po.schema_id '
        'LEFT JOIN sys.extended_properties ep ON ep.class = 1 '
        'AND ep.major_id = o.object_id AND ep.minor_id = 0 AND ep.name = N\'MS_Description\' '
        "WHERE o.type IN ('U','S','V','P','PC','FN','IF','TF','TR','TA','FS','FT','SN','SO','AF','C','D','F','PK','UQ','IT','TT','SQ','R','RF','X','PG') "
        'AND (? = N\'\' OR o.name LIKE ? OR s.name LIKE ?) '
        'ORDER BY s.name, o.type_desc, o.name',
        parameters: [filter, '%$filter%', '%$filter%'],
      );
    },);
  }

  Future<List<Map<String, dynamic>>> getSchemas() {
    return _runExclusive(
      () => _executeRaw(
        'SELECT s.name AS schema_name, s.schema_id '
        'FROM sys.schemas s WHERE s.name NOT IN (N\'sys\', N\'INFORMATION_SCHEMA\') '
        'ORDER BY s.name',
      ),
    );
  }

  Future<List<Map<String, dynamic>>> getIndexes({
    required String schema,
    required String objectName,
  }) {
    return _runExclusive(
      () => _executeRaw(
        'SELECT i.name AS index_name, i.type_desc AS index_type, '
        'i.is_primary_key, i.is_unique, i.is_unique_constraint, i.is_disabled, i.filter_definition, '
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
    required String schema,
    required String objectName,
  }) {
    return _runExclusive(
      () => _executeRaw(
        'SELECT kc.name AS constraint_name, kc.type_desc AS constraint_type, '
        'c.name AS column_name, CAST(NULL AS nvarchar(max)) AS definition, ic.key_ordinal AS ordinal '
        'FROM sys.key_constraints kc '
        'INNER JOIN sys.objects o ON o.object_id = kc.parent_object_id '
        'INNER JOIN sys.schemas s ON s.schema_id = o.schema_id '
        'LEFT JOIN sys.index_columns ic ON ic.object_id = kc.parent_object_id '
        'AND ic.index_id = kc.unique_index_id AND ic.key_ordinal > 0 '
        'LEFT JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id '
        'WHERE s.name = ? AND o.name = ? '
        'UNION ALL '
        'SELECT cc.name, N\'CHECK_CONSTRAINT\', NULL, cc.definition, NULL '
        'FROM sys.check_constraints cc '
        'INNER JOIN sys.objects o ON o.object_id = cc.parent_object_id '
        'INNER JOIN sys.schemas s ON s.schema_id = o.schema_id '
        'WHERE s.name = ? AND o.name = ? '
        'ORDER BY constraint_type, constraint_name, ordinal',
        parameters: [schema, objectName, schema, objectName],
      ),
    );
  }

  Future<List<Map<String, dynamic>>> getForeignKeys({
    required String schema,
    required String objectName,
  }) {
    return _runExclusive(
      () => _executeRaw(
        'SELECT fk.name AS foreign_key_name, pc.name AS column_name, '
        'rs.name AS referenced_schema, ro.name AS referenced_object, '
        'rc.name AS referenced_column, fkc.constraint_column_id, fk.delete_referential_action_desc, '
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

  /// Finds foreign-key and SQL-module references to a specific column.
  /// Text matches are marked separately because they can include comments or
  /// unrelated identifiers with the same name.
  Future<List<Map<String, dynamic>>> getColumnUsage({
    required String schema,
    required String objectName,
    required String columnName,
  }) {
    return _runExclusive(() => _executeRaw(
      """
      DECLARE @object_id int = OBJECT_ID(QUOTENAME(?) + N'.' + QUOTENAME(?));
      DECLARE @column_id int = (
        SELECT column_id FROM sys.columns
        WHERE object_id = @object_id AND name = ?
      );
      DECLARE @column_name sysname = ?;

      SELECT N'Исходный объект' AS usage_type,
             s.name AS related_schema, o.name AS related_object,
             o.type_desc AS related_type,
             N'Выбранный столбец' AS usage_detail
      FROM sys.objects o
      INNER JOIN sys.schemas s ON s.schema_id = o.schema_id
      WHERE o.object_id = @object_id

      UNION ALL

      SELECT N'Внешний ключ',
             rs.name, ro.name, ro.type_desc,
             N'Ссылается на ' + QUOTENAME(rc.name)
      FROM sys.foreign_key_columns fkc
      INNER JOIN sys.foreign_keys fk ON fk.object_id = fkc.constraint_object_id
      INNER JOIN sys.columns pc ON pc.object_id = fkc.parent_object_id
                               AND pc.column_id = fkc.parent_column_id
      INNER JOIN sys.tables ro ON ro.object_id = fkc.referenced_object_id
      INNER JOIN sys.schemas rs ON rs.schema_id = ro.schema_id
      INNER JOIN sys.columns rc ON rc.object_id = fkc.referenced_object_id
                               AND rc.column_id = fkc.referenced_column_id
      WHERE fkc.parent_object_id = @object_id
        AND fkc.parent_column_id = @column_id

      UNION ALL

      SELECT N'Внешний ключ',
             ps.name, pt.name, pt.type_desc,
             N'Ссылается на выбранный столбец через ' + QUOTENAME(pc.name)
      FROM sys.foreign_key_columns fkc
      INNER JOIN sys.foreign_keys fk ON fk.object_id = fkc.constraint_object_id
      INNER JOIN sys.tables pt ON pt.object_id = fkc.parent_object_id
      INNER JOIN sys.schemas ps ON ps.schema_id = pt.schema_id
      INNER JOIN sys.columns pc ON pc.object_id = fkc.parent_object_id
                               AND pc.column_id = fkc.parent_column_id
      WHERE fkc.referenced_object_id = @object_id
        AND fkc.referenced_column_id = @column_id

      UNION ALL

      SELECT N'Зависимость',
             SCHEMA_NAME(o.schema_id), o.name, o.type_desc,
             N'Зависимость SQL Server на уровне столбца'
      FROM sys.sql_expression_dependencies d
      INNER JOIN sys.objects o ON o.object_id = d.referencing_id
      WHERE d.referenced_id = @object_id
        AND d.referenced_minor_id = @column_id

      UNION ALL

      SELECT N'Текстовое упоминание',
             s.name, o.name, o.type_desc,
             N'Имя столбца найдено в тексте модуля. Проверьте SQL-код.'
      FROM sys.sql_modules sm
      INNER JOIN sys.objects o ON o.object_id = sm.object_id
      INNER JOIN sys.schemas s ON s.schema_id = o.schema_id
      WHERE o.object_id <> @object_id
        AND sm.definition LIKE N'%' + @column_name + N'%'

      ORDER BY usage_type, related_schema, related_object;
      """,
      parameters: [schema, objectName, columnName, columnName],
    ),);
  }

  Future<List<Map<String, dynamic>>> getDependencies({
    required String schema,
    required String objectName,
  }) {
    return _runExclusive(
      () => _executeRaw(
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

  /// Parameters declared by a stored procedure or function.
  Future<List<Map<String, dynamic>>> getObjectParameters({
    required String schema,
    required String objectName,
  }) {
    return _runExclusive(() => _executeRaw(
          'SELECT p.parameter_id, p.name AS parameter_name, '
          'TYPE_NAME(p.user_type_id) AS data_type, p.max_length, p.precision, '
          'p.scale, p.is_output, p.has_default_value, p.default_value '
          'FROM sys.parameters p '
          'INNER JOIN sys.objects o ON o.object_id = p.object_id '
          'INNER JOIN sys.schemas s ON s.schema_id = o.schema_id '
          'WHERE s.name = ? AND o.name = ? '
          'ORDER BY p.parameter_id',
          parameters: [schema, objectName],
        ),);
  }

  /// DML triggers attached to a table or view.
  Future<List<Map<String, dynamic>>> getTriggerEvents({
    required String schema,
    required String triggerName,
  }) {
    return _runExclusive(() => _executeRaw(
          'SELECT tr.name AS trigger_name, tr.is_disabled, tr.is_instead_of_trigger, '
          'tr.parent_class_desc, OBJECT_SCHEMA_NAME(tr.parent_id) AS parent_schema, '
          'OBJECT_NAME(tr.parent_id) AS parent_object, te.type_desc AS event_type, '
          'te.event_group_type_desc '
          'FROM sys.triggers tr INNER JOIN sys.objects o ON o.object_id = tr.object_id '
          'INNER JOIN sys.schemas s ON s.schema_id = o.schema_id '
          'LEFT JOIN sys.trigger_events te ON te.object_id = tr.object_id '
          'WHERE s.name = ? AND tr.name = ? ORDER BY te.type_desc',
          parameters: [schema, triggerName],
        ),);
  }

  Future<List<Map<String, dynamic>>> getObjectTriggers({
    required String schema,
    required String objectName,
  }) {
    return _runExclusive(() => _executeRaw(
          'SELECT tr.name AS trigger_name, tr.is_disabled, tr.is_instead_of_trigger, '
          'tr.create_date, tr.modify_date, OBJECTPROPERTY(tr.object_id, N\'ExecIsFirstInsertTrigger\') AS first_insert, '
          'OBJECTPROPERTY(tr.object_id, N\'ExecIsLastInsertTrigger\') AS last_insert, '
          'sm.definition '
          'FROM sys.triggers tr '
          'INNER JOIN sys.objects parent ON parent.object_id = tr.parent_id '
          'INNER JOIN sys.schemas s ON s.schema_id = parent.schema_id '
          'LEFT JOIN sys.sql_modules sm ON sm.object_id = tr.object_id '
          'WHERE s.name = ? AND parent.name = ? '
          'ORDER BY tr.name',
          parameters: [schema, objectName],
        ),);
  }

  /// Effective explicit database permissions granted to or denied for principals
  /// on the selected object. Visibility depends on the connected login.
  Future<List<Map<String, dynamic>>> getObjectPermissions({
    required String schema,
    required String objectName,
  }) {
    return _runExclusive(() => _executeRaw(
          'SELECT dp.state_desc, dp.permission_name, dp.class_desc, '
          'grantee.name AS grantee_name, grantor.name AS grantor_name '
          'FROM sys.database_permissions dp '
          'INNER JOIN sys.objects o ON dp.class = 1 AND dp.major_id = o.object_id '
          'INNER JOIN sys.schemas s ON s.schema_id = o.schema_id '
          'INNER JOIN sys.database_principals grantee ON grantee.principal_id = dp.grantee_principal_id '
          'LEFT JOIN sys.database_principals grantor ON grantor.principal_id = dp.grantor_principal_id '
          'WHERE s.name = ? AND o.name = ? '
          'ORDER BY grantee.name, dp.permission_name',
          parameters: [schema, objectName],
        ),);
  }

  /// General object metadata, including module options where available.
  Future<List<Map<String, dynamic>>> getObjectProperties({
    required String schema,
    required String objectName,
  }) {
    return _runExclusive(() => _executeRaw(
          'SELECT o.object_id, o.type, o.type_desc, o.create_date, o.modify_date, '
          'o.is_ms_shipped, sm.uses_ansi_nulls, sm.uses_quoted_identifier, '
          'sm.is_schema_bound, sm.execute_as_principal_id, '
          'USER_NAME(sm.execute_as_principal_id) AS execute_as_user, '
          'CONVERT(nvarchar(max), ep.value) AS description '
          'FROM sys.objects o '
          'INNER JOIN sys.schemas s ON s.schema_id = o.schema_id '
          'LEFT JOIN sys.sql_modules sm ON sm.object_id = o.object_id '
          'LEFT JOIN sys.extended_properties ep ON ep.class = 1 '
          'AND ep.major_id = o.object_id AND ep.minor_id = 0 '
          'AND ep.name = N\'MS_Description\' '
          'WHERE s.name = ? AND o.name = ?',
          parameters: [schema, objectName],
        ),);
  }

  /// A bounded preview only. Identifiers are escaped as SQL Server identifiers;
  /// the row limit is fixed and cannot be supplied by user input.
  Future<List<Map<String, dynamic>>> getObjectDataPreview({
    required String schema,
    required String objectName,
    int limit = 200,
  }) {
    final safeSchema = schema.replaceAll(']', ']]');
    final safeObject = objectName.replaceAll(']', ']]');
    final safeLimit = limit.clamp(1, 500).toInt();
    return _runExclusive(() => _executeRaw(
          'SELECT TOP ($safeLimit) * FROM [$safeSchema].[$safeObject]',
        ),);
  }

  /// Returns a filtered, sorted and paginated data page. Column identifiers
  /// are resolved from sys.columns and never accepted directly from the UI.
  Future<Map<String, dynamic>> getObjectDataPage({
    required String schema,
    required String objectName,
    int pageIndex = 0,
    int pageSize = 50,
    String filter = '',
    String? sortColumn,
    bool descending = false,
  }) {
    final safeSchema = schema.replaceAll(']', ']]');
    final safeObject = objectName.replaceAll(']', ']]');
    final size = pageSize.clamp(1, 200).toInt();
    final offset = pageIndex.clamp(0, 1000000).toInt() * size;
    return _runExclusive(() async {
      final columnRows = await _executeRaw(
        'SELECT c.name AS column_name FROM sys.columns c '
        'INNER JOIN sys.objects o ON o.object_id = c.object_id '
        'INNER JOIN sys.schemas s ON s.schema_id = o.schema_id '
        'WHERE s.name = ? AND o.name = ? ORDER BY c.column_id',
        parameters: [schema, objectName],
      );
      final columns = columnRows
          .map((row) => row['column_name']?.toString() ?? '')
          .where((name) => name.isNotEmpty)
          .toList();
      if (columns.isEmpty) {
        return <String, dynamic>{
          'rows': <Map<String, dynamic>>[],
          'total': 0,
          'columns': columns,
        };
      }
      final selectedSort =
          columns.contains(sortColumn) ? sortColumn! : columns.first;
      final primaryKeyColumns = await _getPrimaryKeyColumnsRaw(
        schema: schema,
        objectName: objectName,
      );
      final orderColumns = <String>[
        selectedSort,
        ...primaryKeyColumns.where((column) => column != selectedSort),
      ];
      final orderSql = orderColumns.asMap().entries.map((entry) {
        final column = entry.value.replaceAll(']', ']]');
        final direction = entry.key == 0 && descending ? 'DESC' : 'ASC';
        return '[$column] $direction';
      },).join(', ');
      final parameters = <dynamic>[];
      var whereSql = '';
      final needle = filter.trim();
      if (needle.isNotEmpty) {
        final predicates = columns
            .map((column) =>
                'TRY_CONVERT(nvarchar(max), [${column.replaceAll(']', ']]')}]) LIKE ?',)
            .toList();
        whereSql = ' WHERE (${predicates.join(' OR ')})';
        for (var index = 0; index < columns.length; index++) {
          parameters.add('%$needle%');
        }
      }
      final countRows = await _executeRaw(
        'SELECT COUNT_BIG(1) AS total_rows FROM [$safeSchema].[$safeObject]$whereSql',
        parameters: parameters.isEmpty ? null : parameters,
      );
      final total = int.tryParse(countRows.isEmpty
              ? ''
              : countRows.first['total_rows']?.toString() ?? '',) ??
          0;
      final rows = await _executeRaw(
        'SELECT * FROM [$safeSchema].[$safeObject]$whereSql '
        'ORDER BY $orderSql '
        'OFFSET $offset ROWS FETCH NEXT $size ROWS ONLY',
        parameters: parameters.isEmpty ? null : parameters,
      );
      return <String, dynamic>{
        'rows': rows,
        'total': total,
        'columns': columns,
      };
    },);
  }

  Future<List<String>> _getPrimaryKeyColumnsRaw({
    required String schema,
    required String objectName,
  }) async {
    final rows = await _executeRaw(
      'SELECT c.name AS column_name '
      'FROM sys.tables t '
      'INNER JOIN sys.schemas s ON s.schema_id = t.schema_id '
      'INNER JOIN sys.indexes i ON i.object_id = t.object_id AND i.is_primary_key = 1 '
      'INNER JOIN sys.index_columns ic ON ic.object_id = i.object_id '
      'AND ic.index_id = i.index_id AND ic.key_ordinal > 0 '
      'INNER JOIN sys.columns c ON c.object_id = ic.object_id '
      'AND c.column_id = ic.column_id '
      'WHERE s.name = ? AND t.name = ? '
      'ORDER BY ic.key_ordinal',
      parameters: [schema, objectName],
    );
    return rows
        .map((row) =>
            (row['column_name'] ?? row['COLUMN_NAME'] ?? '').toString(),)
        .where((name) => name.isNotEmpty)
        .toList();
  }

  void _validatePrimaryKeyValues(
    List<String> primaryKeyColumns,
    Map<String, dynamic> keyValues,
  ) {
    if (primaryKeyColumns.isEmpty) {
      throw StateError(
          'Редактирование и удаление требуют первичного ключа таблицы.',);
    }
    final suppliedColumns = keyValues.keys.toSet();
    final expectedColumns = primaryKeyColumns.toSet();
    if (suppliedColumns.length != expectedColumns.length ||
        !suppliedColumns.containsAll(expectedColumns)) {
      throw ArgumentError(
        'Для изменения строки необходимо передать все и только столбцы первичного ключа.',
      );
    }
    if (keyValues.values.any((value) => value == null)) {
      throw ArgumentError('Значения первичного ключа не могут быть NULL.');
    }
  }

  Future<void> updateObjectRow({
    required String schema,
    required String objectName,
    required Map<String, dynamic> keyValues,
    required Map<String, dynamic> values,
  }) {
    if (keyValues.isEmpty || values.isEmpty) {
      throw ArgumentError('Для UPDATE нужны ключ и изменяемые значения.');
    }
    return _runExclusive(() async {
      final primaryKeyColumns = await _getPrimaryKeyColumnsRaw(
        schema: schema,
        objectName: objectName,
      );
      _validatePrimaryKeyValues(primaryKeyColumns, keyValues);

      final knownRows = await _executeRaw(
        'SELECT c.name AS column_name FROM sys.columns c '
        'INNER JOIN sys.tables t ON t.object_id = c.object_id '
        'INNER JOIN sys.schemas s ON s.schema_id = t.schema_id '
        'WHERE s.name = ? AND t.name = ?',
        parameters: [schema, objectName],
      );
      final known = knownRows
          .map((row) =>
              (row['column_name'] ?? row['COLUMN_NAME'] ?? '').toString(),)
          .where((name) => name.isNotEmpty)
          .toSet();
      if ([...keyValues.keys, ...values.keys]
          .any((name) => !known.contains(name))) {
        throw ArgumentError('В запросе указан неизвестный столбец.');
      }

      final target =
          '[${schema.replaceAll(']', ']]')}].[${objectName.replaceAll(']', ']]')}]';
      final setSql = values.keys
          .map((name) => '[${name.replaceAll(']', ']]')}] = ?')
          .join(', ');
      final whereSql = primaryKeyColumns
          .map((name) => '[${name.replaceAll(']', ']]')}] = ?')
          .join(' AND ');
      await _executeRaw(
        'UPDATE $target SET $setSql WHERE $whereSql',
        parameters: [
          ...values.values,
          ...primaryKeyColumns.map((name) => keyValues[name]),
        ],
      );
    },);
  }

  Future<void> insertObjectRow({
    required String schema,
    required String objectName,
    required Map<String, dynamic> values,
  }) {
    return _runExclusive(() async {
      final knownRows = await _executeRaw(
        'SELECT c.name AS column_name FROM sys.columns c '
        'INNER JOIN sys.tables t ON t.object_id = c.object_id '
        'INNER JOIN sys.schemas s ON s.schema_id = t.schema_id '
        'WHERE s.name = ? AND t.name = ?',
        parameters: [schema, objectName],
      );
      if (knownRows.isEmpty) {
        throw StateError('Таблица не найдена или недоступна для изменения.');
      }
      final known = knownRows
          .map((row) =>
              (row['column_name'] ?? row['COLUMN_NAME'] ?? '').toString(),)
          .where((name) => name.isNotEmpty)
          .toSet();
      if (values.keys.any((name) => !known.contains(name))) {
        throw ArgumentError('В запросе указан неизвестный столбец.');
      }
      final target =
          '[${schema.replaceAll(']', ']]')}].[${objectName.replaceAll(']', ']]')}]';
      if (values.isEmpty) {
        await _executeRaw('INSERT INTO $target DEFAULT VALUES');
        return;
      }
      final names = values.keys
          .map((name) => '[${name.replaceAll(']', ']]')}]')
          .join(', ');
      final marks = List.filled(values.length, '?').join(', ');
      await _executeRaw(
        'INSERT INTO $target ($names) VALUES ($marks)',
        parameters: values.values.toList(),
      );
    },);
  }

  Future<void> deleteObjectRow({
    required String schema,
    required String objectName,
    required Map<String, dynamic> keyValues,
  }) {
    if (keyValues.isEmpty) {
      throw ArgumentError('Для DELETE необходим первичный ключ.');
    }
    return _runExclusive(() async {
      final primaryKeyColumns = await _getPrimaryKeyColumnsRaw(
        schema: schema,
        objectName: objectName,
      );
      _validatePrimaryKeyValues(primaryKeyColumns, keyValues);

      final target =
          '[${schema.replaceAll(']', ']]')}].[${objectName.replaceAll(']', ']]')}]';
      final whereSql = primaryKeyColumns
          .map((name) => '[${name.replaceAll(']', ']]')}] = ?')
          .join(' AND ');
      await _executeRaw(
        'DELETE FROM $target WHERE $whereSql',
        parameters: primaryKeyColumns.map((name) => keyValues[name]).toList(),
      );
    },);
  }

  Future<void> executeDdl(String sql) async {
    if (sql.trim().isEmpty) {
      throw ArgumentError.value(sql, 'sql', 'SQL is empty.');
    }
    await _runExclusive(() async {
      await _executeRaw(sql);
    },);
  }

  Future<List<Map<String, dynamic>>> getDatabasePrincipals() {
    return _runExclusive(() => _executeRaw(
          'SELECT dp.principal_id, dp.name, dp.type_desc, dp.authentication_type_desc, '
          'dp.default_schema_name, dp.create_date, dp.modify_date, rolep.name AS database_role '
          'FROM sys.database_principals dp '
          'LEFT JOIN sys.database_role_members drm ON drm.member_principal_id = dp.principal_id '
          'LEFT JOIN sys.database_principals rolep ON rolep.principal_id = drm.role_principal_id '
          'WHERE dp.principal_id > 4 AND dp.type IN (\'S\',\'U\',\'G\',\'R\',\'E\',\'X\') '
          'ORDER BY dp.type_desc, dp.name, rolep.name',
        ),);
  }

  Future<List<Map<String, dynamic>>> getDatabasePrincipalPermissions({
    required int principalId,
  }) {
    return _runExclusive(() => _executeRaw(
          'SELECT dp.state_desc, dp.permission_name, dp.class_desc, '
          'CASE WHEN dp.class = 0 THEN DB_NAME() '
          'WHEN dp.class = 1 THEN OBJECT_SCHEMA_NAME(dp.major_id) + N\'.\' + OBJECT_NAME(dp.major_id) '
          'WHEN dp.class = 3 THEN SCHEMA_NAME(dp.major_id) ELSE dp.class_desc END AS securable_name, '
          'grantor.name AS grantor_name '
          'FROM sys.database_permissions dp '
          'LEFT JOIN sys.database_principals grantor ON grantor.principal_id = dp.grantor_principal_id '
          'WHERE dp.grantee_principal_id = ? '
          'ORDER BY dp.class_desc, dp.permission_name',
          parameters: [principalId],
        ),);
  }

  Future<List<Map<String, dynamic>>> getUserDefinedTypes() {
    return _runExclusive(() => _executeRaw(
          'SELECT t.user_type_id, SCHEMA_NAME(t.schema_id) AS schema_name, '
          't.name AS type_name, t.is_table_type, t.is_user_defined, t.is_nullable, '
          'TYPE_NAME(t.system_type_id) AS base_type, t.max_length, t.precision, t.scale '
          'FROM sys.types t WHERE t.is_user_defined = 1 '
          'ORDER BY SCHEMA_NAME(t.schema_id), t.name',
        ),);
  }

  Future<List<Map<String, dynamic>>> getSynonymDetails({
    required String schema,
    required String objectName,
  }) {
    return _runExclusive(() => _executeRaw(
          'SELECT sy.name AS synonym_name, sy.base_object_name '
          'FROM sys.synonyms sy INNER JOIN sys.schemas s ON s.schema_id = sy.schema_id '
          'WHERE s.name = ? AND sy.name = ?',
          parameters: [schema, objectName],
        ),);
  }

  Future<List<Map<String, dynamic>>> getSequenceDetails({
    required String schema,
    required String objectName,
  }) {
    return _runExclusive(() => _executeRaw(
          'SELECT seq.name AS sequence_name, TYPE_NAME(seq.user_type_id) AS data_type, '
          'seq.start_value, seq.increment, seq.minimum_value, seq.maximum_value, '
          'seq.current_value, seq.is_cycling, seq.is_cached, seq.cache_size '
          'FROM sys.sequences seq INNER JOIN sys.schemas s ON s.schema_id = seq.schema_id '
          'WHERE s.name = ? AND seq.name = ?',
          parameters: [schema, objectName],
        ),);
  }

  Future<String?> getObjectDefinition({
    required String schema,
    required String objectName,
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
    },);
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
