import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_visual_tokens.dart';
import 'app_icon_button.dart';
import 'focusable_interactive_control.dart';
import 'live_status_region.dart';

/// Shared keyboard- and single-pointer-accessible wrapper around
/// [InteractiveViewer].
///
/// Satisfies WCAG 2.2 SC 2.1.1 (Keyboard) and SC 2.5.7 (Dragging Movements) by
/// pairing a managed [TransformationController] with:
/// - Subtree-scoped keyboard controls (`+`/`=` zoom in, `-` zoom out, `0`
///   reset, `Arrow` keys pan, `Shift+Arrow` large pan, and `Escape` when
///   [onClose] is provided).
/// - A compact single-pointer pan-and-zoom control bar (up, down, left, right,
///   zoom out, zoom percentage/reset, zoom in, plus optional fit and close
///   buttons).
/// - Explicit semantics and a throttled [LiveStatusRegion] announcing zoom
///   percentage changes without re-announcing button chrome.
class AccessibleInteractiveViewer extends StatefulWidget {
  final Widget? child;
  final Widget Function(BuildContext context, Size viewportSize)? childBuilder;
  final TransformationController? controller;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool constrained;
  final double minScale;
  final double maxScale;
  final double zoomStep;
  final double panStep;
  final double largePanStep;
  final EdgeInsets boundaryMargin;
  final bool autoFitOnFirstLayout;
  final void Function(TransformationController controller, Size viewportSize)?
  onFitToViewport;
  final void Function(TransformationController controller, Size viewportSize)?
  onReset;
  final VoidCallback? onClose;
  final String semanticLabel;
  final String closeSemanticLabel;
  final Key? zoomOutKey;
  final Key? zoomResetKey;
  final Key? zoomInKey;
  final Key? zoomFitKey;
  final Key? panUpKey;
  final Key? panDownKey;
  final Key? panLeftKey;
  final Key? panRightKey;
  final Key? closeKey;

  const AccessibleInteractiveViewer({
    super.key,
    this.child,
    this.childBuilder,
    this.controller,
    this.focusNode,
    this.autofocus = false,
    this.constrained = true,
    this.minScale = 0.5,
    this.maxScale = 4.0,
    this.zoomStep = 0.25,
    this.panStep = 48.0,
    this.largePanStep = 144.0,
    this.boundaryMargin = const EdgeInsets.all(80),
    this.autoFitOnFirstLayout = false,
    this.onFitToViewport,
    this.onReset,
    this.onClose,
    this.semanticLabel = '可缩放和平移视图',
    this.closeSemanticLabel = '关闭',
    this.zoomOutKey,
    this.zoomResetKey,
    this.zoomInKey,
    this.zoomFitKey,
    this.panUpKey,
    this.panDownKey,
    this.panLeftKey,
    this.panRightKey,
    this.closeKey,
  }) : assert(
         child != null || childBuilder != null,
         'AccessibleInteractiveViewer requires either child or childBuilder.',
       );

  @override
  State<AccessibleInteractiveViewer> createState() =>
      _AccessibleInteractiveViewerState();
}

