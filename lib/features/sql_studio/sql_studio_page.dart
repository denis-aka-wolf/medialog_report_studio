// flutter_code_editor requires the Flutter SDK Material widget type.
// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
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
import 'sql_formatter.dart';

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
    this.wrapResultText = true,
    this.showResults = true,
    this.isActive = true,
    this.databaseChangeRequestId = 0,
    this.onBusyChanged,
    this.initialCursorOffset = 0,
    this.initialScrollOffset = 0,
    this.onDocumentChanged,
    this.onQueryExecuted,
    this.onRenameDocument,
    this.onNewDocument,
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
  final bool wrapResultText;
  final bool showResults;
  final bool isActive;
  final int databaseChangeRequestId;
  final ValueChanged<bool>? onBusyChanged;
  final int initialCursorOffset;
  final double initialScrollOffset;
  final ValueChanged<SqlDocumentEdit>? onDocumentChanged;
  final Future<void> Function(SqlExecutionOutcome outcome)? onQueryExecuted;
  final VoidCallback? onRenameDocument;
  final VoidCallback? onNewDocument;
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
  int _selectedResultSetIndex = 0;
  double _editorScrollOffset = 0;
  bool _restoredEditorScroll = false;
  bool _hasLoadedDatabases = false;
  bool _databaseLoadScheduled = false;
  bool _forceDatabaseLoadScheduled = false;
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
    if (widget.isConnected && widget.isActive) _scheduleDatabaseLoad();
  }

  void _scheduleDatabaseLoad({bool force = false}) {
    _forceDatabaseLoadScheduled = _forceDatabaseLoadScheduled || force;
    if (_databaseLoadScheduled) return;
    _databaseLoadScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _databaseLoadScheduled = false;
      final shouldForce = _forceDatabaseLoadScheduled;
      _forceDatabaseLoadScheduled = false;
      if (mounted && widget.isConnected && widget.isActive) {
        unawaited(_loadDatabases(force: shouldForce));
      }
    });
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
      final databases = await widget.service.getExplorerOverview();
      final currentDatabase =
          databases.isEmpty ? '' : _databaseName(databases.first);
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

    setState(() {
      _isChangingDatabase = true;
      _error = null;
      _result = null;
      _selectedResultRowIndex = null;
      _selectedResultSetIndex = 0;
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
      }
    }
  }

  @override
  void didUpdateWidget(covariant SqlStudioPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isConnected &&
        widget.isActive &&
        (!oldWidget.isConnected || !oldWidget.isActive)) {
      _scheduleDatabaseLoad();
    }
    if (!widget.isConnected && oldWidget.isConnected) {
      _databases = const [];
      _currentDatabase = '';
      _isChangingDatabase = false;
      _hasLoadedDatabases = false;
    }
    if (widget.isActive &&
        widget.databaseChangeRequestId != oldWidget.databaseChangeRequestId) {
      _scheduleDatabaseLoad(force: true);
    }
    if (widget.queryRequestId != oldWidget.queryRequestId) {
      // The database explorer and SQL Studio share one SQL session. When a
      // query is opened from the explorer, refresh the selector so it reflects
      // the database already active in that session.
      if (widget.isActive) _scheduleDatabaseLoad(force: true);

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
        _selectedResultSetIndex = 0;
      }
    }
  }

  @override
  void dispose() {
    _sqlController.removeListener(_notifyDocumentChanged);
    _sqlController.dispose();
    super.dispose();
  }

  void _formatSql() {
    final original = _sqlController.text;
    final selection = _sqlController.selection;
    final formatted = SqlFormatter.format(original);
    _sqlController.value = TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(
        offset: selection.baseOffset.clamp(0, formatted.length).toInt(),
      ),
    );
  }

  Future<void> _showFindReplace({required bool replace}) async {
    final selection = _sqlController.selection;
    final selectionStart = selection.start;
    final selectionEnd = selection.end;
    final selectedText = selectionStart >= 0 &&
            selectionEnd <= _sqlController.text.length &&
            selectionStart < selectionEnd
        ? _sqlController.text.substring(selectionStart, selectionEnd)
        : '';
    final find = TextEditingController(text: selectedText);
    final replacement = TextEditingController();
    final action = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(replace ? 'Найти и заменить' : 'Найти в SQL'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: find,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Найти'),
                onSubmitted: (_) => Navigator.pop(dialogContext, 'next'),
              ),
              if (replace)
                TextField(
                  controller: replacement,
                  decoration: const InputDecoration(labelText: 'Заменить на'),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, 'next'),
            child: const Text('Найти далее'),
          ),
          if (replace)
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, 'all'),
              child: const Text('Заменить всё'),
            ),
        ],
      ),
    );
    final query = find.text;
    if (action != null && query.isNotEmpty) {
      final source = _sqlController.text;
      if (action == 'all' && replace) {
        final updated = source.replaceAll(query, replacement.text);
        _sqlController.value = TextEditingValue(
          text: updated,
          selection: TextSelection.collapsed(
            offset: updated.length,
          ),
        );
      } else {
        final currentSelection = _sqlController.selection;
        final searchStart =
            currentSelection.isValid && !currentSelection.isCollapsed
                ? currentSelection.end
                : currentSelection.baseOffset;
        final start = searchStart.clamp(0, source.length).toInt();
        var index = source.indexOf(query, start);
        if (index < 0) index = source.indexOf(query);
        if (index >= 0) {
          _sqlController.selection = TextSelection(
            baseOffset: index,
            extentOffset: index + query.length,
          );
        } else if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Совпадений не найдено.')),
          );
        }
      }
    }
    find.dispose();
    replacement.dispose();
  }

  Future<void> _showSqlCompletion() async {
    const suggestions = [
      'SELECT',
      'SELECT TOP (100)',
      'FROM',
      'WHERE',
      'AND',
      'OR',
      'INNER JOIN',
      'LEFT JOIN',
      'ON',
      'GROUP BY',
      'HAVING',
      'ORDER BY',
      'INSERT INTO',
      'UPDATE',
      'DELETE FROM',
      'MERGE',
      'CREATE TABLE',
      'CREATE OR ALTER PROCEDURE',
      'CREATE OR ALTER VIEW',
      'BEGIN TRY',
      'BEGIN TRANSACTION',
      'COMMIT TRANSACTION',
      'ROLLBACK TRANSACTION',
      'COUNT(*)',
      'SUM()',
      'AVG()',
      'MIN()',
      'MAX()',
      'COALESCE()',
      'ISNULL()',
      'ROW_NUMBER() OVER ()',
      'GETDATE()',
      'SYSUTCDATETIME()',
    ];
    final current = _sqlController.selection;
    final selected = await showMenu<String>(
      context: context,
      position: const RelativeRect.fromLTRB(120, 80, 120, 80),
      items: [
        for (final suggestion in suggestions)
          PopupMenuItem(value: suggestion, child: Text(suggestion)),
      ],
    );
    if (selected == null) return;

    final source = _sqlController.text;
    final cursor = current.baseOffset.clamp(0, source.length).toInt();
    var start = cursor;
    var end = cursor;
    while (start > 0 && RegExp(r'[A-Za-z0-9_]').hasMatch(source[start - 1])) {
      start--;
    }
    while (
        end < source.length && RegExp(r'[A-Za-z0-9_]').hasMatch(source[end])) {
      end++;
    }
    final updated = source.replaceRange(start, end, selected);
    _sqlController.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: start + selected.length),
    );
  }

  Future<void> _insertSnippet() async {
    const snippets = <String, String>{
      'SELECT TOP 100': 'SELECT TOP (100) *\nFROM dbo.TableName;\n',
      'JOIN':
          'SELECT\n    a.*,\n    b.*\nFROM dbo.TableA AS a\nINNER JOIN dbo.TableB AS b ON b.Id = a.Id;\n',
      'Транзакция':
          'SET XACT_ABORT ON;\nBEGIN TRY\n    BEGIN TRANSACTION;\n\n    -- SQL operations\n\n    COMMIT TRANSACTION;\nEND TRY\nBEGIN CATCH\n    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;\n    THROW;\nEND CATCH;\n',
      'Процедура':
          'CREATE OR ALTER PROCEDURE dbo.ProcedureName\nAS\nBEGIN\n    SET NOCOUNT ON;\n\nEND;\n',
    };
    final selected = await showMenu<String>(
      context: context,
      position: const RelativeRect.fromLTRB(120, 80, 120, 80),
      items: [
        for (final entry in snippets.entries)
          PopupMenuItem(value: entry.value, child: Text(entry.key)),
      ],
    );
    if (selected == null) return;
    final selection = _sqlController.selection;
    final start = selection.start.clamp(0, _sqlController.text.length).toInt();
    final end = selection.end.clamp(0, _sqlController.text.length).toInt();
    final updated = _sqlController.text.replaceRange(start, end, selected);
    _sqlController.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: start + selected.length),
    );
  }

  Future<void> _execute() async {
    if (!widget.isConnected || _isExecuting) return;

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
      _selectedResultSetIndex = 0;
    });

    try {
      final result = await widget.service.executeScript(sql);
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
          debugPrint(
            '[SQL Studio] Could not persist query history: $historyError',
          );
        }
      }
      if (mounted) {
        setState(() => _isExecuting = false);
        widget.onBusyChanged?.call(false);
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
        if (event is KeyDownEvent &&
            HardwareKeyboard.instance.isControlPressed) {
          if (event.logicalKey == LogicalKeyboardKey.keyF) {
            _showFindReplace(replace: false);
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.keyH) {
            _showFindReplace(replace: true);
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.space) {
            _showSqlCompletion();
            return KeyEventResult.handled;
          }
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
                              style: Theme.of(context)
                                  .textTheme
                                  .titleLarge
                                  ?.copyWith(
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
                          if (widget.onNewDocument != null)
                            SizedBox(
                              width: actionButtonWidth,
                              child: IconButton(
                                tooltip: 'Создать новый запрос',
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints.tightFor(
                                  width: 32,
                                  height: 34,
                                ),
                                padding: EdgeInsets.zero,
                                onPressed: widget.onNewDocument,
                                icon: const Icon(Icons.note_add_outlined, size: 18),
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
                                icon: const Icon(
                                  Icons.content_copy_outlined,
                                  size: 17,
                                ),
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
                                  widget.isFavorite
                                      ? Icons.star
                                      : Icons.star_outline,
                                  size: 18,
                                ),
                              ),
                            ),
                          PopupMenuButton<String>(
                            tooltip: 'Инструменты редактора',
                            icon: const Icon(Icons.edit_note, size: 19),
                            onSelected: (action) {
                              if (action == 'format') _formatSql();
                              if (action == 'find')
                                _showFindReplace(replace: false);
                              if (action == 'replace')
                                _showFindReplace(replace: true);
                              if (action == 'snippet') _insertSnippet();
                              if (action == 'completion') _showSqlCompletion();
                            },
                            itemBuilder: (context) => const [
                              PopupMenuItem(
                                value: 'format',
                                child: Text('Форматировать SQL'),
                              ),
                              PopupMenuItem(
                                value: 'find',
                                child: Text('Найти (Ctrl+F)'),
                              ),
                              PopupMenuItem(
                                value: 'replace',
                                child: Text('Найти и заменить (Ctrl+H)'),
                              ),
                              PopupMenuItem(
                                value: 'snippet',
                                child: Text('Вставить шаблон SQL'),
                              ),
                              PopupMenuItem(
                                value: 'completion',
                                child: Text('Подсказки SQL (Ctrl+Space)'),
                              ),
                            ],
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
                        onPressed: !widget.isConnected || _isExecuting
                            ? null
                            : _execute,
                        icon: _isExecuting
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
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
                        onPressed: !widget.isConnected || _isExecuting
                            ? null
                            : _execute,
                        icon: _isExecuting
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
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
                        _resultsPaneRatio = (_resultsPaneRatio +
                                (resultsFirst ? 1 : -1) *
                                    details.delta.dx /
                                    constraints.maxWidth)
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
                        _resultsPaneRatio = (_resultsPaneRatio +
                                (resultsFirst ? 1 : -1) *
                                    details.delta.dy /
                                    constraints.maxHeight)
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
          flex: ((resultsFirst ? ratio : 1 - ratio) * 1000).round(),
          child: resultsFirst ? results : editor,
        );
        final second = Expanded(
          flex: ((resultsFirst ? 1 - ratio : ratio) * 1000).round(),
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
                enabled: widget.isConnected && !_isExecuting,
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
          'Поддерживаются разделители GO, повторение GO N и несколько наборов результатов. '
          'Для каждого набора загружается не более 500 строк; остальные строки дочитываются '
          'для корректного перехода к следующим результатам.',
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
              child: Text(
                'Снизу',
                style: TextStyle(
                  fontWeight:
                      widget.resultsPlacement == SqlResultsPlacement.bottom
                          ? FontWeight.w700
                          : FontWeight.normal,
                ),
              ),
            ),
            PopupMenuItem(
              value: SqlResultsPlacement.top,
              child: Text(
                'Сверху',
                style: TextStyle(
                  fontWeight: widget.resultsPlacement == SqlResultsPlacement.top
                      ? FontWeight.w700
                      : FontWeight.normal,
                ),
              ),
            ),
            PopupMenuItem(
              value: SqlResultsPlacement.left,
              child: Text(
                'Слева',
                style: TextStyle(
                  fontWeight:
                      widget.resultsPlacement == SqlResultsPlacement.left
                          ? FontWeight.w700
                          : FontWeight.normal,
                ),
              ),
            ),
            PopupMenuItem(
              value: SqlResultsPlacement.right,
              child: Text(
                'Справа',
                style: TextStyle(
                  fontWeight:
                      widget.resultsPlacement == SqlResultsPlacement.right
                          ? FontWeight.w700
                          : FontWeight.normal,
                ),
              ),
            ),
          ],
        ),
        if (_result != null && _result!.allResultSets.isNotEmpty) ...[
          DropdownButton<int>(
            value: _selectedResultSetIndex
                .clamp(
                  0,
                  _result!.allResultSets.length - 1,
                )
                .toInt(),
            underline: const SizedBox.shrink(),
            isDense: true,
            items: [
              for (var index = 0;
                  index < _result!.allResultSets.length;
                  index++)
                DropdownMenuItem(
                  value: index,
                  child: Text(
                    _resultSetLabel(_result!.allResultSets[index], index),
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
            ],
            onChanged: (value) => setState(() {
              _selectedResultSetIndex = value ?? 0;
              _selectedResultRowIndex = null;
            }),
          ),
          const SizedBox(width: 6),
        ],
        if (_activeResultSet?.rows.isNotEmpty == true) ...[
          _buildCopyMenu(context),
          const SizedBox(width: 8),
        ],
        if (_result != null)
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: Text(
                '${_result!.totalRowCount} строк · '
                '${_result!.totalAffectedRows} затронуто · '
                '${_result!.elapsed.inMilliseconds} мс',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(
                  color: scheme.onSurfaceVariant,
                  fontSize: 12,
                ),
              ),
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
        MenuItemButton(
          onPressed: _exportCsv,
          child: const Text('Экспортировать текущий набор в CSV'),
        ),
      ],
    );
  }

  String _csvCell(dynamic value) {
    final text = value == null
        ? ''
        : value is List<int>
            ? base64Encode(value)
            : value.toString();
    return '"${text.replaceAll('"', '""')}"';
  }

  Future<void> _exportCsv() async {
    final result = _activeResultSet;
    if (result == null || result.columns.isEmpty) return;
    try {
      final path = await FilePicker.platform.saveFile(
        dialogTitle: 'Экспорт результата в CSV',
        fileName:
            'sql_result_${DateTime.now().toIso8601String().replaceAll(':', '-')}.csv',
        type: FileType.custom,
        allowedExtensions: ['csv'],
      );
      if (path == null) return;
      final lines = <String>[
        result.columns.map(_csvCell).join(','),
        for (final row in result.rows)
          result.columns.map((column) => _csvCell(row[column])).join(','),
      ];
      await File(path).writeAsString(lines.join('\r\n'), encoding: utf8);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('CSV сохранён: $path')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось экспортировать CSV: $error')),
        );
      }
    }
  }

  Future<void> _copyRows({
    required bool includeHeaders,
    int? count,
  }) async {
    final result = _activeResultSet;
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
    final result = _activeResultSet;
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
    final result = _activeResultSet;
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

  SqlResultSet? get _activeResultSet {
    final result = _result;
    if (result == null || result.allResultSets.isEmpty) return null;
    return result.allResultSets[_selectedResultSetIndex
        .clamp(0, result.allResultSets.length - 1)
        .toInt()];
  }

  String _resultSetLabel(SqlResultSet set, int index) {
    final rows = set.rows.length;
    final rowLabel = set.columns.isEmpty
        ? '${set.affectedRows ?? 0} изм.'
        : '$rows${set.truncated ? '+' : ''} строк';
    return 'Пакет ${set.batchNumber} · набор ${set.resultNumber} · $rowLabel';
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

    final sets = result.allResultSets;
    if (sets.isEmpty) {
      return _ResultMessage(
        icon: Icons.check_circle_outline,
        message: result.totalAffectedRows > 0
            ? 'Выполнение завершено. Затронуто строк: ${result.totalAffectedRows}.'
            : 'Выполнение завершено. Результирующих строк нет.',
      );
    }

    final active =
        sets[_selectedResultSetIndex.clamp(0, sets.length - 1).toInt()];
    if (active.columns.isEmpty) {
      return _ResultMessage(
        icon: Icons.check_circle_outline,
        message: active.affectedRows == null
            ? 'Пакет выполнен. Команда не вернула результирующий набор.'
            : 'Команда выполнена. Затронуто строк: ${active.affectedRows}.',
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (active.truncated)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              'Показаны первые 500 строк этого набора. Остальные строки дочитаны, но не сохранены.',
              style: TextStyle(color: scheme.tertiary, fontSize: 11),
            ),
          ),
        Expanded(
          child: _ResultGrid(
            result: active,
            wrapText: widget.wrapResultText,
            selectedRowIndex: _selectedResultRowIndex,
            onRowSelected: (index) =>
                setState(() => _selectedResultRowIndex = index),
          ),
        ),
      ],
    );
  }
}

