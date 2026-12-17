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

class _StudioSqlDocument {
  const _StudioSqlDocument({
    required this.id,
    required this.title,
    required this.initialQuery,
    required this.queryRequestId,
  });

  final int id;
  final String title;
  final String? initialQuery;
  final int queryRequestId;
}

/// Workspace shell for SQL Studio.
///
/// Each SQL document owns an independent SqlStudioPage state, including its
/// editor text and most recent result. All documents still share the same
/// application-level SQL Server connection service.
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
  State<SqlStudioWorkspacePage> createState() => _SqlStudioWorkspacePageState();
}

class _SqlStudioWorkspacePageState extends State<SqlStudioWorkspacePage> {
  _StudioSidebarSection _section = _StudioSidebarSection.database;
  bool _showProperties = true;
  bool _showLeftMenu = true;
  bool _sectionTabsOnRight = false;
  bool _sectionTextBottomToTop = true;
  double _sectionPanelWidth = 224;
  bool _isBusy = false;
  SqlResultsPlacement _resultsPlacement = SqlResultsPlacement.bottom;
  int _nextDocumentId = 2;
  int _nextRequestId = 1;
  int _activeDocumentId = 1;
  int _lastExplorerRequestId = 0;

  final List<_StudioSqlDocument> _documents = [
    const _StudioSqlDocument(
      id: 1,
      title: 'Запрос 1',
      initialQuery: null,
      queryRequestId: 0,
    ),
  ];

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery != null) {
      _documents[0] = _StudioSqlDocument(
        id: 1,
        title: 'Запрос из обозревателя',
        initialQuery: widget.initialQuery,
        queryRequestId: widget.queryRequestId,
      );
      _lastExplorerRequestId = widget.queryRequestId;
    }
  }

  @override
  void didUpdateWidget(covariant SqlStudioWorkspacePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.queryRequestId != oldWidget.queryRequestId &&
        widget.queryRequestId != _lastExplorerRequestId &&
        widget.initialQuery != null) {
      _lastExplorerRequestId = widget.queryRequestId;
      _addDocument(
        sql: widget.initialQuery,
        title: 'Запрос из обозревателя',
      );
    }
  }

  void _handleBusyChanged(bool busy) {
    if (mounted) setState(() => _isBusy = busy);
  }

  void _addDocument({String? sql, String? title}) {
    if (_isBusy) return;
    final id = _nextDocumentId++;
    setState(() {
      _documents.add(
        _StudioSqlDocument(
          id: id,
          title: title ?? 'Запрос $id',
          initialQuery: sql ?? '',
          queryRequestId: _nextRequestId++,
        ),
      );
      _activeDocumentId = id;
    });
  }

  Future<void> _closeDocument(_StudioSqlDocument document) async {
    if (_isBusy || _documents.length == 1) return;

    final shouldClose = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Закрыть документ?'),
        content: Text(
          'Текст документа «${document.title}» и его текущий результат '
          'будут потеряны.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );

    if (shouldClose != true || !mounted) return;
    setState(() {
      final index = _documents.indexOf(document);
      _documents.remove(document);
      if (_activeDocumentId == document.id) {
        final nextIndex = (index - 1).clamp(0, _documents.length - 1).toInt();
        _activeDocumentId = _documents[nextIndex].id;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return LayoutBuilder(
      builder: (context, constraints) {
        final showObjectSidebar = constraints.maxWidth >= 920;
        final showProperties = _showProperties && constraints.maxWidth >= 1280;
        final activeIndex =
            _documents.indexWhere((doc) => doc.id == _activeDocumentId);

        return Row(
          children: [
            if (_showLeftMenu)
              _StudioSectionPanel(
                section: _section,
                isConnected: widget.isConnected,
                showObjectSidebar: showObjectSidebar,
                tabsOnRight: _sectionTabsOnRight,
                textBottomToTop: _sectionTextBottomToTop,
                objectSidebarWidth: _sectionPanelWidth,
                onSectionChanged: (section) =>
                    setState(() => _section = section),
                onTabsSideChanged: (onRight) =>
                    setState(() => _sectionTabsOnRight = onRight),
                onTextDirectionChanged: (bottomToTop) =>
                    setState(() => _sectionTextBottomToTop = bottomToTop),
              ),
            if (_showLeftMenu && showObjectSidebar)
              SizedBox(
                width: 7,
                child: MouseRegion(
                  cursor: SystemMouseCursors.resizeColumn,
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onHorizontalDragUpdate: (details) {
                      setState(() {
                        _sectionPanelWidth =
                            (_sectionPanelWidth + details.delta.dx)
                                .clamp(160.0, 480.0);
                      });
                    },
                    child: Center(
                      child: Container(
                        width: 1,
                        color: scheme.outlineVariant,
                      ),
                    ),
                  ),
                ),
              ),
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
                        IconButton(
                          tooltip: _showLeftMenu
                              ? 'Свернуть главное меню'
                              : 'Развернуть главное меню',
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints.tightFor(
                            width: 36,
                            height: 36,
                          ),
                          padding: EdgeInsets.zero,
                          onPressed: () => setState(
                            () => _showLeftMenu = !_showLeftMenu,
                          ),
                          icon: Icon(
                            _showLeftMenu
                                ? Icons.menu_open
                                : Icons.menu,
                            size: 18,
                          ),
                        ),
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (final document in _documents)
                                  _DocumentTab(
                                    title: document.title,
                                    selected: document.id == _activeDocumentId,
                                    canClose: _documents.length > 1,
                                    enabled: !_isBusy,
                                    onSelected: () => setState(
                                      () => _activeDocumentId = document.id,
                                    ),
                                    onClose: () => _closeDocument(document),
                                  ),
                                _NewDocumentTab(
                                  enabled: !_isBusy,
                                  onPressed: _addDocument,
                                ),
                              ],
                            ),
                          ),
                        ),
                        PopupMenuButton<SqlResultsPlacement>(
                          tooltip: 'Расположение результатов',
                          initialValue: _resultsPlacement,
                          onSelected: (placement) => setState(
                            () => _resultsPlacement = placement,
                          ),
                          icon: const Icon(Icons.dock),
                          itemBuilder: (context) => const [
                            PopupMenuItem(
                              value: SqlResultsPlacement.bottom,
                              child: Text('Результаты снизу'),
                            ),
                            PopupMenuItem(
                              value: SqlResultsPlacement.right,
                              child: Text('Результаты справа'),
                            ),
                          ],
                        ),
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
                          child: IndexedStack(
                            index: activeIndex < 0 ? 0 : activeIndex,
                            children: [
                              for (final document in _documents)
                                SqlStudioPage(
                                  key: ValueKey(document.id),
                                  service: widget.service,
                                  isConnected: widget.isConnected,
                                  initialQuery: document.initialQuery,
                                  queryRequestId: document.queryRequestId,
                                  onDatabaseChanged: widget.onDatabaseChanged,
                                  resultsPlacement: _resultsPlacement,
                                  isActive: document.id == _activeDocumentId,
                                  onBusyChanged: _handleBusyChanged,
                                ),
                            ],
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

class _StudioSectionPanel extends StatelessWidget {
  const _StudioSectionPanel({
    required this.section,
    required this.isConnected,
    required this.showObjectSidebar,
    required this.tabsOnRight,
    required this.textBottomToTop,
    required this.objectSidebarWidth,
    required this.onSectionChanged,
    required this.onTabsSideChanged,
    required this.onTextDirectionChanged,
  });

  final _StudioSidebarSection section;
  final bool isConnected;
  final bool showObjectSidebar;
  final bool tabsOnRight;
  final bool textBottomToTop;
  final double objectSidebarWidth;
  final ValueChanged<_StudioSidebarSection> onSectionChanged;
  final ValueChanged<bool> onTabsSideChanged;
  final ValueChanged<bool> onTextDirectionChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final navigation = _StudioSectionNavigation(
      section: section,
      tabsOnRight: tabsOnRight,
      textBottomToTop: textBottomToTop,
      onSectionChanged: onSectionChanged,
      onTabsSideChanged: onTabsSideChanged,
      onTextDirectionChanged: onTextDirectionChanged,
    );

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!tabsOnRight) navigation,
        if (showObjectSidebar)
          SizedBox(
            width: objectSidebarWidth,
            child: _StudioObjectSidebar(
              section: section,
              isConnected: isConnected,
            ),
          ),
        if (tabsOnRight) navigation,
        VerticalDivider(
          width: 1,
          thickness: 1,
          color: scheme.outlineVariant,
        ),
      ],
    );
  }
}

class _StudioSectionNavigation extends StatelessWidget {
  const _StudioSectionNavigation({
    required this.section,
    required this.tabsOnRight,
    required this.textBottomToTop,
    required this.onSectionChanged,
    required this.onTabsSideChanged,
    required this.onTextDirectionChanged,
  });

  final _StudioSidebarSection section;
  final bool tabsOnRight;
  final bool textBottomToTop;
  final ValueChanged<_StudioSidebarSection> onSectionChanged;
  final ValueChanged<bool> onTabsSideChanged;
  final ValueChanged<bool> onTextDirectionChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Container(
      width: 36,
      color: scheme.surface,
      child: Column(
        children: [
          Tooltip(
            message: tabsOnRight
                ? 'Переместить вкладки влево'
                : 'Переместить вкладки вправо',
            child: IconButton(
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints.tightFor(width: 32, height: 74),
              padding: EdgeInsets.zero,
              onPressed: () => onTabsSideChanged(!tabsOnRight),
              icon: Icon(
                tabsOnRight ? Icons.align_horizontal_left : Icons.align_horizontal_right,
                size: 15,
              ),
            ),
          ),
          Tooltip(
            message: textBottomToTop
                ? 'Направление текста: снизу вверх'
                : 'Направление текста: сверху вниз',
            child: IconButton(
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints.tightFor(width: 32, height: 30),
              padding: EdgeInsets.zero,
              onPressed: () => onTextDirectionChanged(!textBottomToTop),
              icon: Icon(
                textBottomToTop ? Icons.rotate_90_degrees_ccw : Icons.rotate_90_degrees_cw,
                size: 15,
              ),
            ),
          ),
          Divider(height: 1, color: scheme.outlineVariant),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  for (final item in _StudioSidebarSection.values)
                    _StudioSectionTab(
                      section: item,
                      selected: item == section,
                      textBottomToTop: textBottomToTop,
                      onTap: () => onSectionChanged(item),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StudioSectionTab extends StatelessWidget {
  const _StudioSectionTab({
    required this.section,
    required this.selected,
    required this.textBottomToTop,
    required this.onTap,
  });

  final _StudioSidebarSection section;
  final bool selected;
  final bool textBottomToTop;
  final VoidCallback onTap;

  static const double _tabLength = 148;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(4),
          child: Container(
            width: 32,
            height: _tabLength,
            decoration: BoxDecoration(
              color: selected ? scheme.surfaceContainerHigh : Colors.transparent,
              border: Border.all(
                color: selected ? scheme.outline : scheme.outlineVariant,
                width: selected ? 1 : 0.7,
              ),
              borderRadius: BorderRadius.circular(4),
            ),
            child: RotatedBox(
              quarterTurns: textBottomToTop ? 3 : 1,
              child: SizedBox(
                width: _tabLength,
                height: 32,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      section.icon,
                      size: 14,
                      color: selected ? scheme.primary : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        section.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        softWrap: false,
                        style: TextStyle(
                          fontSize: 11,
                          letterSpacing: 0.1,
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                          color: selected
                              ? scheme.onSurface
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DocumentTab extends StatelessWidget {
  const _DocumentTab({
    required this.title,
    required this.selected,
    required this.canClose,
    required this.enabled,
    required this.onSelected,
    required this.onClose,
  });

  final String title;
  final bool selected;
  final bool canClose;
  final bool enabled;
  final VoidCallback onSelected;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return InkWell(
      onTap: enabled ? onSelected : null,
      child: Container(
        height: 42,
        padding: const EdgeInsets.only(left: 14, right: 6),
        decoration: BoxDecoration(
          color: selected ? scheme.surfaceContainerLow : scheme.surface,
          border: Border(
            bottom: BorderSide(
              color: selected ? scheme.primary : Colors.transparent,
              width: 2,
            ),
            right: BorderSide(color: scheme.outlineVariant),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.code,
              size: 16,
              color: selected ? scheme.primary : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Text(
              title,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                color: scheme.onSurface,
              ),
            ),
            if (canClose) ...[
              const SizedBox(width: 6),
              IconButton(
                tooltip: 'Закрыть документ',
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints.tightFor(
                  width: 24,
                  height: 24,
                ),
                padding: EdgeInsets.zero,
                onPressed: enabled ? onClose : null,
                icon: const Icon(Icons.close, size: 14),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _NewDocumentTab extends StatelessWidget {
  const _NewDocumentTab({
    required this.enabled,
    required this.onPressed,
  });

  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: enabled ? onPressed : null,
          borderRadius: BorderRadius.circular(6),
          child: Container(
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 11),
            decoration: BoxDecoration(
              color: scheme.primaryContainer.withValues(alpha: 0.32),
              border: Border.all(
                color: scheme.primary.withValues(alpha: 0.45),
              ),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.add,
                  size: 16,
                  color: enabled ? scheme.primary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Text(
                  'Новый запрос',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: enabled ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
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
                const _PropertyLine(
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
