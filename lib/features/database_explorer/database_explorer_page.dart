import 'package:material_ui/material_ui.dart';

import '../../shared/widgets/copyable_error_panel.dart';

import '../../data/services/sql_server_connection_service.dart';

class DatabaseExplorerPage extends StatefulWidget {
  const DatabaseExplorerPage({
    required this.service,
    required this.isConnected,
    required this.onOpenQuery,
    required this.databaseChangeRequestId,
    super.key,
  });

  final SqlServerConnectionService service;
  final bool isConnected;
  final ValueChanged<String> onOpenQuery;
  final int databaseChangeRequestId;

  @override
  State<DatabaseExplorerPage> createState() => _DatabaseExplorerPageState();
}

class _DatabaseExplorerPageState extends State<DatabaseExplorerPage> {
  bool _isLoading = false;
  String? _error;
  String _currentDatabase = '';
  List<Map<String, dynamic>> _databases = [];
  List<Map<String, dynamic>> _tables = [];\n  List<Map<String, dynamic>> _indexes = [];\n  List<Map<String, dynamic>> _constraints = [];\n  List<Map<String, dynamic>> _foreignKeys = [];
  List<Map<String, dynamic>> _columns = [];
  String? _selectedSchema;
  String? _selectedTable;
  String _databaseSearch = '';
  String _objectSearch = '';
  String _columnSearch = '';

  @override
  void initState() {
    super.initState();
    if (widget.isConnected) _loadMetadata();
  }

