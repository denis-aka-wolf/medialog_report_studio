import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import 'data/services/app_backup_service.dart';

import 'data/models/sql_server_connection_profile.dart';
import 'data/models/sql_studio_document.dart';
import 'data/database/sql_studio_database.dart';
import 'data/storage/app_storage.dart';
import 'data/repositories/sql_studio_repository.dart';
import 'data/repositories/sql_server_metadata_repository.dart';
import 'data/services/sql_server_connection_service.dart';
import 'features/connections/sql_server_connection_page.dart';
import 'theme/app_theme_extensions.dart';
import 'features/database_explorer/database_explorer_page.dart';
import 'features/sql_studio/sql_studio_workspace_page.dart';
import 'features/sql_studio/docking/floating_panel_window.dart';

const _appTitle = 'Medialog Report Studio';
const _themePreferenceKey = 'appearance.theme_mode';

Future<Offset> _resolveFloatingWindowPosition({
  required double left,
  required double top,
  required double width,
  required double height,
}) async {
  final savedBounds = Rect.fromLTWH(left, top, width, height);
  try {
    final displays = await screenRetriever.getAllDisplays();
    for (final display in displays) {
      final origin = display.visiblePosition ?? Offset.zero;
      final size = display.visibleSize ?? display.size;
      final workArea = Rect.fromLTWH(
        origin.dx,
        origin.dy,
        size.width,
        size.height,
      );
      final visiblePart = savedBounds.intersect(workArea);
      if (visiblePart.width >= 160 && visiblePart.height >= 80) {
        return Offset(left, top);
      }
    }

    final primary = await screenRetriever.getPrimaryDisplay();
    final origin = primary.visiblePosition ?? Offset.zero;
    final size = primary.visibleSize ?? primary.size;
    final maxLeft = origin.dx + (size.width - width).clamp(0, size.width);
    final maxTop = origin.dy + (size.height - height).clamp(0, size.height);
    return Offset(
      (origin.dx + (size.width - width) / 2)
          .clamp(origin.dx, maxLeft)
          .toDouble(),
      (origin.dy + (size.height - height) / 2)
          .clamp(origin.dy, maxTop)
          .toDouble(),
    );
  } catch (_) {
    return const Offset(80, 80);
  }
}

Future<void> main(List<String> args) async {
  if (kDebugMode) {
    Logger.root.level = Level.ALL;
    Logger.root.onRecord.listen((record) {
      debugPrint(
        '[${record.level.name}] ${record.loggerName}: ${record.message}',
      );
      if (record.error != null) debugPrint('${record.error}');
      if (record.stackTrace != null) debugPrint('${record.stackTrace}');
    });
  }

  WidgetsFlutterBinding.ensureInitialized();
  await windowManager.ensureInitialized();
  final currentWindow = await WindowController.fromCurrentEngine();
  final floatingArguments =
      FloatingPanelWindowService.decodeArguments(currentWindow.arguments);
  if (floatingArguments != null) {
    final width = (floatingArguments['width'] as num?)?.toDouble() ?? 520;
    final floatingTitle =
        floatingArguments['title'] as String? ?? 'Панель SQL Studio';
    final height = (floatingArguments['height'] as num?)?.toDouble() ?? 620;
    windowManager.waitUntilReadyToShow(
      WindowOptions(
        size: Size(width, height),
        minimumSize: const Size(360, 280),
        center: floatingArguments['left'] == null ||
            floatingArguments['top'] == null,
      ),
      () async {
        final left = floatingArguments['left'];
        final top = floatingArguments['top'];
        if (left is num && top is num) {
          final position = await _resolveFloatingWindowPosition(
            left: left.toDouble(),
            top: top.toDouble(),
            width: width,
            height: height,
          );
          await windowManager.setPosition(position);
        }
        await windowManager.setTitle(floatingTitle);
        await windowManager.show();
        await windowManager.focus();
      },
    );
    runApp(FloatingPanelWindowApp(arguments: floatingArguments));
    return;
  }

  final savedWindowState = await _loadMainWindowState();
  final restoredSize = Size(
    (savedWindowState?['width'] as num?)?.toDouble() ?? 1440,
    (savedWindowState?['height'] as num?)?.toDouble() ?? 900,
  );
  final windowOptions = WindowOptions(
    size: restoredSize,
    minimumSize: const Size(1100, 700),
    center: savedWindowState == null ||
        savedWindowState['left'] is! num ||
        savedWindowState['top'] is! num,
    backgroundColor: Colors.transparent,
    titleBarStyle: TitleBarStyle.hidden,
    windowButtonVisibility: false,
    skipTaskbar: false,
  );
  windowManager.waitUntilReadyToShow(windowOptions, () async {
    final left = savedWindowState?['left'];
    final top = savedWindowState?['top'];
    if (left is num && top is num) {
      final position = await _resolveFloatingWindowPosition(
        left: left.toDouble(),
        top: top.toDouble(),
        width: restoredSize.width,
        height: restoredSize.height,
      );
      await windowManager.setPosition(position);
    }
    await windowManager.show();
    if (savedWindowState?['maximized'] == true) {
      await windowManager.maximize();
    }
    await windowManager.focus();
    _mainWindowStatePersistence.attach();
  });

  final initialThemeMode = await _loadInitialThemeMode();
  runApp(ReportStudioApp(initialThemeMode: initialThemeMode));
}

const _mainWindowStateKey = 'window.main_bounds.v1';

Future<Map<String, dynamic>?> _loadMainWindowState() async {
  try {
    final encoded = await AppStorage.readString(_mainWindowStateKey);
    if (encoded == null || encoded.isEmpty) return null;
    final decoded = jsonDecode(encoded);
    if (decoded is! Map<String, dynamic>) return null;
    final width = (decoded['width'] as num?)?.toDouble();
    final height = (decoded['height'] as num?)?.toDouble();
    if (width == null || height == null || width < 1100 || height < 700) {
      return null;
    }
    return decoded;
  } catch (_) {
    return null;
  }
}

final _mainWindowStatePersistence = _MainWindowStatePersistence();

class _MainWindowStatePersistence extends WindowListener {
  Timer? _saveTimer;
  Future<void> _pendingSave = Future<void>.value();
  bool _attached = false;
  bool _maximized = false;

  void attach() {
    if (_attached) return;
    _attached = true;
    windowManager.addListener(this);
    unawaited(_syncInitialState());
  }

  Future<void> _syncInitialState() async {
    try {
      _maximized = await windowManager.isMaximized();
      if (!_maximized) _scheduleSave();
    } catch (_) {
      // The window state may be unavailable in widget tests.
    }
  }

  @override
  void onWindowMoved() => _scheduleSave();

  @override
  void onWindowResized() => _scheduleSave();

  @override
  void onWindowMaximize() {
    _maximized = true;
    _scheduleSave();
  }

  @override
  void onWindowUnmaximize() {
    _maximized = false;
    _scheduleSave();
  }

  @override
  void onWindowClose() {
    _saveTimer?.cancel();
    unawaited(_saveNow());
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 450), () {
      unawaited(_saveNow());
    });
  }

  Future<void> _saveNow() async {
    _pendingSave = _pendingSave.then((_) async {
      try {
        final maximized = _maximized || await windowManager.isMaximized();
        final previous = await _loadMainWindowState();
        final position = maximized ? null : await windowManager.getPosition();
        final size = maximized ? null : await windowManager.getSize();
        final state = <String, dynamic>{
          'maximized': maximized,
          'left': position?.dx ??
              (previous?['left'] as num?)?.toDouble() ??
              80,
          'top': position?.dy ??
              (previous?['top'] as num?)?.toDouble() ??
              80,
          'width': size?.width ??
              (previous?['width'] as num?)?.toDouble() ??
              1440,
          'height': size?.height ??
              (previous?['height'] as num?)?.toDouble() ??
              900,
        };
        await AppStorage.writeString(_mainWindowStateKey, jsonEncode(state));
      } catch (error) {
        if (kDebugMode) {
          debugPrint('[Window] Could not save main window state: $error');
        }
      }
    });
    await _pendingSave;
  }
}

