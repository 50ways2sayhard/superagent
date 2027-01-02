import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../theme/app_visual_tokens.dart';
import 'focusable_interactive_control.dart';

/// Surface, selection, hover, and divider colors tuned for completion popups
/// rendered on top of [SaTokens.overlayBg].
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
    final isDark = tokens.elevated.computeLuminance() < 0.2;
    return CompletionPopupColors(
      surface: tokens.elevated,
      selectedFill: isDark
          ? Color.alphaBlend(SaTokens.dark.overlaySelectedBg, tokens.active)
          : tokens.active,
      selectedBorder: tokens.borderFocus,
      hoverFill: tokens.hover,
      divider: tokens.hairline,
      border: tokens.borderSubtle,
    );
  }
}

/// Shared elevated popup shell used by autocomplete menus (`ComposerMentionPopup`
/// and `StructuredSearchBar`) aligned with `superagent_ui` overlay tokens.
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
    final t = context.saTokens;
    final colors = CompletionPopupColors.of(context);
    final headerWidget = header;
    final footerWidget = footer;
    final outerRadius = BorderRadius.circular(borderRadius);
    final innerRadius = outerRadius;

    return Container(
      key: containerKey,
      margin: margin,
      constraints: maxHeight != null
          ? BoxConstraints(maxHeight: maxHeight!)
          : null,
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: outerRadius,
        boxShadow: t.overlayShadow,
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: outerRadius,
        border: Border.all(color: colors.border),
      ),
      child: ClipRRect(
        borderRadius: innerRadius,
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
    final t = context.saTokens;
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
            textHeightBehavior: SaTypography.textHeightBehavior,
            style: SaTypography.labelSm.copyWith(
              fontSize: 10.5,
              fontWeight: SaTypography.weightSemibold,
              color: t.onSurfaceVariant,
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
class CompletionPopupRow extends StatefulWidget {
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
  State<CompletionPopupRow> createState() => _CompletionPopupRowState();
}

class _CompletionPopupRowState extends State<CompletionPopupRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = CompletionPopupColors.of(context);
    final borderColor = widget.selected
        ? colors.selectedBorder
        : const Color(0x00000000);

    return FocusableInteractiveControl(
      key: widget.itemKey,
      onTap: widget.onTap,
      borderRadius: BorderRadius.circular(widget.borderRadius),
      excludeSemantics: false,
      builder: (context, hovered, _) {
        final effectiveHovered = hovered || _hovered;
        final bg = widget.selected
            ? colors.selectedFill
            : (effectiveHovered ? colors.hoverFill : const Color(0x00000000));
        return MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: Container(
            padding: widget.padding,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(widget.borderRadius),
              border: Border.all(color: borderColor, width: 1),
            ),
            child: widget.child,
          ),
        );
      },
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
