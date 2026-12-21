import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/services/sql_server_connection_service.dart';
import '../../data/database/sql_studio_database.dart';
import '../../data/repositories/sql_server_metadata_repository.dart';
import '../../shared/widgets/copyable_error_panel.dart';
import '../../theme/app_theme_extensions.dart';

class DatabaseExplorerPage extends StatefulWidget {
  const DatabaseExplorerPage({
    required this.service,
    required this.isConnected,
    this.isActive = true,
    this.onDatabaseChanged,
    this.onPropertiesChanged,
    required this.onOpenQuery,
    required this.databaseChangeRequestId,
    super.key,
  });

  final SqlServerConnectionService service;
  final bool isConnected;
  final bool isActive;
  final ValueChanged<String>? onDatabaseChanged;
  final VoidCallback? onPropertiesChanged;
  final ValueChanged<String> onOpenQuery;
  final int databaseChangeRequestId;

  @override
  State<DatabaseExplorerPage> createState() => DatabaseExplorerPageState();
}

class DatabaseExplorerPageState extends State<DatabaseExplorerPage> {
  bool _loading = false;
  String? _error;
  String _database = '';
  String _server = '';
  String? _schema;
  String? _object;
  String _objectType = '';
  final String _databaseSearch = '';
  String _objectSearch = '';
  final TextEditingController _objectSearchController =
      TextEditingController();
  final String _detailSearch = '';
  List<Map<String, dynamic>> _databases = [];
  List<Map<String, dynamic>> _objects = [];
  Map<String, Map<String, List<Map<String, dynamic>>>>
      _objectCategoriesBySchema = {};
  List<Map<String, dynamic>> _columns = [];
  final Map<String, List<Map<String, dynamic>>> _catalogColumnsByObject = {};
  final Set<String> _expandedTabularObjects = {};
  final Set<String> _catalogColumnLoading = {};
  Map<String, dynamic>? _selectedColumn;
  List<Map<String, dynamic>> _columnUsage = [];
  bool _columnUsageLoading = false;
  bool _columnUsageLoaded = false;
  String? _columnUsageError;
  List<Map<String, dynamic>> _indexes = [];
  List<Map<String, dynamic>> _constraints = [];
  List<Map<String, dynamic>> _foreignKeys = [];
  List<Map<String, dynamic>> _dependencies = [];
  String? _definition;
  final Map<String, List<Map<String, dynamic>>> _objectAuxiliary = {};
  final Set<String> _auxiliaryLoadingTabs = {};
  bool _detailLoading = false;
  bool _extendedDetailsLoading = false;
  bool _extendedDetailsLoaded = false;
  bool _skipNextDatabaseChangeReload = false;
  Timer? _metadataRefreshTimer;
  Timer? _descriptionCheckTimer;
  bool _descriptionCheckRunning = false;
  bool _manualDescriptionCheckPending = false;
  bool _descriptionSettingsLoaded = false;
  bool _descriptionCheckEnabled = true;
  int _descriptionCheckIntervalHours = 168;
  final Map<String, SqlMetadataSnapshot> _ramMetadata = {};
  final Map<String, ({Map<String, dynamic> details, DateTime syncedAt})>
      _ramObjectDetails = {};
  String _metadataMode = 'ram';
  bool _autoMetadataRefresh = true;
  int _metadataIntervalSeconds = 300;
  DateTime? _lastMetadataSync;
  bool _metadataRefreshing = false;
  bool _metadataHydrationRunning = false;
  bool _metadataHydrationRequested = false;
  bool _metadataHydrationForceRequested = false;
  DateTime? _metadataHydrationPauseUntil;
  Future<void>? _activeObjectHydration;
  double _catalogWidth = 320;
  bool _catalogVisible = true;
  int _dataPageIndex = 0;
  int _dataPageSize = 50;
  int _dataTotalRows = 0;
  String _dataFilter = '';
  String? _dataSortColumn;
  bool _dataSortDescending = false;
  final Map<String, double> _dataColumnWidths = {};
  bool _dataPageLoading = false;
  List<Map<String, dynamic>> _databasePrincipals = [];
  List<Map<String, dynamic>> _userDefinedTypes = [];
  bool _catalogPrincipalsLoaded = false;
  bool _catalogTypesLoaded = false;
  bool _catalogExtrasLoading = false;
  bool _catalogPrincipalsLoading = false;
  bool _catalogTypesLoading = false;
  Map<String, dynamic>? _selectedPrincipal;
  Map<String, dynamic>? _selectedUserType;
  List<Map<String, dynamic>> _principalPermissions = [];
  bool _principalPermissionsLoading = false;

  @override
  void initState() {
    super.initState();
    SqlServerMetadataRepository.settingsVersion
        .addListener(_onMetadataSettingsChanged);
    SqlServerMetadataRepository.descriptionCheckRequest
        .addListener(_onManualDescriptionCheckRequested);
    _initializeMetadata();
  }

  @override
  void dispose() {
    SqlServerMetadataRepository.settingsVersion
        .removeListener(_onMetadataSettingsChanged);
    SqlServerMetadataRepository.descriptionCheckRequest
        .removeListener(_onManualDescriptionCheckRequested);
    _metadataRefreshTimer?.cancel();
    _descriptionCheckTimer?.cancel();
    _objectSearchController.dispose();
    super.dispose();
  }

  void _notifyPropertiesChanged() {
    widget.onPropertiesChanged?.call();
  }

