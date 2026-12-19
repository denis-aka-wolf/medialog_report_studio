import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_report_studio/features/sql_studio/sql_formatter.dart';

void main() {
  group('SqlFormatter', () {
    test('uppercases keywords and separates major clauses', () {
      final formatted = SqlFormatter.format(
        'select Id, Name from dbo.Users where IsActive = 1 order by Name;',
      );

      expect(formatted, contains('SELECT'));
      expect(formatted, contains('FROM dbo.Users'));
      expect(formatted, contains('WHERE IsActive = 1'));
      expect(formatted, contains('ORDER BY Name'));
    });

    test('does not rewrite string literals or quoted identifiers', () {
      final formatted = SqlFormatter.format(
        "select 'select from where', [select], \"from\" from dbo.Users;",
      );

      expect(formatted, contains("'select from where'"));
      expect(formatted, contains('[select]'));
      expect(formatted, contains('"from"'));
      expect(formatted, contains('FROM dbo.Users'));
    });

    test('preserves line and block comments', () {
      final formatted = SqlFormatter.format(
        'select 1 -- from hidden\\nfrom dbo.Users /* where hidden */;',
      );

      expect(formatted, contains('-- from hidden'));
      expect(formatted, contains('/* where hidden */'));
      expect(formatted, contains('FROM dbo.Users'));
    });
  });
}
