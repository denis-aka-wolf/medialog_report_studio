import 'package:material_ui/material_ui.dart';

import '../../shared/widgets/copyable_error_panel.dart';

import '../../data/models/sql_query_result.dart';
import '../../data/services/sql_server_connection_service.dart';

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
  SqlQueryResult? _result;

  @override
  void didUpdateWidget(covariant SqlStudioPage oldWidget) {
    super.didUpdateWidget(oldWidget);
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
    return Padding(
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
                label: Text(_isExecuting ? 'Выполнение...' : 'Выполнить'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            flex: 5,
            child: Container(
              decoration: BoxDecoration(
                color:
                    isDark ? const Color(0xFF0D1522) : const Color(0xFF172235),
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
