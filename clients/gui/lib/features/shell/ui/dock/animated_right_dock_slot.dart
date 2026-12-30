import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_visual_tokens.dart';

/// Collapsible and expandable slot for the unified Right Dock.
///
/// Mirrors [DividedSidebarSlot]'s motion curve (`Cubic(0.32, 0.72, 0, 1)`) and
/// reduced-motion `150ms` crossfade behavior:
/// - **Open / close**: slides the dock cleanly in and out behind a [ClipRect]
///   at its full content width (no text/tab squishing mid-flight), supports
///   mid-flight reversal, and unmounts [child] once fully closed.
/// - **Wide / normal toggle (`wide` changed)**: smoothly interpolates between
///   the previous width and the new target width.
/// - **Manual drag / window resize (`wide` unchanged)**: applies width changes
///   immediately with zero animation lag.
class AnimatedRightDockSlot extends StatefulWidget {
  static const Duration motionDuration = Duration(milliseconds: 420);
  static const Duration reducedMotionDuration = Duration(milliseconds: 150);
  static const Curve motionCurve = Cubic(0.32, 0.72, 0, 1);

  final bool open;
  final double width;
  final bool wide;
  final ValueChanged<bool>? onAnimatingChanged;
  final Widget child;

  const AnimatedRightDockSlot({
    super.key,
    required this.open,
    required this.width,
    required this.wide,
    this.onAnimatingChanged,
    required this.child,
  });

  @override
  State<AnimatedRightDockSlot> createState() => _AnimatedRightDockSlotState();
}

class _AnimatedRightDockSlotState extends State<AnimatedRightDockSlot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late double _currentWidth;
  late double _opacity;
  late double _fromWidth;
  late double _toWidth;
  late double _fromOpacity;
  late double _toOpacity;
  late double _slideContentWidth;

  bool _childMounted = false;
  bool _isAnimating = false;
  bool _isSlideTransition = false;
  bool _reduceMotionActive = false;
  bool _startingTransition = false;

  @override
  void initState() {
    super.initState();
    _childMounted = widget.open;
    _currentWidth = widget.open ? widget.width : 0.0;
    _opacity = widget.open ? 1.0 : 0.0;
    _fromWidth = _currentWidth;
    _toWidth = _currentWidth;
    _fromOpacity = _opacity;
    _toOpacity = _opacity;
    _slideContentWidth = widget.width;

    _controller =
        AnimationController(
            vsync: this,
            duration: AnimatedRightDockSlot.motionDuration,
            value: 1.0,
          )
          ..addListener(_handleTick)
          ..addStatusListener(_handleStatus);
  }

  void _startTransition({
    required double targetWidth,
    required double targetOpacity,
    required bool isSlide,
    required double slideContentWidth,
  }) {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _reduceMotionActive = reduceMotion;
    _isSlideTransition = isSlide;
    _slideContentWidth = slideContentWidth;
    _fromWidth = _currentWidth;
    _toWidth = targetWidth;
    _fromOpacity = _opacity;
    _toOpacity = targetOpacity;

    if (reduceMotion) {
      // Keep the dock at its resting width while crossfading out on close;
      // snap to target width immediately when opening or toggling wide mode.
      _currentWidth = targetWidth > 0.0 ? targetWidth : _fromWidth;
    }

    _controller.duration = reduceMotion
        ? AnimatedRightDockSlot.reducedMotionDuration
        : AnimatedRightDockSlot.motionDuration;
    _startingTransition = true;
    _controller.value = 0.0;
    _startingTransition = false;
    _setAnimating(true);
    _controller.forward();
  }

  @override
  void didUpdateWidget(covariant AnimatedRightDockSlot oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (widget.open != oldWidget.open) {
      if (widget.open) {
        _childMounted = true;
        _startTransition(
          targetWidth: widget.width,
          targetOpacity: 1.0,
          isSlide: true,
          slideContentWidth: widget.width,
        );
      } else {
        final contentWidth = _currentWidth > 0.0
            ? _currentWidth
            : oldWidget.width;
        _startTransition(
          targetWidth: 0.0,
          targetOpacity: 0.0,
          isSlide: true,
          slideContentWidth: contentWidth,
        );
      }
      return;
    }

    if (!widget.open) {
      _slideContentWidth = widget.width;
      return;
    }

    if (widget.wide != oldWidget.wide) {
      _startTransition(
        targetWidth: widget.width,
        targetOpacity: 1.0,
        isSlide: false,
        slideContentWidth: widget.width,
      );
      return;
    }

    // Manual drag or viewport resize: snap width immediately so dragging feels
    // crisp and never lags behind the pointer.
    if (widget.width != oldWidget.width) {
      if (_isAnimating && !_isSlideTransition) {
        _controller.stop();
        _setAnimating(false);
      }
      if (_isAnimating && _isSlideTransition && widget.open) {
        _toWidth = widget.width;
        _slideContentWidth = widget.width;
      } else {
        _currentWidth = widget.width;
        _fromWidth = widget.width;
        _toWidth = widget.width;
        _slideContentWidth = widget.width;
      }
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
      _currentWidth = _toWidth > 0.0 ? _toWidth : _fromWidth;
      _opacity = lerpDouble(_fromOpacity, _toOpacity, t)!;
    } else {
      final curved = AnimatedRightDockSlot.motionCurve.transform(t);
      _currentWidth = lerpDouble(_fromWidth, _toWidth, curved)!;
      if (_isSlideTransition) {
        if (_toOpacity < _fromOpacity) {
          final outT = (t / 0.65).clamp(0.0, 1.0);
          _opacity = lerpDouble(_fromOpacity, 0.0, outT)!;
        } else {
          final inT = (t / 0.45).clamp(0.0, 1.0);
          _opacity = lerpDouble(_fromOpacity, 1.0, inT)!;
        }
      } else {
        _opacity = 1.0;
      }
    }
    setState(() {});
  }

  void _handleStatus(AnimationStatus status) {
    if (_startingTransition) return;
    if (status == AnimationStatus.completed) {
      _currentWidth = _toWidth;
      _opacity = _toOpacity;
      _isSlideTransition = false;
      if (!widget.open) {
        _childMounted = false;
      }
      _setAnimating(false);
      setState(() {});
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_handleTick);
    _controller.removeStatusListener(_handleStatus);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_childMounted || (_currentWidth <= 0.5 && !_isAnimating)) {
      return const SizedBox.shrink();
    }

    final tokens = context.visualTokens;
    final contentWidth = _isSlideTransition
        ? _slideContentWidth
        : _currentWidth;
    final showOpacity = _opacity < 0.999;

    Widget content = SizedBox(width: contentWidth, child: widget.child);
    if (_isSlideTransition) {
      content = OverflowBox(
        alignment: AlignmentDirectional.topStart,
        minWidth: contentWidth,
        maxWidth: contentWidth,
        child: content,
      );
    }
    if (showOpacity) {
      content = Opacity(opacity: _opacity.clamp(0.0, 1.0), child: content);
    }

    return Container(
      width: _currentWidth + 1.0,
      decoration: BoxDecoration(
        color: tokens.canvas,
        border: BorderDirectional(
          start: BorderSide(color: tokens.hairline, width: 1.0),
        ),
      ),
      child: ClipRect(child: content),
    );
  }
}
