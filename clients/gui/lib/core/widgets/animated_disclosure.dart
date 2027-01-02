import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// Geometry snapshot provided by a reverse-anchored viewport outside layout.
typedef ReverseViewportSnapshot = ({
  RenderBox viewportBox,
  double pixels,
  bool Function(RenderObject descendant) isInForwardSliver,

  /// The measured list item that contains an anchored target, or `null` when
  /// the target does not live inside a measured item.
  RenderBox? Function(RenderObject target) resolveItem,

  /// The laid-out main-axis extent of a measured item. Must not read
  /// `RenderBox.size`, because it is also called during viewport layout.
  double? Function(RenderBox item) readItemHeight,
});

/// Coordinates top-edge anchoring for disclosures inside a reverse-anchored
/// (`reverse: true`) viewport so expanding or collapsing a visible item moves
/// its bottom edge downward instead of pushing its top edge off-screen.
class ReverseScrollAnchorController {
  RenderBox? _attachedViewport;
  ReverseViewportSnapshot? Function()? _readSnapshot;
  RenderBox? _item;
  double? Function(RenderBox)? _readItemHeight;
  double? _targetPixelsMinusHeight;
  int _pinToken = 0;

  /// The measured item whose top edge is held in place, if any.
  RenderBox? get item => _item;

  /// Reads the item's laid-out extent without touching `RenderBox.size`.
  double? Function(RenderBox)? get readItemHeight => _readItemHeight;

  /// `pixels - itemHeight` captured when the item was pinned.
  double? get targetPixelsMinusHeight => _targetPixelsMinusHeight;

  void attachViewport(
    RenderBox viewport,
    ReverseViewportSnapshot? Function() readSnapshot,
  ) {
    _attachedViewport = viewport;
    _readSnapshot = readSnapshot;
  }

  void detachViewport(RenderBox viewport) {
    if (identical(_attachedViewport, viewport)) {
      _attachedViewport = null;
      _readSnapshot = null;
      clear();
    }
  }

  int? pinTop(BuildContext targetContext, {required bool expanding}) {
    final snapshot = _readSnapshot?.call();
    if (snapshot == null ||
        !snapshot.viewportBox.attached ||
        !snapshot.viewportBox.hasSize) {
      return null;
    }
    if (!targetContext.mounted) return null;
    final ro = targetContext.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;
    // Items in the reverse sliver below center already expand downward.
    if (!snapshot.isInForwardSliver(ro)) return null;
    final top = ro
        .localToGlobal(Offset.zero, ancestor: snapshot.viewportBox)
        .dy;
    // If the user scrolled past the top of a tall expanded card and collapses
    // it from its bottom edge, keep the bottom edge anchored under the cursor
    // instead of leaving the collapsed card off-screen above.
    if (!expanding && top < 0.0) {
      clear();
      return null;
    }
    // Anchor on the containing item's own height. Inside the forward sliver of
    // a reverse viewport, holding `pixels - itemHeight` constant keeps the
    // item's top edge still while its bottom edge moves. Anchoring on the
    // whole forward extent would also absorb height changes of items above the
    // target, which are still estimated until they scroll into view.
    final item = snapshot.resolveItem(ro);
    if (item == null || !item.attached || !item.hasSize) return null;
    final height = snapshot.readItemHeight(item);
    if (height == null) return null;
    _pinToken++;
    _item = item;
    _readItemHeight = snapshot.readItemHeight;
    _targetPixelsMinusHeight = snapshot.pixels - height;
    return _pinToken;
  }

  void unpin(int? token) {
    if (token == null || token == _pinToken) {
      _reset();
    }
  }

  void clear() {
    _pinToken++;
    _reset();
  }

  void _reset() {
    _item = null;
    _readItemHeight = null;
    _targetPixelsMinusHeight = null;
  }
}

/// Exposes a [ReverseScrollAnchorController] to descendant disclosures inside a
/// reverse-anchored conversation viewport.
class ReverseScrollAnchorScope extends InheritedWidget {
  final ReverseScrollAnchorController controller;

  const ReverseScrollAnchorScope({
    super.key,
    required this.controller,
    required super.child,
  });

  static ReverseScrollAnchorController? maybeOf(BuildContext context) {
    return context
        .getInheritedWidgetOfExactType<ReverseScrollAnchorScope>()
        ?.controller;
  }

