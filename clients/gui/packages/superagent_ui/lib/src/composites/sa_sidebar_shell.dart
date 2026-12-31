import 'package:flutter/widgets.dart';

import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';

/// Collapsible sidebar shell implementing the exact `clients/gui/DESIGN.md`
/// choreography:
/// - Width interpolates with `Cubic(0.32, 0.72, 0, 1)` over `580ms`.
/// - Content crossfades along the **raw linear progress `t`** at `t = 0.5`.
/// - Under reduced motion, width snaps in `0ms` while opacity fades linearly
///   over `150ms`.
class SaSidebarShell extends StatefulWidget {
  const SaSidebarShell({
    required this.collapsed,
    required this.expandedChild,
    required this.railChild,
    this.expandedWidth = SaTokens.sidebarWidth,
    this.railWidth = SaTokens.sidebarRailWidth,
    this.reducedMotionOverride,
    super.key,
  });

  final bool collapsed;
  final Widget expandedChild;
  final Widget railChild;
  final double expandedWidth;
  final double railWidth;
  final bool? reducedMotionOverride;

  @override
  State<SaSidebarShell> createState() => _SaSidebarShellState();
}

class _SaSidebarShellState extends State<SaSidebarShell>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: SaMotion.sidebarShell,
    value: widget.collapsed ? 1.0 : 0.0,
  );

  @override
  void didUpdateWidget(SaSidebarShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.collapsed != widget.collapsed) {
      final reduced = SaMotion.isReduced(
        context,
        override: widget.reducedMotionOverride,
      );
      if (reduced) {
        _controller.value = widget.collapsed ? 1.0 : 0.0;
      } else {
        if (widget.collapsed) {
          _controller.forward();
        } else {
          _controller.reverse();
        }
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final reduced = SaMotion.isReduced(
      context,
      override: widget.reducedMotionOverride,
    );

    if (reduced) {
      return Container(
        width: widget.collapsed ? widget.railWidth : widget.expandedWidth,
        clipBehavior: Clip.hardEdge,
        decoration: BoxDecoration(
          color: t.surfaceContainerLow,
          border: Border(right: BorderSide(color: t.outlineVariant)),
        ),
        child: AnimatedSwitcher(
          duration: SaMotion.reducedMotion,
          switchInCurve: SaMotion.linear,
          switchOutCurve: SaMotion.linear,
          layoutBuilder: (currentChild, previousChildren) => Stack(
            clipBehavior: Clip.hardEdge,
            children: <Widget>[...previousChildren, ?currentChild],
          ),
          child: widget.collapsed
              ? SizedBox(
                  key: const ValueKey<bool>(true),
                  width: widget.railWidth,
                  child: widget.railChild,
                )
              : OverflowBox(
                  key: const ValueKey<bool>(false),
                  alignment: Alignment.topLeft,
                  minWidth: widget.expandedWidth,
                  maxWidth: widget.expandedWidth,
                  child: widget.expandedChild,
                ),
        ),
      );
    }

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final rawT = _controller.value;
        final eased = SaMotion.easePanel.transform(rawT);
        final width =
            widget.expandedWidth +
            (widget.railWidth - widget.expandedWidth) * eased;
        final (:expandedOpacity, :railOpacity) = SaMotion.sidebarOverlap(rawT);

        return Container(
          width: width,
          clipBehavior: Clip.hardEdge,
          decoration: BoxDecoration(
            color: t.surfaceContainerLow,
            border: Border(right: BorderSide(color: t.outlineVariant)),
          ),
          child: Stack(
            children: <Widget>[
              if (expandedOpacity > 0.001)
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: widget.expandedWidth,
                  child: IgnorePointer(
                    ignoring: expandedOpacity < 0.5,
                    child: Opacity(
                      opacity: expandedOpacity,
                      child: widget.expandedChild,
                    ),
                  ),
                ),
              if (railOpacity > 0.001)
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: widget.railWidth,
                  child: IgnorePointer(
                    ignoring: railOpacity < 0.5,
                    child: Opacity(
                      opacity: railOpacity,
                      child: widget.railChild,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
