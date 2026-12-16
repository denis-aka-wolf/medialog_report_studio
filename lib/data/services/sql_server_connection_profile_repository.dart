import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../models/sql_server_connection_profile.dart';

/// Stores connection settings locally. Passwords are deliberately excluded.
class SqlServerConnectionProfileRepository {
  static const _fileName = 'connection_profiles.json';

  Future<File> _profileFile() async {
    final directory = await getApplicationSupportDirectory();
    await directory.create(recursive: true);
    return File('${directory.path}${Platform.pathSeparator}$_fileName');
  }

  Future<List<SqlServerConnectionProfile>> loadAll() async {
    final file = await _profileFile();
    if (!await file.exists()) return const [];

    final contents = await file.readAsString();
    if (contents.trim().isEmpty) return const [];

    final decoded = jsonDecode(contents);
    if (decoded is! List) {
      throw const FormatException(
        'Файл профилей подключений имеет неверный формат.',
      );
    }

    return decoded
        .whereType<Map<String, dynamic>>()
        .map(SqlServerConnectionProfile.fromJson)
        .toList(growable: false);
  }

  Future<void> saveAll(List<SqlServerConnectionProfile> profiles) async {
    final file = await _profileFile();
    final temporaryFile = File('${file.path}.tmp');
    final backupFile = File('${file.path}.bak');
    final payload = jsonEncode(
      profiles.map((profile) => profile.toJson()).toList(),
    );

    await temporaryFile.writeAsString(payload, flush: true);

    final hadOriginal = await file.exists();
    if (hadOriginal) {
      if (await backupFile.exists()) {
        await backupFile.delete();
      }
      await file.rename(backupFile.path);
    }

    try {
      await temporaryFile.rename(file.path);
      if (await backupFile.exists()) {
        await backupFile.delete();
      }
    } catch (_) {
      final backupExists = await backupFile.exists();
      final targetExists = await file.exists();
      if (hadOriginal && backupExists && !targetExists) {
        await backupFile.rename(file.path);
      }
      rethrow;
    }
  }
}
