import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../theme/app_visual_tokens.dart';
import 'app_tooltip.dart';
import 'layout_primitives.dart';

/// Attention-based surface elevation tiers for cards across the workbench and dock:
/// - [elevated]: High-attention items requiring immediate human decision (`tokens.elevated`, subtle border, soft shadow).
/// - [soft]: Active/informational/settled items with warm tonal separation and zero shadow (`tokens.softCard`).
enum EditorialCardVariant { elevated, soft }

/// Shared card surface container implementing the 3-tier attention elevation model.
class EditorialCardSurface extends StatelessWidget {
  final EditorialCardVariant variant;
  final bool selected;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final Key? cardKey;
  final Widget child;

  const EditorialCardSurface({
    super.key,
    required this.variant,
    this.selected = false,
    this.radius = 16.0,
    this.padding,
    this.margin,
    this.cardKey,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final borderRadius = BorderRadius.circular(radius);

    final Color bg;
    final BoxBorder? border;
    final List<BoxShadow>? shadow;

    switch (variant) {
      case EditorialCardVariant.elevated:
        bg = tokens.elevated;
        border = Border.all(
          color: selected
              ? tokens.borderFocus
              : (isDark ? tokens.borderSubtle : tokens.hairline),
        );
        shadow = tokens.cardShadow;
      case EditorialCardVariant.soft:
        bg = tokens.softCard;
        border = selected
            ? Border.all(color: tokens.borderFocus)
            : (isDark ? Border.all(color: tokens.hairline) : null);
        shadow = null;
    }

    return Container(
      key: cardKey,
      margin: margin,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: borderRadius,
        border: border,
        boxShadow: shadow,
      ),
      child: padding != null ? Padding(padding: padding!, child: child) : child,
    );
  }
}

/// Unified Loomr-style compact receipt surface shared by system notices,
/// child-ticket report receipts, plan change receipts, and control action
/// confirmations. Uses consistent tonal fill (`softCard` / `dangerSurface`),
/// 1px hairline border, and zero drop shadow.
class EditorialReceiptSurface extends StatelessWidget {
  final Key? cardKey;
  final bool danger;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final Decoration? foregroundDecoration;
  final Widget child;

  const EditorialReceiptSurface({
    super.key,
    this.cardKey,
    this.danger = false,
    this.radius = AppVisualTokens.radiusMd,
    this.padding,
    this.foregroundDecoration,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final borderRadius = BorderRadius.circular(radius);
    return AnimatedContainer(
      key: cardKey,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      padding: padding,
      decoration: BoxDecoration(
        color: danger ? tokens.dangerSurface : tokens.softCard,
        borderRadius: borderRadius,
        border: Border.all(
          color: danger
              ? tokens.dangerText.withValues(alpha: 0.28)
              : tokens.hairline,
        ),
      ),
      foregroundDecoration: foregroundDecoration,
      child: child,
    );
  }
}

/// Loomr-inspired single-line editorial metadata header:
/// `● 状态 · 3m · #project` with optional trailing controls.
///
/// [statusLabel] is always emitted as its own [Text] widget so callers and
/// tests can locate or target the status independently of elapsed time/project.
class EditorialMetaHeader extends StatelessWidget {
  final Widget? leading;
  final String statusLabel;
  final Key? statusKey;
  final bool statusMuted;
  final String? elapsed;
  final List<String> metaSegments;
  final List<Widget> extraWidgets;
  final Widget? trailing;

  const EditorialMetaHeader({
    super.key,
    this.leading,
    required this.statusLabel,
    this.statusKey,
    this.statusMuted = false,
    this.elapsed,
    this.metaSegments = const [],
    this.extraWidgets = const [],
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final segments = <String>[
      if (elapsed != null && elapsed!.trim().isNotEmpty) elapsed!.trim(),
      for (final seg in metaSegments)
        if (seg.trim().isNotEmpty) seg.trim(),
    ];

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (leading != null) ...[leading!, const SizedBox(width: 6)],
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 140),
          child: Text(
            statusLabel,
            key: statusKey,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: statusMuted ? FontWeight.w500 : FontWeight.w600,
              color: statusMuted ? tokens.textTertiary : tokens.textPrimary,
              height: 1.25,
              leadingDistribution: TextLeadingDistribution.even,
            ),
          ),
        ),
        for (final extra in extraWidgets) ...[const SizedBox(width: 6), extra],
        if (segments.isNotEmpty) ...[
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              '· ${segments.join(' · ')}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w400,
                color: tokens.textTertiary,
                height: 1.25,
                leadingDistribution: TextLeadingDistribution.even,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ] else
          const Spacer(),
        if (trailing != null) ...[const SizedBox(width: 6), trailing!],
      ],
    );
  }
}

/// Borderless hover-tinted ghost footer action (`引用`, `暂缓 ⌄`, `恢复提醒`).
class EditorialGhostAction extends StatefulWidget {
  final IconData? icon;
  final String label;
  final IconData? trailingIcon;
  final VoidCallback? onTap;
  final String? tooltip;
  final Color? foregroundColor;
  final bool compact;

  const EditorialGhostAction({
    super.key,
    this.icon,
    required this.label,
    this.trailingIcon,
    this.onTap,
    this.tooltip,
    this.foregroundColor,
    this.compact = false,
  });

  @override
  State<EditorialGhostAction> createState() => _EditorialGhostActionState();
}

