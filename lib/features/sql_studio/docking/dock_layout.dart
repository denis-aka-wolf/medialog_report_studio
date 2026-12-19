import 'dart:convert';

enum DockAxis { horizontal, vertical }

enum DockSide { left, right, top, bottom, center }

sealed class DockNode {
  const DockNode();

  Map<String, Object?> toJson();

  factory DockNode.fromJson(Map<String, dynamic> json) {
    switch (json['type']) {
      case 'tabs':
        return DockTabs(
          panels: (json['panels'] as List? ?? const []).cast<String>(),
          activePanel: json['activePanel'] as String?,
        );
      case 'split':
        return DockSplit(
          axis: DockAxis.values.firstWhere(
            (value) => value.name == json['axis'],
            orElse: () => DockAxis.horizontal,
          ),
          ratio: (json['ratio'] as num?)?.toDouble() ?? .5,
          first: DockNode.fromJson(
            Map<String, dynamic>.from(json['first'] as Map),
          ),
          second: DockNode.fromJson(
            Map<String, dynamic>.from(json['second'] as Map),
          ),
        );
      default:
        throw const FormatException('Unknown docking node type.');
    }
  }

  static DockNode decode(String source) =>
      DockNode.fromJson(jsonDecode(source) as Map<String, dynamic>);

  String encode() => jsonEncode(toJson());
}

class DockTabs extends DockNode {
  const DockTabs({required this.panels, this.activePanel});

  final List<String> panels;
  final String? activePanel;

  String get selectedPanel =>
      panels.contains(activePanel) ? activePanel! : panels.first;

  @override
  Map<String, Object?> toJson() => {
        'type': 'tabs',
        'panels': panels,
        'activePanel': selectedPanel,
      };

  DockTabs copyWith({List<String>? panels, String? activePanel}) => DockTabs(
        panels: panels ?? this.panels,
        activePanel: activePanel ?? this.activePanel,
      );
}

class DockSplit extends DockNode {
  const DockSplit({
    required this.axis,
    required this.first,
    required this.second,
    this.ratio = .5,
  });

  final DockAxis axis;
  final double ratio;
  final DockNode first;
  final DockNode second;

  @override
  Map<String, Object?> toJson() => {
        'type': 'split',
        'axis': axis.name,
        'ratio': ratio.clamp(.12, .88),
        'first': first.toJson(),
        'second': second.toJson(),
      };

  DockSplit copyWith({
    DockAxis? axis,
    double? ratio,
    DockNode? first,
    DockNode? second,
  }) =>
      DockSplit(
        axis: axis ?? this.axis,
        ratio: ratio ?? this.ratio,
        first: first ?? this.first,
        second: second ?? this.second,
      );
}

class DockLayout {
  factory DockLayout.development() => DockLayout.defaults();

  factory DockLayout.analytics() => const DockLayout(
        DockSplit(
          axis: DockAxis.vertical,
          ratio: .68,
          first: DockSplit(
            axis: DockAxis.horizontal,
            ratio: .24,
            first: DockTabs(
              panels: ['queryLibrary'],
              activePanel: 'queryLibrary',
            ),
            second: DockTabs(
              panels: ['sqlEditor'],
              activePanel: 'sqlEditor',
            ),
          ),
          second: DockTabs(
            panels: ['properties'],
            activePanel: 'properties',
          ),
        ),
      );

  factory DockLayout.explorer() => const DockLayout(
        DockSplit(
          axis: DockAxis.horizontal,
          ratio: .36,
          first: DockTabs(
            panels: ['queryLibrary', 'properties'],
            activePanel: 'queryLibrary',
          ),
          second: DockTabs(
            panels: ['sqlEditor'],
            activePanel: 'sqlEditor',
          ),
        ),
      );

