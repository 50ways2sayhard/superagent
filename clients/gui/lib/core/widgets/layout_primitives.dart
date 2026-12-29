import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/app_visual_tokens.dart';
import 'focusable_interactive_control.dart';

class VerticalBorder extends StatelessWidget {
  const VerticalBorder({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(width: 1, color: context.visualTokens.hairline);
  }
}

/// Enforces a minimum pointer target size (defaulting to
/// [AppVisualTokens.minTargetSize], 24x24 logical px, per WCAG 2.2 SC 2.5.8
/// Target Size (Minimum) and Technique C42) while keeping compact visual
/// children centered inside the hit area.
///
/// Uses [HitTestBehavior.opaque] so the full minimum bounding box captures
/// pointer events for enclosing gesture detectors, ink wells, and semantics.
class MinTargetBox extends StatelessWidget {
  final Widget child;
  final double minSize;
  final AlignmentGeometry alignment;
  final HitTestBehavior behavior;

  const MinTargetBox({
    super.key,
    required this.child,
    this.minSize = AppVisualTokens.minTargetSize,
    this.alignment = Alignment.center,
    this.behavior = HitTestBehavior.opaque,
  });

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: behavior,
      child: ConstrainedBox(
        constraints: BoxConstraints(minWidth: minSize, minHeight: minSize),
        child: Align(
          alignment: alignment,
          widthFactor: 1.0,
          heightFactor: 1.0,
          child: child,
        ),
      ),
    );
  }
}

/// Shared compact interactive chip/link/button primitive that composes
/// [FocusableInteractiveControl] with [MinTargetBox].
///
/// Keeps compact visual pills, breadcrumbs, and icon buttons visually tight
/// while enforcing a minimum 24x24 logical pixel hit target (WCAG 2.2 SC 2.5.8
/// Level AA), keyboard activation (SC 2.1.1), focus ring visibility (SC 2.4.7),
/// and accessible semantics (SC 4.1.2).
class CompactInteractiveChip extends StatelessWidget {
  final VoidCallback? onTap;
  final bool enabled;
  final FocusNode? focusNode;
  final bool autofocus;
  final double minSize;
  final AlignmentGeometry alignment;
  final HitTestBehavior behavior;
  final MouseCursor? mouseCursor;
  final MouseCursor disabledMouseCursor;
  final BorderRadius? borderRadius;
  final BoxShape shape;
  final bool showFocusRing;
  final Color? focusRingColor;
  final bool button;
  final bool? selected;
  final bool? expanded;
  final String? semanticLabel;
  final String? semanticHint;
  final bool? excludeSemantics;
  final ValueChanged<bool>? onHoverChanged;
  final ValueChanged<bool>? onFocusChanged;
  final Widget? child;
  final Widget Function(BuildContext context, bool hovered, bool focused)?
  builder;

  const CompactInteractiveChip({
    super.key,
    required this.onTap,
    this.enabled = true,
    this.focusNode,
    this.autofocus = false,
    this.minSize = AppVisualTokens.minTargetSize,
    this.alignment = Alignment.center,
    this.behavior = HitTestBehavior.opaque,
    this.mouseCursor,
    this.disabledMouseCursor = SystemMouseCursors.basic,
    this.borderRadius,
    this.shape = BoxShape.rectangle,
    this.showFocusRing = true,
    this.focusRingColor,
    this.button = true,
    this.selected,
    this.expanded,
    this.semanticLabel,
    this.semanticHint,
    this.excludeSemantics,
    this.onHoverChanged,
    this.onFocusChanged,
    this.child,
    this.builder,
  }) : assert(
         child != null || builder != null,
         'CompactInteractiveChip requires either child or builder.',
       );

  @override
  Widget build(BuildContext context) {
    return FocusableInteractiveControl(
      onTap: onTap,
      enabled: enabled,
      focusNode: focusNode,
      autofocus: autofocus,
      behavior: behavior,
      mouseCursor: mouseCursor,
      disabledMouseCursor: disabledMouseCursor,
      borderRadius: borderRadius,
      shape: shape,
      showFocusRing: showFocusRing,
      focusRingColor: focusRingColor,
      button: button,
      selected: selected,
      expanded: expanded,
      semanticLabel: semanticLabel,
      semanticHint: semanticHint,
      excludeSemantics: excludeSemantics,
      onHoverChanged: onHoverChanged,
      onFocusChanged: onFocusChanged,
      builder: (context, hovered, focused) => MinTargetBox(
        minSize: minSize,
        alignment: alignment,
        behavior: behavior,
        child: builder?.call(context, hovered, focused) ?? child!,
      ),
    );
  }
}

/// Collapsible slot for the left sidebar that animates its width between
/// [width] and 0, so the center stage (header + content) slides smoothly
/// instead of jumping when the sidebar is toggled. The pane stays mounted
/// only while it is visible or collapsing — once closed it leaves the tree
/// entirely, matching the previous unmount-on-close behavior (scroll offset
/// is restored via PageStorage on reopen).
class AnimatedLeftSidebarSlot extends StatefulWidget {
  final bool open;
  final double width;
  final Widget child;

