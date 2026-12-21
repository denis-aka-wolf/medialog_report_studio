import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_report_studio/data/models/sql_query_result.dart';

void main() {
  group('SqlQueryResult', () {
    test('aggregates row counts across result sets', () {
      final result = SqlQueryResult.fromResultSets(
        [
          const SqlResultSet(
            columns: ['Id'],
            rows: [
              {'Id': 1},
              {'Id': 2},
            ],
            batchNumber: 1,
            resultNumber: 1,
          ),
          const SqlResultSet(
            columns: ['Name'],
            rows: [
              {'Name': 'A'},
            ],
            batchNumber: 2,
            resultNumber: 1,
          ),
        ],
        elapsed: const Duration(milliseconds: 25),
        totalAffectedRows: 4,
        batchCount: 2,
      );

      expect(result.allResultSets, hasLength(2));
      expect(result.totalRowCount, 3);
      expect(result.totalAffectedRows, 4);
      expect(result.columns, ['Id']);
      expect(result.rows, hasLength(2));
    });

    test('keeps legacy single-result construction compatible', () {
      const result = SqlQueryResult(
        columns: ['Value'],
        rows: [
          {'Value': 7},
        ],
        elapsed: Duration.zero,
      );

      expect(result.allResultSets, hasLength(1));
      expect(result.totalRowCount, 1);
    });
  });
}
