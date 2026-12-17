// flutter_code_editor requires the Flutter SDK Material widget type.
// ignore_for_file: deprecated_member_use
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' as flutter_material;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_code_editor/flutter_code_editor.dart';
import 'package:flutter_highlight/themes/github.dart';
import 'package:flutter_highlight/themes/monokai-sublime.dart';
import 'package:highlight/languages/sql.dart';

import '../../shared/widgets/copyable_error_panel.dart';

import '../../data/models/sql_query_result.dart';
import '../../data/services/sql_server_connection_service.dart';

class SqlDocumentEdit {
  const SqlDocumentEdit({
    required this.sqlText,
    required this.cursorOffset,
    required this.scrollOffset,
  });
  final String sqlText;
  final int cursorOffset;
  final double scrollOffset;
}

class SqlExecutionOutcome {
  const SqlExecutionOutcome({
    required this.sqlText,
    required this.startedAt,
    required this.durationMs,
    this.result,
    this.error,
    this.databaseName = '',
  });
  final String sqlText;
  final DateTime startedAt;
  final int durationMs;
  final SqlQueryResult? result;
  final String? error;
  final String databaseName;
}

enum SqlResultsPlacement {
  bottom,
  top,
  left,
  right,
}

class SqlStudioPage extends StatefulWidget {
  const SqlStudioPage({
    required this.service,
    required this.isConnected,
    required this.initialQuery,
    this.documentTitle = 'SQL-запрос',
    required this.queryRequestId,
    required this.onDatabaseChanged,
    this.resultsPlacement = SqlResultsPlacement.bottom,
    this.onResultsPlacementChanged,
    this.showResults = true,
    this.isActive = true,
    this.onBusyChanged,
    this.initialCursorOffset = 0,
    this.initialScrollOffset = 0,
    this.onDocumentChanged,
    this.onQueryExecuted,
    this.onRenameDocument,
    this.onDuplicateDocument,
    this.onFavorite,
    this.isFavorite = false,
    super.key,
  });

  final SqlServerConnectionService service;
  final bool isConnected;
  final String? initialQuery;
  final String documentTitle;
  final int queryRequestId;
  final ValueChanged<String> onDatabaseChanged;
  final SqlResultsPlacement resultsPlacement;
  final ValueChanged<SqlResultsPlacement>? onResultsPlacementChanged;
  final bool showResults;
  final bool isActive;
  final ValueChanged<bool>? onBusyChanged;
  final int initialCursorOffset;
  final double initialScrollOffset;
  final ValueChanged<SqlDocumentEdit>? onDocumentChanged;
  final Future<void> Function(SqlExecutionOutcome outcome)? onQueryExecuted;
  final VoidCallback? onRenameDocument;
  final VoidCallback? onDuplicateDocument;
  final Future<void> Function()? onFavorite;
  final bool isFavorite;

  @override
  State<SqlStudioPage> createState() => _SqlStudioPageState();
}

class _SqlStudioPageState extends State<SqlStudioPage> {
  late final CodeController _sqlController;

  bool _isExecuting = false;
  String? _error;
  List<Map<String, dynamic>> _databases = const [];
  String _currentDatabase = '';
  bool _isChangingDatabase = false;
  SqlQueryResult? _result;
  int? _selectedResultRowIndex;
  double _editorScrollOffset = 0;
  bool _restoredEditorScroll = false;
  bool _hasLoadedDatabases = false;
  double _resultsPaneRatio = 0.38;

  @override
  void initState() {
    super.initState();
    final initialText = widget.initialQuery ??
        'SELECT\n'
            '    @@SERVERNAME AS ServerName,\n'
            '    DB_NAME() AS DatabaseName,\n'
            '    SUSER_SNAME() AS LoginName;';
    _sqlController = CodeController(text: initialText, language: sql);
    _sqlController.selection = TextSelection.collapsed(
      offset: widget.initialCursorOffset.clamp(0, initialText.length).toInt(),
    );
    _editorScrollOffset = widget.initialScrollOffset;
    _sqlController.addListener(_notifyDocumentChanged);
    widget.service.busyListenable.addListener(_handleServiceBusyChanged);
    if (widget.isConnected && widget.isActive) _loadDatabases();
  }

