import 'package:material_ui/material_ui.dart' show ThemeMode;
import 'package:flutter_test/flutter_test.dart';

import 'package:medialog_report_studio/main.dart';

void main() {
  testWidgets('Report Studio starts in the database explorer', (
    WidgetTester tester,
  ) async {
    await tester
        .pumpWidget(const ReportStudioApp(initialThemeMode: ThemeMode.system));
    await tester.pump();

    expect(find.text('REPORT\nSTUDIO'), findsOneWidget);
    expect(find.text('Обозреватель БД'), findsWidgets);
    expect(
      find.text('Сначала установите подключение к SQL Server.'),
      findsOneWidget,
    );
    expect(find.byTooltip('Подключиться'), findsOneWidget);
  });
}
