import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:medialog_report_studio/main.dart';

void main() {
  testWidgets('Report Studio starts in the database explorer', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const ReportStudioApp());
    await tester.pump();

    expect(find.byIcon(Icons.insert_chart_outlined_rounded), findsOneWidget);
    expect(find.text('Обозреватель БД'), findsWidgets);
    expect(
      find.text('Сначала установите подключение к SQL Server.'),
      findsOneWidget,
    );
    expect(find.text('Нет подключения'), findsOneWidget);
    expect(find.byTooltip('Подключиться'), findsOneWidget);
  });
}
