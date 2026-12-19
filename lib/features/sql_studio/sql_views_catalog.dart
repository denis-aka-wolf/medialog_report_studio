import 'dart:async';

import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../data/models/sql_query_result.dart';
import '../../data/repositories/sql_studio_repository.dart';
import '../../data/services/sql_server_connection_service.dart';

class SqlViewsCatalog extends StatefulWidget {
  const SqlViewsCatalog({
    required this.repository,
    required this.service,
    required this.isConnected,
    required this.onOpenSql,
    super.key,
  });

  final SqlStudioRepository repository;
  final SqlServerConnectionService service;
  final bool isConnected;
  final ValueChanged<String> onOpenSql;

  @override
  State<SqlViewsCatalog> createState() => _SqlViewsCatalogState();
}

class _SqlViewsCatalogState extends State<SqlViewsCatalog> {
  String _kind = 'sql';
  String _search = '';
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _sqlViews = [];
  List<Map<String, dynamic>> _visualViews = [];
  final Map<int, List<Map<String, dynamic>>> _previewRows = {};
  final Map<int, List<Map<String, dynamic>>> _sqlPreviewRows = {};
  final Set<int> _running = {};
  Timer? _searchDebounce;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final generation = ++_loadGeneration;
    if (!_loading && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final results = await Future.wait([
        widget.repository.loadSqlViews(search: _search),
        widget.repository.loadVisualViews(search: _search),
      ]);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _sqlViews = results[0];
        _visualViews = results[1];
        _loading = false;
      });
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _loadGeneration++;
    super.dispose();
  }

  String _s(Map<String, dynamic> row, String key) => row[key]?.toString() ?? '';
  int _id(Map<String, dynamic> row) => int.tryParse('${row['id']}') ?? 0;
  bool _favorite(Map<String, dynamic> row) =>
      row['is_favorite'] == 1 || row['is_favorite'] == true;

  Future<void> _edit({Map<String, dynamic>? row, required bool visual}) async {
    final title =
        TextEditingController(text: row == null ? '' : _s(row, 'title'));
    final description =
        TextEditingController(text: row == null ? '' : _s(row, 'description'));
    final category = TextEditingController(
      text: row == null ? 'Общие' : _s(row, 'category'),
    );
    final sql = TextEditingController(
      text: row == null
          ? 'SELECT TOP (100) * FROM [dbo].[TableName];'
          : _s(row, visual ? 'source_sql' : 'sql_text'),
    );
    final config = TextEditingController(
      text: row == null
          ? '{"x":"category","y":"value","aggregate":"sum"}'
          : _s(row, 'config_json'),
    );
    var type = row == null ? 'table' : _s(row, 'visualization_type');
    var favorite = row != null && _favorite(row);
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          title: Text(
            row == null
                ? (visual
                    ? 'Новое визуальное представление'
                    : 'Новое SQL-представление')
                : 'Изменить представление',
          ),
          content: SizedBox(
            width: 560,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: title,
                    decoration: const InputDecoration(labelText: 'Название'),
                  ),
                  TextField(
                    controller: description,
                    decoration: const InputDecoration(labelText: 'Описание'),
                  ),
                  TextField(
                    controller: category,
                    decoration: const InputDecoration(labelText: 'Категория'),
                  ),
                  if (visual)
                    DropdownButtonFormField<String>(
                      initialValue: type,
                      decoration:
                          const InputDecoration(labelText: 'Тип визуализации'),
                      items: const [
                        DropdownMenuItem(
                          value: 'table',
                          child: Text('Таблица'),
                        ),
                        DropdownMenuItem(
                          value: 'bar',
                          child: Text('Столбчатая диаграмма'),
                        ),
                        DropdownMenuItem(
                          value: 'line',
                          child: Text('График'),
                        ),
                        DropdownMenuItem(
                          value: 'pivot',
                          child: Text('Сводная таблица'),
                        ),
                      ],
                      onChanged: (value) =>
                          refresh(() => type = value ?? 'table'),
                    ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: sql,
                    minLines: 5,
                    maxLines: 10,
                    style: const TextStyle(fontFamily: 'monospace'),
                    decoration: InputDecoration(
                      labelText: visual ? 'SQL-источник данных' : 'SQL-код',
                      alignLabelWithHint: true,
                    ),
                  ),
                  if (visual)
                    TextField(
                      controller: config,
                      minLines: 2,
                      maxLines: 5,
                      style: const TextStyle(fontFamily: 'monospace'),
                      decoration: const InputDecoration(
                        labelText: 'Конфигурация JSON',
                        helperText:
                            'Для графиков: x, y, aggregate. Для таблицы и сводной: параметры отображения.',
                      ),
                    ),
                  CheckboxListTile(
                    value: favorite,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Избранное'),
                    onChanged: (value) =>
                        refresh(() => favorite = value ?? false),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
    if (saved == true &&
        title.text.trim().isNotEmpty &&
        sql.text.trim().isNotEmpty) {
      try {
        if (visual) {
          final decodedConfig = jsonDecode(config.text);
          if (decodedConfig is! Map<String, dynamic>) {
            throw const FormatException('Конфигурация должна быть JSON-объектом.');
          }
          await widget.repository.saveVisualView(
            id: row == null ? null : _id(row),
            title: title.text.trim(),
            description: description.text.trim(),
            category:
                category.text.trim().isEmpty ? 'Общие' : category.text.trim(),
            visualizationType: type,
            sourceSql: sql.text.trim(),
            configJson: config.text,
            favorite: favorite,
          );
        } else {
          await widget.repository.saveSqlView(
            id: row == null ? null : _id(row),
            title: title.text.trim(),
            description: description.text.trim(),
            category:
                category.text.trim().isEmpty ? 'Общие' : category.text.trim(),
            sqlText: sql.text.trim(),
            favorite: favorite,
          );
        }
        await _reload();
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Не удалось сохранить: $error')),
          );
        }
      }
    }
    title.dispose();
    description.dispose();
    category.dispose();
    sql.dispose();
    config.dispose();
  }

  Future<void> _runVisual(Map<String, dynamic> row) async {
    final id = _id(row);
    if (!widget.isConnected || _running.contains(id)) return;
    setState(() => _running.add(id));
    try {
      final result = await widget.service
          .executeScript(_s(row, 'source_sql'), maxRowsPerResultSet: 500);
      if (!mounted) return;
      final dataSet = result.allResultSets.firstWhere(
        (set) => set.columns.isNotEmpty,
        orElse: () => const SqlResultSet(columns: [], rows: []),
      );
      setState(() => _previewRows[id] = dataSet.rows);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка выполнения: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _running.remove(id));
    }
  }

  Future<void> _toggleFavorite(Map<String, dynamic> row, bool visual) async {
    final id = _id(row);
    if (visual) {
      await widget.repository.toggleVisualViewFavorite(id, !_favorite(row));
    } else {
      await widget.repository.toggleSqlViewFavorite(id, !_favorite(row));
    }
    await _reload();
  }

  Future<void> _delete(Map<String, dynamic> row, bool visual) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Удалить представление?'),
        content:
            Text('«${_s(row, 'title')}» будет удалено из локального каталога.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (yes == true) {
      if (visual) {
        await widget.repository.deleteVisualView(_id(row));
      } else {
        await widget.repository.deleteSqlView(_id(row));
      }
      await _reload();
    }
  }

  Future<void> _runSqlView(Map<String, dynamic> row) async {
    final id = _id(row);
    if (!widget.isConnected || _running.contains(-id)) return;
    setState(() => _running.add(-id));
    try {
      final result = await widget.service
          .executeScript(_s(row, 'sql_text'), maxRowsPerResultSet: 500);
      if (!mounted) return;
      final dataSet = result.allResultSets.firstWhere(
        (set) => set.columns.isNotEmpty,
        orElse: () => const SqlResultSet(columns: [], rows: []),
      );
      setState(() => _sqlPreviewRows[id] = dataSet.rows);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка выполнения: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _running.remove(-id));
    }
  }

  Widget _rowsTable(List<Map<String, dynamic>> rows) {
    if (rows.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(10),
        child: Text('Запрос не вернул строк.'),
      );
    }
    final columns = rows.first.keys.toList();
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        columns:
            columns.map((column) => DataColumn(label: Text(column))).toList(),
        rows: rows.take(100).map((row) {
          return DataRow(
            cells: columns.map((column) {
              return DataCell(SelectableText('${row[column] ?? 'NULL'}'));
            }).toList(),
          );
        }).toList(),
      ),
    );
  }

  Widget _sqlCard(Map<String, dynamic> row) {
    final id = _id(row);
    final preview = _sqlPreviewRows[id];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.code),
              title: Text(
                _s(row, 'title'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${_s(row, 'category')} · ${_s(row, 'description')}\n${_s(row, 'sql_text').replaceAll(RegExp(r'\s+'), ' ')}',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              isThreeLine: true,
              trailing: PopupMenuButton<String>(
                onSelected: (action) {
                  if (action == 'edit') _edit(row: row, visual: false);
                  if (action == 'delete') _delete(row, false);
                  if (action == 'favorite') _toggleFavorite(row, false);
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'edit', child: Text('Изменить')),
                  PopupMenuItem(
                    value: 'favorite',
                    child: Text(
                      _favorite(row) ? 'Убрать из избранного' : 'В избранное',
                    ),
                  ),
                  const PopupMenuItem(value: 'delete', child: Text('Удалить')),
                ],
              ),
            ),
            Row(
              children: [
                FilledButton.tonalIcon(
                  onPressed: widget.isConnected && !_running.contains(-id)
                      ? () => _runSqlView(row)
                      : null,
                  icon: _running.contains(-id)
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.play_arrow),
                  label: const Text('Запустить'),
                ),
                const SizedBox(width: 8),
                TextButton.icon(
                  onPressed: () => widget.onOpenSql(_s(row, 'sql_text')),
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Открыть в редакторе'),
                ),
              ],
            ),
            if (preview != null) _rowsTable(preview),
          ],
        ),
      ),
    );
  }

  Widget _visualCard(Map<String, dynamic> row) {
    final id = _id(row);
    final rows = _previewRows[id];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                _s(row, 'visualization_type') == 'table'
                    ? Icons.table_chart
                    : _s(row, 'visualization_type') == 'pivot'
                        ? Icons.table_view
                        : Icons.bar_chart,
              ),
              title: Text(_s(row, 'title')),
              subtitle: Text(
                '${_s(row, 'category')} · ${_s(row, 'visualization_type')} · ${_s(row, 'description')}',
              ),
              trailing: PopupMenuButton<String>(
                onSelected: (action) {
                  if (action == 'edit') _edit(row: row, visual: true);
                  if (action == 'delete') _delete(row, true);
                  if (action == 'favorite') _toggleFavorite(row, true);
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'edit', child: Text('Изменить')),
                  PopupMenuItem(
                    value: 'favorite',
                    child: Text(
                      _favorite(row) ? 'Убрать из избранного' : 'В избранное',
                    ),
                  ),
                  const PopupMenuItem(value: 'delete', child: Text('Удалить')),
                ],
              ),
            ),
            Row(
              children: [
                FilledButton.tonalIcon(
                  onPressed: widget.isConnected && !_running.contains(id)
                      ? () => _runVisual(row)
                      : null,
                  icon: _running.contains(id)
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.play_arrow),
                  label: const Text('Построить'),
                ),
                const SizedBox(width: 8),
                TextButton.icon(
                  onPressed: () => widget.onOpenSql(_s(row, 'source_sql')),
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Открыть SQL'),
                ),
              ],
            ),
            if (rows != null) _visualResult(row, rows),
          ],
        ),
      ),
    );
  }

  Widget _visualResult(
    Map<String, dynamic> view,
    List<Map<String, dynamic>> rows,
  ) {
    if (rows.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(12),
        child: Text('Запрос не вернул строк.'),
      );
    }
    final type = _s(view, 'visualization_type');
    Map<String, dynamic> config = {};
    try {
      config = jsonDecode(_s(view, 'config_json')) as Map<String, dynamic>;
    } catch (_) {}
    if (type == 'pivot') {
      final rowKey = config['x']?.toString() ?? rows.first.keys.first;
      final columnKey = config['series']?.toString() ??
          (rows.first.keys.length > 2
              ? rows.first.keys.elementAt(1)
              : rows.first.keys.first);
      final valueKey = config['y']?.toString() ?? rows.first.keys.last;
      final aggregate = config['aggregate']?.toString() ?? 'sum';
      final available = rows.first.keys.toSet();
      final missing = [rowKey, columnKey, valueKey]
          .where((key) => !available.contains(key))
          .toList();
      if (missing.isNotEmpty) {
        return Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            'В конфигурации указаны отсутствующие поля: ${missing.join(', ')}. '
            'Доступные поля: ${available.join(', ')}.',
          ),
        );
      }
      final rowNames = <String>{};
      final columnNames = <String>{};
      final values = <String, Map<String, List<double>>>{};
      for (final item in rows) {
        final rowName = '${item[rowKey] ?? 'NULL'}';
        final columnName = '${item[columnKey] ?? 'NULL'}';
        final value = double.tryParse('${item[valueKey]}') ?? 0;
        rowNames.add(rowName);
        columnNames.add(columnName);
        (values[rowName] ??= {})[columnName] = [
          ...(values[rowName]?[columnName] ?? <double>[]),
          value,
        ];
      }
      final orderedRows = rowNames.toList()..sort();
      final orderedColumns = columnNames.toList()..sort();
      double aggregateValues(List<double> values) {
        if (values.isEmpty) return 0;
        if (aggregate == 'count') return values.length.toDouble();
        if (aggregate == 'avg') {
          return values.reduce((a, b) => a + b) / values.length;
        }
        if (aggregate == 'min') {
          return values.reduce((a, b) => a < b ? a : b);
        }
        if (aggregate == 'max') {
          return values.reduce((a, b) => a > b ? a : b);
        }
        return values.fold<double>(0, (a, b) => a + b);
      }

      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          columns: [
            DataColumn(label: Text(rowKey)),
            ...orderedColumns.map((value) => DataColumn(label: Text(value))),
          ],
          rows: orderedRows.map((rowName) {
            return DataRow(
              cells: [
                DataCell(Text(rowName)),
                ...orderedColumns.map((columnName) {
                  final valuesForCell = values[rowName]?[columnName] ?? [];
                  return DataCell(
                    Text(aggregateValues(valuesForCell).toStringAsFixed(2)),
                  );
                }),
              ],
            );
          }).toList(),
        ),
      );
    }
    if (type == 'table') {
      final columns = rows.first.keys.toList();
      final visibleRows = rows.take(100).toList();
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          columns:
              columns.map((column) => DataColumn(label: Text(column))).toList(),
          rows: visibleRows.map((row) {
            return DataRow(
              cells: columns.map((column) {
                return DataCell(
                  SelectableText('${row[column] ?? 'NULL'}'),
                );
              }).toList(),
            );
          }).toList(),
        ),
      );
    }
    final yKey = config['y']?.toString() ?? rows.first.keys.last;
    final xKey = config['x']?.toString() ?? rows.first.keys.first;
    final available = rows.first.keys.toSet();
    if (!available.contains(xKey) || !available.contains(yKey)) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          'Не найдены поля X/Y в результате. Доступные поля: ${available.join(', ')}.',
        ),
      );
    }
    final chartRows = <Map<String, dynamic>>[];
    final numeric = <double>[];
    for (final row in rows) {
      final value = double.tryParse('${row[yKey]}');
      if (value == null) continue;
      chartRows.add(row);
      numeric.add(value);
    }
    if (numeric.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(12),
        child: Text('Для диаграммы поле Y должно содержать числовые значения.'),
      );
    }
    final maxValue = numeric.fold<double>(0, (a, b) => b.abs() > a ? b.abs() : a);
    if (type == 'line') {
      return SizedBox(
        height: 190,
        child: CustomPaint(
          painter: _SqlLineChartPainter(
            numeric,
            Theme.of(context).colorScheme.primary,
          ),
          child: const SizedBox.expand(),
        ),
      );
    }
    return SizedBox(
      height: 190,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var index = 0; index < numeric.length && index < 30; index++)
            Expanded(
              child: Tooltip(
                message: '${chartRows[index][xKey]}: ${numeric[index]}',
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Container(
                    height: maxValue <= 0 ? 2 : 150 * numeric[index].abs() / maxValue,
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primary,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(3),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = _kind == 'sql' ? _sqlViews : _visualViews;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 8),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  'Представления',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              IconButton(
                tooltip: 'Обновить',
                onPressed: _reload,
                icon: const Icon(Icons.refresh, size: 18),
              ),
              IconButton(
                tooltip: 'Создать',
                onPressed: () => _edit(visual: _kind == 'visual'),
                icon: const Icon(Icons.add, size: 18),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: SegmentedButton<String>(
            segments: const [
              ButtonSegment(
                value: 'sql',
                label: Text('SQL-запросы'),
                icon: Icon(Icons.code),
              ),
              ButtonSegment(
                value: 'visual',
                label: Text('Визуальные'),
                icon: Icon(Icons.bar_chart),
              ),
            ],
            selected: {_kind},
            onSelectionChanged: (value) => setState(() => _kind = value.first),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(10),
          child: TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Поиск по названию, категории и SQL',
              isDense: true,
            ),
            onChanged: (value) {
              _search = value;
              _searchDebounce?.cancel();
              _searchDebounce = Timer(
                const Duration(milliseconds: 300),
                _reload,
              );
            },
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (_loading)
          const Expanded(child: Center(child: CircularProgressIndicator()))
        else if (items.isEmpty)
          Expanded(
            child: Center(
              child: Text(
                _kind == 'sql'
                    ? 'Сохранённых пользовательских SQL-запросов пока нет. Серверные VIEW находятся в разделе «Обозреватель БД».'
                    : 'Визуальных представлений пока нет. Создайте первое представление кнопкой «Создать».',
              ),
            ),
          )
        else
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(bottom: 12),
              children: [
                for (final category in (items
                    .map(
                      (row) => _s(row, 'category').isEmpty
                          ? 'Общие'
                          : _s(row, 'category'),
                    )
                    .toSet()
                    .toList()
                  ..sort()))
                  ExpansionTile(
                    initiallyExpanded: true,
                    leading: const Icon(Icons.folder_outlined, size: 18),
                    title: Text(
                      category,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    children: [
                      for (final row in items.where(
                        (item) =>
                            (_s(item, 'category').isEmpty
                                ? 'Общие'
                                : _s(item, 'category')) ==
                            category,
                      ))
                        _kind == 'sql' ? _sqlCard(row) : _visualCard(row),
                    ],
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _SqlLineChartPainter extends CustomPainter {
  const _SqlLineChartPainter(this.values, this.color);
  final List<double> values;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    final maxValue = values.fold<double>(0, (a, b) => b > a ? b : a);
    final minValue = values.fold<double>(values.first, (a, b) => b < a ? b : a);
    final range =
        (maxValue - minValue).abs() < 0.000001 ? 1.0 : maxValue - minValue;
    final line = Paint()
      ..color = color
      ..strokeWidth = 2.2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final dot = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final path = Path();
    for (var i = 0; i < values.length && i < 100; i++) {
      final x = values.length <= 1
          ? size.width / 2
          : size.width * i / (values.length - 1);
      final y = size.height -
          12 -
          ((values[i] - minValue) / range) * (size.height - 24);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
      canvas.drawCircle(Offset(x, y), 3, dot);
    }
    canvas.drawPath(path, line);
  }

  @override
  bool shouldRepaint(covariant _SqlLineChartPainter oldDelegate) =>
      oldDelegate.values != values || oldDelegate.color != color;
}
