import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/status_indicators.dart';

/// Groups [steps] into topological layers based on their `dependsOn` edges
/// within the provided list. Layer 0 contains steps with no in-list
/// prerequisites; Layer k contains steps whose prerequisites are in layers < k.
/// Unknown external keys and self-loops are ignored. Any residual cycle is
/// placed safely in a final layer.
List<List<PlanStepView>> computePlanStepLayers(List<PlanStepView> steps) {
  if (steps.isEmpty) return const [];

  final sorted = List<PlanStepView>.from(steps)
    ..sort((a, b) => a.order.compareTo(b.order));
  final byKey = <String, PlanStepView>{for (final s in sorted) s.stepKey: s};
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
    frontier = [
      for (final s in sorted)
        if (nextKeys.contains(s.stepKey)) s,
    ];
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

class _PlanStepsGraphViewState extends State<PlanStepsGraphView> {
  static const double _nodeWidth = 180.0;
  static const double _nodeHeight = 68.0;
  static const double _colGap = 56.0;
  static const double _rowGap = 14.0;
  static const double _minZoom = 0.45;
  static const double _maxZoom = 1.5;

  final TransformationController _txController = TransformationController();
  double _zoom = 1.0;
  Size? _viewportSize;
  String? _hoveredStepKey;
  Offset? _backgroundPointerDownPos;

  @override
  void initState() {
    super.initState();
    _txController.addListener(_handleTransformChanged);
  }

  @override
  void dispose() {
    _txController.removeListener(_handleTransformChanged);
    _txController.dispose();
    super.dispose();
  }

  void _handleTransformChanged() {
    final m = _txController.value.storage;
    final nextZoom = math
        .sqrt(m[0] * m[0] + m[1] * m[1])
        .clamp(_minZoom, _maxZoom);
    if ((nextZoom - _zoom).abs() >= 0.005 && mounted) {
      setState(() => _zoom = nextZoom);
    }
  }

  void _setZoom(double targetZoom) {
    final clamped = targetZoom.clamp(_minZoom, _maxZoom);
    final cur = _txController.value;
    final dx = cur.storage[12];
    final dy = cur.storage[13];
    _txController.value = Matrix4.diagonal3Values(clamped, clamped, 1.0)
      ..setTranslationRaw(dx, dy, 0.0);
  }

  void _resetZoom() {
    _txController.value = Matrix4.identity();
  }

  void _fitToViewport(double canvasWidth, double canvasHeight) {
    final viewport = _viewportSize;
    if (viewport == null || viewport.width <= 32 || viewport.height <= 32) {
      _resetZoom();
      return;
    }
    final scaleX = (viewport.width - 24) / canvasWidth;
    final scaleY = (viewport.height - 24) / canvasHeight;
    final fitScale = math.min(scaleX, scaleY).clamp(_minZoom, 1.0);
    final dx = math.max(0.0, (viewport.width - canvasWidth * fitScale) / 2);
    final dy = math.max(0.0, (viewport.height - canvasHeight * fitScale) / 2);
    _txController.value = Matrix4.diagonal3Values(fitScale, fitScale, 1.0)
      ..setTranslationRaw(dx, dy, 0.0);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.steps.isEmpty) return const SizedBox.shrink();

    final theme = context.theme;
    final tokens = context.visualTokens;
    final padX = widget.fillAvailableSpace ? 16.0 : 8.0;
    final padY = widget.fillAvailableSpace ? 14.0 : 8.0;
    final layers = computePlanStepLayers(widget.steps);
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
    for (final step in widget.steps) {
      if (!nodeRects.containsKey(step.stepKey)) continue;
      for (final dep in step.dependsOn) {
        if (dep != step.stepKey && nodeRects.containsKey(dep)) {
          edges.add((from: dep, to: step.stepKey));
        }
      }
    }

    final hoveredKey = _hoveredStepKey;
    final activeKey = hoveredKey ?? widget.selectedStepKey;
    final activeStep = activeKey != null ? stepByKey[activeKey] : null;
    // Hoist to non-nullable locals before `buildGraphStack`'s loop: Dart 3.13.7
    // AOT LICM otherwise hoists `activeStep.dependsOn` into the loop preheader
    // ahead of `activeStep != null`, storing garbage from `[null + 0x37]` in a
    // GC stack slot.
    final hasActiveStep = activeStep != null;
    final activeDependsOn = activeStep?.dependsOn ?? const <String>[];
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
                child: CustomPaint(
                  painter: _DotGridPainter(dotColor: tokens.hairline),
                ),
              ),
            Positioned.fill(
              child: CustomPaint(
                painter: _StepGraphEdgesPainter(
                  edges: edges,
                  nodeRects: nodeRects,
                  activeStepKey: activeKey,
                  defaultColor: tokens.hairline,
                  dimmedColor: Color.lerp(tokens.hairline, tokens.canvas, 0.7)!,
                  highlightColor: theme.colors.primary,
                ),
              ),
            ),
            if (showGrid && widget.onTapBackground != null)
              Positioned.fill(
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
                rect: entry.value,
                child: _buildStepNode(
                  context,
                  stepByKey[entry.key]!,
                  isSelected: widget.selectedStepKey == entry.key,
                  isHovered: hoveredKey == entry.key,
                  isAdjacent:
                      hasActiveStep &&
                      activeKey != entry.key &&
                      (activeDependsOn.contains(entry.key) ||
                          stepByKey[entry.key]!.dependsOn.contains(activeKey)),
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
          borderRadius: BorderRadius.circular(8),
          child: LayoutBuilder(
            builder: (ctx, viewportConstraints) {
              final vw = viewportConstraints.maxWidth.isFinite
                  ? viewportConstraints.maxWidth
                  : canvasWidth;
              final vh = viewportConstraints.maxHeight.isFinite
                  ? viewportConstraints.maxHeight
                  : canvasHeight;
              _viewportSize = Size(vw, vh);
              final contentWidth = math.max(canvasWidth + 48, vw);
              final contentHeight = math.max(canvasHeight + 48, vh);
              return InteractiveViewer(
                transformationController: _txController,
                constrained: false,
                minScale: _minZoom,
                maxScale: _maxZoom,
                boundaryMargin: const EdgeInsets.all(120),
                child: buildGraphStack(
                  width: contentWidth,
                  height: contentHeight,
                  showGrid: true,
                ),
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
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                FLucideIcons.gitFork,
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
              if (widget.fillAvailableSpace) ...[
                _GraphZoomBar(
                  zoomPercent: (_zoom * 100).round(),
                  canZoomOut: _zoom > _minZoom + 0.01,
                  canZoomIn: _zoom < _maxZoom - 0.01,
                  onZoomOut: () => _setZoom(_zoom - 0.15),
                  onReset: _resetZoom,
                  onZoomIn: () => _setZoom(_zoom + 0.15),
                  onFit: () => _fitToViewport(canvasWidth, canvasHeight),
                ),
                const SizedBox(width: 10),
              ],
              Text(
                selectable ? '点击节点查看详情' : '悬浮节点查看详情',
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
    final phaseColor = _phaseDotColor(tokens, step.ticketPhase);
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
      enabled: selectable,
      disabledMouseCursor: SystemMouseCursors.basic,
      borderRadius: BorderRadius.circular(8),
      selected: isSelected,
      onHoverChanged: (hovered) {
        if (hovered) {
          setState(() => _hoveredStepKey = step.stepKey);
        } else if (_hoveredStepKey == step.stepKey) {
          setState(() => _hoveredStepKey = null);
        }
      },
      onTap: selectable ? () => widget.onSelectStep?.call(step.stepKey) : null,
      child: FTooltip(
        key: Key('plans.detail.stepTooltip.${step.stepKey}'),
        tipAnchor: Alignment.topCenter,
        childAnchor: Alignment.bottomCenter,
        spacing: const FPortalSpacing(10),
        arrow: null,
        style: .delta(
          hoverEnterDuration: const Duration(milliseconds: 120),
          padding: const .value(EdgeInsets.all(12)),
          decoration: .value(
            BoxDecoration(
              color: tokens.elevated,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: tokens.borderSubtle),
              boxShadow: tokens.popoverShadow,
            ),
          ),
        ),
        tipBuilder: (context, _) => ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Text.rich(_buildTooltipMessage(theme, step)),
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
            borderRadius: BorderRadius.circular(8),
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
                        borderRadius: BorderRadius.circular(4),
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
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: phaseColor,
                        boxShadow: isWorking
                            ? [
                                BoxShadow(
                                  color: tokens.statusSuccessBorder,
                                  blurRadius: 6,
                                ),
                              ]
                            : null,
                      ),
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

  TextSpan _buildTooltipMessage(FThemeData theme, PlanStepView step) {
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

  Color _phaseDotColor(AppVisualTokens tokens, TicketPhase? phase) {
    if (phase == null) return tokens.textTertiary;
    return statusToneColors(ticketPhaseStatusTone(phase), tokens).color;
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

  @override
  void paint(Canvas canvas, Size size) {
    for (final edge in edges) {
      final fromRect = nodeRects[edge.from];
      final toRect = nodeRects[edge.to];
      if (fromRect == null || toRect == null) continue;

      final isConnected =
          activeStepKey != null &&
          (edge.from == activeStepKey || edge.to == activeStepKey);
      final isDimmed = activeStepKey != null && !isConnected;

      final strokeColor = isConnected
          ? highlightColor
          : isDimmed
          ? dimmedColor
          : defaultColor;

      final strokePaint = Paint()
        ..color = strokeColor
        ..strokeWidth = isConnected ? 2.0 : 1.4
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;

      final start = Offset(fromRect.right, fromRect.center.dy);
      final end = Offset(toRect.left, toRect.center.dy);
      const arrowLen = 7.0;
      const arrowHalfWidth = 3.8;
      final curveEnd = Offset(end.dx - arrowLen + 1, end.dy);

      final dx = (curveEnd.dx - start.dx).abs().clamp(20.0, 240.0);
      final path = Path()
        ..moveTo(start.dx, start.dy)
        ..cubicTo(
          start.dx + dx * 0.5,
          start.dy,
          curveEnd.dx - dx * 0.5,
          curveEnd.dy,
          curveEnd.dx,
          curveEnd.dy,
        );
      canvas.drawPath(path, strokePaint);

      final arrowPaint = Paint()
        ..color = strokeColor
        ..style = PaintingStyle.fill;
      final arrowPath = Path()
        ..moveTo(end.dx, end.dy)
        ..lineTo(end.dx - arrowLen, end.dy - arrowHalfWidth)
        ..lineTo(end.dx - arrowLen, end.dy + arrowHalfWidth)
        ..close();
      canvas.drawPath(arrowPath, arrowPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _StepGraphEdgesPainter oldDelegate) {
    return oldDelegate.activeStepKey != activeStepKey ||
        oldDelegate.edges != edges ||
        oldDelegate.nodeRects != nodeRects ||
        oldDelegate.defaultColor != defaultColor ||
        oldDelegate.highlightColor != highlightColor;
  }
}

class _DotGridPainter extends CustomPainter {
  final Color dotColor;

  const _DotGridPainter({required this.dotColor});

  static const double _spacing = 20.0;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = dotColor
      ..style = PaintingStyle.fill;
    for (double x = _spacing * 0.5; x < size.width; x += _spacing) {
      for (double y = _spacing * 0.5; y < size.height; y += _spacing) {
        canvas.drawCircle(Offset(x, y), 1.0, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DotGridPainter oldDelegate) =>
      oldDelegate.dotColor != dotColor;
}

class _GraphZoomBar extends StatelessWidget {
  final int zoomPercent;
  final bool canZoomOut;
  final bool canZoomIn;
  final VoidCallback onZoomOut;
  final VoidCallback onReset;
  final VoidCallback onZoomIn;
  final VoidCallback onFit;

  const _GraphZoomBar({
    required this.zoomPercent,
    required this.canZoomOut,
    required this.canZoomIn,
    required this.onZoomOut,
    required this.onReset,
    required this.onZoomIn,
    required this.onFit,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: tokens.elevated,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _ZoomChipButton(
                key: const Key('plans.detail.stepsGraph.zoomOut'),
                enabled: canZoomOut,
                onTap: onZoomOut,
                child: Icon(
                  FLucideIcons.minus,
                  size: 11.5,
                  color: canZoomOut
                      ? tokens.textSecondary
                      : tokens.textTertiary,
                ),
              ),
              Container(width: 1, height: 14, color: tokens.hairline),
              _ZoomChipButton(
                key: const Key('plans.detail.stepsGraph.zoomReset'),
                enabled: true,
                horizontalPadding: 7,
                onTap: onReset,
                child: Text(
                  '$zoomPercent%',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: tokens.textSecondary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              Container(width: 1, height: 14, color: tokens.hairline),
              _ZoomChipButton(
                key: const Key('plans.detail.stepsGraph.zoomIn'),
                enabled: canZoomIn,
                onTap: onZoomIn,
                child: Icon(
                  FLucideIcons.plus,
                  size: 11.5,
                  color: canZoomIn ? tokens.textSecondary : tokens.textTertiary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 6),
        Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: tokens.elevated,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: _ZoomChipButton(
            key: const Key('plans.detail.stepsGraph.zoomFit'),
            enabled: true,
            horizontalPadding: 8,
            onTap: onFit,
            child: Text(
              '适应',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: tokens.textSecondary,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ZoomChipButton extends StatefulWidget {
  final bool enabled;
  final double horizontalPadding;
  final VoidCallback onTap;
  final Widget child;

  const _ZoomChipButton({
    super.key,
    required this.enabled,
    this.horizontalPadding = 6,
    required this.onTap,
    required this.child,
  });

  @override
  State<_ZoomChipButton> createState() => _ZoomChipButtonState();
}

class _ZoomChipButtonState extends State<_ZoomChipButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return FocusableInteractiveControl(
      enabled: widget.enabled,
      disabledMouseCursor: SystemMouseCursors.basic,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      onHoverChanged: (hovered) => setState(() => _hovered = hovered),
      onTap: widget.enabled ? widget.onTap : null,
      child: MinTargetBox(
        child: Container(
          constraints: const BoxConstraints(
            minWidth: AppVisualTokens.minTargetSize,
            minHeight: AppVisualTokens.minTargetSize,
          ),
          padding: EdgeInsets.symmetric(horizontal: widget.horizontalPadding),
          color: widget.enabled && _hovered ? tokens.hover : Colors.transparent,
          alignment: Alignment.center,
          child: widget.child,
        ),
      ),
    );
  }
}