  void _handleServiceBusyChanged() {
    if (mounted) setState(() {});
  }

  bool _isApplyingExternalQuery = false;

  void _notifyDocumentChanged() {
    if (_isApplyingExternalQuery) return;
    widget.onDocumentChanged?.call(
      SqlDocumentEdit(
        sqlText: _sqlController.text,
        cursorOffset: _sqlController.selection.baseOffset
            .clamp(0, _sqlController.text.length)
            .toInt(),
        scrollOffset: _editorScrollOffset,
      ),
    );
  }

  String _databaseName(Map<String, dynamic> row) {
    for (final entry in row.entries) {
      if (entry.key.toLowerCase() == 'name') {
        return entry.value?.toString() ?? '';
      }
    }
    return '';
  }

  Future<void> _loadDatabases({bool force = false}) async {
    if (_hasLoadedDatabases && !force) return;
    try {
      final currentDatabase = await widget.service.getCurrentDatabase();
      final databases = await widget.service.getDatabases();
      if (!mounted) return;
      setState(() {
        _currentDatabase = currentDatabase;
        _databases = databases;
        _hasLoadedDatabases = true;
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  Future<void> _selectDatabase(String? database) async {
    if (database == null ||
        database == _currentDatabase ||
        _isChangingDatabase ||
        !widget.isConnected) {
      return;
    }

    widget.onBusyChanged?.call(true);
    setState(() {
      _isChangingDatabase = true;
      _error = null;
      _result = null;
      _selectedResultRowIndex = null;
    });

    try {
      final currentDatabase = await widget.service.switchDatabase(database);
      if (!mounted) return;
      setState(() => _currentDatabase = currentDatabase);
      widget.onDatabaseChanged(currentDatabase);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) {
        setState(() => _isChangingDatabase = false);
        widget.onBusyChanged?.call(widget.service.isBusy);
      }
    }
  }

  @override
  void didUpdateWidget(covariant SqlStudioPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      oldWidget.service.busyListenable.removeListener(_handleServiceBusyChanged);
      widget.service.busyListenable.addListener(_handleServiceBusyChanged);
    }
    if (widget.isConnected &&
        widget.isActive &&
        (!oldWidget.isConnected || !oldWidget.isActive)) {
      _loadDatabases();
    }
    if (!widget.isConnected && oldWidget.isConnected) {
      _databases = const [];
      _currentDatabase = '';
      _isChangingDatabase = false;
      _hasLoadedDatabases = false;
    }
    if (widget.queryRequestId != oldWidget.queryRequestId) {
      // The database explorer and SQL Studio share one SQL session. When a
      // query is opened from the explorer, refresh the selector so it reflects
      // the database already active in that session.
      if (widget.isActive) _loadDatabases(force: true);

      if (widget.initialQuery != null) {
        _isApplyingExternalQuery = true;
        _sqlController.value = TextEditingValue(
          text: widget.initialQuery!,
          selection: TextSelection.collapsed(
            offset: widget.initialQuery!.length,
          ),
        );
        _isApplyingExternalQuery = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _notifyDocumentChanged();
        });
        _error = null;
        _result = null;
        _selectedResultRowIndex = null;
      }
    }
  }

  @override
  void dispose() {
    widget.service.busyListenable.removeListener(_handleServiceBusyChanged);
    _sqlController.removeListener(_notifyDocumentChanged);
    _sqlController.dispose();
    super.dispose();
  }

