import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'sqlite_operation_scheduler.dart';

/// Drift-backed local storage for SQL Studio.
///
/// The schema is intentionally declared with SQL migrations so this database
/// can evolve without generated table code. All access still goes through
/// Drift's query executor, transactions and migration lifecycle.
class SqlStudioDatabase extends GeneratedDatabase {
  SqlStudioDatabase(super.executor, {bool isReader = false})
      : _isReader = isReader;

  final bool _isReader;

  static Future<SqlStudioDatabase>? _instanceFuture;

  /// Shares the in-flight initialization as well as the opened database.
  /// This prevents concurrent callers (dashboard, SQL Studio and explorer)
  /// from opening multiple Drift instances while the database path is resolved.
  static Future<SqlStudioDatabase> get instance {
    return _instanceFuture ??= _createInstance();
  }

  static Future<SqlStudioDatabase> _createInstance() async {
    try {
      final supportDirectory = await getApplicationSupportDirectory();
      final directory = Directory(p.join(supportDirectory.path, 'data'));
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
  int get schemaVersion => 4;

  /// Executes a read query on a pooled independent SQLite connection.
  /// This keeps dashboard/explorer reads from queuing behind the writer
  /// connection while WAL is active.
  Future<List<QueryRow>> readSelect(
    String query, {
    List<Variable<Object>> variables = const [],
  }) async {
    final pool = await SqliteReadPool.open(this);
    return pool.select(query, variables: variables);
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
          await customStatement('CREATE INDEX idx_sql_studio_views_category ON sql_studio_views(category, title)');
          await customStatement('CREATE INDEX idx_sql_studio_visual_views_category ON sql_studio_visual_views(category, title)');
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
          await customStatement('CREATE INDEX idx_sql_metadata_snapshots_server ON sql_metadata_snapshots(server_name, database_name)');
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
              synced_at INTEGER NOT NULL
            )
          ''');
          await customStatement('CREATE INDEX idx_sql_metadata_object_details_database ON sql_metadata_object_details(server_name, database_name)');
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
          await customStatement('CREATE INDEX idx_sql_studio_views_category ON sql_studio_views(category, title)');
          await customStatement('CREATE INDEX idx_sql_studio_visual_views_category ON sql_studio_visual_views(category, title)');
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
            await customStatement('CREATE INDEX idx_sql_metadata_snapshots_server ON sql_metadata_snapshots(server_name, database_name)');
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
            await customStatement('CREATE INDEX idx_sql_metadata_object_details_database ON sql_metadata_object_details(server_name, database_name)');
          }
        },
        beforeOpen: (details) async {
          await customStatement('PRAGMA busy_timeout = 10000');
          await customStatement('PRAGMA foreign_keys = ON');
          if (!_isReader) {
            await customStatement('PRAGMA journal_mode = WAL');
          }
          await customStatement('PRAGMA synchronous = NORMAL');
        },
      );
}


/// Small round-robin pool of independent read connections.
///
/// The primary database is opened first so schema creation/migrations finish
/// before reader connections are initialized.
class SqliteReadPool {
  SqliteReadPool._(this._readers);

  static Future<SqliteReadPool>? _instanceFuture;
  final List<SqlStudioDatabase> _readers;
  int _nextReader = 0;

  static Future<SqliteReadPool> open(SqlStudioDatabase primary) async {
    try {
      return await (_instanceFuture ??= _create(primary));
    } catch (_) {
      _instanceFuture = null;
      rethrow;
    }
  }

  static Future<SqliteReadPool> _create(SqlStudioDatabase primary) async {
    // Serialize first-open migrations across desktop engines as well.
    await SqliteWriteCoordinator.instance.run<void>(
      priority: SqliteOperationPriority.critical,
      action: () async {
        await primary.customSelect('PRAGMA user_version').get();
      },
    );

    final supportDirectory = await getApplicationSupportDirectory();
    final file = File(
      p.join(supportDirectory.path, 'data', 'sql_studio.sqlite'),
    );
    final readers = List<SqlStudioDatabase>.generate(
      3,
      (_) => SqlStudioDatabase(
        NativeDatabase.createInBackground(
          file,
          setup: (database) {
            database.execute('PRAGMA busy_timeout = 10000');
          },
        ),
        isReader: true,
      ),
      growable: false,
    );

    // Open all connections now, so the first UI read does not pay the setup cost.
    await Future.wait(
      readers.map((reader) => reader.customSelect('PRAGMA user_version').get()),
    );
    return SqliteReadPool._(readers);
  }

  Future<List<QueryRow>> select(
    String query, {
    List<Variable<Object>> variables = const [],
  }) async {
    final reader = _readers[_nextReader];
    _nextReader = (_nextReader + 1) % _readers.length;
    return reader.customSelect(query, variables: variables).get();
  }

  Future<void> close() async {
    await Future.wait(_readers.map((reader) => reader.close()));
    _instanceFuture = null;
  }
}
