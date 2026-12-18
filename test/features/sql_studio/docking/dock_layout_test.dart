import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_report_studio/features/sql_studio/docking/dock_layout.dart';

void main() {
  group('DockLayout', () {
    test('default layout contains all registered SQL Studio panels', () {
      final layout = DockLayout.defaults();

      expect(
        layout.panelIds,
        containsAll(['queryLibrary', 'sqlEditor', 'properties']),
      );
    });

    test('layout survives JSON round-trip including auto-hidden panels', () {
      final layout = DockLayout(
        DockLayout.defaults().root,
        autoHiddenPanels: const ['properties'],
      );

      final restored = DockLayout.decode(layout.encode());

      expect(restored.panelIds, layout.panelIds);
      expect(restored.autoHiddenPanels, ['properties']);
    });

    test('moving a panel to center creates a tab group', () {
      final layout = DockLayout.defaults().movePanel(
        'properties',
        'sqlEditor',
        DockSide.center,
      );

      expect(
        layout.panelIds,
        containsAll(['queryLibrary', 'sqlEditor', 'properties']),
      );
      expect(
        _findTabs(layout.root, 'sqlEditor')?.panels,
        ['sqlEditor', 'properties'],
      );
    });

    test('moving a panel to an edge creates a nested split', () {
      final layout = DockLayout.defaults().movePanel(
        'properties',
        'sqlEditor',
        DockSide.bottom,
      );

      expect(layout.panelIds, contains('properties'));
      expect(_findSplitContaining(layout.root, 'properties'), isNotNull);
    });

    test('a detached panel can be restored into a saved layout', () {
      const withoutProperties = DockLayout(
        DockSplit(
          axis: DockAxis.horizontal,
          ratio: .5,
          first: DockTabs(
            panels: ['queryLibrary'],
            activePanel: 'queryLibrary',
          ),
          second: DockTabs(
            panels: ['sqlEditor'],
            activePanel: 'sqlEditor',
          ),
        ),
      );

      final restored = withoutProperties.ensurePanel(
        'properties',
        'sqlEditor',
        DockSide.right,
      );

      expect(restored.panelIds, contains('properties'));
    });
  });
}

DockTabs? _findTabs(DockNode node, String panelId) {
  if (node is DockTabs) {
    return node.panels.contains(panelId) ? node : null;
  }
  final split = node as DockSplit;
  return _findTabs(split.first, panelId) ?? _findTabs(split.second, panelId);
}

DockSplit? _findSplitContaining(DockNode node, String panelId) {
  if (node is DockTabs) return null;
  final split = node as DockSplit;
  if (_findTabs(split.first, panelId) != null ||
      _findTabs(split.second, panelId) != null) {
    return split;
  }
  return _findSplitContaining(split.first, panelId) ??
      _findSplitContaining(split.second, panelId);
}
