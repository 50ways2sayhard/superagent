import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:forui/forui.dart';

import '../theme/app_visual_tokens.dart';

/// Surface, selection, hover, and divider colors tuned for completion popups
/// rendered on top of [AppVisualTokens.elevated].
///
/// In dark mode, [AppVisualTokens.active] (`#2E2E2E`) and [AppVisualTokens.hairline]
/// (`#2E2E2E`) sit only 1 RGB step below [AppVisualTokens.elevated] (`#2F2F2F`)
/// (contrast 1.017), and [AppVisualTokens.hover] (`#262626`) is darker than the
/// popup surface. This palette derives dark interactive fills from `elevated`
/// toward `textPrimary` and upgrades dividers to `borderSubtle` so selection,
/// hover, and separators remain crisp in both themes.
class CompletionPopupColors {
  final Color surface;
  final Color selectedFill;
  final Color selectedBorder;
  final Color hoverFill;
  final Color divider;
  final Color border;

  const CompletionPopupColors({
    required this.surface,
    required this.selectedFill,
    required this.selectedBorder,
    required this.hoverFill,
    required this.divider,
    required this.border,
  });

  factory CompletionPopupColors.of(BuildContext context) {
    final tokens = context.visualTokens;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return CompletionPopupColors(
      surface: tokens.elevated,
      selectedFill: isDark
          ? Color.lerp(tokens.elevated, tokens.textPrimary, 0.07)!
          : tokens.active,
      selectedBorder: tokens.borderFocus,
      hoverFill: isDark
          ? Color.lerp(tokens.elevated, tokens.textPrimary, 0.04)!
          : tokens.hover,
      divider: isDark ? tokens.borderSubtle : tokens.hairline,
      border: tokens.borderSubtle,
    );
  }
}

/// Shared elevated popup shell used by autocomplete menus (`ComposerMentionPopup`
/// and `StructuredSearchBar`) so surface elevation, borders, and dividers stay
/// consistent across Light and Dark themes.
class CompletionPopupSurface extends StatelessWidget {
  final Key? containerKey;
  final EdgeInsetsGeometry? margin;
  final double? maxHeight;
  final double borderRadius;
  final Widget? header;
  final Widget body;
  final Widget? footer;

  const CompletionPopupSurface({
    super.key,
    this.containerKey,
    this.margin,
    this.maxHeight,
    this.borderRadius = AppVisualTokens.radiusMd,
    this.header,
    required this.body,
    this.footer,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final colors = CompletionPopupColors.of(context);
    final headerWidget = header;
    final footerWidget = footer;

    return Material(
      type: MaterialType.transparency,
      child: Container(
        key: containerKey,
        margin: margin,
        constraints: maxHeight != null
            ? BoxConstraints(maxHeight: maxHeight!)
            : null,
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(borderRadius),
          border: Border.all(color: colors.border),
          boxShadow: tokens.popoverShadow,
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (headerWidget != null) ...[
              headerWidget,
              Container(height: 1, color: colors.divider),
            ],
            body,
            if (footerWidget != null) ...[
              Container(height: 1, color: colors.divider),
              footerWidget,
            ],
          ],
        ),
      ),
    );
  }
}

/// Section label (with optional top divider) inside a [CompletionPopupSurface].
class CompletionPopupSectionHeader extends StatelessWidget {
  final String label;
  final bool showTopDivider;

  const CompletionPopupSectionHeader({
    super.key,
    required this.label,
    this.showTopDivider = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final colors = CompletionPopupColors.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showTopDivider)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Container(height: 1, color: colors.divider),
          ),
        Padding(
          padding: EdgeInsets.fromLTRB(8, showTopDivider ? 1 : 3, 8, 2),
          child: Text(
            label,
            style: theme.typography.body.xs.copyWith(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: tokens.textTertiary,
            ),
          ),
        ),
      ],
    );
  }
}

/// Clickable row inside a [CompletionPopupSurface] with accessible Light/Dark
/// selected fill, focus border, hover fill, and a transparent unselected border
/// to prevent 1px vertical jitter during keyboard navigation.
class CompletionPopupRow extends StatelessWidget {
  final Key? itemKey;
  final bool selected;
  final VoidCallback onTap;
  final EdgeInsetsGeometry padding;
  final double borderRadius;
  final Widget child;

  const CompletionPopupRow({
    super.key,
    this.itemKey,
    required this.selected,
    required this.onTap,
    this.padding = const EdgeInsets.symmetric(horizontal: 8, vertical: 6.5),
    this.borderRadius = AppVisualTokens.radiusXs,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final colors = CompletionPopupColors.of(context);
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: itemKey,
        borderRadius: BorderRadius.circular(borderRadius),
        hoverColor: colors.hoverFill,
        onTap: onTap,
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: selected ? colors.selectedFill : Colors.transparent,
            borderRadius: BorderRadius.circular(borderRadius),
            border: Border.all(
              color: selected ? colors.selectedBorder : Colors.transparent,
              width: 1,
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Bidirectionally scrolls a completion popup's [scrollController] so the
/// item at [selectedIndex] is fully visible (handling upward `↑` navigation,
/// downward `↓` navigation, and wrap-around between first and last items).
void scrollCompletionItemIntoView({
  required ScrollController scrollController,
  required int selectedIndex,
  required int itemCount,
  required BuildContext? itemContext,
  double edgePadding = 4.0,
}) {
  if (!scrollController.hasClients || itemCount <= 0) return;
  final pos = scrollController.position;
  final safeIdx = selectedIndex.clamp(0, itemCount - 1);
  if (safeIdx == 0) {
    if (pos.pixels != pos.minScrollExtent) {
      scrollController.jumpTo(pos.minScrollExtent);
    }
    return;
  }
  if (safeIdx == itemCount - 1) {
    if (pos.pixels != pos.maxScrollExtent) {
      scrollController.jumpTo(pos.maxScrollExtent);
    }
    return;
  }
  final renderObject = itemContext?.findRenderObject();
  if (renderObject == null) return;
  final viewport = RenderAbstractViewport.of(renderObject);
  final revealTop =
      (viewport.getOffsetToReveal(renderObject, 0.0).offset - edgePadding)
          .clamp(pos.minScrollExtent, pos.maxScrollExtent);
  final revealBottom =
      (viewport.getOffsetToReveal(renderObject, 1.0).offset + edgePadding)
          .clamp(pos.minScrollExtent, pos.maxScrollExtent);
  if (pos.pixels > revealTop) {
    scrollController.jumpTo(revealTop);
  } else if (pos.pixels < revealBottom && revealTop >= revealBottom) {
    scrollController.jumpTo(revealBottom);
  }
}
