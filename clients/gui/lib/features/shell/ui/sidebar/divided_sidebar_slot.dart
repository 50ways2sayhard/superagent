import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_visual_tokens.dart';

/// Live geometry and opacity snapshot passed by [DividedSidebarSlot] to its
/// child so icons stay anchored while labels fade in/out without wrapping.
class DividedSidebarMetrics {
  final double currentWidth;
  final double expandedWidth;
  final double railWidth;
  final double labelOpacity;
  final double railOpacity;
  final double expandProgress;
  final bool isFolded;
  final bool isAnimating;

  const DividedSidebarMetrics({
    required this.currentWidth,
    required this.expandedWidth,
    required this.railWidth,
    required this.labelOpacity,
    required this.railOpacity,
    required this.expandProgress,
    required this.isFolded,
    required this.isAnimating,
  });

  /// Fully expanded default metrics used in standalone tests and compact drawers.
  const DividedSidebarMetrics.open({
    this.expandedWidth = 240.0,
    this.railWidth = 68.0,
  }) : currentWidth = expandedWidth,
       labelOpacity = 1.0,
       railOpacity = 0.0,
       expandProgress = 1.0,
       isFolded = false,
       isAnimating = false;
}

/// Divided-style collapsible sidebar slot.
///
/// Shares the page's [AppVisualTokens.canvas] background, separates with a
/// single `1px` trailing hairline, keeps the sidebar mounted across open and
/// folded (`68px` rail) states, and supports mid-flight reversal plus a
/// `150ms` crossfade when reduced motion is enabled.
class DividedSidebarSlot extends StatefulWidget {
  static const Duration foldDuration = Duration(milliseconds: 580);
  static const Duration reducedMotionDuration = Duration(milliseconds: 150);
  static const Curve foldCurve = Cubic(0.32, 0.72, 0, 1);

  final bool open;
  final double expandedWidth;
  final double railWidth;
  final ValueChanged<bool>? onAnimatingChanged;
  final Widget Function(BuildContext context, DividedSidebarMetrics metrics)
  builder;

  const DividedSidebarSlot({
    super.key,
    required this.open,
    required this.expandedWidth,
    this.railWidth = 68.0,
    this.onAnimatingChanged,
    required this.builder,
  });

  @override
  State<DividedSidebarSlot> createState() => _DividedSidebarSlotState();
}