Future<int> _resolveSqlStudioTabLimit(String mode, int fixedLimit) async {
  if (mode != 'ram') return fixedLimit;
  try {
    int? totalBytes;
    if (Platform.isWindows) {
      final result = await Process.run(
        'powershell.exe',
        [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          '[string](Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory',
        ],
      );
      totalBytes = int.tryParse(result.stdout.toString().trim());
    } else if (Platform.isLinux) {
      final contents = await File('/proc/meminfo').readAsString();
      final match = RegExp(r'^MemTotal:\s+(\d+)\s+kB', multiLine: true)
          .firstMatch(contents);
      final kilobytes = int.tryParse(match?.group(1) ?? '');
      if (kilobytes != null) totalBytes = kilobytes * 1024;
    } else if (Platform.isMacOS) {
      final result = await Process.run('sysctl', ['-n', 'hw.memsize']);
      totalBytes = int.tryParse(result.stdout.toString().trim());
    }
    if (totalBytes == null || totalBytes <= 0) return 10;
    final memoryGb = totalBytes / (1024 * 1024 * 1024);
    if (memoryGb <= 4) return 4;
    if (memoryGb <= 8) return 6;
    if (memoryGb <= 16) return 10;
    if (memoryGb <= 32) return 16;
    return 20;
  } catch (_) {
    return 10;
  }
}

Future<ThemeMode> _loadInitialThemeMode() async {
  try {
    final value = await AppStorage.readString(
      'theme_mode',
      legacySharedPreferenceKey: _themePreferenceKey,
    );
    return switch (value) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  } catch (_) {
    return ThemeMode.system;
  }
}

class ReportStudioApp extends StatefulWidget {
  const ReportStudioApp({required this.initialThemeMode, super.key});

  final ThemeMode initialThemeMode;

  @override
  State<ReportStudioApp> createState() => _ReportStudioAppState();
}

class _ReportStudioAppState extends State<ReportStudioApp> {
  late ThemeMode _themeMode = widget.initialThemeMode;

  Future<void> _setThemeMode(ThemeMode mode) async {
    setState(() => _themeMode = mode);
    await AppStorage.writeString(
      'theme_mode',
      switch (mode) {
        ThemeMode.light => 'light',
        ThemeMode.dark => 'dark',
        ThemeMode.system => 'system',
      },
    );
  }

  ThemeData _buildTheme(Brightness brightness) {
    const seedColor = Color(0xFF4F8DF7);
    final isDark = brightness == Brightness.dark;
    final scheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: brightness,
    ).copyWith(
      surface: isDark ? const Color(0xFF1B2432) : const Color(0xFFFFFFFF),
      onSurface: isDark ? const Color(0xFFE6EDF7) : const Color(0xFF182230),
      outline: isDark ? const Color(0xFF3A485B) : const Color(0xFFD8E0EA),
      outlineVariant:
          isDark ? const Color(0xFF2D394A) : const Color(0xFFE8EDF3),
      surfaceContainerLowest:
          isDark ? const Color(0xFF111927) : const Color(0xFFFFFFFF),
      surfaceContainerLow:
          isDark ? const Color(0xFF1B2432) : const Color(0xFFF9FAFC),
      surfaceContainer:
          isDark ? const Color(0xFF222E3E) : const Color(0xFFF2F5F9),
      surfaceContainerHigh:
          isDark ? const Color(0xFF293649) : const Color(0xFFEAF0F6),
      surfaceContainerHighest:
          isDark ? const Color(0xFF334258) : const Color(0xFFE2EAF2),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      extensions: [
        AppThemeColors(
          catalogSearchMatch: isDark
              ? const Color.fromARGB(255, 17, 80, 190)
              : const Color.fromARGB(255, 28, 62, 116),
        ),
      ],
      scaffoldBackgroundColor:
          isDark ? const Color(0xFF121A26) : const Color(0xFFF3F6FA),
      canvasColor: scheme.surface,
      cardColor: scheme.surface,
      dividerColor: scheme.outlineVariant,
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: scheme.surface,
        indicatorColor: scheme.primaryContainer,
        selectedIconTheme: IconThemeData(color: scheme.onPrimaryContainer),
        selectedLabelTextStyle: TextStyle(
          color: scheme.onSurface,
          fontWeight: FontWeight.w700,
        ),
        unselectedIconTheme: IconThemeData(color: scheme.onSurfaceVariant),
        unselectedLabelTextStyle: TextStyle(color: scheme.onSurfaceVariant),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerLowest,
        labelStyle: TextStyle(color: scheme.onSurfaceVariant),
        hintStyle: TextStyle(color: scheme.onSurfaceVariant),
        border: OutlineInputBorder(
          borderSide: BorderSide(color: scheme.outline),
          borderRadius: BorderRadius.circular(8),
        ),
        enabledBorder: OutlineInputBorder(
          borderSide: BorderSide(color: scheme.outline),
          borderRadius: BorderRadius.circular(8),
        ),
        focusedBorder: OutlineInputBorder(
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
          borderRadius: BorderRadius.circular(8),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      builder: (context, child) {
        // ignore: deprecated_member_use
        return MaterialUiCompatibilityBridge(child: child!);
      },
      title: _appTitle,
      debugShowCheckedModeBanner: false,
      theme: _buildTheme(Brightness.light),
      darkTheme: _buildTheme(Brightness.dark),
      themeMode: _themeMode,
      home: StudioHomePage(
        themeMode: _themeMode,
        onThemeModeChanged: _setThemeMode,
      ),
    );
  }
}

enum StudioSection {
  home('Главная', Icons.home_outlined),
  database('Обозреватель БД', Icons.account_tree_outlined),
  query('SQL Studio', Icons.code),
  reports('Отчёты', Icons.description_outlined),
  library('Библиотека', Icons.library_books_outlined),
  settings('Настройки', Icons.settings_outlined);

  const StudioSection(this.title, this.icon);
  final String title;
  final IconData icon;
}

class StudioHomePage extends StatefulWidget {
  const StudioHomePage({
    required this.themeMode,
    required this.onThemeModeChanged,
    super.key,
  });

  final ThemeMode themeMode;
  final Future<void> Function(ThemeMode) onThemeModeChanged;

  @override
  State<StudioHomePage> createState() => _StudioHomePageState();
}

class _StudioHomePageState extends State<StudioHomePage> {
  static const _sqlResultTextWrappingKey = 'sql_studio.wrap_result_text';
  static const _sqlStudioTabLimitModeKey = 'sql_studio.open_tab_limit_mode';
  static const _sqlStudioTabLimitKey = 'sql_studio.open_tab_limit';

  StudioSection _section = StudioSection.home;
  bool _wrapSqlResultText = true;
  String _sqlStudioTabLimitMode = 'fixed';
  int _sqlStudioFixedTabLimit = 10;
  int _sqlStudioOpenTabLimit = 10;
  final SqlServerConnectionService _connectionService =
      SqlServerConnectionService();
  final GlobalKey<SqlServerConnectionPageState> _connectionPageKey =
      GlobalKey<SqlServerConnectionPageState>();
  bool _isConnected = false;
  bool _isConnecting = false;
  String? _sqlStudioInitialQuery;
  int _sqlStudioQueryRequestId = 0;
  int _databaseChangeRequestId = 0;
  List<SqlServerConnectionProfile> _profiles = const [];
  String? _selectedProfileId;

  @override
  void initState() {
    super.initState();
    _loadSqlResultTextWrapping();
    _loadSqlStudioTabLimit();
  }

