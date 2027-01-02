import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../theme/app_visual_tokens.dart';
import 'accessible_popover.dart';
import 'focusable_interactive_control.dart';

class _ResizePaneIntent extends Intent {
  final double delta;

  const _ResizePaneIntent(this.delta);
}

/// Shared accessible split-pane resize handle supporting both [Axis.horizontal]
/// (width resizing) and [Axis.vertical] (height resizing).
///
/// Combines:
/// - Pointer drag resizing (`onHorizontalDrag*` / `onVerticalDrag*`),
/// - Keyboard `Arrow` (`24px`) and `Shift+Arrow` (`48px`) shortcuts,
/// - `Semantics(slider: true)` with current value and increase/decrease actions
///   (WCAG 2.2 SC 4.1.2), and
/// - A tap-activated [SaMenu] offering single-pointer step and reset actions
///   without requiring dragging (WCAG 2.2 SC 2.5.7 / Technique G219).
class AccessiblePaneResizeHandle extends StatefulWidget {
  static const double defaultArrowStep = 24.0;
  static const double defaultShiftArrowStep = 48.0;

  final Key handleKey;
  final String menuKeyPrefix;
  final Axis axis;
  final String semanticLabel;
  final double currentSize;
  final double minSize;
  final double maxSize;
  final double defaultSize;
  final double arrowStep;
  final double shiftArrowStep;
  final AlignmentGeometry? menuAnchor;
  final AlignmentGeometry? childAnchor;
  final bool? alignEnd;
  final ValueChanged<double> onDragDelta;
  final VoidCallback? onDragEnd;
  final ValueChanged<double> onKeyboardDelta;
  final ValueChanged<double> onStepSize;
  final VoidCallback onResetSize;
  final Widget Function(
    BuildContext context,
    bool hovered,
    bool focused,
    bool dragging,
  )?
  childBuilder;

  const AccessiblePaneResizeHandle({
    super.key,
    required this.handleKey,
    required this.menuKeyPrefix,
    required this.axis,
    required this.semanticLabel,
    required this.currentSize,
    required this.minSize,
    required this.maxSize,
    required this.defaultSize,
    this.arrowStep = defaultArrowStep,
    this.shiftArrowStep = defaultShiftArrowStep,
    this.menuAnchor,
    this.childAnchor,
    this.alignEnd,
    required this.onDragDelta,
    this.onDragEnd,
    required this.onKeyboardDelta,
    required this.onStepSize,
    required this.onResetSize,
    this.childBuilder,
  });

  @override
  State<AccessiblePaneResizeHandle> createState() =>
      _AccessiblePaneResizeHandleState();
}