class _AccessibleInteractiveViewerState
    extends State<AccessibleInteractiveViewer> {
  TransformationController? _ownedController;
  FocusNode? _ownedFocusNode;
  final ValueNotifier<double> _zoomNotifier = ValueNotifier<double>(1.0);
  Size? _viewportSize;
  bool _didAutoFit = false;
  bool _viewportFocused = false;

  TransformationController get _controller =>
      widget.controller ?? _ownedController!;

  FocusNode get _focusNode => widget.focusNode ?? _ownedFocusNode!;

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) {
      _ownedController = TransformationController();
    }
    if (widget.focusNode == null) {
      _ownedFocusNode = FocusNode(debugLabel: 'accessibleInteractiveViewer');
    }
    _controller.addListener(_handleTransformChanged);
    _syncZoomFromController(notify: false);
  }

  @override
  void didUpdateWidget(covariant AccessibleInteractiveViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      (oldWidget.controller ?? _ownedController)?.removeListener(
        _handleTransformChanged,
      );
      if (widget.controller == null && _ownedController == null) {
        _ownedController = TransformationController();
      } else if (widget.controller != null && _ownedController != null) {
        _ownedController!.dispose();
        _ownedController = null;
      }
      _controller.addListener(_handleTransformChanged);
      _syncZoomFromController(notify: true);
    }
    if (oldWidget.focusNode != widget.focusNode) {
      if (widget.focusNode == null && _ownedFocusNode == null) {
        _ownedFocusNode = FocusNode(debugLabel: 'accessibleInteractiveViewer');
      } else if (widget.focusNode != null && _ownedFocusNode != null) {
        _ownedFocusNode!.dispose();
        _ownedFocusNode = null;
      }
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_handleTransformChanged);
    _ownedController?.dispose();
    _ownedFocusNode?.dispose();
    _zoomNotifier.dispose();
    super.dispose();
  }

  double _currentScale() {
    final m = _controller.value.storage;
    return math
        .sqrt(m[0] * m[0] + m[1] * m[1])
        .clamp(widget.minScale, widget.maxScale);
  }

  void _syncZoomFromController({required bool notify}) {
    final nextZoom = _currentScale();
    if (!notify) {
      _zoomNotifier.value = nextZoom;
      return;
    }
    if ((nextZoom - _zoomNotifier.value).abs() >= 0.005 && mounted) {
      _zoomNotifier.value = nextZoom;
    }
  }

  void _handleTransformChanged() {
    _syncZoomFromController(notify: true);
  }

  void _setZoom(double targetZoom) {
    final clamped = targetZoom.clamp(widget.minScale, widget.maxScale);
    final current = _controller.value;
    final currentScale = math.sqrt(
      current.storage[0] * current.storage[0] +
          current.storage[1] * current.storage[1],
    );
    final viewport = _viewportSize;
    if (viewport != null &&
        viewport.width > 0 &&
        viewport.height > 0 &&
        currentScale > 0) {
      final centerX = viewport.width / 2;
      final centerY = viewport.height / 2;
      final sceneX = (centerX - current.storage[12]) / currentScale;
      final sceneY = (centerY - current.storage[13]) / currentScale;
      final dx = centerX - sceneX * clamped;
      final dy = centerY - sceneY * clamped;
      _controller.value = Matrix4.diagonal3Values(clamped, clamped, 1.0)
        ..setTranslationRaw(dx, dy, 0.0);
      return;
    }
    _controller.value = Matrix4.diagonal3Values(clamped, clamped, 1.0)
      ..setTranslationRaw(current.storage[12], current.storage[13], 0.0);
  }

  void _zoomIn() => _setZoom(_currentScale() + widget.zoomStep);

  void _zoomOut() => _setZoom(_currentScale() - widget.zoomStep);

  void _resetZoom() {
    final viewport = _viewportSize ?? Size.zero;
    if (widget.onReset != null) {
      widget.onReset!(_controller, viewport);
    } else {
      _controller.value = Matrix4.identity();
    }
  }

  void _fitToViewport() {
    final fit = widget.onFitToViewport;
    if (fit == null) return;
    fit(_controller, _viewportSize ?? Size.zero);
  }

  void _panBy(double dx, double dy) {
    final current = _controller.value;
    final scale = math.sqrt(
      current.storage[0] * current.storage[0] +
          current.storage[1] * current.storage[1],
    );
    final safeScale = scale > 0 ? scale : 1.0;
    final nextDx = current.storage[12] + dx;
    final nextDy = current.storage[13] + dy;
    _controller.value = Matrix4.diagonal3Values(safeScale, safeScale, 1.0)
      ..setTranslationRaw(nextDx, nextDy, 0.0);
  }

  bool _isPrimaryFocusInEditableText() {
    final primaryContext = FocusManager.instance.primaryFocus?.context;
    if (primaryContext == null) return false;
    if (primaryContext.widget is EditableText) return true;
    return primaryContext.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (_isPrimaryFocusInEditableText()) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    final char = event.character;

    if (key == LogicalKeyboardKey.escape) {
      if (widget.onClose != null) {
        widget.onClose!.call();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.add ||
        key == LogicalKeyboardKey.numpadAdd ||
        key == LogicalKeyboardKey.equal ||
        char == '+') {
      _zoomIn();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.minus ||
        key == LogicalKeyboardKey.numpadSubtract ||
        char == '-') {
      _zoomOut();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.digit0 ||
        key == LogicalKeyboardKey.numpad0 ||
        char == '0') {
      _resetZoom();
      return KeyEventResult.handled;
    }

    final step = keyboard.isShiftPressed ? widget.largePanStep : widget.panStep;
    if (key == LogicalKeyboardKey.arrowUp) {
      _panBy(0, step);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _panBy(0, -step);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _panBy(step, 0);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _panBy(-step, 0);
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return Focus(
      focusNode: _focusNode,
      autofocus: widget.autofocus,
      onKeyEvent: _handleKeyEvent,
      onFocusChange: (hasFocus) {
        final primaryFocused = _focusNode.hasPrimaryFocus;
        if (_viewportFocused != primaryFocused && mounted) {
          setState(() => _viewportFocused = primaryFocused);
        }
      },
      child: Semantics(
        container: true,
        label: widget.semanticLabel,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: _viewportFocused
              ? FocusableInteractiveControl.focusRingDecoration(
                  context,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                )
              : const BoxDecoration(),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final hasFiniteW = constraints.maxWidth.isFinite;
              final hasFiniteH = constraints.maxHeight.isFinite;
              final viewportSize = Size(
                hasFiniteW ? constraints.maxWidth : 0,
                hasFiniteH ? constraints.maxHeight : 0,
              );
              if (viewportSize.width > 0 && viewportSize.height > 0) {
                _viewportSize = viewportSize;
                if (widget.autoFitOnFirstLayout &&
                    !_didAutoFit &&
                    widget.onFitToViewport != null) {
                  _didAutoFit = true;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) {
                      _fitToViewport();
                    }
                  });
                }
              }

              final content = widget.childBuilder != null
                  ? widget.childBuilder!(context, viewportSize)
                  : widget.child!;

              final viewer = InteractiveViewer(
                transformationController: _controller,
                constrained: widget.constrained,
                minScale: widget.minScale,
                maxScale: widget.maxScale,
                boundaryMargin: widget.boundaryMargin,
                child: content,
              );

              return Stack(
                fit: hasFiniteW && hasFiniteH
                    ? StackFit.expand
                    : StackFit.loose,
                children: [
                  ClipRect(child: viewer),
                  if (widget.onClose != null)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: tokens.elevated,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusSm,
                          ),
                          border: Border.all(color: tokens.borderSubtle),
                          boxShadow: tokens.popoverShadow,
                        ),
                        child: AppIconButton.compact(
                          key: widget.closeKey,
                          semanticLabel: widget.closeSemanticLabel,
                          tooltip: '${widget.closeSemanticLabel} (Esc)',
                          onPress: widget.onClose,
                          padding: const EdgeInsets.all(5),
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusSm,
                          ),
                          child: Icon(
                            LucideIcons.x,
                            size: 14,
                            color: tokens.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    left: 8,
                    right: 8,
                    bottom: 8,
                    child: Align(
                      alignment: Alignment.bottomRight,
                      child: ValueListenableBuilder<double>(
                        valueListenable: _zoomNotifier,
                        builder: (context, zoom, _) {
                          final zoomPercent = (zoom * 100).round();
                          final canZoomOut = zoom > widget.minScale + 0.01;
                          final canZoomIn = zoom < widget.maxScale - 0.01;
                          return _ViewerControlBar(
                            zoomPercent: zoomPercent,
                            canZoomOut: canZoomOut,
                            canZoomIn: canZoomIn,
                            onPanUp: () => _panBy(0, widget.panStep),
                            onPanDown: () => _panBy(0, -widget.panStep),
                            onPanLeft: () => _panBy(widget.panStep, 0),
                            onPanRight: () => _panBy(-widget.panStep, 0),
                            onZoomOut: _zoomOut,
                            onReset: _resetZoom,
                            onZoomIn: _zoomIn,
                            onFit: widget.onFitToViewport != null
                                ? _fitToViewport
                                : null,
                            panUpKey: widget.panUpKey,
                            panDownKey: widget.panDownKey,
                            panLeftKey: widget.panLeftKey,
                            panRightKey: widget.panRightKey,
                            zoomOutKey: widget.zoomOutKey,
                            zoomResetKey: widget.zoomResetKey,
                            zoomInKey: widget.zoomInKey,
                            zoomFitKey: widget.zoomFitKey,
                          );
                        },
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _ViewerControlBar extends StatelessWidget {
  final int zoomPercent;
  final bool canZoomOut;
  final bool canZoomIn;
  final VoidCallback onPanUp;
  final VoidCallback onPanDown;
  final VoidCallback onPanLeft;
  final VoidCallback onPanRight;
  final VoidCallback onZoomOut;
  final VoidCallback onReset;
  final VoidCallback onZoomIn;
  final VoidCallback? onFit;
  final Key? panUpKey;
  final Key? panDownKey;
  final Key? panLeftKey;
  final Key? panRightKey;
  final Key? zoomOutKey;
  final Key? zoomResetKey;
  final Key? zoomInKey;
  final Key? zoomFitKey;

  const _ViewerControlBar({
    required this.zoomPercent,
    required this.canZoomOut,
    required this.canZoomIn,
    required this.onPanUp,
    required this.onPanDown,
    required this.onPanLeft,
    required this.onPanRight,
    required this.onZoomOut,
    required this.onReset,
    required this.onZoomIn,
    this.onFit,
    this.panUpKey,
    this.panDownKey,
    this.panLeftKey,
    this.panRightKey,
    this.zoomOutKey,
    this.zoomResetKey,
    this.zoomInKey,
    this.zoomFitKey,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        LiveStatusRegion(
          label: '缩放 $zoomPercent%',
          minInterval: const Duration(milliseconds: 250),
          child: const SizedBox.shrink(),
        ),
        Flexible(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _ControlPillGroup(
                  children: [
                    AppIconButton.compact(
                      key: panLeftKey,
                      semanticLabel: '向左平移',
                      tooltip: '向左平移 (←)',
                      onPress: onPanLeft,
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusXs,
                      ),
                      child: Icon(
                        LucideIcons.chevronLeft,
                        size: 12,
                        color: tokens.textSecondary,
                      ),
                    ),
                    _PillDivider(color: tokens.hairline),
                    AppIconButton.compact(
                      key: panUpKey,
                      semanticLabel: '向上平移',
                      tooltip: '向上平移 (↑)',
                      onPress: onPanUp,
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusXs,
                      ),
                      child: Icon(
                        LucideIcons.chevronUp,
                        size: 12,
                        color: tokens.textSecondary,
                      ),
                    ),
                    _PillDivider(color: tokens.hairline),
                    AppIconButton.compact(
                      key: panDownKey,
                      semanticLabel: '向下平移',
                      tooltip: '向下平移 (↓)',
                      onPress: onPanDown,
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusXs,
                      ),
                      child: Icon(
                        LucideIcons.chevronDown,
                        size: 12,
                        color: tokens.textSecondary,
                      ),
                    ),
                    _PillDivider(color: tokens.hairline),
                    AppIconButton.compact(
                      key: panRightKey,
                      semanticLabel: '向右平移',
                      tooltip: '向右平移 (→)',
                      onPress: onPanRight,
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusXs,
                      ),
                      child: Icon(
                        LucideIcons.chevronRight,
                        size: 12,
                        color: tokens.textSecondary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 6),
                _ControlPillGroup(
                  children: [
                    AppIconButton.compact(
                      key: zoomOutKey,
                      semanticLabel: '缩小',
                      tooltip: '缩小 (-)',
                      onPress: canZoomOut ? onZoomOut : null,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusXs,
                      ),
                      child: Icon(
                        LucideIcons.minus,
                        size: 11.5,
                        color: canZoomOut
                            ? tokens.textSecondary
                            : tokens.textTertiary,
                      ),
                    ),
                    _PillDivider(color: tokens.hairline),
                    _ViewerChipButton(
                      key: zoomResetKey,
                      semanticLabel: '重置缩放 $zoomPercent%',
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
                    _PillDivider(color: tokens.hairline),
                    AppIconButton.compact(
                      key: zoomInKey,
                      semanticLabel: '放大',
                      tooltip: '放大 (+)',
                      onPress: canZoomIn ? onZoomIn : null,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusXs,
                      ),
                      child: Icon(
                        LucideIcons.plus,
                        size: 11.5,
                        color: canZoomIn
                            ? tokens.textSecondary
                            : tokens.textTertiary,
                      ),
                    ),
                  ],
                ),
                if (onFit != null) ...[
                  const SizedBox(width: 6),
                  _ControlPillGroup(
                    children: [
                      _ViewerChipButton(
                        key: zoomFitKey,
                        semanticLabel: '适应窗口',
                        horizontalPadding: 8,
                        onTap: onFit!,
                        child: Text(
                          '适应',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: tokens.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ControlPillGroup extends StatelessWidget {
  final List<Widget> children;

  const _ControlPillGroup({required this.children});

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: tokens.elevated,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        border: Border.all(color: tokens.borderSubtle),
        boxShadow: tokens.popoverShadow,
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

class _PillDivider extends StatelessWidget {
  final Color color;

  const _PillDivider({required this.color});

  @override
  Widget build(BuildContext context) =>
      Container(width: 1, height: 14, color: color);
}

class _ViewerChipButton extends StatelessWidget {
  final String semanticLabel;
  final double horizontalPadding;
  final VoidCallback onTap;
  final Widget child;

  const _ViewerChipButton({
    super.key,
    required this.semanticLabel,
    this.horizontalPadding = 6,
    required this.onTap,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return FocusableInteractiveControl(
      enabled: true,
      semanticLabel: semanticLabel,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      onTap: onTap,
      builder: (context, hovered, _) => Container(
        constraints: const BoxConstraints(
          minWidth: AppVisualTokens.minTargetSize,
          minHeight: AppVisualTokens.minTargetSize,
        ),
        padding: EdgeInsets.symmetric(
          horizontal: horizontalPadding,
          vertical: 4,
        ),
        color: hovered ? tokens.hover : Colors.transparent,
        alignment: Alignment.center,
        child: child,
      ),
    );
  }
}
