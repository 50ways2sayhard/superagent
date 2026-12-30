import 'dart:math' as math;

import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_visual_tokens.dart';
import 'app_icon_button.dart';
import 'focusable_interactive_control.dart';

export 'min_target_box.dart';

/// Shared compact interactive chip/link/button primitive backed by
/// [FocusableInteractiveControl].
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
      minTargetSize: minSize,
      targetAlignment: alignment,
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
      builder: builder,
      child: child,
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

/// Secondary-tier filter tab: bold text + a thin underline when selected, no
/// fill. Use this when the tab row sits directly below another pill-style tab
/// strip (e.g. the dock's inner content tabs under its workspace tab strip) —
/// stacking two identical pill rows reads as flat/confusing, so the nested row
/// should be one notch quieter than the row above it.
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

/// Describes a single action rendered by [CompactActionCluster], either as an
/// inline [FButton] on wide layouts or as an [FItem] inside an [FPopoverMenu]
/// on narrow layouts.
class CompactActionItem {
  final Key? key;
  final String label;
  final IconData? icon;
  final bool showIconInline;
  final bool isBusy;
  final VoidCallback? onPress;
  final FButtonVariant variant;
  final bool destructive;

  const CompactActionItem({
    this.key,
    required this.label,
    this.icon,
    this.showIconInline = false,
    this.isBusy = false,
    required this.onPress,
    this.variant = FButtonVariant.ghost,
    this.destructive = false,
  });

  bool get enabled => !isBusy && onPress != null;
}

/// Responsive action cluster that switches between inline [FButton] controls
/// above [collapseBelowWidth] and a compact primary action plus [FPopoverMenu]
/// overflow menu below [collapseBelowWidth].
///
/// When [leading] is supplied, it is placed inside an [Expanded] slot beside
/// the actions inside the same [LayoutBuilder], ensuring the width threshold is
/// evaluated against the true bounded card/row/drawer width rather than an
/// unbounded [Row] child constraint.
class CompactActionCluster extends StatelessWidget {
  final Widget? leading;
  final CompactActionItem? primaryAction;
  final List<CompactActionItem> secondaryActions;
  final double collapseBelowWidth;
  final double? availableWidth;
  final CrossAxisAlignment crossAxisAlignment;
  final double leadingSpacing;
  final double actionSpacing;
  final Key? overflowButtonKey;
  final String overflowSemanticLabel;
  final AlignmentGeometry menuAnchor;
  final AlignmentGeometry childAnchor;

  const CompactActionCluster({
    super.key,
    this.leading,
    this.primaryAction,
    this.secondaryActions = const [],
    this.collapseBelowWidth = 480,
    this.availableWidth,
    this.crossAxisAlignment = CrossAxisAlignment.center,
    this.leadingSpacing = 8,
    this.actionSpacing = 4,
    this.overflowButtonKey,
    this.overflowSemanticLabel = '更多操作',
    this.menuAnchor = Alignment.topRight,
    this.childAnchor = Alignment.bottomRight,
  });

  Widget _buildInlineButton(BuildContext context, CompactActionItem item) {
    final theme = context.theme;
    return FButton(
      key: item.key,
      variant: item.variant,
      size: FButtonSizeVariant.xs,
      mainAxisSize: MainAxisSize.min,
      prefix: item.isBusy
          ? const ExcludeSemantics(
              child: SizedBox(
                width: 12,
                height: 12,
                child: FCircularProgress(size: FCircularProgressSizeVariant.xs),
              ),
            )
          : (item.showIconInline && item.icon != null
                ? Icon(item.icon, size: 12)
                : null),
      onPress: item.enabled ? item.onPress : null,
      child: Text(
        item.label,
        style: item.destructive && item.enabled
            ? TextStyle(color: theme.colors.destructive)
            : null,
      ),
    );
  }

