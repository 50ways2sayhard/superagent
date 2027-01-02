import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show PointMode;

import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../../core/widgets/accessible_hover_focus_popover.dart';
import '../../../core/widgets/accessible_interactive_viewer.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/status_indicators.dart';

/// Debug-only counter incremented when [PlanStepsGraphView] recomputes layout.
@visibleForTesting
int debugPlanStepsGraphLayoutCount = 0;

/// Debug-only counter incremented when the dot-grid background painter paints.
@visibleForTesting
int debugPlanStepsGraphDotGridPaintCount = 0;

/// Debug-only counter incremented when the edges painter paints.
@visibleForTesting
int debugPlanStepsGraphEdgePaintCount = 0;

/// Groups [steps] into topological layers based on their `dependsOn` edges
/// within the provided list. Layer 0 contains steps with no in-list
/// prerequisites; Layer k contains steps whose prerequisites are in layers < k.
/// Unknown external keys and self-loops are ignored. Any residual cycle is
/// placed safely in a final layer.
List<List<PlanStepView>> computePlanStepLayers(List<PlanStepView> steps) {
  if (steps.isEmpty) return const [];

  final sorted = List<PlanStepView>.from(steps)
    ..sort((a, b) => a.order.compareTo(b.order));
  final byKey = <String, PlanStepView>{};
  final orderIndex = <String, int>{};
  for (var i = 0; i < sorted.length; i++) {
    final s = sorted[i];
    byKey[s.stepKey] = s;
    orderIndex[s.stepKey] = i;
  }
  final inDegree = <String, int>{};
  final children = <String, List<String>>{};

  for (final s in sorted) {
    final validDeps = s.dependsOn
        .where((dep) => dep != s.stepKey && byKey.containsKey(dep))
        .toSet();
    inDegree[s.stepKey] = validDeps.length;
    for (final dep in validDeps) {
      (children[dep] ??= []).add(s.stepKey);
    }
  }

  final layers = <List<PlanStepView>>[];
  final placed = <String>{};
  var frontier = [
    for (final s in sorted)
      if ((inDegree[s.stepKey] ?? 0) == 0) s,
  ];

  while (frontier.isNotEmpty) {
    layers.add(frontier);
    for (final s in frontier) {
      placed.add(s.stepKey);
    }
    final nextKeys = <String>{};
    for (final s in frontier) {
      for (final childKey in children[s.stepKey] ?? const <String>[]) {
        final rem = (inDegree[childKey] ?? 1) - 1;
        inDegree[childKey] = rem;
        if (rem == 0 && !placed.contains(childKey)) {
          nextKeys.add(childKey);
        }
      }
    }
    if (nextKeys.isEmpty) {
      frontier = const [];
    } else {
      final nextFrontier = [for (final key in nextKeys) byKey[key]!];
      if (nextFrontier.length > 1) {
        nextFrontier.sort(
          (a, b) => orderIndex[a.stepKey]!.compareTo(orderIndex[b.stepKey]!),
        );
      }
      frontier = nextFrontier;
    }
  }

  final remaining = [
    for (final s in sorted)
      if (!placed.contains(s.stepKey)) s,
  ];
  if (remaining.isNotEmpty) {
    layers.add(remaining);
  }
  return layers;
}

/// Interactive left-to-right DAG visualization for [PlanStepView] dependencies.
/// Supports clicking nodes to inspect full details in an external detail panel,
/// hovering to highlight connected edges, and (when [fillAvailableSpace] is
/// enabled) full-viewport 2D pan/zoom with layer headers and dot-grid canvas.
class PlanStepsGraphView extends StatefulWidget {
  final List<PlanStepView> steps;
  final String? selectedStepKey;
  final ValueChanged<String>? onSelectStep;
  final VoidCallback? onTapBackground;
  final double? maxCanvasHeight;
  final bool fillAvailableSpace;

  const PlanStepsGraphView({
    super.key,
    required this.steps,
    this.selectedStepKey,
    this.onSelectStep,
    this.onTapBackground,
    this.maxCanvasHeight,
    this.fillAvailableSpace = false,
  });

  @override
  State<PlanStepsGraphView> createState() => _PlanStepsGraphViewState();
}

class _PlanGraphLayout {
  static const empty = _PlanGraphLayout(
    layers: [],
    nodeRects: {},
    stepByKey: {},
    layerHeaders: [],
    edges: [],
    adjacency: {},
    padX: 0,
    padY: 0,
    canvasWidth: 0,
    canvasHeight: 0,
  );