class _AccessiblePaneResizeHandleState
    extends State<AccessiblePaneResizeHandle> {
  late final FocusNode _focusNode;
  bool _hovered = false;
  bool _focused = false;
  bool _dragging = false;
  bool _dragUpdated = false;
  final SaPopoverController _menuController = SaPopoverController();

  void _finishDrag() {
    final shouldCommit = _dragging && _dragUpdated;
    if (_dragging) {
      setState(() => _dragging = false);
    }
    _dragUpdated = false;
    if (shouldCommit) {
      widget.onDragEnd?.call();
    }
  }

  @override
  void initState() {
    super.initState();
    _focusNode = FocusNode(debugLabel: widget.menuKeyPrefix);
  }

  @override
  void dispose() {
    _menuController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  bool _resolvedAlignEnd(BuildContext context) {
    final explicit = widget.alignEnd;
    if (explicit != null) return explicit;
    final anchor = widget.menuAnchor;
    if (anchor == null) return false;
    final resolved = anchor.resolve(
      Directionality.maybeOf(context) ?? TextDirection.ltr,
    );
    return resolved.x > 0;
  }

  Widget _buildDefaultChild(
    BuildContext context,
    AppVisualTokens tokens,
    bool active,
  ) {
    if (widget.axis == Axis.horizontal) {
      final indicatorColor = _focused
          ? tokens.borderFocus
          : _dragging
          ? Color.lerp(tokens.borderSubtle, tokens.borderFocus, 0.35)!
          : _hovered
          ? tokens.borderSubtle
          : Colors.transparent;
      // The enclosing Positioned fixes the >= 24px pointer target width; loosen
      // constraints via Center so the visual hairline does not stretch to the
      // full hit strip.
      return Center(
        child: AnimatedContainer(
          key: Key('${widget.menuKeyPrefix}.indicator'),
          duration: FocusableInteractiveControl.transitionDuration(
            context,
            normal: const Duration(milliseconds: 120),
          ),
          width: _focused ? 3 : (active ? 2 : 0),
          height: double.infinity,
          decoration: BoxDecoration(
            color: indicatorColor,
            borderRadius: _focused
                ? BorderRadius.circular(AppVisualTokens.radiusMicro)
                : BorderRadius.zero,
          ),
        ),
      );
    }

    Widget bar = Container(
      height: AppVisualTokens.minTargetSize,
      decoration: BoxDecoration(
        color: active ? tokens.hover : tokens.softCard,
        border: Border(bottom: BorderSide(color: tokens.hairline)),
      ),
      alignment: Alignment.center,
      child: Container(
        key: Key('${widget.menuKeyPrefix}.indicator'),
        width: 32,
        height: 3,
        decoration: BoxDecoration(
          color: _focused
              ? tokens.borderFocus
              : (active ? tokens.textSecondary : tokens.borderSubtle),
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusMicro),
        ),
      ),
    );
    if (_focused) {
      bar = DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: FocusableInteractiveControl.focusRingDecoration(
          context,
          borderRadius: BorderRadius.zero,
        ),
        child: bar,
      );
    }
    return bar;
  }

  @override
  Widget build(BuildContext context) {
    final isHorizontal = widget.axis == Axis.horizontal;
    final active = _hovered || _dragging || _focused;
    final tokens = context.visualTokens;
    final step = widget.arrowStep;
    final shiftStep = widget.shiftArrowStep;
    final canDecrease = widget.currentSize > widget.minSize + 0.5;
    final canIncrease = widget.currentSize < widget.maxSize - 0.5;
    final canReset = (widget.currentSize - widget.defaultSize).abs() >= 0.5;
    final increasedSize = (widget.currentSize + step).clamp(
      widget.minSize,
      widget.maxSize,
    );
    final decreasedSize = (widget.currentSize - step).clamp(
      widget.minSize,
      widget.maxSize,
    );

    final decreaseKey = isHorizontal
        ? Key('${widget.menuKeyPrefix}.narrower')
        : Key('${widget.menuKeyPrefix}.shorter');
    final increaseKey = isHorizontal
        ? Key('${widget.menuKeyPrefix}.wider')
        : Key('${widget.menuKeyPrefix}.taller');
    final decreaseLabel = isHorizontal
        ? '收窄 (-${step.round()}px)'
        : '降低 (-${step.round()}px)';
    final increaseLabel = isHorizontal
        ? '加宽 (+${step.round()}px)'
        : '增高 (+${step.round()}px)';

    final shortcuts = isHorizontal
        ? <ShortcutActivator, Intent>{
            const SingleActivator(LogicalKeyboardKey.arrowLeft):
                _ResizePaneIntent(-step),
            const SingleActivator(LogicalKeyboardKey.arrowRight):
                _ResizePaneIntent(step),
            const SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true):
                _ResizePaneIntent(-shiftStep),
            const SingleActivator(LogicalKeyboardKey.arrowRight, shift: true):
                _ResizePaneIntent(shiftStep),
          }
        : <ShortcutActivator, Intent>{
            const SingleActivator(LogicalKeyboardKey.arrowUp):
                _ResizePaneIntent(step),
            const SingleActivator(LogicalKeyboardKey.arrowDown):
                _ResizePaneIntent(-step),
            const SingleActivator(LogicalKeyboardKey.arrowUp, shift: true):
                _ResizePaneIntent(shiftStep),
            const SingleActivator(LogicalKeyboardKey.arrowDown, shift: true):
                _ResizePaneIntent(-shiftStep),
          };

    final childWidget =
        widget.childBuilder?.call(context, _hovered, _focused, _dragging) ??
        _buildDefaultChild(context, tokens, active);

    return AccessiblePopoverMenu(
      controller: _menuController,
      childFocusNode: _focusNode,
      alignEnd: _resolvedAlignEnd(context),
      popupGap: 6,
      entriesBuilder: (_) => <SaMenuEntry>[
        SaMenuItem(
          key: decreaseKey,
          enabled: canDecrease,
          icon: const Icon(LucideIcons.minus, size: 14),
          label: decreaseLabel,
          onSelected: () => widget.onStepSize(-step),
        ),
        SaMenuItem(
          key: increaseKey,
          enabled: canIncrease,
          icon: const Icon(LucideIcons.plus, size: 14),
          label: increaseLabel,
          onSelected: () => widget.onStepSize(step),
        ),
        SaMenuItem(
          key: Key('${widget.menuKeyPrefix}.reset'),
          enabled: canReset,
          icon: const Icon(LucideIcons.rotateCcw, size: 14),
          label: '恢复默认 (${widget.defaultSize.round()}px)',
          onSelected: widget.onResetSize,
        ),
      ],
      triggerBuilder: (context, expanded, triggerFocusNode, toggle) =>
          Semantics(
            key: widget.handleKey,
            container: true,
            slider: true,
            expanded: expanded,
            label: widget.semanticLabel,
            value: '${widget.currentSize.round()}px',
            increasedValue: canIncrease ? '${increasedSize.round()}px' : null,
            decreasedValue: canDecrease ? '${decreasedSize.round()}px' : null,
            onIncrease: canIncrease ? () => widget.onStepSize(step) : null,
            onDecrease: canDecrease ? () => widget.onStepSize(-step) : null,
            child: FocusableActionDetector(
              focusNode: triggerFocusNode,
              mouseCursor: isHorizontal
                  ? SystemMouseCursors.resizeColumn
                  : SystemMouseCursors.resizeRow,
              onShowHoverHighlight: (v) {
                if (_hovered != v && mounted) setState(() => _hovered = v);
              },
              onShowFocusHighlight: (v) {
                if (_focused != v && mounted) setState(() => _focused = v);
              },
              shortcuts: shortcuts,
              actions: <Type, Action<Intent>>{
                _ResizePaneIntent: CallbackAction<_ResizePaneIntent>(
                  onInvoke: (intent) {
                    widget.onKeyboardDelta(intent.delta);
                    return null;
                  },
                ),
                ActivateIntent: CallbackAction<ActivateIntent>(
                  onInvoke: (_) {
                    toggle();
                    return null;
                  },
                ),
                ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
                  onInvoke: (_) {
                    toggle();
                    return null;
                  },
                ),
              },
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: toggle,
                onHorizontalDragStart: isHorizontal
                    ? (_) {
                        _menuController.hide();
                        _dragUpdated = false;
                        setState(() => _dragging = true);
                      }
                    : null,
                onHorizontalDragUpdate: isHorizontal
                    ? (d) {
                        _dragUpdated = true;
                        widget.onDragDelta(d.delta.dx);
                      }
                    : null,
                onHorizontalDragEnd: isHorizontal ? (_) => _finishDrag() : null,
                onHorizontalDragCancel: isHorizontal ? _finishDrag : null,
                onVerticalDragStart: !isHorizontal
                    ? (_) {
                        _menuController.hide();
                        _dragUpdated = false;
                        setState(() => _dragging = true);
                      }
                    : null,
                onVerticalDragUpdate: !isHorizontal
                    ? (d) {
                        _dragUpdated = true;
                        widget.onDragDelta(d.delta.dy);
                      }
                    : null,
                onVerticalDragEnd: !isHorizontal ? (_) => _finishDrag() : null,
                onVerticalDragCancel: !isHorizontal ? _finishDrag : null,
                child: childWidget,
              ),
            ),
          ),
    );
  }
}
