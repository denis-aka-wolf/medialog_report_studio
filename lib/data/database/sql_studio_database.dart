import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'sqlite_operation_scheduler.dart';

/// Drift-backed local storage for SQL Studio.
///
/// The schema is intentionally declared with SQL migrations so this database
/// can evolve without generated table code. All access still goes through
/// Drift's query executor, transactions and migration lifecycle.
class SqlStudioDatabase extends GeneratedDatabase {
  SqlStudioDatabase(super.executor);

  static Future<SqlStudioDatabase>? _instanceFuture;

  static const String _dataDirectoryKey = 'app_data_directory';
  static const String _pendingDataDirectoryKey = 'app_data_directory_pending';
  static const String _migrationSourceDirectoryKey = 'app_data_directory_source';

  static Future<String> defaultDataDirectory() async {
    final support = await getApplicationSupportDirectory();
    return p.join(support.path, 'data');
  }

  static Future<String> configuredDataDirectory() async {
    final preferences = await SharedPreferences.getInstance();
    final configured = preferences.getString(_dataDirectoryKey)?.trim();
    return configured == null || configured.isEmpty
        ? defaultDataDirectory()
        : configured;
  }

  /// Queues a storage move for the next application start. The active database
  /// remains untouched until all windows have closed.
  static Future<void> requestDataDirectoryChange(String directory) async {
    final normalized = p.normalize(directory.trim());
    if (normalized.isEmpty) throw ArgumentError('Путь к папке не указан.');
    if (!p.isAbsolute(normalized)) {
      throw ArgumentError('Укажите абсолютный путь к папке.');
    }
    await Directory(normalized).create(recursive: true);
    final preferences = await SharedPreferences.getInstance();
    final current = preferences.getString(_dataDirectoryKey)?.trim();
    final currentDirectory = current == null || current.isEmpty
        ? await defaultDataDirectory()
        : current;
    if (p.equals(p.normalize(currentDirectory), normalized)) return;
    await preferences.setString(_migrationSourceDirectoryKey, currentDirectory);
    await preferences.setString(_dataDirectoryKey, normalized);
    await preferences.setBool(_pendingDataDirectoryKey, true);
  }

  /// Shares the in-flight initialization as well as the opened database.
  /// This prevents concurrent callers (dashboard, SQL Studio and explorer)
  /// from opening multiple Drift instances while the database path is resolved.
  static Future<SqlStudioDatabase> get instance {
    return _instanceFuture ??= _createInstance();
  }

  static Future<SqlStudioDatabase> _createInstance() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final supportDirectory = await getApplicationSupportDirectory();
      final defaultDirectory = Directory(p.join(supportDirectory.path, 'data'));
      final configuredPath = preferences.getString(_dataDirectoryKey)?.trim();
      final directory = configuredPath == null || configuredPath.isEmpty
          ? defaultDirectory
          : Directory(configuredPath);

      if (preferences.getBool(_pendingDataDirectoryKey) == true) {
        await directory.create(recursive: true);
        final sourceDirectoryPath =
            preferences.getString(_migrationSourceDirectoryKey) ??
                defaultDirectory.path;
        final source = File(p.join(sourceDirectoryPath, 'sql_studio.sqlite'));
        final destination = File(p.join(directory.path, 'sql_studio.sqlite'));
        if (!await destination.exists() && await source.exists()) {
          await source.copy(destination.path);
          for (final suffix in ['-wal', '-shm']) {
            final sidecar = File('${source.path}$suffix');
            if (await sidecar.exists()) {
              await sidecar.copy('${destination.path}$suffix');
            }
          }
        }
        await preferences.setBool(_pendingDataDirectoryKey, false);
        await preferences.remove(_migrationSourceDirectoryKey);
      }

      await directory.create(recursive: true);
      SqliteWriteCoordinator.instance.configureProcessLockFile(
        File(p.join(directory.path, 'sql_studio.sqlite.write.lock')),
      );
      final file = File(p.join(directory.path, 'sql_studio.sqlite'));

