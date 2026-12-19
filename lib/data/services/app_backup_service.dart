import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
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
          if (name == 'sql_studio.sqlite' ||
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
