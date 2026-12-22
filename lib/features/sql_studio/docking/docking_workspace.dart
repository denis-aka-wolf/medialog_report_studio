import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:material_ui/material_ui.dart';

import 'dock_layout.dart';

typedef DockPanelBuilder = Widget Function(BuildContext context);
typedef DockLayoutChanged = ValueChanged<DockLayout>;

class DockingWorkspace extends StatefulWidget {
  const DockingWorkspace({
    required this.layout,
    required this.panels,
    required this.titles,
    required this.onLayoutChanged,
    this.onFloatPanel,
    this.onPanelSelected,
    this.onClosePanel,
    this.onCloseOtherPanels,
    this.onNewSql,
    this.onToggleProperties,
    this.onToggleSections,
    super.key,
  });

  final DockLayout layout;
  final Map<String, DockPanelBuilder> panels;
  final Map<String, String> titles;
  final DockLayoutChanged onLayoutChanged;
  final ValueChanged<String>? onFloatPanel;
  final ValueChanged<String>? onPanelSelected;
  final ValueChanged<String>? onClosePanel;
  final ValueChanged<String>? onCloseOtherPanels;
  final VoidCallback? onNewSql;
  final VoidCallback? onToggleProperties;
  final VoidCallback? onToggleSections;

  @override
  State<DockingWorkspace> createState() => _DockingWorkspaceState();
}

class _DockingWorkspaceState extends State<DockingWorkspace> {
  late DockLayout _layout;
  final Set<String> _autoHidden = {};
  String? _previewPathKey;
  double? _previewRatio;
  double _dragExtent = 0;
  final Map<String, ScrollController> _tabScrollControllers = {};
  final Map<String, bool> _tabHasOverflow = {};
  final Map<String, GlobalKey> _tabKeys = {};
  final Map<String, String> _ensuredSelectedTabs = {};
  final Map<String, Widget> _panelWidgets = {};
  Set<String> _lastSelectedPanels = {};
  Set<String> _panelsToRebuild = {};

