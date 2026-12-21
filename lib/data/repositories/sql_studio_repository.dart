import 'dart:convert';

import 'package:drift/drift.dart';

import '../database/sql_studio_database.dart';
import '../database/sqlite_operation_scheduler.dart';
import '../models/sql_studio_document.dart';

class SqlStudioRepository {
  Future<T> _write<T>(
    Future<T> Function() action, {
    SqliteOperationPriority priority = SqliteOperationPriority.interactive,
  }) {
    return SqliteWriteCoordinator.instance.run<T>(
      action: action,
      priority: priority,
    );
  }

  SqlStudioRepository(this.database);

  final SqlStudioDatabase database;

  Future<List<SqlStudioDocument>> loadDocuments({
    int? folderId,
    bool onlyUnfiled = false,
    String? search,
    bool recentlyUpdated = false,
    int? limit,
  }) async {
    final conditions = <String>[];
    final variables = <Variable<Object>>[];
    if (folderId != null) {
      conditions.add('folder_id = ?');
      variables.add(Variable.withInt(folderId));
    } else if (onlyUnfiled) {
      conditions.add('folder_id IS NULL');
    }
    if (search != null && search.trim().isNotEmpty) {
      conditions.add('(title LIKE ? OR sql_text LIKE ?)');
      final pattern = '%${search.trim()}%';
      variables
        ..add(Variable.withString(pattern))
        ..add(Variable.withString(pattern));
    }
    final where =
        conditions.isEmpty ? '' : 'WHERE ${conditions.join(' AND ')} ';
    final order = recentlyUpdated
        ? 'updated_at DESC, id DESC'
        : 'title COLLATE NOCASE ASC, updated_at DESC';
    if (limit != null) {
      variables.add(Variable.withInt(limit));
    }
    final rows = await database.readSelect(
      'SELECT * FROM sql_documents $where ORDER BY $order'
      '${limit == null ? '' : ' LIMIT ?'}',
      variables: variables,
    );
    return rows.map(_documentFromRow).toList();
  }

  /// Returns every query ordered by its most recent execution.
  /// Queries that have never been executed remain at the bottom.
  Future<List<SqlStudioDocument>> loadRecentlyExecutedDocuments({
    String? search,
    int limit = 500,
  }) async {
    final conditions = <String>[];
    final variables = <Variable<Object>>[];
    if (search != null && search.trim().isNotEmpty) {
      conditions.add('(d.title LIKE ? OR d.sql_text LIKE ?)');
      final pattern = '%${search.trim()}%';
      variables
        ..add(Variable.withString(pattern))
        ..add(Variable.withString(pattern));
    }
    variables.add(Variable.withInt(limit));
    final where =
        conditions.isEmpty ? '' : 'WHERE ${conditions.join(' AND ')} ';
    final rows = await database.readSelect(
      'SELECT d.* FROM sql_documents d '
      'LEFT JOIN (SELECT document_id, MAX(started_at) AS last_executed '
      'FROM sql_query_history WHERE document_id IS NOT NULL GROUP BY document_id) h '
      'ON h.document_id = d.id '
      '$where'
      'ORDER BY COALESCE(h.last_executed, 0) DESC, d.updated_at DESC, d.id DESC '
      'LIMIT ?',
      variables: variables,
    );
    return rows.map(_documentFromRow).toList();
  }

  Future<SqlStudioDocument> createDocument({
    required String title,
    String sqlText = '',
    int? folderId,
  }) async {
    final now = DateTime.now();
    final timestamp = now.millisecondsSinceEpoch;
    final id = await _write(
      () => database.transaction(() async {
        return database.customInsert(
          'INSERT INTO sql_documents '
          '(title, sql_text, folder_id, cursor_offset, scroll_offset, created_at, updated_at) '
          'VALUES (?, ?, ?, 0, 0, ?, ?)',
          variables: [
            Variable.withString(title),
            Variable.withString(sqlText),
            if (folderId == null)
              const Variable<int>(null)
            else
              Variable.withInt(folderId),
            Variable.withInt(timestamp),
            Variable.withInt(timestamp),
          ],
        );
      }),
      priority: SqliteOperationPriority.critical,
    );
    return SqlStudioDocument(
      id: id,
      title: title,
      sqlText: sqlText,
      cursorOffset: 0,
      scrollOffset: 0,
      folderId: folderId,
      createdAt: now,
      updatedAt: now,
    );
  }

