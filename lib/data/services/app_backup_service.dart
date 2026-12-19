import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import '../database/sql_studio_database.dart';
import '../database/sqlite_operation_scheduler.dart';
import '../storage/app_storage.dart';

/// Creates and restores ZIP backups without exporting Windows credentials.
class AppBackupService {
  AppBackupService._();

  static const _queryTables = [
    'sql_folders',
    'sql_documents',
    'sql_document_versions',
    'sql_favorites',
    'sql_query_history',
    'sql_studio_views',
    'sql_studio_visual_views',
  ];

  static Future<Uint8List> createFullBackup(
    SqlStudioDatabase database,
  ) async {
    final archive = Archive();
    final storage = await AppStorage.directory;
    final temporaryDirectory =
        await Directory.systemTemp.createTemp('medialog_backup_');
    try {
      final snapshot = File(
        p.join(temporaryDirectory.path, 'sql_studio.sqlite'),
      );
      final escapedPath = snapshot.path.replaceAll("'", "''");
      await SqliteWriteCoordinator.instance.run<void>(
        action: () => database.customStatement(
          "VACUUM INTO '$escapedPath'",
        ),
        priority: SqliteOperationPriority.critical,
      );
      if (!await snapshot.exists() || await snapshot.length() < 16) {
        throw StateError('SQLite не создала корректный файл резервной копии.');
      }
      _addFile(archive, snapshot, 'sql_studio.sqlite');

      if (await storage.exists()) {
        await for (final entity in storage.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is! File) continue;
          final relative = p.relative(entity.path, from: storage.path);
          final firstSegment = relative.split(Platform.pathSeparator).first;
          final name = p.basename(entity.path);
          if (firstSegment.startsWith('.restore_pending_') ||
              firstSegment.startsWith('.before_restore_') ||
              name == 'sql_studio.sqlite' ||
              name.startsWith('sql_studio.sqlite-') ||
              name == 'sql_studio.sqlite.write.lock' ||
              name.endsWith('.tmp') ||
              name.endsWith('.bak')) {
            continue;
          }
          _addFile(archive, entity, p.join('application_data', relative));
        }
      }

      _addText(
        archive,
        'backup_manifest.json',
        jsonEncode({
          'format': 'medialog-backup',
          'version': 1,
          'type': 'full',
        }),
      );
      _addText(
        archive,
        'BACKUP_INFO.txt',
        'Medialog Report Studio full backup\n'
        'Created: ${DateTime.now().toIso8601String()}\n'
        'Contains a consistent SQLite snapshot and application data files.\n'
        'SQL Server passwords are not included. They remain in Windows '
        'secure storage.\n',
      );
      return Uint8List.fromList(ZipEncoder().encode(archive));
    } finally {
      if (await temporaryDirectory.exists()) {
        await temporaryDirectory.delete(recursive: true);
      }
    }
  }

  static Future<Uint8List> createQueriesBackup(
    SqlStudioDatabase database,
  ) async {
    final archive = Archive();
    final exported = <String, dynamic>{};
    for (final table in _queryTables) {
      final rows = await database.readSelect('SELECT * FROM $table');
      exported[table] = rows.map((row) => row.data).toList();
    }
    _addText(
      archive,
      'queries.json',
      const JsonEncoder.withIndent('  ').convert(exported),
    );
    _addText(
      archive,
      'backup_manifest.json',
      jsonEncode({
        'format': 'medialog-backup',
        'version': 1,
        'type': 'queries',
      }),
    );
    _addText(
      archive,
      'BACKUP_INFO.txt',
      'Medialog Report Studio SQL queries backup\n'
      'Created: ${DateTime.now().toIso8601String()}\n'
      'Contains query documents, folders, saved versions, favorites, '
      'execution history, and saved SQL/visual views.\n'
      'Does not contain database metadata cache, connection profiles, '
      'or passwords.\n',
    );
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  /// Detects the backup type by manifest or by the legacy archive contents.
  static String detectBackupType(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final files = archive.files.where((file) => file.isFile);
    ArchiveFile? manifest;
    var hasDatabase = false;
    var hasQueries = false;
    for (final file in files) {
      if (file.name == 'backup_manifest.json') manifest = file;
      if (file.name == 'sql_studio.sqlite') hasDatabase = true;
      if (file.name == 'queries.json') hasQueries = true;
    }

    if (manifest != null) {
      final decoded = jsonDecode(utf8.decode(manifest.content as List<int>));
      if (decoded is Map<String, dynamic> &&
          decoded['format'] == 'medialog-backup' &&
          (decoded['type'] == 'full' || decoded['type'] == 'queries')) {
        return decoded['type'] as String;
      }
      throw const FormatException('Манифест резервной копии повреждён.');
    }
    if (hasDatabase) return 'full';
    if (hasQueries) return 'queries';
    throw const FormatException(
      'Архив не распознан: в нём нет базы SQL Studio или файла queries.json.',
    );
  }

  /// Query archives are imported immediately. Full archives are staged and
  /// applied before SQLite opens on the next application launch.
  static Future<String> restoreBackup(
    Uint8List bytes,
    SqlStudioDatabase database,
  ) async {
    final type = detectBackupType(bytes);
    final archive = ZipDecoder().decodeBytes(bytes);

    if (type == 'queries') {
      ArchiveFile? queryFile;
      for (final file in archive.files) {
        if (file.isFile && file.name == 'queries.json') {
          queryFile = file;
          break;
        }
      }
      if (queryFile == null) {
        throw const FormatException('В архиве отсутствует queries.json.');
      }
      final payload = jsonDecode(utf8.decode(queryFile.content as List<int>));
      if (payload is! Map<String, dynamic>) {
        throw const FormatException('Файл запросов имеет неверный формат.');
      }
      await _restoreQueries(payload, database);
      return type;
    }

    final storage = await AppStorage.directory;
    final staging = Directory(p.join(
      storage.path,
      '.restore_pending_${DateTime.now().millisecondsSinceEpoch}',
    ));
    await staging.create(recursive: true);
    try {
      var databaseFound = false;
      for (final entry in archive.files) {
        if (!entry.isFile) continue;
        final normalized = p.posix.normalize(entry.name.replaceAll(r'\', '/'));
        final segments = normalized.split('/');
        if (normalized.startsWith('../') ||
            normalized == '..' ||
            p.posix.isAbsolute(normalized) ||
            segments.any((part) =>
                part == '.' || part == '..' || part.contains(':'))) {
          throw const FormatException('В архиве обнаружен небезопасный путь.');
        }
        if (normalized != 'sql_studio.sqlite' &&
            !normalized.startsWith('application_data/')) {
          continue;
        }
        final destination = File(
          p.joinAll([staging.path, ...segments]),
        );
        await destination.parent.create(recursive: true);
        final content = entry.content;
        if (content is! List<int>) {
          throw FormatException('Не удалось прочитать файл ${entry.name}.');
        }
        await destination.writeAsBytes(content, flush: true);
        if (normalized == 'sql_studio.sqlite') {
          databaseFound = content.length >= 16 &&
              String.fromCharCodes(content.take(15)) == 'SQLite format 3';
        }
      }
      if (!databaseFound) {
        throw const FormatException(
          'Полный бэкап не содержит корректную базу SQLite.',
        );
      }
      await AppStorage.scheduleFullBackupRestore(staging);
      return type;
    } catch (_) {
      if (await staging.exists()) await staging.delete(recursive: true);
      rethrow;
    }
  }

  static Future<void> _restoreQueries(
    Map<String, dynamic> payload,
    SqlStudioDatabase database,
  ) async {
    const allowedColumns = <String, Set<String>>{
      'sql_folders': {'id', 'name', 'parent_id', 'created_at', 'updated_at'},
      'sql_documents': {
        'id',
        'title',
        'sql_text',
        'folder_id',
        'cursor_offset',
        'scroll_offset',
        'created_at',
        'updated_at',
      },
      'sql_document_versions': {
        'id',
        'document_id',
        'title',
        'sql_text',
        'created_at',
      },
      'sql_favorites': {
        'id',
        'title',
        'sql_text',
        'folder_id',
        'created_at',
        'updated_at',
      },
      'sql_query_history': {
        'id',
        'document_id',
        'title',
        'sql_text',
        'database_name',
        'started_at',
        'duration_ms',
        'row_count',
        'was_truncated',
        'success',
        'error_text',
      },
      'sql_studio_views': {
        'id',
        'title',
        'description',
        'category',
        'sql_text',
        'is_favorite',
        'created_at',
        'updated_at',
      },
      'sql_studio_visual_views': {
        'id',
        'title',
        'description',
        'category',
        'visualization_type',
        'source_sql',
        'config_json',
        'is_favorite',
        'created_at',
        'updated_at',
      },
    };

    const requiredTables = [
      'sql_folders',
      'sql_documents',
      'sql_document_versions',
      'sql_favorites',
      'sql_query_history',
    ];
    const optionalTables = ['sql_studio_views', 'sql_studio_visual_views'];
    for (final table in requiredTables) {
      if (payload[table] is! List) {
        throw FormatException('В резервной копии отсутствует таблица $table.');
      }
    }
    for (final table in optionalTables) {
      if (payload.containsKey(table) && payload[table] is! List) {
        throw FormatException('Таблица $table в резервной копии повреждена.');
      }
    }
    final tablesToRestore = [
      ...requiredTables,
      ...optionalTables.where(payload.containsKey),
    ];

    await SqliteWriteCoordinator.instance.run<void>(
      action: () => database.transaction(() async {
        if (payload.containsKey('sql_studio_visual_views')) {
          await database.customStatement('DELETE FROM sql_studio_visual_views');
        }
        if (payload.containsKey('sql_studio_views')) {
          await database.customStatement('DELETE FROM sql_studio_views');
        }
        await database.customStatement('DELETE FROM sql_query_history');
        await database.customStatement('DELETE FROM sql_favorites');
        await database.customStatement('DELETE FROM sql_document_versions');
        await database.customStatement('DELETE FROM sql_documents');
        await database.customStatement('DELETE FROM sql_folders');

        for (final table in tablesToRestore) {
          final rows = payload[table] as List<dynamic>;
          for (final rawRow in rows) {
            if (rawRow is! Map<String, dynamic> || rawRow.isEmpty) {
              throw FormatException('Некорректная запись в таблице $table.');
            }
            final columns = rawRow.keys.toList();
            if (columns.any((column) =>
                !allowedColumns[table]!.contains(column))) {
              throw FormatException(
                'В таблице $table обнаружены неизвестные столбцы.',
              );
            }
            final placeholders = List.filled(columns.length, '?').join(', ');
            final quotedColumns =
                columns.map((column) => '"$column"').join(', ');
            await database.customStatement(
              'INSERT INTO "$table" ($quotedColumns) VALUES ($placeholders)',
              columns.map((column) => rawRow[column]).toList(),
            );
          }
        }
      }),
      priority: SqliteOperationPriority.critical,
    );
  }

  static void _addFile(Archive archive, File file, String archivePath) {
    final bytes = file.readAsBytesSync();
    archive.addFile(
      ArchiveFile(
        archivePath.split(Platform.pathSeparator).join('/'),
        bytes.length,
        bytes,
      ),
    );
  }

  static void _addText(Archive archive, String name, String value) {
    final bytes = utf8.encode(value);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }
}