class _ResultGrid extends StatefulWidget {
  const _ResultGrid({
    required this.result,
    required this.wrapText,
    required this.selectedRowIndex,
    required this.onRowSelected,
  });

  final SqlResultSet result;
  final bool wrapText;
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
  String _filter = '';
  int? _sortColumn;
  bool _sortAscending = true;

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
    _sortColumn = null;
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

    final query = _filter.trim().toLowerCase();
    final visibleRows =
        List<int>.generate(widget.result.rows.length, (i) => i).where((index) {
      if (query.isEmpty) return true;
      final row = widget.result.rows[index];
      return widget.result.columns.any(
        (column) => _displayValue(row[column]).toLowerCase().contains(query),
      );
    }).toList();
    if (_sortColumn != null) {
      final column = widget.result.columns[_sortColumn!];
      visibleRows.sort((left, right) {
        final a = widget.result.rows[left][column];
        final b = widget.result.rows[right][column];
        final an = num.tryParse('$a');
        final bn = num.tryParse('$b');
        final comparison = an != null && bn != null
            ? an.compareTo(bn)
            : '${a ?? ''}'.toLowerCase().compareTo('${b ?? ''}'.toLowerCase());
        return _sortAscending ? comparison : -comparison;
      });
    }

    return Container(
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
            child: SizedBox(
              height: 34,
              child: TextField(
                onChanged: (value) => setState(() => _filter = value),
                decoration: const InputDecoration(
                  isDense: true,
                  prefixIcon: Icon(Icons.search, size: 17),
                  hintText: 'Фильтр по строкам результата...',
                  contentPadding: EdgeInsets.symmetric(vertical: 7),
                  border: OutlineInputBorder(),
                ),
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  return Scrollbar(
                    controller: _horizontalScrollController,
                    thumbVisibility: true,
                    trackVisibility: true,
                    interactive: true,
                    child: SingleChildScrollView(
                      controller: _horizontalScrollController,
                      scrollDirection: Axis.horizontal,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minWidth: constraints.maxWidth,
                          minHeight: constraints.maxHeight,
                        ),
                        child: SizedBox(
                          width: _columnWidths.fold<double>(
                            0,
                            (total, width) => total + width,
                          ).clamp(
                            constraints.maxWidth,
                            double.infinity,
                          ).toDouble(),
                          height: constraints.maxHeight,
                          child: Column(
                            children: [
                              Container(
                                height: 40,
                                color: scheme.surfaceContainerHigh,
                                child: Row(
                                  children: [
                                    for (final columnIndex in _columnOrder)
                                      _buildHeader(context, columnIndex),
                                  ],
                                ),
                              ),
                              Expanded(
                                child: ListView.separated(
                                  primary: false,
                                  itemCount: visibleRows.length,
                                  separatorBuilder: (context, index) =>
                                      Divider(
                                    height: 1,
                                    thickness: 1,
                                    color: scheme.outlineVariant,
                                  ),
                                  itemBuilder: (context, visibleIndex) {
                                    final rowIndex = visibleRows[visibleIndex];
                                    final selected =
                                        widget.selectedRowIndex == rowIndex;
                                    return Material(
                                      color: selected
                                          ? scheme.primaryContainer
                                              .withValues(alpha: 0.35)
                                          : scheme.surface,
                                      child: InkWell(
                                        onTap: () =>
                                            widget.onRowSelected(rowIndex),
                                        child: SizedBox(
                                          height: widget.wrapText ? 48 : 36,
                                          child: Row(
                                            children: [
                                              for (final columnIndex
                                                  in _columnOrder)
                                                SizedBox(
                                                  width: _columnWidths[
                                                      columnIndex],
                                                  child: Padding(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 8,
                                                      vertical: 4,
                                                    ),
                                                    child: Align(
                                                      alignment:
                                                          Alignment.centerLeft,
                                                      child: SelectableText(
                                                        _displayValue(
                                                          widget.result
                                                                  .rows[rowIndex][
                                                              widget.result
                                                                  .columns[
                                                                      columnIndex]],
                                                        ),
                                                        maxLines:
                                                            widget.wrapText
                                                                ? 2
                                                                : 1,
                                                        style: const TextStyle(
                                                          fontSize: 12,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          if (query.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(4),
              child: Text(
                'Найдено строк: ${visibleRows.length} из ${widget.result.rows.length}',
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ),
        ],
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
              child: InkWell(
                onTap: () => setState(() {
                  if (_sortColumn == columnIndex) {
                    _sortAscending = !_sortAscending;
                  } else {
                    _sortColumn = columnIndex;
                    _sortAscending = true;
                  }
                }),
                child: Row(
                  children: [
                    Expanded(child: _headerTitle(columnIndex)),
                    if (_sortColumn == columnIndex)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Icon(
                          _sortAscending
                              ? Icons.arrow_upward
                              : Icons.arrow_downward,
                          size: 15,
                          color: scheme.onSurface,
                        ),
                      ),
                  ],
                ),
              ),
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
