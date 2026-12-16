import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/services.dart';

import '../../shared/widgets/copyable_error_panel.dart';

import '../../data/models/sql_query_result.dart';
import '../../data/services/sql_server_connection_service.dart';

enum TableSelectionBehavior { selectedOnly, selectTop1000, insertAtCursor }

const _tableSelectionBehaviorKey = 'sql_studio.table_selection_behavior';

class SqlStudioPage extends StatefulWidget {
  const SqlStudioPage({
    required this.service,
    required this.isConnected,
    required this.initialQuery,
    required this.queryRequestId,
    super.key,
  });

  final SqlServerConnectionService service;
  final bool isConnected;
  final String? initialQuery;
  final int queryRequestId;

  @override
  State<SqlStudioPage> createState() => _SqlStudioPageState();
}

class _SqlStudioPageState extends State<SqlStudioPage> {
  final _sqlController = TextEditingController(
    text: 'SELECT\n'
        '    @@SERVERNAME AS ServerName,\n'
        '    DB_NAME() AS DatabaseName,\n'
        '    SUSER_SNAME() AS LoginName;',
  );

  bool _isExecuting = false;
  String? _error;
  List<Map<String, dynamic>> _tables = const [];
  String? _selectedTableKey;
  TableSelectionBehavior _tableSelectionBehavior =
      TableSelectionBehavior.selectTop1000;
  SqlQueryResult? _result;

  @override
  void initState() {
    super.initState();
    _loadTableSelectionBehavior();
    if (widget.isConnected) _loadTables();
  }