  final List<List<PlanStepView>> layers;
  final Map<String, Rect> nodeRects;
  final Map<String, PlanStepView> stepByKey;
  final List<({double x, int layerIndex})> layerHeaders;
  final List<({String from, String to})> edges;
  final Map<String, Set<String>> adjacency;
  final double padX;
  final double padY;
  final double canvasWidth;
  final double canvasHeight;

  const _PlanGraphLayout({
    required this.layers,
    required this.nodeRects,
    required this.stepByKey,
    required this.layerHeaders,
    required this.edges,
    required this.adjacency,
    required this.padX,
    required this.padY,
    required this.canvasWidth,
    required this.canvasHeight,
  });
}

class _PlanStepsGraphViewState extends State<PlanStepsGraphView> {
  static const double _nodeWidth = 180.0;
  static const double _nodeHeight = 68.0;
  static const double _colGap = 56.0;
  static const double _rowGap = 14.0;
  static const double _minZoom = 0.45;
  static const double _maxZoom = 1.5;

  final AccessiblePopoverGroup _popoverGroup = AccessiblePopoverGroup();
  late _PlanGraphLayout _layout;
  String? _hoveredStepKey;
  String? _focusedStepKey;
  Offset? _backgroundPointerDownPos;

  @override
  void initState() {
    super.initState();
    _layout = _computeLayout(
      widget.steps,
      fillAvailableSpace: widget.fillAvailableSpace,
    );
  }