  Future<void> _execute() async {
    if (!widget.isConnected || _isExecuting || widget.service.isBusy) return;

    final sql = _sqlController.text.trim();
    if (sql.isEmpty) {
      setState(() => _error = 'Введите SQL-запрос.');
      return;
    }

    final startedAt = DateTime.now();
    final stopwatch = Stopwatch()..start();
    SqlQueryResult? executionResult;
    String? executionError;
    widget.onBusyChanged?.call(true);
    setState(() {
      _isExecuting = true;
      _error = null;
      _result = null;
      _selectedResultRowIndex = null;
    });

    try {
      final result = await widget.service.executePreview(sql);
      executionResult = result;
      if (!mounted) return;
      setState(() => _result = result);
    } catch (error, stackTrace) {
      executionError = error.toString();
      if (kDebugMode) {
        debugPrint('[SQL Studio] Query execution failed: $error');
        debugPrintStack(stackTrace: stackTrace);
      }
      if (!mounted) return;
      setState(() => _error = error.toString());
    } finally {
      stopwatch.stop();
      try {
        await widget.onQueryExecuted?.call(
          SqlExecutionOutcome(
            sqlText: sql,
            startedAt: startedAt,
            durationMs: stopwatch.elapsedMilliseconds,
            result: executionResult,
            error: executionError,
            databaseName: _currentDatabase,
          ),
        );
      } catch (historyError) {
        if (kDebugMode) {
          debugPrint('[SQL Studio] Could not persist query history: $historyError');
        }
      }
      if (mounted) {
        setState(() => _isExecuting = false);
        widget.onBusyChanged?.call(widget.service.isBusy);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Focus(
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.f5) {
          _execute();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LayoutBuilder(
              builder: (context, constraints) {
                final availableWidth = constraints.maxWidth;
                final showRunLabel = availableWidth >= 680;
                final databaseWidth =
                    (availableWidth * 0.24).clamp(68.0, 180.0).toDouble();
                final actionButtonWidth = availableWidth < 420 ? 28.0 : 32.0;

                return Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              widget.documentTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                            ),
                          ),
                          if (widget.onRenameDocument != null)
                            SizedBox(
                              width: actionButtonWidth,
                              child: IconButton(
                                tooltip: 'Переименовать',
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints.tightFor(
                                  width: 32,
                                  height: 34,
                                ),
                                padding: EdgeInsets.zero,
                                onPressed: widget.onRenameDocument,
                                icon: const Icon(Icons.edit_outlined, size: 18),
                              ),
                            ),
                          if (widget.onDuplicateDocument != null)
                            SizedBox(
                              width: actionButtonWidth,
                              child: IconButton(
                                tooltip: 'Дублировать',
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints.tightFor(
                                  width: 32,
                                  height: 34,
                                ),
                                padding: EdgeInsets.zero,
                                onPressed: widget.onDuplicateDocument,
                                icon: const Icon(Icons.content_copy_outlined, size: 17),
                              ),
                            ),
                          if (widget.onFavorite != null)
                            SizedBox(
                              width: actionButtonWidth,
                              child: IconButton(
                                tooltip: widget.isFavorite
                                    ? 'Убрать из избранного'
                                    : 'Добавить в избранное',
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints.tightFor(
                                  width: 32,
                                  height: 34,
                                ),
                                padding: EdgeInsets.zero,
                                onPressed: widget.onFavorite,
                                icon: Icon(
                                  widget.isFavorite ? Icons.star : Icons.star_outline,
                                  size: 18,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    SizedBox(
                      width: databaseWidth,
                      height: 38,
                      child: DropdownButtonFormField<String>(
                        key: ValueKey(_currentDatabase),
                        initialValue:
                            _currentDatabase.isEmpty ? null : _currentDatabase,
                        isExpanded: true,
                        decoration: InputDecoration(
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 8,
                          ),
                          hintText: 'База данных',
                          suffixIcon: _isChangingDatabase
                              ? const Padding(
                                  padding: EdgeInsets.all(10),
                                  child: SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  ),
                                )
                              : null,
                        ),
                        items: [
                          for (final database in _databases)
                            DropdownMenuItem<String>(
                              value: _databaseName(database),
                              child: Text(
                                _databaseName(database),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: widget.isConnected && !_isChangingDatabase
                            ? _selectDatabase
                            : null,
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (showRunLabel)
                      FilledButton.icon(
                        onPressed: !widget.isConnected ||
                                _isExecuting ||
                                widget.service.isBusy
                            ? null
                            : _execute,
                        icon: _isExecuting
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.play_arrow),
                        label: Text(
                          _isExecuting ? 'Выполнение...' : 'Выполнить (F5)',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      )
                    else
                      IconButton.filled(
                        tooltip:
                            _isExecuting ? 'Выполнение...' : 'Выполнить (F5)',
                        constraints: const BoxConstraints.tightFor(
                          width: 38,
                          height: 38,
                        ),
                        onPressed: !widget.isConnected ||
                                _isExecuting ||
                                widget.service.isBusy
                            ? null
                            : _execute,
                        icon: _isExecuting
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.play_arrow),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: 12),
            Expanded(
              child: !widget.showResults
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: _buildSqlEditor(isDark)),
                        const SizedBox(height: 8),
                        _buildExecutionWarnings(scheme),
                      ],
                    )
                  : _buildResultsWorkspace(context, isDark, scheme),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResultsWorkspace(
    BuildContext context,
    bool isDark,
    ColorScheme scheme,
  ) {
    final horizontal = widget.resultsPlacement == SqlResultsPlacement.left ||
        widget.resultsPlacement == SqlResultsPlacement.right;
    final resultsFirst = widget.resultsPlacement == SqlResultsPlacement.left ||
        widget.resultsPlacement == SqlResultsPlacement.top;
    final editor = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: _buildSqlEditor(isDark)),
        const SizedBox(height: 8),
        _buildExecutionWarnings(scheme),
      ],
    );
    final results = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildResultsHeader(context, scheme),
        const SizedBox(height: 10),
        Expanded(child: _buildResultArea(context)),
      ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final ratio = _resultsPaneRatio.clamp(.22, .65);
        final divider = SizedBox(
          width: horizontal ? 10 : double.infinity,
          height: horizontal ? double.infinity : 10,
          child: MouseRegion(
            cursor: horizontal
                ? SystemMouseCursors.resizeColumn
                : SystemMouseCursors.resizeRow,
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragUpdate: horizontal
                  ? (details) {
                      if (constraints.maxWidth <= 0) return;
                      setState(() {
                        _resultsPaneRatio = (_resultsPaneRatio -
                                details.delta.dx / constraints.maxWidth)
                            .clamp(.22, .65)
                            .toDouble();
                      });
                    }
                  : null,
              onVerticalDragUpdate: horizontal
                  ? null
                  : (details) {
                      if (constraints.maxHeight <= 0) return;
                      setState(() {
                        _resultsPaneRatio = (_resultsPaneRatio -
                                details.delta.dy / constraints.maxHeight)
                            .clamp(.22, .65)
                            .toDouble();
                      });
                    },
              child: Center(
                child: Container(
                  width: horizontal ? 3 : double.infinity,
                  height: horizontal ? double.infinity : 3,
                  color: scheme.outlineVariant.withValues(alpha: .7),
                ),
              ),
            ),
          ),
        );

        final first = Expanded(
          flex: (ratio * 1000).round(),
          child: resultsFirst ? results : editor,
        );
        final second = Expanded(
          flex: ((1 - ratio) * 1000).round(),
          child: resultsFirst ? editor : results,
        );
        return horizontal
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [first, divider, second],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [first, divider, second],
              );
      },
    );
  }