      return SqlStudioDatabase(
        NativeDatabase.createInBackground(
          file,
          setup: (database) {
            // Different desktop windows may open this same SQLite file.
            // Wait briefly for another connection's migration/write lock.
            database.execute('PRAGMA busy_timeout = 10000');
          },
        ),
      );
    } catch (_) {
      _instanceFuture = null;
      rethrow;
    }
  }

  @override
  int get schemaVersion => 5;

  /// Reads through the single Drift database instance. This avoids creating
  /// additional GeneratedDatabase instances for the same SQLite file.
  Future<List<QueryRow>> readSelect(
    String query, {
    List<Variable<Object>> variables = const [],
  }) {
    return customSelect(query, variables: variables).get();
  }

  @override
  Iterable<TableInfo<Table, dynamic>> get allTables => const [];

  @override
  Iterable<DatabaseSchemaEntity> get allSchemaEntities => const [];

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await customStatement('''
            CREATE TABLE sql_folders (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              name TEXT NOT NULL,
              parent_id INTEGER NULL REFERENCES sql_folders(id) ON DELETE CASCADE,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
          await customStatement('''
            CREATE TABLE sql_documents (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              title TEXT NOT NULL,
              sql_text TEXT NOT NULL DEFAULT '',
              folder_id INTEGER NULL REFERENCES sql_folders(id) ON DELETE SET NULL,
              cursor_offset INTEGER NOT NULL DEFAULT 0,
              scroll_offset REAL NOT NULL DEFAULT 0,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
          await customStatement('''
            CREATE TABLE sql_document_versions (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              document_id INTEGER NOT NULL REFERENCES sql_documents(id) ON DELETE CASCADE,
              title TEXT NOT NULL,
              sql_text TEXT NOT NULL,
              created_at INTEGER NOT NULL
            )
          ''');
          await customStatement('''
            CREATE TABLE sql_query_history (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              document_id INTEGER NULL REFERENCES sql_documents(id) ON DELETE SET NULL,
              title TEXT NOT NULL,
              sql_text TEXT NOT NULL,
              database_name TEXT NOT NULL DEFAULT '',
              started_at INTEGER NOT NULL,
              duration_ms INTEGER NOT NULL DEFAULT 0,
              row_count INTEGER NOT NULL DEFAULT 0,
              was_truncated INTEGER NOT NULL DEFAULT 0,
              success INTEGER NOT NULL,
              error_text TEXT NULL
            )
          ''');
          await customStatement('''
            CREATE TABLE sql_favorites (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              title TEXT NOT NULL,
              sql_text TEXT NOT NULL,
              folder_id INTEGER NULL REFERENCES sql_folders(id) ON DELETE SET NULL,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
          await customStatement('''
            CREATE TABLE sql_workspace_layouts (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              name TEXT NOT NULL UNIQUE,
              layout_json TEXT NOT NULL,
              is_default INTEGER NOT NULL DEFAULT 0,
              updated_at INTEGER NOT NULL
            )
          ''');
          await customStatement('''
            CREATE TABLE sql_studio_settings (
              key TEXT PRIMARY KEY,
              value TEXT NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
          await customStatement('''
            CREATE TABLE sql_studio_views (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              title TEXT NOT NULL,
              description TEXT NOT NULL DEFAULT '',
              category TEXT NOT NULL DEFAULT 'Общие',
              sql_text TEXT NOT NULL,
              is_favorite INTEGER NOT NULL DEFAULT 0,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
          await customStatement('''
            CREATE TABLE sql_studio_visual_views (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              title TEXT NOT NULL,
              description TEXT NOT NULL DEFAULT '',
              category TEXT NOT NULL DEFAULT 'Общие',
              visualization_type TEXT NOT NULL DEFAULT 'table',
              source_sql TEXT NOT NULL DEFAULT '',
              config_json TEXT NOT NULL DEFAULT '{}',
              is_favorite INTEGER NOT NULL DEFAULT 0,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
          await customStatement(
              'CREATE INDEX idx_sql_studio_views_category ON sql_studio_views(category, title)',
          );
          await customStatement(
              'CREATE INDEX idx_sql_studio_visual_views_category ON sql_studio_visual_views(category, title)',
          );
          await customStatement(
            'CREATE INDEX idx_sql_documents_folder ON sql_documents(folder_id)',
          );
          await customStatement(
            'CREATE INDEX idx_sql_document_versions_document ON sql_document_versions(document_id, created_at DESC)',
          );
          await customStatement(
            'CREATE INDEX idx_sql_query_history_started ON sql_query_history(started_at DESC)',
          );
          await customStatement(
            'CREATE INDEX idx_sql_query_history_document_started '
            'ON sql_query_history(document_id, started_at DESC)',
          );
          await customStatement(
            'CREATE INDEX idx_sql_favorites_folder ON sql_favorites(folder_id)',
          );
          await customStatement(
            'CREATE INDEX idx_sql_documents_updated ON sql_documents(updated_at DESC)',
          );
          await customStatement('''
            CREATE TABLE sql_metadata_snapshots (
              cache_key TEXT PRIMARY KEY,
              server_name TEXT NOT NULL,
              database_name TEXT NOT NULL,
              overview_json TEXT NOT NULL,
              objects_json TEXT NOT NULL,
              synced_at INTEGER NOT NULL,
              sync_status TEXT NOT NULL DEFAULT 'success',
              error_text TEXT NULL
            )
          ''');
          await customStatement(
              'CREATE INDEX idx_sql_metadata_snapshots_server ON sql_metadata_snapshots(server_name, database_name)',
          );
          await customStatement('''
            CREATE TABLE sql_metadata_settings (
              key TEXT PRIMARY KEY,
              value TEXT NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
          await customStatement('''
            CREATE TABLE sql_metadata_object_details (
              cache_key TEXT PRIMARY KEY,
              server_name TEXT NOT NULL,
              database_name TEXT NOT NULL,
              schema_name TEXT NOT NULL,
              object_name TEXT NOT NULL,
              details_json TEXT NOT NULL,
              synced_at INTEGER NOT NULL,
              metadata_complete INTEGER NOT NULL DEFAULT 0
            )
          ''');
          await customStatement(
              'CREATE INDEX idx_sql_metadata_object_details_database ON sql_metadata_object_details(server_name, database_name)',
          );
          await customStatement(
              'CREATE INDEX idx_sql_metadata_object_details_fresh ON sql_metadata_object_details(server_name, database_name, metadata_complete, synced_at)',
          );
        },
        onUpgrade: (m, from, to) async {
          if (from < 2) {
            await customStatement('''
            CREATE TABLE sql_studio_views (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              title TEXT NOT NULL,
              description TEXT NOT NULL DEFAULT '',
              category TEXT NOT NULL DEFAULT 'Общие',
              sql_text TEXT NOT NULL,
              is_favorite INTEGER NOT NULL DEFAULT 0,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
            await customStatement('''
            CREATE TABLE sql_studio_visual_views (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              title TEXT NOT NULL,
              description TEXT NOT NULL DEFAULT '',
              category TEXT NOT NULL DEFAULT 'Общие',
              visualization_type TEXT NOT NULL DEFAULT 'table',
              source_sql TEXT NOT NULL DEFAULT '',
              config_json TEXT NOT NULL DEFAULT '{}',
              is_favorite INTEGER NOT NULL DEFAULT 0,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
            await customStatement(
                'CREATE INDEX idx_sql_studio_views_category ON sql_studio_views(category, title)',
              );
            await customStatement(
                'CREATE INDEX idx_sql_studio_visual_views_category ON sql_studio_visual_views(category, title)',
              );
          }
          if (from < 3) {
            await customStatement('''
              CREATE TABLE sql_metadata_snapshots (
                cache_key TEXT PRIMARY KEY,
                server_name TEXT NOT NULL,
                database_name TEXT NOT NULL,
                overview_json TEXT NOT NULL,
                objects_json TEXT NOT NULL,
                synced_at INTEGER NOT NULL,
                sync_status TEXT NOT NULL DEFAULT 'success',
                error_text TEXT NULL
              )
            ''');
            await customStatement(
                'CREATE INDEX idx_sql_metadata_snapshots_server ON sql_metadata_snapshots(server_name, database_name)',
              );
            await customStatement('''
              CREATE TABLE sql_metadata_settings (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL,
                updated_at INTEGER NOT NULL
              )
            ''');
          }
          if (from < 4) {
            await customStatement('''
              CREATE TABLE sql_metadata_object_details (
                cache_key TEXT PRIMARY KEY,
                server_name TEXT NOT NULL,
                database_name TEXT NOT NULL,
                schema_name TEXT NOT NULL,
                object_name TEXT NOT NULL,
                details_json TEXT NOT NULL,
                synced_at INTEGER NOT NULL
              )
            ''');
            await customStatement(
                'CREATE INDEX idx_sql_metadata_object_details_database ON sql_metadata_object_details(server_name, database_name)',
              );
          }
          if (from < 5) {
            await customStatement(
              'ALTER TABLE sql_metadata_object_details ADD COLUMN metadata_complete INTEGER NOT NULL DEFAULT 0',
            );
            await customStatement(
              'CREATE INDEX idx_sql_metadata_object_details_fresh ON sql_metadata_object_details(server_name, database_name, metadata_complete, synced_at)',
            );
          }
        },
        beforeOpen: (details) async {
          await customStatement('PRAGMA busy_timeout = 10000');
          await customStatement('PRAGMA foreign_keys = ON');
          await customStatement('PRAGMA journal_mode = WAL');
          await customStatement('PRAGMA synchronous = NORMAL');
        },
      );
}
