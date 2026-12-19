import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:drift/drift.dart';

import '../database/sql_studio_database.dart';
import '../database/sqlite_operation_scheduler.dart';

class SqlMetadataSnapshot {
  const SqlMetadataSnapshot({
    required this.serverName,
    required this.databaseName,
    required this.overview,
    required this.objects,
    required this.syncedAt,
  });

  final String serverName;
  final String databaseName;
  final List<Map<String, dynamic>> overview;
  final List<Map<String, dynamic>> objects;
  final DateTime syncedAt;

  String get cacheKey => '${serverName.trim().toLowerCase()}::${databaseName.trim().toLowerCase()}';
}

/// Persistent snapshot repository for SQL Server explorer metadata.
/// A complete snapshot is replaced in one SQLite transaction, so a failed
/// refresh never destroys the last known-good tree.
class SqlServerMetadataRepository {
  Future<T> _write<T>(
    Future<T> Function() action, {
    SqliteOperationPriority priority = SqliteOperationPriority.background,
  }) {
    return SqliteWriteCoordinator.instance.run<T>(
      action: action,
      priority: priority,
    );
  }

  SqlServerMetadataRepository(this.database);

  static final ValueNotifier<int> settingsVersion = ValueNotifier(0);

  final SqlStudioDatabase database;

