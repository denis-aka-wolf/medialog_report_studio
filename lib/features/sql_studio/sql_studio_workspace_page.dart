import 'package:material_ui/material_ui.dart';

import '../../data/services/sql_server_connection_service.dart';
import 'sql_studio_page.dart';

enum _StudioSidebarSection {
  database('Обозреватель БД', Icons.account_tree_outlined),
  queries('Библиотека запросов', Icons.code),
  views('Представления', Icons.view_list_outlined),
  pipelines('Конвейеры', Icons.account_tree),
  history('История', Icons.history);

  const _StudioSidebarSection(this.title, this.icon);

  final String title;
  final IconData icon;
}

/// Workspace shell for SQL Studio.
///
/// The existing SQL editor and execution flow remain hosted by SqlStudioPage
/// until the editor, results and document state are extracted into independent
/// workspace components.
class SqlStudioWorkspacePage extends StatefulWidget {
  const SqlStudioWorkspacePage({
    required this.service,
    required this.isConnected,
    required this.initialQuery,
    required this.queryRequestId,
    required this.onDatabaseChanged,
    super.key,
  });

  final SqlServerConnectionService service;
  final bool isConnected;
  final String? initialQuery;
  final int queryRequestId;
  final ValueChanged<String> onDatabaseChanged;

  @override
  State<SqlStudioWorkspacePage> createState() =>
      _SqlStudioWorkspacePageState();
}

