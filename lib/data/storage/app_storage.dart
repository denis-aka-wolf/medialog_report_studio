import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Owns the application's movable, user-visible data directory.
///
/// SharedPreferences is retained only as a small bootstrap store for the
/// selected directory and pending-migration marker. Application preferences
/// are stored in app_settings.json inside the movable directory.
class AppStorage {
  AppStorage._();

  static const _directoryKey = 'app_data_directory';
  static const _pendingKey = 'app_data_directory_pending';
  static const _sourceKey = 'app_data_directory_source';
  static const _settingsFileName = 'app_settings.json';
  static const _pendingBackupRestoreKey = 'app_backup_restore_pending';
  static const _backupRestoreSourceKey = 'app_backup_restore_source';

  static Future<String> defaultDirectory() async {
    return (await getApplicationSupportDirectory()).path;
  }

  static Future<String> directoryPath() async {
    final preferences = await SharedPreferences.getInstance();
    final configured = preferences.getString(_directoryKey)?.trim();
    return configured == null || configured.isEmpty
        ? defaultDirectory()
        : p.normalize(configured);
  }

  static Future<Directory> get directory async =>
      Directory(await directoryPath());

  static Future<String?> readString(
    String key, {
    String? legacySharedPreferenceKey,
  }) async {
    final file = File(p.join(await directoryPath(), _settingsFileName));
    if (await file.exists()) {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic> && decoded[key] is String) {
        return decoded[key] as String;
      }
    }