class _DividedSidebarSlotState extends State<DividedSidebarSlot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late double _progress;
  late double _labelOpacity;
  late double _railOpacity;

  late double _fromProgress;
  late double _toProgress;
  late double _fromLabelOpacity;
  late double _toLabelOpacity;
  late double _fromRailOpacity;
  late double _toRailOpacity;

  bool _reduceMotionActive = false;
  bool _isAnimating = false;
  bool _startingTransition = false;

  @override
  void initState() {
    super.initState();
    _progress = widget.open ? 1.0 : 0.0;
    _labelOpacity = widget.open ? 1.0 : 0.0;
    _railOpacity = widget.open ? 0.0 : 1.0;

    _fromProgress = _progress;
    _toProgress = _progress;
    _fromLabelOpacity = _labelOpacity;
    _toLabelOpacity = _labelOpacity;
    _fromRailOpacity = _railOpacity;
    _toRailOpacity = _railOpacity;

    _controller =
        AnimationController(
            vsync: this,
            duration: DividedSidebarSlot.foldDuration,
            value: 1.0,
          )
          ..addListener(_handleTick)
          ..addStatusListener(_handleStatus);
  }

  @override
  void didUpdateWidget(covariant DividedSidebarSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open != oldWidget.open) {
      final reduceMotion =
          MediaQuery.maybeDisableAnimationsOf(context) ?? false;
      _reduceMotionActive = reduceMotion;
      _fromProgress = _progress;
      _toProgress = widget.open ? 1.0 : 0.0;
      _fromLabelOpacity = _labelOpacity;
      _toLabelOpacity = widget.open ? 1.0 : 0.0;
      _fromRailOpacity = _railOpacity;
      _toRailOpacity = widget.open ? 0.0 : 1.0;

      if (reduceMotion) {
        _progress = _toProgress;
      }

      _controller.duration = reduceMotion
          ? DividedSidebarSlot.reducedMotionDuration
          : DividedSidebarSlot.foldDuration;
      _startingTransition = true;
      _controller.value = 0.0;
      _startingTransition = false;
      _setAnimating(true);
      _controller.forward();
    }
  }

  void _setAnimating(bool value) {
    if (_isAnimating == value) return;
    _isAnimating = value;
    final cb = widget.onAnimatingChanged;
    if (cb != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _isAnimating == value) {
          cb(value);
        }
      });
    }
  }

  void _handleTick() {
    if (_startingTransition) return;
    final t = _controller.value;
    if (_reduceMotionActive) {
      _progress = _toProgress;
      _labelOpacity = lerpDouble(_fromLabelOpacity, _toLabelOpacity, t)!;
      _railOpacity = lerpDouble(_fromRailOpacity, _toRailOpacity, t)!;
    } else {
      final curved = DividedSidebarSlot.foldCurve.transform(t);
      _progress = lerpDouble(_fromProgress, _toProgress, curved)!;

      if (_toLabelOpacity < _fromLabelOpacity) {
        // Folding: labels fade out in the first half; rail affordances fade in during the second half.
        final outT = (t / 0.5).clamp(0.0, 1.0);
        final inT = ((t - 0.5) / 0.5).clamp(0.0, 1.0);
        _labelOpacity = lerpDouble(_fromLabelOpacity, 0.0, outT)!;
        _railOpacity = lerpDouble(_fromRailOpacity, 1.0, inT)!;
      } else {
        // Opening: rail affordances fade out in the first half; labels fade in during the second half.
        final outT = (t / 0.5).clamp(0.0, 1.0);
        final inT = ((t - 0.5) / 0.5).clamp(0.0, 1.0);
        _railOpacity = lerpDouble(_fromRailOpacity, 0.0, outT)!;
        _labelOpacity = lerpDouble(_fromLabelOpacity, 1.0, inT)!;
      }
    }
    setState(() {});
  }

  void _handleStatus(AnimationStatus status) {
    if (_startingTransition) return;
    if (status == AnimationStatus.completed) {
      _progress = _toProgress;
      _labelOpacity = _toLabelOpacity;
      _railOpacity = _toRailOpacity;
      _setAnimating(false);
    }
  }

  @override
  void dispose() {
    final wasAnimating = _isAnimating;
    final cb = widget.onAnimatingChanged;
    _isAnimating = false;
    _controller.removeListener(_handleTick);
    _controller.removeStatusListener(_handleStatus);
    _controller.dispose();
    if (wasAnimating && cb != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => cb(false));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final currentWidth = lerpDouble(
      widget.railWidth,
      widget.expandedWidth,
      _progress,
    )!;
    final metrics = DividedSidebarMetrics(
      currentWidth: currentWidth,
      expandedWidth: widget.expandedWidth,
      railWidth: widget.railWidth,
      labelOpacity: _labelOpacity.clamp(0.0, 1.0),
      railOpacity: _railOpacity.clamp(0.0, 1.0),
      expandProgress: _progress.clamp(0.0, 1.0),
      isFolded: !widget.open && !_isAnimating && _progress < 0.01,
      isAnimating: _isAnimating,
    );

    return Container(
      width: currentWidth + 1.0,
      decoration: BoxDecoration(
        color: tokens.canvas,
        border: BorderDirectional(
          end: BorderSide(color: tokens.hairline, width: 1.0),
        ),
      ),
      child: ClipRect(child: widget.builder(context, metrics)),
    );
  }
}