  Future<void> saveDocument(
    SqlStudioDocument document, {
    bool createVersion = false,
  }) async {
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    await _write(
      () => database.transaction(() async {
        await database.customStatement(
          'UPDATE sql_documents SET title = ?, sql_text = ?, folder_id = ?, '
          'cursor_offset = ?, scroll_offset = ?, updated_at = ? WHERE id = ?',
          [
            document.title,
            document.sqlText,
            document.folderId,
            document.cursorOffset,
            document.scrollOffset,
            timestamp,
            document.id,
          ],
        );
        if (createVersion) {
          await database.customStatement(
            'INSERT INTO sql_document_versions '
            '(document_id, title, sql_text, created_at) VALUES (?, ?, ?, ?)',
            [document.id, document.title, document.sqlText, timestamp],
          );
        }
      }),
      priority: SqliteOperationPriority.critical,
    );
  }

  Future<void> renameDocument(int id, String title) async {
    await _write(
      () => database.customStatement(
        'UPDATE sql_documents SET title = ?, updated_at = ? WHERE id = ?',
        [title, DateTime.now().millisecondsSinceEpoch, id],
      ),
    );
  }

  Future<void> moveDocument(int id, int? folderId) async {
    await _write(
      () => database.customStatement(
        'UPDATE sql_documents SET folder_id = ?, updated_at = ? WHERE id = ?',
        [folderId, DateTime.now().millisecondsSinceEpoch, id],
      ),
    );
  }

  Future<SqlStudioDocument?> duplicateDocument(int id) async {
    final rows = await database.readSelect(
      'SELECT * FROM sql_documents WHERE id = ?',
      variables: [Variable.withInt(id)],
    );
    if (rows.isEmpty) return null;
    final source = _documentFromRow(rows.first);
    return createDocument(
      title: '${source.title} (копия)',
      sqlText: source.sqlText,
      folderId: source.folderId,
    );
  }

  Future<int> createFolder(String name, {int? parentId}) async {
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    return _write(
      () => database.customInsert(
        'INSERT INTO sql_folders(name, parent_id, created_at, updated_at) '
        'VALUES (?, ?, ?, ?)',
        variables: [
          Variable.withString(name),
          Variable<int>(parentId),
          Variable.withInt(timestamp),
          Variable.withInt(timestamp),
        ],
      ),
    );
  }

  Future<List<Map<String, dynamic>>> loadFolders() async {
    final rows = await database.readSelect(
      'SELECT * FROM sql_folders ORDER BY name COLLATE NOCASE',
    );
    return rows.map((row) => row.data).toList();
  }

  Future<void> moveFolder(int id, int? parentId) {
    return _write(
      () => database.customStatement(
        'UPDATE sql_folders SET parent_id = ?, updated_at = ? WHERE id = ?',
        [parentId, DateTime.now().millisecondsSinceEpoch, id],
      ),
    );
  }

  Future<void> renameFolder(int id, String name) {
    return _write(
      () => database.customStatement(
        'UPDATE sql_folders SET name = ?, updated_at = ? WHERE id = ?',
        [name, DateTime.now().millisecondsSinceEpoch, id],
      ),
    );
  }

  Future<void> deleteFolder(int id) {
    return _write(() =>
        database.customStatement('DELETE FROM sql_folders WHERE id = ?', [id]),
    );
  }

