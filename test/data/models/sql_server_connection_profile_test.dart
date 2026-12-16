import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_report_studio/data/models/sql_server_connection_profile.dart';

void main() {
  group('SqlServerConnectionProfile', () {
    test('builds Windows authentication connection string', () {
      const profile = SqlServerConnectionProfile(
        name: 'Local SQL',
        server: r'.\SQLEXPRESS',
        database: 'Medialog',
        authentication: SqlServerAuthentication.windows,
      );

      final connectionString = profile.toConnectionString();

      expect(
          connectionString, contains('DRIVER={ODBC Driver 18 for SQL Server}'));
      expect(connectionString, contains(r'SERVER=.\SQLEXPRESS'));
      expect(connectionString, contains('DATABASE=Medialog'));
      expect(connectionString, contains('Trusted_Connection=Yes'));
      expect(connectionString, contains('Encrypt=Yes'));
      expect(connectionString, contains('TrustServerCertificate=Yes'));
      expect(connectionString, isNot(contains('UID=')));
      expect(connectionString, isNot(contains('PWD=')));
    });

    test('builds SQL Server authentication connection string', () {
      const profile = SqlServerConnectionProfile(
        name: 'Remote SQL',
        server: 'sql.example.local',
        port: 1433,
        authentication: SqlServerAuthentication.sqlServer,
        username: 'report_user',
      );

      final connectionString = profile.toConnectionString(password: 'secret');

      expect(connectionString, contains('SERVER=sql.example.local,1433'));
      expect(connectionString, contains('UID=report_user'));
      expect(connectionString, contains('PWD=secret'));
      expect(connectionString, isNot(contains('Trusted_Connection=Yes')));
    });

    test('escapes semicolons and closing braces in values', () {
      const profile = SqlServerConnectionProfile(
        name: 'Escaping test',
        server: 'sql;node',
        database: 'db}name',
      );

      final connectionString = profile.toConnectionString();

      expect(connectionString, contains('SERVER={sql;node}'));
      expect(connectionString, contains('DATABASE={db}}name}'));
    });
  });
}
