import 'dart:async';
import 'dart:convert';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../database_explorer/database_explorer_page.dart';

import '../../data/database/sql_studio_database.dart';
import '../../data/models/sql_studio_document.dart';
import '../../data/repositories/sql_studio_repository.dart';
import '../../data/services/sql_server_connection_service.dart';
import '../../theme/app_theme_extensions.dart';
import 'sql_studio_page.dart';
import 'sql_views_catalog.dart';
import 'docking/dock_layout.dart';
import 'docking/docking_workspace.dart';
import 'docking/floating_panel_window.dart';

enum _StudioSidebarSection {
  queries('Библиотека запросов', Icons.code),
  database('Обозреватель БД', Icons.account_tree_outlined),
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
    this.cursorOffset = 0,
    this.scrollOffset = 0,
    this.isDirty = false,
    this.isExecuting = false,
    this.folderId,
    this.isFavorite = false,
  });

  final int id;
  final String title;
  final String? initialQuery;
  final int queryRequestId;
  final int cursorOffset;
  final double scrollOffset;
  final bool isDirty;
  final bool isExecuting;
  final int? folderId;
  final bool isFavorite;

  _StudioSqlDocument copyWith({
    String? title,
    String? initialQuery,
    int? queryRequestId,
    int? cursorOffset,
    double? scrollOffset,
    bool? isDirty,
    bool? isExecuting,
    bool? isFavorite,
    int? folderId,
    bool clearFolder = false,
  }) {
    return _StudioSqlDocument(
      id: id,
      title: title ?? this.title,
      initialQuery: initialQuery ?? this.initialQuery,
      queryRequestId: queryRequestId ?? this.queryRequestId,
      cursorOffset: cursorOffset ?? this.cursorOffset,
      scrollOffset: scrollOffset ?? this.scrollOffset,
      isDirty: isDirty ?? this.isDirty,
      isExecuting: isExecuting ?? this.isExecuting,
      folderId: clearFolder ? null : folderId ?? this.folderId,
      isFavorite: isFavorite ?? this.isFavorite,
    );
  }
}

/// Workspace shell for SQL Studio. Documents are persisted independently from
/// the widget tree and the last open-tab session is restored on startup.
class SqlStudioWorkspacePage extends StatefulWidget {
  const SqlStudioWorkspacePage({
    required this.service,
    required this.isConnected,
    required this.isActive,
    required this.databaseChangeRequestId,
    required this.initialQuery,
    required this.queryRequestId,
    required this.onDatabaseChanged,
    this.wrapResultText = true,
    this.openQueryTabLimit = 10,
    super.key,
  });

  final SqlServerConnectionService service;
  final bool isConnected;
  final bool wrapResultText;
  final int openQueryTabLimit;
  final bool isActive;
  final int databaseChangeRequestId;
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
  bool _isRestoring = true;
  bool _restoreStarted = false;
  String? _storageError;
  SqlResultsPlacement _resultsPlacement = SqlResultsPlacement.bottom;
  final Map<int, SqlResultsPlacement> _documentResultsPlacements = {};
  DockLayout _dockLayout = DockLayout.defaults();
  final Map<String, DockLayout> _floatingPanelLayouts = {};
  int _nextRequestId = 1;
  int _activeDocumentId = 0;
  int _lastExplorerRequestId = 0;
  final List<({int requestId, String sql, String title})>
      _pendingQueryRequests = [];
  bool _processingPendingQueryRequests = false;
  final ValueNotifier<int> _historyRevision = ValueNotifier<int>(0);
  final GlobalKey<DatabaseExplorerPageState> _databaseExplorerKey =
      GlobalKey<DatabaseExplorerPageState>();
  final ValueNotifier<int> _databaseExplorerPropertiesRevision =
      ValueNotifier<int>(0);
  SqlStudioRepository? _repository;
  Timer? _saveDebounce;
  Timer? _preferencesDebounce;

  final List<_StudioSqlDocument> _documents = [];
  final Set<String> _favoriteKeys = {};

  String _favoriteKey(String title, String sqlText) =>
      jsonEncode([title, sqlText]);

  String _editorPanelId(int id) => 'sqlEditor:$id';

  SqlResultsPlacement _resultsPlacementFor(int documentId) =>
      _documentResultsPlacements[documentId] ?? _resultsPlacement;
  DockNode _replacePanelId(DockNode node, String oldId, String newId) {
    if (node is DockTabs) {
      if (!node.panels.contains(oldId)) return node;
      return DockTabs(
        panels: node.panels.map((id) => id == oldId ? newId : id).toList(),
        activePanel: node.activePanel == oldId ? newId : node.activePanel,
      );
    }
    final split = node as DockSplit;
    return split.copyWith(
      first: _replacePanelId(split.first, oldId, newId),
      second: _replacePanelId(split.second, oldId, newId),
    );
  }

  DockNode _activateDockPanel(DockNode node, String panelId) {
    if (node is DockTabs) {
      return node.panels.contains(panelId)
          ? node.copyWith(activePanel: panelId)
          : node;
    }
    final split = node as DockSplit;
    final first = _activateDockPanel(split.first, panelId);
    if (!identical(first, split.first)) return split.copyWith(first: first);
    final second = _activateDockPanel(split.second, panelId);
    if (!identical(second, split.second)) return split.copyWith(second: second);
    return node;
  }

  String? _selectedEditorPanelId(DockNode node) {
    if (node is DockTabs) {
      final selected = node.selectedPanel;
      if (selected.startsWith('sqlEditor:')) return selected;
      for (final panelId in node.panels) {
        if (panelId.startsWith('sqlEditor:')) return panelId;
      }
      return null;
    }
    final split = node as DockSplit;
    return _selectedEditorPanelId(split.first) ??
        _selectedEditorPanelId(split.second);
  }

  String? _preferredEditorForNewDocument() {
    // The active document identifies the currently focused editor group even
    // when the workspace contains several independent tab groups.
    if (_activeDocumentId > 0 &&
        _documents.any((document) => document.id == _activeDocumentId)) {
      final activeId = _editorPanelId(_activeDocumentId);
      if (_dockLayout.panelIds.contains(activeId)) return activeId;
    }
    // Fall back to the selected editor tab if the active document is hidden
    // or has not yet been registered in the current dock layout.
    return _selectedEditorPanelId(_dockLayout.root);
  }

  DockNode? _appendEditorToGroup(
    DockNode node,
    String editorId, {
    String? preferredEditorId,
    bool requirePreferred = false,
  }) {
    if (node is DockTabs) {
      final editorPanels =
          node.panels.where((id) => id.startsWith('sqlEditor:')).toList();
      if (editorPanels.isEmpty ||
          (requirePreferred &&
              (preferredEditorId == null ||
                  !editorPanels.contains(preferredEditorId)))) {
        return null;
      }
      return DockTabs(
        panels: [...node.panels, editorId],
        activePanel: editorId,
      );
    }
    final split = node as DockSplit;
    final first = _appendEditorToGroup(
      split.first,
      editorId,
      preferredEditorId: preferredEditorId,
      requirePreferred: requirePreferred,
    );
    if (first != null) return split.copyWith(first: first);
    final second = _appendEditorToGroup(
      split.second,
      editorId,
      preferredEditorId: preferredEditorId,
      requirePreferred: requirePreferred,
    );
    if (second != null) return split.copyWith(second: second);
    return null;
  }

  void _registerDocumentPanels(
    _StudioSqlDocument document, {
    String? preferredEditorId,
  }) {
    final editorId = _editorPanelId(document.id);
    var layout = _dockLayout;
    if (!layout.panelIds.contains(editorId)) {
      // Prefer the group that contained the previously active query. If it
      // no longer exists, use any existing SQL editor group. This avoids
      // creating a second dock area merely because another panel was active.
      final preferredRoot = _appendEditorToGroup(
        layout.root,
        editorId,
        preferredEditorId: preferredEditorId,
        requirePreferred: true,
      );
      final anyEditorRoot = preferredRoot == null
          ? _appendEditorToGroup(layout.root, editorId)
          : null;
      final appendedRoot = preferredRoot ?? anyEditorRoot;
      if (appendedRoot != null) {
        layout = DockLayout(
          appendedRoot,
          autoHiddenPanels: layout.autoHiddenPanels,
        );
      } else if (layout.panelIds.contains('queryLibrary')) {
        // No SQL editor group exists yet: create the first one immediately
        // to the right of the library, in the central workspace.
        layout = layout.ensurePanel(
          editorId,
          'queryLibrary',
          DockSide.right,
        );
      } else if (layout.panelIds.contains('properties')) {
        layout = layout.ensurePanel(
          editorId,
          'properties',
          DockSide.left,
        );
      }
    }
    _dockLayout = DockLayout(
      _activateDockPanel(layout.root, editorId),
      autoHiddenPanels: layout.autoHiddenPanels,
    );
  }

  DockLayout _ensureDocumentPanels(DockLayout source) {
    if (_documents.isEmpty) return source;
    final hasLegacyResultPanels =
        source.panelIds.any((id) => id.startsWith('sqlResults:'));
    final hasLegacyHiddenResults =
        source.autoHiddenPanels.any((id) => id.startsWith('sqlResults:'));
    var layout = hasLegacyResultPanels || hasLegacyHiddenResults
        ? DockLayout.defaults()
        : source;

    final firstId = _editorPanelId(_documents.first.id);
    final hiddenPanels = layout.autoHiddenPanels
        .map((id) => id == 'sqlEditor' ? firstId : id)
        .where((id) => !id.startsWith('sqlResults:'))
        .toList();
    layout = DockLayout(
      _replacePanelId(layout.root, 'sqlEditor', firstId),
      autoHiddenPanels: hiddenPanels,
    );
    if (!layout.panelIds.contains(firstId) &&
        !layout.autoHiddenPanels.contains(firstId)) {
      layout = layout.panelIds.contains('queryLibrary')
          ? layout.ensurePanel(firstId, 'queryLibrary', DockSide.right)
          : layout.ensurePanel(firstId, 'properties', DockSide.left);
    }
    for (final document in _documents.skip(1)) {
      final editorId = _editorPanelId(document.id);
      if (!layout.panelIds.contains(editorId) &&
          !layout.autoHiddenPanels.contains(editorId)) {
        layout = layout.ensurePanel(editorId, firstId, DockSide.center);
      }
    }
    return layout;
  }

  void _migrateDocumentPanels() {
    final layout = _ensureDocumentPanels(_dockLayout);
    _dockLayout = DockLayout(
      _activateDockPanel(layout.root, _editorPanelId(_activeDocumentId)),
      autoHiddenPanels: layout.autoHiddenPanels,
    );
  }

  @override
  void initState() {
    super.initState();
    if (widget.queryRequestId > 0 && widget.initialQuery != null) {
      _queueQueryRequest(widget.queryRequestId, widget.initialQuery!);
    }
    widget.service.busyListenable.addListener(_handleServiceBusyChanged);
    // SQL Studio's busy state tracks query execution only. Database Explorer
    // shares the ODBC service, but its metadata reads must not disable Execute.
    _isBusy = _documents.any((document) => document.isExecuting);
    if (widget.isActive) _startWorkspaceRestore();
    unawaited(_registerFloatingWindowHandler());
  }

  void _startWorkspaceRestore() {
    if (_restoreStarted) return;
    _restoreStarted = true;
    unawaited(_restoreWorkspace());
  }

  void _queueQueryRequest(int requestId, String sql) {
    if (requestId <= _lastExplorerRequestId) return;
    _lastExplorerRequestId = requestId;
    _pendingQueryRequests.add(
      (
        requestId: requestId,
        sql: sql,
        title: 'Запрос из обозревателя',
      ),
    );
  }

  Future<void> _processPendingQueryRequests() async {
    if (!mounted ||
        _isRestoring ||
        _repository == null ||
        _isBusy ||
        _processingPendingQueryRequests) {
      return;
    }
    _processingPendingQueryRequests = true;
    try {
      while (_pendingQueryRequests.isNotEmpty && mounted && !_isBusy) {
        final request = _pendingQueryRequests.removeAt(0);
        await _addDocument(sql: request.sql, title: request.title);
      }
    } finally {
      _processingPendingQueryRequests = false;
    }
  }

  Future<void> _registerFloatingWindowHandler() async {
    try {
      final controller = await WindowController.fromCurrentEngine();
      await controller.setWindowMethodHandler((call) async {
        if (call.method == 'returnDockPanel') {
          final arguments = Map<String, dynamic>.from(
            call.arguments as Map? ?? const {},
          );
          final panelId = arguments['panelId'] as String?;
          if (panelId != null) _restoreFloatingPanel(panelId);
          return true;
        }
        return null;
      });
    } catch (_) {
      // Multi-window support may be unavailable in widget tests.
    }
  }

  DockNode? _removeDockPanel(DockNode node, String panelId) {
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
    final first = _removeDockPanel(split.first, panelId);
    final second = _removeDockPanel(split.second, panelId);
    if (first == null) return second;
    if (second == null) return first;
    return split.copyWith(first: first, second: second);
  }

  String _dockPanelTitle(String panelId) => switch (panelId) {
        'queryLibrary' => 'Библиотека и разделы',
        'properties' => 'Свойства',
        _ => panelId,
      };

  Map<String, Object?> _floatingSnapshotFor(String panelId) {
    final matches = _documents.where((item) => item.id == _activeDocumentId);
    final document = matches.isEmpty ? null : matches.first;
    return {
      'panelId': panelId,
      'panelTitle': _dockPanelTitle(panelId),
      'documentTitle': document?.title ?? 'Не выбран',
      'isConnected': widget.isConnected,
      'section': _section.title,
      'sqlLength': document?.initialQuery?.length ?? 0,
      'openDocuments': _documents.length,
    };
  }