  @override
  bool updateShouldNotify(covariant ReverseScrollAnchorScope oldWidget) =>
      !identical(oldWidget.controller, controller);
}

/// Shared expand/collapse reveal primitive with height + opacity animation,
/// zero frame-0 snap, smooth mid-flight reversal, reduced-motion fade, and
/// lazy unmounting when collapsed.
///
/// Builds [child] or [builder] at most once per outer rebuild and passes it as
/// [AnimatedBuilder.child] so descendants (e.g. `UniformSelectionArea` /
/// `MarkdownMessageBody`) never rebuild on animation ticks. Contains no
/// `Container` widgets so descendant `Container` counts stay unchanged.
class AnimatedDisclosure extends StatefulWidget {
  static const Duration defaultDuration = Duration(milliseconds: 240);
  static const Duration reducedMotionDuration = Duration(milliseconds: 150);
  static const Curve defaultCurve = Cubic(0.32, 0.72, 0, 1);

  final bool expanded;
  final Widget? child;
  final WidgetBuilder? builder;
  final Key? clipKey;
  final AlignmentGeometry alignment;
  final Duration duration;
  final Curve curve;
  final double heightFactorMultiplier;
  final double opacityMultiplier;
  final bool fade;
  final bool unmountWhenCollapsed;

  const AnimatedDisclosure({
    super.key,
    required this.expanded,
    this.child,
    this.builder,
    this.clipKey,
    this.alignment = AlignmentDirectional.topStart,
    this.duration = defaultDuration,
    this.curve = defaultCurve,
    this.heightFactorMultiplier = 1.0,
    this.opacityMultiplier = 1.0,
    this.fade = true,
    this.unmountWhenCollapsed = true,
  }) : assert(
         (child != null) ^ (builder != null),
         'Provide exactly one of child or builder.',
       );

  @override
  State<AnimatedDisclosure> createState() => _AnimatedDisclosureState();
}

class _AnimatedDisclosureState extends State<AnimatedDisclosure>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late double _from;
  late double _to;
  bool _startingTransition = false;
  ReverseScrollAnchorController? _anchorController;
  int? _anchorToken;

  @override
  void initState() {
    super.initState();
    _from = widget.expanded ? 1.0 : 0.0;
    _to = _from;
    _controller = AnimationController(
      vsync: this,
      duration: widget.duration,
      value: 1.0,
    )..addStatusListener(_handleStatus);
  }

  void _handleStatus(AnimationStatus status) {
    if (_startingTransition) return;
    if (status == AnimationStatus.completed) {
      _from = _to;
      final token = _anchorToken;
      final anchor = _anchorController;
      if (_to == 0.0 && widget.unmountWhenCollapsed && mounted) {
        setState(() {});
        if (token != null) {
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => anchor?.unpin(token),
          );
        }
      } else {
        anchor?.unpin(token);
      }
    }
  }

  double _currentProgress({
    required bool reduceMotion,
    required bool fallbackExpanded,
  }) {
    if (!_controller.isAnimating) {
      return fallbackExpanded ? 1.0 : 0.0;
    }
    final t = _controller.value;
    final curved = reduceMotion
        ? Curves.easeOut.transform(t)
        : widget.curve.transform(t);
    return (lerpDouble(_from, _to, curved) ?? _to).clamp(0.0, 1.0);
  }

  @override
  void didUpdateWidget(covariant AnimatedDisclosure oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded != widget.expanded) {
      _anchorController = ReverseScrollAnchorScope.maybeOf(context);
      _anchorToken = _anchorController?.pinTop(
        context,
        expanding: widget.expanded,
      );
      final reduceMotion =
          MediaQuery.maybeDisableAnimationsOf(context) ?? false;
      final current = _currentProgress(
        reduceMotion: reduceMotion,
        fallbackExpanded: oldWidget.expanded,
      );
      _from = current;
      _to = widget.expanded ? 1.0 : 0.0;
      _controller.duration = reduceMotion
          ? AnimatedDisclosure.reducedMotionDuration
          : widget.duration;
      _startingTransition = true;
      _controller.value = 0.0;
      _startingTransition = false;
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _anchorController?.unpin(_anchorToken);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.heightFactorMultiplier <= 0.01) {
      return const SizedBox.shrink();
    }
    if (widget.unmountWhenCollapsed &&
        !widget.expanded &&
        !_controller.isAnimating) {
      return const SizedBox.shrink();
    }

    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final built = widget.child ?? widget.builder!(context);
    final guarded = IgnorePointer(
      ignoring: !widget.expanded,
      child: ExcludeSemantics(excluding: !widget.expanded, child: built),
    );

    return AnimatedBuilder(
      animation: _controller,
      child: guarded,
      builder: (context, child) {
        final p = _currentProgress(
          reduceMotion: reduceMotion,
          fallbackExpanded: widget.expanded,
        );
        final heightFactor =
            ((reduceMotion ? 1.0 : p) * widget.heightFactorMultiplier).clamp(
              0.0,
              1.0,
            );
        final opacity = ((widget.fade ? p : 1.0) * widget.opacityMultiplier)
            .clamp(0.0, 1.0);
        return ClipRect(
          key: widget.clipKey,
          child: Align(
            alignment: widget.alignment,
            heightFactor: heightFactor,
            child: Opacity(opacity: opacity, child: child),
          ),
        );
      },
    );
  }
}

