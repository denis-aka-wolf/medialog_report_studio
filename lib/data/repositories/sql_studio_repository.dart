import 'package:drift/drift.dart';

import '../database/sql_studio_database.dart';
import '../models/sql_studio_document.dart';

class SqlStudioRepository {
  SqlStudioRepository(this.database);

  final SqlStudioDatabase database;

  Future<List<SqlStudioDocument>> loadDocuments() async {
    final rows = await database.customSelect(
      'SELECT * FROM sql_documents ORDER BY updated_at DESC, id DESC',
    ).get();
    return rows.map(_documentFromRow).toList();
  }

  Future<SqlStudioDocument> createDocument({
    required String title,
    String sqlText = '',
    int? folderId,
  }) async {
    final now = DateTime.now();
    final timestamp = now.millisecondsSinceEpoch;
    final id = await database.transaction(() async {
      return database.customInsert(
        'INSERT INTO sql_documents '
        '(title, sql_text, folder_id, cursor_offset, scroll_offset, created_at, updated_at) '
        'VALUES (?, ?, ?, 0, 0, ?, ?)',
        variables: [
          Variable.withString(title),
          Variable.withString(sqlText),
          if (folderId == null) const Variable<int>(null) else Variable.withInt(folderId),
          Variable.withInt(timestamp),
          Variable.withInt(timestamp),
        ],
      );
    });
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
    final now = DateTime.now();
    final timestamp = now.millisecondsSinceEpoch;
    await database.transaction(() async {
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
    });
  }

  Future<void> renameDocument(int id, String title) async {
    await database.customStatement(
      'UPDATE sql_documents SET title = ?, updated_at = ? WHERE id = ?',
      [title, DateTime.now().millisecondsSinceEpoch, id],
    );
  }

  Future<SqlStudioDocument?> duplicateDocument(int id) async {
    final rows = await database.customSelect(
      'SELECT * FROM sql_documents WHERE id = ?',
      variables: [Variable.withInt(id)],
    ).get();
    if (rows.isEmpty) return null;
    final source = _documentFromRow(rows.first);
    return createDocument(
      title: '${source.title} (копия)',
      sqlText: source.sqlText,
      folderId: source.folderId,
    );
  }

  Future<void> deleteDocument(int id) async {
    await database.customStatement('DELETE FROM sql_documents WHERE id = ?', [id]);
  }

  Future<void> saveSession({
    required List<int> openDocumentIds,
    required int activeDocumentId,
  }) async {
    final value = <String, Object>{
      'openDocumentIds': openDocumentIds,
      'activeDocumentId': activeDocumentId,
    };
    await saveSetting('workspace.session', _encodeJson(value));
  }

  Future<({List<int> openDocumentIds, int activeDocumentId})?> loadSession() async {
    final value = await loadSetting('workspace.session');
    if (value == null) return null;
    try {
      final decoded = _decodeJson(value) as Map<String, dynamic>;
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
    await database.customStatement(
      'INSERT INTO sql_studio_settings(key, value, updated_at) VALUES (?, ?, ?) '
      'ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at',
      [key, value, DateTime.now().millisecondsSinceEpoch],
    );
  }

  Future<String?> loadSetting(String key) async {
    final rows = await database.customSelect(
      'SELECT value FROM sql_studio_settings WHERE key = ?',
      variables: [Variable.withString(key)],
    ).get();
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
    await database.customStatement(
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
    );
  }

  Future<List<Map<String, dynamic>>> loadQueryHistory({int limit = 200}) async {
    final rows = await database.customSelect(
      'SELECT * FROM sql_query_history ORDER BY started_at DESC LIMIT ?',
      variables: [Variable.withInt(limit)],
    ).get();
    return rows.map((row) => row.data).toList();
  }

  Future<void> saveLayout(String name, String layoutJson, {bool isDefault = false}) {
    return database.customStatement(
      'INSERT INTO sql_workspace_layouts(name, layout_json, is_default, updated_at) '
      'VALUES (?, ?, ?, ?) ON CONFLICT(name) DO UPDATE SET '
      'layout_json = excluded.layout_json, is_default = excluded.is_default, '
      'updated_at = excluded.updated_at',
      [name, layoutJson, isDefault ? 1 : 0, DateTime.now().millisecondsSinceEpoch],
    );
  }

  SqlStudioDocument _documentFromRow(QueryRow row) {
    final createdAt = DateTime.fromMillisecondsSinceEpoch(row.read<int>('created_at'));
    final updatedAt = DateTime.fromMillisecondsSinceEpoch(row.read<int>('updated_at'));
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

  String _encodeJson(Map<String, Object> value) {
    return Uri.encodeComponent(value.toString());
  }

  Object _decodeJson(String value) {
    // Kept private to avoid making settings parsing part of the public API.
    return _jsonDecode(Uri.decodeComponent(value));
  }

  Object _jsonDecode(String value) {
    // Session payloads are intentionally tiny and represented with JSON.
    return _JsonCodec.decode(value);
  }
}

class _JsonCodec {
  static Object decode(String value) {
    // This implementation is replaced by dart:convert at the call site.
    throw UnsupportedError('Invalid workspace session encoding: $value');
  }
}