  Future<void> _floatDockPanel(String panelId) async {
    if (panelId != 'properties' && panelId != 'queryLibrary') return;
    try {
      final currentWindow = await WindowController.fromCurrentEngine();
      final controller = await FloatingPanelWindowService.open(
        panelId: panelId,
        title: _dockPanelTitle(panelId),
        mainWindowId: currentWindow.windowId,
        snapshot: _floatingSnapshotFor(panelId),
      );
      if (!mounted) return;
      final nextRoot = _removeDockPanel(_dockLayout.root, panelId);
      if (nextRoot == null) {
        await _closeFloatingPanelWindow(controller);
        return;
      }
      setState(() {
        _floatingPanelLayouts[panelId] = _dockLayout;
        _dockLayout = DockLayout(
          nextRoot,
          autoHiddenPanels: _dockLayout.autoHiddenPanels,
        );
        if (panelId == 'queryLibrary') _showLeftMenu = false;
        if (panelId == 'properties') _showProperties = false;
      });
      _scheduleWorkspacePreferencesSave();
      _floatingWindowControllers[panelId] = controller;
      _refreshFloatingPanelSnapshot();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось открепить панель: $error')),
        );
      }
    }
  }

  final Map<String, WindowController> _floatingWindowControllers = {};

  void _toggleDockPanel(String panelId, bool visible, DockSide side) {
    final currentIds = _dockLayout.panelIds;
    if (visible == currentIds.contains(panelId)) return;
    final targetEditor = _editorPanelId(_activeDocumentId);
    final nextRoot = visible
        ? _dockLayout
            .ensurePanel(
              panelId,
              _dockLayout.panelIds.contains(targetEditor)
                  ? targetEditor
                  : 'properties',
              side,
            )
            .root
        : _removeDockPanel(_dockLayout.root, panelId);
    if (nextRoot == null) return;
    final hidden = visible
        ? _dockLayout.autoHiddenPanels.where((id) => id != panelId).toList()
        : {..._dockLayout.autoHiddenPanels, panelId}.toList();
    setState(() {
      _dockLayout = DockLayout(nextRoot, autoHiddenPanels: hidden);
      if (panelId == 'queryLibrary') _showLeftMenu = visible;
      if (panelId == 'properties') _showProperties = visible;
    });
    _scheduleWorkspacePreferencesSave();
  }

  void _refreshFloatingPanelSnapshot() {
    for (final entry in _floatingWindowControllers.entries) {
      unawaited(
        _sendFloatingPanelSnapshot(
          entry.value,
          _floatingSnapshotFor(entry.key),
        ),
      );
    }
  }

  Future<void> _sendFloatingPanelSnapshot(
    WindowController controller,
    Map<String, Object?> snapshot,
  ) async {
    try {
      await controller.invokeMethod('updateSnapshot', snapshot);
    } catch (_) {
      // The detached window may still be starting; its initial snapshot is valid.
    }
  }

  Future<void> _closeFloatingPanelWindow(
    WindowController controller,
  ) async {
    try {
      await controller.invokeMethod('closeFloatingPanel');
    } catch (_) {
      // The child window may already be closing.
    }
  }

  void _restoreFloatingPanel(String panelId) {
    final previous = _floatingPanelLayouts.remove(panelId);
    if (!mounted || previous == null) return;
    setState(() {
      _dockLayout = previous;
      _floatingWindowControllers.remove(panelId);
    });
    _scheduleWorkspacePreferencesSave();
  }

  void _handleServiceBusyChanged() {
    if (!mounted) return;
    // The connection service is shared with Database Explorer and reports
    // every serialized ODBC operation. Only editor execution callbacks may
    // change SQL Studio's execution lock.
    _isBusy = _documents.any((document) => document.isExecuting);
    _refreshFloatingPanelSnapshot();
    if (!widget.service.isBusy && !_isBusy) {
      unawaited(_processPendingQueryRequests());
    }
  }

  Future<void> _restoreWorkspace() async {
    try {
      final database = await SqlStudioDatabase.instance;
      final repository = SqlStudioRepository(database);
      final initialData = await Future.wait([
        repository.loadSetting('workspace.preferences'),
        repository.loadDocuments(),
        repository.loadFavorites(),
        repository.loadSession(),
      ]);
      final preferencesJson = initialData[0] as String?;
      if (preferencesJson != null) {
        try {
          final preferences =
              jsonDecode(preferencesJson) as Map<String, dynamic>;
          _resultsPlacement = SqlResultsPlacement.values.firstWhere(
            (placement) => placement.name == preferences['resultsPlacement'],
            orElse: () => SqlResultsPlacement.bottom,
          );
          final savedPlacements =
              preferences['documentResultsPlacements'] as Map?;
          if (savedPlacements != null) {
            _documentResultsPlacements.clear();
            for (final entry in savedPlacements.entries) {
              final id = int.tryParse(entry.key.toString());
              if (id == null) continue;
              final placementName = entry.value?.toString();
              for (final placement in SqlResultsPlacement.values) {
                if (placement.name == placementName) {
                  _documentResultsPlacements[id] = placement;
                  break;
                }
              }
            }
          }
          _showLeftMenu = preferences['showLeftMenu'] as bool? ?? true;
          _showProperties = preferences['showProperties'] as bool? ?? true;
          _sectionTabsOnRight =
              preferences['sectionTabsOnRight'] as bool? ?? false;
          _sectionTextBottomToTop =
              preferences['sectionTextBottomToTop'] as bool? ?? true;
          _sectionPanelWidth =
              (preferences['sectionPanelWidth'] as num?)?.toDouble() ?? 224;
          final savedDockLayout = preferences['dockLayout'] as String?;
          if (savedDockLayout != null) {
            try {
              _dockLayout = DockLayout.decode(savedDockLayout);
            } catch (_) {
              _dockLayout = DockLayout.defaults();
            }
          }
          final floatingPanelIds =
              (preferences['floatingPanelIds'] as List? ?? const [])
                  .cast<String>();
          for (final panelId in floatingPanelIds) {
            _dockLayout = _dockLayout.ensurePanel(
              panelId,
              'sqlEditor',
              DockSide.right,
            );
          }
          final sectionName = preferences['section'] as String?;
          _section = _StudioSidebarSection.values.firstWhere(
            (section) => section.name == sectionName,
            orElse: () => _StudioSidebarSection.database,
          );
        } catch (_) {
          // Keep the safe defaults if a previous preference payload is invalid.
        }
      }
      final storedDocuments = initialData[1] as List<SqlStudioDocument>;
      final storedFavorites = initialData[2] as List<Map<String, dynamic>>;
      _favoriteKeys
        ..clear()
        ..addAll(
          storedFavorites.map(
            (favorite) => _favoriteKey(
              favorite['title']?.toString() ?? '',
              favorite['sql_text']?.toString() ?? '',
            ),
          ),
        );
      final session = initialData[3] as ({
        List<int> openDocumentIds,
        int activeDocumentId
      })?;
      final byId = {
        for (final document in storedDocuments) document.id: document,
      };

      var restored = <SqlStudioDocument>[];
      if (session != null) {
        restored = session.openDocumentIds
            .map((id) => byId[id])
            .whereType<SqlStudioDocument>()
            .toList();
      }
      if (restored.isEmpty && storedDocuments.isNotEmpty) {
        restored = [storedDocuments.first];
      }

      if (restored.isEmpty &&
          _pendingQueryRequests.isEmpty &&
          widget.initialQuery == null) {
        restored = [
          await repository.createDocument(
            title: 'Запрос 1',
            sqlText: '',
          ),
        ];
      }

      if (!mounted) return;
      _repository = repository;
      _documents
        ..clear()
        ..addAll(restored.map(_fromStoredDocument));
      _nextRequestId = _documents.length + 1;
      final requestedActive = session?.activeDocumentId;
      _activeDocumentId = _documents.any((doc) => doc.id == requestedActive)
          ? requestedActive!
          : _documents.first.id;
      _migrateDocumentPanels();
      setState(() => _isRestoring = false);
      await _persistSession();
      await _persistWorkspacePreferences();
      await _processPendingQueryRequests();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _storageError = error.toString();
        _isRestoring = false;
      });
    }
  }

  _StudioSqlDocument _fromStoredDocument(SqlStudioDocument document) {
    return _StudioSqlDocument(
      id: document.id,
      title: document.title,
      initialQuery: document.sqlText,
      queryRequestId: _nextRequestId++,
      cursorOffset: document.cursorOffset,
      scrollOffset: document.scrollOffset,
      folderId: document.folderId,
      isFavorite: _favoriteKeys.contains(
        _favoriteKey(document.title, document.sqlText),
      ),
    );
  }

  void _scheduleWorkspacePreferencesSave() {
    _preferencesDebounce?.cancel();
    _preferencesDebounce = Timer(const Duration(milliseconds: 350), () {
      unawaited(_persistWorkspacePreferences());
    });
  }

  Future<void> _persistWorkspacePreferences() async {
    final repository = _repository;
    if (repository == null) return;
    final layout = <String, Object>{
      'resultsPlacement': _resultsPlacement.name,
      'documentResultsPlacements': {
        for (final entry in _documentResultsPlacements.entries)
          entry.key.toString(): entry.value.name,
      },
      'showLeftMenu': _showLeftMenu,
      'showProperties': _showProperties,
      'sectionTabsOnRight': _sectionTabsOnRight,
      'sectionTextBottomToTop': _sectionTextBottomToTop,
      'sectionPanelWidth': _sectionPanelWidth,
      'section': _section.name,
      'dockLayout': _dockLayout.encode(),
      'floatingPanelIds': _floatingPanelLayouts.keys.toList(),
    };
    final encoded = jsonEncode(layout);
    await repository.saveSetting('workspace.preferences', encoded);
    await repository.saveLayout('Основная', encoded, isDefault: true);
  }

  Future<void> _persistSession() async {
    final repository = _repository;
    if (repository == null || _documents.isEmpty) return;
    await repository.saveSession(
      openDocumentIds: _documents.map((document) => document.id).toList(),
      activeDocumentId: _activeDocumentId,
    );
  }

  SqlStudioDocument _toStoredDocument(_StudioSqlDocument document) {
    final now = DateTime.now();
    return SqlStudioDocument(
      id: document.id,
      title: document.title,
      sqlText: document.initialQuery ?? '',
      cursorOffset: document.cursorOffset,
      scrollOffset: document.scrollOffset,
      folderId: document.folderId,
      createdAt: now,
      updatedAt: now,
    );
  }

  void _handleDocumentChanged(int documentId, SqlDocumentEdit edit) {
    final index =
        _documents.indexWhere((document) => document.id == documentId);
    if (index < 0) return;
    final current = _documents[index];
    _documents[index] = current.copyWith(
      initialQuery: edit.sqlText,
      cursorOffset: edit.cursorOffset,
      scrollOffset: edit.scrollOffset,
      isDirty: true,
    );
    _refreshFloatingPanelSnapshot();
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 650), () {
      unawaited(_flushPendingSaves());
    });
  }

  Future<void> _flushDocument(int documentId) async {
    final repository = _repository;
    final index =
        _documents.indexWhere((document) => document.id == documentId);
    if (repository == null || index < 0) return;
    final document = _documents[index];
    if (!document.isDirty) return;
    await repository.saveDocument(_toStoredDocument(document));
    if (!mounted) return;
    final latestIndex = _documents.indexWhere((item) => item.id == documentId);
    if (latestIndex >= 0) {
      _documents[latestIndex] =
          _documents[latestIndex].copyWith(isDirty: false);
    }
  }

  Future<void> _flushPendingSaves() async {
    _saveDebounce?.cancel();
    _saveDebounce = null;
    final dirtyIds = _documents
        .where((document) => document.isDirty)
        .map((document) => document.id)
        .toList();
    for (final id in dirtyIds) {
      await _flushDocument(id);
    }
  }

  void _handleBusyChanged(int documentId, bool busy) {
    final index =
        _documents.indexWhere((document) => document.id == documentId);
    if (index < 0 || !mounted) return;
    _documents[index] = _documents[index].copyWith(isExecuting: busy);
    _isBusy = _documents.any((document) => document.isExecuting);
    _refreshFloatingPanelSnapshot();
  }

  Future<void> _handleQueryExecuted(
    int documentId,
    SqlExecutionOutcome outcome,
  ) async {
    final repository = _repository;
    if (repository == null) return;
    final matches = _documents.where((item) => item.id == documentId).toList();
    final document = matches.isEmpty ? null : matches.first;
    await repository.addQueryHistory(
      documentId: documentId,
      title: document?.title ?? 'SQL-запрос',
      sqlText: outcome.sqlText,
      databaseName: outcome.databaseName,
      startedAt: outcome.startedAt,
      durationMs: outcome.durationMs,
      rowCount: outcome.result?.totalRowCount ?? 0,
      truncated: outcome.result?.hasTruncatedResults ?? false,
      success: outcome.error == null,
      errorText: outcome.error,
    );
    try {
      if (outcome.error == null && document != null) {
        await repository.saveDocument(
          _toStoredDocument(document).copyWith(sqlText: outcome.sqlText),
          createVersion: true,
        );
      }
    } finally {
      if (mounted) {
        _historyRevision.value++;
      }
    }
  }

  Future<void> _addDocument({String? sql, String? title, int? folderId}) async {
    if (_isBusy || _repository == null) return;
    await _flushPendingSaves();
    final preferredEditorId = _preferredEditorForNewDocument();
    final nextTitle = title ?? 'Запрос ${_documents.length + 1}';
    final stored = await _repository!.createDocument(
      title: nextTitle,
      sqlText: sql ?? '',
      folderId: folderId,
    );
    if (!mounted) return;
    setState(() {
      final document = _fromStoredDocument(stored);
      _documents.add(document);
      _activeDocumentId = stored.id;
      _registerDocumentPanels(
        document,
        preferredEditorId: preferredEditorId,
      );
    });
    await _persistSession();
    _scheduleWorkspacePreferencesSave();
  }

  Future<void> _favoriteDocument(int id) async {
    final repository = _repository;
    final index = _documents.indexWhere((item) => item.id == id);
    if (repository == null || index < 0) return;
    final document = _documents[index];
    final sqlText = document.initialQuery ?? '';
    final isFavorite = await repository.toggleFavorite(
      title: document.title,
      sqlText: sqlText,
      folderId: document.folderId,
    );
    if (!mounted) return;
    final key = _favoriteKey(document.title, sqlText);
    setState(() {
      if (isFavorite) {
        _favoriteKeys.add(key);
      } else {
        _favoriteKeys.remove(key);
      }
      final currentIndex = _documents.indexWhere((item) => item.id == id);
      if (currentIndex >= 0) {
        _documents[currentIndex] =
            _documents[currentIndex].copyWith(isFavorite: isFavorite);
      }
      _historyRevision.value++;
    });
  }

  Future<void> _renameLibraryDocument(int id, String title) async {
    await _repository?.renameDocument(id, title);
    final index = _documents.indexWhere((item) => item.id == id);
    if (index >= 0 && mounted) {
      setState(
        () => _documents[index] = _documents[index].copyWith(title: title),
      );
      await _flushDocument(id);
    }
  }

  Future<void> _moveLibraryDocument(int id, int? folderId) async {
    await _repository?.moveDocument(id, folderId);
    final index = _documents.indexWhere((item) => item.id == id);
    if (index >= 0 && mounted) {
      setState(() {
        _documents[index] = folderId == null
            ? _documents[index].copyWith(clearFolder: true)
            : _documents[index].copyWith(folderId: folderId);
      });
      await _flushDocument(id);
    }
  }

  Future<void> _openLibraryDocument(SqlStudioDocument stored) async {
    if (_isBusy) return;
    await _flushPendingSaves();
    final existing = _documents.indexWhere((item) => item.id == stored.id);
    final preferredEditorId = _preferredEditorForNewDocument();
    if (!mounted) return;
    setState(() {
      if (existing >= 0) {
        _activeDocumentId = stored.id;
        _dockLayout = DockLayout(
          _activateDockPanel(_dockLayout.root, _editorPanelId(stored.id)),
          autoHiddenPanels: _dockLayout.autoHiddenPanels,
        );
      } else {
        final document = _fromStoredDocument(stored);
        _documents.add(document);
        _activeDocumentId = stored.id;
        _registerDocumentPanels(
          document,
          preferredEditorId: preferredEditorId,
        );
      }
    });
    await _persistSession();
    _scheduleWorkspacePreferencesSave();
  }

  Future<void> _duplicateDocument(_StudioSqlDocument source) async {
    if (_isBusy || _repository == null) return;
    await _flushPendingSaves();
    final duplicate = await _repository!.duplicateDocument(source.id);
    if (duplicate == null || !mounted) return;
    final preferredEditorId = _preferredEditorForNewDocument();
    setState(() {
      final document = _fromStoredDocument(duplicate);
      _documents.add(document);
      _activeDocumentId = duplicate.id;
      _registerDocumentPanels(
        document,
        preferredEditorId: preferredEditorId,
      );
    });
    await _persistSession();
    _scheduleWorkspacePreferencesSave();
  }

  Future<void> _renameDocument(_StudioSqlDocument document) async {
    final controller = TextEditingController(text: document.title);
    final title = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Переименовать документ'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 80,
          decoration: const InputDecoration(labelText: 'Название вкладки'),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (title == null || title.isEmpty || !mounted) return;
    await _repository?.renameDocument(document.id, title);
    final index = _documents.indexWhere((item) => item.id == document.id);
    if (index >= 0) {
      setState(() {
        _documents[index] = _documents[index].copyWith(title: title);
      });
      await _persistSession();
    }
  }

  Future<void> _closeOtherDocumentsExcept(String panelId) async {
    if (_isBusy || _documents.length <= 1) return;
    final match = RegExp('^sqlEditor:([0-9]+)$').firstMatch(panelId);
    final keepId = match == null ? null : int.tryParse(match.group(1)!);
    if (keepId == null ||
        !_documents.any((document) => document.id == keepId)) {
      return;
    }

    final closingIds = _documents
        .where((document) => document.id != keepId)
        .map((document) => document.id)
        .toList();
    for (final id in closingIds) {
      await _flushDocument(id);
    }
    if (!mounted) return;

    setState(() {
      _documents.removeWhere((document) => document.id != keepId);
      for (final id in closingIds) {
        _documentResultsPlacements.remove(id);
      }
      var root = _dockLayout.root;
      for (final id in closingIds) {
        root = _removeDockPanel(root, _editorPanelId(id)) ?? root;
      }
      _activeDocumentId = keepId;
      final closingPanelIds =
          closingIds.map(_editorPanelId).toSet();
      _dockLayout = DockLayout(
        _activateDockPanel(root, _editorPanelId(keepId)),
        autoHiddenPanels: _dockLayout.autoHiddenPanels
            .where((id) => !closingPanelIds.contains(id))
            .toList(),
      );
    });
    await _persistSession();
    await _persistWorkspacePreferences();
  }

  Future<void> _closeDocument(_StudioSqlDocument document) async {
    if (_isBusy || _documents.length == 1) return;
    await _flushDocument(document.id);
    if (!mounted) return;
    setState(() {
      final index = _documents.indexWhere((item) => item.id == document.id);
      _documents.removeWhere((item) => item.id == document.id);
      _documentResultsPlacements.remove(document.id);
      final root =
          _removeDockPanel(_dockLayout.root, _editorPanelId(document.id));
      if (root != null) {
        _dockLayout =
            DockLayout(root, autoHiddenPanels: _dockLayout.autoHiddenPanels);
      }
      if (_activeDocumentId == document.id) {
        final nextIndex = (index - 1).clamp(0, _documents.length - 1).toInt();
        _activeDocumentId = _documents[nextIndex].id;
        _dockLayout = DockLayout(
          _activateDockPanel(
            _dockLayout.root,
            _editorPanelId(_activeDocumentId),
          ),
          autoHiddenPanels: _dockLayout.autoHiddenPanels,
        );
      }
    });
    await _persistSession();
    await _persistWorkspacePreferences();
  }
  @override
  void didUpdateWidget(covariant SqlStudioWorkspacePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isActive && widget.isActive) {
      _startWorkspaceRestore();
    }
    if (oldWidget.service != widget.service) {
      oldWidget.service.busyListenable
          .removeListener(_handleServiceBusyChanged);
      widget.service.busyListenable.addListener(_handleServiceBusyChanged);
    }
    if (oldWidget.isConnected != widget.isConnected) {
      _refreshFloatingPanelSnapshot();
    }
    if (widget.queryRequestId != oldWidget.queryRequestId &&
        widget.initialQuery != null) {
      _queueQueryRequest(widget.queryRequestId, widget.initialQuery!);
      unawaited(_processPendingQueryRequests());
    }
  }

  @override
  void dispose() {
    widget.service.busyListenable.removeListener(_handleServiceBusyChanged);
    for (final controller in _floatingWindowControllers.values) {
      unawaited(_closeFloatingPanelWindow(controller));
    }
    _saveDebounce?.cancel();
    _preferencesDebounce?.cancel();
    _historyRevision.dispose();
    _databaseExplorerPropertiesRevision.dispose();
    unawaited(_flushPendingSaves());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isRestoring) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_storageError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.storage_outlined, size: 36),
              const SizedBox(height: 12),
              const Text('Не удалось открыть локальное хранилище SQL Studio.'),
              const SizedBox(height: 8),
              SelectableText(_storageError!),
            ],
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final showObjectSidebar = constraints.maxWidth >= 920;

        final titles = <String, String>{
          'queryLibrary': 'Библиотека и разделы',
          'properties': 'Свойства',
          for (final document in _documents)
            _editorPanelId(document.id): document.title,
        };
        final panels = <String, DockPanelBuilder>{
          'queryLibrary': (context) => _StudioSectionPanel(
                service: widget.service,
                section: _section,
                isConnected: widget.isConnected,
                isActive: widget.isActive &&
                    _section == _StudioSidebarSection.database,
                databaseChangeRequestId: widget.databaseChangeRequestId,
                onDatabaseChanged: widget.onDatabaseChanged,
                showObjectSidebar: showObjectSidebar,
                databaseExplorerKey: _databaseExplorerKey,
                databaseExplorerPropertiesRevision:
                    _databaseExplorerPropertiesRevision,
                tabsOnRight: _sectionTabsOnRight,
                textBottomToTop: _sectionTextBottomToTop,
                repository: _repository!,
                activeDocument:
                    _documents.firstWhere((d) => d.id == _activeDocumentId),
                historyRevision: _historyRevision,
                onOpenDocument: _openLibraryDocument,
                onRenameDocument: _renameLibraryDocument,
                onMoveDocument: _moveLibraryDocument,
                onOpenSql: (sql, title) => _addDocument(sql: sql, title: title),
                onCreateQuery: (folderId) => _addDocument(folderId: folderId),
                onSectionChanged: (section) {
                  setState(() => _section = section);
                  _refreshFloatingPanelSnapshot();
                  unawaited(_persistWorkspacePreferences());
                },
                onTabsSideChanged: (onRight) {
                  setState(() => _sectionTabsOnRight = onRight);
                  unawaited(_persistWorkspacePreferences());
                },
                onTextDirectionChanged: (bottomToTop) {
                  setState(() => _sectionTextBottomToTop = bottomToTop);
                  unawaited(_persistWorkspacePreferences());
                },
              ),
          'properties': (context) => _StudioPropertiesPanel(
                section: _section,
                isConnected: widget.isConnected,
                databaseExplorerKey: _databaseExplorerKey,
                databaseExplorerPropertiesRevision:
                    _databaseExplorerPropertiesRevision,
              ),
          for (final document in _documents)
            _editorPanelId(document.id): (context) => SqlStudioPage(
                  key: ValueKey(document.id),
                  service: widget.service,
                  isConnected: widget.isConnected,
                  wrapResultText: widget.wrapResultText,
                  initialQuery: document.initialQuery,
                  documentTitle: document.title,
                  queryRequestId: document.queryRequestId,
                  databaseChangeRequestId: widget.databaseChangeRequestId,
                  initialCursorOffset: document.cursorOffset,
                  initialScrollOffset: document.scrollOffset,
                  onDocumentChanged: (edit) =>
                      _handleDocumentChanged(document.id, edit),
                  onQueryExecuted: (outcome) =>
                      _handleQueryExecuted(document.id, outcome),
                  onRenameDocument: () => _renameDocument(document),
                  onNewDocument: () => _addDocument(),
                  onDuplicateDocument: () => _duplicateDocument(document),
                  isFavorite: document.isFavorite,
                  onFavorite: () => _favoriteDocument(document.id),
                  onDatabaseChanged: widget.onDatabaseChanged,
                  resultsPlacement: _resultsPlacementFor(document.id),
                  onResultsPlacementChanged: (placement) {
                    setState(() {
                      _documentResultsPlacements[document.id] = placement;
                    });
                    _scheduleWorkspacePreferencesSave();
                  },
                  showResults: true,
                  isActive: widget.isActive && document.id == _activeDocumentId,
                  onBusyChanged: (busy) =>
                      _handleBusyChanged(document.id, busy),
                ),
        };

        return Column(
          children: [
            if (_documents.length >= widget.openQueryTabLimit)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.errorContainer,
                  border: Border.all(
                    color: Theme.of(context).colorScheme.error.withValues(alpha: 0.65),
                  ),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      color: Theme.of(context).colorScheme.error,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Открыто ${_documents.length} SQL-запросов. Большое количество вкладок может замедлять работу. Закройте неиспользуемые запросы.',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                          fontWeight: FontWeight.w600,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: DockingWorkspace(
                layout: _dockLayout,
          titles: titles,
          onPanelSelected: (panelId) {
            final match = RegExp(r'^sqlEditor:(\d+)$').firstMatch(panelId);
            final id = match == null ? null : int.tryParse(match.group(1)!);
            if (id == null || !_documents.any((item) => item.id == id)) return;
            if (_activeDocumentId != id) {
              setState(() => _activeDocumentId = id);
              _refreshFloatingPanelSnapshot();
              unawaited(_flushPendingSaves());
              unawaited(_persistSession());
            }
          },
          onFloatPanel: _floatDockPanel,
          onClosePanel: _documents.length > 1 && !_isBusy
              ? (panelId) {
                  final match =
                      RegExp(r'^sqlEditor:([0-9]+)$').firstMatch(panelId);
                  final id =
                      match == null ? null : int.tryParse(match.group(1)!);
                  if (id == null) return;
                  final matches = _documents.where((item) => item.id == id);
                  if (matches.isNotEmpty) {
                    unawaited(_closeDocument(matches.first));
                  }
                }
              : null,
          onCloseOtherPanels: _documents.length > 1 && !_isBusy
              ? _closeOtherDocumentsExcept
              : null,
          onNewSql: () => _addDocument(),
          onToggleProperties: () => _toggleDockPanel(
            'properties',
            !_dockLayout.panelIds.contains('properties'),
            DockSide.right,
          ),
          onToggleSections: () => _toggleDockPanel(
            'queryLibrary',
            !_dockLayout.panelIds.contains('queryLibrary'),
            DockSide.left,
          ),
          onLayoutChanged: (layout) {
            var effectiveLayout = layout;
            for (final floatingId in _floatingPanelLayouts.keys) {
              if (effectiveLayout.panelIds.contains(floatingId)) {
                final root = _removeDockPanel(effectiveLayout.root, floatingId);
                if (root != null) {
                  effectiveLayout = DockLayout(
                    root,
                    autoHiddenPanels: effectiveLayout.autoHiddenPanels,
                  );
                }
              }
            }
            effectiveLayout = _ensureDocumentPanels(effectiveLayout);
            setState(() {
              _dockLayout = effectiveLayout;
              _showLeftMenu = effectiveLayout.panelIds.contains('queryLibrary');
              _showProperties = effectiveLayout.panelIds.contains('properties');
            });
            _scheduleWorkspacePreferencesSave();
          },
                panels: panels,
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
    required this.service,
    required this.section,
    required this.isConnected,
    required this.isActive,
    required this.databaseChangeRequestId,
    required this.onDatabaseChanged,
    required this.showObjectSidebar,
    required this.databaseExplorerKey,
    required this.databaseExplorerPropertiesRevision,
    required this.tabsOnRight,
    required this.textBottomToTop,
    required this.repository,
    required this.activeDocument,
    required this.historyRevision,
    required this.onOpenDocument,
    required this.onRenameDocument,
    required this.onMoveDocument,
    required this.onOpenSql,
    required this.onCreateQuery,
    required this.onSectionChanged,
    required this.onTabsSideChanged,
    required this.onTextDirectionChanged,
  });

  final SqlServerConnectionService service;
  final _StudioSidebarSection section;
  final bool isConnected;
  final bool isActive;
  final int databaseChangeRequestId;
  final ValueChanged<String> onDatabaseChanged;
  final bool showObjectSidebar;
  final GlobalKey<DatabaseExplorerPageState> databaseExplorerKey;
  final ValueNotifier<int> databaseExplorerPropertiesRevision;
  final bool tabsOnRight;
  final bool textBottomToTop;
  final SqlStudioRepository repository;
  final _StudioSqlDocument activeDocument;
  final ValueListenable<int> historyRevision;
  final ValueChanged<SqlStudioDocument> onOpenDocument;
  final Future<void> Function(int id, String title) onRenameDocument;
  final Future<void> Function(int id, int? folderId) onMoveDocument;
  final Future<void> Function(String sql, String title) onOpenSql;
  final Future<void> Function(int? folderId) onCreateQuery;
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
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!tabsOnRight) navigation,
        if (showObjectSidebar)
          Expanded(
            child: _StudioObjectSidebar(
              key: ValueKey(section),
              databaseExplorerKey: databaseExplorerKey,
              databaseExplorerPropertiesRevision:
                  databaseExplorerPropertiesRevision,
              section: section,
              isConnected: isConnected,
              isActive: isActive,
              databaseChangeRequestId: databaseChangeRequestId,
              onDatabaseChanged: onDatabaseChanged,
              service: service,
              repository: repository,
              activeDocument: activeDocument,
              historyRevision: historyRevision,
              onOpenDocument: onOpenDocument,
              onRenameDocument: onRenameDocument,
              onMoveDocument: onMoveDocument,
              onOpenSql: onOpenSql,
              onCreateQuery: onCreateQuery,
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
              constraints: const BoxConstraints.tightFor(width: 32, height: 32),
              padding: EdgeInsets.zero,
              onPressed: () => onTabsSideChanged(!tabsOnRight),
              icon: Icon(
                  tabsOnRight
                      ? Icons.align_horizontal_left
                      : Icons.align_horizontal_right,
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
              constraints: const BoxConstraints.tightFor(width: 32, height: 32),
              padding: EdgeInsets.zero,
              onPressed: () => onTextDirectionChanged(!textBottomToTop),
              icon: Icon(
                  textBottomToTop
                      ? Icons.rotate_90_degrees_ccw
                      : Icons.rotate_90_degrees_cw,
                  size: 15,
                ),
            ),
          ),
          Divider(height: 1, color: scheme.outlineVariant),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                const sections = _StudioSidebarSection.values;
                final tabLength = (constraints.maxHeight / sections.length - 2)
                    .clamp(16.0, 148.0)
                    .toDouble();
                final iconsOnly = tabLength < 48;
                final compactLabels = tabLength < 76;
                return Column(
                  children: [
                    for (final item in sections)
                      _StudioSectionTab(
                        section: item,
                        selected: item == section,
                        textBottomToTop: textBottomToTop,
                        tabLength: tabLength,
                        iconsOnly: iconsOnly,
                        compactLabels: compactLabels,
                        onTap: () => onSectionChanged(item),
                      ),
                  ],
                );
              },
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
    required this.tabLength,
    required this.iconsOnly,
    required this.compactLabels,
    required this.onTap,
  });

  final _StudioSidebarSection section;
  final bool selected;
  final bool textBottomToTop;
  final double tabLength;
  final bool iconsOnly;
  final bool compactLabels;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Tooltip(
        message: section.title,
        waitDuration: const Duration(milliseconds: 350),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(4),
            child: Container(
              width: 32,
              height: tabLength,
              decoration: BoxDecoration(
                color:
                    selected ? scheme.surfaceContainerHigh : Colors.transparent,
                border: Border.all(
                  color: selected ? scheme.outline : scheme.outlineVariant,
                  width: selected ? 1 : 0.7,
                ),
                borderRadius: BorderRadius.circular(4),
              ),
              child: iconsOnly
                  ? Center(
                      child: Icon(
                        section.icon,
                        size: 16,
                        color:
                            selected ? scheme.primary : scheme.onSurfaceVariant,
                      ),
                    )
                  : RotatedBox(
                      quarterTurns: textBottomToTop ? 3 : 1,
                      child: SizedBox(
                        width: tabLength,
                        height: 32,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              section.icon,
                              size: compactLabels ? 12 : 14,
                              color: selected
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant,
                            ),
                            if (!compactLabels) ...[
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  section.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  softWrap: false,
                                  style: TextStyle(
                                    fontSize: 10,
                                    letterSpacing: 0.05,
                                    fontWeight: selected
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: selected
                                        ? scheme.onSurface
                                        : scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StudioObjectSidebar extends StatefulWidget {
  const _StudioObjectSidebar({
    required this.section,
    required this.isConnected,
    required this.isActive,
    required this.databaseChangeRequestId,
    required this.onDatabaseChanged,
    required this.service,
    required this.repository,
    required this.activeDocument,
    required this.historyRevision,
    required this.onOpenDocument,
    required this.onRenameDocument,
    required this.onMoveDocument,
    required this.onOpenSql,
    required this.onCreateQuery,
    required this.databaseExplorerKey,
    required this.databaseExplorerPropertiesRevision,
    super.key,
  });

  final GlobalKey<DatabaseExplorerPageState> databaseExplorerKey;
  final ValueNotifier<int> databaseExplorerPropertiesRevision;
  final _StudioSidebarSection section;
  final bool isConnected;
  final bool isActive;
  final int databaseChangeRequestId;
  final ValueChanged<String> onDatabaseChanged;
  final SqlServerConnectionService service;
  final SqlStudioRepository repository;
  final _StudioSqlDocument activeDocument;
  final ValueListenable<int> historyRevision;
  final ValueChanged<SqlStudioDocument> onOpenDocument;
  final Future<void> Function(int id, String title) onRenameDocument;
  final Future<void> Function(int id, int? folderId) onMoveDocument;
  final Future<void> Function(String sql, String title) onOpenSql;
  final Future<void> Function(int? folderId) onCreateQuery;

  @override
  State<_StudioObjectSidebar> createState() => _StudioObjectSidebarState();
}

class _StudioObjectSidebarState extends State<_StudioObjectSidebar> {
  List<SqlStudioDocument> _documents = [];
  List<SqlStudioDocument> _recentDocuments = [];
  List<Map<String, dynamic>> _folders = [];
  List<Map<String, dynamic>> _favorites = [];
  List<Map<String, dynamic>> _history = [];
  final Set<int> _expandedFolders = {};
  bool _loading = true;
  String? _loadError;
  String _search = '';
  final TextEditingController _searchController = TextEditingController();
  String _queryView = 'all';
  String _historyView = 'all';
  Timer? _searchDebounce;
  int _reloadGeneration = 0;

  @override
  void initState() {
    super.initState();
    widget.historyRevision.addListener(_handleHistoryRevisionChanged);
    if (widget.section == _StudioSidebarSection.queries ||
        widget.section == _StudioSidebarSection.history) {
      _reload();
    }
  }

  void _handleHistoryRevisionChanged() {
    if (mounted && widget.section == _StudioSidebarSection.history) {
      _reloadHistory();
    }
  }

  @override
  void didUpdateWidget(covariant _StudioObjectSidebar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.historyRevision != widget.historyRevision) {
      oldWidget.historyRevision.removeListener(_handleHistoryRevisionChanged);
      widget.historyRevision.addListener(_handleHistoryRevisionChanged);
    }
    if ((widget.section == _StudioSidebarSection.queries ||
            widget.section == _StudioSidebarSection.history) &&
        (oldWidget.section != widget.section ||
            oldWidget.activeDocument.id != widget.activeDocument.id ||
            oldWidget.activeDocument.title != widget.activeDocument.title)) {
      _reload();
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    _reloadGeneration++;
    widget.historyRevision.removeListener(_handleHistoryRevisionChanged);
    super.dispose();
  }

  Future<void> _reloadHistory() async {
    try {
      final history = await widget.repository.loadQueryHistory(
        limit: 200,
        success: _historyView == 'errors' ? false : null,
        since: _historyView == 'today'
            ? DateTime(
                DateTime.now().year,
                DateTime.now().month,
                DateTime.now().day,
              ).millisecondsSinceEpoch
            : null,
      );
      if (!mounted || widget.section != _StudioSidebarSection.history) return;
      setState(() {
        _history = history;
        _loading = false;
        _loadError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadError = error.toString();
        _loading = false;
      });
    }
  }

  Future<void> _reload() async {
    if (widget.section == _StudioSidebarSection.history) {
      await _reloadHistory();
      return;
    }
    if (widget.section != _StudioSidebarSection.queries) return;
    final generation = ++_reloadGeneration;
    if (mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final results = await Future.wait([
        widget.repository.loadDocuments(search: _search),
        widget.repository.loadFolders(),
        widget.repository.loadFavorites(search: _search),
        widget.repository.loadRecentlyExecutedDocuments(search: _search),
      ]);
      if (!mounted || generation != _reloadGeneration) return;
      setState(() {
        _documents = results[0] as List<SqlStudioDocument>;
        _folders = results[1] as List<Map<String, dynamic>>;
        _favorites = results[2] as List<Map<String, dynamic>>;
        _recentDocuments = results[3] as List<SqlStudioDocument>;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || generation != _reloadGeneration) return;
      setState(() {
        _loadError = error.toString();
        _loading = false;
      });
    }
  }

  int? _intValue(Map<String, dynamic> row, String key) {
    final value = row[key];
    return value is num ? value.toInt() : int.tryParse('$value');
  }

  String _stringValue(Map<String, dynamic> row, String key) =>
      row[key]?.toString() ?? '';

  int? _folderParent(Map<String, dynamic> folder) =>
      _intValue(folder, 'parent_id');

  List<Map<String, dynamic>> _childFolders(int? parentId) {
    return _folders
        .where((folder) => _folderParent(folder) == parentId)
        .toList();
  }

  bool _isFolderDescendant(int candidateId, int ancestorId) {
    var currentId = candidateId;
    final visited = <int>{};
    while (visited.add(currentId)) {
      final matches = _folders.where((f) => _intValue(f, 'id') == currentId);
      if (matches.isEmpty) return false;
      final parentId = _folderParent(matches.first);
      if (parentId == ancestorId) return true;
      if (parentId == null) return false;
      currentId = parentId;
    }
    return false;
  }

  List<SqlStudioDocument> _folderDocuments(int? folderId) {
    return _documents
        .where((document) => document.folderId == folderId)
        .toList();
  }

  SqlStudioDocument? _findDocument(int id) {
    for (final document in _documents) {
      if (document.id == id) return document;
    }
    return null;
  }

  Future<String?> _askText(
    String title,
    String label, {
    String initial = '',
  }) async {
    final controller = TextEditingController(text: initial);
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 100,
          decoration: InputDecoration(labelText: label),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    controller.dispose();
    return value == null || value.trim().isEmpty ? null : value.trim();
  }

  Future<void> _createFolder({int? parentId}) async {
    final name = await _askText(
      parentId == null ? 'Новая папка' : 'Новая подпапка',
      'Название папки',
    );
    if (name == null) return;
    await widget.repository.createFolder(name, parentId: parentId);
    if (parentId != null) _expandedFolders.add(parentId);
    await _reload();
  }

  Future<void> _renameFolder(Map<String, dynamic> folder) async {
    final id = _intValue(folder, 'id');
    if (id == null) return;
    final name = await _askText(
      'Переименовать папку',
      'Название',
      initial: _stringValue(folder, 'name'),
    );
    if (name == null) return;
    await widget.repository.renameFolder(id, name);
    await _reload();
  }

  Future<void> _renameDocument(SqlStudioDocument document) async {
    final title = await _askText(
      'Переименовать запрос',
      'Название',
      initial: document.title,
    );
    if (title == null) return;
    await widget.onRenameDocument(document.id, title);
    await _reload();
  }

  Future<void> _moveDocument(SqlStudioDocument document, int? folderId) async {
    if (document.folderId == folderId) return;
    await widget.onMoveDocument(document.id, folderId);
    await _reload();
  }

  bool _isFavorite(SqlStudioDocument document) {
    return _favorites.any(
      (favorite) =>
          _stringValue(favorite, 'title') == document.title &&
          _stringValue(favorite, 'sql_text') == document.sqlText,
    );
  }

  Future<void> _favoriteDocument(SqlStudioDocument document) async {
    await widget.repository.toggleFavorite(
      title: document.title,
      sqlText: document.sqlText,
      folderId: document.folderId,
    );
    await _reload();
  }

  Widget _searchMatchText(
    String value, {
    required double fontSize,
    int? maxLines,
  }) {
    final query = _search.trim();
    final theme = Theme.of(context);
    final baseStyle = TextStyle(
      fontSize: fontSize,
      color: theme.colorScheme.onSurface,
    );
    if (query.isEmpty) {
      return Text(
        value,
        style: baseStyle,
        maxLines: maxLines,
        overflow: maxLines == null ? TextOverflow.clip : TextOverflow.ellipsis,
      );
    }

    final lowerValue = value.toLowerCase();
    final lowerQuery = query.toLowerCase();
    final matchColor = theme.extension<AppThemeColors>()?.catalogSearchMatch ??
        theme.colorScheme.primary;
    final spans = <TextSpan>[];
    var offset = 0;
    while (offset < value.length) {
      final matchIndex = lowerValue.indexOf(lowerQuery, offset);
      if (matchIndex < 0) {
        spans.add(TextSpan(text: value.substring(offset)));
        break;
      }
      if (matchIndex > offset) {
        spans.add(TextSpan(text: value.substring(offset, matchIndex)));
      }
      spans.add(TextSpan(
        text: value.substring(matchIndex, matchIndex + query.length),
        style: TextStyle(
          fontSize: fontSize + 1.5,
          fontWeight: FontWeight.w800,
          color: matchColor,
        ),
      ),
      );
      offset = matchIndex + query.length;
    }

    return Text.rich(
      TextSpan(children: spans),
      style: baseStyle,
      maxLines: maxLines,
      overflow: maxLines == null ? TextOverflow.clip : TextOverflow.ellipsis,
    );
  }

  Widget _searchField() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      child: SizedBox(
        height: 36,
        child: TextField(
          controller: _searchController,
          onChanged: (value) {
            _search = value;
            setState(() {});
            _searchDebounce?.cancel();
            _searchDebounce = Timer(const Duration(milliseconds: 250), _reload);
          },
          decoration: InputDecoration(
            hintText: 'Поиск запросов...',
            prefixIcon: const Icon(Icons.search, size: 17),
            suffixIcon: _search.isNotEmpty
                ? IconButton(
                    tooltip: 'Очистить поиск',
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    padding: EdgeInsets.zero,
                    onPressed: () {
                      _searchController.clear();
                      _searchDebounce?.cancel();
                      setState(() => _search = '');
                      _reload();
                    },
                    icon: const Icon(Icons.close),
                  )
                : null,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(vertical: 8),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(7)),
          ),
          style: const TextStyle(fontSize: 12),
        ),
      ),
    );
  }

  Widget _filterTile(
    String title,
    IconData icon,
    bool selected,
    VoidCallback onTap,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      child: ListTile(
        dense: true,
        visualDensity: const VisualDensity(vertical: -2),
        selected: selected,
        selectedTileColor: scheme.secondaryContainer.withValues(alpha: 0.45),
        leading: Icon(icon, size: 17),
        title: Text(
          title,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
          ),
        ),
        onTap: onTap,
      ),
    );
  }

  Future<void> _showDocumentContextMenu(SqlStudioDocument document, Offset position) async {
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(position.dx, position.dy, position.dx, position.dy),
      items: [
        const PopupMenuItem(value: 'rename', child: Text('Переименовать запрос')),
        const PopupMenuItem(value: 'duplicate', child: Text('Дублировать запрос')),
        const PopupMenuDivider(),
        const PopupMenuItem(value: 'move_root', child: Text('Переместить в корень')),
        for (final folder in _folders)
          PopupMenuItem(value: 'move:${_intValue(folder, 'id')}', child: Text('Переместить в: ${_stringValue(folder, 'name')}')),
      ],
    );
    if (!mounted || action == null) return;
    if (action == 'rename') await _renameDocument(document);
    if (action == 'duplicate') {
      final duplicate = await widget.repository.duplicateDocument(document.id);
      if (duplicate != null) widget.onOpenDocument(duplicate);
      await _reload();
    }
    if (action == 'move_root') await _moveDocument(document, null);
    if (action.startsWith('move:')) {
      final folderId = int.tryParse(action.substring(5));
      if (folderId != null) await _moveDocument(document, folderId);
    }
  }

  Future<void> _showFolderContextMenu(Map<String, dynamic> folder, Offset position) async {
    final id = _intValue(folder, 'id');
    if (id == null) return;
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(position.dx, position.dy, position.dx, position.dy),
      items: [
        const PopupMenuItem(value: 'new_query', child: Text('Создать новый запрос')),
        const PopupMenuItem(value: 'new_child', child: Text('Создать каталог')),
        const PopupMenuItem(value: 'rename', child: Text('Переименовать каталог')),
        const PopupMenuDivider(),
        const PopupMenuItem(value: 'move_root', child: Text('Переместить в корень')),
        for (final destination in _folders)
          if (_intValue(destination, 'id') != id && !_isFolderDescendant(_intValue(destination, 'id')!, id))
            PopupMenuItem(value: 'move_folder:${_intValue(destination, 'id')}', child: Text('Переместить в: ${_stringValue(destination, 'name')}')),
      ],
    );
    if (!mounted || action == null) return;
    if (action == 'new_query') {
      await widget.onCreateQuery(id);
      _expandedFolders.add(id);
      await _reload();
    }
    if (action == 'new_child') await _createFolder(parentId: id);
    if (action == 'rename') await _renameFolder(folder);
    if (action == 'move_root') {
      await widget.repository.moveFolder(id, null);
      await _reload();
    }
    if (action.startsWith('move_folder:')) {
      final parentId = int.tryParse(action.substring(12));
      if (parentId != null) {
        await widget.repository.moveFolder(id, parentId);
        await _reload();
      }
    }
  }

  Widget _documentTile(SqlStudioDocument document, {int depth = 0}) {
    return Padding(
      padding: EdgeInsets.only(left: 14.0 + depth * 18.0),
      child: Draggable<int>(
        data: document.id,
        feedback: Material(
          elevation: 5,
          borderRadius: BorderRadius.circular(6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240),
            child: ListTile(
              dense: true,
              leading: const Icon(Icons.code, size: 17),
              title: Text(
                document.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ),
        childWhenDragging: Opacity(
          opacity: 0.35,
          child: _documentTileContent(document),
        ),
        child: _documentTileContent(document),
      ),
    );
  }

  Widget _documentTileContent(SqlStudioDocument document) {
    return GestureDetector(
      onSecondaryTapDown: (details) => _showDocumentContextMenu(document, details.globalPosition),
      child: ListTile(
      dense: true,
      visualDensity: const VisualDensity(vertical: -2),
      leading: const Icon(Icons.code, size: 17),
      title: _searchMatchText(
        document.title,
        fontSize: 12,
        maxLines: 1,
      ),
      subtitle: _searchMatchText(
        document.sqlText.replaceAll(RegExp(r'\s+'), ' '),
        fontSize: 10,
        maxLines: 1,
      ),
      onTap: () => widget.onOpenDocument(document),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: _isFavorite(document)
                ? 'Убрать из избранного'
                : 'Добавить в избранное',
            visualDensity: VisualDensity.compact,
            iconSize: 17,
            onPressed: () => _favoriteDocument(document),
            icon: Icon(_isFavorite(document) ? Icons.star : Icons.star_border),
          ),
          PopupMenuButton<String>(
            padding: EdgeInsets.zero,
            iconSize: 16,
            tooltip: 'Действия с запросом',
            onSelected: (action) async {
              if (action == 'rename') await _renameDocument(document);
              if (action == 'duplicate') {
                final duplicate = await widget.repository.duplicateDocument(document.id);
                if (duplicate != null) widget.onOpenDocument(duplicate);
                await _reload();
              }
              if (action == 'favorite') await _favoriteDocument(document);
              if (action == 'unfiled') await _moveDocument(document, null);
              if (action.startsWith('move:')) {
                final folderId = int.tryParse(action.substring(5));
                if (folderId != null) await _moveDocument(document, folderId);
              }
            },
            itemBuilder: (context) => [
              const PopupMenuItem(
                value: 'rename',
                child: Text('Переименовать запрос'),
              ),
              const PopupMenuItem(
                value: 'duplicate',
                child: Text('Дублировать запрос'),
              ),
              PopupMenuItem(
                value: 'favorite',
                child: Text(
                  _isFavorite(document)
                      ? 'Убрать из избранного'
                      : 'Добавить в избранное',
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'unfiled',
                child: Text('Переместить в корень'),
              ),
              for (final folder in _folders)
                PopupMenuItem(
                  value: 'move:${_intValue(folder, 'id')}',
                  child: Text('В папку: ${_stringValue(folder, 'name')}'),
                ),
            ],
          ),
        ],
      ),
      ),
    );
  }

  Widget _folderNode(Map<String, dynamic> folder, {int depth = 0}) {
    final id = _intValue(folder, 'id');
    if (id == null) return const SizedBox.shrink();
    final expanded = _expandedFolders.contains(id);
    final children = _childFolders(id);
    final documents = _folderDocuments(id);
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DragTarget<int>(
          onAcceptWithDetails: (details) {
            final document = _findDocument(details.data);
            if (document != null) _moveDocument(document, id);
          },
          builder: (context, candidates, rejected) => GestureDetector(
            onSecondaryTapDown: (details) => _showFolderContextMenu(folder, details.globalPosition),
            child: Container(
            margin: EdgeInsets.only(left: 8.0 + depth * 16.0, right: 6, top: 1),
            decoration: BoxDecoration(
              color: candidates.isNotEmpty
                  ? scheme.primaryContainer.withValues(alpha: 0.65)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(5),
            ),
            child: Row(
              children: [
                IconButton(
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints.tightFor(width: 28, height: 30),
                  padding: EdgeInsets.zero,
                  onPressed: () => setState(() {
                    if (expanded) {
                      _expandedFolders.remove(id);
                    } else {
                      _expandedFolders.add(id);
                    }
                  }),
                  icon: Icon(
                    expanded
                        ? Icons.keyboard_arrow_down
                        : Icons.keyboard_arrow_right,
                    size: 17,
                  ),
                ),
                Icon(Icons.folder_outlined, size: 17, color: scheme.primary),
                const SizedBox(width: 7),
                Expanded(
                  child: InkWell(
                    onTap: () => setState(() {
                      if (expanded) {
                        _expandedFolders.remove(id);
                      } else {
                        _expandedFolders.add(id);
                      }
                    }),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        _stringValue(folder, 'name'),
                        style: const TextStyle(fontSize: 12),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Действия с папкой',
                  padding: EdgeInsets.zero,
                  iconSize: 16,
                  onSelected: (action) async {
                    if (action == 'new_query') {
                      await widget.onCreateQuery(id);
                      _expandedFolders.add(id);
                      await _reload();
                    }
                    if (action == 'new_child') {
                      await _createFolder(parentId: id);
                    }
                    if (action == 'rename') {
                      await _renameFolder(folder);
                    }
                    if (action == 'move_root') {
                      await widget.repository.moveFolder(id, null);
                      await _reload();
                    }
                    if (action.startsWith('move_folder:')) {
                      final parentId = int.tryParse(action.substring(12));
                      if (parentId != null) {
                        await widget.repository.moveFolder(id, parentId);
                        await _reload();
                      }
                    }
                  },
                  itemBuilder: (context) => [
                    const PopupMenuItem(
                      value: 'new_query',
                      child: Text('Создать новый запрос'),
                    ),
                    const PopupMenuItem(
                      value: 'new_child',
                      child: Text('Создать каталог'),
                    ),
                    const PopupMenuItem(
                      value: 'rename',
                      child: Text('Переименовать каталог'),
                    ),
                    const PopupMenuDivider(),
                    const PopupMenuItem(
                      value: 'move_root',
                      child: Text('Переместить в корень'),
                    ),
                    for (final destination in _folders)
                      if (_intValue(destination, 'id') != id &&
                          !_isFolderDescendant(_intValue(destination, 'id')!, id))
                        PopupMenuItem(
                          value: 'move_folder:${_intValue(destination, 'id')}',
                          child: Text('Переместить в: ${_stringValue(destination, 'name')}'),
                        ),
                  ],
                ),
              ],
            ),
            ),
          ),
        ),
        if (expanded) ...[
          for (final child in children) _folderNode(child, depth: depth + 1),
          for (final document in documents)
            _documentTile(document, depth: depth + 1),
          if (children.isEmpty && documents.isEmpty)
            Padding(
              padding:
                  EdgeInsets.only(left: 56.0 + depth * 16.0, top: 3, bottom: 5),
              child: Text(
                'Папка пуста',
                style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant),
              ),
            ),
        ],
      ],
    );
  }

  Widget _allQueriesTree() {
    final rootFolders = _childFolders(null);
    final rootDocuments = _folderDocuments(null);
    if (_folders.isEmpty && _documents.isEmpty) {
      return _emptyState('Библиотека пуста. Создайте первый SQL-запрос.');
    }
    return DragTarget<int>(
      onAcceptWithDetails: (details) {
        final document = _findDocument(details.data);
        if (document != null) _moveDocument(document, null);
      },
      builder: (context, candidates, rejected) => Container(
        color: candidates.isNotEmpty
            ? Theme.of(context)
                .colorScheme
                .primaryContainer
                .withValues(alpha: 0.2)
            : Colors.transparent,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final folder in rootFolders) _folderNode(folder),
            for (final document in rootDocuments) _documentTile(document),
            if (rootFolders.isEmpty && rootDocuments.isEmpty)
              _emptyState(
                'Нет запросов в корне. Перетащите запрос сюда или создайте папку.',
              ),
          ],
        ),
      ),
    );
  }

  Widget _favoritesList() {
    if (_favorites.isEmpty) return _emptyState('Избранных запросов пока нет.');
    return Column(
      children: [
        for (final favorite in _favorites)
          ListTile(
            dense: true,
            leading: const Icon(Icons.star, size: 17),
            title: _searchMatchText(
              _stringValue(favorite, 'title'),
              fontSize: 12,
              maxLines: 1,
            ),
            subtitle: _searchMatchText(
              _stringValue(favorite, 'sql_text')
                  .replaceAll(RegExp(r'\s+'), ' '),
              fontSize: 10,
              maxLines: 1,
            ),
            onTap: () => widget.onOpenSql(
              _stringValue(favorite, 'sql_text'),
              _stringValue(favorite, 'title'),
            ),
            trailing: IconButton(
              tooltip: 'Убрать из избранного',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.star_border, size: 17),
              onPressed: () async {
                await widget.repository.toggleFavorite(
                  title: _stringValue(favorite, 'title'),
                  sqlText: _stringValue(favorite, 'sql_text'),
                );
                await _reload();
              },
            ),
          ),
      ],
    );
  }

  Widget _historyList() {
    return Column(
      children: [
        _filterTile('Все запуски', Icons.history, _historyView == 'all', () {
          setState(() => _historyView = 'all');
          _reload();
        }),
        _filterTile('Сегодня', Icons.today_outlined, _historyView == 'today',
            () {
          setState(() => _historyView = 'today');
          _reload();
        }),
        _filterTile('Ошибки', Icons.error_outline, _historyView == 'errors',
            () {
          setState(() => _historyView = 'errors');
          _reload();
        }),
        const Divider(height: 1),
        if (_history.isEmpty)
          _emptyState('Для выбранного фильтра записей нет.')
        else
          for (final item in _history)
            ListTile(
              dense: true,
              leading: Icon(
                _intValue(item, 'success') == 1
                    ? Icons.check_circle_outline
                    : Icons.error_outline,
                size: 17,
                color: _intValue(item, 'success') == 1
                    ? Colors.green
                    : Theme.of(context).colorScheme.error,
              ),
              title: Text(
                _stringValue(item, 'title'),
                style: const TextStyle(fontSize: 12),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${_stringValue(item, 'database_name')} · ${DateTime.fromMillisecondsSinceEpoch(_intValue(item, 'started_at') ?? 0).toLocal()} · ${_intValue(item, 'duration_ms') ?? 0} мс · ${_intValue(item, 'row_count') ?? 0} строк\n${_stringValue(item, 'sql_text').replaceAll(RegExp(r'\s+'), ' ')}${_stringValue(item, 'error_text').isEmpty ? '' : '\nОшибка: ${_stringValue(item, 'error_text')}'}',
                style: const TextStyle(fontSize: 10),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => widget.onOpenSql(
                _stringValue(item, 'sql_text'),
                _stringValue(item, 'title'),
              ),
            ),
      ],
    );
  }

  static Widget _emptyState(String text) => Padding(
        padding: const EdgeInsets.all(18),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 12),
        ),
      );

  @override
  Widget build(BuildContext context) {
    if (widget.section == _StudioSidebarSection.database) {
      return DatabaseExplorerPage(
        key: widget.databaseExplorerKey,
        onPropertiesChanged: () =>
            widget.databaseExplorerPropertiesRevision.value++,
        service: widget.service,
        isConnected: widget.isConnected,
        isActive: widget.isActive,
        databaseChangeRequestId: widget.databaseChangeRequestId,
        onDatabaseChanged: widget.onDatabaseChanged,
        onOpenQuery: (sql) =>
            unawaited(widget.onOpenSql(sql, 'Запрос из обозревателя')),
      );
    }
    if (widget.section == _StudioSidebarSection.views) {
      return SqlViewsCatalog(
        repository: widget.repository,
        service: widget.service,
        isConnected: widget.isConnected,
        onOpenSql: (sql) => widget.onOpenSql(sql, 'Представление'),
      );
    }
    final title = widget.section.title;
    final isQueries = widget.section == _StudioSidebarSection.queries;
    return Container(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (isQueries) ...[
                  IconButton(
                    tooltip: 'Создать папку',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _createFolder(),
                    icon:
                        const Icon(Icons.create_new_folder_outlined, size: 17),
                  ),
                ],
                IconButton(
                  tooltip: 'Обновить',
                  visualDensity: VisualDensity.compact,
                  onPressed: _reload,
                  icon: const Icon(Icons.refresh, size: 17),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          if (isQueries) ...[
            _searchField(),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Column(
                children: [
                  _filterTile('Все запросы', Icons.code, _queryView == 'all',
                      () {
                    setState(() => _queryView = 'all');
                    _reload();
                  }),
                  _filterTile('Недавно изменённые', Icons.schedule,
                      _queryView == 'recent', () {
                    setState(() => _queryView = 'recent');
                    _reload();
                  }),
                  _filterTile('Избранное', Icons.star_outline,
                      _queryView == 'favorites', () {
                    setState(() => _queryView = 'favorites');
                    _reload();
                  }),
                ],
              ),
            ),
            const Divider(height: 1),
          ],
          if (_loading)
            const Expanded(
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else if (_loadError != null)
            Expanded(
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: SelectableText(
                    _loadError!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontSize: 11,
                    ),
                  ),
                ),
              ),
            )
          else
            Expanded(
              child: Material(
                color: Theme.of(context).colorScheme.surface,
                child: ListView(
                  padding: const EdgeInsets.only(bottom: 12),
                  children: [
                    if (isQueries) ...[
                      if (_queryView == 'all')
                        _allQueriesTree()
                      else if (_queryView == 'recent') ...[
                        if (_recentDocuments.isEmpty)
                          _emptyState('Запросы ещё не выполнялись.')
                        else
                          for (final document in _recentDocuments)
                            _documentTile(document),
                      ] else
                        _favoritesList(),
                    ] else if (widget.section ==
                        _StudioSidebarSection.history) ...[
                      _historyList(),
                    ] else ...[
                      _emptyState('Конвейеры пока не реализованы.'),
                    ],
                  ],
                ),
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
    required this.databaseExplorerKey,
    required this.databaseExplorerPropertiesRevision,
  });

  final _StudioSidebarSection section;
  final bool isConnected;
  final GlobalKey<DatabaseExplorerPageState> databaseExplorerKey;
  final ValueListenable<int> databaseExplorerPropertiesRevision;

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
            child: section == _StudioSidebarSection.database
                ? ValueListenableBuilder<int>(
                    valueListenable: databaseExplorerPropertiesRevision,
                    builder: (context, revision, _) {
                      final explorer = databaseExplorerKey.currentState;
                      return explorer?.buildPropertiesContent(context) ??
                          const Center(
                            child: Text('Выберите объект в каталоге.'),
                          );
                    },
                  )
                : ListView(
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
).firstMatch(panelId);
    final keepId = match == null ? null : int.tryParse(match.group(1)!);
    if (keepId == null ||
        !_documents.any((document) => document.id == keepId)) {
      return;
    }

    final closingIds = _documents
        .where((document) => document.id != keepId)
        .map((document) => document.id)
        .toList();
    for (final id in closingIds) {
      await _flushDocument(id);
    }
    if (!mounted) return;

    setState(() {
      _documents.removeWhere((document) => document.id != keepId);
      for (final id in closingIds) {
        _documentResultsPlacements.remove(id);
      }
      var root = _dockLayout.root;
      for (final id in closingIds) {
        root = _removeDockPanel(root, _editorPanelId(id)) ?? root;
      }
      _activeDocumentId = keepId;
      _dockLayout = DockLayout(
        _activateDockPanel(root, _editorPanelId(keepId)),
        autoHiddenPanels: _dockLayout.autoHiddenPanels,
      );
    });
    await _persistSession();
    await _persistWorkspacePreferences();
  }

  Future<void> _closeDocument(_StudioSqlDocument document) async {
    if (_isBusy || _documents.length == 1) return;
    await _flushDocument(document.id);
    if (!mounted) return;
    setState(() {
      final index = _documents.indexWhere((item) => item.id == document.id);
      _documents.removeWhere((item) => item.id == document.id);
      _documentResultsPlacements.remove(document.id);
      final root =
          _removeDockPanel(_dockLayout.root, _editorPanelId(document.id));
      if (root != null) {
        _dockLayout =
            DockLayout(root, autoHiddenPanels: _dockLayout.autoHiddenPanels);
      }
      if (_activeDocumentId == document.id) {
        final nextIndex = (index - 1).clamp(0, _documents.length - 1).toInt();
        _activeDocumentId = _documents[nextIndex].id;
        _dockLayout = DockLayout(
          _activateDockPanel(
            _dockLayout.root,
            _editorPanelId(_activeDocumentId),
          ),
          autoHiddenPanels: _dockLayout.autoHiddenPanels,
        );
      }
    });
    await _persistSession();
    await _persistWorkspacePreferences();
  }

  @override
  void didUpdateWidget(covariant SqlStudioWorkspacePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isActive && widget.isActive) {
      _startWorkspaceRestore();
    }
    if (oldWidget.service != widget.service) {
      oldWidget.service.busyListenable
          .removeListener(_handleServiceBusyChanged);
      widget.service.busyListenable.addListener(_handleServiceBusyChanged);
    }
    if (oldWidget.isConnected != widget.isConnected) {
      _refreshFloatingPanelSnapshot();
    }
    if (widget.queryRequestId != oldWidget.queryRequestId &&
        widget.initialQuery != null) {
      _queueQueryRequest(widget.queryRequestId, widget.initialQuery!);
      unawaited(_processPendingQueryRequests());
    }
  }

  @override
  void dispose() {
    widget.service.busyListenable.removeListener(_handleServiceBusyChanged);
    for (final controller in _floatingWindowControllers.values) {
      unawaited(_closeFloatingPanelWindow(controller));
    }
    _saveDebounce?.cancel();
    _preferencesDebounce?.cancel();
    _historyRevision.dispose();
    _databaseExplorerPropertiesRevision.dispose();
    unawaited(_flushPendingSaves());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isRestoring) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_storageError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.storage_outlined, size: 36),
              const SizedBox(height: 12),
              const Text('Не удалось открыть локальное хранилище SQL Studio.'),
              const SizedBox(height: 8),
              SelectableText(_storageError!),
            ],
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final showObjectSidebar = constraints.maxWidth >= 920;

        final titles = <String, String>{
          'queryLibrary': 'Библиотека и разделы',
          'properties': 'Свойства',
          for (final document in _documents)
            _editorPanelId(document.id): document.title,
        };
        final panels = <String, DockPanelBuilder>{
          'queryLibrary': (context) => _StudioSectionPanel(
                service: widget.service,
                section: _section,
                isConnected: widget.isConnected,
                isActive: widget.isActive &&
                    _section == _StudioSidebarSection.database,
                databaseChangeRequestId: widget.databaseChangeRequestId,
                onDatabaseChanged: widget.onDatabaseChanged,
                showObjectSidebar: showObjectSidebar,
                databaseExplorerKey: _databaseExplorerKey,
                databaseExplorerPropertiesRevision:
                    _databaseExplorerPropertiesRevision,
                tabsOnRight: _sectionTabsOnRight,
                textBottomToTop: _sectionTextBottomToTop,
                repository: _repository!,
                activeDocument:
                    _documents.firstWhere((d) => d.id == _activeDocumentId),
                historyRevision: _historyRevision,
                onOpenDocument: _openLibraryDocument,
                onRenameDocument: _renameLibraryDocument,
                onMoveDocument: _moveLibraryDocument,
                onOpenSql: (sql, title) => _addDocument(sql: sql, title: title),
                onCreateQuery: (folderId) => _addDocument(folderId: folderId),
                onSectionChanged: (section) {
                  setState(() => _section = section);
                  _refreshFloatingPanelSnapshot();
                  unawaited(_persistWorkspacePreferences());
                },
                onTabsSideChanged: (onRight) {
                  setState(() => _sectionTabsOnRight = onRight);
                  unawaited(_persistWorkspacePreferences());
                },
                onTextDirectionChanged: (bottomToTop) {
                  setState(() => _sectionTextBottomToTop = bottomToTop);
                  unawaited(_persistWorkspacePreferences());
                },
              ),
          'properties': (context) => _StudioPropertiesPanel(
                section: _section,
                isConnected: widget.isConnected,
                databaseExplorerKey: _databaseExplorerKey,
                databaseExplorerPropertiesRevision:
                    _databaseExplorerPropertiesRevision,
              ),
          for (final document in _documents)
            _editorPanelId(document.id): (context) => SqlStudioPage(
                  key: ValueKey(document.id),
                  service: widget.service,
                  isConnected: widget.isConnected,
                  wrapResultText: widget.wrapResultText,
                  initialQuery: document.initialQuery,
                  documentTitle: document.title,
                  queryRequestId: document.queryRequestId,
                  databaseChangeRequestId: widget.databaseChangeRequestId,
                  initialCursorOffset: document.cursorOffset,
                  initialScrollOffset: document.scrollOffset,
                  onDocumentChanged: (edit) =>
                      _handleDocumentChanged(document.id, edit),
                  onQueryExecuted: (outcome) =>
                      _handleQueryExecuted(document.id, outcome),
                  onRenameDocument: () => _renameDocument(document),
                  onNewDocument: () => _addDocument(),
                  onDuplicateDocument: () => _duplicateDocument(document),
                  isFavorite: document.isFavorite,
                  onFavorite: () => _favoriteDocument(document.id),
                  onDatabaseChanged: widget.onDatabaseChanged,
                  resultsPlacement: _resultsPlacementFor(document.id),
                  onResultsPlacementChanged: (placement) {
                    setState(() {
                      _documentResultsPlacements[document.id] = placement;
                    });
                    _scheduleWorkspacePreferencesSave();
                  },
                  showResults: true,
                  isActive: widget.isActive && document.id == _activeDocumentId,
                  onBusyChanged: (busy) =>
                      _handleBusyChanged(document.id, busy),
                ),
        };

        return Column(
          children: [
            if (_documents.length >= widget.openQueryTabLimit)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.errorContainer,
                  border: Border.all(
                    color: Theme.of(context).colorScheme.error.withValues(alpha: 0.65),
                  ),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      color: Theme.of(context).colorScheme.error,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Открыто ${_documents.length} SQL-запросов. Большое количество вкладок может замедлять работу. Закройте неиспользуемые запросы.',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                          fontWeight: FontWeight.w600,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: DockingWorkspace(
                layout: _dockLayout,
          titles: titles,
          onPanelSelected: (panelId) {
            final match = RegExp(r'^sqlEditor:(\d+)$').firstMatch(panelId);
            final id = match == null ? null : int.tryParse(match.group(1)!);
            if (id == null || !_documents.any((item) => item.id == id)) return;
            if (_activeDocumentId != id) {
              setState(() => _activeDocumentId = id);
              _refreshFloatingPanelSnapshot();
              unawaited(_flushPendingSaves());
              unawaited(_persistSession());
            }
          },
          onFloatPanel: _floatDockPanel,
          onClosePanel: _documents.length > 1 && !_isBusy
              ? (panelId) {
                  final match =
                      RegExp(r'^sqlEditor:([0-9]+)$').firstMatch(panelId);
                  final id =
                      match == null ? null : int.tryParse(match.group(1)!);
                  if (id == null) return;
                  final matches = _documents.where((item) => item.id == id);
                  if (matches.isNotEmpty) {
                    unawaited(_closeDocument(matches.first));
                  }
                }
              : null,
          onNewSql: () => _addDocument(),
          onToggleProperties: () => _toggleDockPanel(
            'properties',
            !_dockLayout.panelIds.contains('properties'),
            DockSide.right,
          ),
          onToggleSections: () => _toggleDockPanel(
            'queryLibrary',
            !_dockLayout.panelIds.contains('queryLibrary'),
            DockSide.left,
          ),
          onLayoutChanged: (layout) {
            var effectiveLayout = layout;
            for (final floatingId in _floatingPanelLayouts.keys) {
              if (effectiveLayout.panelIds.contains(floatingId)) {
                final root = _removeDockPanel(effectiveLayout.root, floatingId);
                if (root != null) {
                  effectiveLayout = DockLayout(
                    root,
                    autoHiddenPanels: effectiveLayout.autoHiddenPanels,
                  );
                }
              }
            }
            effectiveLayout = _ensureDocumentPanels(effectiveLayout);
            setState(() {
              _dockLayout = effectiveLayout;
              _showLeftMenu = effectiveLayout.panelIds.contains('queryLibrary');
              _showProperties = effectiveLayout.panelIds.contains('properties');
            });
            _scheduleWorkspacePreferencesSave();
          },
                panels: panels,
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
    required this.service,
    required this.section,
    required this.isConnected,
    required this.isActive,
    required this.databaseChangeRequestId,
    required this.onDatabaseChanged,
    required this.showObjectSidebar,
    required this.databaseExplorerKey,
    required this.databaseExplorerPropertiesRevision,
    required this.tabsOnRight,
    required this.textBottomToTop,
    required this.repository,
    required this.activeDocument,
    required this.historyRevision,
    required this.onOpenDocument,
    required this.onRenameDocument,
    required this.onMoveDocument,
    required this.onOpenSql,
    required this.onCreateQuery,
    required this.onSectionChanged,
    required this.onTabsSideChanged,
    required this.onTextDirectionChanged,
  });

  final SqlServerConnectionService service;
  final _StudioSidebarSection section;
  final bool isConnected;
  final bool isActive;
  final int databaseChangeRequestId;
  final ValueChanged<String> onDatabaseChanged;
  final bool showObjectSidebar;
  final GlobalKey<DatabaseExplorerPageState> databaseExplorerKey;
  final ValueNotifier<int> databaseExplorerPropertiesRevision;
  final bool tabsOnRight;
  final bool textBottomToTop;
  final SqlStudioRepository repository;
  final _StudioSqlDocument activeDocument;
  final ValueListenable<int> historyRevision;
  final ValueChanged<SqlStudioDocument> onOpenDocument;
  final Future<void> Function(int id, String title) onRenameDocument;
  final Future<void> Function(int id, int? folderId) onMoveDocument;
  final Future<void> Function(String sql, String title) onOpenSql;
  final Future<void> Function(int? folderId) onCreateQuery;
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
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!tabsOnRight) navigation,
        if (showObjectSidebar)
          Expanded(
            child: _StudioObjectSidebar(
              key: ValueKey(section),
              databaseExplorerKey: databaseExplorerKey,
              databaseExplorerPropertiesRevision:
                  databaseExplorerPropertiesRevision,
              section: section,
              isConnected: isConnected,
              isActive: isActive,
              databaseChangeRequestId: databaseChangeRequestId,
              onDatabaseChanged: onDatabaseChanged,
              service: service,
              repository: repository,
              activeDocument: activeDocument,
              historyRevision: historyRevision,
              onOpenDocument: onOpenDocument,
              onRenameDocument: onRenameDocument,
              onMoveDocument: onMoveDocument,
              onOpenSql: onOpenSql,
              onCreateQuery: onCreateQuery,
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
              constraints: const BoxConstraints.tightFor(width: 32, height: 32),
              padding: EdgeInsets.zero,
              onPressed: () => onTabsSideChanged(!tabsOnRight),
              icon: Icon(
                  tabsOnRight
                      ? Icons.align_horizontal_left
                      : Icons.align_horizontal_right,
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
              constraints: const BoxConstraints.tightFor(width: 32, height: 32),
              padding: EdgeInsets.zero,
              onPressed: () => onTextDirectionChanged(!textBottomToTop),
              icon: Icon(
                  textBottomToTop
                      ? Icons.rotate_90_degrees_ccw
                      : Icons.rotate_90_degrees_cw,
                  size: 15,
                ),
            ),
          ),
          Divider(height: 1, color: scheme.outlineVariant),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                const sections = _StudioSidebarSection.values;
                final tabLength = (constraints.maxHeight / sections.length - 2)
                    .clamp(16.0, 148.0)
                    .toDouble();
                final iconsOnly = tabLength < 48;
                final compactLabels = tabLength < 76;
                return Column(
                  children: [
                    for (final item in sections)
                      _StudioSectionTab(
                        section: item,
                        selected: item == section,
                        textBottomToTop: textBottomToTop,
                        tabLength: tabLength,
                        iconsOnly: iconsOnly,
                        compactLabels: compactLabels,
                        onTap: () => onSectionChanged(item),
                      ),
                  ],
                );
              },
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
    required this.tabLength,
    required this.iconsOnly,
    required this.compactLabels,
    required this.onTap,
  });

  final _StudioSidebarSection section;
  final bool selected;
  final bool textBottomToTop;
  final double tabLength;
  final bool iconsOnly;
  final bool compactLabels;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Tooltip(
        message: section.title,
        waitDuration: const Duration(milliseconds: 350),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(4),
            child: Container(
              width: 32,
              height: tabLength,
              decoration: BoxDecoration(
                color:
                    selected ? scheme.surfaceContainerHigh : Colors.transparent,
                border: Border.all(
                  color: selected ? scheme.outline : scheme.outlineVariant,
                  width: selected ? 1 : 0.7,
                ),
                borderRadius: BorderRadius.circular(4),
              ),
              child: iconsOnly
                  ? Center(
                      child: Icon(
                        section.icon,
                        size: 16,
                        color:
                            selected ? scheme.primary : scheme.onSurfaceVariant,
                      ),
                    )
                  : RotatedBox(
                      quarterTurns: textBottomToTop ? 3 : 1,
                      child: SizedBox(
                        width: tabLength,
                        height: 32,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              section.icon,
                              size: compactLabels ? 12 : 14,
                              color: selected
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant,
                            ),
                            if (!compactLabels) ...[
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  section.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  softWrap: false,
                                  style: TextStyle(
                                    fontSize: 10,
                                    letterSpacing: 0.05,
                                    fontWeight: selected
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: selected
                                        ? scheme.onSurface
                                        : scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StudioObjectSidebar extends StatefulWidget {
  const _StudioObjectSidebar({
    required this.section,
    required this.isConnected,
    required this.isActive,
    required this.databaseChangeRequestId,
    required this.onDatabaseChanged,
    required this.service,
    required this.repository,
    required this.activeDocument,
    required this.historyRevision,
    required this.onOpenDocument,
    required this.onRenameDocument,
    required this.onMoveDocument,
    required this.onOpenSql,
    required this.onCreateQuery,
    required this.databaseExplorerKey,
    required this.databaseExplorerPropertiesRevision,
    super.key,
  });

  final GlobalKey<DatabaseExplorerPageState> databaseExplorerKey;
  final ValueNotifier<int> databaseExplorerPropertiesRevision;
  final _StudioSidebarSection section;
  final bool isConnected;
  final bool isActive;
  final int databaseChangeRequestId;
  final ValueChanged<String> onDatabaseChanged;
  final SqlServerConnectionService service;
  final SqlStudioRepository repository;
  final _StudioSqlDocument activeDocument;
  final ValueListenable<int> historyRevision;
  final ValueChanged<SqlStudioDocument> onOpenDocument;
  final Future<void> Function(int id, String title) onRenameDocument;
  final Future<void> Function(int id, int? folderId) onMoveDocument;
  final Future<void> Function(String sql, String title) onOpenSql;
  final Future<void> Function(int? folderId) onCreateQuery;

  @override
  State<_StudioObjectSidebar> createState() => _StudioObjectSidebarState();
}

class _StudioObjectSidebarState extends State<_StudioObjectSidebar> {
  List<SqlStudioDocument> _documents = [];
  List<SqlStudioDocument> _recentDocuments = [];
  List<Map<String, dynamic>> _folders = [];
  List<Map<String, dynamic>> _favorites = [];
  List<Map<String, dynamic>> _history = [];
  final Set<int> _expandedFolders = {};
  bool _loading = true;
  String? _loadError;
  String _search = '';
  final TextEditingController _searchController = TextEditingController();
  String _queryView = 'all';
  String _historyView = 'all';
  Timer? _searchDebounce;
  int _reloadGeneration = 0;

  @override
  void initState() {
    super.initState();
    widget.historyRevision.addListener(_handleHistoryRevisionChanged);
    if (widget.section == _StudioSidebarSection.queries ||
        widget.section == _StudioSidebarSection.history) {
      _reload();
    }
  }

  void _handleHistoryRevisionChanged() {
    if (mounted && widget.section == _StudioSidebarSection.history) {
      _reloadHistory();
    }
  }

  @override
  void didUpdateWidget(covariant _StudioObjectSidebar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.historyRevision != widget.historyRevision) {
      oldWidget.historyRevision.removeListener(_handleHistoryRevisionChanged);
      widget.historyRevision.addListener(_handleHistoryRevisionChanged);
    }
    if ((widget.section == _StudioSidebarSection.queries ||
            widget.section == _StudioSidebarSection.history) &&
        (oldWidget.section != widget.section ||
            oldWidget.activeDocument.id != widget.activeDocument.id ||
            oldWidget.activeDocument.title != widget.activeDocument.title)) {
      _reload();
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    _reloadGeneration++;
    widget.historyRevision.removeListener(_handleHistoryRevisionChanged);
    super.dispose();
  }

  Future<void> _reloadHistory() async {
    try {
      final history = await widget.repository.loadQueryHistory(
        limit: 200,
        success: _historyView == 'errors' ? false : null,
        since: _historyView == 'today'
            ? DateTime(
                DateTime.now().year,
                DateTime.now().month,
                DateTime.now().day,
              ).millisecondsSinceEpoch
            : null,
      );
      if (!mounted || widget.section != _StudioSidebarSection.history) return;
      setState(() {
        _history = history;
        _loading = false;
        _loadError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadError = error.toString();
        _loading = false;
      });
    }
  }

  Future<void> _reload() async {
    if (widget.section == _StudioSidebarSection.history) {
      await _reloadHistory();
      return;
    }
    if (widget.section != _StudioSidebarSection.queries) return;
    final generation = ++_reloadGeneration;
    if (mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final results = await Future.wait([
        widget.repository.loadDocuments(search: _search),
        widget.repository.loadFolders(),
        widget.repository.loadFavorites(search: _search),
        widget.repository.loadRecentlyExecutedDocuments(search: _search),
      ]);
      if (!mounted || generation != _reloadGeneration) return;
      setState(() {
        _documents = results[0] as List<SqlStudioDocument>;
        _folders = results[1] as List<Map<String, dynamic>>;
        _favorites = results[2] as List<Map<String, dynamic>>;
        _recentDocuments = results[3] as List<SqlStudioDocument>;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || generation != _reloadGeneration) return;
      setState(() {
        _loadError = error.toString();
        _loading = false;
      });
    }
  }

  int? _intValue(Map<String, dynamic> row, String key) {
    final value = row[key];
    return value is num ? value.toInt() : int.tryParse('$value');
  }

  String _stringValue(Map<String, dynamic> row, String key) =>
      row[key]?.toString() ?? '';

  int? _folderParent(Map<String, dynamic> folder) =>
      _intValue(folder, 'parent_id');

  List<Map<String, dynamic>> _childFolders(int? parentId) {
    return _folders
        .where((folder) => _folderParent(folder) == parentId)
        .toList();
  }

  bool _isFolderDescendant(int candidateId, int ancestorId) {
    var currentId = candidateId;
    final visited = <int>{};
    while (visited.add(currentId)) {
      final matches = _folders.where((f) => _intValue(f, 'id') == currentId);
      if (matches.isEmpty) return false;
      final parentId = _folderParent(matches.first);
      if (parentId == ancestorId) return true;
      if (parentId == null) return false;
      currentId = parentId;
    }
    return false;
  }

  List<SqlStudioDocument> _folderDocuments(int? folderId) {
    return _documents
        .where((document) => document.folderId == folderId)
        .toList();
  }

  SqlStudioDocument? _findDocument(int id) {
    for (final document in _documents) {
      if (document.id == id) return document;
    }
    return null;
  }

  Future<String?> _askText(
    String title,
    String label, {
    String initial = '',
  }) async {
    final controller = TextEditingController(text: initial);
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 100,
          decoration: InputDecoration(labelText: label),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    controller.dispose();
    return value == null || value.trim().isEmpty ? null : value.trim();
  }

  Future<void> _createFolder({int? parentId}) async {
    final name = await _askText(
      parentId == null ? 'Новая папка' : 'Новая подпапка',
      'Название папки',
    );
    if (name == null) return;
    await widget.repository.createFolder(name, parentId: parentId);
    if (parentId != null) _expandedFolders.add(parentId);
    await _reload();
  }

  Future<void> _renameFolder(Map<String, dynamic> folder) async {
    final id = _intValue(folder, 'id');
    if (id == null) return;
    final name = await _askText(
      'Переименовать папку',
      'Название',
      initial: _stringValue(folder, 'name'),
    );
    if (name == null) return;
    await widget.repository.renameFolder(id, name);
    await _reload();
  }

  Future<void> _renameDocument(SqlStudioDocument document) async {
    final title = await _askText(
      'Переименовать запрос',
      'Название',
      initial: document.title,
    );
    if (title == null) return;
    await widget.onRenameDocument(document.id, title);
    await _reload();
  }

  Future<void> _moveDocument(SqlStudioDocument document, int? folderId) async {
    if (document.folderId == folderId) return;
    await widget.onMoveDocument(document.id, folderId);
    await _reload();
  }

  bool _isFavorite(SqlStudioDocument document) {
    return _favorites.any(
      (favorite) =>
          _stringValue(favorite, 'title') == document.title &&
          _stringValue(favorite, 'sql_text') == document.sqlText,
    );
  }

  Future<void> _favoriteDocument(SqlStudioDocument document) async {
    await widget.repository.toggleFavorite(
      title: document.title,
      sqlText: document.sqlText,
      folderId: document.folderId,
    );
    await _reload();
  }

  Widget _searchMatchText(
    String value, {
    required double fontSize,
    int? maxLines,
  }) {
    final query = _search.trim();
    final theme = Theme.of(context);
    final baseStyle = TextStyle(
      fontSize: fontSize,
      color: theme.colorScheme.onSurface,
    );
    if (query.isEmpty) {
      return Text(
        value,
        style: baseStyle,
        maxLines: maxLines,
        overflow: maxLines == null ? TextOverflow.clip : TextOverflow.ellipsis,
      );
    }

    final lowerValue = value.toLowerCase();
    final lowerQuery = query.toLowerCase();
    final matchColor = theme.extension<AppThemeColors>()?.catalogSearchMatch ??
        theme.colorScheme.primary;
    final spans = <TextSpan>[];
    var offset = 0;
    while (offset < value.length) {
      final matchIndex = lowerValue.indexOf(lowerQuery, offset);
      if (matchIndex < 0) {
        spans.add(TextSpan(text: value.substring(offset)));
        break;
      }
      if (matchIndex > offset) {
        spans.add(TextSpan(text: value.substring(offset, matchIndex)));
      }
      spans.add(TextSpan(
        text: value.substring(matchIndex, matchIndex + query.length),
        style: TextStyle(
          fontSize: fontSize + 1.5,
          fontWeight: FontWeight.w800,
          color: matchColor,
        ),
      ),
      );
      offset = matchIndex + query.length;
    }

    return Text.rich(
      TextSpan(children: spans),
      style: baseStyle,
      maxLines: maxLines,
      overflow: maxLines == null ? TextOverflow.clip : TextOverflow.ellipsis,
    );
  }

  Widget _searchField() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      child: SizedBox(
        height: 36,
        child: TextField(
          controller: _searchController,
          onChanged: (value) {
            _search = value;
            setState(() {});
            _searchDebounce?.cancel();
            _searchDebounce = Timer(const Duration(milliseconds: 250), _reload);
          },
          decoration: InputDecoration(
            hintText: 'Поиск запросов...',
            prefixIcon: const Icon(Icons.search, size: 17),
            suffixIcon: _search.isNotEmpty
                ? IconButton(
                    tooltip: 'Очистить поиск',
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    padding: EdgeInsets.zero,
                    onPressed: () {
                      _searchController.clear();
                      _searchDebounce?.cancel();
                      setState(() => _search = '');
                      _reload();
                    },
                    icon: const Icon(Icons.close),
                  )
                : null,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(vertical: 8),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(7)),
          ),
          style: const TextStyle(fontSize: 12),
        ),
      ),
    );
  }

  Widget _filterTile(
    String title,
    IconData icon,
    bool selected,
    VoidCallback onTap,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      child: ListTile(
        dense: true,
        visualDensity: const VisualDensity(vertical: -2),
        selected: selected,
        selectedTileColor: scheme.secondaryContainer.withValues(alpha: 0.45),
        leading: Icon(icon, size: 17),
        title: Text(
          title,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
          ),
        ),
        onTap: onTap,
      ),
    );
  }

  Future<void> _showDocumentContextMenu(SqlStudioDocument document, Offset position) async {
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(position.dx, position.dy, position.dx, position.dy),
      items: [
        const PopupMenuItem(value: 'rename', child: Text('Переименовать запрос')),
        const PopupMenuItem(value: 'duplicate', child: Text('Дублировать запрос')),
        const PopupMenuDivider(),
        const PopupMenuItem(value: 'move_root', child: Text('Переместить в корень')),
        for (final folder in _folders)
          PopupMenuItem(value: 'move:${_intValue(folder, 'id')}', child: Text('Переместить в: ${_stringValue(folder, 'name')}')),
      ],
    );
    if (!mounted || action == null) return;
    if (action == 'rename') await _renameDocument(document);
    if (action == 'duplicate') {
      final duplicate = await widget.repository.duplicateDocument(document.id);
      if (duplicate != null) widget.onOpenDocument(duplicate);
      await _reload();
    }
    if (action == 'move_root') await _moveDocument(document, null);
    if (action.startsWith('move:')) {
      final folderId = int.tryParse(action.substring(5));
      if (folderId != null) await _moveDocument(document, folderId);
    }
  }

  Future<void> _showFolderContextMenu(Map<String, dynamic> folder, Offset position) async {
    final id = _intValue(folder, 'id');
    if (id == null) return;
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(position.dx, position.dy, position.dx, position.dy),
      items: [
        const PopupMenuItem(value: 'new_query', child: Text('Создать новый запрос')),
        const PopupMenuItem(value: 'new_child', child: Text('Создать каталог')),
        const PopupMenuItem(value: 'rename', child: Text('Переименовать каталог')),
        const PopupMenuDivider(),
        const PopupMenuItem(value: 'move_root', child: Text('Переместить в корень')),
        for (final destination in _folders)
          if (_intValue(destination, 'id') != id && !_isFolderDescendant(_intValue(destination, 'id')!, id))
            PopupMenuItem(value: 'move_folder:${_intValue(destination, 'id')}', child: Text('Переместить в: ${_stringValue(destination, 'name')}')),
      ],
    );
    if (!mounted || action == null) return;
    if (action == 'new_query') {
      await widget.onCreateQuery(id);
      _expandedFolders.add(id);
      await _reload();
    }
    if (action == 'new_child') await _createFolder(parentId: id);
    if (action == 'rename') await _renameFolder(folder);
    if (action == 'move_root') {
      await widget.repository.moveFolder(id, null);
      await _reload();
    }
    if (action.startsWith('move_folder:')) {
      final parentId = int.tryParse(action.substring(12));
      if (parentId != null) {
        await widget.repository.moveFolder(id, parentId);
        await _reload();
      }
    }
  }

  Widget _documentTile(SqlStudioDocument document, {int depth = 0}) {
    return Padding(
      padding: EdgeInsets.only(left: 14.0 + depth * 18.0),
      child: Draggable<int>(
        data: document.id,
        feedback: Material(
          elevation: 5,
          borderRadius: BorderRadius.circular(6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240),
            child: ListTile(
              dense: true,
              leading: const Icon(Icons.code, size: 17),
              title: Text(
                document.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ),
        childWhenDragging: Opacity(
          opacity: 0.35,
          child: _documentTileContent(document),
        ),
        child: _documentTileContent(document),
      ),
    );
  }

  Widget _documentTileContent(SqlStudioDocument document) {
    return GestureDetector(
      onSecondaryTapDown: (details) => _showDocumentContextMenu(document, details.globalPosition),
      child: ListTile(
      dense: true,
      visualDensity: const VisualDensity(vertical: -2),
      leading: const Icon(Icons.code, size: 17),
      title: _searchMatchText(
        document.title,
        fontSize: 12,
        maxLines: 1,
      ),
      subtitle: _searchMatchText(
        document.sqlText.replaceAll(RegExp(r'\s+'), ' '),
        fontSize: 10,
        maxLines: 1,
      ),
      onTap: () => widget.onOpenDocument(document),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: _isFavorite(document)
                ? 'Убрать из избранного'
                : 'Добавить в избранное',
            visualDensity: VisualDensity.compact,
            iconSize: 17,
            onPressed: () => _favoriteDocument(document),
            icon: Icon(_isFavorite(document) ? Icons.star : Icons.star_border),
          ),
          PopupMenuButton<String>(
            padding: EdgeInsets.zero,
            iconSize: 16,
            tooltip: 'Действия с запросом',
            onSelected: (action) async {
              if (action == 'rename') await _renameDocument(document);
              if (action == 'duplicate') {
                final duplicate = await widget.repository.duplicateDocument(document.id);
                if (duplicate != null) widget.onOpenDocument(duplicate);
                await _reload();
              }
              if (action == 'favorite') await _favoriteDocument(document);
              if (action == 'unfiled') await _moveDocument(document, null);
              if (action.startsWith('move:')) {
                final folderId = int.tryParse(action.substring(5));
                if (folderId != null) await _moveDocument(document, folderId);
              }
            },
            itemBuilder: (context) => [
              const PopupMenuItem(
                value: 'rename',
                child: Text('Переименовать запрос'),
              ),
              const PopupMenuItem(
                value: 'duplicate',
                child: Text('Дублировать запрос'),
              ),
              PopupMenuItem(
                value: 'favorite',
                child: Text(
                  _isFavorite(document)
                      ? 'Убрать из избранного'
                      : 'Добавить в избранное',
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'unfiled',
                child: Text('Переместить в корень'),
              ),
              for (final folder in _folders)
                PopupMenuItem(
                  value: 'move:${_intValue(folder, 'id')}',
                  child: Text('В папку: ${_stringValue(folder, 'name')}'),
                ),
            ],
          ),
        ],
      ),
      ),
    );
  }

  Widget _folderNode(Map<String, dynamic> folder, {int depth = 0}) {
    final id = _intValue(folder, 'id');
    if (id == null) return const SizedBox.shrink();
    final expanded = _expandedFolders.contains(id);
    final children = _childFolders(id);
    final documents = _folderDocuments(id);
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DragTarget<int>(
          onAcceptWithDetails: (details) {
            final document = _findDocument(details.data);
            if (document != null) _moveDocument(document, id);
          },
          builder: (context, candidates, rejected) => GestureDetector(
            onSecondaryTapDown: (details) => _showFolderContextMenu(folder, details.globalPosition),
            child: Container(
            margin: EdgeInsets.only(left: 8.0 + depth * 16.0, right: 6, top: 1),
            decoration: BoxDecoration(
              color: candidates.isNotEmpty
                  ? scheme.primaryContainer.withValues(alpha: 0.65)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(5),
            ),
            child: Row(
              children: [
                IconButton(
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints.tightFor(width: 28, height: 30),
                  padding: EdgeInsets.zero,
                  onPressed: () => setState(() {
                    if (expanded) {
                      _expandedFolders.remove(id);
                    } else {
                      _expandedFolders.add(id);
                    }
                  }),
                  icon: Icon(
                    expanded
                        ? Icons.keyboard_arrow_down
                        : Icons.keyboard_arrow_right,
                    size: 17,
                  ),
                ),
                Icon(Icons.folder_outlined, size: 17, color: scheme.primary),
                const SizedBox(width: 7),
                Expanded(
                  child: InkWell(
                    onTap: () => setState(() {
                      if (expanded) {
                        _expandedFolders.remove(id);
                      } else {
                        _expandedFolders.add(id);
                      }
                    }),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        _stringValue(folder, 'name'),
                        style: const TextStyle(fontSize: 12),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Действия с папкой',
                  padding: EdgeInsets.zero,
                  iconSize: 16,
                  onSelected: (action) async {
                    if (action == 'new_query') {
                      await widget.onCreateQuery(id);
                      _expandedFolders.add(id);
                      await _reload();
                    }
                    if (action == 'new_child') {
                      await _createFolder(parentId: id);
                    }
                    if (action == 'rename') {
                      await _renameFolder(folder);
                    }
                    if (action == 'move_root') {
                      await widget.repository.moveFolder(id, null);
                      await _reload();
                    }
                    if (action.startsWith('move_folder:')) {
                      final parentId = int.tryParse(action.substring(12));
                      if (parentId != null) {
                        await widget.repository.moveFolder(id, parentId);
                        await _reload();
                      }
                    }
                  },
                  itemBuilder: (context) => [
                    const PopupMenuItem(
                      value: 'new_query',
                      child: Text('Создать новый запрос'),
                    ),
                    const PopupMenuItem(
                      value: 'new_child',
                      child: Text('Создать каталог'),
                    ),
                    const PopupMenuItem(
                      value: 'rename',
                      child: Text('Переименовать каталог'),
                    ),
                    const PopupMenuDivider(),
                    const PopupMenuItem(
                      value: 'move_root',
                      child: Text('Переместить в корень'),
                    ),
                    for (final destination in _folders)
                      if (_intValue(destination, 'id') != id &&
                          !_isFolderDescendant(_intValue(destination, 'id')!, id))
                        PopupMenuItem(
                          value: 'move_folder:${_intValue(destination, 'id')}',
                          child: Text('Переместить в: ${_stringValue(destination, 'name')}'),
                        ),
                  ],
                ),
              ],
            ),
            ),
          ),
        ),
        if (expanded) ...[
          for (final child in children) _folderNode(child, depth: depth + 1),
          for (final document in documents)
            _documentTile(document, depth: depth + 1),
          if (children.isEmpty && documents.isEmpty)
            Padding(
              padding:
                  EdgeInsets.only(left: 56.0 + depth * 16.0, top: 3, bottom: 5),
              child: Text(
                'Папка пуста',
                style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant),
              ),
            ),
        ],
      ],
    );
  }

  Widget _allQueriesTree() {
    final rootFolders = _childFolders(null);
    final rootDocuments = _folderDocuments(null);
    if (_folders.isEmpty && _documents.isEmpty) {
      return _emptyState('Библиотека пуста. Создайте первый SQL-запрос.');
    }
    return DragTarget<int>(
      onAcceptWithDetails: (details) {
        final document = _findDocument(details.data);
        if (document != null) _moveDocument(document, null);
      },
      builder: (context, candidates, rejected) => Container(
        color: candidates.isNotEmpty
            ? Theme.of(context)
                .colorScheme
                .primaryContainer
                .withValues(alpha: 0.2)
            : Colors.transparent,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final folder in rootFolders) _folderNode(folder),
            for (final document in rootDocuments) _documentTile(document),
            if (rootFolders.isEmpty && rootDocuments.isEmpty)
              _emptyState(
                'Нет запросов в корне. Перетащите запрос сюда или создайте папку.',
              ),
          ],
        ),
      ),
    );
  }

  Widget _favoritesList() {
    if (_favorites.isEmpty) return _emptyState('Избранных запросов пока нет.');
    return Column(
      children: [
        for (final favorite in _favorites)
          ListTile(
            dense: true,
            leading: const Icon(Icons.star, size: 17),
            title: _searchMatchText(
              _stringValue(favorite, 'title'),
              fontSize: 12,
              maxLines: 1,
            ),
            subtitle: _searchMatchText(
              _stringValue(favorite, 'sql_text')
                  .replaceAll(RegExp(r'\s+'), ' '),
              fontSize: 10,
              maxLines: 1,
            ),
            onTap: () => widget.onOpenSql(
              _stringValue(favorite, 'sql_text'),
              _stringValue(favorite, 'title'),
            ),
            trailing: IconButton(
              tooltip: 'Убрать из избранного',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.star_border, size: 17),
              onPressed: () async {
                await widget.repository.toggleFavorite(
                  title: _stringValue(favorite, 'title'),
                  sqlText: _stringValue(favorite, 'sql_text'),
                );
                await _reload();
              },
            ),
          ),
      ],
    );
  }

  Widget _historyList() {
    return Column(
      children: [
        _filterTile('Все запуски', Icons.history, _historyView == 'all', () {
          setState(() => _historyView = 'all');
          _reload();
        }),
        _filterTile('Сегодня', Icons.today_outlined, _historyView == 'today',
            () {
          setState(() => _historyView = 'today');
          _reload();
        }),
        _filterTile('Ошибки', Icons.error_outline, _historyView == 'errors',
            () {
          setState(() => _historyView = 'errors');
          _reload();
        }),
        const Divider(height: 1),
        if (_history.isEmpty)
          _emptyState('Для выбранного фильтра записей нет.')
        else
          for (final item in _history)
            ListTile(
              dense: true,
              leading: Icon(
                _intValue(item, 'success') == 1
                    ? Icons.check_circle_outline
                    : Icons.error_outline,
                size: 17,
                color: _intValue(item, 'success') == 1
                    ? Colors.green
                    : Theme.of(context).colorScheme.error,
              ),
              title: Text(
                _stringValue(item, 'title'),
                style: const TextStyle(fontSize: 12),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${_stringValue(item, 'database_name')} · ${DateTime.fromMillisecondsSinceEpoch(_intValue(item, 'started_at') ?? 0).toLocal()} · ${_intValue(item, 'duration_ms') ?? 0} мс · ${_intValue(item, 'row_count') ?? 0} строк\n${_stringValue(item, 'sql_text').replaceAll(RegExp(r'\s+'), ' ')}${_stringValue(item, 'error_text').isEmpty ? '' : '\nОшибка: ${_stringValue(item, 'error_text')}'}',
                style: const TextStyle(fontSize: 10),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => widget.onOpenSql(
                _stringValue(item, 'sql_text'),
                _stringValue(item, 'title'),
              ),
            ),
      ],
    );
  }

  static Widget _emptyState(String text) => Padding(
        padding: const EdgeInsets.all(18),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 12),
        ),
      );

  @override
  Widget build(BuildContext context) {
    if (widget.section == _StudioSidebarSection.database) {
      return DatabaseExplorerPage(
        key: widget.databaseExplorerKey,
        onPropertiesChanged: () =>
            widget.databaseExplorerPropertiesRevision.value++,
        service: widget.service,
        isConnected: widget.isConnected,
        isActive: widget.isActive,
        databaseChangeRequestId: widget.databaseChangeRequestId,
        onDatabaseChanged: widget.onDatabaseChanged,
        onOpenQuery: (sql) =>
            unawaited(widget.onOpenSql(sql, 'Запрос из обозревателя')),
      );
    }
    if (widget.section == _StudioSidebarSection.views) {
      return SqlViewsCatalog(
        repository: widget.repository,
        service: widget.service,
        isConnected: widget.isConnected,
        onOpenSql: (sql) => widget.onOpenSql(sql, 'Представление'),
      );
    }
    final title = widget.section.title;
    final isQueries = widget.section == _StudioSidebarSection.queries;
    return Container(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (isQueries) ...[
                  IconButton(
                    tooltip: 'Создать папку',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _createFolder(),
                    icon:
                        const Icon(Icons.create_new_folder_outlined, size: 17),
                  ),
                ],
                IconButton(
                  tooltip: 'Обновить',
                  visualDensity: VisualDensity.compact,
                  onPressed: _reload,
                  icon: const Icon(Icons.refresh, size: 17),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          if (isQueries) ...[
            _searchField(),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Column(
                children: [
                  _filterTile('Все запросы', Icons.code, _queryView == 'all',
                      () {
                    setState(() => _queryView = 'all');
                    _reload();
                  }),
                  _filterTile('Недавно изменённые', Icons.schedule,
                      _queryView == 'recent', () {
                    setState(() => _queryView = 'recent');
                    _reload();
                  }),
                  _filterTile('Избранное', Icons.star_outline,
                      _queryView == 'favorites', () {
                    setState(() => _queryView = 'favorites');
                    _reload();
                  }),
                ],
              ),
            ),
            const Divider(height: 1),
          ],
          if (_loading)
            const Expanded(
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else if (_loadError != null)
            Expanded(
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: SelectableText(
                    _loadError!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontSize: 11,
                    ),
                  ),
                ),
              ),
            )
          else
            Expanded(
              child: Material(
                color: Theme.of(context).colorScheme.surface,
                child: ListView(
                  padding: const EdgeInsets.only(bottom: 12),
                  children: [
                    if (isQueries) ...[
                      if (_queryView == 'all')
                        _allQueriesTree()
                      else if (_queryView == 'recent') ...[
                        if (_recentDocuments.isEmpty)
                          _emptyState('Запросы ещё не выполнялись.')
                        else
                          for (final document in _recentDocuments)
                            _documentTile(document),
                      ] else
                        _favoritesList(),
                    ] else if (widget.section ==
                        _StudioSidebarSection.history) ...[
                      _historyList(),
                    ] else ...[
                      _emptyState('Конвейеры пока не реализованы.'),
                    ],
                  ],
                ),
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
    required this.databaseExplorerKey,
    required this.databaseExplorerPropertiesRevision,
  });

  final _StudioSidebarSection section;
  final bool isConnected;
  final GlobalKey<DatabaseExplorerPageState> databaseExplorerKey;
  final ValueListenable<int> databaseExplorerPropertiesRevision;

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
            child: section == _StudioSidebarSection.database
                ? ValueListenableBuilder<int>(
                    valueListenable: databaseExplorerPropertiesRevision,
                    builder: (context, revision, _) {
                      final explorer = databaseExplorerKey.currentState;
                      return explorer?.buildPropertiesContent(context) ??
                          const Center(
                            child: Text('Выберите объект в каталоге.'),
                          );
                    },
                  )
                : ListView(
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