  Future<void> _loadSqlStudioTabLimit() async {
    try {
      final values = await Future.wait([
        AppStorage.readString(_sqlStudioTabLimitModeKey),
        AppStorage.readString(_sqlStudioTabLimitKey),
      ]);
      final mode = values[0] == 'ram' ? 'ram' : 'fixed';
      final fixedLimit = (int.tryParse(values[1] ?? '') ?? 10).clamp(3, 50).toInt();
      final effectiveLimit = await _resolveSqlStudioTabLimit(mode, fixedLimit);
      if (!mounted) return;
      setState(() {
        _sqlStudioTabLimitMode = mode;
        _sqlStudioFixedTabLimit = fixedLimit;
        _sqlStudioOpenTabLimit = effectiveLimit;
      });
    } catch (_) {
      // Keep the default fixed limit when settings or system memory are unavailable.
    }
  }

  Future<void> _setSqlStudioTabLimit(String mode, int fixedLimit) async {
    final normalizedMode = mode == 'ram' ? 'ram' : 'fixed';
    final normalizedLimit = fixedLimit.clamp(3, 50).toInt();
    final effectiveLimit =
        await _resolveSqlStudioTabLimit(normalizedMode, normalizedLimit);
    if (!mounted) return;
    setState(() {
      _sqlStudioTabLimitMode = normalizedMode;
      _sqlStudioFixedTabLimit = normalizedLimit;
      _sqlStudioOpenTabLimit = effectiveLimit;
    });
    await Future.wait([
      AppStorage.writeString(_sqlStudioTabLimitModeKey, normalizedMode),
      AppStorage.writeString(
        _sqlStudioTabLimitKey,
        normalizedLimit.toString(),
      ),
    ]);
  }

  Future<void> _loadSqlResultTextWrapping() async {
    try {
      final value = await AppStorage.readString(_sqlResultTextWrappingKey);
      if (!mounted || value == null) return;
      setState(() => _wrapSqlResultText = value == 'true');
    } catch (_) {
      // Keep the default wrapping behavior if the preference cannot be read.
    }
  }

  Future<void> _setSqlResultTextWrapping(bool enabled) async {
    setState(() => _wrapSqlResultText = enabled);
    await AppStorage.writeString(_sqlResultTextWrappingKey, enabled.toString());
  }

  void _openSettings() => setState(() => _section = StudioSection.settings);

