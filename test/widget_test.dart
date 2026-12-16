import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:medialog_report_studio/main.dart';

void main() {
  testWidgets('Report Studio starts on the connection page', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const ReportStudioApp());

    expect(find.text('Параметры подключения'), findsOneWidget);
    expect(find.text('Нет подключения'), findsOneWidget);
  });
}