  Future<SqlMetadataSnapshot?> loadSnapshot({
    required String serverName,
    required String databaseName,
  }) async {
    final key = _cacheKey(serverName, databaseName);
    final rows = await database.readSelect(
      'SELECT * FROM sql_metadata_snapshots WHERE cache_key = ?',
      variables: [Variable.withString(key)],
    );
    if (rows.isEmpty) return null;
    final row = rows.first;
    try {
      return SqlMetadataSnapshot(
        serverName: row.read<String>('server_name'),
        databaseName: row.read<String>('database_name'),
        overview: _decodeRows(row.read<String>('overview_json')),
        objects: _decodeRows(row.read<String>('objects_json')),
        syncedAt: DateTime.fromMillisecondsSinceEpoch(
          row.read<int>('synced_at'),
        ),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> saveSnapshot(SqlMetadataSnapshot snapshot) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _write(
      () => database.transaction(() async {
        await database.customStatement(
          'INSERT INTO sql_metadata_snapshots '
          '(cache_key, server_name, database_name, overview_json, objects_json, '
          'synced_at, sync_status, error_text) VALUES (?, ?, ?, ?, ?, ?, ?, NULL) '
          'ON CONFLICT(cache_key) DO UPDATE SET '
          'server_name = excluded.server_name, '
          'database_name = excluded.database_name, '
          'overview_json = excluded.overview_json, '
          'objects_json = excluded.objects_json, '
          'synced_at = excluded.synced_at, '
          'sync_status = excluded.sync_status, error_text = NULL',
          [
            snapshot.cacheKey,
            snapshot.serverName,
            snapshot.databaseName,
            jsonEncode(snapshot.overview, toEncodable: _encodeFallback),
            jsonEncode(snapshot.objects, toEncodable: _encodeFallback),
            now,
            'success',
          ],
        );
      }),
    );
  }

  Future<void> recordFailure({
    required String serverName,
    required String databaseName,
    required String error,
  }) async {
    await _write(() => database.customStatement(
      'UPDATE sql_metadata_snapshots SET sync_status = ?, error_text = ? '
      'WHERE cache_key = ?',
      ['error', error, _cacheKey(serverName, databaseName)],
    ),
    );
  }


  Future<({Map<String, dynamic> details, DateTime syncedAt})?> loadObjectDetails({
    required String serverName,
    required String databaseName,
    required String schemaName,
    required String objectName,
  }) async {
    final key = _objectCacheKey(serverName, databaseName, schemaName, objectName);
    final rows = await database.readSelect(
      'SELECT details_json, synced_at FROM sql_metadata_object_details WHERE cache_key = ?',
      variables: [Variable.withString(key)],
    );
    if (rows.isEmpty) return null;
    try {
      return (
        details: Map<String, dynamic>.from(
          jsonDecode(rows.first.read<String>('details_json')) as Map,
        ),
        syncedAt: DateTime.fromMillisecondsSinceEpoch(
          rows.first.read<int>('synced_at'),
        ),
      );
    } catch (_) {
      return null;
    }
  }

  Future<Set<String>> loadCachedObjectKeys({
    required String serverName,
    required String databaseName,
    required DateTime newerThan,
  }) async {
    final rows = await database.readSelect(
      'SELECT schema_name, object_name, details_json FROM sql_metadata_object_details '
      'WHERE server_name = ? AND database_name = ? AND synced_at >= ? '
      'AND schema_name NOT IN (?, ?)',
      variables: [
        Variable.withString(serverName),
        Variable.withString(databaseName),
        Variable.withInt(newerThan.millisecondsSinceEpoch),
        Variable.withString('__catalog'),
        Variable.withString('__security'),
      ],
    );
    final complete = <String>{};
    const requiredKeys = [
      'columns', 'indexes', 'constraints', 'foreignKeys', 'permissions',
      'parameters', 'triggers', 'dependencies', 'events', 'properties',
    ];
    for (final row in rows) {
      try {
        final details = Map<String, dynamic>.from(
          jsonDecode(row.read<String>('details_json')) as Map,
        );
        if (!requiredKeys.every(details.containsKey)) continue;
        complete.add(
          '${row.read<String>('schema_name').toLowerCase()}::${row.read<String>('object_name').toLowerCase()}',
        );
      } catch (_) {}
    }
    return complete;
  }

  Future<void> saveObjectDetailsBatch({
    required String serverName,
    required String databaseName,
    required List<Map<String, dynamic>> rows,
  }) async {
    if (rows.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _write(() => database.transaction(() async {
      for (final row in rows) {
        final schema = row['schema_name']?.toString() ?? '';
        final objectName = row['object_name']?.toString() ?? '';
        if (schema.isEmpty || objectName.isEmpty) continue;
        final details = <String, dynamic>{
          'columns': _decodeJsonList(row['columns_json']),
          'indexes': _decodeJsonList(row['indexes_json']),
          'constraints': _decodeJsonList(row['constraints_json']),
          'foreignKeys': _decodeJsonList(row['foreign_keys_json']),
          'permissions': _decodeJsonList(row['permissions_json']),
          'parameters': _decodeJsonList(row['parameters_json']),
          'triggers': _decodeJsonList(row['triggers_json']),
          'dependencies': _decodeJsonList(row['dependencies_json']),
          'events': _decodeJsonList(row['events_json']),
          'properties': _decodeJsonMap(row['properties_json']) == null
              ? <Map<String, dynamic>>[]
              : [_decodeJsonMap(row['properties_json'])!],
        };
        final sql = _decodeJsonMap(row['sql_json']);
        if (sql != null && sql['definition'] != null) {
          details['definition'] = sql['definition'];
          details['sql'] = [sql];
        }
        final synonym = _decodeJsonMap(row['synonym_json']);
        if (synonym != null) details['synonym'] = [synonym];
        final sequence = _decodeJsonMap(row['sequence_json']);
        if (sequence != null) details['sequence'] = [sequence];
        await database.customStatement(
          'INSERT INTO sql_metadata_object_details '
          '(cache_key, server_name, database_name, schema_name, object_name, details_json, synced_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT(cache_key) DO UPDATE SET '
          'details_json = excluded.details_json, synced_at = excluded.synced_at',
          [
            _objectCacheKey(serverName, databaseName, schema, objectName),
            serverName,
            databaseName,
            schema,
            objectName,
            jsonEncode(details, toEncodable: _encodeFallback),
            now,
          ],
        );
      }
    }));
  }

  List<Map<String, dynamic>> _decodeJsonList(dynamic value) {
    if (value == null || value.toString().isEmpty) return <Map<String, dynamic>>[];
    try {
      final decoded = jsonDecode(value.toString());
      if (decoded is! List) return <Map<String, dynamic>>[];
      return decoded.map((row) => Map<String, dynamic>.from(row as Map)).toList();
    } catch (_) {
      return <Map<String, dynamic>>[];
    }
  }

  Map<String, dynamic>? _decodeJsonMap(dynamic value) {
    if (value == null || value.toString().isEmpty) return null;
    try {
      final decoded = jsonDecode(value.toString());
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveObjectDetails({
    required String serverName,
    required String databaseName,
    required String schemaName,
    required String objectName,
    required Map<String, dynamic> details,
  }) async {
    final key = _objectCacheKey(serverName, databaseName, schemaName, objectName);
    await _write(() => database.customStatement(
      'INSERT INTO sql_metadata_object_details '
      '(cache_key, server_name, database_name, schema_name, object_name, details_json, synced_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT(cache_key) DO UPDATE SET '
      'details_json = excluded.details_json, synced_at = excluded.synced_at',
      [
        key,
        serverName,
        databaseName,
        schemaName,
        objectName,
        jsonEncode(details, toEncodable: _encodeFallback),
        DateTime.now().millisecondsSinceEpoch,
      ],
    ),
    );
  }

  String _objectCacheKey(
    String server,
    String database,
    String schema,
    String object,
  ) =>
      '${_cacheKey(server, database)}::${schema.trim().toLowerCase()}::${object.trim().toLowerCase()}';


  Future<void> clearObjectDetails({
    required String serverName,
    required String databaseName,
  }) async {
    await _write(() => database.customStatement(
      'DELETE FROM sql_metadata_object_details WHERE server_name = ? AND database_name = ?',
      [serverName, databaseName],
    ),
    );
  }

  Future<String?> loadSetting(String key) async {
    final rows = await database.readSelect(
      'SELECT value FROM sql_metadata_settings WHERE key = ?',
      variables: [Variable.withString(key)],
    );
    return rows.isEmpty ? null : rows.first.read<String>('value');
  }

  Future<void> saveSetting(String key, String value) async {
    await _write(
      () => database.customStatement(
        'INSERT INTO sql_metadata_settings(key, value, updated_at) VALUES (?, ?, ?) '
        'ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at',
        [key, value, DateTime.now().millisecondsSinceEpoch],
      ),
      priority: SqliteOperationPriority.interactive,
    );
    settingsVersion.value++;
  }

  Object _encodeFallback(Object? value) => value?.toString() ?? '';

  List<Map<String, dynamic>> _decodeRows(String json) {
    final decoded = jsonDecode(json) as List<dynamic>;
    return decoded
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList(growable: false);
  }

  String _cacheKey(String server, String database) =>
      '${server.trim().toLowerCase()}::${database.trim().toLowerCase()}';
}