  Widget _buildOverflowMenu(
    BuildContext context,
    List<CompactActionItem> items,
  ) {
    final normalItems = <CompactActionItem>[];
    final destructiveItems = <CompactActionItem>[];
    for (final item in items) {
      if (item.destructive) {
        destructiveItems.add(item);
      } else {
        normalItems.add(item);
      }
    }

    FItem buildMenuItem(
      CompactActionItem item,
      FPopoverController controller,
    ) => FItem(
      key: item.key,
      variant: item.destructive
          ? FItemVariant.destructive
          : FItemVariant.primary,
      enabled: item.enabled,
      prefix: item.isBusy
          ? const ExcludeSemantics(
              child: SizedBox(
                width: 12,
                height: 12,
                child: FCircularProgress(size: FCircularProgressSizeVariant.xs),
              ),
            )
          : (item.icon != null ? Icon(item.icon, size: 14) : null),
      title: Text(item.label),
      onPress: item.enabled
          ? () {
              controller.hide();
              item.onPress!();
            }
          : null,
    );

    final hasBothGroups = normalItems.isNotEmpty && destructiveItems.isNotEmpty;

    return FPopoverMenu(
      menuAnchor: menuAnchor,
      childAnchor: childAnchor,
      spacing: const FPortalSpacing(4),
      divider: hasBothGroups ? FItemDivider.full : FItemDivider.none,
      menuBuilder: (menuContext, controller, _) => [
        if (normalItems.isNotEmpty)
          FItemGroup(
            divider: FItemDivider.none,
            children: [
              for (final item in normalItems) buildMenuItem(item, controller),
            ],
          ),
        if (destructiveItems.isNotEmpty)
          FItemGroup(
            divider: FItemDivider.none,
            children: [
              for (final item in destructiveItems)
                buildMenuItem(item, controller),
            ],
          ),
      ],
      builder: (ctx, controller, _) => AppIconButton(
        key: overflowButtonKey,
        semanticLabel: overflowSemanticLabel,
        variant: FButtonVariant.ghost,
        size: FButtonSizeVariant.xs,
        onPress: controller.toggle,
        child: const Icon(FLucideIcons.ellipsis, size: 16),
      ),
    );
  }

  Widget _buildActions(BuildContext context, bool compact) {
    final controls = <Widget>[];
    if (!compact) {
      if (primaryAction != null) {
        controls.add(_buildInlineButton(context, primaryAction!));
      }
      for (final item in secondaryActions) {
        if (controls.isNotEmpty && actionSpacing > 0) {
          controls.add(SizedBox(width: actionSpacing));
        }
        controls.add(_buildInlineButton(context, item));
      }
    } else {
      if (primaryAction != null) {
        controls.add(_buildInlineButton(context, primaryAction!));
      }
      if (secondaryActions.isNotEmpty) {
        if (controls.isNotEmpty && actionSpacing > 0) {
          controls.add(SizedBox(width: actionSpacing));
        }
        controls.add(_buildOverflowMenu(context, secondaryActions));
      }
    }

    if (controls.isEmpty) return const SizedBox.shrink();
    if (controls.length == 1) return controls.first;
    return Row(mainAxisSize: MainAxisSize.min, children: controls);
  }

  @override
  Widget build(BuildContext context) {
    final hasAnyAction = primaryAction != null || secondaryActions.isNotEmpty;
    if (!hasAnyAction) {
      return leading ?? const SizedBox.shrink();
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final effectiveWidth =
            availableWidth ??
            (constraints.hasBoundedWidth
                ? constraints.maxWidth
                : MediaQuery.sizeOf(context).width);
        final compact = effectiveWidth < collapseBelowWidth;
        final actionsWidget = _buildActions(context, compact);

        if (leading == null) return actionsWidget;
        return Row(
          crossAxisAlignment: crossAxisAlignment,
          children: [
            Expanded(child: leading!),
            if (leadingSpacing > 0) SizedBox(width: leadingSpacing),
            actionsWidget,
          ],
        );
      },
    );
  }
}
