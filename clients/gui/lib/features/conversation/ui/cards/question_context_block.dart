import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/markdown_message_body.dart';

/// Maximum visible height of the background block on a pending question card
/// before showing a bottom fade and an expand/collapse disclosure control.
const double kQuestionContextCollapsedMaxHeight = 200.0;

/// Renders a question card's self-contained Markdown background block.
///
/// - Pending cards show short backgrounds in full with no toggle, and clip
///   tall backgrounds at [kQuestionContextCollapsedMaxHeight] using layout
///   measurement (no `AnimatedSize`/`AnimatedCrossFade` around selectable
///   Markdown, preserving `UniformSelectionArea` stability).
/// - Settled cards collapse the background behind a single disclosure row.
class QuestionContextBlock extends StatefulWidget {
  final String questionId;
  final String contextMarkdown;
  final bool settled;

  const QuestionContextBlock({
    super.key,
    required this.questionId,
    required this.contextMarkdown,
    required this.settled,
  });

  @override
  State<QuestionContextBlock> createState() => _QuestionContextBlockState();
}

class _QuestionContextBlockState extends State<QuestionContextBlock>
    with SingleTickerProviderStateMixin {
  bool _expanded = false;
  bool _settledExpanded = false;
  bool _overflows = false;
  late final AnimationController _clipController;
  double _clipFrom = 0.0;
  double _clipTo = 0.0;
  bool _startingClipTransition = false;
  ReverseScrollAnchorController? _anchorController;
  int? _anchorToken;

  @override
  void initState() {
    super.initState();
    _clipController = AnimationController(
      vsync: this,
      duration: AnimatedDisclosure.defaultDuration,
      value: 1.0,
    )..addStatusListener(_handleClipStatus);
  }

  void _handleClipStatus(AnimationStatus status) {
    if (_startingClipTransition) return;
    if (status == AnimationStatus.completed) {
      _clipFrom = _clipTo;
      _anchorController?.unpin(_anchorToken);
    }
  }

  double _currentClipProgress({required bool fallbackExpanded}) {
    if (!_clipController.isAnimating) {
      return fallbackExpanded ? 1.0 : 0.0;
    }
    final curved = AnimatedDisclosure.defaultCurve.transform(
      _clipController.value,
    );
    return (lerpDouble(_clipFrom, _clipTo, curved) ?? _clipTo).clamp(0.0, 1.0);
  }

  void _togglePendingExpanded() {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final nextExpanded = !_expanded;
    _anchorController = ReverseScrollAnchorScope.maybeOf(context);
    final token = _anchorController?.pinTop(context, expanding: nextExpanded);
    _anchorToken = token;
    if (reduceMotion) {
      setState(() {
        _expanded = nextExpanded;
        _clipFrom = nextExpanded ? 1.0 : 0.0;
        _clipTo = _clipFrom;
        _startingClipTransition = true;
        _clipController.value = 1.0;
        _startingClipTransition = false;
      });
      if (token != null) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _anchorController?.unpin(token),
        );
      }
      return;
    }
    final current = _currentClipProgress(fallbackExpanded: _expanded);
    _expanded = nextExpanded;
    _clipFrom = current;
    _clipTo = nextExpanded ? 1.0 : 0.0;
    _clipController.duration = AnimatedDisclosure.defaultDuration;
    _startingClipTransition = true;
    _clipController.value = 0.0;
    _startingClipTransition = false;
    _clipController.forward();
    setState(() {});
  }

  @override
  void didUpdateWidget(covariant QuestionContextBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.questionId != widget.questionId) {
      _anchorController?.unpin(_anchorToken);
      _expanded = false;
      _settledExpanded = false;
      _overflows = false;
      _clipFrom = 0.0;
      _clipTo = 0.0;
      _startingClipTransition = true;
      _clipController.value = 1.0;
      _startingClipTransition = false;
    }
  }

  @override
  void dispose() {
    _anchorController?.unpin(_anchorToken);
    _clipController.dispose();
    super.dispose();
  }

  void _handleOverflowChanged(bool next) {
    if (_overflows == next || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _overflows == next) return;
      setState(() => _overflows = next);
    });
  }

  Widget _buildToggleRow({
    required BuildContext context,
    required String label,
    required bool expanded,
    required Widget leading,
    required VoidCallback onTap,
    EdgeInsetsGeometry padding = const EdgeInsets.symmetric(
      horizontal: 8,
      vertical: 4,
    ),
  }) {
    final tokens = context.visualTokens;
    final radius = BorderRadius.circular(AppVisualTokens.radiusSm);
    return FocusableInteractiveControl(
      key: Key('shell.questionCard.contextToggle.${widget.questionId}'),
      button: true,
      expanded: expanded,
      semanticLabel: label,
      borderRadius: radius,
      onTap: onTap,
      builder: (context, hovered, _) => Container(
        decoration: BoxDecoration(
          color: hovered ? tokens.hover : Colors.transparent,
          borderRadius: radius,
        ),
        padding: padding,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            leading,
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: tokens.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMarkdownContainer(
    BuildContext context, {
    required bool clipIfTall,
  }) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final bgColor = widget.settled ? tokens.canvas : tokens.softCard;

    final markdown = MarkdownMessageBody(
      data: widget.contextMarkdown,
      style: theme.typography.body.sm.copyWith(
        fontSize: 13,
        height: 1.52,
        color: tokens.textSecondary,
      ),
    );

    final Widget body;
    if (clipIfTall) {
      body = AnimatedBuilder(
        animation: _clipController,
        child: markdown,
        builder: (context, child) {
          final progress = _currentClipProgress(fallbackExpanded: _expanded);
          final showFade = _overflows && progress < 0.999;
          return Stack(
            children: [
              _CollapsibleClipBox(
                maxCollapsedHeight: kQuestionContextCollapsedMaxHeight,
                expandProgress: progress,
                onOverflowChanged: _handleOverflowChanged,
                child: child,
              ),
              if (showFade)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 44,
                  child: IgnorePointer(
                    child: Opacity(
                      opacity: (1.0 - progress).clamp(0.0, 1.0),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              AppVisualTokens.transparentOf(bgColor),
                              bgColor,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      );
    } else {
      body = markdown;
    }

    return Container(
      key: Key('shell.questionCard.context.${widget.questionId}'),
      width: double.infinity,
      margin: const EdgeInsets.only(top: 10),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
        border: Border.all(color: tokens.hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(color: tokens.borderSubtle, width: 2.5),
          ),
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            12,
            10,
            12,
            clipIfTall && _overflows ? 6 : 10,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              body,
              if (clipIfTall && _overflows) ...[
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: _buildToggleRow(
                    context: context,
                    label: _expanded ? '收起背景' : '展开完整背景',
                    expanded: _expanded,
                    leading: AnimatedDisclosureChevron(
                      expanded: _expanded,
                      style: DisclosureChevronStyle.downToUp,
                      size: 13,
                      color: tokens.textSecondary,
                    ),
                    onTap: _togglePendingExpanded,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 3,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.settled) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildToggleRow(
              context: context,
              label: _settledExpanded ? '收起提问背景' : '查看提问背景',
              expanded: _settledExpanded,
              leading: AnimatedDisclosureChevron(
                expanded: _settledExpanded,
                style: DisclosureChevronStyle.rightToDown,
                size: 13,
                color: context.visualTokens.textSecondary,
              ),
              onTap: () => setState(() => _settledExpanded = !_settledExpanded),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            ),
            AnimatedDisclosure(
              expanded: _settledExpanded,
              builder: (_) =>
                  _buildMarkdownContainer(context, clipIfTall: false),
            ),
          ],
        ),
      );
    }

    return _buildMarkdownContainer(context, clipIfTall: true);
  }
}

class _CollapsibleClipBox extends SingleChildRenderObjectWidget {
  final double maxCollapsedHeight;
  final double expandProgress;
  final ValueChanged<bool> onOverflowChanged;

  const _CollapsibleClipBox({
    required this.maxCollapsedHeight,
    required this.expandProgress,
    required this.onOverflowChanged,
    required super.child,
  });

  @override
  _RenderCollapsibleClipBox createRenderObject(BuildContext context) {
    return _RenderCollapsibleClipBox(
      maxCollapsedHeight: maxCollapsedHeight,
      expandProgress: expandProgress,
      onOverflowChanged: onOverflowChanged,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderCollapsibleClipBox renderObject,
  ) {
    renderObject
      ..maxCollapsedHeight = maxCollapsedHeight
      ..expandProgress = expandProgress
      ..onOverflowChanged = onOverflowChanged;
  }
}

class _RenderCollapsibleClipBox extends RenderProxyBox {
  double _maxCollapsedHeight;
  double _expandProgress;
  ValueChanged<bool> _onOverflowChanged;
  bool _lastOverflow = false;
  bool _isClipped = false;
  final LayerHandle<ClipRectLayer> _clipRectLayer =
      LayerHandle<ClipRectLayer>();

  _RenderCollapsibleClipBox({
    required this._maxCollapsedHeight,
    required this._expandProgress,
    required this._onOverflowChanged,
  });

  set maxCollapsedHeight(double value) {
    if (_maxCollapsedHeight == value) return;
    _maxCollapsedHeight = value;
    markNeedsLayout();
  }

  set expandProgress(double value) {
    if (_expandProgress == value) return;
    _expandProgress = value;
    markNeedsLayout();
  }

  set onOverflowChanged(ValueChanged<bool> value) {
    _onOverflowChanged = value;
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      _isClipped = false;
      _reportOverflow(false);
      return;
    }
    child.layout(
      BoxConstraints(
        minWidth: constraints.minWidth,
        maxWidth: constraints.maxWidth,
        minHeight: 0,
        maxHeight: double.infinity,
      ),
      parentUsesSize: true,
    );
    final didOverflow = child.size.height > _maxCollapsedHeight + 8.0;
    _isClipped = didOverflow && _expandProgress < 0.999;
    final desiredHeight = didOverflow
        ? (lerpDouble(
                _maxCollapsedHeight,
                child.size.height,
                _expandProgress,
              ) ??
              child.size.height)
        : child.size.height;
    size = constraints.constrain(Size(child.size.width, desiredHeight));
    _reportOverflow(didOverflow);
  }

  void _reportOverflow(bool overflow) {
    if (_lastOverflow == overflow) return;
    _lastOverflow = overflow;
    _onOverflowChanged(overflow);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (_isClipped && !size.contains(position)) return false;
    return super.hitTestChildren(result, position: position);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) {
      _clipRectLayer.layer = null;
      return;
    }
    if (_isClipped) {
      _clipRectLayer.layer = context.pushClipRect(
        needsCompositing,
        offset,
        Offset.zero & size,
        super.paint,
        oldLayer: _clipRectLayer.layer,
      );
    } else {
      _clipRectLayer.layer = null;
      super.paint(context, offset);
    }
  }

  @override
  void dispose() {
    _clipRectLayer.layer = null;
    super.dispose();
  }
}