  @override
  Widget build(BuildContext context) {
    final railColor = Theme.of(context).colorScheme.surface;

    return Scaffold(
      body: Column(
        children: [
          _CustomTitleBar(
            section: _section,
            isConnected: _isConnected,
            isConnecting: _isConnecting,
            profiles: _profiles,
            selectedProfileId: _selectedProfileId,
            onConnect: () async {
              final connectionPage = _connectionPageKey.currentState;
              if (connectionPage == null || _selectedProfileId == null) {
                _openSettings();
                return;
              }
              await connectionPage.connect();
            },
            onProfileSelected: (id) async {
              setState(() => _selectedProfileId = id);
              if (id != null) {
                await _connectionPageKey.currentState?.selectProfileById(id);
              }
            },
            onSettings: _openSettings,
            onMinimize: () => windowManager.minimize(),
            onMaximize: () async {
              if (await windowManager.isMaximized()) {
                await windowManager.unmaximize();
              } else {
                await windowManager.maximize();
              }
            },
            onClose: () => windowManager.close(),
          ),
          Expanded(
            child: Row(
              children: [
                SizedBox(
                  width: 148,
                  child: NavigationRail(
                    minWidth: 148,
                    selectedIndex: _section == StudioSection.settings
                        ? null
                        : StudioSection.values
                            .where((section) => section != StudioSection.settings)
                            .toList()
                            .indexOf(_section),
                    onDestinationSelected: (index) {
                      final sections = StudioSection.values
                          .where((section) => section != StudioSection.settings)
                          .toList();
                      setState(() => _section = sections[index]);
                    },
                    labelType: NavigationRailLabelType.all,
                    backgroundColor: railColor,
                    leading: const Padding(
                      padding: EdgeInsets.fromLTRB(8, 18, 8, 28),
                      child: _BrandMark(),
                    ),
                    destinations: [
                      for (final section in StudioSection.values)
                        if (section != StudioSection.settings)
                          NavigationRailDestination(
                            icon: Icon(section.icon),
                            selectedIcon: Icon(section.icon),
                            label: SizedBox(
                              width: 132,
                              child: Text(
                                section.title,
                                maxLines: 2,
                                softWrap: true,
                                textAlign: TextAlign.center,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                    ],
                  ),
                ),
                const VerticalDivider(width: 1, thickness: 1),
                Expanded(
                  child: IndexedStack(
                    index: StudioSection.values.indexOf(_section),
                    children: [
                      _LazySectionPage(
                        active: _section == StudioSection.home,
                        builder: (context) => _DashboardPage(
                        onNewQuery:  () {
                          setState(() {
                            _sqlStudioInitialQuery = '';
                            _sqlStudioQueryRequestId++;
                            _section = StudioSection.query;
                          });
                        },
                        onCreateReport: () {
                          setState(() => _section = StudioSection.reports);
                        },
                        onOpenExplorer: () {
                          setState(() => _section = StudioSection.database);
                        },
                        onOpenQuery: (document) {
                          setState(() {
                            _sqlStudioInitialQuery = document.sqlText;
                            _sqlStudioQueryRequestId++;
                            _section = StudioSection.query;
                          });
                        },
                      ),
                      ),
                      _LazySectionPage(
                        active: _section == StudioSection.database,
                        builder: (context) => DatabaseExplorerPage(
                        service: _connectionService,
                        isConnected: _isConnected,
                        isActive: _section == StudioSection.database,
                        onOpenQuery: (query) {
                          setState(() {
                            _sqlStudioInitialQuery = query;
                            _sqlStudioQueryRequestId++;
                            _section = StudioSection.query;
                          });
                        },
                        databaseChangeRequestId: _databaseChangeRequestId,
                      ),
                       ),
                      _LazySectionPage(
                        active: _section == StudioSection.query,
                        builder: (context) => SqlStudioWorkspacePage(
                        service: _connectionService,
                        isConnected: _isConnected,
                        wrapResultText: _wrapSqlResultText,
                        openQueryTabLimit: _sqlStudioOpenTabLimit,
                        isActive: _section == StudioSection.query,
                        databaseChangeRequestId: _databaseChangeRequestId,
                        initialQuery: _sqlStudioInitialQuery,
                        queryRequestId: _sqlStudioQueryRequestId,
                        onDatabaseChanged: (database) {
                          setState(() => _databaseChangeRequestId++);
                        },
                      ),
                       ),
                      _LazySectionPage(
                        active: _section == StudioSection.reports,
                        builder: (context) => const _PlaceholderPage(
                        icon: Icons.description_outlined,
                        title: 'Конструктор отчётов',
                        description:
                            'Макеты, полосы отчёта, элементы, группировки, предпросмотр и экспорт.',
                        stage: 'Этап 4 · Отчётный движок',
                      ),
                       ),
                      _LazySectionPage(
                        active: _section == StudioSection.library,
                        builder: (context) => const _PlaceholderPage(
                        icon: Icons.library_books_outlined,
                        title: 'Библиотека',
                        description:
                            'Сохранённые SQL-запросы, источники данных и шаблоны отчётов.',
                        stage: 'Этап 5 · Повторное использование',
                      ),
                       ),
                      _LazySectionPage(
                        active: _section == StudioSection.settings,
                        builder: (context) => _SettingsPage(
                        themeMode: widget.themeMode,
                        onThemeModeChanged: widget.onThemeModeChanged,
                        wrapSqlResultText: _wrapSqlResultText,
                        onWrapSqlResultTextChanged: _setSqlResultTextWrapping,
                        openQueryTabLimitMode: _sqlStudioTabLimitMode,
                        openQueryTabLimit: _sqlStudioFixedTabLimit,
                        onOpenQueryTabLimitChanged: _setSqlStudioTabLimit,
                        isConnected: _isConnected,
                        connectionSettings: SqlServerConnectionPage(
                          key: _connectionPageKey,
                          service: _connectionService,
                          onConnectionChanged: (value) {
                            setState(() => _isConnected = value);
                          },
                          onProfilesChanged: (profiles) {
                            setState(() => _profiles = profiles);
                          },
                          onSelectedProfileChanged: (id) {
                            setState(() => _selectedProfileId = id);
                          },
                          onConnectionBusyChanged: (value) {
                            setState(() => _isConnecting = value);
                          },
                          onConnectionError: (message) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(message)),
                            );
                          },
                        ),
                      ),
                       ),
                    ],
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

class _LazySectionPage extends StatefulWidget {
  const _LazySectionPage({
    required this.active,
    required this.builder,
  });

  final bool active;
  final WidgetBuilder builder;

  @override
  State<_LazySectionPage> createState() => _LazySectionPageState();
}

class _LazySectionPageState extends State<_LazySectionPage> {
  Widget? _cachedChild;
  bool? _lastActive;

  @override
  Widget build(BuildContext context) {
    // Rebuild a section when it becomes active or inactive so its activity
    // flags are updated. While it remains inactive, keep the existing child
    // instance and avoid rebuilding its potentially large widget tree.
    if (_cachedChild == null || widget.active || _lastActive != widget.active) {
      _cachedChild = widget.builder(context);
    }
    _lastActive = widget.active;
    return _cachedChild!;
  }
}

class _CustomTitleBar extends StatefulWidget {
  const _CustomTitleBar({
    required this.section,
    required this.isConnected,
    required this.isConnecting,
    required this.profiles,
    required this.selectedProfileId,
    required this.onProfileSelected,
    required this.onConnect,
    required this.onSettings,
    required this.onMinimize,
    required this.onMaximize,
    required this.onClose,
  });

  final StudioSection section;
  final bool isConnected;
  final bool isConnecting;
  final List<SqlServerConnectionProfile> profiles;
  final String? selectedProfileId;
  final ValueChanged<String?> onProfileSelected;
  final VoidCallback onConnect;
  final VoidCallback onSettings;
  final VoidCallback onMinimize;
  final VoidCallback onMaximize;
  final VoidCallback onClose;

  @override
  State<_CustomTitleBar> createState() => _CustomTitleBarState();
}

class _CustomTitleBarState extends State<_CustomTitleBar> with WindowListener {
  bool _isMaximized = false;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    _syncMaximizedState();
  }

  Future<void> _syncMaximizedState() async {
    try {
      final maximized = await windowManager.isMaximized();
      if (mounted && maximized != _isMaximized) {
        setState(() => _isMaximized = maximized);
      }
    } catch (_) {
      // Window state is unavailable in widget tests.
    }
  }

  @override
  void onWindowMaximize() {
    if (mounted) setState(() => _isMaximized = true);
  }

  @override
  void onWindowUnmaximize() {
    if (mounted) setState(() => _isMaximized = false);
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final section = widget.section;
    final isConnected = widget.isConnected;
    final isConnecting = widget.isConnecting;
    final profiles = widget.profiles;
    final selectedProfileId = widget.selectedProfileId;
    final isMaximized = _isMaximized;
    final onProfileSelected = widget.onProfileSelected;
    final onConnect = widget.onConnect;
    final onSettings = widget.onSettings;
    final onMinimize = widget.onMinimize;
    final onMaximize = widget.onMaximize;
    final onClose = widget.onClose;
    final theme = Theme.of(context);
    final border = theme.colorScheme.outlineVariant;

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 1120;
        return Container(
          height: 58,
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            border: Border(bottom: BorderSide(color: border)),
          ),
          child: Row(
            children: [
              GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanStart: (_) => windowManager.startDragging(),
                onDoubleTap: onMaximize,
                child: Padding(
                  padding: EdgeInsets.only(
                    left: compact ? 10 : 16,
                    right: compact ? 10 : 18,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(
                          Icons.insert_chart_outlined_rounded,
                          color: Colors.white,
                          size: 19,
                        ),
                      ),
                      if (!compact) ...[
                        const SizedBox(width: 10),
                        const Text(
                          'Medialog Report Studio',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (!compact) Container(width: 1, height: 22, color: border),
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onPanStart: (_) => windowManager.startDragging(),
                  onDoubleTap: onMaximize,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: compact ? 6 : 18,
                      ),
                      child: Text(
                        section.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              _ConnectionIndicator(
                isConnected: isConnected,
                isConnecting: isConnecting,
                compact: compact,
              ),
              if (!isConnected) ...[
                SizedBox(width: compact ? 4 : 8),
                SizedBox(
                  height: 34,
                  child: compact
                      ? IconButton(
                          tooltip:
                              isConnecting ? 'Подключение...' : 'Подключиться',
                          onPressed: isConnecting ? null : onConnect,
                          icon: isConnecting
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.link, size: 19),
                        )
                      : OutlinedButton.icon(
                          onPressed: isConnecting ? null : onConnect,
                          icon: isConnecting
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.link, size: 16),
                          label: Text(
                            isConnecting ? 'Подключение...' : 'Подключиться',
                          ),
                        ),
                ),
              ],
              SizedBox(width: compact ? 4 : 12),
              SizedBox(
                width: compact ? 138 : 210,
                height: 38,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerLowest,
                    border: Border.all(
                      color: theme.colorScheme.outline,
                      width: 1,
                    ),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: profiles.any(
                        (profile) => profile.id == selectedProfileId,
                      )
                          ? selectedProfileId
                          : null,
                      isExpanded: true,
                      hint: Text(
                        compact ? 'Профиль' : 'Выбрать профиль',
                        overflow: TextOverflow.ellipsis,
                      ),
                      icon: const Icon(Icons.expand_more),
                      items: [
                        for (final profile in profiles)
                          DropdownMenuItem(
                            value: profile.id,
                            child: Text(
                              profile.name,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: profiles.isEmpty ? null : onProfileSelected,
                    ),
                  ),
                ),
              ),
              SizedBox(width: compact ? 2 : 8),
              IconButton(
                tooltip: 'Настройки',
                onPressed: onSettings,
                icon: const Icon(Icons.settings_outlined),
                visualDensity:
                    compact ? VisualDensity.compact : VisualDensity.standard,
              ),
              SizedBox(width: compact ? 2 : 10),
              Container(width: 1, height: 26, color: border),
              const SizedBox(width: 4),
              _WindowButton(
                tooltip: 'Свернуть',
                icon: Icons.remove,
                onPressed: onMinimize,
              ),
              _WindowButton(
                tooltip: isMaximized ? 'Восстановить' : 'Развернуть',
                icon: isMaximized ? Icons.filter_none : Icons.crop_square,
                onPressed: onMaximize,
              ),
              _WindowButton(
                tooltip: 'Закрыть',
                icon: Icons.close,
                onPressed: onClose,
                isClose: true,
              ),
              const SizedBox(width: 4),
            ],
          ),
        );
      },
    );
  }
}

class _ConnectionIndicator extends StatelessWidget {
  const _ConnectionIndicator({
    required this.isConnected,
    required this.isConnecting,
    this.compact = false,
  });

  final bool isConnected;
  final bool isConnecting;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final color = isConnected
        ? const Color(0xFF12B76A)
        : isConnecting
            ? const Color(0xFF2563EB)
            : const Color(0xFF98A2B3);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isConnecting)
          SizedBox(
            width: 10,
            height: 10,
            child: CircularProgressIndicator(
              strokeWidth: 1.8,
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          )
        else
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
        if (!compact) ...[
          const SizedBox(width: 7),
          Text(
            isConnected
                ? 'Подключено'
                : isConnecting
                    ? 'Подключение...'
                    : 'Нет подключения',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
          ),
        ],
      ],
    );
  }
}

class _WindowButton extends StatelessWidget {
  const _WindowButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.isClose = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final bool isClose;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 44,
      height: 58,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          shape: const RoundedRectangleBorder(borderRadius: BorderRadius.zero),
          foregroundColor: isClose ? Theme.of(context).colorScheme.error : null,
        ),
        icon: Icon(icon, size: 17),
      ),
    );
  }
}