  Widget _buildSqlEditor(bool isDark) {
    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF0D1522) : const Color(0xFF172235),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isDark ? const Color(0xFF34445A) : const Color(0xFF293548),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: flutter_material.Material(
        type: flutter_material.MaterialType.transparency,
        child: CodeTheme(
          data: CodeThemeData(
            styles: isDark ? monokaiSublimeTheme : githubTheme,
          ),
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: (notification) {
              if (!_restoredEditorScroll &&
                  widget.initialScrollOffset > 0 &&
                  notification.metrics.axis == Axis.vertical) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  final scrollable = Scrollable.maybeOf(
                    notification.context,
                    axis: Axis.vertical,
                  );
                  final position = scrollable?.position;
                  if (position != null && position.hasContentDimensions) {
                    position.jumpTo(
                      widget.initialScrollOffset
                          .clamp(0.0, position.maxScrollExtent)
                          .toDouble(),
                    );
                    _restoredEditorScroll = true;
                  }
                });
              }
              return false;
            },
            child: NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (notification.metrics.axis == Axis.vertical) {
                  _editorScrollOffset = notification.metrics.pixels;
                  _notifyDocumentChanged();
                }
                return false;
              },
              child: CodeField(
                controller: _sqlController,
                enabled: widget.isConnected && !_isExecuting && !widget.service.isBusy,
                expands: true,
                minLines: null,
                maxLines: null,
                wrap: false,
                background:
                    isDark ? const Color(0xFF0D1522) : const Color(0xFF172235),
                padding: const EdgeInsets.all(18),
                textStyle: const TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 14,
                  height: 1.5,
                ),
                cursorColor: const Color(0xFF60A5FA),
                gutterStyle: const GutterStyle(
                  showLineNumbers: true,
                  showErrors: true,
                  showFoldingHandles: false,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildExecutionWarnings(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Запрос выполняется с правами текущей учётной записи SQL Server. '
          'Для безопасного просмотра данных подключайтесь под отдельной учётной записью '
          'с правами только на чтение. Приложение пока не ограничивает изменяющие команды.',
          style: TextStyle(
            color: Color(0xFFE7B45A),
            fontSize: 11,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'В текущем ODBC-адаптере отображается один результирующий набор. '
          'Разделитель GO пока не обрабатывается. Не запускайте пакет с несколькими '
          'результатами, пока не добавлена поддержка SQLMoreResults.',
          style: TextStyle(
            color: scheme.onSurfaceVariant,
            fontSize: 11,
          ),
        ),
      ],
    );
  }

  Widget _buildResultsHeader(BuildContext context, ColorScheme scheme) {
    return Row(
      children: [
        Text(
          'Результат',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
        ),
        const SizedBox(width: 8),
        PopupMenuButton<SqlResultsPlacement>(
          tooltip: 'Расположение результата',
          icon: const Icon(Icons.view_quilt_outlined, size: 18),
          onSelected: widget.onResultsPlacementChanged,
          itemBuilder: (context) => [
            PopupMenuItem(
              value: SqlResultsPlacement.bottom,
              child: Text('Снизу', style: TextStyle(
                fontWeight: widget.resultsPlacement == SqlResultsPlacement.bottom
                    ? FontWeight.w700 : FontWeight.normal,
              )),
            ),
            PopupMenuItem(
              value: SqlResultsPlacement.top,
              child: Text('Сверху', style: TextStyle(
                fontWeight: widget.resultsPlacement == SqlResultsPlacement.top
                    ? FontWeight.w700 : FontWeight.normal,
              )),
            ),
            PopupMenuItem(
              value: SqlResultsPlacement.left,
              child: Text('Слева', style: TextStyle(
                fontWeight: widget.resultsPlacement == SqlResultsPlacement.left
                    ? FontWeight.w700 : FontWeight.normal,
              )),
            ),
            PopupMenuItem(
              value: SqlResultsPlacement.right,
              child: Text('Справа', style: TextStyle(
                fontWeight: widget.resultsPlacement == SqlResultsPlacement.right
                    ? FontWeight.w700 : FontWeight.normal,
              )),
            ),
          ],
        ),
        const Spacer(),
        if (_result != null && _result!.rows.isNotEmpty) ...[
          _buildCopyMenu(context),
          const SizedBox(width: 8),
        ],
        if (_result != null)
          Text(
            '${_result!.rows.length}${_result!.truncated ? '+' : ''} строк · '
            '${_result!.elapsed.inMilliseconds} мс',
            style: TextStyle(
              color: scheme.onSurfaceVariant,
              fontSize: 12,
            ),
          ),
      ],
    );
  }

  Widget _buildCopyMenu(BuildContext context) {
    return MenuAnchor(
      builder: (context, controller, child) => OutlinedButton.icon(
        onPressed: () {
          if (controller.isOpen) {
            controller.close();
          } else {
            controller.open();
          }
        },
        icon: const Icon(Icons.copy, size: 18),
        label: const Text('Копировать'),
      ),
      menuChildren: [
        MenuItemButton(
          onPressed: () => _copyRows(includeHeaders: false),
          child: const Text('Копировать всё'),
        ),
        MenuItemButton(
          onPressed: () => _copyRows(includeHeaders: true),
          child: const Text('Копировать всё с заголовками'),
        ),
        MenuItemButton(
          onPressed: _copySelectedRow,
          child: const Text('Копировать одну строку'),
        ),
        MenuItemButton(
          onPressed: () => _copySelectedRow(includeHeaders: true),
          child: const Text('Копировать одну строку с заголовками'),
        ),
        MenuItemButton(
          onPressed: () => _askAndCopyRows(includeHeaders: false),
          child: const Text('Копировать первые ...'),
        ),
        MenuItemButton(
          onPressed: () => _askAndCopyRows(includeHeaders: true),
          child: const Text('Копировать первые ... с заголовками'),
        ),
      ],
    );
  }

  Future<void> _copyRows({
    required bool includeHeaders,
    int? count,
  }) async {
    final result = _result;
    if (result == null || result.rows.isEmpty) return;

    final rows = result.rows.take(count ?? result.rows.length).toList();
    final lines = <String>[];
    if (includeHeaders) {
      lines.add(result.columns.map(_copyCell).join('\t'));
    }
    for (final row in rows) {
      lines.add(
        result.columns.map((column) => _copyCell(row[column])).join('\t'),
      );
    }

    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Скопировано строк: ${rows.length}.')),
    );
  }

  Future<void> _copySelectedRow({bool includeHeaders = false}) async {
    final index = _selectedResultRowIndex;
    final result = _result;
    if (result == null || index == null || index >= result.rows.length) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Сначала выберите строку результата.')),
      );
      return;
    }

    final lines = <String>[];
    if (includeHeaders) {
      lines.add(result.columns.map(_copyCell).join('\t'));
    }
    final row = result.rows[index];
    lines.add(
      result.columns.map((column) => _copyCell(row[column])).join('\t'),
    );
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Строка скопирована.')),
    );
  }

  Future<void> _askAndCopyRows({required bool includeHeaders}) async {
    final result = _result;
    if (result == null || result.rows.isEmpty) return;

    final controller = TextEditingController();
    final count = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Копирование строк'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Сколько первых строк скопировать? Доступно: ${result.rows.length}.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                labelText: 'Количество строк',
                hintText: 'Например, 100',
              ),
              onSubmitted: (value) {
                final parsed = int.tryParse(value);
                if (parsed != null &&
                    parsed > 0 &&
                    parsed <= result.rows.length) {
                  Navigator.of(dialogContext).pop(parsed);
                }
              },
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () {
              final parsed = int.tryParse(controller.text);
              if (parsed != null &&
                  parsed > 0 &&
                  parsed <= result.rows.length) {
                Navigator.of(dialogContext).pop(parsed);
              }
            },
            child: const Text('Копировать'),
          ),
        ],
      ),
    );
    controller.dispose();

    if (count != null) {
      await _copyRows(includeHeaders: includeHeaders, count: count);
    }
  }

  String _copyCell(dynamic value) {
    final text = value == null
        ? 'NULL'
        : value is List<int>
            ? '<binary: ${value.length} bytes>'
            : value.toString();
    return text
        .replaceAll('\r\n', ' ')
        .replaceAll('\n', ' ')
        .replaceAll('\r', ' ')
        .replaceAll('\t', ' ');
  }

  Widget _buildResultArea(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (!widget.isConnected) {
      return const _ResultMessage(
        icon: Icons.link_off,
        message: 'Сначала установите подключение к SQL Server.',
      );
    }

    if (_error != null) {
      return SingleChildScrollView(
        child: CopyableErrorPanel(
          title: 'Ошибка выполнения SQL',
          message: _error!,
        ),
      );
    }

    final result = _result;
    if (result == null) {
      return const _ResultMessage(
        icon: Icons.table_chart_outlined,
        message: 'Выполните запрос, чтобы увидеть результат.',
      );
    }

    if (result.columns.isEmpty) {
      return const _ResultMessage(
        icon: Icons.check_circle_outline,
        message:
            'Запрос не вернул строк. Это может быть пустой SELECT или команда без результирующего набора.',
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (result.truncated)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              'Показаны первые 500 строк. Остальные строки не загружались.',
              style: TextStyle(color: scheme.tertiary, fontSize: 11),
            ),
          ),
        Expanded(
          child: _ResultGrid(
            result: result,
            selectedRowIndex: _selectedResultRowIndex,
            onRowSelected: (index) =>
                setState(() => _selectedResultRowIndex = index),
          ),
        ),
      ],
    );
  }
}