  @override
  void didUpdateWidget(covariant DatabaseExplorerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isConnected && !oldWidget.isConnected) {
      _loadMetadata();
    }
    if (widget.databaseChangeRequestId != oldWidget.databaseChangeRequestId &&
        widget.isConnected) {
      _loadMetadata();
    }
    if (!widget.isConnected && oldWidget.isConnected) {
      setState(() {
        _databases = [];
        _tables = [];
        _columns = [];
        _currentDatabase = '';
        _selectedSchema = null;
        _selectedTable = null;
        _error = null;
      });
    }
  }

  Future<void> _loadMetadata() async {
    if (!widget.isConnected || _isLoading) return;

    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final currentDatabase = await widget.service.getCurrentDatabase();
      final databases = await widget.service.getDatabases();
      final tables = await widget.service.getDatabaseObjects();

      if (!mounted) return;
      setState(() {
        _currentDatabase = currentDatabase;
        _databases = databases;
        _tables = tables;
        _columns = [];
        _selectedSchema = null;
        _selectedTable = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _selectDatabase(String database) async {
    if (_isLoading || database == _currentDatabase) return;

    setState(() {
      _isLoading = true;
      _error = null;
      _columns = [];
      _selectedSchema = null;
      _selectedTable = null;
    });

    try {
      final currentDatabase = await widget.service.switchDatabase(database);

      if (!mounted) return;
      setState(() {
        _currentDatabase = currentDatabase;
        _tables = [];
      });

      final tables = await widget.service.getDatabaseObjects();
      if (!mounted) return;
      setState(() => _tables = tables);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _selectTable(
    String schema,
    String table,
  ) async {
    setState(() {
      _selectedSchema = schema;
      _selectedTable = table;
      _columns = [];
      _error = null;
    });

    try {
      final columns = await widget.service.getColumns(
        schema: schema,
        table: table,
      );
      if (!mounted) return;
      setState(() => _columns = columns);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    }
  }

  dynamic _value(Map<String, dynamic> row, String name) {
    for (final entry in row.entries) {
      if (entry.key.toLowerCase() == name.toLowerCase()) {
        return entry.value;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (!widget.isConnected) {
      return const Center(
        child: Text('Сначала установите подключение к SQL Server.'),
      );
    }

    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                'Обозреватель объектов',
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(width: 14),
              if (_currentDatabase.isNotEmpty)
                Chip(
                  avatar: const Icon(Icons.storage_outlined, size: 16),
                  label: Text(_currentDatabase),
                  visualDensity: VisualDensity.compact,
                ),
              const Spacer(),
              IconButton(
                tooltip: 'Обновить метаданные',
                onPressed: _isLoading ? null : _loadMetadata,
                icon: _isLoading
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: CopyableErrorPanel(
                message: _error!,
                compact: true,
              ),
            ),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 270,
                  child: _DatabaseList(
                    databases: _databases,
                    currentDatabase: _currentDatabase,
                    valueOf: _value,
                    onSelect: _selectDatabase,
                    isLoading: _isLoading,
                    searchText: _databaseSearch,
                    onSearchChanged: (value) =>
                        setState(() => _databaseSearch = value),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 3,
                  child: _ObjectList(
                    tables: _tables,
                    selectedSchema: _selectedSchema,
                    selectedTable: _selectedTable,
                    valueOf: _value,
                    onSelect: _selectTable,
                    onOpenQuery: widget.onOpenQuery,
                    searchText: _objectSearch,
                    onSearchChanged: (value) =>
                        setState(() => _objectSearch = value),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 3,
                  child: _ColumnList(
                    schema: _selectedSchema,
                    table: _selectedTable,
                    columns: _columns,
                    valueOf: _value,
                    searchText: _columnSearch,
                    onSearchChanged: (value) =>
                        setState(() => _columnSearch = value),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Выберите базу данных слева, чтобы переключить активную базу подключения '
            'и загрузить её таблицы, представления и колонки.',
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class _DatabaseList extends StatelessWidget {
  const _DatabaseList({
    required this.databases,
    required this.currentDatabase,
    required this.valueOf,
    required this.onSelect,
    required this.isLoading,
    required this.searchText,
    required this.onSearchChanged,
  });

  final List<Map<String, dynamic>> databases;
  final String currentDatabase;
  final dynamic Function(Map<String, dynamic>, String) valueOf;
  final ValueChanged<String> onSelect;
  final bool isLoading;
  final String searchText;
  final ValueChanged<String> onSearchChanged;

  @override
  Widget build(BuildContext context) {
    final query = searchText.trim().toLowerCase();
    final filteredDatabases = databases.where((row) {
      final name = valueOf(row, 'name')?.toString() ?? '';
      final state = valueOf(row, 'state_desc')?.toString() ?? '';
      return query.isEmpty ||
          name.toLowerCase().contains(query) ||
          state.toLowerCase().contains(query);
    }).toList();

    return _ExplorerPanel(
      title: 'Базы данных',
      count: filteredDatabases.length,
      searchHint: 'Поиск базы данных...',
      searchText: searchText,
      onSearchChanged: onSearchChanged,
      child: ListView.builder(
        itemCount: filteredDatabases.length,
        itemBuilder: (context, index) {
          final row = filteredDatabases[index];
          final name = valueOf(row, 'name')?.toString() ?? '';
          final state = valueOf(row, 'state_desc')?.toString() ?? '';
          final isCurrent = name == currentDatabase;

          return ListTile(
            dense: true,
            selected: isCurrent,
            leading: Icon(
              Icons.storage_outlined,
              size: 18,
              color: isCurrent
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            title: Text(
              name,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w400,
              ),
            ),
            subtitle: Text(state, style: const TextStyle(fontSize: 10)),
            selectedTileColor: Theme.of(context).colorScheme.primaryContainer,
            enabled: !isLoading && state.toUpperCase() == 'ONLINE',
            onTap:
                state.toUpperCase() == 'ONLINE' ? () => onSelect(name) : null,
          );
        },
      ),
    );
  }
}

class _ObjectList extends StatelessWidget {
  const _ObjectList({
    required this.tables,
    required this.selectedSchema,
    required this.selectedTable,
    required this.valueOf,
    required this.onSelect,
    required this.onOpenQuery,
    required this.searchText,
    required this.onSearchChanged,
  });

  final List<Map<String, dynamic>> tables;
  final String? selectedSchema;
  final String? selectedTable;
  final dynamic Function(Map<String, dynamic>, String) valueOf;
  final void Function(String schema, String table) onSelect;
  final ValueChanged<String> onOpenQuery;
  final String searchText;
  final ValueChanged<String> onSearchChanged;

  @override
  Widget build(BuildContext context) {
    final query = searchText.trim().toLowerCase();
    final filteredTables = tables.where((row) {
      final schema = valueOf(row, 'schema_name')?.toString() ?? '';
      final table = valueOf(row, 'object_name')?.toString() ?? '';
      final type = valueOf(row, 'object_type_desc')?.toString() ?? '';
      return query.isEmpty ||
          table.toLowerCase().contains(query) ||
          schema.toLowerCase().contains(query) ||
          type.toLowerCase().contains(query);
    }).toList();

    return _ExplorerPanel(
      title: 'Объекты базы данных',
      count: filteredTables.length,
      searchHint: 'Поиск таблицы или представления...',
      searchText: searchText,
      onSearchChanged: onSearchChanged,
      child: ListView.builder(
        itemCount: filteredTables.length,
        itemBuilder: (context, index) {
          final row = filteredTables[index];
          final schema = valueOf(row, 'TABLE_SCHEMA')?.toString() ?? '';
          final table = valueOf(row, 'TABLE_NAME')?.toString() ?? '';
          final type = valueOf(row, 'TABLE_TYPE')?.toString() ?? '';
          final selected = schema == selectedSchema && table == selectedTable;

          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onSecondaryTapDown: (details) async {
              final action = await showMenu<String>(
                context: context,
                position: RelativeRect.fromLTRB(
                  details.globalPosition.dx,
                  details.globalPosition.dy,
                  MediaQuery.of(context).size.width - details.globalPosition.dx,
                  MediaQuery.of(context).size.height -
                      details.globalPosition.dy,
                ),
                items: [
                  const PopupMenuItem(
                    value: 'select1000',
                    child: Row(
                      children: [
                        Icon(Icons.table_rows_outlined, size: 18),
                        SizedBox(width: 10),
                        Text('Выбрать первые 1000'),
                      ],
                    ),
                  ),
                  if (!type.toUpperCase().contains('VIEW'))
                    const PopupMenuItem(
                      value: 'edit1',
                      child: Row(
                        children: [
                          Icon(Icons.edit_outlined, size: 18),
                          SizedBox(width: 10),
                          Text('Изменить первые 1'),
                        ],
                      ),
                    ),
                ],
              );
              if (action == null) return;
              final escapedSchema = schema.replaceAll(']', ']]');
              final escapedTable = table.replaceAll(']', ']]');
              final limit = action == 'select1000' ? 1000 : 1;
              onOpenQuery(
                'SELECT TOP ($limit) *\n'
                'FROM [$escapedSchema].[$escapedTable];',
              );
            },
            child: ListTile(
              dense: true,
              selected: selected,
              selectedTileColor: Theme.of(context).colorScheme.primaryContainer,
              leading: Icon(
                type.toUpperCase().contains('VIEW')
                    ? Icons.visibility_outlined
                    : Icons.table_chart_outlined,
                size: 18,
              ),
              title: Text(
                table,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
              subtitle: Text(schema, style: const TextStyle(fontSize: 10)),
              onTap: () => onSelect(schema, table),
            ),
          );
        },
      ),
    );
  }
}

class _ColumnList extends StatelessWidget {
  const _ColumnList({
    required this.schema,
    required this.table,
    required this.columns,
    required this.valueOf,
    required this.searchText,
    required this.onSearchChanged,
  });

  final String? schema;
  final String? table;
  final List<Map<String, dynamic>> columns;
  final dynamic Function(Map<String, dynamic>, String) valueOf;
  final String searchText;
  final ValueChanged<String> onSearchChanged;

  @override
  Widget build(BuildContext context) {
    final query = searchText.trim().toLowerCase();
    final filteredColumns = columns.where((row) {
      final name = valueOf(row, 'COLUMN_NAME')?.toString() ?? '';
      final type = valueOf(row, 'DATA_TYPE')?.toString() ?? '';
      return query.isEmpty ||
          name.toLowerCase().contains(query) ||
          type.toLowerCase().contains(query);
    }).toList();

    return _ExplorerPanel(
      title: table == null ? 'Сведения об объекте' : '$schema.$table',
      count: filteredColumns.length,
      searchHint: 'Поиск колонки...',
      searchText: searchText,
      onSearchChanged: onSearchChanged,
      child: table == null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Text(
                  'Выберите таблицу или представление',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
              ),
            )
          : ListView(
              children: [
                if (indexes.isNotEmpty)
                  ListTile(dense: true, leading: const Icon(Icons.account_tree_outlined, size: 17), title: Text('Индексы (${indexes.length})', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
                for (final item in indexes)
                  ListTile(dense: true, title: Text(valueOf(item, 'index_name')?.toString() ?? '', style: const TextStyle(fontSize: 11)), subtitle: Text('${valueOf(item, 'index_type')} · ${valueOf(item, 'column_name')}', style: const TextStyle(fontSize: 10))),
                if (constraints.isNotEmpty)
                  ListTile(dense: true, leading: const Icon(Icons.rule_outlined, size: 17), title: Text('Ограничения (${constraints.length})', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
                for (final item in constraints)
                  ListTile(dense: true, title: Text(valueOf(item, 'constraint_name')?.toString() ?? '', style: const TextStyle(fontSize: 11)), subtitle: Text('${valueOf(item, 'constraint_type')} · ${valueOf(item, 'column_name') ?? ''}', style: const TextStyle(fontSize: 10))),
                if (foreignKeys.isNotEmpty)
                  ListTile(dense: true, leading: const Icon(Icons.link, size: 17), title: Text('Внешние ключи (${foreignKeys.length})', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
                for (final item in foreignKeys)
                  ListTile(dense: true, title: Text(valueOf(item, 'foreign_key_name')?.toString() ?? '', style: const TextStyle(fontSize: 11)), subtitle: Text('${valueOf(item, 'column_name')} → ${valueOf(item, 'referenced_schema')}.${valueOf(item, 'referenced_object')}', style: const TextStyle(fontSize: 10))),
                const Divider(),
                for (final row in filteredColumns)
                  ListTile(dense: true, leading: const Icon(Icons.view_column_outlined, size: 17), title: Text(valueOf(row, 'COLUMN_NAME')?.toString() ?? '', style: const TextStyle(fontSize: 12)), subtitle: Text('${valueOf(row, 'DATA_TYPE')} · ${valueOf(row, 'IS_NULLABLE')}', style: const TextStyle(fontSize: 10))),
              ],
            ),
    );
  }
}

class _ExplorerSearchField extends StatefulWidget {
  const _ExplorerSearchField({
    required this.hintText,
    required this.value,
    required this.onChanged,
  });

  final String hintText;
  final String value;
  final ValueChanged<String> onChanged;

  @override
  State<_ExplorerSearchField> createState() => _ExplorerSearchFieldState();
}

class _ExplorerSearchFieldState extends State<_ExplorerSearchField> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.value);
  }

  @override
  void didUpdateWidget(covariant _ExplorerSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != _controller.text) {
      _controller.value = TextEditingValue(
        text: widget.value,
        selection: TextSelection.collapsed(offset: widget.value.length),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _controller,
      onChanged: widget.onChanged,
      style: const TextStyle(fontSize: 12),
      decoration: InputDecoration(
        hintText: widget.hintText,
        prefixIcon: const Icon(Icons.search, size: 17),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 10,
          vertical: 9,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(7),
        ),
      ),
    );
  }
}

class _ExplorerPanel extends StatelessWidget {
  const _ExplorerPanel({
    required this.title,
    required this.count,
    required this.child,
    required this.searchHint,
    required this.searchText,
    required this.onSearchChanged,
  });

  final String title;
  final int count;
  final Widget child;
  final String searchHint;
  final String searchText;
  final ValueChanged<String> onSearchChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(9),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
            color: Theme.of(context).colorScheme.surfaceContainer,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
                ),
                Text(
                  count.toString(),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
            child: _ExplorerSearchField(
              hintText: searchHint,
              value: searchText,
              onChanged: onSearchChanged,
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: Material(
              color: Theme.of(context).colorScheme.surface,
              child: child,
            ),
          ),
        ],
      ),
    );
  }
}