class _AppearanceSettings extends StatelessWidget {
  const _AppearanceSettings({
    required this.themeMode,
    required this.onChanged,
  });

  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 22, 28, 0),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          child: Row(
            children: [
              const Icon(Icons.palette_outlined),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Оформление',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      'Выберите тему интерфейса приложения',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                width: 220,
                child: DropdownButtonFormField<ThemeMode>(
                  initialValue: themeMode,
                  decoration: const InputDecoration(
                    isDense: true,
                    border: OutlineInputBorder(),
                    labelText: 'Тема',
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: ThemeMode.system,
                      child: Text('Системная'),
                    ),
                    DropdownMenuItem(
                      value: ThemeMode.light,
                      child: Text('Светлая'),
                    ),
                    DropdownMenuItem(
                      value: ThemeMode.dark,
                      child: Text('Тёмная'),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) onChanged(value);
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SettingsPage extends StatefulWidget {
  const _SettingsPage({
    required this.themeMode,
    required this.onThemeModeChanged,
    required this.wrapSqlResultText,
    required this.onWrapSqlResultTextChanged,
    required this.openQueryTabLimitMode,
    required this.openQueryTabLimit,
    required this.onOpenQueryTabLimitChanged,
    required this.connectionSettings,
    required this.isConnected,
  });

  final ThemeMode themeMode;
  final Future<void> Function(ThemeMode) onThemeModeChanged;
  final bool wrapSqlResultText;
  final Future<void> Function(bool) onWrapSqlResultTextChanged;
  final String openQueryTabLimitMode;
  final int openQueryTabLimit;
  final Future<void> Function(String, int) onOpenQueryTabLimitChanged;
  final Widget connectionSettings;
  final bool isConnected;

  @override
  State<_SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<_SettingsPage>
    with SingleTickerProviderStateMixin {
  final GlobalKey<_MetadataCacheSettingsState> _metadataKey =
      GlobalKey<_MetadataCacheSettingsState>();
  late final TabController _tabController;
  late ThemeMode _draftThemeMode = widget.themeMode;
  late bool _draftWrapSqlResultText = widget.wrapSqlResultText;
  late String _draftOpenQueryTabLimitMode = widget.openQueryTabLimitMode;
  late int _draftOpenQueryTabLimit = widget.openQueryTabLimit;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void didUpdateWidget(covariant _SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.themeMode != widget.themeMode) {
      _draftThemeMode = widget.themeMode;
    }
    if (oldWidget.wrapSqlResultText != widget.wrapSqlResultText) {
      _draftWrapSqlResultText = widget.wrapSqlResultText;
    }
    if (oldWidget.openQueryTabLimitMode != widget.openQueryTabLimitMode) {
      _draftOpenQueryTabLimitMode = widget.openQueryTabLimitMode;
    }
    if (oldWidget.openQueryTabLimit != widget.openQueryTabLimit) {
      _draftOpenQueryTabLimit = widget.openQueryTabLimit;
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _saveSettings() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final metadataSaved = await _metadataKey.currentState?._save() ?? false;
      if (!metadataSaved || !mounted) return;
      await widget.onThemeModeChanged(_draftThemeMode);
      await widget.onWrapSqlResultTextChanged(_draftWrapSqlResultText);
      await widget.onOpenQueryTabLimitChanged(
        _draftOpenQueryTabLimitMode,
        _draftOpenQueryTabLimit,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Настройки сохранены.')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Material(
          color: Theme.of(context).colorScheme.surface,
          child: TabBar(
            controller: _tabController,
            tabs: const [
              Tab(text: 'Подключение', icon: Icon(Icons.storage_outlined)),
              Tab(text: 'Общие настройки', icon: Icon(Icons.tune)),
            ],
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: [
              widget.connectionSettings,
              Column(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _AppearanceSettings(
                            themeMode: _draftThemeMode,
                            onChanged: (mode) {
                              setState(() => _draftThemeMode = mode);
                            },
                          ),
                          _SqlStudioDisplaySettings(
                            wrapResultText: _draftWrapSqlResultText,
                            onChanged: (value) {
                              setState(() => _draftWrapSqlResultText = value);
                            },
                          ),
                          _SqlStudioOpenTabLimitSettings(
                            mode: _draftOpenQueryTabLimitMode,
                            fixedLimit: _draftOpenQueryTabLimit,
                            onModeChanged: (value) {
                              setState(() => _draftOpenQueryTabLimitMode = value);
                            },
                            onFixedLimitChanged: (value) {
                              setState(() => _draftOpenQueryTabLimit = value);
                            },
                          ),
                          _MetadataCacheSettings(
                            key: _metadataKey,
                            isConnected: widget.isConnected,
                          ),
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(28, 8, 28, 16),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton.icon(
                        onPressed: _saving ? null : _saveSettings,
                        icon: _saving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.save_outlined, size: 18),
                        label: const Text('Сохранить настройки'),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _BrandMark extends StatelessWidget {
  const _BrandMark();

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Image.asset(
          'assets/images/app_logo.png',
          width: 64,
          height: 64,
          fit: BoxFit.contain,
          semanticLabel: 'Medialog Report Studio',
        ),
        const SizedBox(height: 6),
        const Text(
          'MEDIALOG\nREPORT STUDIO',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 8,
            height: 1.2,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.7,
          ),
        ),
      ],
    );
  }
}

class _PlaceholderPage extends StatelessWidget {
  const _PlaceholderPage({
    required this.icon,
    required this.title,
    required this.description,
    required this.stage,
  });

  final IconData icon;
  final String title;
  final String description;
  final String stage;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(36),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Icon(
                      icon,
                      size: 32,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 22),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    description,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          height: 1.5,
                        ),
                  ),
                  const SizedBox(height: 24),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surfaceContainer,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      child: Text(
                        stage,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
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

class _DashboardPage extends StatefulWidget {
  const _DashboardPage({
    required this.onNewQuery,
    required this.onCreateReport,
    required this.onOpenExplorer,
    required this.onOpenQuery,
  });

  final VoidCallback onNewQuery;
  final VoidCallback onCreateReport;
  final VoidCallback onOpenExplorer;
  final ValueChanged<SqlStudioDocument> onOpenQuery;

  @override
  State<_DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<_DashboardPage> {
  List<SqlStudioDocument> _recentQueries = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadRecentQueries();
  }

  Future<void> _loadRecentQueries() async {
    try {
      final database = await SqlStudioDatabase.instance;
      final repository = SqlStudioRepository(database);
      final documents = await repository.loadDocuments(
        recentlyUpdated: true,
        limit: 8,
      );
      if (!mounted) return;
      setState(() {
        _recentQueries = documents;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  String _formatDate(DateTime value) {
    final local = value.toLocal();
    final now = DateTime.now();
    final sameDay = local.year == now.year &&
        local.month == now.month &&
        local.day == now.day;
    if (sameDay) {
      final hour = local.hour.toString().padLeft(2, '0');
      final minute = local.minute.toString().padLeft(2, '0');
      return 'Сегодня, $hour:$minute';
    }
    final day = local.day.toString().padLeft(2, '0');
    final month = local.month.toString().padLeft(2, '0');
    return '$day.$month.${local.year}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 850;
        return SingleChildScrollView(
          padding: EdgeInsets.all(compact ? 20 : 32),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1180),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Рабочее пространство',
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Создавайте отчёты и запросы, продолжайте работу с недавними документами.',
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 28),
                  if (compact)
                    Column(
                      children: [
                        _DashboardActionCard(
                          width: double.infinity,
                          height: 124,
                          icon: Icons.description_outlined,
                          title: 'Создать отчёт',
                          description: 'Перейти к конструктору отчётов.',
                          onTap: widget.onCreateReport,
                        ),
                        const SizedBox(height: 14),
                        _DashboardActionCard(
                          width: double.infinity,
                          height: 124,
                          icon: Icons.code,
                          title: 'Новый SQL-запрос',
                          description:
                              'Открыть редактор и начать с чистого листа.',
                          onTap: widget.onNewQuery,
                        ),
                        const SizedBox(height: 14),
                        _DashboardActionCard(
                          width: double.infinity,
                          height: 124,
                          icon: Icons.account_tree_outlined,
                          title: 'Обозреватель БД',
                          description:
                              'Перейти к базам, таблицам и представлениям.',
                          onTap: widget.onOpenExplorer,
                        ),
                      ],
                    )
                  else
                    Row(
                      children: [
                        Expanded(
                          child: _DashboardActionCard(
                            width: double.infinity,
                            height: 124,
                            icon: Icons.description_outlined,
                            title: 'Создать отчёт',
                            description: 'Перейти к конструктору отчётов.',
                            onTap: widget.onCreateReport,
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: _DashboardActionCard(
                            width: double.infinity,
                            height: 124,
                            icon: Icons.code,
                            title: 'Новый SQL-запрос',
                            description:
                                'Открыть редактор и начать с чистого листа.',
                            onTap: widget.onNewQuery,
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: _DashboardActionCard(
                            width: double.infinity,
                            height: 124,
                            icon: Icons.account_tree_outlined,
                            title: 'Обозреватель БД',
                            description:
                                'Перейти к базам, таблицам и представлениям.',
                            onTap: widget.onOpenExplorer,
                          ),
                        ),
                      ],
                    ),
                  const SizedBox(height: 34),
                  Row(
                    children: [
                      Text(
                        'Недавние запросы',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: _loading ? null : _loadRecentQueries,
                        icon: const Icon(Icons.refresh, size: 17),
                        label: const Text('Обновить'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(
                        child: SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    )
                  else if (_error != null)
                    Text('Не удалось загрузить недавние запросы: $_error')
                  else if (_recentQueries.isEmpty)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(22),
                      decoration: BoxDecoration(
                        color: scheme.surface,
                        border: Border.all(color: scheme.outlineVariant),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        'Здесь появятся SQL-запросы, с которыми вы недавно работали.',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  else
                    Container(
                      decoration: BoxDecoration(
                        color: scheme.surface,
                        border: Border.all(color: scheme.outlineVariant),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Material(
                        color: Colors.transparent,
                        child: Column(
                          children: [
                            for (var index = 0;
                                index < _recentQueries.length;
                                index++) ...[
                              if (index > 0)
                                Divider(
                                  height: 1,
                                  color: scheme.outlineVariant,
                                ),
                              ListTile(
                                leading: const Icon(Icons.code),
                                title: Text(
                                  _recentQueries[index].title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  _recentQueries[index]
                                      .sqlText
                                      .replaceAll(RegExp(r'\s+'), ' ')
                                      .trim(),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: Text(
                                  _formatDate(_recentQueries[index].updatedAt),
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                                onTap: () =>
                                    widget.onOpenQuery(_recentQueries[index]),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DashboardActionCard extends StatelessWidget {
  const _DashboardActionCard({
    required this.width,
    required this.height,
    required this.icon,
    required this.title,
    required this.description,
    required this.onTap,
  });

  final double width;
  final double height;
  final IconData icon;
  final String title;
  final String description;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SizedBox(
      width: width,
      height: height,
      child: Card(
        margin: EdgeInsets.zero,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, color: scheme.onPrimaryContainer),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        description,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SqlStudioDisplaySettings extends StatelessWidget {
  const _SqlStudioDisplaySettings({
    required this.wrapResultText,
    required this.onChanged,
  });

  final bool wrapResultText;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 12, 28, 0),
      child: Card(
        child: CheckboxListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 20,
            vertical: 8,
          ),
          value: wrapResultText,
          title: const Text('Переносить текст в ячейках результата SQL'),
          subtitle: const Text(
            'Если отключить, длинные значения будут отображаться в одну строку '
            'и визуально обрезаться по ширине столбца. Полные данные сохраняются.',
          ),
          onChanged: (value) => onChanged(value ?? false),
        ),
      ),
    );
  }
}

class _SqlStudioOpenTabLimitSettings extends StatelessWidget {
  const _SqlStudioOpenTabLimitSettings({
    required this.mode,
    required this.fixedLimit,
    required this.onModeChanged,
    required this.onFixedLimitChanged,
  });

  final String mode;
  final int fixedLimit;
  final ValueChanged<String> onModeChanged;
  final ValueChanged<int> onFixedLimitChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 12, 28, 0),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.tab_outlined),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Контроль количества открытых запросов',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          'Показывать предупреждение, когда открыто слишком много SQL-вкладок.',
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              LayoutBuilder(
                builder: (context, constraints) {
                  final compact = constraints.maxWidth < 560;
                  final modeField = DropdownButtonFormField<String>(
                    initialValue: mode,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      isDense: true,
                      border: OutlineInputBorder(),
                      labelText: 'Способ определения',
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: 'fixed',
                        child: Text('Фиксированное количество'),
                      ),
                      DropdownMenuItem(
                        value: 'ram',
                        child: Text('По объёму оперативной памяти'),
                      ),
                    ],
                    onChanged: (value) {
                      if (value != null) onModeChanged(value);
                    },
                  );
                  final countField = DropdownButtonFormField<int>(
                    initialValue: fixedLimit,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      isDense: true,
                      border: OutlineInputBorder(),
                      labelText: 'Количество вкладок',
                    ),
                    items: [
                      for (final count in [3, 5, 7, 10, 12, 15, 20, 25, 30, 40, 50])
                        DropdownMenuItem(
                          value: count,
                          child: Text('$count запросов'),
                        ),
                    ],
                    onChanged: mode == 'fixed'
                        ? (value) {
                            if (value != null) onFixedLimitChanged(value);
                          }
                        : null,
                  );
                  if (compact) {
                    return Column(
                      children: [
                        modeField,
                        const SizedBox(height: 10),
                        countField,
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: modeField),
                      const SizedBox(width: 12),
                      Expanded(child: countField),
                    ],
                  );
                },
              ),
              const SizedBox(height: 8),
              Text(
                mode == 'ram'
                    ? 'Автоматически: до 4 ГБ RAM · 4 вкладки; до 8 ГБ · 6; до 16 ГБ · 10; до 32 ГБ · 16; больше 32 ГБ · 20.'
                    : 'Предупреждение появится при достижении выбранного количества открытых запросов. По умолчанию 10.',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MetadataCacheSettings extends StatefulWidget {
  const _MetadataCacheSettings({
    required this.isConnected,
    super.key,
  });

  final bool isConnected;

  @override
  State<_MetadataCacheSettings> createState() => _MetadataCacheSettingsState();
}

class _MetadataCacheSettingsState extends State<_MetadataCacheSettings> {
  final TextEditingController _intervalController =
      TextEditingController(text: '5');
  final TextEditingController _directoryController = TextEditingController();
  final TextEditingController _descriptionIntervalController =
      TextEditingController(text: '7');
  bool _directoryChangeQueued = false;
  bool _descriptionCheckEnabled = true;
  bool _descriptionIgnoreForeverManual = false;
  String _descriptionUnit = 'days';
  bool _enabled = true;
  String _unit = 'minutes';
  String _mode = 'ram';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _intervalController.dispose();
    _directoryController.dispose();
    _descriptionIntervalController.dispose();
    super.dispose();
  }

  Future<SqlServerMetadataRepository> _repository() async {
    return SqlServerMetadataRepository(await SqlStudioDatabase.instance);
  }

  Future<void> _load() async {
    try {
      final repository = await _repository();
      final enabled = await repository.loadSetting('auto_refresh_enabled');
      final interval = int.tryParse(
            await repository.loadSetting('refresh_interval_seconds') ?? '',
          ) ??
          300;
      final mode = await repository.loadSetting('cache_mode') ?? 'ram';
      final descriptionEnabled =
          await repository.loadSetting('description_check_enabled');
      final ignoreForeverManual = await repository.loadSetting(
        'description_check_ignore_forever_manual',
      );
      final descriptionHours = int.tryParse(
            await repository.loadSetting('description_check_interval_hours') ?? '',
          ) ??
          168;
      final dataDirectory = await SqlStudioDatabase.configuredDataDirectory();
      if (!mounted) return;
      setState(() {
        _enabled = enabled != 'false';
        _mode = mode;
        _descriptionCheckEnabled = descriptionEnabled != 'false';
        _descriptionIgnoreForeverManual = ignoreForeverManual == 'true';
        if (descriptionHours % 24 == 0) {
          _descriptionUnit = 'days';
          _descriptionIntervalController.text =
              (descriptionHours ~/ 24).toString();
        } else {
          _descriptionUnit = 'hours';
          _descriptionIntervalController.text = descriptionHours.toString();
        }
        _directoryController.text = dataDirectory;
        if (interval % 60 == 0) {
          _unit = 'minutes';
          _intervalController.text = (interval ~/ 60).toString();
        } else {
          _unit = 'seconds';
          _intervalController.text = interval.toString();
        }
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pickDataDirectory() async {
    try {
      final currentDirectory = _directoryController.text.trim();
      final initialDirectory = currentDirectory.isEmpty
          ? null
          : Directory(currentDirectory).parent.path;
      final selectedDirectory = await FilePicker.platform.getDirectoryPath(
        dialogTitle: 'Выберите каталог данных',
        initialDirectory: initialDirectory,
      );
      if (selectedDirectory == null || !mounted) return;
      setState(() {
        _directoryController.text = selectedDirectory;
      });
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось открыть выбор каталога: $error'),
        ),
      );
    }
  }

  Future<void> _moveDataDirectory() async {
    if (_loading) return;
    final messenger = ScaffoldMessenger.of(context);
    var directory = _directoryController.text.trim();
    final currentDirectory = await SqlStudioDatabase.configuredDataDirectory();
    if (directory.isEmpty ||
        p.equals(p.normalize(currentDirectory), p.normalize(directory))) {
      try {
        final selectedDirectory = await FilePicker.platform.getDirectoryPath(
          dialogTitle: 'Выберите новый каталог для хранилища',
          initialDirectory: Directory(currentDirectory).parent.path,
        );
        if (selectedDirectory == null || !mounted) return;
        directory = selectedDirectory.trim();
        setState(() {
          _directoryController.text = directory;
        });
      } catch (error) {
        if (!mounted) return;
        messenger.showSnackBar(
          SnackBar(content: Text('Не удалось открыть выбор каталога: $error')),
        );
        return;
      }
    }
    if (directory.isEmpty) return;
    if (p.equals(p.normalize(currentDirectory), p.normalize(directory))) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Нужно выбрать каталог, отличный от текущего.'),
        ),
      );
      return;
    }
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Перенести хранилище данных?'),
        content: Text(
          'Текущий каталог:\n$currentDirectory\n\n'
          'Новый каталог:\n$directory\n\n'
          'Будут перенесены база SQL Studio, JSON-файлы профилей, '
          'настройки приложения и остальные файлы пользовательского '
          'хранилища. Пароли останутся в защищённом хранилище Windows: '
          'они не являются файлами каталога и не зависят от его пути. '
          'Исходные данные останутся на прежнем месте как резервная копия. '
          'Перенос завершится при следующем запуске.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Перенести'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await SqlStudioDatabase.requestDataDirectoryChange(directory);
      if (!mounted) return;
      setState(() {
        _directoryChangeQueued = true;
      });
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'Перенос запланирован. Он завершится после перезапуска приложения.',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('Не удалось запланировать перенос: $error')),
      );
    }
  }

  Future<void> _restoreBackup() async {
    if (_loading) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final picked = await FilePicker.platform.pickFiles(
        dialogTitle: 'Выберите ZIP-файл резервной копии',
        type: FileType.custom,
        allowedExtensions: ['zip'],
      );
      if (picked == null || picked.files.isEmpty || !mounted) return;
      final selected = picked.files.single;
      final bytes = selected.bytes ??
          (selected.path == null
              ? null
              : await File(selected.path!).readAsBytes());
      if (bytes == null || bytes.isEmpty) {
        throw const FormatException('Не удалось прочитать выбранный ZIP-файл.');
      }
      final type = AppBackupService.detectBackupType(bytes);
      final isFull = type == 'full';
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(
            isFull
                ? 'Восстановить полный бэкап?'
                : 'Восстановить запросы?',
          ),
          content: Text(
            isFull
                ? 'Архив распознан как полный бэкап. При следующем запуске '
                    'будет заменена локальная база SQLite и восстановлены '
                    'файлы профилей и настроек из архива. Текущее содержимое '
                    'будет сохранено в резервной папке перед заменой. '
                    'Пароли Windows Secure Storage не затрагиваются. '
                    'После подготовки восстановления приложение нужно перезапустить.'
                : 'Архив содержит SQL-запросы, папки, версии, избранное '
                    'историю выполнения и сохранённые SQL/визуальные представления. '
                    'Эти данные будут заменены '
                    'содержимым архива. Остальные настройки и метаданные '
                    'останутся без изменений.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Восстановить'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      final database = await SqlStudioDatabase.instance;
      final restoredType = await AppBackupService.restoreBackup(
        bytes,
        database,
      );
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            restoredType == 'full'
                ? 'Полный бэкап подготовлен. Перезапустите приложение для завершения восстановления.'
                : 'Запросы и связанные данные успешно восстановлены.',
          ),
          duration: const Duration(seconds: 8),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('Не удалось восстановить бэкап: $error')),
      );
    }
  }

  Future<void> _createBackup({required bool queriesOnly}) async {
    if (_loading) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final database = await SqlStudioDatabase.instance;
      final bytes = queriesOnly
          ? await AppBackupService.createQueriesBackup(database)
          : await AppBackupService.createFullBackup(database);
      if (!mounted) return;
      final now = DateTime.now();
      final stamp = '${now.year.toString().padLeft(4, '0')}-'
          '${now.month.toString().padLeft(2, '0')}-'
          '${now.day.toString().padLeft(2, '0')}_'
          '${now.hour.toString().padLeft(2, '0')}-'
          '${now.minute.toString().padLeft(2, '0')}-'
          '${now.second.toString().padLeft(2, '0')}';
      final filePath = await FilePicker.platform.saveFile(
        dialogTitle: 'Сохранить резервную копию',
        fileName: queriesOnly
            ? 'Medialog_Report_Studio_Queries_$stamp.zip'
            : 'Medialog_Report_Studio_Full_Backup_$stamp.zip',
        type: FileType.custom,
        allowedExtensions: ['zip'],
      );
      if (filePath == null || !mounted) return;
      final output = File(
        filePath.toLowerCase().endsWith('.zip') ? filePath : '$filePath.zip',
      );
      await output.writeAsBytes(bytes, flush: true);
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text('Резервная копия создана: ${output.path}'),
          duration: const Duration(seconds: 6),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('Не удалось создать резервную копию: $error')),
      );
    }
  }

  Future<void> _requestManualDescriptionCheck() async {
    if (!widget.isConnected || _loading) return;
    try {
      final repository = await _repository();
      await repository.saveSetting(
        'description_check_ignore_forever_manual',
        _descriptionIgnoreForeverManual.toString(),
      );
      if (!mounted) return;
      SqlServerMetadataRepository.descriptionCheckRequest.value++;
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось запустить проверку: $error')),
      );
    }
  }

  Future<bool> _save() async {
    if (_loading) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Дождитесь загрузки текущих настроек.')),
      );
      return false;
    }
    final value = int.tryParse(_intervalController.text.trim());
    if (value == null || value < 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Укажите корректный интервал больше нуля.')),
      );
      return false;
    }
    final descriptionValue =
        int.tryParse(_descriptionIntervalController.text.trim());
    if (descriptionValue == null || descriptionValue < 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Укажите корректный интервал проверки описаний.'),
        ),
      );
      return false;
    }
    final descriptionHours = (descriptionValue *
            (_descriptionUnit == 'days' ? 24 : 1))
        .clamp(1, 8760)
        .toInt();
    final seconds = (value * (_unit == 'minutes' ? 60 : 1)).clamp(1, 86400);
    try {
      final repository = await _repository();
      await repository.saveSetting('auto_refresh_enabled', _enabled.toString());
      await repository.saveSetting(
        'refresh_interval_seconds',
        seconds.toString(),
      );
      await repository.saveSetting('cache_mode', _mode);
      await repository.saveSetting(
        'description_check_enabled',
        _descriptionCheckEnabled.toString(),
      );
      await repository.saveSetting(
        'description_check_interval_hours',
        descriptionHours.toString(),
      );
      await repository.saveSetting(
        'description_check_ignore_forever_manual',
        _descriptionIgnoreForeverManual.toString(),
      );
      return true;
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось сохранить настройки: $error'),
          ),
        );
      }
      return false;
    }
  }


  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 12, 28, 0),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: _loading
              ? const LinearProgressIndicator()
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Метаданные обозревателя БД',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Локальная копия структуры ускоряет открытие дерева. Принудительное обновление доступно кнопкой «Обновить дерево».',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: _enabled,
                      title: const Text('Автоматически обновлять метаданные'),
                      subtitle: const Text(
                        'Не выполнять синхронизацию чаще заданного интервала',
                      ),
                      onChanged: (value) {
                        setState(() => _enabled = value ?? false);
                      },
                    ),
                    Wrap(
                      alignment: WrapAlignment.start,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        const Text('Интервал:'),
                        const SizedBox(width: 12),
                        SizedBox(
                          width: 90,
                          child: TextField(
                            controller: _intervalController,
                            enabled: _enabled,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SizedBox(
                          width: 130,
                          child: DropdownButtonFormField<String>(
                            initialValue: _unit,
                            decoration: const InputDecoration(
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: 'seconds',
                                child: Text('Секунд'),
                              ),
                              DropdownMenuItem(
                                value: 'minutes',
                                child: Text('Минут'),
                              ),
                            ],
                            onChanged: _enabled
                                ? (value) {
                                    if (value == null) return;
                                    setState(() => _unit = value);
                                  }
                                : null,
                          ),
                        ),
                        SizedBox(
                          width: 230,
                          child: DropdownButtonFormField<String>(
                            isExpanded: true,
                            initialValue: _mode,
                            decoration: const InputDecoration(
                              isDense: true,
                              labelText: 'Источник данных',
                              border: OutlineInputBorder(),
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: 'ram',
                                child: Text(
                                  'Быстрый кэш (RAM)',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              DropdownMenuItem(
                                value: 'sqlite',
                                child: Text(
                                  'Локальная SQLite',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              DropdownMenuItem(
                                value: 'direct',
                                child: Text(
                                  'Напрямую из SQL Server',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                            onChanged: (value) {
                              if (value == null) return;
                              setState(() => _mode = value);
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Divider(height: 24),
                    const Text(
                      'Контроль описаний объектов',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: _descriptionCheckEnabled,
                      title: const Text('Проверять описания объектов автоматически'),
                      subtitle: const Text(
                        'Искать известные таблицы Medialog в текущей базе и предлагать заполнить отсутствующие описания.',
                      ),
                      onChanged: (value) => setState(
                        () => _descriptionCheckEnabled = value ?? false,
                      ),
                    ),
                    Wrap(
                      alignment: WrapAlignment.start,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        const Text('Повторная проверка через:'),
                        SizedBox(
                          width: 90,
                          child: TextField(
                            controller: _descriptionIntervalController,
                            enabled: _descriptionCheckEnabled,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 130,
                          child: DropdownButtonFormField<String>(
                            isExpanded: true,
                            initialValue: _descriptionUnit,
                            decoration: const InputDecoration(
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: 'hours',
                                child: Text('Часов'),
                              ),
                              DropdownMenuItem(
                                value: 'days',
                                child: Text('Дней'),
                              ),
                            ],
                            onChanged: _descriptionCheckEnabled
                                ? (value) {
                                    if (value != null) {
                                      setState(() => _descriptionUnit = value);
                                    }
                                  }
                                : null,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        OutlinedButton.icon(
                          onPressed: widget.isConnected && !_loading
                              ? _requestManualDescriptionCheck
                              : null,
                          icon: const Icon(Icons.manage_search, size: 18),
                          label: const Text('Проверить описания объектов'),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Проверяет известные таблицы Medialog, их столбцы и системные триггеры: '
                            'находит пустые и отличающиеся от системных описания.',
                            style: TextStyle(
                              fontSize: 12,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: _descriptionIgnoreForeverManual,
                      title: const Text(
                        'При ручной проверке игнорировать отметку «Больше не спрашивать»',
                      ),
                      subtitle: const Text(
                        'Проверять также таблицы, для которых ранее отключили предложения. '
                        'Сами сохранённые отметки не удаляются.',
                      ),
                      onChanged: (value) => setState(
                        () => _descriptionIgnoreForeverManual = value ?? false,
                      ),
                    ),
                    const Divider(height: 28),
                    const Text(
                      'Хранилище данных',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Единый каталог пользовательских данных: база SQLite, профили подключений, настройки приложения и локальные метаданные. Для переноса используйте кнопку справа.',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _directoryController,
                            decoration: const InputDecoration(
                              isDense: true,
                              labelText: 'Каталог данных приложения',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: OutlinedButton.icon(
                            onPressed: _pickDataDirectory,
                            icon: const Icon(Icons.folder_open_outlined),
                            label: const Text('Обзор...'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: FilledButton.icon(
                            onPressed: _directoryChangeQueued
                                ? null
                                : _moveDataDirectory,
                            icon: const Icon(Icons.drive_file_move_outline),
                            label: const Text('Перенести в другой каталог'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () => _createBackup(queriesOnly: false),
                          icon: const Icon(Icons.archive_outlined),
                          label: const Text('Сделать полный бэкап'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => _createBackup(queriesOnly: true),
                          icon: const Icon(Icons.code),
                          label: const Text('Бэкап только запросов'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _restoreBackup,
                          icon: const Icon(Icons.settings_backup_restore),
                          label: const Text('Восстановить из бэкапа'),
                        ),
                      ],
                    ),
                    if (_directoryChangeQueued)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          'Перенос всего хранилища запланирован. Исходный каталог останется резервной копией.',
                          style: TextStyle(
                            color: scheme.primary,
                            fontSize: 12,
                          ),
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}
