import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Stores SQL Server passwords using the platform's secure storage backend.
///
/// On Windows, flutter_secure_storage protects values with encryption keys
/// managed through Windows security facilities. Passwords never enter the
/// connection profile JSON file.
class SqlServerPasswordVault {
  SqlServerPasswordVault({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  String _key(String profileId) => 'sqlserver.profile.$profileId.password';

  Future<void> savePassword(String profileId, String password) async {
    if (profileId.isEmpty) {
      throw ArgumentError.value(profileId, 'profileId', 'Cannot be empty.');
    }
    await _storage.write(key: _key(profileId), value: password);
  }

  Future<String?> readPassword(String profileId) {
    if (profileId.isEmpty) return Future.value(null);
    return _storage.read(key: _key(profileId));
  }

  Future<bool> hasPassword(String profileId) async {
    if (profileId.isEmpty) return false;
    return _storage.containsKey(key: _key(profileId));
  }

  Future<void> deletePassword(String profileId) async {
    if (profileId.isEmpty) return;
    await _storage.delete(key: _key(profileId));
  }
}