    if (legacySharedPreferenceKey == null) return null;
    final preferences = await SharedPreferences.getInstance();
    final legacyValue = preferences.getString(legacySharedPreferenceKey);
    if (legacyValue != null) {
      await writeString(key, legacyValue);
    }
    return legacyValue;
  }

  static Future<void> writeString(String key, String value) async {
    final directory = await AppStorage.directory;
    await directory.create(recursive: true);
    final file = File(p.join(directory.path, _settingsFileName));
    final values = <String, dynamic>{};
    if (await file.exists()) {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic>) values.addAll(decoded);
    }
    values[key] = value;
    final temporary = File('${file.path}.tmp');
    final backup = File('${file.path}.bak');
    await temporary.writeAsString(jsonEncode(values), flush: true);
    final hadOriginal = await file.exists();
    if (hadOriginal) {
      if (await backup.exists()) await backup.delete();
      await file.rename(backup.path);
    }
    try {
      await temporary.rename(file.path);
      if (await backup.exists()) await backup.delete();
    } catch (_) {
      if (hadOriginal &&
          await backup.exists() &&
          !await file.exists()) {
        await backup.rename(file.path);
      }
      rethrow;
    }
  }

  static Future<void> requestDirectoryMigration(String requestedPath) async {
    final normalized = p.normalize(requestedPath.trim());
    if (normalized.isEmpty || !p.isAbsolute(normalized)) {
      throw ArgumentError('Укажите абсолютный путь к каталогу.');
    }

    final currentPath = await directoryPath();
    if (p.equals(currentPath, normalized)) {
      throw ArgumentError('Выбран текущий каталог данных.');
    }
    final supportPath = (await getApplicationSupportDirectory()).path;
    if (p.equals(supportPath, normalized) ||
        p.isWithin(currentPath, normalized) ||
        p.isWithin(supportPath, normalized)) {
      throw ArgumentError(
        'Нельзя переносить хранилище во вложенный каталог исходных данных.',
      );
    }

    final preferences = await SharedPreferences.getInstance();
    if (preferences.getBool(_pendingKey) == true) {
      throw ArgumentError(
        'Перенос уже запланирован. Перезапустите приложение перед новым переносом.',
      );
    }

    final target = Directory(normalized);
    await target.create(recursive: true);
    final knownFiles = [
      'sql_studio.sqlite',
      'connection_profiles.json',
      _settingsFileName,
    ];
    for (final name in knownFiles) {
      if (await File(p.join(target.path, name)).exists()) {
        throw ArgumentError(
          'В выбранном каталоге уже есть файл $name. Выберите пустой каталог.',
        );
      }
    }

    await preferences.setString(_sourceKey, currentPath);
    await preferences.setString(_directoryKey, normalized);
    await preferences.setBool(_pendingKey, true);
  }

  /// Stages a full backup for replacement before SQLite is opened next time.
  static Future<void> scheduleFullBackupRestore(Directory staging) async {
    final preferences = await SharedPreferences.getInstance();
    if (preferences.getBool(_pendingKey) == true ||
        preferences.getBool(_pendingBackupRestoreKey) == true) {
      throw StateError(
        'Уже запланирована операция с хранилищем. Перезапустите приложение.',
      );
    }
    final database = File(p.join(staging.path, 'sql_studio.sqlite'));
    if (!await database.exists() || await database.length() == 0) {
      throw StateError('В архиве отсутствует корректный файл SQLite.');
    }
    await preferences.setString(_backupRestoreSourceKey, staging.path);
    await preferences.setBool(_pendingBackupRestoreKey, true);
  }

  static Future<void> _completePendingBackupRestore(
    SharedPreferences preferences,
  ) async {
    final sourcePath = preferences.getString(_backupRestoreSourceKey);
    if (sourcePath == null || sourcePath.isEmpty) {
      throw StateError('Не найден подготовленный архив для восстановления.');
    }
    final staging = Directory(sourcePath);
    final sourceDatabase = File(p.join(sourcePath, 'sql_studio.sqlite'));
    if (!await sourceDatabase.exists() || await sourceDatabase.length() == 0) {
      throw StateError('Подготовленный файл SQLite отсутствует или пуст.');
    }

    final current = await directory;
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final backupRoot = Directory(p.join(current.path, '.before_restore_$stamp'));
    await backupRoot.create(recursive: true);

    // Move the entire current user data set aside first. This makes a full
    // restore a true replacement rather than leaving newer files behind.
    await for (final entity in current.list(followLinks: false)) {
      if (p.equals(p.normalize(entity.path), p.normalize(staging.path)) ||
          p.equals(p.normalize(entity.path), p.normalize(backupRoot.path))) {
        continue;
      }
      if (entity is File &&
          p.basename(entity.path) == 'sql_studio.sqlite.write.lock') {
        continue;
      }
      final target = p.join(backupRoot.path, p.basename(entity.path));
      await entity.rename(target);
    }

    final stagedDatabase = File(p.join(staging.path, 'sql_studio.sqlite'));
    await stagedDatabase.copy('${current.path}/sql_studio.sqlite.restore.tmp');
    await File('${current.path}/sql_studio.sqlite.restore.tmp').rename(
      p.join(current.path, 'sql_studio.sqlite'),
    );

    final archivedData = Directory(p.join(staging.path, 'application_data'));
    if (await archivedData.exists()) {
      await for (final entity in archivedData.list(
        recursive: true,
        followLinks: false,
      )) {
        final relative = p.relative(entity.path, from: archivedData.path);
        final targetPath = p.join(current.path, relative);
        if (entity is Directory) {
          await Directory(targetPath).create(recursive: true);
        } else if (entity is File) {
          final target = File(targetPath);
          await target.parent.create(recursive: true);
          await entity.copy(target.path);
        }
      }
    }

    await preferences.setBool(_pendingBackupRestoreKey, false);
    await preferences.remove(_backupRestoreSourceKey);
    if (await staging.exists()) {
      await staging.delete(recursive: true);
    }
  }

  /// Completes the copy before any database connection is opened.
  /// Source files are retained as a safety copy.
  static Future<void> completePendingMigration() async {
    final preferences = await SharedPreferences.getInstance();
    if (preferences.getBool(_pendingBackupRestoreKey) == true) {
      await _completePendingBackupRestore(preferences);
      return;
    }
    if (preferences.getBool(_pendingKey) != true) {
      // Older releases kept the default database in <support>/data.
      // Keep existing installations intact when upgrading without a move.
      final support = await getApplicationSupportDirectory();
      final currentPath = await directoryPath();
      if (!p.equals(
        p.normalize(currentPath),
        p.normalize(support.path),
      )) {
        // Earlier versions moved only SQLite. Consolidate the remaining
        // support-directory files (notably connection_profiles.json) now.
        await _copyDirectoryContents(
          support,
          Directory(currentPath),
          skipLegacyDatabaseFolder: true,
        );
      } else {
        final legacyDatabase =
            File(p.join(support.path, 'data', 'sql_studio.sqlite'));
        final currentDatabase =
            File(p.join(support.path, 'sql_studio.sqlite'));
        if (await legacyDatabase.exists() &&
            !await currentDatabase.exists()) {
          await _copyFileIfMissing(legacyDatabase, currentDatabase);
          for (final suffix in ['-wal', '-shm']) {
            final sidecar = File('${legacyDatabase.path}$suffix');
            if (await sidecar.exists()) {
              await _copyFileIfMissing(
                sidecar,
                File('${currentDatabase.path}$suffix'),
              );
            }
          }
        }
      }
      return;
    }

    final destinationPath = await directoryPath();
    final destination = Directory(destinationPath);
    await destination.create(recursive: true);
    final support = await getApplicationSupportDirectory();
    final sourcePath = preferences.getString(_sourceKey) ?? support.path;

    await _copyDirectoryContents(
      support,
      destination,
      skipLegacyDatabaseFolder: true,
    );
    final source = Directory(sourcePath);
    if (p.normalize(source.path) != p.normalize(support.path)) {
      await _copyDirectoryContents(source, destination);
    }

    final databaseCandidates = [
      File(p.join(sourcePath, 'sql_studio.sqlite')),
      File(p.join(support.path, 'data', 'sql_studio.sqlite')),
    ];
    File? sourceDatabase;
    for (final candidate in databaseCandidates) {
      if (await candidate.exists()) {
        sourceDatabase = candidate;
        break;
      }
    }
    if (sourceDatabase != null) {
      final targetDatabase =
          File(p.join(destination.path, 'sql_studio.sqlite'));
      if (!await targetDatabase.exists()) {
        await _copyFileIfMissing(sourceDatabase, targetDatabase);
        for (final suffix in ['-wal', '-shm']) {
          final sidecar = File('${sourceDatabase.path}$suffix');
          if (await sidecar.exists()) {
            await _copyFileIfMissing(
              sidecar,
              File('${targetDatabase.path}$suffix'),
            );
          }
        }
      }
    }

    await preferences.setBool(_pendingKey, false);
    await preferences.remove(_sourceKey);
  }

  static Future<void> _copyFileIfMissing(
    File source,
    File destination,
  ) async {
    if (await destination.exists()) return;
    await destination.parent.create(recursive: true);
    final temporary = File('${destination.path}.migration.tmp');
    if (await temporary.exists()) await temporary.delete();
    await source.copy(temporary.path);
    final sourceLength = await source.length();
    final copiedLength = await temporary.length();
    if (sourceLength != copiedLength) {
      await temporary.delete();
      throw FileSystemException(
        'Не удалось проверить скопированный файл.',
        source.path,
      );
    }
    await temporary.rename(destination.path);
  }

  static Future<void> _copyDirectoryContents(
    Directory source,
    Directory destination, {
    bool skipLegacyDatabaseFolder = false,
  }) async {
    if (!await source.exists()) return;
    await for (final entity in source.list(followLinks: false)) {
      if (skipLegacyDatabaseFolder &&
          entity is Directory &&
          p.basename(entity.path) == 'data') {
        continue;
      }
      if (entity is File &&
          p.basename(entity.path) == 'sql_studio.sqlite.write.lock') {
        continue;
      }
      final relative = p.relative(entity.path, from: source.path);
      final targetPath = p.join(destination.path, relative);
      if (entity is Directory) {
        await _copyDirectoryContents(
          entity,
          Directory(targetPath),
        );
      } else if (entity is File) {
        final target = File(targetPath);
        if (!await target.exists()) {
          await _copyFileIfMissing(entity, target);
        }
      }
    }
  }
}