class SqlResultsPanel extends StatefulWidget {
  const SqlResultsPanel({
    required this.outcome,
    required this.isConnected,
    required this.documentTitle,
    super.key,
  });

  final SqlExecutionOutcome? outcome;
  final bool isConnected;
  final String documentTitle;

  @override
  State<SqlResultsPanel> createState() => _SqlResultsPanelState();
}

class _SqlResultsPanelState extends State<SqlResultsPanel> {
  int? _selectedRowIndex;

  @override
  void didUpdateWidget(covariant SqlResultsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.outcome != widget.outcome) _selectedRowIndex = null;
  }

  Future<void> _copyRows({required bool includeHeaders}) async {
    final result = widget.outcome?.result;
    if (result == null || result.rows.isEmpty) return;
    String cell(dynamic value) {
      final text = value == null
          ? 'NULL'
          : value is List<int>
              ? '<binary: ' + value.length.toString() + ' bytes>'
              : value.toString();
      return text
          .replaceAll('\r\n', ' ')
          .replaceAll('\n', ' ')
          .replaceAll('\r', ' ')
          .replaceAll('\t', ' ');
    }
    final lines = <String>[];
    if (includeHeaders) lines.add(result.columns.map(cell).join('\t'));
    for (final row in result.rows) {
      lines.add(result.columns.map((column) => cell(row[column])).join('\t'));
    }
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Скопировано строк: ' + result.rows.length.toString() + '.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final outcome = widget.outcome;
    final result = outcome?.result;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Результаты: ${widget.documentTitle}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (result != null && result.rows.isNotEmpty)
                PopupMenuButton<bool>(
                  tooltip: 'Копировать результат',
                  icon: const Icon(Icons.copy, size: 18),
                  onSelected: (includeHeaders) =>
                      _copyRows(includeHeaders: includeHeaders),
                  itemBuilder: (context) => const [
                    PopupMenuItem(value: false, child: Text('Копировать всё')),
                    PopupMenuItem(value: true, child: Text('Копировать с заголовками')),
                  ],
                ),
              if (result != null)
                Text(
                  '${result.rows.length}${result.truncated ? '+' : ''} строк · '
                  '${result.elapsed.inMilliseconds} мс',
                  style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: !widget.isConnected
                ? const _ResultMessage(
                    icon: Icons.link_off,
                    message: 'Сначала установите подключение к SQL Server.',
                  )
                : outcome == null
                    ? const _ResultMessage(
                        icon: Icons.table_chart_outlined,
                        message: 'Выполните запрос, чтобы увидеть результат.',
                      )
                    : outcome.error != null
                        ? SingleChildScrollView(
                            child: CopyableErrorPanel(
                              title: 'Ошибка выполнения SQL',
                              message: outcome.error!,
                            ),
                          )
                        : result == null || result.columns.isEmpty
                            ? const _ResultMessage(
                                icon: Icons.check_circle_outline,
                                message: 'Запрос выполнен без строк результата.',
                              )
                            : _ResultGrid(
                                result: result,
                                selectedRowIndex: _selectedRowIndex,
                                onRowSelected: (index) =>
                                    setState(() => _selectedRowIndex = index),
                              ),
          ),
        ],
      ),
    );
  }
}