  const AnimatedLeftSidebarSlot({
    super.key,
    required this.open,
    required this.width,
    required this.child,
  });

  @override
  State<AnimatedLeftSidebarSlot> createState() =>
      _AnimatedLeftSidebarSlotState();
}

class _AnimatedLeftSidebarSlotState extends State<AnimatedLeftSidebarSlot> {
  // DESIGN.md motion specs: `surface-enter` 220ms decelerate,
  // `surface-exit` 160ms accelerate.
  static const _enterDuration = Duration(milliseconds: 220);
  static const _exitDuration = Duration(milliseconds: 160);
  static const _enterCurve = Cubic(0.2, 0, 0, 1);
  static const _exitCurve = Cubic(0.3, 0, 1, 1);

  /// Whether [widget.child] is currently kept in the tree. True while open
  /// and through the collapse animation; cleared when the animation ends.
  late bool _childMounted = widget.open;

  @override
  void didUpdateWidget(covariant AnimatedLeftSidebarSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open && !_childMounted) {
      _childMounted = true;
    }
  }

  void _onAnimationEnd() {
    if (!widget.open && _childMounted) {
      setState(() => _childMounted = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    // With reduced motion there is no collapse animation to keep the pane
    // mounted for — drop it from the tree as soon as it is closed.
    final showChild = _childMounted && (widget.open || !reduceMotion);
    final slotWidth = widget.open ? widget.width + 1 : 0.0;
    return ClipRect(
      child: AnimatedContainer(
        duration: reduceMotion
            ? Duration.zero
            : (widget.open ? _enterDuration : _exitDuration),
        curve: widget.open ? _enterCurve : _exitCurve,
        width: slotWidth,
        onEnd: _onAnimationEnd,
        // Keep the pane (plus its trailing separator) at full width while
        // the slot shrinks, so the clip slides it away rather than
        // relayout squashing the content.
        child: OverflowBox(
          alignment: Alignment.centerLeft,
          minWidth: widget.width + 1,
          maxWidth: widget.width + 1,
          child: showChild
              ? Row(
                  children: [
                    SizedBox(width: widget.width, child: widget.child),
                    VerticalBorder(),
                  ],
                )
              : const SizedBox.shrink(),
        ),
      ),
    );
  }
}

/// One segment of a [SegmentedPillControl].
class SegmentedPillItem<T> {
  final T value;
  final String label;
  final Key? key;
  final IconData? icon;
  final Widget? trailing;

  const SegmentedPillItem({
    required this.value,
    required this.label,
    this.key,
    this.icon,
    this.trailing,
  });
}

/// ChatGPT-style segmented pill switcher (DESIGN.md): a soft `tokens.hover`
/// track with compact rounded options; the selected option lifts onto the
/// elevated surface (light) or `tokens.active` (dark) with a subtle shadow.
class SegmentedPillControl<T> extends StatelessWidget {
  final List<SegmentedPillItem<T>> items;
  final T selected;
  final ValueChanged<T> onSelected;
  final bool expand;

  const SegmentedPillControl({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelected,
    this.expand = false,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: tokens.hover,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
      ),
      child: Row(
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        children: [
          for (final item in items)
            expand
                ? Expanded(
                    child: _SegmentedPillOption<T>(
                      item: item,
                      selected: item.value == selected,
                      onTap: () => onSelected(item.value),
                    ),
                  )
                : _SegmentedPillOption<T>(
                    item: item,
                    selected: item.value == selected,
                    onTap: () => onSelected(item.value),
                  ),
        ],
      ),
    );
  }
}

class _SegmentedPillOption<T> extends StatelessWidget {
  final SegmentedPillItem<T> item;
  final bool selected;
  final VoidCallback onTap;

  const _SegmentedPillOption({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final radius = BorderRadius.circular(AppVisualTokens.radiusSm - 1);
    return FocusableInteractiveControl(
      key: item.key,
      onTap: onTap,
      selected: selected,
      semanticLabel: item.label,
      borderRadius: radius,
      builder: (context, hovered, focused) => AnimatedContainer(
        duration: FocusableInteractiveControl.transitionDuration(context),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? (isDark ? tokens.active : tokens.elevated)
              : hovered
              ? tokens.active.withValues(alpha: 0.45)
              : tokens.active.withValues(alpha: 0.0),
          borderRadius: radius,
          boxShadow: selected && !isDark
              ? const [
                  BoxShadow(
                    color: Color(0x0D000000),
                    blurRadius: 4,
                    offset: Offset(0, 1),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (item.icon != null) ...[
              Icon(
                item.icon,
                size: 13,
                color: selected ? tokens.textPrimary : tokens.textSecondary,
              ),
              const SizedBox(width: 5),
            ],
            Text(
              item.label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? tokens.textPrimary : tokens.textSecondary,
              ),
            ),
            if (item.trailing != null) ...[
              const SizedBox(width: 5),
              item.trailing!,
            ],
          ],
        ),
      ),
    );
  }
}