class _EditorialGhostActionState extends State<EditorialGhostAction> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final enabled = widget.onTap != null;
    final hasLabel = widget.label.isNotEmpty;
    final fg =
        widget.foregroundColor ??
        (enabled && _hovered ? tokens.textPrimary : tokens.textSecondary);
    final effectiveFg = enabled ? fg : fg.withValues(alpha: 0.48);

    Widget content = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          hoverColor: tokens.hover,
          onTap: widget.onTap,
          child: MinTargetBox(
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: widget.compact ? 5 : 6,
                vertical: widget.compact ? 3 : 4,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.icon != null) ...[
                    Icon(widget.icon, size: 12.5, color: effectiveFg),
                    if (hasLabel) SizedBox(width: widget.compact ? 3.5 : 4.5),
                  ],
                  if (hasLabel)
                    Text(
                      widget.label,
                      style: TextStyle(
                        fontSize: widget.compact ? 11.5 : 12,
                        fontWeight: FontWeight.w500,
                        color: effectiveFg,
                        height: 1.2,
                      ),
                    ),
                  if (widget.trailingIcon != null) ...[
                    const SizedBox(width: 2.5),
                    Icon(widget.trailingIcon, size: 12, color: effectiveFg),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      content = AppTooltip(message: widget.tooltip!, child: content);
    }
    return content;
  }
}

/// Loomr-style inline `暂缓 ⌄` menu trigger backed by Forui's [FPopoverMenu].
class EditorialSnoozeMenu extends StatelessWidget {
  final Key? triggerKey;
  final Key? key4h;
  final Key? key1d;
  final Key? key3d;
  final bool disabled;
  final bool compact;
  final String label;
  final ValueChanged<Duration> onSnooze;

  const EditorialSnoozeMenu({
    super.key,
    this.triggerKey,
    this.key4h,
    this.key1d,
    this.key3d,
    this.disabled = false,
    this.compact = false,
    this.label = '暂缓',
    required this.onSnooze,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      child: FPopoverMenu(
        menuAnchor: Alignment.topRight,
        childAnchor: Alignment.bottomRight,
        spacing: const FPortalSpacing(4),
        divider: FItemDivider.none,
        menuBuilder: (menuContext, controller, _) => [
          FItemGroup(
            divider: FItemDivider.none,
            children: [
              FItem(
                key: key4h,
                prefix: const Icon(FLucideIcons.clock, size: 14),
                title: const Text('4 小时'),
                onPress: () {
                  controller.hide();
                  onSnooze(const Duration(hours: 4));
                },
              ),
              FItem(
                key: key1d,
                prefix: const Icon(FLucideIcons.clock, size: 14),
                title: const Text('1 天'),
                onPress: () {
                  controller.hide();
                  onSnooze(const Duration(days: 1));
                },
              ),
              FItem(
                key: key3d,
                prefix: const Icon(FLucideIcons.clock, size: 14),
                title: const Text('3 天'),
                onPress: () {
                  controller.hide();
                  onSnooze(const Duration(days: 3));
                },
              ),
            ],
          ),
        ],
        builder: (ctx, controller, _) => EditorialGhostAction(
          key: triggerKey,
          label: label,
          trailingIcon: FLucideIcons.chevronDown,
          compact: compact,
          tooltip: '暂缓提醒',
          onTap: disabled ? null : controller.toggle,
        ),
      ),
    );
  }
}

/// Responsive editorial card footer pairing an optional truncated handle or
/// metadata [leading] widget with bounded wrapping [actions].
///
/// On wide surfaces (`maxWidth >= compactBreakpoint`) [leading] and [actions]
/// share one horizontal row while keeping [actions] bounded so the handle is
/// never crushed. On narrower panes, [actions] wrap cleanly onto a second line
/// below [leading] without causing RenderFlex overflow.
class EditorialCardFooter extends StatelessWidget {
  final Widget? leading;
  final List<Widget> actions;
  final double spacing;
  final double runSpacing;
  final double compactBreakpoint;

  const EditorialCardFooter({
    super.key,
    this.leading,
    this.actions = const [],
    this.spacing = 8.0,
    this.runSpacing = 8.0,
    this.compactBreakpoint = 380.0,
  });

  @override
  Widget build(BuildContext context) {
    final hasLeading = leading != null;
    final hasActions = actions.isNotEmpty;
    if (!hasLeading && !hasActions) {
      return const SizedBox.shrink();
    }

    Widget buildActionsWrap({WrapAlignment alignment = WrapAlignment.start}) {
      return Wrap(
        alignment: alignment,
        spacing: spacing,
        runSpacing: runSpacing,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: actions,
      );
    }

    if (!hasLeading) {
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: buildActionsWrap(),
      );
    }
    if (!hasActions) {
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: leading!,
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        if (!maxWidth.isFinite || maxWidth < compactBreakpoint) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              leading!,
              SizedBox(height: runSpacing),
              buildActionsWrap(),
            ],
          );
        }

        // Reserve at least 120px for the leading handle/metadata so bounded
        // action wrapping never crushes it into an unreadable sliver.
        final maxActionsWidth = math.max(0.0, maxWidth - 120.0 - spacing);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: leading!,
              ),
            ),
            SizedBox(width: spacing),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxActionsWidth),
              child: buildActionsWrap(alignment: WrapAlignment.end),
            ),
          ],
        );
      },
    );
  }
}