  @override
  void didUpdateWidget(covariant PlanStepsGraphView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fillAvailableSpace != widget.fillAvailableSpace ||
        !listEquals(oldWidget.steps, widget.steps)) {
      _layout = _computeLayout(
        widget.steps,
        fillAvailableSpace: widget.fillAvailableSpace,
      );
      if (_hoveredStepKey != null &&
          !_layout.stepByKey.containsKey(_hoveredStepKey)) {
        _hoveredStepKey = null;
      }
      if (_focusedStepKey != null &&
          !_layout.stepByKey.containsKey(_focusedStepKey)) {
        _focusedStepKey = null;
      }
    }
  }

  @override
  void dispose() {
    super.dispose();
  }

  static _PlanGraphLayout _computeLayout(
    List<PlanStepView> steps, {
    required bool fillAvailableSpace,
  }) {
    assert(() {
      debugPlanStepsGraphLayoutCount++;
      return true;
    }());
    if (steps.isEmpty) return _PlanGraphLayout.empty;

    final padX = fillAvailableSpace ? 16.0 : 8.0;
    final padY = fillAvailableSpace ? 14.0 : 8.0;
    final layers = computePlanStepLayers(steps);
    final headerBandHeight = layers.length > 1 ? 24.0 : 0.0;
    final maxRows = layers.map((l) => l.length).reduce(math.max);
    final canvasWidth =
        padX * 2 +
        layers.length * _nodeWidth +
        math.max(0, layers.length - 1) * _colGap;
    final canvasHeight =
        padY * 2 +
        headerBandHeight +
        maxRows * _nodeHeight +
        math.max(0, maxRows - 1) * _rowGap;

    final nodeRects = <String, Rect>{};
    final stepByKey = <String, PlanStepView>{};
    final layerHeaders = <({double x, int layerIndex})>[];
    final startY = padY + headerBandHeight;
    for (var col = 0; col < layers.length; col++) {
      final column = layers[col];
      final x = padX + col * (_nodeWidth + _colGap);
      if (headerBandHeight > 0) {
        layerHeaders.add((x: x, layerIndex: col + 1));
      }
      for (var row = 0; row < column.length; row++) {
        final step = column[row];
        final y = startY + row * (_nodeHeight + _rowGap);
        nodeRects[step.stepKey] = Rect.fromLTWH(x, y, _nodeWidth, _nodeHeight);
        stepByKey[step.stepKey] = step;
      }
    }

    final edges = <({String from, String to})>[];
    final adjacency = <String, Set<String>>{};
    for (final step in steps) {
      if (!nodeRects.containsKey(step.stepKey)) continue;
      for (final dep in step.dependsOn) {
        if (dep != step.stepKey && nodeRects.containsKey(dep)) {
          edges.add((from: dep, to: step.stepKey));
          (adjacency[dep] ??= <String>{}).add(step.stepKey);
          (adjacency[step.stepKey] ??= <String>{}).add(dep);
        }
      }
    }

    return _PlanGraphLayout(
      layers: layers,
      nodeRects: nodeRects,
      stepByKey: stepByKey,
      layerHeaders: layerHeaders,
      edges: edges,
      adjacency: adjacency,
      padX: padX,
      padY: padY,
      canvasWidth: canvasWidth,
      canvasHeight: canvasHeight,
    );
  }

  void _fitToViewport(
    TransformationController controller,
    Size viewport,
    double canvasWidth,
    double canvasHeight,
  ) {
    if (viewport.width <= 32 || viewport.height <= 32) {
      controller.value = Matrix4.identity();
      return;
    }
    final scaleX = (viewport.width - 24) / canvasWidth;
    final scaleY = (viewport.height - 24) / canvasHeight;
    final fitScale = math.min(scaleX, scaleY).clamp(_minZoom, 1.0);
    final dx = math.max(0.0, (viewport.width - canvasWidth * fitScale) / 2);
    final dy = math.max(0.0, (viewport.height - canvasHeight * fitScale) / 2);
    controller.value = Matrix4.diagonal3Values(fitScale, fitScale, 1.0)
      ..setTranslationRaw(dx, dy, 0.0);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.steps.isEmpty) return const SizedBox.shrink();

    final theme = context.theme;
    final tokens = context.visualTokens;
    final layout = _layout;
    final layers = layout.layers;
    final padY = layout.padY;
    final canvasWidth = layout.canvasWidth;
    final canvasHeight = layout.canvasHeight;
    final nodeRects = layout.nodeRects;
    final stepByKey = layout.stepByKey;
    final layerHeaders = layout.layerHeaders;
    final edges = layout.edges;

    final hoveredKey = _hoveredStepKey;
    final focusedKey = _focusedStepKey;
    final inspectedKey = hoveredKey ?? focusedKey;
    final activeKey = inspectedKey ?? widget.selectedStepKey;
    // Hoist to a non-nullable local before `buildGraphStack`'s loop: Dart
    // 3.13.7 AOT LICM otherwise hoists chained dereferences into the loop
    // preheader ahead of a `!= null` guard, storing garbage in a GC stack slot.
    final activeNeighbors = activeKey != null
        ? (layout.adjacency[activeKey] ?? const <String>{})
        : const <String>{};
    final selectable = widget.onSelectStep != null;

    Widget buildGraphStack({
      required double width,
      required double height,
      required bool showGrid,
    }) {
      return SizedBox(
        width: width,
        height: height,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            if (showGrid)
              Positioned.fill(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _DotGridPainter(dotColor: tokens.hairline),
                  ),
                ),
              ),
            Positioned.fill(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _StepGraphEdgesPainter(
                    edges: edges,
                    nodeRects: nodeRects,
                    activeStepKey: activeKey,
                    defaultColor: tokens.hairline,
                    dimmedColor: Color.lerp(
                      tokens.hairline,
                      tokens.canvas,
                      0.7,
                    )!,
                    highlightColor: theme.colors.primary,
                  ),
                ),
              ),
            ),
            if (showGrid && widget.onTapBackground != null)
              Positioned.fill(
                key: const ValueKey<String>('graph.backgroundDismiss'),
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (event) {
                    _backgroundPointerDownPos = event.position;
                  },
                  onPointerUp: (event) {
                    final down = _backgroundPointerDownPos;
                    _backgroundPointerDownPos = null;
                    if (down != null &&
                        (event.position - down).distance < 8.0) {
                      widget.onTapBackground?.call();
                    }
                  },
                  onPointerCancel: (_) {
                    _backgroundPointerDownPos = null;
                  },
                  child: const SizedBox.expand(),
                ),
              ),
            for (final header in layerHeaders)
              Positioned(
                key: ValueKey<String>('graph.layerHeader.${header.layerIndex}'),
                left: header.x + 2,
                top: padY,
                child: Text(
                  '第 ${header.layerIndex} 层',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w500,
                    color: tokens.textTertiary,
                    height: 1.2,
                  ),
                ),
              ),
            for (final entry in nodeRects.entries)
              Positioned.fromRect(
                key: ValueKey<String>('graph.stepNode.${entry.key}'),
                rect: entry.value,
                child: _buildStepNode(
                  context,
                  stepByKey[entry.key]!,
                  isSelected: widget.selectedStepKey == entry.key,
                  isHovered: inspectedKey == entry.key,
                  isAdjacent:
                      activeNeighbors.isNotEmpty &&
                      activeNeighbors.contains(entry.key),
                  selectable: selectable,
                ),
              ),
          ],
        ),
      );
    }

    late final Widget graphBody;
    if (widget.fillAvailableSpace) {
      graphBody = Expanded(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          child: AccessibleInteractiveViewer(
            key: const Key('plans.detail.stepsGraph.viewer'),
            constrained: false,
            minScale: _minZoom,
            maxScale: _maxZoom,
            zoomStep: 0.15,
            boundaryMargin: const EdgeInsets.all(120),
            semanticLabel: '步骤依赖关系图画布',
            zoomOutKey: const Key('plans.detail.stepsGraph.zoomOut'),
            zoomResetKey: const Key('plans.detail.stepsGraph.zoomReset'),
            zoomInKey: const Key('plans.detail.stepsGraph.zoomIn'),
            zoomFitKey: const Key('plans.detail.stepsGraph.zoomFit'),
            panUpKey: const Key('plans.detail.stepsGraph.panUp'),
            panDownKey: const Key('plans.detail.stepsGraph.panDown'),
            panLeftKey: const Key('plans.detail.stepsGraph.panLeft'),
            panRightKey: const Key('plans.detail.stepsGraph.panRight'),
            onFitToViewport: (controller, viewport) =>
                _fitToViewport(controller, viewport, canvasWidth, canvasHeight),
            childBuilder: (ctx, viewportSize) {
              final vw = viewportSize.width > 0
                  ? viewportSize.width
                  : canvasWidth;
              final vh = viewportSize.height > 0
                  ? viewportSize.height
                  : canvasHeight;
              final contentWidth = math.max(canvasWidth + 48, vw);
              final contentHeight = math.max(canvasHeight + 48, vh);
              return buildGraphStack(
                width: contentWidth,
                height: contentHeight,
                showGrid: true,
              );
            },
          ),
        ),
      );
    } else {
      Widget canvas = SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: buildGraphStack(
          width: canvasWidth,
          height: canvasHeight,
          showGrid: false,
        ),
      );
      if (widget.maxCanvasHeight != null &&
          canvasHeight > widget.maxCanvasHeight!) {
        canvas = ConstrainedBox(
          constraints: BoxConstraints(maxHeight: widget.maxCanvasHeight!),
          child: SingleChildScrollView(
            scrollDirection: Axis.vertical,
            child: canvas,
          ),
        );
      }
      graphBody = canvas;
    }

    return Container(
      key: const Key('plans.detail.stepsGraph'),
      padding: EdgeInsets.fromLTRB(
        12,
        10,
        12,
        widget.fillAvailableSpace ? 10 : 12,
      ),
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                LucideIcons.gitFork,
                size: 14,
                color: theme.colors.mutedForeground,
              ),
              const SizedBox(width: 6),
              Text(
                '步骤依赖关系图',
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  '共 ${widget.steps.length} 步 · ${layers.length} 层',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.mutedForeground,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                selectable ? '点击节点查看详情' : '悬浮或聚焦节点查看详情',
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.mutedForeground,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          graphBody,
        ],
      ),
    );
  }

  Widget _buildStepNode(
    BuildContext context,
    PlanStepView step, {
    required bool isSelected,
    required bool isHovered,
    required bool isAdjacent,
    required bool selectable,
  }) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isWorking = step.ticketPhase == TicketPhase.working;
    final borderColor = isSelected
        ? theme.colors.primary
        : isHovered
        ? (isWorking ? tokens.statusLive : theme.colors.primary)
        : isWorking
        ? tokens.statusLive
        : isAdjacent
        ? tokens.borderFocus
        : tokens.borderSubtle;
    final cardColor = isSelected
        ? tokens.active
        : isHovered
        ? tokens.hover
        : isWorking
        ? tokens.statusSuccessSurface
        : tokens.elevated;

    return FocusableInteractiveControl(
      enabled: true,
      focusableWhenReadOnly: true,
      button: selectable,
      disabledMouseCursor: SystemMouseCursors.basic,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
      selected: isSelected,
      onHoverChanged: (hovered) {
        if (hovered) {
          setState(() => _hoveredStepKey = step.stepKey);
        } else if (_hoveredStepKey == step.stepKey) {
          setState(() => _hoveredStepKey = null);
        }
      },
      onFocusChanged: (focused) {
        if (focused) {
          setState(() => _focusedStepKey = step.stepKey);
        } else if (_focusedStepKey == step.stepKey) {
          setState(() => _focusedStepKey = null);
        }
      },
      onTap: selectable
          ? () {
              _popoverGroup.hideAll();
              widget.onSelectStep?.call(step.stepKey);
            }
          : null,
      builder: (context, hovered, focused) => AccessibleHoverFocusPopover(
        key: Key('plans.detail.stepTooltip.${step.stepKey}'),
        group: _popoverGroup,
        triggerHovered: hovered,
        triggerFocused: focused,
        placement: AccessiblePopoverPlacement.bottom,
        spacing: 10,
        estimatedWidth: 360,
        estimatedHeight: 160,
        overlayBuilder: (ctx) => Material(
          color: Colors.transparent,
          child: Container(
            key: Key('plans.detail.stepTooltipOverlay.${step.stepKey}'),
            constraints: const BoxConstraints(maxWidth: 360),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: tokens.elevated,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
              border: Border.all(color: tokens.borderSubtle),
              boxShadow: tokens.popoverShadow,
            ),
            child: Text.rich(_buildTooltipMessage(theme, step)),
          ),
        ),
        child: AnimatedContainer(
          key: Key('plans.detail.stepNode.${step.stepKey}'),
          duration: FocusableInteractiveControl.transitionDuration(
            context,
            normal: const Duration(milliseconds: 120),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: cardColor,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
            border: Border.all(
              color: borderColor,
              width: isSelected
                  ? 1.8
                  : isHovered
                  ? 1.5
                  : isWorking
                  ? 1.25
                  : 1.0,
            ),
            boxShadow: isSelected ? tokens.cardShadow : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colors.secondary,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radius2xs,
                        ),
                      ),
                      child: Text(
                        step.stepKey,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.body.xs.copyWith(
                          fontWeight: FontWeight.w700,
                          fontSize: 10,
                        ),
                      ),
                    ),
                  ),
                  if (step.ticketPhase != null) ...[
                    const SizedBox(width: 5),
                    StatusDot(
                      tone: ticketPhaseStatusTone(step.ticketPhase!),
                      size: 7,
                      semanticLabel: step.ticketPhase!.label,
                    ),
                  ],
                  if (step.role != null) ...[
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        '@${step.role}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.body.xs.copyWith(
                          color: theme.colors.mutedForeground,
                          fontSize: 10,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              Text(
                step.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.typography.body.xs.copyWith(
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  TextSpan _buildTooltipMessage(AppThemeData theme, PlanStepView step) {
    final baseStyle = theme.typography.body.xs.copyWith(
      color: theme.colors.foreground,
      height: 1.45,
    );
    final mutedStyle = baseStyle.copyWith(color: theme.colors.mutedForeground);
    final children = <InlineSpan>[
      TextSpan(
        text: '[${step.stepKey}] ${step.title}',
        style: baseStyle.copyWith(fontWeight: FontWeight.w700),
      ),
    ];
    if (step.role != null && step.role!.isNotEmpty) {
      children.add(TextSpan(text: '\n执行角色：@${step.role}', style: mutedStyle));
    }
    if (step.ticketPhase != null) {
      final ticketSuffix = step.ticketId != null && step.ticketId!.isNotEmpty
          ? ' (${step.ticketId})'
          : '';
      children.add(
        TextSpan(
          text: '\n任务状态：${step.ticketPhase!.label}$ticketSuffix',
          style: mutedStyle,
        ),
      );
    }
    if (step.dependsOn.isNotEmpty) {
      children.add(
        TextSpan(
          text: '\n前置依赖：${step.dependsOn.join(', ')}',
          style: mutedStyle,
        ),
      );
    }
    if (step.description.trim().isNotEmpty) {
      children.add(
        TextSpan(text: '\n\n${step.description.trim()}', style: baseStyle),
      );
    }
    return TextSpan(style: baseStyle, children: children);
  }
}

class _StepGraphEdgesPainter extends CustomPainter {
  final List<({String from, String to})> edges;
  final Map<String, Rect> nodeRects;
  final String? activeStepKey;
  final Color defaultColor;
  final Color dimmedColor;
  final Color highlightColor;

  _StepGraphEdgesPainter({
    required this.edges,
    required this.nodeRects,
    required this.activeStepKey,
    required this.defaultColor,
    required this.dimmedColor,
    required this.highlightColor,
  });

  static const double _arrowLen = 7.0;
  static const double _arrowHalfWidth = 3.8;

  static void _appendEdge(
    Path strokePath,
    Path arrowPath,
    Rect fromRect,
    Rect toRect,
  ) {
    final start = Offset(fromRect.right, fromRect.center.dy);
    final end = Offset(toRect.left, toRect.center.dy);
    final curveEnd = Offset(end.dx - _arrowLen + 1, end.dy);

    final dx = (curveEnd.dx - start.dx).abs().clamp(20.0, 240.0);
    strokePath
      ..moveTo(start.dx, start.dy)
      ..cubicTo(
        start.dx + dx * 0.5,
        start.dy,
        curveEnd.dx - dx * 0.5,
        curveEnd.dy,
        curveEnd.dx,
        curveEnd.dy,
      );

    arrowPath
      ..moveTo(end.dx, end.dy)
      ..lineTo(end.dx - _arrowLen, end.dy - _arrowHalfWidth)
      ..lineTo(end.dx - _arrowLen, end.dy + _arrowHalfWidth)
      ..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    assert(() {
      debugPlanStepsGraphEdgePaintCount++;
      return true;
    }());
    if (edges.isEmpty) return;

    final activeKey = activeStepKey;
    if (activeKey == null) {
      final strokePath = Path();
      final arrowPath = Path();
      var hasEdges = false;
      for (final edge in edges) {
        final fromRect = nodeRects[edge.from];
        final toRect = nodeRects[edge.to];
        if (fromRect == null || toRect == null) continue;
        _appendEdge(strokePath, arrowPath, fromRect, toRect);
        hasEdges = true;
      }
      if (!hasEdges) return;
      canvas.drawPath(
        strokePath,
        Paint()
          ..color = defaultColor
          ..strokeWidth = 1.4
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawPath(
        arrowPath,
        Paint()
          ..color = defaultColor
          ..style = PaintingStyle.fill,
      );
      return;
    }

    final dimmedStrokePath = Path();
    final dimmedArrowPath = Path();
    final highlightStrokePath = Path();
    final highlightArrowPath = Path();
    var hasDimmed = false;
    var hasHighlighted = false;

    for (final edge in edges) {
      final fromRect = nodeRects[edge.from];
      final toRect = nodeRects[edge.to];
      if (fromRect == null || toRect == null) continue;
      if (edge.from == activeKey || edge.to == activeKey) {
        _appendEdge(highlightStrokePath, highlightArrowPath, fromRect, toRect);
        hasHighlighted = true;
      } else {
        _appendEdge(dimmedStrokePath, dimmedArrowPath, fromRect, toRect);
        hasDimmed = true;
      }
    }

    if (hasDimmed) {
      canvas.drawPath(
        dimmedStrokePath,
        Paint()
          ..color = dimmedColor
          ..strokeWidth = 1.4
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawPath(
        dimmedArrowPath,
        Paint()
          ..color = dimmedColor
          ..style = PaintingStyle.fill,
      );
    }
    if (hasHighlighted) {
      canvas.drawPath(
        highlightStrokePath,
        Paint()
          ..color = highlightColor
          ..strokeWidth = 2.0
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawPath(
        highlightArrowPath,
        Paint()
          ..color = highlightColor
          ..style = PaintingStyle.fill,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _StepGraphEdgesPainter oldDelegate) {
    return oldDelegate.activeStepKey != activeStepKey ||
        oldDelegate.edges != edges ||
        oldDelegate.nodeRects != nodeRects ||
        oldDelegate.defaultColor != defaultColor ||
        oldDelegate.dimmedColor != dimmedColor ||
        oldDelegate.highlightColor != highlightColor;
  }
}

class _DotGridPainter extends CustomPainter {
  final Color dotColor;

  const _DotGridPainter({required this.dotColor});

  static const double _spacing = 20.0;

  @override
  void paint(Canvas canvas, Size size) {
    assert(() {
      debugPlanStepsGraphDotGridPaintCount++;
      return true;
    }());
    const offset = _spacing * 0.5;
    if (size.width <= offset || size.height <= offset) return;

    final cols = ((size.width - offset) / _spacing).ceil();
    final rows = ((size.height - offset) / _spacing).ceil();
    if (cols <= 0 || rows <= 0) return;

    final coords = Float32List(cols * rows * 2);
    var idx = 0;
    for (var c = 0; c < cols; c++) {
      final x = offset + c * _spacing;
      for (var r = 0; r < rows; r++) {
        coords[idx++] = x;
        coords[idx++] = offset + r * _spacing;
      }
    }

    final paint = Paint()
      ..color = dotColor
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;
    canvas.drawRawPoints(PointMode.points, coords, paint);
  }

  @override
  bool shouldRepaint(covariant _DotGridPainter oldDelegate) =>
      oldDelegate.dotColor != dotColor;
}