/// Soft rounded-full filter pill (DESIGN.md): `tokens.active` + w600
/// `tokens.textPrimary` when selected, `tokens.hover` on hover, quiet
/// `tokens.textSecondary` at rest — no outline borders.
class SoftFilterPill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Widget? leading;

  const SoftFilterPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.leading,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final radius = BorderRadius.circular(AppVisualTokens.radiusSm);
    return FocusableInteractiveControl(
      onTap: onTap,
      selected: selected,
      semanticLabel: label,
      borderRadius: radius,
      builder: (context, hovered, focused) => AnimatedContainer(
        duration: FocusableInteractiveControl.transitionDuration(context),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? tokens.active
              : hovered
              ? tokens.hover
              : tokens.hover.withValues(alpha: 0.0),
          borderRadius: radius,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (leading != null) ...[leading!, const SizedBox(width: 4)],
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? tokens.textPrimary : tokens.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Secondary-tier filter tab: bold text + a thin underline when selected, no
/// fill. Use this instead of [SoftFilterPill] when the tab row sits directly
/// below another pill-style tab strip (e.g. the dock's inner content tabs
/// under its workspace tab strip) — stacking two identical pill rows reads
/// as flat/confusing, so the nested row should be one notch quieter than the
/// row above it.
class UnderlineFilterTab extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Widget? leading;

  const UnderlineFilterTab({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.leading,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return FocusableInteractiveControl(
      onTap: onTap,
      selected: selected,
      semanticLabel: label,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 7),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: selected ? tokens.textTertiary : Colors.transparent,
              width: 1,
            ),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (leading != null) ...[leading!, const SizedBox(width: 4)],
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? tokens.textPrimary : tokens.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Soft borderless chip for a single piece of entity metadata (DESIGN.md):
/// `tokens.hover` fill, 6px radius, quiet `textSecondary` label — used by
/// the settings entity cards (roles / executors / projects) to break dense
/// dot-separated metadata strings into scannable pieces.
class MetaInfoChip extends StatelessWidget {
  final String label;

  const MetaInfoChip({super.key, required this.label});

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: tokens.hover,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 12, color: tokens.textSecondary),
      ),
    );
  }
}

/// Computes a viewport-clamped maximum height for a modal dialog body.
///
/// Accounts for [MediaQuery.viewInsetsOf] (such as an active soft keyboard),
/// outer viewport [verticalMargin], and any [reservedHeight] outside the
/// constrained body (such as outer dialog padding). Always returns a
/// non-negative value so [BoxConstraints] invariants hold even on tiny
/// viewports.
double responsiveDialogMaxHeight(
  BuildContext context, {
  required double maxHeight,
  double viewportFraction = 0.88,
  double verticalMargin = 48,
  double reservedHeight = 0,
}) {
  final size = MediaQuery.sizeOf(context);
  final viewInsets = MediaQuery.viewInsetsOf(context);
  final availableHeight = math.max(0.0, size.height - viewInsets.vertical);
  final fractionBound = availableHeight * viewportFraction;
  final marginBound = math.max(0.0, availableHeight - verticalMargin);
  final viewportLimit = math.max(
    0.0,
    math.min(fractionBound, marginBound) - reservedHeight,
  );
  return math.max(0.0, math.min(maxHeight, viewportLimit));
}

/// Computes modal dialog [BoxConstraints] clamped to the active viewport
/// (accounting for [MediaQuery.viewInsetsOf] and outer viewport margins).
///
/// On wide viewports, [minWidth], [maxWidth], and optional [maxHeight] are
/// preserved verbatim. On narrow or short viewports (including when a soft
/// keyboard is open), bounds shrink cleanly while preserving
/// `0 <= minWidth <= maxWidth` and `0 <= maxHeight`.
BoxConstraints responsiveDialogConstraints(
  BuildContext context, {
  required double minWidth,
  required double maxWidth,
  double? maxHeight,
  double horizontalMargin = 32,
  double verticalMargin = 48,
  double maxHeightFactor = 0.88,
}) {
  final size = MediaQuery.sizeOf(context);
  final viewInsets = MediaQuery.viewInsetsOf(context);
  final availableWidth = math.max(
    0.0,
    size.width - viewInsets.horizontal - horizontalMargin,
  );
  final clampedMaxWidth = math.max(0.0, math.min(maxWidth, availableWidth));
  final clampedMinWidth = math.max(0.0, math.min(minWidth, clampedMaxWidth));

  final clampedMaxHeight = maxHeight == null
      ? double.infinity
      : responsiveDialogMaxHeight(
          context,
          maxHeight: maxHeight,
          viewportFraction: maxHeightFactor,
          verticalMargin: verticalMargin,
        );

  return BoxConstraints(
    minWidth: clampedMinWidth,
    maxWidth: clampedMaxWidth,
    maxHeight: clampedMaxHeight,
  );
}