class _ResultGrid extends StatefulWidget {
  const _ResultGrid({
    required this.result,
    required this.selectedRowIndex,
    required this.onRowSelected,
  });

  final SqlQueryResult result;
  final int? selectedRowIndex;
  final ValueChanged<int> onRowSelected;

  @override
  State<_ResultGrid> createState() => _ResultGridState();
}

class _ResultGridState extends State<_ResultGrid> {
  static const double _minColumnWidth = 80;
  static const double _maxColumnWidth = 600;

  late List<int> _columnOrder;
  late List<double> _columnWidths;
  final ScrollController _horizontalScrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _resetColumns();
  }

  @override
  void dispose() {
    _horizontalScrollController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _ResultGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.result.columns.join('\u0000') !=
        widget.result.columns.join('\u0000')) {
      _resetColumns();
    }
  }

  void _resetColumns() {
    _columnOrder = List<int>.generate(widget.result.columns.length, (i) => i);
    _columnWidths = List<double>.filled(widget.result.columns.length, 180);
  }

  void _resizeColumn(int columnIndex, double delta) {
    setState(() {
      _columnWidths[columnIndex] = (_columnWidths[columnIndex] + delta)
          .clamp(_minColumnWidth, _maxColumnWidth)
          .toDouble();
    });
  }

  void _moveColumn(int from, int to) {
    if (from == to) return;
    setState(() {
      final moved = _columnOrder.removeAt(_columnOrder.indexOf(from));
      _columnOrder.insert(_columnOrder.indexOf(to), moved);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Container(
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      clipBehavior: Clip.antiAlias,
      child: Scrollbar(
        controller: _horizontalScrollController,
        thumbVisibility: true,
        trackVisibility: true,
        interactive: true,
        child: SingleChildScrollView(
          controller: _horizontalScrollController,
          scrollDirection: Axis.horizontal,
          child: SingleChildScrollView(
            child: DataTable(
              headingRowColor: WidgetStateProperty.all(
                scheme.surfaceContainerHigh,
              ),
              headingRowHeight: 40,
              dataRowMinHeight: 36,
              dataRowMaxHeight: 56,
              horizontalMargin: 8,
              columnSpacing: 0,
              showCheckboxColumn: false,
              columns: [
                for (final columnIndex in _columnOrder)
                  DataColumn(
                    label: _buildHeader(context, columnIndex),
                  ),
              ],
              rows: [
                for (var rowIndex = 0;
                    rowIndex < widget.result.rows.length;
                    rowIndex++)
                  DataRow(
                    selected: widget.selectedRowIndex == rowIndex,
                    onSelectChanged: (_) => widget.onRowSelected(rowIndex),
                    cells: [
                      for (final columnIndex in _columnOrder)
                        DataCell(
                          SizedBox(
                            width: _columnWidths[columnIndex],
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: SelectableText(
                                  _displayValue(
                                    widget.result.rows[rowIndex]
                                        [widget.result.columns[columnIndex]],
                                  ),
                                  maxLines: 2,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, int columnIndex) {
    final scheme = Theme.of(context).colorScheme;
    final header = SizedBox(
      width: _columnWidths[columnIndex],
      height: 40,
      child: Row(
        children: [
          Expanded(
            child: Draggable<int>(
              data: columnIndex,
              maxSimultaneousDrags: 1,
              feedback: Material(
                elevation: 6,
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  child: Text(
                    widget.result.columns[columnIndex],
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
              childWhenDragging: Opacity(
                opacity: 0.35,
                child: _headerTitle(columnIndex),
              ),
              child: _headerTitle(columnIndex),
            ),
          ),
          Tooltip(
            message: 'Изменить ширину',
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragUpdate: (details) =>
                  _resizeColumn(columnIndex, details.delta.dx),
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeColumn,
                child: Container(
                  width: 8,
                  height: 30,
                  alignment: Alignment.center,
                  child: Container(
                    width: 2,
                    height: 20,
                    decoration: BoxDecoration(
                      color: Theme.of(context).brightness == Brightness.dark
                          ? scheme.onSurface.withValues(alpha: 0.65)
                          : scheme.onSurface.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );

    return DragTarget<int>(
      onWillAcceptWithDetails: (details) => details.data != columnIndex,
      onAcceptWithDetails: (details) => _moveColumn(details.data, columnIndex),
      builder: (context, candidates, rejected) => AnimatedContainer(
        duration: const Duration(milliseconds: 100),
        decoration: BoxDecoration(
          color: candidates.isNotEmpty
              ? scheme.primaryContainer
              : Colors.transparent,
          border: candidates.isNotEmpty
              ? Border(
                  left: BorderSide(color: scheme.primary, width: 2),
                )
              : null,
        ),
        child: header,
      ),
    );
  }

  Widget _headerTitle(int columnIndex) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(left: 8),
        child: Text(
          widget.result.columns[columnIndex],
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 12,
          ),
        ),
      ),
    );
  }

  String _displayValue(dynamic value) {
    if (value == null) return 'NULL';
    if (value is List<int>) return '<binary: ${value.length} bytes>';
    return value.toString();
  }
}

class _ResultMessage extends StatelessWidget {
  const _ResultMessage({
    required this.icon,
    required this.message,
  });

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 30,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 10),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