  factory DockLayout.defaults() => const DockLayout(
        DockSplit(
          axis: DockAxis.horizontal,
          ratio: .23,
          first:
              DockTabs(panels: ['queryLibrary'], activePanel: 'queryLibrary'),
          second: DockSplit(
            axis: DockAxis.horizontal,
            ratio: .76,
            first: DockTabs(panels: ['sqlEditor'], activePanel: 'sqlEditor'),
            second: DockTabs(
              panels: ['properties'],
              activePanel: 'properties',
            ),
          ),
        ),
      );

  const DockLayout(
    this.root, {
    this.autoHiddenPanels = const [],
  });

  final DockNode root;
  final List<String> autoHiddenPanels;

  factory DockLayout.fromJson(Map<String, dynamic> json) {
    final rootJson = json['root'] is Map
        ? Map<String, dynamic>.from(json['root'] as Map)
        : json;
    final hidden = (json['autoHiddenPanels'] as List? ?? const [])
        .whereType<String>()
        .toList();
    return DockLayout(
      DockNode.fromJson(rootJson),
      autoHiddenPanels: hidden,
    );
  }

  factory DockLayout.decode(String source) =>
      DockLayout.fromJson(jsonDecode(source) as Map<String, dynamic>);

  Map<String, Object?> toJson() => {
        'root': root.toJson(),
        'autoHiddenPanels': autoHiddenPanels,
      };
  String encode() => jsonEncode(toJson());

  Set<String> get panelIds {
    final result = <String>{};
    void visit(DockNode node) {
      if (node is DockTabs) {
        result.addAll(node.panels);
      } else if (node is DockSplit) {
        visit(node.first);
        visit(node.second);
      }
    }

    visit(root);
    return result;
  }

  DockLayout ensurePanel(String panelId, String targetPanelId, DockSide side) {
    if (panelIds.contains(panelId)) return this;
    return DockLayout(
      _insertPanel(root, panelId, targetPanelId, side),
      autoHiddenPanels: autoHiddenPanels.where((id) => id != panelId).toList(),
    );
  }

  DockLayout movePanel(String panelId, String targetPanelId, DockSide side) {
    if (panelId == targetPanelId || !panelIds.contains(panelId)) return this;
    final withoutSource = _removePanel(root, panelId);
    final targetRoot = withoutSource ?? DockTabs(panels: [panelId]);
    final next = _insertPanel(targetRoot, panelId, targetPanelId, side);
    return DockLayout(
      next,
      autoHiddenPanels: autoHiddenPanels.where((id) => id != panelId).toList(),
    );
  }

  static DockNode? _removePanel(DockNode node, String panelId) {
    if (node is DockTabs) {
      final panels = node.panels.where((id) => id != panelId).toList();
      if (panels.isEmpty) return null;
      return DockTabs(
        panels: panels,
        activePanel:
            node.activePanel == panelId ? panels.first : node.activePanel,
      );
    }
    final split = node as DockSplit;
    final first = _removePanel(split.first, panelId);
    final second = _removePanel(split.second, panelId);
    if (first == null) return second;
    if (second == null) return first;
    return split.copyWith(first: first, second: second);
  }

  static DockNode _insertPanel(
    DockNode node,
    String panelId,
    String targetPanelId,
    DockSide side,
  ) {
    if (node is DockTabs && node.panels.contains(targetPanelId)) {
      if (side == DockSide.center) {
        return DockTabs(
          panels: [...node.panels, panelId],
          activePanel: panelId,
        );
      }
      final target = DockTabs(panels: [panelId], activePanel: panelId);
      final horizontal = side == DockSide.left || side == DockSide.right;
      final before = side == DockSide.left || side == DockSide.top;
      return DockSplit(
        axis: horizontal ? DockAxis.horizontal : DockAxis.vertical,
        ratio: .5,
        first: before ? target : node,
        second: before ? node : target,
      );
    }
    if (node is DockSplit) {
      final first = _insertPanel(node.first, panelId, targetPanelId, side);
      if (!identical(first, node.first)) {
        return node.copyWith(first: first);
      }
      final second = _insertPanel(node.second, panelId, targetPanelId, side);
      if (!identical(second, node.second)) {
        return node.copyWith(second: second);
      }
    }
    return node;
  }
}
