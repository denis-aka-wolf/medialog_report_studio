import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../database/sql_studio_database.dart';
import '../database/sqlite_operation_scheduler.dart';
import '../storage/app_storage.dart';

/// Builds portable ZIP backups without exposing credentials from Windows
/// secure storage.
class AppBackupService {
  AppBackupService._();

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
      if (!await snapshot.exists()) {
        throw StateError('SQLite не создала файл резервной копии.');
      }
      _addFile(archive, snapshot, 'sql_studio.sqlite');

      if (await storage.exists()) {
        await for (final entity in storage.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is! File) continue;
          final relative = p.relative(entity.path, from: storage.path);
          final name = p.basename(entity.path);
          if (relative.split(Platform.pathSeparator).first.startsWith('.restore_pending_') ||
              relative.split(Platform.pathSeparator).first.startsWith('.before_restore_') ||
              name == 'sql_studio.sqlite.restore.tmp' ||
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
        jsonEncode({'format': 'medialog-backup', 'version': 1, 'type': 'full'}),
      );
      _addText(
        archive,
        'BACKUP_INFO.txt',
        'Medialog Report Studio full backup\n'
        'Created: ${DateTime.now().toIso8601String()}\n'
        'Contains a consistent SQLite snapshot and application data files.\n'
        'SQL Server passwords are not included. They remain in Windows '
        'secure storage and must not be exported into a ZIP archive.\n',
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
    const tables = [
      'sql_folders',
      'sql_documents',
      'sql_document_versions',
      'sql_favorites',
      'sql_query_history',
    ];
    final archive = Archive();
    final exported = <String, dynamic>{};
    for (final table in tables) {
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
      jsonEncode({'format': 'medialog-backup', 'version': 1, 'type': 'queries'}),
    );
    _addText(
      archive,
      'BACKUP_INFO.txt',
      'Medialog Report Studio SQL queries backup\n'
      'Created: ${DateTime.now().toIso8601String()}\n'
      'Contains query documents, folders, saved versions, favorites, '
      'and execution history.\n'
      'Does not contain database metadata cache, connection profiles, '
      'or passwords.\n',
    );
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }


  /// Detects the backup type from its contents, including archives created
  /// before the explicit manifest was introduced.
  static String detectBackupType(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final files = archive.files.where((file) => file.isFile).toList();
    final manifestFile = files.where(
      (file) => file.name == 'backup_manifest.json',
    );
    if (manifestFile.isNotEmpty) {
      final decoded = jsonDecode(utf8.decode(
        manifestFile.first.content as List<int>,
      ));
      if (decoded is Map<String, dynamic> &&
          decoded['format'] == 'medialog-backup' &&
          (decoded['type'] == 'full' || decoded['type'] == 'queries')) {
        return decoded['type'] as String;
      }
      throw const FormatException('Файл манифеста резервной копии повреждён.');
    }
    final hasDatabase = files.any((file) => file.name == 'sql_studio.sqlite');
    final hasQueries = files.any((file) => file.name == 'queries.json');
    if (hasDatabase) return 'full';
    if (hasQueries) return 'queries';
    throw const FormatException(
      'Архив не распознан: в нём нет базы SQL Studio или файла queries.json.',
    );
  }

  /// Restores query data immediately, or stages a full restore for the next
  /// application launch so the currently opened SQLite file is never replaced.
  static Future<String> restoreBackup(
    Uint8List bytes,
    SqlStudioDatabase database,
  ) async {
    final type = detectBackupType(bytes);
    final archive = ZipDecoder().decodeBytes(bytes);
    if (type == 'queries') {
      final entry = archive.files.where(
        (file) => file.isFile && file.name == 'queries.json',
      );
      if (entry.isEmpty) {
        throw const FormatException('В архиве отсутствует queries.json.');
      }
      final payload = jsonDecode(utf8.decode(entry.first.content as List<int>));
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
      for (final entry in archive.files.where((file) => file.isFile)) {
        final normalized = p.posix.normalize(entry.name.replaceAll('\\\\', '/'));
        if (normalized.startsWith('../') ||
            normalized == '..' ||
            p.posix.isAbsolute(normalized) ||
            normalized.split('/').any((part) => part == '.' || part == '..' || part.contains(':'))) {
          throw const FormatException('В архиве обнаружен небезопасный путь.');
        }
        if (normalized != 'sql_studio.sqlite' &&
            !normalized.startsWith('application_data/')) {
          continue;
        }
        final destination = File(
          p.join(staging.path, ...normalized.split('/')),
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
        throw const FormatException('В полном бэкапе нет файла SQLite.');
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
    const tableOrder = [
      'sql_folders',
      'sql_documents',
      'sql_document_versions',
      'sql_favorites',
      'sql_query_history',
    ];
    for (final table in tableOrder) {
      if (payload[table] is! List) {
        throw FormatException('В резервной копии отсутствует таблица $table.');
      }
    }

    await SqliteWriteCoordinator.instance.run<void>(
      action: () => database.transaction(() async {
        await database.customStatement('DELETE FROM sql_query_history');
        await database.customStatement('DELETE FROM sql_favorites');
        await database.customStatement('DELETE FROM sql_document_versions');
        await database.customStatement('DELETE FROM sql_documents');
        await database.customStatement('DELETE FROM sql_folders');

        for (final table in tableOrder) {
          final rows = payload[table] as List<dynamic>;
          for (final rawRow in rows) {
            if (rawRow is! Map<String, dynamic> || rawRow.isEmpty) {
              throw FormatException('Некорректная запись в таблице $table.');
            }
            final columns = rawRow.keys.toList();
            if (columns.any((column) =>
                !RegExp(r'^[A-Za-z_][A-Za-z0-9_]*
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
).hasMatch(column))) {
              throw FormatException('Некорректное имя столбца в $table.');
            }
            final placeholders = List.filled(columns.length, '?').join(', ');
            final quotedColumns = columns.map((column) => '"$column"').join(', ');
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
