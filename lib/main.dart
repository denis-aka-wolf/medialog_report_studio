import 'package:flutter/material.dart';

import 'data/services/sql_server_connection_service.dart';
import 'features/connections/sql_server_connection_page.dart';
import 'features/sql_studio/sql_studio_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ReportStudioApp());
}

class ReportStudioApp extends StatelessWidget {
  const ReportStudioApp({super.key});

  @override
  Widget build(BuildContext context) {
    const seedColor = Color(0xFF2563EB);

    return MaterialApp(
      title: 'Medialog Report Studio',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: seedColor,
          brightness: Brightness.light,
        ),
        scaffoldBackgroundColor: const Color(0xFFF6F8FC),
        appBarTheme: const AppBarTheme(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.white,
          elevation: 0,
        ),
      ),
      home: const StudioHomePage(),
    );
  }
}

enum StudioSection {
  connections('Подключения', Icons.dns_outlined),
  database('Обозреватель БД', Icons.account_tree_outlined),
  query('SQL Studio', Icons.code),
  reports('Отчёты', Icons.description_outlined),
  library('Библиотека', Icons.library_books_outlined),
}

class StudioHomePage extends StatefulWidget {
  const StudioHomePage({super.key});

  @override
  State<StudioHomePage> createState() => _StudioHomePageState();
}

class _StudioHomePageState extends State<StudioHomePage> {
  StudioSection _section = StudioSection.connections;
  final SqlServerConnectionService _connectionService =
      SqlServerConnectionService();
  bool _isConnected = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Row(
          children: [
            NavigationRail(
              selectedIndex: StudioSection.values.indexOf(_section),
              onDestinationSelected: (index) {
                setState(() => _section = StudioSection.values[index]);
              },
              labelType: NavigationRailLabelType.all,
              backgroundColor: Colors.white,
              leading: const Padding(
                padding: EdgeInsets.fromLTRB(8, 18, 8, 28),
                child: _BrandMark(),
              ),
              destinations: [
                for (final section in StudioSection.values)
                  NavigationRailDestination(
                    icon: Icon(section.icon),
                    selectedIcon: Icon(section.icon),
                    label: Text(section.title),
                  ),
              ],
            ),
            const VerticalDivider(width: 1, thickness: 1),
            Expanded(
              child: Column(
                children: [
                  _TopBar(section: _section, isConnected: _isConnected),
                  Expanded(
                    child: IndexedStack(
                      index: StudioSection.values.indexOf(_section),
                      children: [
                        SqlServerConnectionPage(
                          service: _connectionService,
                          onConnectionChanged: (value) {
                            setState(() => _isConnected = value);
                          },
                        ),
                        const _PlaceholderPage(
                          icon: Icons.account_tree_outlined,
                          title: 'Обозреватель баз данных',
                          description:
                              'Структура сервера, базы данных, схемы, таблицы, представления и колонки.',
                          stage: 'Этап 2 · Метаданные SQL Server',
                        ),
                        SqlStudioPage(
                          service: _connectionService,
                          isConnected: _isConnected,
                        ),
                        const _PlaceholderPage(
                          icon: Icons.description_outlined,
                          title: 'Конструктор отчётов',
                          description:
                              'Макеты, полосы отчёта, элементы, группировки, предпросмотр и экспорт.',
                          stage: 'Этап 4 · Отчётный движок',
                        ),
                        const _PlaceholderPage(
                          icon: Icons.library_books_outlined,
                          title: 'Библиотека',
                          description:
                              'Сохранённые SQL-запросы, источники данных и шаблоны отчётов.',
                          stage: 'Этап 5 · Повторное использование',
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSection() {
    return switch (_section) {
      StudioSection.connections => SqlServerConnectionPage(
          service: _connectionService,
          onConnectionChanged: (value) {
            setState(() => _isConnected = value);
          },
        ),
      StudioSection.database => const _PlaceholderPage(
          icon: Icons.account_tree_outlined,
          title: 'Обозреватель баз данных',
          description:
              'Структура сервера, базы данных, схемы, таблицы, представления и колонки.',
          stage: 'Этап 2 · Метаданные SQL Server',
        ),
      StudioSection.query => SqlStudioPage(
          service: _connectionService,
          isConnected: _isConnected,
        ),
      StudioSection.reports => const _PlaceholderPage(
          icon: Icons.description_outlined,
          title: 'Конструктор отчётов',
          description:
              'Макеты, полосы отчёта, элементы, группировки, предпросмотр и экспорт.',
          stage: 'Этап 4 · Отчётный движок',
        ),
      StudioSection.library => const _PlaceholderPage(
          icon: Icons.library_books_outlined,
          title: 'Библиотека',
          description:
              'Сохранённые SQL-запросы, источники данных и шаблоны отчётов.',
          stage: 'Этап 5 · Повторное использование',
        ),
    };
  }
}

class _BrandMark extends StatelessWidget {
  const _BrandMark();

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.primary,
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Icon(
            Icons.insert_chart_outlined_rounded,
            color: Colors.white,
            size: 25,
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          'REPORT\nSTUDIO',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 9,
            height: 1.2,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.1,
          ),
        ),
      ],
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.section, required this.isConnected});

  final StudioSection section;
  final bool isConnected;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 66,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(
          bottom: BorderSide(color: Color(0xFFE5EAF2)),
        ),
      ),
      child: Row(
        children: [
          Text(
            section.title,
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
          ),
          const Spacer(),
          Icon(
            Icons.circle,
            size: 9,
            color: isConnected ? const Color(0xFF12B76A) : const Color(0xFF94A3B8),
          ),
          const SizedBox(width: 8),
          Text(
            isConnected ? 'Подключено к SQL Server' : 'Нет подключения',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: const Color(0xFF64748B),
                ),
          ),
          const SizedBox(width: 20),
          const CircleAvatar(
            radius: 16,
            backgroundColor: Color(0xFFEFF4FF),
            child: Icon(
              Icons.person_outline,
              size: 19,
              color: Color(0xFF2563EB),
            ),
          ),
        ],
      ),
    );
  }
}

class _PlaceholderPage extends StatelessWidget {
  const _PlaceholderPage({
    required this.icon,
    required this.title,
    required this.description,
    required this.stage,
  });

  final IconData icon;
  final String title;
  final String description;
  final String stage;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(36),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: const Color(0xFFEFF4FF),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Icon(icon, size: 32, color: const Color(0xFF2563EB)),
                  ),
                  const SizedBox(height: 22),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    description,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                          color: const Color(0xFF64748B),
                          height: 1.5,
                        ),
                  ),
                  const SizedBox(height: 24),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      child: Text(
                        stage,
                        style: const TextStyle(
                          color: Color(0xFF475569),
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