  Widget buildPropertiesContent(BuildContext context) {
    if (_selectedColumn != null) return _buildColumnProperties(context);
    if (_object == null &&
        _selectedPrincipal == null &&
        _selectedUserType == null) {
      return const Center(child: Text('Выберите объект в каталоге.'));
    }
    final title = _selectedPrincipal != null
        ? _str(_selectedPrincipal!, 'name')
        : _selectedUserType != null
            ? '${_str(_selectedUserType!, 'schema_name')}.${_str(_selectedUserType!, 'type_name')}'
            : '$_schema.$_object';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
          ),
        ),
        const Divider(height: 1),
        Expanded(child: _buildObjectWorkspace(_detailSearch.toLowerCase())),
      ],
    );
  }

  Widget _descriptionEditor({
    required String current,
    required VoidCallback onEdit,
    String? suggestion,
  }) {
    final hasDescription = current.trim().isNotEmpty;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(color: Theme.of(context).dividerColor),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Описание',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
                ),
              ),
              TextButton.icon(
                onPressed: onEdit,
                icon: Icon(
                  hasDescription
                      ? Icons.edit_outlined
                      : Icons.add_comment_outlined,
                  size: 15,
                ),
                label: Text(
                  hasDescription
                      ? 'Изменить'
                      : (suggestion == null ? 'Добавить' : 'Предложить'),
                ),
              ),
            ],
          ),
          if (hasDescription)
            SelectableText(current, style: const TextStyle(fontSize: 12))
          else
            Text(
              suggestion == null ? 'Описание не задано.' : 'Нет описания. Предложение: $suggestion',
              style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
        ],
      ),
    );
  }

  Widget _buildColumnProperties(BuildContext context) {
    final column = _selectedColumn!;
    final theme = Theme.of(context);
    final name = _str(column, 'COLUMN_NAME');
    final dataType = _str(column, 'DATA_TYPE');
    final maxLength = int.tryParse(_str(column, 'max_length'));
    final lengthTypes = {'varchar', 'nvarchar', 'char', 'nchar', 'varbinary', 'binary'};
    final length = maxLength == null || !lengthTypes.contains(dataType.toLowerCase())
        ? ''
        : maxLength == -1
            ? 'MAX'
            : (dataType.toLowerCase() == 'nvarchar' || dataType.toLowerCase() == 'nchar')
                ? (maxLength ~/ 2).toString()
                : maxLength.toString();
    final nullable = _str(column, 'IS_NULLABLE').toUpperCase() == 'YES' ||
        _str(column, 'is_nullable') == '1' ||
        _str(column, 'is_nullable').toLowerCase() == 'true';
    final identity = _str(column, 'is_identity') == '1' ||
        _str(column, 'is_identity').toLowerCase() == 'true';
    final computed = _str(column, 'is_computed') == '1' ||
        _str(column, 'is_computed').toLowerCase() == 'true';
    final entries = <({String label, String value})>[
      (label: 'Таблица / представление', value: '$_schema.$_object'),
      (label: 'Имя столбца', value: name),
      (label: 'Тип данных', value: dataType),
      if (length.isNotEmpty) (label: 'Длина', value: length),
      if (_str(column, 'precision').isNotEmpty) (label: 'Точность', value: _str(column, 'precision')),
      if (_str(column, 'scale').isNotEmpty) (label: 'Масштаб', value: _str(column, 'scale')),
      (label: 'Порядковый номер', value: _str(column, 'ORDINAL_POSITION')),
      (label: 'Допускает NULL', value: nullable ? 'Да' : 'Нет'),
      (label: 'IDENTITY', value: identity ? 'Да' : 'Нет'),
      if (identity && _str(column, 'identity_seed').isNotEmpty) (label: 'Начальное значение IDENTITY', value: _str(column, 'identity_seed')),
      if (identity && _str(column, 'identity_increment').isNotEmpty) (label: 'Шаг IDENTITY', value: _str(column, 'identity_increment')),
      (label: 'Вычисляемый столбец', value: computed ? 'Да' : 'Нет'),
      if (_str(column, 'default_definition').isNotEmpty) (label: 'Значение по умолчанию', value: _str(column, 'default_definition')),
      if (_str(column, 'computed_definition').isNotEmpty) (label: 'Выражение вычисления', value: _str(column, 'computed_definition')),
      if (_str(column, 'is_persisted').isNotEmpty) (label: 'PERSISTED', value: _str(column, 'is_persisted') == '1' ? 'Да' : 'Нет'),
      if (_str(column, 'collation_name').isNotEmpty) (label: 'Сопоставление', value: _str(column, 'collation_name')),
    ];
    return DefaultTabController(
      key: ValueKey('column-$_database.$_schema.$_object.$name'),
      length: 2,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Colors.transparent,
            child: TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: const [
                Tab(text: 'Свойства'),
                Tab(text: 'Использование'),
              ],
              onTap: (index) {
                if (index == 1) {
                  unawaited(_loadColumnUsage());
                }
              },
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: TabBarView(
              children: [
                ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    Row(children: [Icon(Icons.view_column_outlined, color: theme.colorScheme.primary), const SizedBox(width: 8), Expanded(child: Text(name, style: theme.textTheme.titleMedium))]),
                    const SizedBox(height: 8),
                    _descriptionEditor(
                      current: _str(column, 'description'),
                      suggestion: _suggestedColumnDescription(_object ?? '', name),
                      onEdit: () => _editDescription(
                        current: _str(column, 'description'),
                        schema: _schema ?? '',
                        objectName: _object ?? '',
                        objectType: _objectType,
                        columnName: name,
                        suggestion: _suggestedColumnDescription(_object ?? '', name),
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final entry in entries) ListTile(dense: true, title: Text(entry.label, style: theme.textTheme.labelSmall), subtitle: SelectableText(entry.value), contentPadding: const EdgeInsets.symmetric(horizontal: 4)),
                  ],
                ),
                _buildColumnUsage(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _loadColumnUsage() async {
    if (_columnUsageLoaded || _columnUsageLoading ||
        _schema == null || _object == null || _selectedColumn == null) {
      return;
    }
    final schema = _schema!;
    final objectName = _object!;
    final columnName = _str(_selectedColumn!, 'COLUMN_NAME');
    setState(() {
      _columnUsageLoading = true;
      _columnUsageError = null;
    });
    try {
      final rows = await widget.service.getColumnUsage(
        schema: schema,
        objectName: objectName,
        columnName: columnName,
      );
      if (!mounted || _schema != schema || _object != objectName ||
          _str(_selectedColumn ?? {}, 'COLUMN_NAME') != columnName) {
        return;
      }
      setState(() {
        _columnUsage = rows;
        _columnUsageLoaded = true;
      });
    } catch (error) {
      if (mounted && _schema == schema && _object == objectName) {
        setState(() => _columnUsageError = error.toString());
      }
    } finally {
      if (mounted && _schema == schema && _object == objectName) {
        setState(() => _columnUsageLoading = false);
      }
    }
  }

  Widget _buildColumnUsage() {
    if (_columnUsageLoading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_columnUsageError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: SelectableText('Не удалось загрузить использование столбца: $_columnUsageError'),
        ),
      );
    }
    if (!_columnUsageLoaded) {
      return const Center(child: Text('Откройте вкладку, чтобы найти ссылки на столбец.'));
    }
    if (_columnUsage.isEmpty) {
      return const Center(child: Text('Использование столбца не найдено.'));
    }
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        for (final row in _columnUsage)
          ListTile(
            dense: true,
            leading: Icon(
              _str(row, 'usage_type') == 'Внешний ключ'
                  ? Icons.link
                  : _str(row, 'usage_type') == 'Зависимость'
                      ? Icons.account_tree_outlined
                      : Icons.code,
              size: 18,
            ),
            title: Text('${_str(row, 'related_schema')}.${_str(row, 'related_object')}'),
            subtitle: Text(
              '${_str(row, 'usage_type')} · ${_str(row, 'related_type')}\n${_str(row, 'usage_detail')}',
            ),
            isThreeLine: true,
          ),
      ],
    );
  }

  Future<void> _toggleObjectColumns(Map<String, dynamic> row) async {
    final schema = _str(row, 'schema_name');
    final name = _str(row, 'object_name');
    final key = '${schema.toLowerCase()}::${name.toLowerCase()}';
    if (_expandedTabularObjects.remove(key)) {
      setState(() {});
      return;
    }
    if (_catalogColumnsByObject.containsKey(key)) {
      setState(() => _expandedTabularObjects.add(key));
      return;
    }
    if (_catalogColumnLoading.contains(key)) {
      setState(() => _expandedTabularObjects.add(key));
      return;
    }
    _catalogColumnLoading.add(key);
    setState(() => _expandedTabularObjects.add(key));
    try {
      List<Map<String, dynamic>> columns;
      if (_schema == schema && _object == name && _columns.isNotEmpty) {
        columns = _columns;
      } else {
        final server = widget.service.serverName;
        final databaseName = widget.service.activeDatabaseName;
        final ramKey = '${server.trim().toLowerCase()}::${databaseName.trim().toLowerCase()}::$key';
        Map<String, dynamic>? details = _ramObjectDetails[ramKey]?.details;
        if (details == null && _metadataMode != 'direct' && server.isNotEmpty && databaseName.isNotEmpty) {
          final db = await SqlStudioDatabase.instance;
          final cached = await SqlServerMetadataRepository(db).loadObjectDetails(serverName: server, databaseName: databaseName, schemaName: schema, objectName: name);
          if (cached != null) { details = cached.details; _rememberObjectDetails(ramKey, cached); }
        }
        columns = details == null ? <Map<String, dynamic>>[] : _rowsFromDetails(details, 'columns');
        if (columns.isEmpty) {
          columns = await widget.service.getColumns(schema: schema, table: name);
          if (_metadataMode != 'direct' && server.isNotEmpty && databaseName.isNotEmpty) {
            final db = await SqlStudioDatabase.instance;
            final repository = SqlServerMetadataRepository(db);
            final cached = await repository.loadObjectDetails(serverName: server, databaseName: databaseName, schemaName: schema, objectName: name);
            final merged = Map<String, dynamic>.from(cached?.details ?? {});
            merged['columns'] = columns;
            await repository.saveObjectDetails(serverName: server, databaseName: databaseName, schemaName: schema, objectName: name, details: merged);
          }
        }
      }
      if (!mounted) return;
      _catalogColumnsByObject[key] = columns;
      setState(() {});
    } catch (error) {
      if (mounted) setState(() => _error = 'Не удалось загрузить столбцы $schema.$name: $error');
    } finally {
      _catalogColumnLoading.remove(key);
      if (mounted) setState(() {});
    }
  }

  void _selectCatalogColumn(Map<String, dynamic> row, Map<String, dynamic> column) {
    final schema = _str(row, 'schema_name');
    final name = _str(row, 'object_name');
    setState(() {
      _selectedPrincipal = null;
      _selectedUserType = null;
      _schema = schema;
      _object = name;
      _objectType = _str(row, 'object_type_desc');
      _columns = _catalogColumnsByObject['${schema.toLowerCase()}::${name.toLowerCase()}'] ?? _columns;
      _selectedColumn = column;
      _columnUsage = [];
      _columnUsageLoaded = false;
      _columnUsageLoading = false;
      _columnUsageError = null;
    });
    _notifyPropertiesChanged();
  }

  static const Map<String, String> _medialogTableDescriptions = {
    'METATABLE': 'Системная. Реестр таблиц и объектов.',
    'METAFIELD': 'Системная. Реестр полей.',
    'TABLELINK': 'Системная. Описание отношений между таблицами.',
    'META_MACRO': 'Системная. Макросы ядра.',
    'CACHESYS': 'Системная. Версии кэшируемых наборов.',
    'VERSION': 'Системная. Версии модулей.',
    'ID_VALUES': 'Системная. Генератор идентификаторов.',
    'DBROLE': 'Системная. Роли.',
    'DBUSER': 'Системная. Пользователи DBKernel.',
    'ROLEPERM': 'Системная. Разрешения.',
    'USERROLE': 'Системная. Назначение ролей.',
    'REC_VERSION': 'Системная. Версионирование и отслеживание изменений.',
    '_KRN_SYS_FLAGS': 'Системная. Системные флаги.',
    'KRN_SYS_TRACE': 'Системная. Аудит.',
    'KRN_SYS_TRACE_LOG': 'Системная. Расширенный аудит.',
    'RM_DATABASES': 'Системная. Репликация.',
    'RM_SCHEMES': 'Системная. Репликация.',
    'RM_TABLES': 'Системная. Репликация.',
    'RM_COMMANDS': 'Системная. Репликация.',
    'RM_LINKS': 'Системная. Репликация.',
    'RM_QUERIES': 'Системная. Репликация.',
    'RM_KEYS': 'Системная. Репликация.',
    'RM_FIELDS': 'Системная. Репликация.',
    'RM_CMD_STARTUP': 'Системная. Репликация.',
    'RM_QUERY_PARAMS': 'Системная. Репликация.',
    'RM_QUERIES_TEMPLATES': 'Системная. Репликация.',
    'RM_SEARCH_KEYS': 'Системная. Репликация.',
    'RM_TRANSPORTS': 'Системная. Репликация.',
    'RM_QUERIES_PARAMS': 'Системная. Репликация.',
    'RM_FILTER_PARAMS': 'Системная. Репликация.',
    'RM_QUERIES_TEMPLATES_GROUPS': 'Системная. Репликация.',
    'LIC_DATA': 'Системная. Лицензирование.',
    'LIC_SESSIONS': 'Системная. Лицензирование.',
    'LIC_SERVICES': 'Системная. Лицензирование.',
  };

  static const Map<String, String> _medialogColumnDescriptions = {
    'METATABLE.TABLE_NAME': 'Имя объекта.',
    'METATABLE.KEY_FIELDS': 'Ключевые поля объекта.',
    'METATABLE.SYSTEM': 'Признак системного объекта.',
    'METATABLE.CUSTOM': 'Дополнительные свойства объекта.',
    'METATABLE.OWNER_NAME': 'Владелец объекта.',
    'METATABLE.INSERT_HEAD': 'Заголовок INSERT-скрипта.',
    'METATABLE.INSERT_BODY': 'Тело INSERT-скрипта.',
    'METATABLE.UPDATE_HEAD': 'Заголовок UPDATE-скрипта.',
    'METATABLE.UPDATE_BODY': 'Тело UPDATE-скрипта.',
    'METATABLE.DELETE_HEAD': 'Заголовок DELETE-скрипта.',
    'METATABLE.DELETE_BODY': 'Тело DELETE-скрипта.',
    'METATABLE.REPL': 'Признак или настройки репликации.',
    'METATABLE.BASE_TABLE': 'Базовая таблица объекта.',
    'METATABLE.OBJECT_KIND': 'Вид объекта.',
    'METATABLE.ISLOOKUP': 'Признак lookup-объекта.',
    'METATABLE.TRACE_LOG': 'Настройка аудита объекта.',
    'METAFIELD.TABLE_NAME': 'Имя родительского объекта.',
    'METAFIELD.FIELD_NAME': 'Имя поля.',
    'METAFIELD.REQUIRED': 'Признак обязательности поля.',
    'METAFIELD.VISIBLE': 'Признак видимости поля.',
    'METAFIELD.METATYPE': 'Метатип поля, определяющий его представление или поведение в интерфейсе.',
    'METAFIELD.CUSTOM': 'Расширенные свойства поля.',
    'METAFIELD.DATATYPE': 'Логический тип данных поля.',
    'METAFIELD.FSIZE': 'Размер поля.',
    'METAFIELD.FPREC': 'Точность поля.',
    'METAFIELD.ORD': 'Порядок поля.',
    'METAFIELD.ORIGIN': 'Источник поля.',
    'METAFIELD.NATIVE_NAME': 'Исходное имя поля в физической структуре.',
    'TABLELINK.PARENT': 'Родительская таблица связи.',
    'TABLELINK.CHILD': 'Дочерняя таблица связи.',
    'TABLELINK.KEY_FIELDS': 'Ключевые поля родительской таблицы.',
    'TABLELINK.REF_FIELDS': 'Ссылочные поля дочерней таблицы.',
    'TABLELINK.DEL_ACT': 'Действие при удалении родительской записи.',
    'TABLELINK.CUSTOM': 'Дополнительные свойства связи.',
  };

  String? _suggestedObjectDescription() {
    final name = _object?.toUpperCase() ?? '';
    final tableDescription = _medialogTableDescriptions[name];
    if (tableDescription != null) return tableDescription;
    if (_objectType == 'SQL_TRIGGER' || _objectType == 'CLR_TRIGGER') {
      if (name == 'TUD_KRN_SYS_TRACE' ||
          name == 'TUD_KRN_SYS_TRACE_LOG') {
        return 'Системный триггер. Журнал защиты аудита: запрещает UPDATE и DELETE и выполняет ROLLBACK.';
      }
      if (name.startsWith('TI_')) {
        return 'Системный триггер DBKernel. Обрабатывает INSERT для таблицы ${name.substring(3)}.';
      }
      if (name.startsWith('TU_')) {
        return 'Системный триггер DBKernel. Обрабатывает UPDATE для таблицы ${name.substring(3)}.';
      }
      if (name.startsWith('TD_')) {
        return 'Системный триггер DBKernel. Обрабатывает DELETE для таблицы ${name.substring(3)}.';
      }
    }
    return null;
  }

  String? _suggestedColumnDescription(String table, String column) =>
      _medialogColumnDescriptions['${table.toUpperCase()}.${column.toUpperCase()}'];

  String _sqlLiteral(String value) => "N'${value.replaceAll("'", "''")}'";

  String _descriptionSql({
    required String schema,
    required String objectName,
    required String objectType,
    required String value,
    String? columnName,
    String? triggerName,
  }) {
    final schemaLiteral = _sqlLiteral(schema);
    final objectLiteral = _sqlLiteral(objectName);
    final columnLiteral = columnName == null ? null : _sqlLiteral(columnName);
    final triggerLiteral = triggerName == null ? null : _sqlLiteral(triggerName);
    final levelType = switch (objectType) {
      'USER_TABLE' || 'SYSTEM_TABLE' || 'INTERNAL_TABLE' => 'TABLE',
      'VIEW' || 'SYSTEM_VIEW' => 'VIEW',
      'SQL_STORED_PROCEDURE' || 'CLR_STORED_PROCEDURE' => 'PROCEDURE',
      'SQL_SCALAR_FUNCTION' || 'SQL_TABLE_VALUED_FUNCTION' ||
      'SQL_INLINE_TABLE_VALUED_FUNCTION' || 'CLR_SCALAR_FUNCTION' ||
      'CLR_TABLE_VALUED_FUNCTION' => 'FUNCTION',
      'SQL_TRIGGER' || 'CLR_TRIGGER' => 'TRIGGER',
      'SYNONYM' => 'SYNONYM',
      'SEQUENCE_OBJECT' => 'SEQUENCE',
      _ => 'TABLE',
    };
    final targetLevels = triggerName != null
        ? "@level0type=N'SCHEMA', @level0name=$schemaLiteral, "
            "@level1type=N'TABLE', @level1name=$objectLiteral, "
            "@level2type=N'TRIGGER', @level2name=$triggerLiteral"
        : [
            "@level0type=N'SCHEMA', @level0name=$schemaLiteral",
            "@level1type=N'$levelType', @level1name=$objectLiteral",
            if (columnName != null)
              "@level2type=N'COLUMN', @level2name=$columnLiteral",
          ].join(', ');
    final objectId = "OBJECT_ID(QUOTENAME($schemaLiteral) + N'.' + QUOTENAME($objectLiteral))";
    final exists = triggerName != null
        ? "EXISTS (SELECT 1 FROM sys.fn_listextendedproperty(N'MS_Description', N'SCHEMA', $schemaLiteral, N'TABLE', $objectLiteral, N'TRIGGER', $triggerLiteral))"
        : columnName == null
            ? "ep.major_id = $objectId AND ep.minor_id = 0"
            : "ep.major_id = $objectId AND ep.minor_id = COLUMNPROPERTY($objectId, $columnLiteral, 'ColumnId')";
    if (value.trim().isEmpty) {
      return "EXEC sys.sp_dropextendedproperty @name=N'MS_Description', $targetLevels;";
    }
    const procedure = 'sp_updateextendedproperty';
    final existenceCheck = triggerName != null
        ? exists
        : "EXISTS (SELECT 1 FROM sys.extended_properties ep WHERE ep.class=1 AND ep.name=N'MS_Description' AND $exists)";
    return "IF $existenceCheck\n"
        "  EXEC sys.$procedure @name=N'MS_Description', @value=${_sqlLiteral(value)}, $targetLevels;\n"
        "ELSE\n"
        "  EXEC sys.sp_addextendedproperty @name=N'MS_Description', @value=${_sqlLiteral(value)}, $targetLevels;";
  }

  Future<void> _editDescription({
    required String current,
    required String schema,
    required String objectName,
    required String objectType,
    String? columnName,
    String? suggestion,
  }) async {
    final controller = TextEditingController(text: current.isNotEmpty ? current : (suggestion ?? ''));
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(columnName == null ? 'Описание объекта' : 'Описание столбца'),
        content: SizedBox(
          width: 480,
          child: TextField(
            controller: controller,
            autofocus: true,
            minLines: 3,
            maxLines: 8,
            decoration: InputDecoration(
              labelText: 'Описание (MS_Description)',
              hintText: 'Введите комментарий к объекту базы данных',
              helperText: suggestion != null && current.isEmpty
                  ? 'Предложение Medialog. Его можно изменить перед сохранением.'
                  : null,
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, controller.text.trim()), child: const Text('Продолжить')),
        ],
      ),
    );
    controller.dispose();
    if (value == null ||
        (value.isEmpty && current.trim().isEmpty) ||
        !mounted ||
        _schema != schema ||
        _object != objectName) {
      return;
    }
    final sql = _descriptionSql(
      schema: schema,
      objectName: objectName,
      objectType: objectType,
      value: value,
      columnName: columnName,
    );
    final apply = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(value.isEmpty ? 'Удалить описание?' : 'Сохранить описание?'),
        content: SizedBox(width: 560, child: SingleChildScrollView(child: SelectableText(sql))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Выполнить')),
        ],
      ),
    );
    if (apply != true || !mounted || _schema != schema || _object != objectName) return;
    try {
      await widget.service.executeDdl(sql);
      if (!mounted || _schema != schema || _object != objectName) return;
      setState(() {
        if (columnName == null) {
          for (final row in _objects) {
            if (_str(row, 'schema_name') == schema && _str(row, 'object_name') == objectName) {
              row['description'] = value;
            }
          }
        } else {
          for (final row in _columns) {
            if (_str(row, 'COLUMN_NAME') == columnName) row['description'] = value;
          }
          final key = '${schema.toLowerCase()}::${objectName.toLowerCase()}';
          for (final row in _catalogColumnsByObject[key] ?? <Map<String, dynamic>>[]) {
            if (_str(row, 'COLUMN_NAME') == columnName) row['description'] = value;
          }
          if (_selectedColumn != null && _str(_selectedColumn!, 'COLUMN_NAME') == columnName) {
            _selectedColumn!['description'] = value;
          }
        }
      });
      _notifyPropertiesChanged();
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Описание сохранено.')));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Не удалось сохранить описание: $error')));
    }
  }

  void _clearObjectSearch() {
    _objectSearchController.clear();
    if (_objectSearch.isEmpty) return;
    setState(() => _objectSearch = '');
  }

  Future<void> _initializeMetadata() async {
    await _loadMetadataSettings();
    if (mounted && widget.isConnected && !widget.isActive) {
      unawaited(_checkKnownDescriptions());
    }
    if (mounted && widget.isConnected && widget.isActive) {
      unawaited(_loadCatalogExtras(principals: true));
      unawaited(Future<void>.delayed(const Duration(milliseconds: 350), () {
        if (mounted && widget.isConnected && widget.isActive) {
          return _loadCatalogExtras(principals: false);
        }
      },),);
      _reload();
    }
  }

  void _onMetadataSettingsChanged() {
    _loadMetadataSettings().then((_) {
      if (mounted && widget.isConnected && widget.isActive) {
        _reload(force: true);
      }
    },);
  }

  void _onManualDescriptionCheckRequested() {
    if (!mounted || !widget.isConnected) return;
    if (_descriptionCheckRunning) {
      _manualDescriptionCheckPending = true;
      return;
    }
    unawaited(_runManualDescriptionCheck());
  }

  Future<void> _runManualDescriptionCheck() async {
    try {
      final repository = SqlServerMetadataRepository(
        await SqlStudioDatabase.instance,
      );
      final ignoreForever =
          await repository.loadSetting('description_check_ignore_forever_manual') ==
              'true';
      if (!mounted || !widget.isConnected) return;
      if (_descriptionCheckRunning) {
        _manualDescriptionCheckPending = true;
        return;
      }
      await _checkKnownDescriptions(
        force: true,
        ignoreForever: ignoreForever,
        showNoMissingMessage: true,
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось проверить описания: $error')),
      );
    }
  }

  Future<void> _loadMetadataSettings() async {
    try {
      final db = await SqlStudioDatabase.instance;
      final repository = SqlServerMetadataRepository(db);
      final mode = await repository.loadSetting('cache_mode');
      final enabled = await repository.loadSetting('auto_refresh_enabled');
      final interval = await repository.loadSetting('refresh_interval_seconds');
      final descriptionEnabled =
          await repository.loadSetting('description_check_enabled');
      final descriptionInterval = await repository.loadSetting(
        'description_check_interval_hours',
      );
      if (!mounted) return;
      setState(() {
        _metadataMode = mode ?? 'ram';
        _autoMetadataRefresh = enabled != 'false';
        _metadataIntervalSeconds = int.tryParse(interval ?? '') ?? 300;
        _descriptionCheckEnabled = descriptionEnabled != 'false';
        _descriptionCheckIntervalHours =
            (int.tryParse(descriptionInterval ?? '') ?? 168)
                .clamp(1, 8760)
                .toInt();
      },);
      _descriptionSettingsLoaded = true;
      _scheduleMetadataRefresh();
      _scheduleDescriptionCheck();
    } catch (_) {
      _descriptionSettingsLoaded = true;
      _scheduleMetadataRefresh();
    }
  }

  void _scheduleMetadataRefresh() {
    _metadataRefreshTimer?.cancel();
    if (!_autoMetadataRefresh) return;
    _metadataRefreshTimer = Timer.periodic(
      Duration(seconds: _metadataIntervalSeconds.clamp(1, 86400).toInt()),
      (_) {
        if (mounted && widget.isConnected && widget.isActive) _reload();
      },
    );
  }


  void _scheduleDescriptionCheck() {
    _descriptionCheckTimer?.cancel();
    if (!_descriptionCheckEnabled) return;
    _descriptionCheckTimer = Timer.periodic(
      Duration(hours: _descriptionCheckIntervalHours),
      (_) {
        if (mounted && widget.isConnected) {
          unawaited(_checkKnownDescriptions());
        }
      },
    );
  }

  String? _triggerDescription(String name, String type) {
    final upper = name.toUpperCase();
    if (type != 'SQL_TRIGGER' && type != 'CLR_TRIGGER') return null;
    if (upper == 'TUD_KRN_SYS_TRACE' ||
        upper == 'TUD_KRN_SYS_TRACE_LOG') {
      return 'Системный триггер. Журнал защиты аудита: запрещает UPDATE и DELETE и выполняет ROLLBACK.';
    }
    if (upper.startsWith('TI_')) {
      return 'Системный триггер DBKernel. Обрабатывает INSERT для таблицы ${upper.substring(3)}.';
    }
    if (upper.startsWith('TU_')) {
      return 'Системный триггер DBKernel. Обрабатывает UPDATE для таблицы ${upper.substring(3)}.';
    }
    if (upper.startsWith('TD_')) {
      return 'Системный триггер DBKernel. Обрабатывает DELETE для таблицы ${upper.substring(3)}.';
    }
    return null;
  }

  Future<void> _checkKnownDescriptions({
    bool force = false,
    bool ignoreForever = false,
    bool showNoMissingMessage = false,
    List<Map<String, dynamic>>? catalog,
  }) async {
    if (_descriptionCheckRunning ||
        (!_descriptionCheckEnabled && !force) ||
        !widget.isConnected) {
      return;
    }
    final server = widget.service.serverName;
    final databaseName = widget.service.activeDatabaseName;
    if (server.isEmpty || databaseName.isEmpty) return;
    bool isCurrentDatabase() =>
        mounted &&
        widget.isConnected &&
        widget.service.serverName.toLowerCase() == server.toLowerCase() &&
        widget.service.activeDatabaseName.toLowerCase() ==
            databaseName.toLowerCase();
    _descriptionCheckRunning = true;
    try {
      final objects = catalog ?? await widget.service.getDatabaseObjects();
      if (!isCurrentDatabase()) return;
      final db = await SqlStudioDatabase.instance;
      final repository = SqlServerMetadataRepository(db);
      if (catalog == null && _metadataMode != 'direct') {
        final cachedSnapshot = await repository.loadSnapshot(
          serverName: server,
          databaseName: databaseName,
        );
        if (cachedSnapshot != null) {
          // getDatabaseObjects already returned the complete live catalog,
          // including current MS_Description values. Refresh the snapshot from
          // that result so stale cached descriptions cannot mask SQL Server.
          final refreshedObjects = objects;
          final refreshedSnapshot = SqlMetadataSnapshot(
            serverName: cachedSnapshot.serverName,
            databaseName: cachedSnapshot.databaseName,
            overview: cachedSnapshot.overview,
            objects: refreshedObjects,
            syncedAt: DateTime.now(),
          );
          await repository.saveSnapshot(refreshedSnapshot);
          if (_metadataMode == 'ram') {
            _ramMetadata[refreshedSnapshot.cacheKey] = refreshedSnapshot;
          }
          if (mounted && widget.isActive && isCurrentDatabase()) {
            setState(() {
              _objects = refreshedObjects;
              _objectCategoriesBySchema =
                  _buildObjectCatalogIndex(refreshedObjects);
            });
          }
        }
      }
      final states = await repository.loadDescriptionCheckStates(
        serverName: server,
        databaseName: databaseName,
      );
      final now = DateTime.now();
      final interval = Duration(hours: _descriptionCheckIntervalHours);
      final groups = <String, Map<String, dynamic>>{};

      for (final row in objects) {
        final name = _str(row, 'object_name');
        final schema = _str(row, 'schema_name');
        final type = _str(row, 'object_type_desc');
        if (name.isEmpty || schema.isEmpty) continue;
        final knownDescription = _isTableType(type)
            ? _medialogTableDescriptions[name.toUpperCase()]
            : null;
        final triggerDescription = _triggerDescription(name, type);
        if (knownDescription == null && triggerDescription == null) continue;
        final triggerParentName = _str(row, 'trigger_parent_name');
        final triggerParentSchema = _str(row, 'trigger_parent_schema');
        if (triggerDescription != null &&
            (triggerParentName.isEmpty || triggerParentSchema.isEmpty)) {
          // Database-level triggers have no table parent and must not be
          // assigned a guessed table based on their names.
          continue;
        }
        final ownerName = triggerDescription == null ? name : triggerParentName;
        final ownerSchema =
            triggerDescription == null ? schema : triggerParentSchema;
        final ownerKey =
            '${ownerSchema.toLowerCase()}::${ownerName.toLowerCase()}';
        final stateKey = '${server.trim().toLowerCase()}::'
            '${databaseName.trim().toLowerCase()}::'
            '${ownerSchema.trim().toLowerCase()}::${ownerName.trim().toLowerCase()}';
        final state = states[stateKey];
        if (!ignoreForever && state?.ignoreForever == true) continue;
        if (!force &&
            state != null &&
            now.difference(state.checkedAt) < interval) {
          continue;
        }
        final group = groups.putIfAbsent(
          ownerKey,
          () => {
            'schema': ownerSchema,
            'table': ownerName,
            'items': <Map<String, String>>[],
          },
        );
        final suggestedDescription = triggerDescription ?? knownDescription!;
        if (_str(row, 'description').trim() != suggestedDescription.trim()) {
          (group['items'] as List<Map<String, String>>).add({
            'object': name,
            'type': type,
            'description': suggestedDescription,
            'kind': triggerDescription == null ? 'object' : 'trigger',
          });
        }
      }

      for (final entry in groups.entries.toList()) {
        final group = entry.value;
        final schema = group['schema'] as String;
        final table = group['table'] as String;
        final suggestions = _medialogColumnDescriptions.entries
            .where((item) => item.key.toUpperCase().startsWith('${table.toUpperCase()}.'))
            .toList();
        if (suggestions.isNotEmpty) {
          Map<String, dynamic>? tableRow;
          for (final row in objects) {
            if (_str(row, 'schema_name').toLowerCase() == schema.toLowerCase() &&
                _str(row, 'object_name').toLowerCase() == table.toLowerCase() &&
                _isTableType(_str(row, 'object_type_desc'))) {
              tableRow = row;
              break;
            }
          }
          if (tableRow != null) {
            if (!isCurrentDatabase()) return;
            final columns = await widget.service.getColumns(
              schema: schema,
              table: table,
            );
            if (!isCurrentDatabase()) return;
            for (final column in columns) {
              final columnName = _str(column, 'COLUMN_NAME');
              final suggestion = _suggestedColumnDescription(table, columnName);
              if (suggestion != null &&
                  _str(column, 'description').trim() != suggestion.trim()) {
                (group['items'] as List<Map<String, String>>).add({
                  'object': table,
                  'type': _str(tableRow, 'object_type_desc'),
                  'column': columnName,
                  'description': suggestion,
                  'kind': 'column',
                });
              }
            }
          }
        }
        if ((group['items'] as List).isEmpty) {
          await repository.saveDescriptionCheckState(
            serverName: server,
            databaseName: databaseName,
            schemaName: schema,
            objectName: table,
            checkedAt: now,
            ignoreForever: false,
          );
          groups.remove(entry.key);
        }
      }

      if (!isCurrentDatabase()) return;
      if (groups.isEmpty) {
        if (showNoMissingMessage && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Проверка завершена. Предложений для заполнения нет.',
              ),
            ),
          );
        }
        return;
      }
      final ignoreByTable = <String, bool>{
        for (final key in groups.keys) key: false,
      };
      final accepted = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, updateDialog) => AlertDialog(
            title: const Text('Найдены объекты без описаний'),
            content: SizedBox(
              width: 580,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 480),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    Text(
                      'База данных: $databaseName\\n'
                      'Найдены известные объекты Medialog с отсутствующими '
                      'или отличающимися описаниями. Применить системные описания? '
                      'Подтверждение заменит текущие описания для перечисленных объектов и столбцов.',
                    ),
                    const SizedBox(height: 12),
                    for (final entry in groups.entries)
                      Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${entry.value['schema']}.${entry.value['table']}',
                                style: const TextStyle(fontWeight: FontWeight.w700),
                              ),
                              for (final item in entry.value['items'] as List<Map<String, String>>)
                                Padding(
                                  padding: const EdgeInsets.only(top: 4, left: 8),
                                  child: Text(
                                    item['kind'] == 'column'
                                        ? 'Столбец ${item['column']}'
                                        : item['kind'] == 'trigger'
                                            ? 'Триггер ${item['object']}'
                                            : 'Описание таблицы',
                                    style: Theme.of(context).textTheme.bodySmall,
                                  ),
                                ),
                              CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                dense: true,
                                value: ignoreByTable[entry.key] ?? false,
                                title: const Text('Больше не спрашивать для этой таблицы'),
                                onChanged: (value) => updateDialog(
                                  () => ignoreByTable[entry.key] = value ?? false,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Не сейчас'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Применить системные описания'),
              ),
            ],
          ),
        ),
      );

      if (!mounted || !isCurrentDatabase()) return;
      for (final entry in groups.entries) {
        if (!isCurrentDatabase()) return;
        final group = entry.value;
        final schema = group['schema'] as String;
        final table = group['table'] as String;
        final ignore = ignoreByTable[entry.key] ?? false;
        if (accepted == true) {
          for (final item in group['items'] as List<Map<String, String>>) {
            if (!isCurrentDatabase()) return;
            final sql = _descriptionSql(
              schema: schema,
              objectName: item['kind'] == 'trigger' ? table : item['object']!,
              objectType: item['type']!,
              value: item['description']!,
              columnName: item['column'],
              triggerName: item['kind'] == 'trigger' ? item['object'] : null,
            );
            await widget.service.executeDdl(sql);
          }
        }
        await repository.saveDescriptionCheckState(
          serverName: server,
          databaseName: databaseName,
          schemaName: schema,
          objectName: table,
          checkedAt: DateTime.now(),
          ignoreForever: ignore,
        );
      }
      if (accepted == true && mounted) {
        await _reload(force: true);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Системные описания применены.')),
          );
        }
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось проверить описания: $error')),
        );
      }
    } finally {
      _descriptionCheckRunning = false;
      if (_manualDescriptionCheckPending && mounted && widget.isConnected) {
        _manualDescriptionCheckPending = false;
        _onManualDescriptionCheckRequested();
      }
    }
  }

  @override
  void didUpdateWidget(covariant DatabaseExplorerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final databaseRequestChanged =
        widget.databaseChangeRequestId != oldWidget.databaseChangeRequestId;
    if (databaseRequestChanged) {
      // Expanded schema state belongs to one database, never carry it over.
      _expandedSchemas.clear();
      _expandedCatalogCategories.clear();
      _expandedTabularObjects.clear();
      _catalogColumnsByObject.clear();
      _catalogColumnLoading.clear();
      _securityCatalogExpanded = false;
      _securityUsersExpanded = false;
      _securityRolesExpanded = false;
    }
    final skipLocalDatabaseReload =
        databaseRequestChanged && _skipNextDatabaseChangeReload;
    if (databaseRequestChanged) _skipNextDatabaseChangeReload = false;
    if (widget.isConnected &&
        !oldWidget.isConnected &&
        _descriptionSettingsLoaded) {
      unawaited(_checkKnownDescriptions());
    }
    if (widget.isConnected &&
        widget.isActive &&
        (!oldWidget.isConnected ||
            !oldWidget.isActive ||
            (databaseRequestChanged && !skipLocalDatabaseReload))) {
      _reload();
      unawaited(_loadCatalogExtras(principals: true));
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 350), () {
          if (mounted && widget.isConnected && widget.isActive) {
            return _loadCatalogExtras(principals: false);
          }
        }),
      );
    }
    if (!widget.isConnected && oldWidget.isConnected) {
      setState(() {
        _databases = [];
        _objects = [];
        _objectCategoriesBySchema = {};
        _clearSelection();
        _database = '';
      },);
      _notifyPropertiesChanged();
    }
  }

  void _clearSelection() {
    _schema = null;
    _object = null;
    _selectedColumn = null;
    _selectedPrincipal = null;
    _selectedUserType = null;
    _principalPermissions = [];
    _principalPermissionsLoading = false;
    _objectType = '';
    _columns = [];
    _indexes = [];
    _constraints = [];
    _foreignKeys = [];
    _dependencies = [];
    _definition = null;
    _objectAuxiliary.clear();
    _auxiliaryLoadingTabs.clear();
    _dataPageLoading = false;
    _dataPageIndex = 0;
    _dataTotalRows = 0;
    _dataFilter = '';
    _dataSortColumn = null;
    _dataSortDescending = false;
    _dataColumnWidths.clear();
    _extendedDetailsLoading = false;
    _extendedDetailsLoaded = false;
  }

  bool _isTableType(String type) =>
      type == 'USER_TABLE' || type == 'SYSTEM_TABLE';

  bool _isViewType(String type) => type == 'VIEW' || type == 'SYSTEM_VIEW';

  bool _isTabularType(String type) => _isTableType(type) || _isViewType(type);

  bool _isModuleType(String type) =>
      type == 'SQL_STORED_PROCEDURE' ||
      type == 'SQL_SCALAR_FUNCTION' ||
      type == 'SQL_TABLE_VALUED_FUNCTION' ||
      type == 'SQL_INLINE_TABLE_VALUED_FUNCTION' ||
      type == 'SQL_TRIGGER' ||
      type == 'CLR_TRIGGER' ||
      type == 'CLR_STORED_PROCEDURE' ||
      type == 'CLR_SCALAR_FUNCTION' ||
      type == 'CLR_TABLE_VALUED_FUNCTION';

  String _str(Map<String, dynamic> row, String key) {
    for (final entry in row.entries) {
      if (entry.key.toLowerCase() == key.toLowerCase()) {
        return entry.value?.toString() ?? '';
      }
    }
    return '';
  }

  Future<void> _reload({
    bool force = false,
    bool forceDescriptionCheck = false,
  }) async {
    if (!widget.isConnected ||
        !widget.isActive ||
        _loading ||
        _metadataRefreshing) {
      return;
    }
    final server = widget.service.serverName;
    final databaseName = widget.service.activeDatabaseName;
    SqlServerMetadataRepository? repository;
    SqlMetadataSnapshot? cached;
    try {
      final db = await SqlStudioDatabase.instance;
      repository = SqlServerMetadataRepository(db);
      if (_metadataMode != 'direct' &&
          server.isNotEmpty &&
          databaseName.isNotEmpty) {
        final key =
            '${server.trim().toLowerCase()}::${databaseName.trim().toLowerCase()}';
        cached = _metadataMode == 'ram' ? _ramMetadata[key] : null;
        cached ??= await repository.loadSnapshot(
            serverName: server, databaseName: databaseName,);
        if (cached != null && _metadataMode == 'ram') {
          _ramMetadata[key] = cached;
        }
      }
    } catch (_) {
      // A cache read failure must not prevent a direct SQL Server refresh.
    }

    final cacheHasObjectIds = cached == null ||
        cached.objects.isEmpty ||
        cached.objects.every((row) => _str(row, 'object_id').isNotEmpty);
    final cacheIsFresh = cached != null &&
        cacheHasObjectIds &&
        DateTime.now().difference(cached.syncedAt).inSeconds <
            _metadataIntervalSeconds;
    if (cached != null && _metadataMode != 'direct') {
      if (mounted) {
        setState(() {
          _server = cached!.serverName;
          _database = cached.databaseName;
          _databases = cached.overview;
          _objects = cached.objects;
          _objectCategoriesBySchema = _buildObjectCatalogIndex(cached.objects);
          _lastMetadataSync = cached.syncedAt;
          _error = null;
          _loading = false;
        },);
      }
      if (!force) {
        unawaited(_checkKnownDescriptions());
      }
      if (!force &&
          cacheHasObjectIds &&
          (!_autoMetadataRefresh || cacheIsFresh)) {
        if (cacheHasObjectIds && _metadataMode != 'direct') {
          unawaited(_hydrateMissingObjectMetadata());
        }
        return;
      }
    }

    if (mounted) {
      setState(() {
        _loading = cached == null;
        _metadataRefreshing = true;
        _error = null;
      },);
    }
    try {
      final overview = await widget.service.getExplorerOverview();
      final objects = await widget.service.getDatabaseObjects();
      final currentServer =
          overview.isEmpty ? server : _str(overview.first, 'server_name');
      final currentDatabase = overview.isEmpty
          ? databaseName
          : _str(overview.first, 'database_name');
      final snapshot = SqlMetadataSnapshot(
        serverName: currentServer,
        databaseName: currentDatabase,
        overview: overview,
        objects: objects,
        syncedAt: DateTime.now(),
      );
      if (repository != null && _metadataMode != 'direct') {
        await repository.saveSnapshot(snapshot);
        if (_metadataMode == 'ram') _ramMetadata[snapshot.cacheKey] = snapshot;
      }
      // A catalog refresh must not discard object-detail caches. Existing
      // details remain immediately usable and are refreshed independently.
      if (!mounted) return;
      setState(() {
        _server = currentServer;
        _database = currentDatabase;
        _databases = overview;
        _objects = objects;
        _objectCategoriesBySchema = _buildObjectCatalogIndex(objects);
        _lastMetadataSync = snapshot.syncedAt;
        _clearSelection();
      },);
      _notifyPropertiesChanged();
      unawaited(_checkKnownDescriptions(
        force: forceDescriptionCheck,
        catalog: objects,
      ),);
      if (_metadataMode != 'direct') {
        unawaited(_hydrateMissingObjectMetadata(force: force));
      }
    } catch (error) {
      if (repository != null && server.isNotEmpty && databaseName.isNotEmpty) {
        try {
          await repository.recordFailure(
            serverName: server,
            databaseName: databaseName,
            error: error.toString(),
          );
        } catch (_) {}
      }
      if (mounted) {
        setState(
          () => _error = cached == null
              ? error.toString()
              : 'Не удалось обновить метаданные. Показана последняя сохранённая копия. $error',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _metadataRefreshing = false;
        },);
      }
    }
  }

  Future<void> _switchDatabase(String name) async {
    if (_loading || name == _database) return;
    setState(() {
      _loading = true;
      _error = null;
      _expandedSchemas.clear();
      _expandedCatalogCategories.clear();
      _expandedTabularObjects.clear();
      _catalogColumnsByObject.clear();
      _catalogColumnLoading.clear();
      _securityCatalogExpanded = false;
      _securityUsersExpanded = false;
      _securityRolesExpanded = false;
      _clearSelection();
      _databasePrincipals = [];
      _userDefinedTypes = [];
      _catalogPrincipalsLoaded = false;
      _catalogTypesLoaded = false;
      _catalogExtrasLoading = false;
      _catalogPrincipalsLoading = false;
      _catalogTypesLoading = false;
    },);
    _notifyPropertiesChanged();
    try {
      final active = await widget.service.switchDatabase(name);
      if (!mounted) return;
      setState(() {
        _database = active;
        _loading = false;
      },);

      // Load from the local cache first; refresh missing or stale catalog
      // extras in the background so security counters are ready without
      // expanding the Security node.
      unawaited(_reload());
      unawaited(_loadCatalogExtras(principals: true));
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 350), () {
          if (mounted && widget.isConnected && widget.isActive) {
            return _loadCatalogExtras(principals: false);
          }
        }),
      );

      if (widget.onDatabaseChanged != null) {
        _skipNextDatabaseChangeReload = true;
        widget.onDatabaseChanged!(active);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error.toString();
          _loading = false;
        },);
      }
    }
  }

  Future<void> _hydrateMissingObjectMetadata({bool force = false}) async {
    if (_metadataHydrationRunning) {
      _metadataHydrationRequested = true;
      _metadataHydrationForceRequested =
          _metadataHydrationForceRequested || force;
      return;
    }
    if (_metadataMode == 'direct' ||
        !widget.isConnected ||
        !widget.isActive ||
        _objects.isEmpty) {
      return;
    }
    final serverName = widget.service.serverName;
    final databaseName = widget.service.activeDatabaseName;
    if (serverName.isEmpty || databaseName.isEmpty) return;
    _metadataHydrationRunning = true;
    try {
      final db = await SqlStudioDatabase.instance;
      final repository = SqlServerMetadataRepository(db);
      final newerThan = force
          ? DateTime.now().add(const Duration(days: 1))
          : _autoMetadataRefresh
              ? DateTime.now()
                  .subtract(Duration(seconds: _metadataIntervalSeconds))
              : DateTime.fromMillisecondsSinceEpoch(0);
      final cachedKeys = await repository.loadCachedObjectKeys(
        serverName: serverName,
        databaseName: databaseName,
        newerThan: newerThan,
      );
      final missingIds = <int>[];
      for (final row in _objects) {
        final id = int.tryParse(_str(row, 'object_id'));
        final schema = _str(row, 'schema_name').toLowerCase();
        final name = _str(row, 'object_name').toLowerCase();
        if (id != null && !cachedKeys.contains('$schema::$name')) {
          missingIds.add(id);
        }
      }
      for (var offset = 0; offset < missingIds.length; offset += 30) {
        if (!mounted ||
            !widget.isConnected ||
            !widget.isActive ||
            widget.service.activeDatabaseName != databaseName) {
          return;
        }
        while (_metadataHydrationPauseUntil != null &&
            DateTime.now().isBefore(_metadataHydrationPauseUntil!)) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          if (!mounted || widget.service.activeDatabaseName != databaseName) {
            return;
          }
        }
        final batch = missingIds.skip(offset).take(30).toList();
        final metadataRows =
            await widget.service.getObjectMetadataBatch(objectIds: batch);
        await repository.saveObjectDetailsBatch(
          serverName: serverName,
          databaseName: databaseName,
          rows: metadataRows,
        );
        for (final row in metadataRows) {
          final key =
              '${serverName.trim().toLowerCase()}::${databaseName.trim().toLowerCase()}::${_str(row, 'schema_name').toLowerCase()}::${_str(row, 'object_name').toLowerCase()}';
          _ramObjectDetails.remove(key);
        }
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
    } catch (_) {
      // Hydration is resumable: successful batches stay in SQLite and the
      // next activation/reconnect continues with only missing objects.
    } finally {
      _metadataHydrationRunning = false;
      final rerun = _metadataHydrationRequested ||
          (mounted && widget.service.activeDatabaseName != databaseName);
      final rerunForce = _metadataHydrationForceRequested;
      _metadataHydrationRequested = false;
      _metadataHydrationForceRequested = false;
      if (rerun && mounted && widget.isConnected && widget.isActive) {
        Future<void>.delayed(const Duration(milliseconds: 350), () {
          if (mounted && widget.isConnected && widget.isActive) {
            return _hydrateMissingObjectMetadata(force: rerunForce);
          }
        },);
      }
    }
  }

  Future<void> _selectObject(Map<String, dynamic> row) async {
    _activeObjectHydration = null;
    _metadataHydrationPauseUntil =
        DateTime.now().add(const Duration(seconds: 5));
    final schema = _str(row, 'schema_name');
    final name = _str(row, 'object_name');
    final type = _str(row, 'object_type_desc');
    setState(() {
      _selectedPrincipal = null;
      _selectedUserType = null;
      _selectedColumn = null;
      _principalPermissions = [];
      _principalPermissionsLoading = false;
      _schema = schema;
      _object = name;
      _objectType = type;
      // The overview is available from the catalog snapshot. Never hold the
      // workspace behind a network-backed loading spinner.
      _detailLoading = false;
      _columns = [];
      _indexes = [];
      _constraints = [];
      _foreignKeys = [];
      _dependencies = [];
      _definition = null;
      _objectAuxiliary.clear();
      _auxiliaryLoadingTabs.clear();
      _dataPageIndex = 0;
      _dataTotalRows = 0;
      _dataPageLoading = false;
      _dataFilter = '';
      _dataSortColumn = null;
      _dataSortDescending = false;
      _dataColumnWidths.clear();
      _extendedDetailsLoading = false;
      _extendedDetailsLoaded = false;
      _error = null;
    },);
    _notifyPropertiesChanged();

    final server = widget.service.serverName;
    final databaseName = widget.service.activeDatabaseName;
    if (_metadataMode == 'direct' || server.isEmpty || databaseName.isEmpty) {
      _activeObjectHydration = _refreshObjectCoreDetails(schema, name, type);
      unawaited(_activeObjectHydration);
      unawaited(_refreshSelectedObjectDescription(schema, name));
      return;
    }

    try {
      final db = await SqlStudioDatabase.instance;
      final repository = SqlServerMetadataRepository(db);
      final ramKey =
          '${server.trim().toLowerCase()}::${databaseName.trim().toLowerCase()}::${schema.toLowerCase()}::${name.toLowerCase()}';
      final cached = _ramObjectDetails[ramKey] ??
          await repository.loadObjectDetails(
            serverName: server,
            databaseName: databaseName,
            schemaName: schema,
            objectName: name,
          );
      if (cached != null) _rememberObjectDetails(ramKey, cached);
      if (!mounted || _object != name || _schema != schema) return;
      final details = cached?.details ?? <String, dynamic>{};
      if (cached != null) {
        setState(() {
          _columns = _rowsFromDetails(details, 'columns');
          _indexes = _rowsFromDetails(details, 'indexes');
          _constraints = _rowsFromDetails(details, 'constraints');
          _foreignKeys = _rowsFromDetails(details, 'foreignKeys');
          _dependencies = _rowsFromDetails(details, 'dependencies');
          _definition = details['definition']?.toString();
          for (final entry in <String, String>{
            'properties': 'properties',
            'Индексы': 'indexes',
            'Ограничения': 'constraints',
            'Связи': 'foreignKeys',
            'Триггеры': 'triggers',
            'События': 'events',
            'Параметры': 'parameters',
            'Права': 'permissions',
            'SQL': 'sql',
            'Зависимости': 'dependencies',
            'Назначение': 'synonym',
            'Параметры последовательности': 'sequence',
          }.entries) {
            if (details[entry.value] is List) {
              _objectAuxiliary[entry.key] =
                  _rowsFromDetails(details, entry.value);
            }
          }
          if (details['sql'] is List) {
            final sqlRows = _rowsFromDetails(details, 'sql');
            if (sqlRows.isNotEmpty) {
              _objectAuxiliary['SQL'] = sqlRows;
              _definition =
                  sqlRows.first['definition']?.toString() ?? _definition;
            }
          }
          _extendedDetailsLoaded = details.containsKey('indexes') &&
              details.containsKey('constraints') &&
              details.containsKey('foreignKeys') &&
              details.containsKey('dependencies');
        },);
        _notifyPropertiesChanged();
      }
      const requiredKeys = [
        'columns',
        'indexes',
        'constraints',
        'foreignKeys',
        'permissions',
        'parameters',
        'triggers',
        'dependencies',
        'events',
        'properties',
      ];
      final hasCompleteDetails = requiredKeys.every(details.containsKey);
      final isFresh = cached != null &&
          DateTime.now().difference(cached.syncedAt).inSeconds <
              _metadataIntervalSeconds;
      final objectId = int.tryParse(_str(row, 'object_id'));
      if (!hasCompleteDetails || (!isFresh && _autoMetadataRefresh)) {
        if (objectId != null) {
          _activeObjectHydration =
              _refreshSingleObjectMetadata(objectId, schema, name);
          unawaited(_activeObjectHydration);
        } else {
          _activeObjectHydration =
              _refreshObjectCoreDetails(schema, name, type);
          unawaited(_activeObjectHydration);
        }
      }
    } catch (_) {
      // SQLite is an acceleration layer, not a reason to block the explorer.
      unawaited(_refreshObjectCoreDetails(schema, name, type));
    }
    unawaited(_refreshSelectedObjectDescription(schema, name));
  }

  Future<void> _refreshSelectedObjectDescription(
    String schema,
    String objectName,
  ) async {
    try {
      final rows = await widget.service.getObjectProperties(
        schema: schema,
        objectName: objectName,
      );
      if (!mounted || _schema != schema || _object != objectName || rows.isEmpty) {
        return;
      }
      final description = _str(rows.first, 'description');
      setState(() {
        _objectAuxiliary['properties'] = rows;
        for (final row in _objects) {
          if (_str(row, 'schema_name') == schema &&
              _str(row, 'object_name') == objectName) {
            row['description'] = description;
          }
        }
      });
      _notifyPropertiesChanged();
    } catch (_) {
      // Keep the catalog snapshot available if live property lookup fails.
    }
  }

  Future<void> _refreshObjectCoreDetails(
      String schema, String name, String type,) async {
    final server = widget.service.serverName;
    final databaseName = widget.service.activeDatabaseName;
    try {
      final columns = _isTabularType(type)
          ? await widget.service.getColumns(schema: schema, table: name)
          : <Map<String, dynamic>>[];
      final properties = await widget.service
          .getObjectProperties(schema: schema, objectName: name);
      if (!mounted || _object != name || _schema != schema) return;
      setState(() {
        _columns = columns;
        _objectAuxiliary['properties'] = properties;
      },);
      _notifyPropertiesChanged();
      if (_metadataMode != 'direct' &&
          server.isNotEmpty &&
          databaseName.isNotEmpty) {
        final db = await SqlStudioDatabase.instance;
        final repository = SqlServerMetadataRepository(db);
        final existing = await repository.loadObjectDetails(
          serverName: server,
          databaseName: databaseName,
          schemaName: schema,
          objectName: name,
        );
        final merged = Map<String, dynamic>.from(existing?.details ?? {});
        merged['columns'] = columns;
        merged['properties'] = properties;
        await repository.saveObjectDetails(
          serverName: server,
          databaseName: databaseName,
          schemaName: schema,
          objectName: name,
          details: merged,
        );
      }
    } catch (error) {
      if (mounted && _object == name && _schema == schema) {
        setState(
            () => _error = 'Не удалось обновить метаданные объекта: $error',);
      }
    }
  }

  void _rememberObjectDetails(
    String key,
    ({Map<String, dynamic> details, DateTime syncedAt}) value,
  ) {
    _ramObjectDetails.remove(key);
    _ramObjectDetails[key] = value;
    while (_ramObjectDetails.length > 64) {
      _ramObjectDetails.remove(_ramObjectDetails.keys.first);
    }
  }

  Future<void> _refreshSingleObjectMetadata(
      int objectId, String schema, String name,) async {
    final server = widget.service.serverName;
    final databaseName = widget.service.activeDatabaseName;
    try {
      final rows =
          await widget.service.getObjectMetadataBatch(objectIds: [objectId]);
      if (rows.isEmpty) return;
      final db = await SqlStudioDatabase.instance;
      final repository = SqlServerMetadataRepository(db);
      await repository.saveObjectDetailsBatch(
        serverName: server,
        databaseName: databaseName,
        rows: rows,
      );
      final cached = await repository.loadObjectDetails(
        serverName: server,
        databaseName: databaseName,
        schemaName: schema,
        objectName: name,
      );
      if (!mounted || _object != name || _schema != schema || cached == null) {
        return;
      }
      final ramKey =
          '${server.trim().toLowerCase()}::${databaseName.trim().toLowerCase()}::${schema.toLowerCase()}::${name.toLowerCase()}';
      _rememberObjectDetails(ramKey, cached);
      final details = cached.details;
      setState(() {
        _columns = _rowsFromDetails(details, 'columns');
        _indexes = _rowsFromDetails(details, 'indexes');
        _constraints = _rowsFromDetails(details, 'constraints');
        _foreignKeys = _rowsFromDetails(details, 'foreignKeys');
        _dependencies = _rowsFromDetails(details, 'dependencies');
        _definition = details['definition']?.toString();
        for (final entry in <String, String>{
          'properties': 'properties',
          'Индексы': 'indexes',
          'Ограничения': 'constraints',
          'Связи': 'foreignKeys',
          'Триггеры': 'triggers',
          'События': 'events',
          'Параметры': 'parameters',
          'Права': 'permissions',
          'SQL': 'sql',
          'Зависимости': 'dependencies',
          'Назначение': 'synonym',
          'Параметры последовательности': 'sequence',
        }.entries) {
          if (details[entry.value] is List) {
            _objectAuxiliary[entry.key] =
                _rowsFromDetails(details, entry.value);
          }
        }
        if (details['sql'] is List) {
          final sqlRows = _rowsFromDetails(details, 'sql');
          if (sqlRows.isNotEmpty) {
            _objectAuxiliary['SQL'] = sqlRows;
            _definition =
                sqlRows.first['definition']?.toString() ?? _definition;
          }
        }
        _extendedDetailsLoaded = true;
      },);
      _notifyPropertiesChanged();
    } catch (error) {
      if (mounted && _object == name && _schema == schema) {
        setState(() => _error =
            'Не удалось обновить локальные метаданные объекта: $error',);
      }
    }
  }

  Future<void> _loadObjectTab(String tab) async {
    _metadataHydrationPauseUntil =
        DateTime.now().add(const Duration(seconds: 5));
    if (_schema == null ||
        _object == null ||
        _objectAuxiliary.containsKey(tab) ||
        _auxiliaryLoadingTabs.contains(tab)) {
      return;
    }
    final requestedSchema = _schema;
    final requestedObject = _object;
    final pendingHydration = _activeObjectHydration;
    if (pendingHydration != null) {
      setState(() => _auxiliaryLoadingTabs.add(tab));
      await pendingHydration;
      if (!mounted || _schema != requestedSchema || _object != requestedObject) {
        return;
      }
      if (_objectAuxiliary.containsKey(tab)) {
        setState(() => _auxiliaryLoadingTabs.remove(tab));
        return;
      }
      setState(() => _auxiliaryLoadingTabs.remove(tab));
      _activeObjectHydration = null;
    }
    final schema = _schema!;
    final objectName = _object!;
    final objectType = _objectType;
    setState(() => _auxiliaryLoadingTabs.add(tab));
    try {
      List<Map<String, dynamic>> rows;
      switch (tab) {
        case 'Индексы':
        case 'Ограничения':
        case 'Связи':
          await _loadExtendedDetails();
          return;
        case 'Назначение':
          rows = await widget.service
              .getSynonymDetails(schema: schema, objectName: objectName);
          break;
        case 'Параметры последовательности':
          rows = await widget.service
              .getSequenceDetails(schema: schema, objectName: objectName);
          break;
        case 'Зависимости':
          rows = await widget.service.getDependencies(
            schema: schema,
            objectName: objectName,
          );
          break;
        case 'События':
          rows = await widget.service
              .getTriggerEvents(schema: schema, triggerName: objectName);
          break;
        case 'Триггеры':
          rows = await widget.service.getObjectTriggers(
            schema: schema,
            objectName: objectName,
          );
          break;
        case 'Параметры':
          rows = await widget.service.getObjectParameters(
            schema: schema,
            objectName: objectName,
          );
          break;
        case 'Права':
          rows = await widget.service.getObjectPermissions(
            schema: schema,
            objectName: objectName,
          );
          break;
        case 'Данные':
          final result = await widget.service.getObjectDataPage(
            schema: schema,
            objectName: objectName,
            pageIndex: _dataPageIndex,
            pageSize: _dataPageSize,
            filter: _dataFilter,
            sortColumn: _dataSortColumn,
            descending: _dataSortDescending,
          );
          rows = List<Map<String, dynamic>>.from(result['rows'] as List);
          _dataTotalRows = result['total'] as int? ?? 0;
          final dataColumns = result['columns'] as List? ?? [];
          _dataSortColumn ??=
              dataColumns.isEmpty ? null : dataColumns.first.toString();
          break;
        case 'SQL':
          if (objectType == 'SYNONYM') {
            final details = _objectAuxiliary['Назначение'] ??
                await widget.service.getSynonymDetails(
                  schema: schema,
                  objectName: objectName,
                );
            final base =
                details.isEmpty ? '' : _str(details.first, 'base_object_name');
            final target =
                '[${schema.replaceAll(']', ']]')}].[${objectName.replaceAll(']', ']]')}]';
            final definition =
                base.isEmpty ? null : 'CREATE SYNONYM $target FOR $base;';
            rows = definition == null
                ? []
                : [
                    {'definition': definition},
                  ];
          } else if (objectType == 'SEQUENCE_OBJECT') {
            final details = _objectAuxiliary['Параметры последовательности'] ??
                await widget.service.getSequenceDetails(
                  schema: schema,
                  objectName: objectName,
                );
            if (details.isEmpty) {
              rows = [];
            } else {
              final sequence = details.first;
              final dataType = _str(sequence, 'data_type');
              final start = _str(sequence, 'start_value');
              final increment = _str(sequence, 'increment');
              final minimum = _str(sequence, 'minimum_value');
              final maximum = _str(sequence, 'maximum_value');
              final cycling = _str(sequence, 'is_cycling') == '1' ||
                  _str(sequence, 'is_cycling').toLowerCase() == 'true';
              final cached = _str(sequence, 'is_cached') == '1' ||
                  _str(sequence, 'is_cached').toLowerCase() == 'true';
              final cacheSize = _str(sequence, 'cache_size');
              final target =
                  '[${schema.replaceAll(']', ']]')}].[${objectName.replaceAll(']', ']]')}]';
              final definition =
                  'CREATE SEQUENCE $target AS $dataType START WITH $start INCREMENT BY $increment MINVALUE $minimum MAXVALUE $maximum ${cycling ? 'CYCLE' : 'NO CYCLE'} ${cached ? 'CACHE ${cacheSize.isEmpty ? '1' : cacheSize}' : 'NO CACHE'};';
              rows = [
                {'definition': definition},
              ];
            }
          } else {
            final definition = await widget.service.getObjectDefinition(
              schema: schema,
              objectName: objectName,
            );
            rows = definition == null
                ? []
                : [
                    {'definition': definition},
                  ];
          }
          break;
        default:
          rows = [];
      }
      if (!mounted || _schema != schema || _object != objectName) {
        return;
      }
      setState(() {
        _objectAuxiliary[tab] = rows;
        if (tab == 'SQL') {
          _definition =
              rows.isEmpty ? null : rows.first['definition']?.toString();
        }
      },);
      _notifyPropertiesChanged();
      if (_metadataMode != 'direct' && tab != 'Данные') {
        try {
          final db = await SqlStudioDatabase.instance;
          final repository = SqlServerMetadataRepository(db);
          final existing = await repository.loadObjectDetails(
            serverName: widget.service.serverName,
            databaseName: widget.service.activeDatabaseName,
            schemaName: schema,
            objectName: objectName,
          );
          final merged = Map<String, dynamic>.from(existing?.details ?? {});
          final cacheKey = switch (tab) {
            'Триггеры' => 'triggers',
            'События' => 'events',
            'Параметры' => 'parameters',
            'Права' => 'permissions',
            'SQL' => 'sql',
            'Зависимости' => 'dependencies',
            'Назначение' => 'synonym',
            'Параметры последовательности' => 'sequence',
            _ => tab,
          };
          merged[cacheKey] = rows;
          if (tab == 'SQL') merged['definition'] = _definition ?? '';
          await repository.saveObjectDetails(
            serverName: widget.service.serverName,
            databaseName: widget.service.activeDatabaseName,
            schemaName: schema,
            objectName: objectName,
            details: merged,
          );
        } catch (_) {
          // A cache write failure must not discard live metadata.
        }
      }
    } catch (error) {
      if (mounted && _schema == schema && _object == objectName) {
        setState(() => _error = 'Не удалось загрузить раздел «$tab»: $error');
      }
    } finally {
      if (mounted && _schema == schema && _object == objectName) {
        setState(() => _auxiliaryLoadingTabs.remove(tab));
      }
    }
  }

  Future<void> _loadCatalogExtras({required bool principals}) async {
    if (principals
        ? (_catalogPrincipalsLoaded || _catalogPrincipalsLoading)
        : (_catalogTypesLoaded || _catalogTypesLoading)) {
      return;
    }
    final databaseName = widget.service.activeDatabaseName;
    final serverName = widget.service.serverName;
    if (_metadataMode != 'direct' &&
        serverName.isNotEmpty &&
        databaseName.isNotEmpty) {
      try {
        final db = await SqlStudioDatabase.instance;
        final repository = SqlServerMetadataRepository(db);
        final cached = await repository.loadObjectDetails(
          serverName: serverName,
          databaseName: databaseName,
          schemaName: '__catalog',
          objectName: principals ? 'principals' : 'user-defined-types',
        );
        if (!mounted || widget.service.activeDatabaseName != databaseName) {
          return;
        }
        final rows = cached?.details['rows'];
        if (rows is List) {
          setState(() {
            if (principals) {
              _databasePrincipals = rows
                  .map((row) => Map<String, dynamic>.from(row as Map))
                  .toList();
              _catalogPrincipalsLoaded = true;
            } else {
              _userDefinedTypes = rows
                  .map((row) => Map<String, dynamic>.from(row as Map))
                  .toList();
              _catalogTypesLoaded = true;
            }
          },);
        }
        final fresh = cached != null &&
            DateTime.now().difference(cached.syncedAt).inSeconds <
                _metadataIntervalSeconds;
        if (rows is List && (fresh || !_autoMetadataRefresh)) return;
      } catch (_) {
        // Continue with the last in-memory data or a background server refresh.
      }
    }
    unawaited(_refreshCatalogExtras(
        principals: principals,
        serverName: serverName,
        databaseName: databaseName,),);
  }

  Future<void> _refreshCatalogExtras({
    required bool principals,
    required String serverName,
    required String databaseName,
  }) async {
    if (principals ? _catalogPrincipalsLoading : _catalogTypesLoading) return;
    if (!mounted || !widget.isConnected || databaseName.isEmpty) return;
    setState(() {
      _catalogExtrasLoading = true;
      if (principals) {
        _catalogPrincipalsLoading = true;
      } else {
        _catalogTypesLoading = true;
      }
    },);
    try {
      final rows = principals
          ? await widget.service.getDatabasePrincipals()
          : await widget.service.getUserDefinedTypes();
      if (!mounted || widget.service.activeDatabaseName != databaseName) return;
      setState(() {
        if (principals) {
          _databasePrincipals = rows;
          _catalogPrincipalsLoaded = true;
        } else {
          _userDefinedTypes = rows;
          _catalogTypesLoaded = true;
        }
      },);
      if (_metadataMode != 'direct' && serverName.isNotEmpty) {
        try {
          final db = await SqlStudioDatabase.instance;
          final repository = SqlServerMetadataRepository(db);
          await repository.saveObjectDetails(
            serverName: serverName,
            databaseName: databaseName,
            schemaName: '__catalog',
            objectName: principals ? 'principals' : 'user-defined-types',
            details: {'rows': rows},
          );
        } catch (_) {}
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось обновить каталог: $error')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          if (principals) {
            _catalogPrincipalsLoading = false;
          } else {
            _catalogTypesLoading = false;
          }
          _catalogExtrasLoading =
              _catalogPrincipalsLoading || _catalogTypesLoading;
        },);
      }
    }
  }

  Future<void> _reloadDataPage({int? pageIndex, String? filter}) async {
    _metadataHydrationPauseUntil =
        DateTime.now().add(const Duration(seconds: 5));
    if (_schema == null || _object == null || _dataPageLoading) return;
    final schema = _schema!;
    final objectName = _object!;
    setState(() {
      _dataPageLoading = true;
      if (pageIndex != null) _dataPageIndex = pageIndex;
      if (filter != null) _dataFilter = filter;
    },);
    _notifyPropertiesChanged();
    try {
      final result = await widget.service.getObjectDataPage(
        schema: schema,
        objectName: objectName,
        pageIndex: _dataPageIndex,
        pageSize: _dataPageSize,
        filter: _dataFilter,
        sortColumn: _dataSortColumn,
        descending: _dataSortDescending,
      );
      if (!mounted || _schema != schema || _object != objectName) {
        return;
      }
      setState(() {
        _objectAuxiliary['Данные'] =
            List<Map<String, dynamic>>.from(result['rows'] as List);
        _dataTotalRows = result['total'] as int? ?? 0;
        _dataPageLoading = false;
      },);
      _notifyPropertiesChanged();
    } catch (error) {
      if (mounted && _schema == schema && _object == objectName) {
        setState(() => _dataPageLoading = false);
        _notifyPropertiesChanged();
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Не удалось загрузить данные: $error')),);
      }
    }
  }

  List<String> _objectTabs() {
    final tabs = <String>['Обзор'];
    if (_isTabularType(_objectType)) {
      tabs.addAll([
        'Структура',
        'Индексы',
        'Ограничения',
        'Связи',
        'Триггеры',
        'Данные',
      ],);
    } else if (_objectType == 'SYNONYM') {
      tabs.add('Назначение');
    } else if (_objectType == 'SEQUENCE_OBJECT') {
      tabs.add('Параметры последовательности');
    } else if ((_objectType == 'SQL_STORED_PROCEDURE' ||
            _objectType == 'CLR_STORED_PROCEDURE') ||
        _objectType.contains('FUNCTION')) {
      tabs.add('Параметры');
      tabs.add('Зависимости');
    } else if (_objectType == 'SQL_TRIGGER' || _objectType == 'CLR_TRIGGER') {
      tabs.addAll(['События', 'Зависимости']);
    }
    if (_objectType != 'SQL_TRIGGER') tabs.add('Права');
    tabs.add('SQL');
    return tabs;
  }

  Widget _buildObjectWorkspace(String detailQuery) {
    if (_selectedPrincipal != null) return _buildPrincipalWorkspace();
    if (_selectedUserType != null) return _buildUserTypeWorkspace();
    if (_object == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(18),
          child:
              Text('Выберите объект в каталоге', textAlign: TextAlign.center),
        ),
      );
    }
    if (_detailLoading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    final tabs = _objectTabs();
    return DefaultTabController(
      key: ValueKey('$_database.$_schema.$_object'),
      length: tabs.length,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Colors.transparent,
            child: TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              labelStyle:
                  const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
              unselectedLabelStyle: const TextStyle(fontSize: 11),
              onTap: (index) {
                final tab = tabs[index];
                if (tab != 'Обзор' && tab != 'Структура') {
                  _loadObjectTab(tab);
                }
              },
              tabs: [for (final tab in tabs) Tab(text: tab)],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: TabBarView(
              children: [
                for (final tab in tabs) _buildObjectTabBody(tab, detailQuery),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPrincipalWorkspace() {
    final principal = _selectedPrincipal!;
    final isRole = _str(principal, 'type_desc') == 'DATABASE_ROLE';
    final id = _str(principal, 'principal_id');
    final memberships = _databasePrincipals
        .where((row) =>
            _str(row, 'principal_id') == id &&
            _str(row, 'database_role').isNotEmpty,)
        .map((row) => _str(row, 'database_role'))
        .toSet()
        .toList()
      ..sort();
    final members = _databasePrincipals
        .where((row) => _str(row, 'database_role') == _str(principal, 'name'))
        .map((row) => _str(row, 'name'))
        .toSet()
        .toList()
      ..sort();
    final tabs = [
      'Обзор',
      isRole ? 'Участники' : 'Членство в ролях',
      'Разрешения',
    ];
    return DefaultTabController(
      key: ValueKey('principal-$id'),
      length: tabs.length,
      child: Column(children: [
        Material(
            color: Colors.transparent,
            child: TabBar(
              isScrollable: true,
              tabs: [for (final tab in tabs) Tab(text: tab)],
            ),),
        const Divider(height: 1),
        Expanded(
            child: TabBarView(children: [
          ListView(padding: const EdgeInsets.all(12), children: [
            Text(_str(principal, 'name'),
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),),
            for (final entry in <String, String>{
              'Идентификатор': id,
              'Тип субъекта': _str(principal, 'type_desc'),
              'Аутентификация': _str(principal, 'authentication_type_desc'),
              'Схема по умолчанию': _str(principal, 'default_schema_name'),
              'Создан': _str(principal, 'create_date'),
              'Изменён': _str(principal, 'modify_date'),
            }.entries.where((e) => e.value.isNotEmpty))
              ListTile(
                  dense: true,
                  title: Text(entry.key, style: const TextStyle(fontSize: 10)),
                  subtitle: Text(entry.value),),
          ],),
          ListView(children: [
            for (final name in (isRole ? members : memberships))
              ListTile(
                  dense: true,
                  leading: Icon(
                      isRole
                          ? Icons.person_outline
                          : Icons.admin_panel_settings_outlined,
                      size: 17,),
                  title: Text(name),),
            if ((isRole ? members : memberships).isEmpty)
              const ListTile(
                  title: Text('Членство не найдено в доступных метаданных.'),),
          ],),
          _principalPermissionsLoading
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
              : _principalPermissions.isEmpty
                  ? const Center(
                      child: Text(
                          'Явные разрешения не найдены или недоступны текущей учётной записи.',),)
                  : ListView(children: [
                      for (final row in _principalPermissions)
                        ListTile(
                          dense: true,
                          leading: Icon(
                              _str(row, 'state_desc')
                                      .toUpperCase()
                                      .contains('DENY')
                                  ? Icons.block_outlined
                                  : Icons.verified_user_outlined,
                              size: 17,),
                          title: Text(_str(row, 'permission_name')),
                          subtitle: Text(
                              '${_str(row, 'state_desc')} · ${_str(row, 'class_desc')} · ${_str(row, 'securable_name')}',),
                        ),
                    ],),
        ],),),
      ],),
    );
  }

  Widget _buildUserTypeWorkspace() {
    final row = _selectedUserType!;
    final isTable = _str(row, 'is_table_type') == 'true' ||
        _str(row, 'is_table_type') == '1';
    return ListView(padding: const EdgeInsets.all(12), children: [
      Text('${_str(row, 'schema_name')}.${_str(row, 'type_name')}',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),),
      const SizedBox(height: 8),
      for (final entry in <String, String>{
        'Схема': _str(row, 'schema_name'),
        'Имя типа': _str(row, 'type_name'),
        'Идентификатор': _str(row, 'user_type_id'),
        'Категория': isTable
            ? 'Пользовательский табличный тип'
            : 'Пользовательский скалярный тип',
        'Базовый тип': _str(row, 'base_type'),
        'Допускает NULL': _str(row, 'is_nullable'),
        'Максимальная длина': _str(row, 'max_length'),
        'Точность': _str(row, 'precision'),
        'Scale': _str(row, 'scale'),
      }.entries.where((e) => e.value.isNotEmpty))
        ListTile(
            dense: true,
            title: Text(entry.key, style: const TextStyle(fontSize: 10)),
            subtitle: Text(entry.value),),
      const SizedBox(height: 8),
      const Text(
          'Свойства приведены из sys.types. Дополнительные ограничения и использование типа зависят от прав текущего подключения.',
          style: TextStyle(fontSize: 11),),
    ],);
  }

  Widget _buildObjectTabBody(String tab, String detailQuery) {
    if (tab == 'Обзор') {
      final objectRow = _objects.firstWhere(
        (row) =>
            _str(row, 'schema_name') == _schema &&
            _str(row, 'object_name') == _object,
        orElse: () => <String, dynamic>{},
      );
      final propertiesRows = _objectAuxiliary['properties'] ?? [];
      final properties =
          propertiesRows.isEmpty ? <String, dynamic>{} : propertiesRows.first;
      final catalogDescription = _str(objectRow, 'description').trim();
      final objectDescription = catalogDescription.isNotEmpty
          ? catalogDescription
          : _str(properties, 'description');
      final values = <String, String>{
        'Схема': _schema ?? '',
        'Имя': _object ?? '',
        'Тип': _objectType,
        'Создан': _str(objectRow, 'create_date'),
        'Изменён': _str(objectRow, 'modify_date'),
        'ID объекта': _str(properties, 'object_id'),
        'Встроенный объект': _str(properties, 'is_ms_shipped'),
        'Схема привязана': _str(properties, 'is_schema_bound'),
        'Контекст выполнения': _str(properties, 'execute_as_user'),
      };
      return ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Text('$_schema.$_object',
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),),
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 4, children: [
            OutlinedButton.icon(
              onPressed: () async {
                if (_isTableType(_objectType)) {
                  await _loadExtendedDetails();
                  if (mounted) widget.onOpenQuery(_createTableScript());
                } else {
                  _openDefinition();
                }
              },
              icon: const Icon(Icons.code, size: 15),
              label: Text(_isTableType(_objectType)
                  ? 'Скрипт CREATE TABLE'
                  : 'Открыть SQL',),
            ),
            if (_isTableType(_objectType))
              OutlinedButton.icon(
                onPressed: () => widget.onOpenQuery(_script('select')),
                icon: const Icon(Icons.table_view_outlined, size: 15),
                label: const Text('SELECT'),
              ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.error,),
              onPressed: _confirmDropObject,
              icon: const Icon(Icons.delete_outline, size: 15),
              label: const Text('Удалить объект'),
            ),
          ],),
          const SizedBox(height: 8),
          _descriptionEditor(
            current: objectDescription,
            suggestion: _suggestedObjectDescription(),
            onEdit: () => _editDescription(
              current: objectDescription,
              schema: _schema ?? '',
              objectName: _object ?? '',
              objectType: _objectType,
              suggestion: _suggestedObjectDescription(),
            ),
          ),
          const SizedBox(height: 8),
          for (final entry in values.entries.where((e) => e.value.isNotEmpty))
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(entry.key, style: const TextStyle(fontSize: 10)),
              subtitle: Text(entry.value, style: const TextStyle(fontSize: 12)),
            ),
          if (_isTabularType(_objectType))
            Text('Столбцов: ${_columns.length}',
                style: const TextStyle(fontSize: 12),),
          if (_isModuleType(_objectType))
            const Text(
                'Модуль SQL Server. Исходный текст доступен во вкладке SQL.',
                style: TextStyle(fontSize: 11),),
        ],
      );
    }
    if (tab == 'Структура') {
      final filtered = _columns
          .where(
            (row) =>
                _str(row, 'COLUMN_NAME').toLowerCase().contains(detailQuery) ||
                _str(row, 'DATA_TYPE').toLowerCase().contains(detailQuery),
          )
          .toList();
      return Column(children: [
        if (_objectType == 'USER_TABLE')
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
            child: Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _showAddColumnDialog,
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('Добавить столбец'),
                ),),
          ),
        Expanded(
            child: filtered.isEmpty
                ? const Center(child: Text('Столбцы не найдены.'))
                : ListView(children: [
                    for (final row in filtered)
                      ListTile(
                        dense: true,
                        leading:
                            const Icon(Icons.view_column_outlined, size: 17),
                        title: Text(
                            '${_str(row, 'COLUMN_NAME')}  ·  ${_str(row, 'DATA_TYPE')}',
                            style: const TextStyle(fontSize: 12),),
                        subtitle: Text(
                            [
                              _str(row, 'IS_NULLABLE') == 'YES'
                                  ? 'NULL'
                                  : 'NOT NULL',
                              if (_str(row, 'is_identity') == '1' ||
                                  _str(row, 'is_identity').toLowerCase() ==
                                      'true')
                                'IDENTITY',
                              if (_str(row, 'is_computed') == '1' ||
                                  _str(row, 'is_computed').toLowerCase() ==
                                      'true')
                                'COMPUTED',
                              if (_str(row, 'max_length').isNotEmpty)
                                'Длина: ${_str(row, 'max_length')}',
                              if (_str(row, 'precision').isNotEmpty)
                                'Точность: ${_str(row, 'precision')}',
                              if (_str(row, 'scale').isNotEmpty)
                                'Scale: ${_str(row, 'scale')}',
                              if (_str(row, 'default_definition').isNotEmpty)
                                'DEFAULT ${_str(row, 'default_definition')}',
                              if (_str(row, 'computed_definition').isNotEmpty)
                                'AS ${_str(row, 'computed_definition')}',
                              if (_str(row, 'description').isNotEmpty)
                                _str(row, 'description'),
                            ].join(' · '),
                            style: const TextStyle(fontSize: 10),),
                        trailing: _objectType == 'USER_TABLE' &&
                                _str(row, 'is_identity') != '1' &&
                                _str(row, 'is_identity').toLowerCase() !=
                                    'true' &&
                                _str(row, 'is_computed') != '1' &&
                                _str(row, 'is_computed').toLowerCase() != 'true'
                            ? IconButton(
                                tooltip: 'Удалить столбец',
                                onPressed: () => _confirmDropColumn(
                                    _str(row, 'COLUMN_NAME'),),
                                icon:
                                    const Icon(Icons.delete_outline, size: 16),
                              )
                            : null,
                      ),
                  ],),),
      ],);
    }
    if (tab == 'SQL') {
      final loading = _auxiliaryLoadingTabs.contains(tab);
      if (loading) {
        return const Center(child: CircularProgressIndicator(strokeWidth: 2));
      }
      if (!_objectAuxiliary.containsKey(tab)) {
        return Center(
            child: OutlinedButton.icon(
          onPressed: () => _loadObjectTab(tab),
          icon: const Icon(Icons.download_outlined),
          label: const Text('Загрузить SQL definition'),
        ),);
      }
      final sql = _definition ?? '';
      if (sql.isEmpty) {
        return const Center(
            child: Text(
                'SQL definition недоступен. Возможны ограничения прав или объект не является SQL-модулем.',
              ),
            );
      }
      return Column(
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => widget.onOpenQuery(sql),
              icon: const Icon(Icons.open_in_new, size: 16),
              label: const Text('Открыть в SQL Studio'),
            ),
          ),
          Expanded(
              child: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: SelectableText(sql,
                style: const TextStyle(fontFamily: 'Consolas', fontSize: 12),),
          ),),
        ],
      );
    }
    if (tab == 'Индексы' || tab == 'Ограничения' || tab == 'Связи') {
      if (!_extendedDetailsLoaded && !_extendedDetailsLoading) {
        return Center(
            child: OutlinedButton.icon(
          onPressed: _loadExtendedDetails,
          icon: const Icon(Icons.download_outlined),
          label: const Text('Загрузить метаданные'),
        ),);
      }
      if (_extendedDetailsLoading) {
        return const Center(child: CircularProgressIndicator(strokeWidth: 2));
      }
      final rows = tab == 'Индексы'
          ? _indexes
          : tab == 'Ограничения'
              ? _constraints
              : tab == 'Связи'
                  ? [..._foreignKeys, ..._dependencies]
                  : _dependencies;
      if (rows.isEmpty) {
        return Center(child: Text('Для объекта нет данных в разделе «$tab».'));
      }
      return ListView(children: [
        for (final row in rows)
          ListTile(
            dense: true,
            leading: Icon(
                tab == 'Индексы'
                    ? Icons.account_tree_outlined
                    : tab == 'Связи'
                        ? Icons.hub_outlined
                        : Icons.rule_outlined,
                size: 17,),
            title: Text(
                [
                  _str(row, 'index_name'),
                  _str(row, 'constraint_name'),
                  _str(row, 'foreign_key_name'),
                  _str(row, 'referenced_object'),
                ].firstWhere((value) => value.isNotEmpty,
                    orElse: () => 'Объект метаданных',),
                style: const TextStyle(fontSize: 11),),
            subtitle: Text(
                row.entries
                    .map((e) => '${e.key}: ${e.value ?? ''}')
                    .join(' · '),
                style: const TextStyle(fontSize: 10),),
          ),
      ],);
    }
    final rows = _objectAuxiliary[tab];
    if (_auxiliaryLoadingTabs.contains(tab)) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (rows == null) {
      return Center(
          child: OutlinedButton.icon(
        onPressed: () => _loadObjectTab(tab),
        icon: const Icon(Icons.download_outlined),
        label: Text('Загрузить: $tab'),
      ),);
    }
    if (tab == 'Данные') {
      final columns = rows.isEmpty
          ? _columns
              .map((row) => _str(row, 'COLUMN_NAME'))
              .where((v) => v.isNotEmpty)
              .toList()
          : rows.first.keys.toList();
      final pageCount = (_dataTotalRows / _dataPageSize).ceil();
      return Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
          child: Row(children: [
            Expanded(
                child: TextFormField(
              key: ValueKey('data-filter-$_schema-$_object'),
              initialValue: _dataFilter,
              onFieldSubmitted: (value) =>
                  _reloadDataPage(pageIndex: 0, filter: value),
              decoration: const InputDecoration(
                hintText: 'Фильтр по всем столбцам',
                prefixIcon: Icon(Icons.search, size: 17),
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),),
            const SizedBox(width: 8),
            DropdownButton<int>(
              value: _dataPageSize,
              items: const [25, 50, 100, 200]
                  .map((value) => DropdownMenuItem(
                        value: value,
                        child: Text('$value / стр.'),
                      ),)
                  .toList(),
              onChanged: _dataPageLoading
                  ? null
                  : (value) {
                      if (value != null) {
                        _dataPageSize = value;
                        _reloadDataPage(pageIndex: 0);
                      }
                    },
            ),
            if (_objectType == 'USER_TABLE')
              IconButton(
                tooltip: 'Добавить строку',
                onPressed: _dataPageLoading ? null : () => _editDataRow(null),
                icon: const Icon(Icons.add, size: 18),
              ),
            IconButton(
              tooltip: 'Обновить данные',
              onPressed: _dataPageLoading ? null : () => _reloadDataPage(),
              icon: const Icon(Icons.refresh, size: 17),
            ),
          ],),
        ),
        Expanded(
          child: _dataPageLoading
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
              : rows.isEmpty
                  ? const Center(
                      child: Text('Нет строк, соответствующих фильтру.'),)
                  : Scrollbar(
                      child: LayoutBuilder(
                        builder: (context, constraints) => SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minWidth: constraints.maxWidth,
                              minHeight: constraints.maxHeight,
                            ),
                            child: Align(
                              alignment: Alignment.topLeft,
                              child: SingleChildScrollView(
                                child: DataTable(
                                  headingRowColor: WidgetStateProperty.all(
                                    Theme.of(context).colorScheme.surfaceContainerHigh,
                                  ),
                                  headingRowHeight: 36,
                                  dataRowMinHeight: 32,
                                  dataRowMaxHeight: 56,
                                  horizontalMargin: 0,
                                  columnSpacing: 0,
                                  showCheckboxColumn: false,
                                  columns: [
                                    for (final column in columns)
                                      DataColumn(
                                        label: SizedBox(
                                          width: _dataColumnWidths.putIfAbsent(
                                            column,
                                            () => 180,
                                          ),
                                          height: 36,
                                          child: Row(
                                            children: [
                                              Expanded(
                                                child: InkWell(
                                                  onTap: () {
                                                    setState(() {
                                                      if (_dataSortColumn == column) {
                                                        _dataSortDescending = !_dataSortDescending;
                                                      } else {
                                                        _dataSortColumn = column;
                                                        _dataSortDescending = false;
                                                      }
                                                    });
                                                    _reloadDataPage(pageIndex: 0);
                                                  },
                                                  child: Padding(
                                                    padding: const EdgeInsets.symmetric(horizontal: 8),
                                                    child: Row(
                                                      children: [
                                                        Expanded(
                                                          child: Align(
                                                            alignment: Alignment.centerLeft,
                                                            child: Text(
                                                              column,
                                                              maxLines: 1,
                                                              overflow: TextOverflow.ellipsis,
                                                              style: const TextStyle(
                                                                fontSize: 11,
                                                                fontWeight: FontWeight.w600,
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                        if (_dataSortColumn == column)
                                                          Icon(
                                                            _dataSortDescending
                                                                ? Icons.arrow_downward
                                                                : Icons.arrow_upward,
                                                            size: 14,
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
                                                  onHorizontalDragUpdate: (details) {
                                                    setState(() {
                                                      _dataColumnWidths[column] =
                                                          (_dataColumnWidths[column]! + details.delta.dx)
                                                              .clamp(80.0, 600.0)
                                                              .toDouble();
                                                    });
                                                  },
                                                  child: MouseRegion(
                                                    cursor: SystemMouseCursors.resizeColumn,
                                                    child: SizedBox(
                                                      width: 8,
                                                      height: 30,
                                                      child: Center(
                                                        child: Container(
                                                          width: 2,
                                                          height: 20,
                                                          decoration: BoxDecoration(
                                                            color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.35),
                                                            borderRadius: BorderRadius.circular(2),
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    if (_objectType == 'USER_TABLE')
                                      const DataColumn(
                                        label: SizedBox(
                                          width: 88,
                                          height: 36,
                                          child: Align(
                                            alignment: Alignment.centerLeft,
                                            child: Padding(
                                              padding: EdgeInsets.only(left: 8),
                                              child: Text('Действия', style: TextStyle(fontSize: 11)),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                  rows: [
                                    for (final row in rows)
                                      DataRow(
                                        cells: [
                                          for (final column in columns)
                                            DataCell(
                                              SizedBox(
                                                width: _dataColumnWidths[column] ?? 180,
                                                child: Padding(
                                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                                  child: Align(
                                                    alignment: Alignment.centerLeft,
                                                    child: SelectableText(
                                                      row[column]?.toString() ?? 'NULL',
                                                      style: const TextStyle(fontSize: 10),
                                                      maxLines: 2,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          if (_objectType == 'USER_TABLE')
                                            DataCell(
                                              SizedBox(
                                                width: 88,
                                                child: Align(
                                                  alignment: Alignment.centerLeft,
                                                  child: Row(
                                                    mainAxisSize: MainAxisSize.min,
                                                    children: [
                                                      IconButton(
                                                        tooltip: 'Изменить строку',
                                                        visualDensity: VisualDensity.compact,
                                                        onPressed: () => _editDataRow(row),
                                                        icon: const Icon(Icons.edit_outlined, size: 16),
                                                      ),
                                                      IconButton(
                                                        tooltip: 'Удалить строку',
                                                        visualDensity: VisualDensity.compact,
                                                        onPressed: () => _deleteDataRow(row),
                                                        icon: const Icon(Icons.delete_outline, size: 16),
                                                      ),
                                                    ],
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
                        ),
                      ),
                    ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: Row(children: [
            Text(
                'Строк: $_dataTotalRows · Страница ${_dataTotalRows == 0 ? 0 : _dataPageIndex + 1} из $pageCount',
                style: const TextStyle(fontSize: 10),),
            const Spacer(),
            IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Предыдущая страница',
                onPressed: _dataPageLoading || _dataPageIndex <= 0
                    ? null
                    : () => _reloadDataPage(pageIndex: _dataPageIndex - 1),
                icon: const Icon(Icons.chevron_left, size: 18),),
            IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Следующая страница',
                onPressed: _dataPageLoading || _dataPageIndex + 1 >= pageCount
                    ? null
                    : () => _reloadDataPage(pageIndex: _dataPageIndex + 1),
                icon: const Icon(Icons.chevron_right, size: 18),),
          ],),
        ),
      ],);
    }
    if (rows.isEmpty) {
      return Center(
        child: Text('Нет данных для раздела «$tab» или недостаточно прав.'),
      );
    }
    return ListView(
      children: [
        for (final row in rows)
          ListTile(
            dense: true,
            leading: Icon(
                tab == 'Параметры'
                    ? Icons.tune
                    : tab == 'Триггеры'
                        ? Icons.bolt_outlined
                        : Icons.security_outlined,
                size: 17,),
            title: Text(
                [
                  _str(row, 'parameter_name'),
                  _str(row, 'trigger_name'),
                  _str(row, 'event_type'),
                  _str(row, 'permission_name'),
                  _str(row, 'base_object_name'),
                  _str(row, 'sequence_name'),
                ].firstWhere((value) => value.isNotEmpty,
                    orElse: () => 'Метаданные',),
                style: const TextStyle(fontSize: 11),),
            subtitle: Text(
                row.entries
                    .where((e) => e.key != 'definition')
                    .map((e) => '${e.key}: ${e.value ?? ''}')
                    .join(' · '),
                style: const TextStyle(fontSize: 10),),
            trailing: tab == 'Триггеры' && row['definition'] != null
                ? IconButton(
                    tooltip: 'Открыть SQL триггера',
                    onPressed: () =>
                        widget.onOpenQuery(row['definition'].toString()),
                    icon: const Icon(Icons.open_in_new, size: 16),
                  )
                : null,
          ),
      ],
    );
  }

  List<Map<String, dynamic>> _rowsFromDetails(
    Map<String, dynamic> details,
    String key,
  ) {
    final value = details[key];
    if (value is! List) return [];
    return value.map((row) => Map<String, dynamic>.from(row as Map)).toList();
  }

  Future<void> _loadExtendedDetails({bool force = false}) async {
    if ((!force && _extendedDetailsLoaded) ||
        _extendedDetailsLoading ||
        _schema == null ||
        _object == null) {
      return;
    }
    final requestedSchema = _schema;
    final requestedObject = _object;
    final pendingHydration = _activeObjectHydration;
    if (pendingHydration != null) {
      setState(() => _extendedDetailsLoading = true);
      await pendingHydration;
      if (!mounted || _schema != requestedSchema || _object != requestedObject) {
        return;
      }
      if (!force && _extendedDetailsLoaded) {
        setState(() => _extendedDetailsLoading = false);
        return;
      }
      setState(() => _extendedDetailsLoading = false);
    }
    if (!force && _extendedDetailsLoaded) return;
    final schema = _schema!;
    final objectName = _object!;
    setState(() => _extendedDetailsLoading = true);
    try {
      final values = await Future.wait([
        widget.service
            .getIndexes(
              schema: schema,
              objectName: objectName,
            )
            .catchError((_) => <Map<String, dynamic>>[]),
        widget.service
            .getConstraints(
              schema: schema,
              objectName: objectName,
            )
            .catchError((_) => <Map<String, dynamic>>[]),
        widget.service
            .getForeignKeys(
              schema: schema,
              objectName: objectName,
            )
            .catchError((_) => <Map<String, dynamic>>[]),
        widget.service
            .getDependencies(
              schema: schema,
              objectName: objectName,
            )
            .catchError((_) => <Map<String, dynamic>>[]),
      ],);
      if (!mounted || _schema != schema || _object != objectName) {
        return;
      }
      setState(() {
        _indexes = values[0];
        _constraints = values[1];
        _foreignKeys = values[2];
        _dependencies = values[3];
        _extendedDetailsLoaded = true;
      },);
      _notifyPropertiesChanged();
      if (_metadataMode != 'direct' &&
          widget.service.serverName.isNotEmpty &&
          widget.service.activeDatabaseName.isNotEmpty) {
        try {
          final db = await SqlStudioDatabase.instance;
          final repository = SqlServerMetadataRepository(db);
          final existing = await repository.loadObjectDetails(
            serverName: widget.service.serverName,
            databaseName: widget.service.activeDatabaseName,
            schemaName: schema,
            objectName: objectName,
          );
          final merged = Map<String, dynamic>.from(existing?.details ?? {});
          merged.addAll({
            'columns': _columns,
            'indexes': values[0],
            'constraints': values[1],
            'foreignKeys': values[2],
            'dependencies': values[3],
          },);
          await repository.saveObjectDetails(
            serverName: widget.service.serverName,
            databaseName: widget.service.activeDatabaseName,
            schemaName: schema,
            objectName: objectName,
            details: merged,
          );
        } catch (_) {
          // A cache write failure does not invalidate the loaded metadata.
        }
      }
    } finally {
      if (mounted && _schema == schema && _object == objectName) {
        setState(() => _extendedDetailsLoading = false);
      }
    }
  }

  Map<String, Map<String, List<Map<String, dynamic>>>> _buildObjectCatalogIndex(
    List<Map<String, dynamic>> rows,
  ) {
    final result = <String, Map<String, List<Map<String, dynamic>>>>{};
    for (final row in rows) {
      final schema = _str(row, 'schema_name');
      final category = _catalogCategory(row);
      final categories = result.putIfAbsent(
          schema, () => <String, List<Map<String, dynamic>>>{},);
      (categories[category] ??= <Map<String, dynamic>>[]).add(row);
    }
    for (final categories in result.values) {
      for (final values in categories.values) {
        values.sort((a, b) => _str(a, 'object_name')
            .toLowerCase()
            .compareTo(_str(b, 'object_name').toLowerCase()),);
      }
    }
    return result;
  }

  final Set<String> _expandedSchemas = <String>{};
  final Set<String> _expandedCatalogCategories = <String>{};
  bool _securityCatalogExpanded = false;
  bool _securityUsersExpanded = false;
  bool _securityRolesExpanded = false;

  String _catalogCategory(Map<String, dynamic> row) {
    final type = _str(row, 'object_type_desc');
    if (type == 'USER_TABLE' ||
        type == 'SYSTEM_TABLE' ||
        type == 'INTERNAL_TABLE') {
      return 'Таблицы';
    }
    if (type == 'VIEW' || type == 'SYSTEM_VIEW') return 'Представления';
    if (type.contains('STORED_PROCEDURE')) return 'Хранимые процедуры';
    if (type.contains('FUNCTION') || type == 'SQL_AGGREGATE') return 'Функции';
    if (type.contains('TRIGGER')) return 'Триггеры';
    if (type == 'SYNONYM') return 'Синонимы';
    if (type == 'SEQUENCE_OBJECT') return 'Последовательности';
    if (type.contains('CONSTRAINT')) return 'Ограничения и ключи';
    return 'Другие объекты';
  }

  IconData _categoryIcon(String category) => switch (category) {
        'Таблицы' => Icons.table_chart_outlined,
        'Представления' => Icons.visibility_outlined,
        'Хранимые процедуры' => Icons.play_circle_outline,
        'Функции' => Icons.functions,
        'Триггеры' => Icons.bolt_outlined,
        'Синонимы' => Icons.shortcut_outlined,
        'Последовательности' => Icons.format_list_numbered_outlined,
        'Ограничения и ключи' => Icons.rule_outlined,
        _ => Icons.folder_outlined,
      };

  Widget _buildSchemaTree(ThemeData theme) {
    final groups = _objectCategoriesBySchema;
    final schemas = <String>{...groups.keys};
    if (_userDefinedTypes.isNotEmpty) {
      schemas.addAll(_userDefinedTypes.map((row) => _str(row, 'schema_name')));
    }
    final query = _objectSearch.trim().toLowerCase();
    final sortedSchemas = schemas.where((value) => value.isNotEmpty).toList()
      ..sort();
    final rows = <({
      String kind,
      String title,
      int count,
      String schema,
      String category,
      Map<String, dynamic>? data
    })>[];

    for (final schema in sortedSchemas) {
      final allCategories =
          groups[schema] ?? const <String, List<Map<String, dynamic>>>{};
      final typeRows = _userDefinedTypes
          .where((row) =>
              _str(row, 'schema_name') == schema &&
              (query.isEmpty ||
                  schema.toLowerCase().contains(query) ||
                  _str(row, 'type_name').toLowerCase().contains(query)),)
          .toList();
      final categoryOrder = <String>[
        'Таблицы',
        'Представления',
        'Хранимые процедуры',
        'Функции',
        'Триггеры',
        'Синонимы',
        'Последовательности',
        'Ограничения и ключи',
        'Другие объекты',
      ];
      final categories =
          <({String name, int count, List<Map<String, dynamic>> objects})>[];
      var schemaObjectCount = 0;
      for (final category in categoryOrder) {
        final allRows =
            allCategories[category] ?? const <Map<String, dynamic>>[];
        final filteredRows = query.isEmpty ||
                schema.toLowerCase().contains(query)
            ? allRows
            : allRows
                .where(
                  (row) =>
                      _str(row, 'object_name').toLowerCase().contains(query) ||
                      _str(row, 'object_type_desc').toLowerCase().contains(query) ||
                      _str(row, 'description').toLowerCase().contains(query) ||
                      (_isTabularType(_str(row, 'object_type_desc')) &&
                          (_catalogColumnsByObject[
                                      '${schema.toLowerCase()}::${_str(row, 'object_name').toLowerCase()}'] ??
                                  const <Map<String, dynamic>>[])
                              .any(
                            (column) =>
                                _str(column, 'COLUMN_NAME')
                                    .toLowerCase()
                                    .contains(query) ||
                                _str(column, 'description')
                                    .toLowerCase()
                                    .contains(query),
                          )),
                )
                .toList();
        if (filteredRows.isEmpty) continue;
        schemaObjectCount += filteredRows.length;
        categories.add((
          name: category,
          count: filteredRows.length,
          objects: filteredRows
        ),);
      }
      if (typeRows.isNotEmpty ||
          (!_catalogTypesLoaded && _catalogExtrasLoading)) {
        categories.add((
          name: 'Пользовательские типы данных',
          count: typeRows.length,
          objects: const []
        ),);
      }
      if (categories.isEmpty && query.isNotEmpty) continue;
      rows.add((
        kind: 'schema',
        title: schema,
        count: schemaObjectCount + typeRows.length,
        schema: schema,
        category: '',
        data: null
      ),);
      if (!_expandedSchemas.contains(schema)) continue;
      for (final category in categories) {
        rows.add((
          kind: 'category',
          title: category.name,
          count: category.count,
          schema: schema,
          category: category.name,
          data: null
        ),);
        final categoryKey = '$schema::${category.name}';
        if (!_expandedCatalogCategories.contains(categoryKey)) continue;
        if (category.name == 'Пользовательские типы данных') {
          typeRows.sort((a, b) => _str(a, 'type_name')
              .toLowerCase()
              .compareTo(_str(b, 'type_name').toLowerCase()),);
          for (final item in typeRows) {
            rows.add((
              kind: 'userType',
              title: _str(item, 'type_name'),
              count: 0,
              schema: schema,
              category: category.name,
              data: item
            ),);
          }
        } else {
          for (final item in category.objects) {
            final objectName = _str(item, 'object_name');
            final objectType = _str(item, 'object_type_desc');
            final objectKey = '${schema.toLowerCase()}::${objectName.toLowerCase()}';
            rows.add((
              kind: 'object',
              title: objectName,
              count: 0,
              schema: schema,
              category: category.name,
              data: item
            ),);
            final catalogColumns = _catalogColumnsByObject[objectKey] ?? const <Map<String, dynamic>>[];
            final hasMatchingColumn =
                query.isNotEmpty &&
                catalogColumns.any(
                  (column) =>
                      _str(column, 'COLUMN_NAME').toLowerCase().contains(query) ||
                      _str(column, 'description').toLowerCase().contains(query),
                );
            if (_isTabularType(objectType) &&
                (_expandedTabularObjects.contains(objectKey) || hasMatchingColumn)) {
              if (_catalogColumnLoading.contains(objectKey)) {
                rows.add((kind: 'columnLoading', title: 'Загрузка столбцов…', count: 0, schema: schema, category: category.name, data: null),);
              }
              final columns = _catalogColumnsByObject[objectKey] ?? const <Map<String, dynamic>>[];
              for (final column in columns) {
                final columnName = _str(column, 'COLUMN_NAME');
                if (query.isNotEmpty &&
                    !columnName.toLowerCase().contains(query) &&
                    !_str(column, 'description').toLowerCase().contains(query) &&
                    !objectName.toLowerCase().contains(query) &&
                    !schema.toLowerCase().contains(query)) {
                  continue;
                }
                rows.add((
                  kind: 'column',
                  title: columnName,
                  count: 0,
                  schema: schema,
                  category: category.name,
                  data: {...column, '__parent_object': item},
                ),);
              }
            }
          }
        }
      }
    }

    final principalById = <String, Map<String, dynamic>>{};
    for (final principal in _databasePrincipals) {
      principalById.putIfAbsent(
          _str(principal, 'principal_id'), () => principal,);
    }
    final principals = principalById.values;
    final users = principals
        .where((row) =>
            _str(row, 'type_desc') != 'DATABASE_ROLE' &&
            (query.isEmpty || _str(row, 'name').toLowerCase().contains(query)),)
        .toList()
      ..sort((a, b) => _str(a, 'name').compareTo(_str(b, 'name')));
    final roles = principals
        .where((row) =>
            _str(row, 'type_desc') == 'DATABASE_ROLE' &&
            (query.isEmpty || _str(row, 'name').toLowerCase().contains(query)),)
        .toList()
      ..sort((a, b) => _str(a, 'name').compareTo(_str(b, 'name')));
    rows.add((
      kind: 'security',
      title: 'Безопасность',
      count: users.length + roles.length,
      schema: '',
      category: '',
      data: null
    ),);
    if (_securityCatalogExpanded) {
      rows.add((
        kind: 'securityGroup',
        title: 'Пользователи',
        count: users.length,
        schema: '',
        category: 'users',
        data: null
      ),);
      if (_securityUsersExpanded) {
        if (!_catalogPrincipalsLoaded && _catalogExtrasLoading) {
          rows.add((
            kind: 'loading',
            title: 'Загрузка пользователей…',
            count: 0,
            schema: '',
            category: '',
            data: null
          ),);
        }
        for (final item in users) {
          rows.add((
            kind: 'principal',
            title: _str(item, 'name'),
            count: 0,
            schema: '',
            category: 'user',
            data: item
          ),);
        }
      }
      rows.add((
        kind: 'securityGroup',
        title: 'Роли',
        count: roles.length,
        schema: '',
        category: 'roles',
        data: null
      ),);
      if (_securityRolesExpanded) {
        if (!_catalogPrincipalsLoaded && _catalogExtrasLoading) {
          rows.add((
            kind: 'loading',
            title: 'Загрузка ролей…',
            count: 0,
            schema: '',
            category: '',
            data: null
          ),);
        }
        for (final item in roles) {
          rows.add((
            kind: 'principal',
            title: _str(item, 'name'),
            count: 0,
            schema: '',
            category: 'role',
            data: item
          ),);
        }
      }
    }

    return ListView.builder(
      itemCount: rows.length,
      itemBuilder: (context, index) {
        final row = rows[index];
        switch (row.kind) {
          case 'schema':
            return _catalogTreeHeader(
              title: row.title,
              count: row.count,
              icon: Icons.folder_outlined,
              expanded: _expandedSchemas.contains(row.schema),
              depth: 0,
              onTap: () {
                setState(() {
                  if (!_expandedSchemas.add(row.schema)) {
                    _expandedSchemas.remove(row.schema);
                  }
                },);
                if (!_catalogTypesLoaded) _loadCatalogExtras(principals: false);
              },
            );
          case 'category':
            final key = '${row.schema}::${row.category}';
            return _catalogTreeHeader(
              title: row.title,
              count: row.count,
              icon: _categoryIcon(row.title),
              expanded: _expandedCatalogCategories.contains(key),
              depth: 1,
              onTap: () {
                setState(() {
                  if (!_expandedCatalogCategories.add(key)) {
                    _expandedCatalogCategories.remove(key);
                  }
                },);
                if (row.title == 'Пользовательские типы данных' &&
                    !_catalogTypesLoaded) {
                  _loadCatalogExtras(principals: false);
                }
              },
            );
          case 'object':
            return Padding(
                padding: const EdgeInsets.only(left: 30),
                child: _objectTile(row.data!, theme),);
          case 'column':
            return Padding(
              padding: const EdgeInsets.only(left: 48),
              child: _columnTile(row.data!, theme),
            );
          case 'columnLoading':
            return const Padding(
              padding: EdgeInsets.fromLTRB(68, 6, 12, 6),
              child: LinearProgressIndicator(minHeight: 2),
            );
          case 'userType':
            return Padding(
                padding: const EdgeInsets.only(left: 30),
                child: _userTypeTile(row.data!),);
          case 'security':
            return _catalogTreeHeader(
              title: row.title,
              count: row.count,
              icon: Icons.security_outlined,
              expanded: _securityCatalogExpanded,
              depth: 0,
              onTap: () {
                setState(
                    () => _securityCatalogExpanded = !_securityCatalogExpanded,);
                if (!_catalogPrincipalsLoaded) {
                  _loadCatalogExtras(principals: true);
                }
              },
            );
          case 'securityGroup':
            final expanded = row.category == 'users'
                ? _securityUsersExpanded
                : _securityRolesExpanded;
            return _catalogTreeHeader(
              title: row.title,
              count: row.count,
              icon: row.category == 'users'
                  ? Icons.person_outline
                  : Icons.admin_panel_settings_outlined,
              expanded: expanded,
              depth: 1,
              onTap: () => setState(() {
                if (row.category == 'users') {
                  _securityUsersExpanded = !_securityUsersExpanded;
                } else {
                  _securityRolesExpanded = !_securityRolesExpanded;
                }
              },),
            );
          case 'principal':
            return Padding(
                padding: const EdgeInsets.only(left: 30),
                child:
                    _principalTile(row.data!, isRole: row.category == 'role'),);
          default:
            return const Padding(
              padding: EdgeInsets.fromLTRB(44, 8, 8, 8),
              child: LinearProgressIndicator(minHeight: 2),
            );
        }
      },
    );
  }

  Widget _catalogTreeHeader({
    required String title,
    required int count,
    required IconData icon,
    required bool expanded,
    required int depth,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 38,
          child: Padding(
            padding: EdgeInsets.only(left: 8.0 + depth * 16.0, right: 8),
            child: Row(children: [
              Icon(icon, size: 17),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight:
                              depth == 0 ? FontWeight.w600 : FontWeight.w500,),),),
              Text('$count', style: Theme.of(context).textTheme.labelSmall),
              const SizedBox(width: 5),
              Icon(expanded ? Icons.expand_less : Icons.expand_more, size: 17),
            ],),
          ),
        ),
      ),
    );
  }

  Text _catalogMatchText(
    String value, {
    required ThemeData theme,
    double fontSize = 11,
    int? maxLines,
  }) {
    final query = _objectSearch.trim();
    final baseStyle = TextStyle(
      fontSize: fontSize,
      color: theme.colorScheme.onSurface,
    );
    if (query.isEmpty) {
      return Text(
        value,
        maxLines: maxLines,
        overflow: maxLines == null ? TextOverflow.clip : TextOverflow.ellipsis,
        style: baseStyle,
      );
    }

    final lowerValue = value.toLowerCase();
    final lowerQuery = query.toLowerCase();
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
      spans.add(
        TextSpan(
          text: value.substring(matchIndex, matchIndex + query.length),
          style: TextStyle(
            fontSize: fontSize + 1.5,
            fontWeight: FontWeight.w800,
            color: theme.extension<AppThemeColors>()?.catalogSearchMatch ??
                theme.colorScheme.primary,
          ),
        ),
      );
      offset = matchIndex + query.length;
    }

    return Text.rich(
      TextSpan(children: spans),
      maxLines: maxLines,
      overflow: maxLines == null ? TextOverflow.clip : TextOverflow.ellipsis,
      style: baseStyle,
    );
  }

  Widget _userTypeTile(Map<String, dynamic> row) {
    final selected = identical(_selectedUserType, row) ||
        (_selectedUserType != null &&
            _str(_selectedUserType!, 'user_type_id') ==
                _str(row, 'user_type_id'));
    return ListTile(
      dense: true,
      visualDensity: VisualDensity.compact,
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      selected: selected,
      leading: const Icon(Icons.data_object_outlined, size: 17),
      title: _catalogMatchText(_str(row, 'type_name'), theme: Theme.of(context)),
      subtitle: Text(
          _str(row, 'is_table_type') == 'true' ||
                  _str(row, 'is_table_type') == '1'
              ? 'Табличный тип'
              : 'Базовый: ${_str(row, 'base_type')}',
          style: const TextStyle(fontSize: 10),),
      onTap: () => _selectUserType(row),
    );
  }

  Widget _principalTile(Map<String, dynamic> row, {required bool isRole}) {
    final selected = _selectedPrincipal != null &&
        _str(_selectedPrincipal!, 'principal_id') == _str(row, 'principal_id');
    return ListTile(
      dense: true,
      visualDensity: VisualDensity.compact,
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      selected: selected,
      leading: Icon(
          isRole ? Icons.admin_panel_settings_outlined : Icons.person_outline,
          size: 17,),
      title: _catalogMatchText(_str(row, 'name'), theme: Theme.of(context)),
      subtitle:
          Text(_str(row, 'type_desc'), style: const TextStyle(fontSize: 10)),
      onTap: () => _selectPrincipal(row),
    );
  }

  Future<void> _selectUserType(Map<String, dynamic> row) async {
    setState(() {
      _clearSelection();
      _selectedUserType = row;
      _selectedColumn = null;
      _detailLoading = false;
    },);
    _notifyPropertiesChanged();
  }

  Future<void> _selectPrincipal(Map<String, dynamic> row) async {
    _metadataHydrationPauseUntil =
        DateTime.now().add(const Duration(seconds: 5));
    final id = int.tryParse(_str(row, 'principal_id'));
    setState(() {
      _clearSelection();
      _selectedPrincipal = row;
      _selectedColumn = null;
      _detailLoading = false;
      _principalPermissions = [];
      _principalPermissionsLoading = id != null;
    },);
    _notifyPropertiesChanged();
    if (id == null) return;
    final server = widget.service.serverName;
    final databaseName = widget.service.activeDatabaseName;
    if (_metadataMode != 'direct' &&
        server.isNotEmpty &&
        databaseName.isNotEmpty) {
      try {
        final db = await SqlStudioDatabase.instance;
        final repository = SqlServerMetadataRepository(db);
        final cached = await repository.loadObjectDetails(
          serverName: server,
          databaseName: databaseName,
          schemaName: '__security',
          objectName: 'principal:$id',
        );
        if (!mounted ||
            _str(_selectedPrincipal ?? {}, 'principal_id') != id.toString()) {
          return;
        }
        final permissions = cached?.details['permissions'];
        if (permissions is List) {
          setState(() {
            _principalPermissions = permissions
                .map((row) => Map<String, dynamic>.from(row as Map))
                .toList();
            _principalPermissionsLoading = false;
          },);
          _notifyPropertiesChanged();
        }
        final fresh = cached != null &&
            DateTime.now().difference(cached.syncedAt).inSeconds <
                _metadataIntervalSeconds;
        if (permissions is! List || (!fresh && _autoMetadataRefresh)) {
          unawaited(_refreshPrincipalPermissions(id, server, databaseName));
        }
        return;
      } catch (_) {
        // Fall through to asynchronous hydration from SQL Server.
      }
    }
    unawaited(_refreshPrincipalPermissions(id, server, databaseName));
  }

  Future<void> _refreshPrincipalPermissions(
      int id, String server, String databaseName,) async {
    try {
      final permissions =
          await widget.service.getDatabasePrincipalPermissions(principalId: id);
      if (!mounted ||
          _str(_selectedPrincipal ?? {}, 'principal_id') != id.toString()) {
        return;
      }
      setState(() {
        _principalPermissions = permissions;
        _principalPermissionsLoading = false;
      },);
      _notifyPropertiesChanged();
      if (_metadataMode != 'direct' &&
          server.isNotEmpty &&
          databaseName.isNotEmpty) {
        final db = await SqlStudioDatabase.instance;
        final repository = SqlServerMetadataRepository(db);
        await repository.saveObjectDetails(
          serverName: server,
          databaseName: databaseName,
          schemaName: '__security',
          objectName: 'principal:$id',
          details: {'permissions': permissions},
        );
      }
    } catch (error) {
      if (!mounted ||
          _str(_selectedPrincipal ?? {}, 'principal_id') != id.toString()) {
        return;
      }
      setState(() {
        _error = 'Не удалось обновить разрешения субъекта: $error';
        _principalPermissionsLoading = false;
      },);
    }
  }

  Widget _objectTile(Map<String, dynamic> row, ThemeData theme) {
    final schema = _str(row, 'schema_name');
    final name = _str(row, 'object_name');
    final type = _str(row, 'object_type_desc');
    final selected = schema == _schema && name == _object;
    final icon = switch (type) {
      'USER_TABLE' => Icons.table_chart_outlined,
      'VIEW' => Icons.visibility_outlined,
      'SQL_STORED_PROCEDURE' => Icons.play_circle_outline,
      'SQL_SCALAR_FUNCTION' ||
      'SQL_TABLE_VALUED_FUNCTION' ||
      'SQL_INLINE_TABLE_VALUED_FUNCTION' =>
        Icons.functions,
      'SQL_TRIGGER' || 'CLR_TRIGGER' => Icons.bolt_outlined,
      'SYNONYM' => Icons.shortcut_outlined,
      'SEQUENCE_OBJECT' => Icons.format_list_numbered_outlined,
      'FOREIGN_KEY_CONSTRAINT' ||
      'PRIMARY_KEY_CONSTRAINT' ||
      'UNIQUE_CONSTRAINT' ||
      'CHECK_CONSTRAINT' ||
      'DEFAULT_CONSTRAINT' =>
        Icons.rule_outlined,
      'SQL_AGGREGATE' => Icons.functions,
      'INTERNAL_TABLE' || 'SYSTEM_TABLE' => Icons.table_chart_outlined,
      'SERVICE_QUEUE' => Icons.list_alt_outlined,
      _ => Icons.code,
    };
    return Material(
      color: Colors.transparent,
      child: ListTile(
        dense: true,
        visualDensity: VisualDensity.compact,
        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
        minLeadingWidth: 24,
        hoverColor: Colors.transparent,
        focusColor: Colors.transparent,
        splashColor: Colors.transparent,
        selected: selected,
        selectedTileColor: theme.colorScheme.primaryContainer,
        leading: Icon(icon, size: 17),
        title: _catalogMatchText(
          name,
          theme: theme,
          maxLines: 1,
        ),
        subtitle: _str(row, 'description').trim().isEmpty &&
                (type != 'SYNONYM' ||
                    _str(row, 'base_object_name').isEmpty)
            ? null
            : _catalogMatchText(
                [
                  if (_str(row, 'description').trim().isNotEmpty)
                    _str(row, 'description').trim(),
                  if (type == 'SYNONYM')
                    'Синоним → ${_str(row, 'base_object_name')}',
                ].join(' · '),
                theme: theme,
                fontSize: 9,
                maxLines: 2,
              ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_isTabularType(type))
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Icon(
                  _expandedTabularObjects.contains(
                    '${schema.toLowerCase()}::${name.toLowerCase()}',
                  )
                      ? Icons.expand_less
                      : Icons.expand_more,
                  size: 17,
                ),
              ),
            PopupMenuButton<String>(
          tooltip: 'Действия',
          onSelected: (action) {
            if (action == 'select') {
              widget.onOpenQuery(
                  'SELECT TOP (1000) *\nFROM [${schema.replaceAll(']', ']]')}].[${name.replaceAll(']', ']]')}];',);
            } else if (action == 'execute') {
              widget.onOpenQuery(
                  'EXEC [${schema.replaceAll(']', ']]')}].[${name.replaceAll(']', ']]')}];',);
            } else if (action == 'function') {
              final qualified =
                  '[${schema.replaceAll(']', ']]')}].[${name.replaceAll(']', ']]')}]';
              widget.onOpenQuery(type == 'SQL_SCALAR_FUNCTION'
                  ? 'SELECT $qualified();'
                  : 'SELECT * FROM $qualified;',);
            } else if (action == 'insert' ||
                action == 'update' ||
                action == 'delete') {
              _selectObject(row).then((_) {
                if (mounted) widget.onOpenQuery(_script(action));
              },);
            } else if (action == 'definition') {
              _selectObject(row).then((_) => _openDefinition());
            }
          },
          itemBuilder: (_) => [
            if (type == 'USER_TABLE' ||
                type == 'SYSTEM_TABLE' ||
                type == 'VIEW' ||
                type == 'SYSTEM_VIEW')
              const PopupMenuItem(
                  value: 'select', child: Text('SELECT TOP (1000)'),),
            if (type == 'SQL_STORED_PROCEDURE')
              const PopupMenuItem(
                  value: 'execute', child: Text('Выполнить процедуру'),),
            if (type == 'SQL_SCALAR_FUNCTION' ||
                type == 'SQL_TABLE_VALUED_FUNCTION' ||
                type == 'SQL_INLINE_TABLE_VALUED_FUNCTION')
              const PopupMenuItem(
                  value: 'function', child: Text('Сформировать SELECT'),),
            if (type == 'USER_TABLE') ...[
              const PopupMenuItem(
                  value: 'insert', child: Text('Создать INSERT'),),
              const PopupMenuItem(
                  value: 'update', child: Text('Создать UPDATE'),),
              const PopupMenuItem(
                  value: 'delete', child: Text('Создать DELETE'),),
            ],
            if (type != 'USER_TABLE' && type != 'SYSTEM_TABLE')
              const PopupMenuItem(
                  value: 'definition', child: Text('Открыть SQL-код'),),
          ],
            ),
          ],
        ),
        onTap: () {
          if (_isTabularType(type)) {
            unawaited(_selectObject(row));
            unawaited(_toggleObjectColumns(row));
          } else {
            _selectObject(row);
          }
        },
      ),
    );
  }

  Widget _columnTile(Map<String, dynamic> column, ThemeData theme) {
    final parent = Map<String, dynamic>.from(column['__parent_object'] as Map);
    final name = _str(column, 'COLUMN_NAME');
    final type = _str(column, 'DATA_TYPE');
    final nullable = _str(column, 'IS_NULLABLE').toUpperCase() == 'YES' ||
        _str(column, 'is_nullable') == '1' ||
        _str(column, 'is_nullable').toLowerCase() == 'true';
    final selected = _object == _str(parent, 'object_name') &&
        _schema == _str(parent, 'schema_name') &&
        _selectedColumn != null &&
        _str(_selectedColumn!, 'COLUMN_NAME') == name;
    return Material(
      color: Colors.transparent,
      child: ListTile(
        dense: true,
        visualDensity: VisualDensity.compact,
        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
        minLeadingWidth: 22,
        selected: selected,
        selectedTileColor: theme.colorScheme.primaryContainer,
        leading: Icon(Icons.view_column_outlined, size: 15, color: theme.colorScheme.onSurfaceVariant),
        title: _catalogMatchText(name, theme: theme, fontSize: 10, maxLines: 1),
        subtitle: Text(
          [
            '$type${nullable ? ' · NULL' : ' · NOT NULL'}',
            if (_str(column, 'description').isNotEmpty) _str(column, 'description'),
          ].join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 9),
        ),
        onTap: () => _selectCatalogColumn(parent, column),
      ),
    );
  }

  Future<void> _showAddColumnDialog() async {
    if (_schema == null || _object == null || _objectType != 'USER_TABLE') {
      return;
    }
    final selectedSchema = _schema!;
    final selectedObject = _object!;
    final selectedTarget = _qualifiedName();
    final nameController = TextEditingController();
    final defaultController = TextEditingController();
    String dataType = 'nvarchar(100)';
    bool nullable = true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Добавить столбец'),
          content: SizedBox(
              width: 440,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(
                    controller: nameController,
                    autofocus: true,
                    decoration:
                        const InputDecoration(labelText: 'Имя столбца'),),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: dataType,
                  decoration: const InputDecoration(labelText: 'Тип данных'),
                  items: const [
                    'int',
                    'bigint',
                    'smallint',
                    'bit',
                    'decimal(18,2)',
                    'money',
                    'float',
                    'date',
                    'datetime2',
                    'uniqueidentifier',
                    'nvarchar(100)',
                    'nvarchar(255)',
                    'nvarchar(max)',
                    'varchar(100)',
                    'varchar(255)',
                    'varchar(max)',
                    'varbinary(max)',
                  ]
                      .map((type) =>
                          DropdownMenuItem(value: type, child: Text(type)),)
                      .toList(),
                  onChanged: (value) {
                    if (value != null) setDialogState(() => dataType = value);
                  },
                ),
                TextField(
                    controller: defaultController,
                    decoration: const InputDecoration(
                        labelText: 'DEFAULT (необязательно)',
                        hintText: 'например: GETDATE()',),),
                CheckboxListTile(
                    value: nullable,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Допускает NULL'),
                    onChanged: (value) =>
                        setDialogState(() => nullable = value ?? true),),
              ],),),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Отмена'),),
            FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Продолжить'),),
          ],
        ),
      ),
    );
    if (confirmed != true) {
      nameController.dispose();
      defaultController.dispose();
      return;
    }
    final name = nameController.text.trim();
    final defaultExpression = defaultController.text.trim();
    nameController.dispose();
    defaultController.dispose();
    if (name.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Укажите имя столбца.')),
        );
      }
      return;
    }
    final escapedName = name.replaceAll(']', ']]');
    final sql =
        'ALTER TABLE $selectedTarget ADD [$escapedName] $dataType ${nullable ? 'NULL' : 'NOT NULL'}${defaultExpression.isEmpty ? '' : ' CONSTRAINT [DF_${escapedName}_Default] DEFAULT $defaultExpression'};';
    if (!mounted) return;
    final apply = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Применить изменение структуры?'),
        content: SelectableText(sql),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Отмена'),),
          FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Выполнить'),),
        ],
      ),
    );
    if (apply != true ||
        !mounted ||
        _schema != selectedSchema ||
        _object != selectedObject) {
      return;
    }
    try {
      await widget.service.executeDdl(sql);
      await _reload(force: true);
      if (mounted) {
        final updatedRows = _objects
            .where((row) =>
                _str(row, 'schema_name') == selectedSchema &&
                _str(row, 'object_name') == selectedObject,)
            .toList();
        if (updatedRows.isNotEmpty) await _selectObject(updatedRows.first);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось добавить столбец: $error')),
        );
      }
    }
  }

  Future<void> _confirmDropColumn(String columnName) async {
    if (_schema == null || _object == null || _objectType != 'USER_TABLE') {
      return;
    }
    final selectedSchema = _schema!;
    final selectedObject = _object!;
    final escaped = columnName.replaceAll(']', ']]');
    final sql = 'ALTER TABLE ${_qualifiedName()} DROP COLUMN [$escaped];';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить столбец?'),
        content: SelectableText(
            'Операция может повлиять на индексы, ограничения и зависимости.\n\n$sql',),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Отмена'),),
          FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(dialogContext).colorScheme.error,),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Удалить'),),
        ],
      ),
    );
    if (confirmed != true ||
        !mounted ||
        _schema != selectedSchema ||
        _object != selectedObject) {
      return;
    }
    try {
      await widget.service.executeDdl(sql);
      await _reload(force: true);
      if (mounted) {
        final updatedRows = _objects
            .where((row) =>
                _str(row, 'schema_name') == selectedSchema &&
                _str(row, 'object_name') == selectedObject,)
            .toList();
        if (updatedRows.isNotEmpty) await _selectObject(updatedRows.first);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось удалить столбец: $error')),
        );
      }
    }
  }

  Future<void> _editDataRow(Map<String, dynamic>? row) async {
    if (_schema == null || _object == null || _objectType != 'USER_TABLE') {
      return;
    }
    final selectedSchema = _schema!;
    final selectedObject = _object!;
    if (row != null) {
      await _loadExtendedDetails();
      if (!mounted || _schema != selectedSchema || _object != selectedObject) {
        return;
      }
      final primaryKeys = _indexes
          .where((item) =>
              item['is_primary_key'] == true ||
              _str(item, 'is_primary_key') == '1' ||
              _str(item, 'is_primary_key').toLowerCase() == 'true',)
          .map((item) => _str(item, 'column_name'))
          .where((name) => name.isNotEmpty)
          .toSet()
          .toList();
      if (primaryKeys.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Редактирование и удаление требуют первичного ключа.',
              ),
            ),
          );
        }
        return;
      }
    }
    final controllers = <String, TextEditingController>{};
    for (final column in _columns) {
      final name = _str(column, 'COLUMN_NAME');
      final identity = _str(column, 'is_identity') == '1' ||
          _str(column, 'is_identity').toLowerCase() == 'true';
      final computed = _str(column, 'is_computed') == '1' ||
          _str(column, 'is_computed').toLowerCase() == 'true';
      if (name.isNotEmpty && !identity && !computed) {
        controllers[name] =
            TextEditingController(text: row?[name]?.toString() ?? '');
      }
    }
    try {
      final saved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(row == null ? 'Добавить строку' : 'Изменить строку'),
          content: SizedBox(
              width: 560,
              height: 480,
              child: ListView(
                children: [
                  for (final entry in controllers.entries)
                    Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: TextField(
                          controller: entry.value,
                          decoration: InputDecoration(
                              labelText: entry.key,
                              isDense: true,
                              border: const OutlineInputBorder(),),
                        ),),
                ],
              ),),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Отмена'),),
            FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Сохранить'),),
          ],
        ),
      );
      if (saved != true || !mounted) return;
      final values = <String, dynamic>{};
      for (final entry in controllers.entries) {
        final value = entry.value.text;
        if (row == null) {
          if (value.isNotEmpty) values[entry.key] = value;
        } else if (value != (row[entry.key]?.toString() ?? '')) {
          values[entry.key] = value.isEmpty ? null : value;
        }
      }
      if (row == null) {
        await widget.service.insertObjectRow(
            schema: selectedSchema, objectName: selectedObject, values: values,);
      } else if (values.isNotEmpty) {
        final keyColumns = _indexes
            .where((item) =>
                item['is_primary_key'] == true ||
                _str(item, 'is_primary_key') == '1' ||
                _str(item, 'is_primary_key').toLowerCase() == 'true',)
            .map((item) => _str(item, 'column_name'))
            .where((name) => name.isNotEmpty)
            .toSet();
        final keyValues = <String, dynamic>{
          for (final key in keyColumns) key: row[key],
        };
        await widget.service.updateObjectRow(
            schema: selectedSchema,
            objectName: selectedObject,
            keyValues: keyValues,
            values: values,);
      }
      if (mounted && _schema == selectedSchema && _object == selectedObject) {
        await _reloadDataPage();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось сохранить строку: $error')),
        );
      }
    } finally {
      for (final controller in controllers.values) {
        controller.dispose();
      }
    }
  }

  Future<void> _deleteDataRow(Map<String, dynamic> row) async {
    if (_schema == null || _object == null || _objectType != 'USER_TABLE') {
      return;
    }
    final selectedSchema = _schema!;
    final selectedObject = _object!;
    await _loadExtendedDetails();
    if (!mounted || _schema != selectedSchema || _object != selectedObject) {
      return;
    }
    final keyColumns = _indexes
        .where((item) =>
            item['is_primary_key'] == true ||
            _str(item, 'is_primary_key') == '1' ||
            _str(item, 'is_primary_key').toLowerCase() == 'true',)
        .map((item) => _str(item, 'column_name'))
        .where((name) => name.isNotEmpty)
        .toSet();
    if (keyColumns.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Удаление требует первичного ключа.')),
        );
      }
      return;
    }
    final keyValues = <String, dynamic>{
      for (final key in keyColumns) key: row[key],
    };
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить строку?'),
        content: Text(
            'Будет удалена одна строка по первичному ключу: ${keyValues.entries.map((e) => '${e.key} = ${e.value}').join(', ')}',),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Отмена'),),
          FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(dialogContext).colorScheme.error,),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Удалить'),),
        ],
      ),
    );
    if (confirmed != true ||
        !mounted ||
        _schema != selectedSchema ||
        _object != selectedObject) {
      return;
    }
    try {
      await widget.service.deleteObjectRow(
          schema: selectedSchema,
          objectName: selectedObject,
          keyValues: keyValues,);
      if (mounted && _schema == selectedSchema && _object == selectedObject) {
        await _reloadDataPage();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось удалить строку: $error')),
        );
      }
    }
  }

  String _createTableScript() {
    final definitions = <String>[];
    for (final row in _columns) {
      final name = _str(row, 'COLUMN_NAME').replaceAll(']', ']]');
      final type = _str(row, 'DATA_TYPE');
      if (name.isEmpty || type.isEmpty) continue;
      final computed = _str(row, 'is_computed') == '1' ||
          _str(row, 'is_computed').toLowerCase() == 'true';
      final computedDefinition = _str(row, 'computed_definition');
      if (computed && computedDefinition.isNotEmpty) {
        final persisted = _str(row, 'is_persisted') == '1' ||
            _str(row, 'is_persisted').toLowerCase() == 'true';
        definitions.add(
            '  [$name] AS $computedDefinition${persisted ? ' PERSISTED' : ''}',);
        continue;
      }
      final maxLength = int.tryParse(_str(row, 'max_length')) ?? 0;
      final precision = _str(row, 'precision');
      final scale = _str(row, 'scale');
      var typeSql = '[$type]';
      if (['varchar', 'char', 'varbinary', 'binary']
          .contains(type.toLowerCase())) {
        typeSql +=
            maxLength == -1 ? '(MAX)' : '(${maxLength > 0 ? maxLength : 1})';
      } else if (['nvarchar', 'nchar'].contains(type.toLowerCase())) {
        typeSql += maxLength == -1
            ? '(MAX)'
            : '(${maxLength > 0 ? maxLength ~/ 2 : 1})';
      } else if (['decimal', 'numeric'].contains(type.toLowerCase())) {
        typeSql +=
            '(${precision.isEmpty ? '18' : precision},${scale.isEmpty ? '0' : scale})';
      } else if (['datetime2', 'datetimeoffset', 'time']
          .contains(type.toLowerCase())) {
        typeSql += '(${scale.isEmpty ? '7' : scale})';
      }
      final identity = _str(row, 'is_identity') == '1' ||
          _str(row, 'is_identity').toLowerCase() == 'true';
      final identitySeed =
          _str(row, 'identity_seed').isEmpty ? '1' : _str(row, 'identity_seed');
      final identityIncrement = _str(row, 'identity_increment').isEmpty
          ? '1'
          : _str(row, 'identity_increment');
      final nullable = _str(row, 'IS_NULLABLE') == 'YES';
      final defaultValue = _str(row, 'default_definition');
      definitions.add(
          '  [$name] $typeSql${identity ? ' IDENTITY($identitySeed,$identityIncrement)' : ''}${nullable ? ' NULL' : ' NOT NULL'}${defaultValue.isEmpty ? '' : ' DEFAULT $defaultValue'}',);
    }
    if (definitions.isEmpty) {
      return 'CREATE TABLE [dbo].[NewTable] ([Id] int IDENTITY(1,1) NOT NULL PRIMARY KEY);';
    }
    final constraintGroups = <String, List<Map<String, dynamic>>>{};
    for (final constraint in _constraints) {
      final name = _str(constraint, 'constraint_name');
      if (name.isNotEmpty) (constraintGroups[name] ??= []).add(constraint);
    }
    for (final entry in constraintGroups.entries) {
      final rows = entry.value
        ..sort((a, b) => (int.tryParse(_str(a, 'ordinal')) ?? 0)
            .compareTo(int.tryParse(_str(b, 'ordinal')) ?? 0),);
      final kind = _str(rows.first, 'constraint_type').toUpperCase();
      final name = entry.key.replaceAll(']', ']]');
      final columns = rows
          .map((row) => _str(row, 'column_name'))
          .where((value) => value.isNotEmpty)
          .toSet();
      if (kind == 'PRIMARY_KEY_CONSTRAINT' && columns.isNotEmpty) {
        definitions.add(
            '  CONSTRAINT [$name] PRIMARY KEY (${columns.map((value) => '[${value.replaceAll(']', ']]')}]').join(', ')})',);
      } else if (kind == 'UNIQUE_CONSTRAINT' && columns.isNotEmpty) {
        definitions.add(
            '  CONSTRAINT [$name] UNIQUE (${columns.map((value) => '[${value.replaceAll(']', ']]')}]').join(', ')})',);
      } else if (kind == 'CHECK_CONSTRAINT') {
        final expression = _str(rows.first, 'definition');
        if (expression.isNotEmpty) {
          definitions.add('  CONSTRAINT [$name] CHECK $expression');
        }
      }
    }
    final schema = (_schema ?? 'dbo').replaceAll(']', ']]');
    final tableScript =
        'CREATE TABLE [$schema].[NewTable] (\n${definitions.join(',\n')}\n);';
    final groupedIndexes = <String, List<Map<String, dynamic>>>{};
    for (final index in _indexes) {
      final indexName = _str(index, 'index_name');
      final isPrimary = _str(index, 'is_primary_key') == '1' ||
          _str(index, 'is_primary_key').toLowerCase() == 'true';
      final isConstraint = _str(index, 'is_unique_constraint') == '1' ||
          _str(index, 'is_unique_constraint').toLowerCase() == 'true';
      if (indexName.isNotEmpty &&
          !isPrimary &&
          !isConstraint &&
          _str(index, 'is_disabled') != '1' &&
          _str(index, 'is_disabled').toLowerCase() != 'true' &&
          !_str(index, 'index_type').toUpperCase().contains('COLUMNSTORE')) {
        (groupedIndexes[indexName] ??= []).add(index);
      }
    }
    final indexScripts = <String>[];
    for (final entry in groupedIndexes.entries) {
      final rows = entry.value;
      final keyColumns = rows
          .where((row) =>
              _str(row, 'is_included_column') != '1' &&
              _str(row, 'is_included_column').toLowerCase() != 'true',)
          .map((row) => _str(row, 'column_name'))
          .where((name) => name.isNotEmpty)
          .toSet();
      final includedColumns = rows
          .where((row) =>
              _str(row, 'is_included_column') == '1' ||
              _str(row, 'is_included_column').toLowerCase() == 'true',)
          .map((row) => _str(row, 'column_name'))
          .where((name) => name.isNotEmpty)
          .toSet();
      if (keyColumns.isEmpty) continue;
      final unique = _str(rows.first, 'is_unique') == '1' ||
          _str(rows.first, 'is_unique').toLowerCase() == 'true';
      final indexType = _str(rows.first, 'index_type').toUpperCase();
      final clustered = indexType.contains('CLUSTERED') &&
          !indexType.contains('NONCLUSTERED');
      final indexName = entry.key.replaceAll(']', ']]');
      final keys = keyColumns
          .map((name) => '[${name.replaceAll(']', ']]')}]')
          .join(', ');
      final includes = includedColumns.isEmpty
          ? ''
          : ' INCLUDE (${includedColumns.map((name) => '[${name.replaceAll(']', ']]')}]').join(', ')})';
      final filter = _str(rows.first, 'filter_definition');
      final filterSql = filter.isEmpty ? '' : ' WHERE $filter';
      indexScripts.add(
          'CREATE ${unique ? 'UNIQUE ' : ''}${clustered ? 'CLUSTERED' : 'NONCLUSTERED'} INDEX [$indexName] ON [$schema].[NewTable] ($keys)$includes$filterSql;',);
    }
    final foreignKeyGroups = <String, List<Map<String, dynamic>>>{};
    for (final foreignKey in _foreignKeys) {
      final name = _str(foreignKey, 'foreign_key_name');
      if (name.isNotEmpty) (foreignKeyGroups[name] ??= []).add(foreignKey);
    }
    final foreignKeyScripts = <String>[];
    for (final entry in foreignKeyGroups.entries) {
      final rows = entry.value
        ..sort((a, b) => (int.tryParse(_str(a, 'constraint_column_id')) ?? 0)
            .compareTo(int.tryParse(_str(b, 'constraint_column_id')) ?? 0),);
      final localColumns = rows
          .map((row) => _str(row, 'column_name'))
          .where((value) => value.isNotEmpty)
          .map((value) => '[${value.replaceAll(']', ']]')}]')
          .join(', ');
      final remoteColumns = rows
          .map((row) => _str(row, 'referenced_column'))
          .where((value) => value.isNotEmpty)
          .map((value) => '[${value.replaceAll(']', ']]')}]')
          .join(', ');
      if (localColumns.isEmpty || remoteColumns.isEmpty) continue;
      final remoteSchema =
          _str(rows.first, 'referenced_schema').replaceAll(']', ']]');
      final remoteObject =
          _str(rows.first, 'referenced_object').replaceAll(']', ']]');
      final name = entry.key.replaceAll(']', ']]');
      final deleteAction = _str(rows.first, 'delete_referential_action_desc');
      final updateAction = _str(rows.first, 'update_referential_action_desc');
      final onDelete = deleteAction.isEmpty || deleteAction == 'NO_ACTION'
          ? ''
          : ' ON DELETE ${deleteAction.replaceAll('_', ' ')}';
      final onUpdate = updateAction.isEmpty || updateAction == 'NO_ACTION'
          ? ''
          : ' ON UPDATE ${updateAction.replaceAll('_', ' ')}';
      foreignKeyScripts.add(
          'ALTER TABLE [$schema].[NewTable] ADD CONSTRAINT [$name] FOREIGN KEY ($localColumns) REFERENCES [$remoteSchema].[$remoteObject] ($remoteColumns)$onDelete$onUpdate;',);
    }
    return [tableScript, ...indexScripts, ...foreignKeyScripts].join('\n\n');
  }

  Future<void> _confirmDropObject() async {
    if (_schema == null || _object == null) return;
    final type = switch (_objectType) {
      'USER_TABLE' => 'TABLE',
      'VIEW' => 'VIEW',
      'SQL_STORED_PROCEDURE' || 'CLR_STORED_PROCEDURE' => 'PROCEDURE',
      'SQL_SCALAR_FUNCTION' ||
      'SQL_TABLE_VALUED_FUNCTION' ||
      'SQL_INLINE_TABLE_VALUED_FUNCTION' ||
      'CLR_SCALAR_FUNCTION' ||
      'CLR_TABLE_VALUED_FUNCTION' =>
        'FUNCTION',
      _ => null,
    };
    if (type == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              'Удаление этого типа объекта из обозревателя пока недоступно.',),),);
      return;
    }
    final properties = _objectAuxiliary['properties'];
    if (properties != null && properties.isNotEmpty) {
      final shipped = _str(properties.first, 'is_ms_shipped').toLowerCase();
      if (shipped == '1' || shipped == 'true') {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content:
                  Text('Системные объекты нельзя удалять из обозревателя.'),),
        );
        return;
      }
    }
    final sql = 'DROP $type ${_qualifiedName()};';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить объект?'),
        content:
            SelectableText('Операция необратима. Будет выполнен SQL:\n\n$sql'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Отмена'),),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(dialogContext).colorScheme.error,),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await widget.service.executeDdl(sql);
      if (!mounted) return;
      _clearSelection();
      await _reload(force: true);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Объект удалён.')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось удалить объект: $error')),
        );
      }
    }
  }

  void _openNewObjectTemplate(String kind) {
    final sql = switch (kind) {
      'view' => 'CREATE VIEW [dbo].[NewView] AS\nSELECT 1 AS [ExampleColumn];',
      'procedure' =>
        'CREATE PROCEDURE [dbo].[NewProcedure]\nAS\nBEGIN\n  SET NOCOUNT ON;\n  SELECT 1 AS [ExampleColumn];\nEND;',
      'function' =>
        'CREATE FUNCTION [dbo].[NewFunction]()\nRETURNS int\nAS\nBEGIN\n  RETURN 1;\nEND;',
      'trigger' =>
        'CREATE TRIGGER [dbo].[NewTrigger] ON [dbo].[TargetTable]\nAFTER INSERT\nAS\nBEGIN\n  SET NOCOUNT ON;\nEND;',
      _ =>
        'CREATE TABLE [dbo].[NewTable] (\n  [Id] int IDENTITY(1,1) NOT NULL PRIMARY KEY\n);',
    };
    widget.onOpenQuery(sql);
  }

  String _qualifiedName() {
    final schema = (_schema ?? '').replaceAll(']', ']]');
    final name = (_object ?? '').replaceAll(']', ']]');
    return '[$schema].[$name]';
  }

  String _script(String action) {
    final target = _qualifiedName();
    final columns = _columns
        .where((row) =>
            row['is_identity']?.toString() != '1' &&
            row['is_computed']?.toString() != '1' &&
            row['is_identity'] != true &&
            row['is_computed'] != true,)
        .map((row) => _str(row, 'COLUMN_NAME'))
        .where((s) => s.isNotEmpty)
        .toList();
    final keys = _indexes
        .where((row) =>
            row['is_primary_key'] == true ||
            row['is_primary_key']?.toString() == '1',)
        .map((row) => _str(row, 'column_name'))
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();
    switch (action) {
      case 'select':
        return 'SELECT TOP (1000) *\nFROM $target;';
      case 'insert':
        if (columns.isEmpty) return 'INSERT INTO $target DEFAULT VALUES;';
        return 'INSERT INTO $target (\n  ${columns.map((c) => '[${c.replaceAll(']', ']]')}]').join(',\n  ')}\n)\nVALUES (\n  ${columns.map((_) => 'NULL').join(',\n  ')}\n);';
      case 'update':
        final where = keys.isEmpty
            ? '-- Укажите условие WHERE перед выполнением'
            : keys
                .map((k) => '[${k.replaceAll(']', ']]')}] = NULL')
                .join(' AND ');
        return 'UPDATE $target\nSET ${columns.isEmpty ? '[Column] = NULL' : '[${columns.first.replaceAll(']', ']]')}] = NULL'}\nWHERE $where;';
      case 'delete':
        final where = keys.isEmpty
            ? '-- Укажите условие WHERE перед выполнением'
            : keys
                .map((k) => '[${k.replaceAll(']', ']]')}] = NULL')
                .join(' AND ');
        return 'DELETE FROM $target\nWHERE $where;';
      default:
        return _definition ?? '';
    }
  }

  Future<void> _openDefinition() async {
    if (_schema == null || _object == null) return;
    try {
      final definition = await widget.service
          .getObjectDefinition(schema: _schema!, objectName: _object!);
      if (!mounted) return;
      if (definition == null || definition.trim().isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Исходный SQL-код недоступен для этого объекта.'),),);
      } else {
        final editableDefinition = definition.replaceFirstMapped(
          RegExp(
              r'^\s*CREATE(?:\s+OR\s+ALTER)?\s+(VIEW|PROC(?:EDURE)?|FUNCTION|TRIGGER)',
              caseSensitive: false,),
          (match) => 'ALTER ${match.group(1)}',
        );
        widget.onOpenQuery(editableDefinition);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось получить SQL-код: $error')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isConnected) {
      return const Center(
        child: Text('Сначала установите подключение к SQL Server.'),
      );
    }
    final theme = Theme.of(context);
    final databaseQuery = _databaseSearch.toLowerCase();
    final objectQuery = _objectSearch.toLowerCase();
    final databases = _databases
        .where(
          (row) =>
              _str(row, 'name').toLowerCase().contains(databaseQuery) ||
              _str(row, 'state_desc').toLowerCase().contains(databaseQuery),
        )
        .toList();
    final objects = _objects
        .where(
          (row) =>
              _str(row, 'object_name').toLowerCase().contains(objectQuery) ||
              _str(row, 'schema_name').toLowerCase().contains(objectQuery) ||
              _str(row, 'object_type_desc').toLowerCase().contains(objectQuery) ||
              _str(row, 'description').toLowerCase().contains(objectQuery),
        )
        .toList();

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 760) {
          return _buildCompactExplorer(
            theme,
            databases,
            objects,
          );
        }
        return Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    'Обозреватель объектов',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Chip(
                    avatar: const Icon(Icons.dns_outlined, size: 16),
                    label: Text(_server.isEmpty ? 'SQL Server' : _server),
                    visualDensity: VisualDensity.compact,
                  ),
                  Chip(
                    avatar: const Icon(Icons.storage_outlined, size: 16),
                    label: Text(_database),
                    visualDensity: VisualDensity.compact,
                  ),
                  if (_lastMetadataSync != null)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Text(
                        _metadataRefreshing
                            ? 'Синхронизация…'
                            : 'Обновлено: ${_lastMetadataSync!.toLocal().toString().substring(0, 16)}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  IconButton(
                    tooltip: _catalogVisible
                        ? 'Свернуть каталог объектов'
                        : 'Показать каталог объектов',
                    onPressed: () =>
                        setState(() => _catalogVisible = !_catalogVisible),
                    icon: Icon(_catalogVisible
                        ? Icons.chevron_left
                        : Icons.chevron_right,),
                  ),
                  const Spacer(),
                  PopupMenuButton<String>(
                    tooltip: 'Создать SQL-объект',
                    onSelected: _openNewObjectTemplate,
                    icon: const Icon(Icons.add_box_outlined),
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'table', child: Text('Таблица')),
                      PopupMenuItem(
                          value: 'view', child: Text('Представление'),),
                      PopupMenuItem(
                          value: 'procedure',
                          child: Text('Хранимая процедура'),),
                      PopupMenuItem(value: 'function', child: Text('Функция')),
                      PopupMenuItem(value: 'trigger', child: Text('Триггер')),
                    ],
                  ),
                  IconButton(
                    tooltip: 'Обновить дерево',
                    onPressed: _loading || _metadataRefreshing
                        ? null
                        : () => _reload(force: true, forceDescriptionCheck: true),
                    icon: _loading
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh),
                  ),
                ],
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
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
                      width: _catalogVisible ? _catalogWidth : 0,
                      child: _catalogVisible
                          ? _ExplorerPanel(
                              title: 'Каталог объектов',
                              count: objects.length,
                              searchHint:
                                  'Поиск объектов и описаний...',
                              searchText: _objectSearch,
                              searchController: _objectSearchController,
                              onClearSearch: _clearObjectSearch,
                              onSearchChanged: (value) =>
                                  setState(() => _objectSearch = value),
                              child: Column(
                                children: [
                                  Padding(
                                    padding:
                                        const EdgeInsets.fromLTRB(8, 8, 8, 6),
                                    child: DropdownButtonFormField<String>(
                                      initialValue: databases.any((row) =>
                                              _str(row, 'name') == _database,)
                                          ? _database
                                          : null,
                                      isExpanded: true,
                                      decoration: const InputDecoration(
                                          labelText: 'База данных',
                                          isDense: true,
                                          prefixIcon: Icon(
                                              Icons.storage_outlined,
                                              size: 17,),),
                                      items: databases.map((row) {
                                        final name = _str(row, 'name');
                                        final state = _str(row, 'state_desc');
                                        return DropdownMenuItem<String>(
                                          value: name,
                                          enabled: !_loading &&
                                              state.toUpperCase() == 'ONLINE',
                                          child: Text(
                                            name,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        );
                                      }).toList(),
                                      onChanged: _loading
                                          ? null
                                          : (value) {
                                              if (value != null) {
                                                _switchDatabase(value);
                                              }
                                            },
                                    ),
                                  ),
                                  Expanded(
                                      child: _loading && objects.isEmpty
                                          ? const Center(
                                              child: CircularProgressIndicator(
                                                  strokeWidth: 2,),)
                                          : _buildSchemaTree(theme),),
                                ],
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                    if (_catalogVisible)
                      GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onHorizontalDragUpdate: (details) => setState(() {
                          _catalogWidth = (_catalogWidth + details.delta.dx)
                              .clamp(220.0, 560.0)
                              .toDouble();
                        },),
                        child: MouseRegion(
                          cursor: SystemMouseCursors.resizeColumn,
                          child: SizedBox(
                            width: 10,
                            child: Center(
                              child: Container(
                                width: 3,
                                margin: const EdgeInsets.symmetric(vertical: 8),
                                decoration: BoxDecoration(
                                  color: theme.colorScheme.outlineVariant,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    Expanded(
                      flex: 3,
                      child: widget.onPropertiesChanged == null
                          ? buildPropertiesContent(context)
                          : Container(
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: theme.colorScheme.outlineVariant,
                                ),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Center(
                                child: Padding(
                                  padding: EdgeInsets.all(24),
                                  child: Text(
                                    'Выберите объект в каталоге. Его свойства и структура будут показаны в панели «Свойства» SQL Studio.',
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              ),
                            ),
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

  Widget _buildCompactExplorer(
    ThemeData theme,
    List<Map<String, dynamic>> databases,
    List<Map<String, dynamic>> objects,
  ) {
    final activeDatabase =
        databases.any((row) => _str(row, 'name') == _database)
            ? _database
            : null;
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Обозреватель БД',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'Создать SQL-объект',
                onSelected: _openNewObjectTemplate,
                icon: const Icon(Icons.add_box_outlined, size: 18),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'table', child: Text('Таблица')),
                  PopupMenuItem(value: 'view', child: Text('Представление')),
                  PopupMenuItem(
                      value: 'procedure', child: Text('Хранимая процедура'),),
                  PopupMenuItem(value: 'function', child: Text('Функция')),
                  PopupMenuItem(value: 'trigger', child: Text('Триггер')),
                ],
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Обновить дерево',
                onPressed: _loading || _metadataRefreshing
                    ? null
                    : () => _reload(
                        force: true,
                        forceDescriptionCheck: true,
                      ),
                icon: _loading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),)
                    : const Icon(Icons.refresh, size: 18),
              ),
            ],
          ),
          Text(
            _server.isEmpty ? 'SQL Server' : _server,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall,
          ),
          const SizedBox(height: 6),
          DropdownButtonFormField<String>(
            initialValue: activeDatabase,
            isExpanded: true,
            decoration:
                const InputDecoration(labelText: 'База данных', isDense: true),
            items: databases.map((row) {
              final name = _str(row, 'name');
              return DropdownMenuItem(
                  value: name,
                  child: Text(name, overflow: TextOverflow.ellipsis),);
            },).toList(),
            onChanged: _loading
                ? null
                : (value) {
                    if (value != null) {
                      _switchDatabase(value);
                    }
                  },
          ),
          const SizedBox(height: 6),
          TextFormField(
            key: const ValueKey('compact-explorer-search'),
            controller: _objectSearchController,
            onChanged: (value) => setState(() => _objectSearch = value),
            decoration: InputDecoration(
              hintText: 'Поиск объектов и описаний...',
              prefixIcon: const Icon(Icons.search, size: 17),
              suffixIcon: _objectSearch.isNotEmpty
                  ? IconButton(
                      tooltip: 'Очистить поиск',
                      visualDensity: VisualDensity.compact,
                      iconSize: 16,
                      padding: EdgeInsets.zero,
                      onPressed: _clearObjectSearch,
                      icon: const Icon(Icons.close),
                    )
                  : null,
              isDense: true,
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: CopyableErrorPanel(message: _error!, compact: true),
            ),
          const SizedBox(height: 6),
          Expanded(
            child: Column(
              children: [
                Expanded(
                  child: _loading && objects.isEmpty
                      ? const Center(
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : _buildSchemaTree(theme),
                ),
                if (widget.onPropertiesChanged == null &&
                    (_object != null ||
                        _selectedPrincipal != null ||
                        _selectedUserType != null))
                  SizedBox(
                    height: 480,
                    child: buildPropertiesContent(context),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ExplorerPanel extends StatelessWidget {
  const _ExplorerPanel({
    required this.title,
    required this.count,
    required this.searchHint,
    required this.searchText,
    this.searchController,
    this.onClearSearch,
    required this.onSearchChanged,
    required this.child,
  });

  final String title;
  final int count;
  final String searchHint;
  final String searchText;
  final TextEditingController? searchController;
  final VoidCallback? onClearSearch;
  final ValueChanged<String> onSearchChanged;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 10,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: searchController == null
                ? TextFormField(
                    key: ValueKey(searchHint),
                    initialValue: searchText,
                    onChanged: onSearchChanged,
                    style: const TextStyle(fontSize: 11),
                    decoration: InputDecoration(
                      hintText: searchHint,
                      isDense: true,
                      prefixIcon: const Icon(Icons.search, size: 16),
                      border: const OutlineInputBorder(),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 8,
                      ),
                    ),
                  )
                : TextField(
                    controller: searchController,
                    onChanged: onSearchChanged,
                    style: const TextStyle(fontSize: 11),
                    decoration: InputDecoration(
                      hintText: searchHint,
                      isDense: true,
                      prefixIcon: const Icon(Icons.search, size: 16),
                      suffixIcon: searchText.isNotEmpty && onClearSearch != null
                          ? IconButton(
                              tooltip: 'Очистить поиск',
                              visualDensity: VisualDensity.compact,
                              iconSize: 15,
                              padding: EdgeInsets.zero,
                              onPressed: onClearSearch,
                              icon: const Icon(Icons.close),
                            )
                          : null,
                      border: const OutlineInputBorder(),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 8,
                      ),
                    ),
                  ),
          ),
          const Divider(height: 1),
          Expanded(child: child),
        ],
      ),
    );
  }
}