  Future<void> _loadTableSelectionBehavior() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final value = preferences.getString(_tableSelectionBehaviorKey);
      if (!mounted) return;
      setState(() {
        _tableSelectionBehavior = TableSelectionBehavior.values.firstWhere(
          (behavior) => behavior.name == value,
          orElse: () => TableSelectionBehavior.selectTop1000,
        );
      });
    } catch (_) {
      // Keep the default behavior when preferences are unavailable.
    }
  }

  Future<void> _saveTableSelectionBehavior(
    TableSelectionBehavior behavior,
  ) async {
    setState(() => _tableSelectionBehavior = behavior);
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_tableSelectionBehaviorKey, behavior.name);
  }

  Future<void> _loadTables() async {
    try {
      final tables = await widget.service.getTables();
      if (!mounted) return;
      setState(() {
        _tables = tables;
        if (!_tables.any((table) => _tableKey(table) == _selectedTableKey)) {
          _selectedTableKey = null;
        }
      });
    } catch (_) {
      if (mounted) setState(() => _tables = const []);
    }
  }

  String _tableKey(Map<String, dynamic> table) =>
      '${table['TABLE_SCHEMA']}.${table['TABLE_NAME']}';

  void _selectTable(String? key) {
    if (key == null) return;
    final table = _tables.firstWhere((item) => _tableKey(item) == key);
    final schema = table['TABLE_SCHEMA'].toString();
    final name = table['TABLE_NAME'].toString();
    final qualifiedName = '[${schema.replaceAll(']', ']]')}].'
        '[${name.replaceAll(']', ']]')}]';
    setState(() => _selectedTableKey = key);

    switch (_tableSelectionBehavior) {
      case TableSelectionBehavior.selectedOnly:
        break;
      case TableSelectionBehavior.selectTop1000:
        final query = 'SELECT TOP (1000) * FROM $qualifiedName;';
        _sqlController.value = TextEditingValue(
          text: query,
          selection: TextSelection.collapsed(offset: query.length),
        );
        _error = null;
        _result = null;
        break;
      case TableSelectionBehavior.insertAtCursor:
        final selection = _sqlController.selection;
        final start =
            selection.start < 0 ? _sqlController.text.length : selection.start;
        final end = selection.end < 0 ? start : selection.end;
        final text =
            _sqlController.text.replaceRange(start, end, qualifiedName);
        _sqlController.value = TextEditingValue(
          text: text,
          selection:
              TextSelection.collapsed(offset: start + qualifiedName.length),
        );
    }
  }

  Future<void> _showSettings() async {
    var selected = _tableSelectionBehavior;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Настройки SQL Studio'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('При выборе таблицы в заголовке'),
                const SizedBox(height: 12),
                RadioGroup<TableSelectionBehavior>(
                  groupValue: selected,
                  onChanged: (value) {
                    if (value != null) {
                      setDialogState(() => selected = value);
                    }
                  },
                  child: Column(
                    children: [
                      RadioListTile<TableSelectionBehavior>(
                        value: TableSelectionBehavior.selectedOnly,
                        title: const Text('А. Только менять выбранную таблицу'),
                        subtitle: const Text('SQL-запрос остаётся без изменений.'),
                        contentPadding: EdgeInsets.zero,
                      ),
                      RadioListTile<TableSelectionBehavior>(
                        value: TableSelectionBehavior.selectTop1000,
                        title: const Text('Б. Подставлять SELECT TOP (1000)'),
                        subtitle: const Text(
                          'Заменять текст редактора готовым запросом.',
                        ),
                        contentPadding: EdgeInsets.zero,
                      ),
                      RadioListTile<TableSelectionBehavior>(
                        value: TableSelectionBehavior.insertAtCursor,
                        title: const Text(
                          'В. Вставлять имя таблицы в позицию курсора',
                        ),
                        subtitle: const Text(
                          'Вставляется полное имя [schema].[table].',
                        ),
                        contentPadding: EdgeInsets.zero,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () async {
                await _saveTableSelectionBehavior(selected);
                if (dialogContext.mounted) Navigator.pop(dialogContext);
              },
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void didUpdateWidget(covariant SqlStudioPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isConnected && !oldWidget.isConnected) _loadTables();
    if (!widget.isConnected && oldWidget.isConnected) {
      _tables = const [];
      _selectedTableKey = null;
    }
    if (widget.queryRequestId != oldWidget.queryRequestId &&
        widget.initialQuery != null) {
      _sqlController.value = TextEditingValue(
        text: widget.initialQuery!,
        selection: TextSelection.collapsed(
          offset: widget.initialQuery!.length,
        ),
      );
      _error = null;
      _result = null;
    }
  }

  @override
  void dispose() {
    _sqlController.dispose();
    super.dispose();
  }

  Future<void> _execute() async {
    if (!widget.isConnected || _isExecuting) return;

    final sql = _sqlController.text.trim();
    if (sql.isEmpty) {
      setState(() => _error = 'Введите SQL-запрос.');
      return;
    }

    setState(() {
      _isExecuting = true;
      _error = null;
      _result = null;
    });

    try {
      final result = await widget.service.executePreview(sql);
      if (!mounted) return;
      setState(() => _result = result);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _isExecuting = false);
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
            Row(
              children: [
                Text(
                  'SQL-запрос',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const Spacer(),
                SizedBox(
                  width: 250,
                  height: 38,
                  child: DropdownButtonFormField<String>(
                    key: ValueKey(_selectedTableKey),
                    initialValue: _selectedTableKey,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      isDense: true,
                      contentPadding:
                          EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      hintText: 'Выбрать таблицу',
                    ),
                    items: [
                      for (final table in _tables)
                        DropdownMenuItem<String>(
                          value: _tableKey(table),
                          child: Text(
                            _tableKey(table),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: widget.isConnected ? _selectTable : null,
                  ),
                ),
                IconButton(
                  tooltip: 'Настройки SQL Studio',
                  onPressed: _showSettings,
                  icon: const Icon(Icons.settings_outlined),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed:
                      !widget.isConnected || _isExecuting ? null : _execute,
                  icon: _isExecuting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.play_arrow),
                  label:
                      Text(_isExecuting ? 'Выполнение...' : 'Выполнить (F5)'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(
              flex: 5,
              child: Container(
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF0D1522)
                      : const Color(0xFF172235),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: isDark
                        ? const Color(0xFF34445A)
                        : const Color(0xFF293548),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: TextField(
                  controller: _sqlController,
                  enabled: widget.isConnected && !_isExecuting,
                  expands: true,
                  minLines: null,
                  maxLines: null,
                  keyboardType: TextInputType.multiline,
                  textAlignVertical: TextAlignVertical.top,
                  style: const TextStyle(
                    color: Color(0xFFE8EEF7),
                    fontFamily: 'Consolas',
                    fontSize: 14,
                    height: 1.5,
                  ),
                  cursorColor: const Color(0xFF60A5FA),
                  decoration: const InputDecoration(
                    contentPadding: EdgeInsets.all(18),
                    border: InputBorder.none,
                    hintText: 'Введите T-SQL...',
                    hintStyle: TextStyle(color: Color(0xFF9AAAC0)),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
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
            const SizedBox(height: 16),
            Row(
              children: [
                Text(
                  'Результат',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const Spacer(),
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
            ),
            const SizedBox(height: 10),
            Expanded(
              flex: 4,
              child: _buildResultArea(context),
            ),
          ],
        ),
      ),
    );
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
        Expanded(child: _ResultGrid(result: result)),
      ],
    );
  }
}

class _ResultGrid extends StatelessWidget {
  const _ResultGrid({required this.result});

  final SqlQueryResult result;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      clipBehavior: Clip.antiAlias,
      child: Scrollbar(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SingleChildScrollView(
            child: DataTable(
              headingRowColor: WidgetStateProperty.all(
                Theme.of(context).colorScheme.surfaceContainerHigh,
              ),
              headingRowHeight: 40,
              dataRowMinHeight: 36,
              dataRowMaxHeight: 56,
              columnSpacing: 24,
              columns: [
                for (final column in result.columns)
                  DataColumn(
                    label: Text(
                      column,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                    ),
                  ),
              ],
              rows: [
                for (final row in result.rows)
                  DataRow(
                    cells: [
                      for (final column in result.columns)
                        DataCell(
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 320),
                            child: SelectableText(
                              _displayValue(row[column]),
                              maxLines: 2,
                              style: const TextStyle(fontSize: 12),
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
