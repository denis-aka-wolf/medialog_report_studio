import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_report_studio/data/database/sqlite_operation_scheduler.dart';

void main() {
  group('SqliteWriteCoordinator', () {
    test('executes waiting writes by priority while preserving FIFO order',
        () async {
      final coordinator = SqliteWriteCoordinator.instance;
      final gate = Completer<void>();
      final order = <String>[];

      final first = coordinator.run<void>(
        priority: SqliteOperationPriority.normal,
        action: () async {
          order.add('running');
          await gate.future;
        },
      );

      final background = coordinator.run<void>(
        priority: SqliteOperationPriority.background,
        action: () async => order.add('background'),
      );
      final critical = coordinator.run<void>(
        priority: SqliteOperationPriority.critical,
        action: () async => order.add('critical'),
      );
      final interactive = coordinator.run<void>(
        priority: SqliteOperationPriority.interactive,
        action: () async => order.add('interactive'),
      );

      gate.complete();
      await Future.wait([first, background, critical, interactive]);

      expect(order, [
        'running',
        'critical',
        'interactive',
        'background',
      ]);
    });

    test('allows nested writes without deadlocking', () async {
      final coordinator = SqliteWriteCoordinator.instance;
      final result = await coordinator.run<int>(
        priority: SqliteOperationPriority.critical,
        action: () => coordinator.run<int>(
          priority: SqliteOperationPriority.background,
          action: () async => 42,
        ),
      );

      expect(result, 42);
    });

    test('coalesces duplicate queued operations by key', () async {
      final coordinator = SqliteWriteCoordinator.instance;
      final gate = Completer<void>();
      var executions = 0;

      final first = coordinator.run<int>(
        priority: SqliteOperationPriority.background,
        coalesceKey: 'metadata:server:database',
        action: () async {
          executions++;
          await gate.future;
          return 7;
        },
      );
      final duplicate = coordinator.run<int>(
        priority: SqliteOperationPriority.background,
        coalesceKey: 'metadata:server:database',
        action: () async {
          executions++;
          return 99;
        },
      );

      gate.complete();
      expect(await first, 7);
      expect(await duplicate, 7);
      expect(executions, 1);
    });
  });
}