  Future<void> deleteDocument(int id) async {
    await _write(() => database
        .customStatement('DELETE FROM sql_documents WHERE id = ?', [id]),
    );
  }

  Future<void> saveSession({
    required List<int> openDocumentIds,
    required int activeDocumentId,
  }) async {
    final value = <String, Object>{
      'openDocumentIds': openDocumentIds,
      'activeDocumentId': activeDocumentId,
    };
    await saveSetting('workspace.session', jsonEncode(value));
  }

  Future<({List<int> openDocumentIds, int activeDocumentId})?>
      loadSession() async {
    final value = await loadSetting('workspace.session');
    if (value == null) return null;
    try {
      final decoded = jsonDecode(value) as Map<String, dynamic>;
      final ids = (decoded['openDocumentIds'] as List<dynamic>)
          .map((item) => item as int)
          .toList();
      final active = decoded['activeDocumentId'] as int;
      return (openDocumentIds: ids, activeDocumentId: active);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveSetting(String key, String value) async {
    await _write(
      () => database.customStatement(
        'INSERT INTO sql_studio_settings(key, value, updated_at) VALUES (?, ?, ?) '
        'ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at',
        [key, value, DateTime.now().millisecondsSinceEpoch],
      ),
    );
  }

  Future<String?> loadSetting(String key) async {
    final rows = await database.readSelect(
      'SELECT value FROM sql_studio_settings WHERE key = ?',
      variables: [Variable.withString(key)],
    );
    return rows.isEmpty ? null : rows.first.read<String>('value');
  }

  Future<void> addQueryHistory({
    required int? documentId,
    required String title,
    required String sqlText,
    required String databaseName,
    required DateTime startedAt,
    required int durationMs,
    required int rowCount,
    required bool truncated,
    required bool success,
    String? errorText,
  }) async {
    await _write(
      () => database.customStatement(
        'INSERT INTO sql_query_history '
        '(document_id, title, sql_text, database_name, started_at, duration_ms, '
        'row_count, was_truncated, success, error_text) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [
          documentId,
          title,
          sqlText,
          databaseName,
          startedAt.millisecondsSinceEpoch,
          durationMs,
          rowCount,
          truncated ? 1 : 0,
          success ? 1 : 0,
          errorText,
        ],
      ),
    );
  }

  Future<List<Map<String, dynamic>>> loadQueryHistory({
    int limit = 500,
    bool? success,
    int? since,
  }) async {
    final conditions = <String>[];
    final variables = <Variable<Object>>[];
    if (success != null) {
      conditions.add('success = ?');
      variables.add(Variable.withInt(success ? 1 : 0));
    }
    if (since != null) {
      conditions.add('started_at >= ?');
      variables.add(Variable.withInt(since));
    }
    final where =
        conditions.isEmpty ? '' : 'WHERE ${conditions.join(' AND ')} ';
    variables.add(Variable.withInt(limit));
    final rows = await database.readSelect(
      'SELECT * FROM sql_query_history $where ORDER BY started_at DESC LIMIT ?',
      variables: variables,
    );
    return rows.map((row) => row.data).toList();
  }

  Future<bool> toggleFavorite({
    required String title,
    required String sqlText,
    int? folderId,
  }) async {
    return _write(
      () => database.transaction(() async {
        final existing = await database.customSelect(
          'SELECT id FROM sql_favorites WHERE title = ? AND sql_text = ?',
          variables: [
            Variable.withString(title),
            Variable.withString(sqlText),
          ],
        ).get();
        if (existing.isNotEmpty) {
          await database.customStatement(
            'DELETE FROM sql_favorites WHERE title = ? AND sql_text = ?',
            [title, sqlText],
          );
          return false;
        }
        final timestamp = DateTime.now().millisecondsSinceEpoch;
        await database.customStatement(
          'INSERT INTO sql_favorites(title, sql_text, folder_id, created_at, updated_at) '
          'VALUES (?, ?, ?, ?, ?)',
          [title, sqlText, folderId, timestamp, timestamp],
        );
        return true;
      }),
      priority: SqliteOperationPriority.interactive,
    );
  }

  Future<bool> isFavorite({
    required String title,
    required String sqlText,
  }) async {
    final rows = await database.readSelect(
      'SELECT 1 FROM sql_favorites WHERE title = ? AND sql_text = ? LIMIT 1',
      variables: [
        Variable.withString(title),
        Variable.withString(sqlText),
      ],
    );
    return rows.isNotEmpty;
  }

  Future<List<Map<String, dynamic>>> loadFavorites({
    int? folderId,
    String? search,
  }) async {
    final conditions = <String>[];
    final variables = <Variable<Object>>[];
    if (folderId != null) {
      conditions.add('folder_id = ?');
      variables.add(Variable.withInt(folderId));
    }
    if (search != null && search.trim().isNotEmpty) {
      conditions.add('(title LIKE ? OR sql_text LIKE ?)');
      final pattern = '%${search.trim()}%';
      variables
        ..add(Variable.withString(pattern))
        ..add(Variable.withString(pattern));
    }
    final where =
        conditions.isEmpty ? '' : 'WHERE ${conditions.join(' AND ')} ';
    final rows = await database.readSelect(
      'SELECT MIN(id) AS id, title, sql_text, MAX(folder_id) AS folder_id, '
      'MAX(created_at) AS created_at, MAX(updated_at) AS updated_at '
      'FROM sql_favorites $where GROUP BY title, sql_text ORDER BY MAX(updated_at) DESC',
      variables: variables,
    );
    return rows.map((row) => row.data).toList();
  }

  Future<void> removeFavorite(int id) {
    return _write(
      () => database.customStatement(
        'DELETE FROM sql_favorites WHERE id = ?',
        [id],
      ),
    );
  }

  Future<List<Map<String, dynamic>>> loadDocumentVersions(
    int documentId, {
    int limit = 50,
  }) async {
    final rows = await database.readSelect(
      'SELECT * FROM sql_document_versions '
      'WHERE document_id = ? ORDER BY created_at DESC LIMIT ?',
      variables: [
        Variable.withInt(documentId),
        Variable.withInt(limit),
      ],
    );
    return rows.map((row) => row.data).toList();
  }

  Future<List<Map<String, dynamic>>> loadLayouts() async {
    final rows = await database.readSelect(
      'SELECT * FROM sql_workspace_layouts ORDER BY is_default DESC, name',
    );
    return rows.map((row) => row.data).toList();
  }

  Future<void> saveLayout(
    String name,
    String layoutJson, {
    bool isDefault = false,
  }) {
    return _write(
      () => database.customStatement(
        'INSERT INTO sql_workspace_layouts(name, layout_json, is_default, updated_at) '
        'VALUES (?, ?, ?, ?) ON CONFLICT(name) DO UPDATE SET '
        'layout_json = excluded.layout_json, is_default = excluded.is_default, '
        'updated_at = excluded.updated_at',
        [
          name,
          layoutJson,
          isDefault ? 1 : 0,
          DateTime.now().millisecondsSinceEpoch,
        ],
      ),
    );
  }

  Future<List<Map<String, dynamic>>> loadSqlViews({String? search}) async {
    final q = search?.trim() ?? '';
    final rows = await database.readSelect(
      'SELECT * FROM sql_studio_views WHERE ? = \'\' OR title LIKE ? OR description LIKE ? OR category LIKE ? OR sql_text LIKE ? '
      'ORDER BY is_favorite DESC, category COLLATE NOCASE, title COLLATE NOCASE',
      variables: [
        Variable.withString(q),
        ...List.filled(4, Variable.withString('%$q%')),
      ],
    );
    return rows.map((row) => row.data).toList();
  }

  Future<void> saveSqlView({
    int? id,
    required String title,
    required String description,
    required String category,
    required String sqlText,
    bool favorite = false,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (id == null) {
      await _write(
        () => database.customStatement(
          'INSERT INTO sql_studio_views(title, description, category, sql_text, is_favorite, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
          [title, description, category, sqlText, favorite ? 1 : 0, now, now],
        ),
      );
    } else {
      await _write(
        () => database.customStatement(
          'UPDATE sql_studio_views SET title = ?, description = ?, category = ?, sql_text = ?, is_favorite = ?, updated_at = ? WHERE id = ?',
          [title, description, category, sqlText, favorite ? 1 : 0, now, id],
        ),
      );
    }
  }

  Future<void> deleteSqlView(int id) => _write(() => database
      .customStatement('DELETE FROM sql_studio_views WHERE id = ?', [id]),
  );

  Future<void> toggleSqlViewFavorite(int id, bool favorite) => _write(
        () => database.customStatement(
          'UPDATE sql_studio_views SET is_favorite = ?, updated_at = ? WHERE id = ?',
          [favorite ? 1 : 0, DateTime.now().millisecondsSinceEpoch, id],
        ),
      );

  Future<List<Map<String, dynamic>>> loadVisualViews({String? search}) async {
    final q = search?.trim() ?? '';
    final rows = await database.readSelect(
      'SELECT * FROM sql_studio_visual_views WHERE ? = \'\' OR title LIKE ? OR description LIKE ? OR category LIKE ? OR source_sql LIKE ? '
      'ORDER BY is_favorite DESC, category COLLATE NOCASE, title COLLATE NOCASE',
      variables: [
        Variable.withString(q),
        ...List.filled(4, Variable.withString('%$q%')),
      ],
    );
    return rows.map((row) => row.data).toList();
  }

  Future<void> saveVisualView({
    int? id,
    required String title,
    required String description,
    required String category,
    required String visualizationType,
    required String sourceSql,
    required String configJson,
    bool favorite = false,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (id == null) {
      await _write(
        () => database.customStatement(
          'INSERT INTO sql_studio_visual_views(title, description, category, visualization_type, source_sql, config_json, is_favorite, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [
            title,
            description,
            category,
            visualizationType,
            sourceSql,
            configJson,
            favorite ? 1 : 0,
            now,
            now,
          ],
        ),
      );
    } else {
      await _write(
        () => database.customStatement(
          'UPDATE sql_studio_visual_views SET title = ?, description = ?, category = ?, visualization_type = ?, source_sql = ?, config_json = ?, is_favorite = ?, updated_at = ? WHERE id = ?',
          [
            title,
            description,
            category,
            visualizationType,
            sourceSql,
            configJson,
            favorite ? 1 : 0,
            now,
            id,
          ],
        ),
      );
    }
  }

  Future<void> deleteVisualView(int id) => _write(
        () => database.customStatement(
          'DELETE FROM sql_studio_visual_views WHERE id = ?',
          [id],
        ),
      );

  Future<void> toggleVisualViewFavorite(int id, bool favorite) => _write(
        () => database.customStatement(
          'UPDATE sql_studio_visual_views SET is_favorite = ?, updated_at = ? WHERE id = ?',
          [favorite ? 1 : 0, DateTime.now().millisecondsSinceEpoch, id],
        ),
      );

  SqlStudioDocument _documentFromRow(QueryRow row) {
    final createdAt =
        DateTime.fromMillisecondsSinceEpoch(row.read<int>('created_at'));
    final updatedAt =
        DateTime.fromMillisecondsSinceEpoch(row.read<int>('updated_at'));
    return SqlStudioDocument(
      id: row.read<int>('id'),
      title: row.read<String>('title'),
      sqlText: row.read<String>('sql_text'),
      cursorOffset: row.read<int>('cursor_offset'),
      scrollOffset: row.read<double>('scroll_offset'),
      folderId: row.readNullable<int>('folder_id'),
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }
}