class _SqlStudioWorkspacePageState extends State<SqlStudioWorkspacePage> {
  _StudioSidebarSection _section = _StudioSidebarSection.database;
  bool _showProperties = true;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return LayoutBuilder(
      builder: (context, constraints) {
        final showObjectSidebar = constraints.maxWidth >= 920;
        final showProperties =
            _showProperties && constraints.maxWidth >= 1280;

        return Row(
      children: [
        NavigationRail(
          selectedIndex: _StudioSidebarSection.values.indexOf(_section),
          onDestinationSelected: (index) {
            setState(() => _section = _StudioSidebarSection.values[index]);
          },
          labelType: NavigationRailLabelType.all,
          backgroundColor: scheme.surface,
          minWidth: 76,
          destinations: [
            for (final section in _StudioSidebarSection.values)
              NavigationRailDestination(
                icon: Icon(section.icon),
                selectedIcon: Icon(section.icon),
                label: Text(section.title),
              ),
          ],
        ),
        if (showObjectSidebar) ...[
          VerticalDivider(width: 1, thickness: 1, color: scheme.outlineVariant),
          SizedBox(
            width: 224,
            child: _StudioObjectSidebar(
              section: _section,
              isConnected: widget.isConnected,
            ),
          ),
        ],
        if (showObjectSidebar)
          VerticalDivider(width: 1, thickness: 1, color: scheme.outlineVariant),
        Expanded(
          child: Column(
            children: [
              Container(
                height: 42,
                decoration: BoxDecoration(
                  color: scheme.surface,
                  border: Border(
                    bottom: BorderSide(color: scheme.outlineVariant),
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerLow,
                        border: Border(
                          bottom: BorderSide(color: scheme.primary, width: 2),
                          right: BorderSide(color: scheme.outlineVariant),
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.code, size: 16, color: scheme.primary),
                          const SizedBox(width: 8),
                          const Text(
                            'Запрос 1',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Icon(
                            Icons.circle,
                            size: 7,
                            color: scheme.outline,
                          ),
                        ],
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: _showProperties
                          ? 'Скрыть свойства'
                          : 'Показать свойства',
                      visualDensity: VisualDensity.compact,
                      onPressed: constraints.maxWidth >= 1280
                          ? () => setState(
                                () => _showProperties = !_showProperties,
                              )
                          : null,
                      icon: Icon(
                        _showProperties
                            ? Icons.view_sidebar
                            : Icons.view_sidebar_outlined,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                ),
              ),
              Expanded(
                child: Row(
                  children: [
                    Expanded(
                      child: SqlStudioPage(
                        service: widget.service,
                        isConnected: widget.isConnected,
                        initialQuery: widget.initialQuery,
                        queryRequestId: widget.queryRequestId,
                        onDatabaseChanged: widget.onDatabaseChanged,
                      ),
                    ),
                    if (showProperties) ...[
                      VerticalDivider(
                        width: 1,
                        thickness: 1,
                        color: scheme.outlineVariant,
                      ),
                      SizedBox(
                        width: 220,
                        child: _StudioPropertiesPanel(
                          section: _section,
                          isConnected: widget.isConnected,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
      },
    );
  }
}

class _StudioObjectSidebar extends StatelessWidget {
  const _StudioObjectSidebar({
    required this.section,
    required this.isConnected,
  });

  final _StudioSidebarSection section;
  final bool isConnected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    final entries = switch (section) {
      _StudioSidebarSection.database => const [
          ('Сервер', Icons.dns_outlined),
          ('Базы данных', Icons.storage_outlined),
          ('Схемы', Icons.folder_outlined),
          ('Таблицы', Icons.table_chart_outlined),
          ('Представления', Icons.view_list_outlined),
          ('Процедуры', Icons.functions),
        ],
      _StudioSidebarSection.queries => const [
          ('Все запросы', Icons.code),
          ('Избранное', Icons.star_outline),
          ('Недавно изменённые', Icons.schedule),
          ('Папки', Icons.folder_outlined),
        ],
      _StudioSidebarSection.views => const [
          ('Все представления', Icons.view_list_outlined),
          ('dbo', Icons.folder_outlined),
        ],
      _StudioSidebarSection.pipelines => const [
          ('Все конвейеры', Icons.account_tree_outlined),
          ('Недавно открытые', Icons.schedule),
        ],
      _StudioSidebarSection.history => const [
          ('Сегодня', Icons.today_outlined),
          ('Последние запуски', Icons.history),
          ('Ошибки', Icons.error_outline),
        ],
    };

    return Container(
      color: scheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 16, 8, 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    section.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
                if (section == _StudioSidebarSection.database && !isConnected)
                  Icon(
                    Icons.link_off,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                  ),
              ],
            ),
          ),
          Divider(height: 1, color: scheme.outlineVariant),
          if (!isConnected && section == _StudioSidebarSection.database)
            const Expanded(
              child: Center(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'Нет подключения к SQL Server.',
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            )
          else
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: [
                  for (final entry in entries)
                    ListTile(
                      dense: true,
                      leading: Icon(entry.$2, size: 18),
                      title: Text(
                        entry.$1,
                        style: const TextStyle(fontSize: 12),
                      ),
                      enabled: false,
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _StudioPropertiesPanel extends StatelessWidget {
  const _StudioPropertiesPanel({
    required this.section,
    required this.isConnected,
  });

  final _StudioSidebarSection section;
  final bool isConnected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Container(
      color: scheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(14),
            child: Text(
              'Свойства',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ),
          Divider(height: 1, color: scheme.outlineVariant),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(14),
              children: [
                _PropertyLine(
                  label: 'Тип документа',
                  value: 'SQL-запрос',
                ),
                const SizedBox(height: 12),
                _PropertyLine(
                  label: 'Подключение',
                  value: isConnected ? 'Активно' : 'Не установлено',
                ),
                const SizedBox(height: 12),
                _PropertyLine(
                  label: 'Раздел',
                  value: section.title,
                ),
                const SizedBox(height: 18),
                Text(
                  'Параметры выполнения',
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                Text(
                  'Настройки параметров и контекста запроса появятся здесь.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PropertyLine extends StatelessWidget {
  const _PropertyLine({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
        ),
        const SizedBox(height: 3),
        Text(
          value,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
        ),
      ],
    );
  }
}