/// Direction style for [AnimatedDisclosureChevron].
enum DisclosureChevronStyle { rightToDown, downToUp }

/// Smoothly rotating disclosure chevron with mid-flight reversal and instant
/// snap under reduced motion.
class AnimatedDisclosureChevron extends StatefulWidget {
  final bool expanded;
  final DisclosureChevronStyle style;
  final double size;
  final Color? color;
  final Duration duration;
  final Curve curve;

  const AnimatedDisclosureChevron({
    super.key,
    required this.expanded,
    this.style = DisclosureChevronStyle.rightToDown,
    this.size = 14,
    this.color,
    this.duration = AnimatedDisclosure.defaultDuration,
    this.curve = AnimatedDisclosure.defaultCurve,
  });

  @override
  State<AnimatedDisclosureChevron> createState() =>
      _AnimatedDisclosureChevronState();
}

class _AnimatedDisclosureChevronState extends State<AnimatedDisclosureChevron>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late double _from;
  late double _to;
  bool _startingTransition = false;

  @override
  void initState() {
    super.initState();
    _from = widget.expanded ? 1.0 : 0.0;
    _to = _from;
    _controller = AnimationController(
      vsync: this,
      duration: widget.duration,
      value: 1.0,
    )..addStatusListener(_handleStatus);
  }

  void _handleStatus(AnimationStatus status) {
    if (_startingTransition) return;
    if (status == AnimationStatus.completed) {
      _from = _to;
    }
  }

  double _currentProgress({required bool fallbackExpanded}) {
    if (!_controller.isAnimating) {
      return fallbackExpanded ? 1.0 : 0.0;
    }
    final curved = widget.curve.transform(_controller.value);
    return (lerpDouble(_from, _to, curved) ?? _to).clamp(0.0, 1.0);
  }

  @override
  void didUpdateWidget(covariant AnimatedDisclosureChevron oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded != widget.expanded) {
      final reduceMotion =
          MediaQuery.maybeDisableAnimationsOf(context) ?? false;
      if (reduceMotion) {
        _from = widget.expanded ? 1.0 : 0.0;
        _to = _from;
        _startingTransition = true;
        _controller.value = 1.0;
        _startingTransition = false;
        return;
      }
      _from = _currentProgress(fallbackExpanded: oldWidget.expanded);
      _to = widget.expanded ? 1.0 : 0.0;
      _controller.duration = widget.duration;
      _startingTransition = true;
      _controller.value = 0.0;
      _startingTransition = false;
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final iconData = switch (widget.style) {
      DisclosureChevronStyle.rightToDown => LucideIcons.chevronRight,
      DisclosureChevronStyle.downToUp => LucideIcons.chevronDown,
    };
    final icon = Icon(
      iconData,
      size: widget.size,
      color: widget.color,
      textDirection: TextDirection.ltr,
    );
    final isRtl = Directionality.of(context) == TextDirection.rtl;

    return AnimatedBuilder(
      animation: _controller,
      child: icon,
      builder: (context, child) {
        final p = _currentProgress(fallbackExpanded: widget.expanded);
        final angle = switch (widget.style) {
          DisclosureChevronStyle.rightToDown =>
            isRtl ? math.pi * (1.0 - 0.5 * p) : math.pi * 0.5 * p,
          DisclosureChevronStyle.downToUp => math.pi * p,
        };
        return Transform.rotate(angle: angle, child: child);
      },
    );
  }
}
