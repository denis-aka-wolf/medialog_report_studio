import 'dart:async';
import 'dart:convert';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

class FloatingPanelWindowService {
  static Future<WindowController> open({
    required String panelId,
    required String title,
    required String mainWindowId,
    required Map<String, Object?> snapshot,
  }) async {
    final preferences = await SharedPreferences.getInstance();
    final key = 'sql_studio.floating.$panelId';
    final controller = await WindowController.create(
      WindowConfiguration(
        hiddenAtLaunch: true,
        arguments: jsonEncode({
          'windowType': 'sqlStudioFloatingPanel',
          'panelId': panelId,
          'title': title,
          'mainWindowId': mainWindowId,
          'snapshot': snapshot,
          'left': preferences.getDouble('$key.left'),
          'top': preferences.getDouble('$key.top'),
          'width': preferences.getDouble('$key.width') ?? 520,
          'height': preferences.getDouble('$key.height') ?? 620,
        }),
      ),
    );
    await controller.show();
    return controller;
  }

  static Map<String, dynamic>? decodeArguments(String source) {
    try {
      final value = jsonDecode(source);
      if (value is Map<String, dynamic> &&
          value['windowType'] == 'sqlStudioFloatingPanel') {
        return value;
      }
    } catch (_) {
      // The primary application window has no floating-panel arguments.
    }
    return null;
  }
}

class FloatingPanelWindowApp extends StatefulWidget {
  const FloatingPanelWindowApp({
    required this.arguments,
    super.key,
  });

  final Map<String, dynamic> arguments;

  @override
  State<FloatingPanelWindowApp> createState() => _FloatingPanelWindowAppState();
}

class _FloatingPanelWindowAppState extends State<FloatingPanelWindowApp>
    with WindowListener, ScreenListener {
  bool _returning = false;
  late Map<String, dynamic> _snapshot;

  String get _panelId => widget.arguments['panelId'] as String? ?? '';
  String get _mainWindowId => widget.arguments['mainWindowId'] as String? ?? '';

  @override
  void initState() {
    super.initState();
    _snapshot = Map<String, dynamic>.from(
      widget.arguments['snapshot'] as Map? ?? const {},
    );
    unawaited(_registerSnapshotHandler());
    windowManager.addListener(this);
    screenRetriever.addListener(this);
    unawaited(windowManager.setPreventClose(true));
  }

  Future<void> _registerSnapshotHandler() async {
    try {
      final controller = await WindowController.fromCurrentEngine();
      await controller.setWindowMethodHandler((call) async {
        if (call.method == 'updateSnapshot') {
          final next = Map<String, dynamic>.from(
            call.arguments as Map? ?? const {},
          );
          if (mounted) setState(() => _snapshot = next);
          return true;
        }
        if (call.method == 'closeFloatingPanel') {
          await windowManager.setPreventClose(false);
          await windowManager.close();
          return true;
        }
        return null;
      });
    } catch (_) {
      // The window remains usable with its initial snapshot.
    }
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    screenRetriever.removeListener(this);
    super.dispose();
  }

  Future<void> _returnToWorkspace() async {
    if (_returning) return;
    _returning = true;
    try {
      try {
        final position = await windowManager.getPosition();
        final size = await windowManager.getSize();
        final preferences = await SharedPreferences.getInstance();
        final key = 'sql_studio.floating.$_panelId';
        await preferences.setDouble('$key.left', position.dx);
        await preferences.setDouble('$key.top', position.dy);
        await preferences.setDouble('$key.width', size.width);
        await preferences.setDouble('$key.height', size.height);
      } catch (_) {
        // The panel can still be returned if bounds persistence fails.
      }
      final mainWindow = WindowController.fromWindowId(_mainWindowId);
      await mainWindow.invokeMethod('returnDockPanel', {'panelId': _panelId});
    } finally {
      await windowManager.setPreventClose(false);
      await windowManager.close();
    }
  }

  @override
  void onScreenEvent(String eventName) {
    unawaited(_recoverWindowIfDisplayChanged());
  }

  Future<void> _recoverWindowIfDisplayChanged() async {
    try {
      final position = await windowManager.getPosition();
      final size = await windowManager.getSize();
      final bounds = Rect.fromLTWH(
        position.dx,
        position.dy,
        size.width,
        size.height,
      );
      final displays = await screenRetriever.getAllDisplays();
      for (final display in displays) {
        final origin = display.visiblePosition ?? Offset.zero;
        final displaySize = display.visibleSize ?? display.size;
        final workArea = Rect.fromLTWH(
          origin.dx,
          origin.dy,
          displaySize.width,
          displaySize.height,
        );
        final visible = bounds.intersect(workArea);
        if (visible.width >= 160 && visible.height >= 80) return;
      }
      final primary = await screenRetriever.getPrimaryDisplay();
      final origin = primary.visiblePosition ?? Offset.zero;
      final displaySize = primary.visibleSize ?? primary.size;
      final left = (origin.dx + (displaySize.width - size.width) / 2)
          .clamp(
              origin.dx,
              origin.dx +
                  (displaySize.width - size.width).clamp(0, displaySize.width),
              )
          .toDouble();
      final top = (origin.dy + (displaySize.height - size.height) / 2)
          .clamp(
              origin.dy,
              origin.dy +
                  (displaySize.height - size.height)
                      .clamp(0, displaySize.height),
                      )
          .toDouble();
      await windowManager.setPosition(Offset(left, top));
    } catch (_) {
      // Keep the current position if display enumeration is unavailable.
    }
  }

  @override
  void onWindowClose() {
    unawaited(_returnToWorkspace());
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.arguments['title'] as String? ?? 'Панель SQL Studio';
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        appBar: AppBar(
          title: Text(title),
          actions: [
            IconButton(
              tooltip: 'Вернуть в основное окно',
              onPressed: _returnToWorkspace,
              icon: const Icon(Icons.dock),
            ),
          ],
        ),
        body: _FloatingPanelSnapshot(
          panelId: _panelId,
          snapshot: _snapshot,
        ),
      ),
    );
  }
}

class _FloatingPanelSnapshot extends StatelessWidget {
  const _FloatingPanelSnapshot({
    required this.panelId,
    required this.snapshot,
  });

  final String panelId;
  final Map<String, dynamic> snapshot;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final rows = <MapEntry<String, String>>[
      MapEntry('Панель', snapshot['panelTitle']?.toString() ?? panelId),
      MapEntry(
        'Документ',
        snapshot['documentTitle']?.toString() ?? 'Не выбран',
      ),
      MapEntry(
        'Подключение',
        snapshot['isConnected'] == true ? 'Активно' : 'Не установлено',
      ),
      MapEntry(
        'Активный раздел',
        snapshot['section']?.toString() ?? 'SQL Studio',
      ),
      if (panelId == 'queryLibrary')
        MapEntry('Открыто запросов', '${snapshot['openDocuments'] ?? 0}'),
      if (panelId == 'properties')
        MapEntry('Размер SQL', '${snapshot['sqlLength'] ?? 0} символов'),
    ];
    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Состояние панели',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 14),
                for (final row in rows) ...[
                  Text(
                    row.key,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    row.value,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  const SizedBox(height: 12),
                ],
              ],
            ),
          ),
        ),
        Text(
          'Это отдельное окно панели. Возврат выполняется кнопкой в заголовке '
          'или закрытием окна.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
        ),
      ],
    );
  }
}