  void _ensureSelectedTabVisible(String pathKey, String selected) {
    if (_ensuredSelectedTabs[pathKey] == selected) return;
    _ensuredSelectedTabs[pathKey] = selected;
    final key = _tabKeys.putIfAbsent(selected, GlobalKey.new);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final tabContext = key.currentContext;
      if (tabContext == null) return;
      Scrollable.ensureVisible(
        tabContext,
        alignment: 0.5,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
      );
    });
  }

  ScrollController _tabScrollController(String key) {
    return _tabScrollControllers.putIfAbsent(key, () {
      final controller = ScrollController();
      controller.addListener(() => _updateTabScrollState(key));
      return controller;
    });
  }

  void _updateTabScrollState(String key) {
    final controller = _tabScrollControllers[key];
    if (!mounted || controller == null || !controller.hasClients) return;
    final hasOverflow = controller.position.maxScrollExtent > 0;
    if (_tabHasOverflow[key] != hasOverflow) {
      setState(() => _tabHasOverflow[key] = hasOverflow);
    }
  }

  void _scrollTabs(String key, double direction) {
    final controller = _tabScrollControllers[key];
    if (controller == null || !controller.hasClients) return;
    final position = controller.position;
    final target = (position.pixels + direction * 220)
        .clamp(0.0, position.maxScrollExtent);
    controller.animateTo(
      target,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void dispose() {
    for (final controller in _tabScrollControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _layout = widget.layout;
    _autoHidden.addAll(widget.layout.autoHiddenPanels);
  }

  @override
  void didUpdateWidget(covariant DockingWorkspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.layout.encode() != widget.layout.encode()) {
      _layout = widget.layout;
      _autoHidden
        ..clear()
        ..addAll(widget.layout.autoHiddenPanels);
    }
    _panelWidgets.removeWhere((id, _) => !widget.panels.containsKey(id));
  }

  void _commit(DockLayout value) {
    final next = DockLayout(
      value.root,
      autoHiddenPanels: _autoHidden.toList(),
    );
    setState(() => _layout = next);
    widget.onLayoutChanged(next);
  }

  DockNode _activate(DockNode node, String panelId) {
    if (node is DockTabs) {
      return node.panels.contains(panelId)
          ? node.copyWith(activePanel: panelId)
          : node;
    }
    final split = node as DockSplit;
    final first = _activate(split.first, panelId);
    if (!identical(first, split.first)) return split.copyWith(first: first);
    final second = _activate(split.second, panelId);
    if (!identical(second, split.second)) return split.copyWith(second: second);
    return node;
  }

  void _activatePanel(String panelId) {
    _commit(DockLayout(_activate(_layout.root, panelId)));
  }

  void _move(String source, String target, DockSide side) {
    if (source == target) return;
    _autoHidden.remove(source);
    _commit(_layout.movePanel(source, target, side));
  }

  void _hide(String panelId) {
    final remaining = _remove(_layout.root, panelId);
    if (remaining == null) return;
    setState(() => _autoHidden.add(panelId));
    _commit(DockLayout(remaining));
  }

  DockNode? _remove(DockNode node, String panelId) {
    if (node is DockTabs) {
      final panels = node.panels.where((id) => id != panelId).toList();
      if (panels.isEmpty) return null;
      return DockTabs(
        panels: panels,
        activePanel:
            node.activePanel == panelId ? panels.first : node.activePanel,
      );
    }
    final split = node as DockSplit;
    final first = _remove(split.first, panelId);
    final second = _remove(split.second, panelId);
    if (first == null) return second;
    if (second == null) return first;
    return split.copyWith(first: first, second: second);
  }

  void _restore(String panelId) {
    if (!_autoHidden.remove(panelId)) return;
    final root = _layout.root;
    if (root is DockTabs) {
      _commit(
        DockLayout(
          root.copyWith(
            panels: [...root.panels, panelId],
            activePanel: panelId,
          ),
        ),
      );
    } else {
      _commit(
        DockLayout(
          DockSplit(
            axis: DockAxis.horizontal,
            ratio: .22,
            first: DockTabs(panels: [panelId], activePanel: panelId),
            second: root,
          ),
        ),
      );
    }
    setState(() {});
  }

  DockNode _updateRatio(
    DockNode node,
    List<int> path,
    int depth,
    double ratio,
  ) {
    if (depth == path.length) {
      final split = node as DockSplit;
      return split.copyWith(ratio: ratio.clamp(.12, .88));
    }
    final split = node as DockSplit;
    if (path[depth] == 0) {
      return split.copyWith(
        first: _updateRatio(split.first, path, depth + 1, ratio),
      );
    }
    return split.copyWith(
      second: _updateRatio(split.second, path, depth + 1, ratio),
    );
  }

  Set<String> _selectedPanelIds(DockNode node) {
    if (node is DockTabs) return {node.selectedPanel};
    final split = node as DockSplit;
    return {
      ..._selectedPanelIds(split.first),
      ..._selectedPanelIds(split.second),
    };
  }

  Widget _panelChild(String panelId, BuildContext context) {
    final builder = widget.panels[panelId];
    if (builder == null) {
      return Center(child: Text('Панель недоступна: $panelId'));
    }
    if (_panelsToRebuild.contains(panelId)) {
      final child = builder(context);
      _panelWidgets[panelId] = child;
      return child;
    }
    // Keep inactive panels mounted with their previous widget configuration.
    // Rebuilding every Offstage panel recreated every SQL editor and result
    // grid whenever the workspace changed, even when those panels were hidden.
    return _panelWidgets[panelId] ?? const SizedBox.shrink();
  }

  @override
  Widget build(BuildContext context) {
    final selectedPanels = _selectedPanelIds(_layout.root);
    _panelsToRebuild = {...selectedPanels, ..._lastSelectedPanels};
    _lastSelectedPanels = selectedPanels;

    final activePanels = _layout.panelIds;
    final hidden = _autoHidden
        .where(
          (id) => widget.panels.containsKey(id) && !activePanels.contains(id),
        )
        .toList();

    return Column(
      children: [
        Expanded(child: _buildNode(_layout.root, const [], context)),
        if (hidden.isNotEmpty)
          Container(
            height: 28,
            alignment: Alignment.centerLeft,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainer,
              border: Border(
                top: BorderSide(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
            ),
            child: Row(
              children: [
                for (final id in hidden)
                  TextButton.icon(
                    onPressed: () => _restore(id),
                    icon: const Icon(Icons.keyboard_arrow_up, size: 14),
                    label: Text(widget.titles[id] ?? id),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
              ],
            ),
          ),
        Container(
          height: 34,
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            border: Border(
              top: BorderSide(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.max,
            children: [
              Text(
                'Рабочее пространство',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
              ),
              const Spacer(),
              if (widget.onToggleProperties != null)
                IconButton(
                  tooltip: _layout.panelIds.contains('properties')
                      ? 'Скрыть свойства'
                      : 'Показать свойства',
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints.tightFor(width: 30, height: 28),
                  onPressed: widget.onToggleProperties,
                  icon: Icon(
                    _layout.panelIds.contains('properties')
                        ? Icons.view_sidebar
                        : Icons.view_sidebar_outlined,
                    size: 17,
                  ),
                ),
              if (widget.onToggleSections != null)
                IconButton(
                  tooltip: _layout.panelIds.contains('queryLibrary')
                      ? 'Скрыть панель разделов'
                      : 'Показать панель разделов',
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints.tightFor(width: 30, height: 28),
                  onPressed: widget.onToggleSections,
                  icon: Icon(
                    _layout.panelIds.contains('queryLibrary')
                        ? Icons.menu_open
                        : Icons.menu,
                    size: 17,
                  ),
                ),
              PopupMenuButton<String>(
                tooltip: 'Готовые раскладки',
                icon: const Icon(Icons.dashboard_customize_outlined, size: 17),
                onSelected: (value) {
                  final next = switch (value) {
                    'development' => DockLayout.development(),
                    'analytics' => DockLayout.analytics(),
                    _ => DockLayout.explorer(),
                  };
                  _autoHidden.clear();
                  _commit(next);
                },
                itemBuilder: (context) => const [
                  PopupMenuItem(
                    value: 'development',
                    child: Text('Разработка'),
                  ),
                  PopupMenuItem(value: 'analytics', child: Text('Аналитика')),
                  PopupMenuItem(value: 'explorer', child: Text('Обозреватель')),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildNode(DockNode node, List<int> path, BuildContext context) {
    if (node is DockTabs) return _buildTabs(node, context, path.join('.'));
    final split = node as DockSplit;
    final horizontal = split.axis == DockAxis.horizontal;
    final pathKey = path.join('.');
    final ratio = _previewPathKey == pathKey && _previewRatio != null
        ? _previewRatio!
        : split.ratio;
    final first = Expanded(
      flex: (ratio * 10000).round(),
      child: _buildNode(split.first, [...path, 0], context),
    );
    final second = Expanded(
      flex: ((1 - ratio) * 10000).round(),
      child: _buildNode(split.second, [...path, 1], context),
    );
    final dividerColor = Theme.of(context).colorScheme.outlineVariant;

    return LayoutBuilder(
      builder: (context, constraints) {
        final extent =
            horizontal ? constraints.maxWidth : constraints.maxHeight;
        final divider = MouseRegion(
          cursor: horizontal
              ? SystemMouseCursors.resizeColumn
              : SystemMouseCursors.resizeRow,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onPanStart: (_) {
              _dragExtent = extent;
              _previewPathKey = pathKey;
              _previewRatio = split.ratio;
            },
            onPanUpdate: (details) {
              if (_dragExtent <= 0 || _previewRatio == null) return;
              final delta = horizontal ? details.delta.dx : details.delta.dy;
              setState(() {
                _previewRatio = (_previewRatio! + delta / _dragExtent)
                    .clamp(.12, .88)
                    .toDouble();
              });
            },
            onPanEnd: (_) {
              final nextRatio = _previewRatio;
              if (nextRatio != null) {
                final next = _updateRatio(_layout.root, path, 0, nextRatio);
                _previewPathKey = null;
                _previewRatio = null;
                _dragExtent = 0;
                _commit(DockLayout(next));
              }
            },
            onPanCancel: () {
              setState(() {
                _previewPathKey = null;
                _previewRatio = null;
                _dragExtent = 0;
              });
            },
            child: Center(
              child: Container(
                width: horizontal ? 5 : double.infinity,
                height: horizontal ? double.infinity : 5,
                color: dividerColor.withValues(alpha: .55),
              ),
            ),
          ),
        );

        if (horizontal) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [first, SizedBox(width: 5, child: divider), second],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [first, SizedBox(height: 5, child: divider), second],
        );
      },
    );
  }

  Widget _buildTabs(DockTabs tabs, BuildContext context, String pathKey) {
    final tabScrollController = _tabScrollController(pathKey);
    final selectedPanel = tabs.selectedPanel;
    _ensureSelectedTabVisible(pathKey, selectedPanel);
    final theme = Theme.of(context);
    return DragTarget<String>(
      onWillAcceptWithDetails: (details) =>
          details.data != tabs.selectedPanel &&
          widget.panels.containsKey(details.data),
      onAcceptWithDetails: (details) =>
          _move(details.data, tabs.selectedPanel, DockSide.center),
      builder: (context, candidates, rejected) {
        final selected = tabs.selectedPanel;
        return DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(
              color: candidates.isNotEmpty
                  ? theme.colorScheme.primary
                  : theme.colorScheme.outlineVariant,
            ),
          ),
          child: Column(
            children: [
              Container(
                height: 34,
                color: theme.colorScheme.surfaceContainer,
                child: Row(
                  children: [
                    Expanded(
                      child: Listener(
                        onPointerSignal: (event) {
                          if (event is PointerScrollEvent &&
                              tabScrollController.hasClients) {
                            final delta = event.scrollDelta.dy != 0
                                ? event.scrollDelta.dy
                                : event.scrollDelta.dx;
                            if (delta != 0) {
                              final position = tabScrollController.position;
                              tabScrollController.jumpTo(
                                (position.pixels + delta)
                                    .clamp(0.0, position.maxScrollExtent),
                              );
                            }
                          }
                        },
                        child: NotificationListener<ScrollMetricsNotification>(
                          onNotification: (notification) {
                            _updateTabScrollState(pathKey);
                            return false;
                          },
                          child: SingleChildScrollView(
                            controller: tabScrollController,
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (final id in tabs.panels)
                                  _panelTab(id, id == selected, context),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (_tabHasOverflow[pathKey] == true) ...[
                      IconButton(
                        tooltip: 'Прокрутить вкладки влево',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints.tightFor(
                          width: 28,
                          height: 30,
                        ),
                        padding: EdgeInsets.zero,
                        onPressed: () => _scrollTabs(pathKey, -1),
                        icon: const Icon(Icons.chevron_left, size: 19),
                      ),
                      IconButton(
                        tooltip: 'Прокрутить вкладки вправо',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints.tightFor(
                          width: 28,
                          height: 30,
                        ),
                        padding: EdgeInsets.zero,
                        onPressed: () => _scrollTabs(pathKey, 1),
                        icon: const Icon(Icons.chevron_right, size: 19),
                      ),
                    ],
                    if (widget.onFloatPanel != null &&
                        (selected == 'properties' ||
                            selected == 'queryLibrary'))
                      IconButton(
                        tooltip: 'Открепить в отдельное окно',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints.tightFor(
                          width: 30,
                          height: 30,
                        ),
                        onPressed: () => widget.onFloatPanel!(selected),
                        icon: const Icon(Icons.open_in_new, size: 15),
                      ),
                    if (widget.onNewSql != null)
                      IconButton(
                        tooltip: 'Создать новый запрос',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints.tightFor(width: 28, height: 30),
                        padding: EdgeInsets.zero,
                        onPressed: widget.onNewSql,
                        icon: const Icon(Icons.note_add_outlined, size: 16),
                      ),
                    PopupMenuButton<String>(
                      tooltip: 'Панель',
                      padding: EdgeInsets.zero,
                      iconSize: 16,
                      onSelected: (action) {
                        if (action == 'hide') _hide(selected);
                      },
                      itemBuilder: (context) => const [
                        PopupMenuItem(
                          value: 'hide',
                          child: Text('Автоскрытие'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Stack(
                  children: [
                    for (final panelId in tabs.panels)
                      Positioned.fill(
                        child: Offstage(
                          offstage: panelId != selected,
                          child: TickerMode(
                            enabled: panelId == selected,
                            child: KeyedSubtree(
                              key: ValueKey(panelId),
                              child: _panelChild(panelId, context),
                            ),
                          ),
                        ),
                      ),
                    if (candidates.isNotEmpty)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primary
                                  .withValues(alpha: .08),
                            ),
                          ),
                        ),
                      ),
                    _edgeDropZone(
                      selected,
                      DockSide.left,
                      Alignment.centerLeft,
                      const Size(26, double.infinity),
                    ),
                    _edgeDropZone(
                      selected,
                      DockSide.right,
                      Alignment.centerRight,
                      const Size(26, double.infinity),
                    ),
                    _edgeDropZone(
                      selected,
                      DockSide.top,
                      Alignment.topCenter,
                      const Size(double.infinity, 26),
                    ),
                    _edgeDropZone(
                      selected,
                      DockSide.bottom,
                      Alignment.bottomCenter,
                      const Size(double.infinity, 26),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _edgeDropZone(
    String target,
    DockSide side,
    Alignment alignment,
    Size size,
  ) {
    return Align(
      alignment: alignment,
      child: DragTarget<String>(
        onWillAcceptWithDetails: (details) =>
            details.data != target && widget.panels.containsKey(details.data),
        onAcceptWithDetails: (details) => _move(details.data, target, side),
        builder: (context, candidates, rejected) => IgnorePointer(
          ignoring: candidates.isEmpty,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 100),
            width: size.width,
            height: size.height,
            decoration: BoxDecoration(
              color: candidates.isEmpty
                  ? Colors.transparent
                  : Theme.of(context)
                      .colorScheme
                      .primary
                      .withValues(alpha: .22),
              border: candidates.isEmpty
                  ? null
                  : Border.all(color: Theme.of(context).colorScheme.primary),
            ),
          ),
        ),
      ),
    );
  }

  Widget _panelTab(String id, bool selected, BuildContext context) {
    final tabKey = _tabKeys.putIfAbsent(id, GlobalKey.new);
    return Draggable<String>(
      data: id,
      feedback: Material(
        elevation: 8,
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Text(widget.titles[id] ?? id),
        ),
      ),
      childWhenDragging: Opacity(
        opacity: .35,
        child: _tabLabel(id, selected, context),
      ),
      child: KeyedSubtree(
        key: tabKey,
        child: _tabLabel(id, selected, context),
      ),
    );
  }

  Future<void> _showTabContextMenu(String id, Offset position) async {
    if (!id.startsWith('sqlEditor:') ||
        widget.onCloseOtherPanels == null) {
      return;
    }
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        position.dx,
        position.dy,
      ),
      items: const [
        PopupMenuItem(
          value: 'close_others',
          child: Text('Закрыть все, кроме текущей'),
        ),
      ],
    );
    if (action == 'close_others') {
      widget.onCloseOtherPanels?.call(id);
    }
  }

  Widget _tabLabel(String id, bool selected, BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      width: 170,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onSecondaryTapDown: (details) =>
            _showTabContextMenu(id, details.globalPosition),
        child: Material(
          color: selected ? theme.colorScheme.surface : Colors.transparent,
          child: InkWell(
            onTap: () {
              _activatePanel(id);
              widget.onPanelSelected?.call(id);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: selected
                        ? theme.colorScheme.primary
                        : Colors.transparent,
                    width: 2,
                  ),
                  right: BorderSide(color: theme.colorScheme.outlineVariant),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.titles[id] ?? id,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: selected
                            ? theme.colorScheme.onSurface
                            : theme.colorScheme.onSurfaceVariant,
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                  ),
                  if (id.startsWith('sqlEditor:') &&
                      widget.onClosePanel != null)
                    InkWell(
                      onTap: () => widget.onClosePanel!(id),
                      borderRadius: BorderRadius.circular(10),
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: Icon(
                          Icons.close,
                          size: 13,
                          color: theme.colorScheme.onSurfaceVariant,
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
}
