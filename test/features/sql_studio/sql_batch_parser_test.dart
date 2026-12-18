import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_report_studio/features/sql_studio/sql_batch_parser.dart';

void main() {
  group('SqlBatchParser', () {
    test('splits batches and preserves repeat counts', () {
      final batches = SqlBatchParser.split(
        'SELECT 1;\nGO\nSELECT 2;\n go 3 -- repeat\nSELECT 4;',
      );

      expect(batches, hasLength(3));
      expect(batches[0].sql, 'SELECT 1;');
      expect(batches[0].repeatCount, 1);
      expect(batches[1].sql, 'SELECT 2;');
      expect(batches[1].repeatCount, 3);
      expect(batches[2].sql, 'SELECT 4;');
    });

    test('does not split GO inside strings or quoted identifiers', () {
      final batches = SqlBatchParser.split(
        "SELECT 'first\nGO\nlast' AS value;\n"
        'SELECT [GO\nGO\nname] FROM dbo.Items;\n'
        'SELECT "GO\nGO\ncolumn" FROM dbo.Items;',
      );

      expect(batches, hasLength(1));
      expect(batches.single.sql, contains("'first\nGO\nlast'"));
    });

    test('does not split GO inside comments', () {
      final batches = SqlBatchParser.split(
        '/* comment\nGO\nstill comment */\n'
        'SELECT 1; -- GO\n'
        '-- GO\n'
        'SELECT 2;',
      );

      expect(batches, hasLength(1));
      expect(batches.single.sql, contains('/* comment\nGO\nstill comment */'));
    });

    test('ignores empty batches around separators', () {
      final batches = SqlBatchParser.split('\nGO\n\nSELECT 1;\nGO\n');
      expect(batches, hasLength(1));
      expect(batches.single.sql, 'SELECT 1;');
    });

    test('rejects zero repeat count', () {
      expect(
        () => SqlBatchParser.split('SELECT 1;\nGO 0'),
        throwsFormatException,
      );
    });
  });
}
