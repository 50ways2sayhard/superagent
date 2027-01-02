import 'dart:math' as math;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../theme/app_visual_tokens.dart';
import 'accessible_popover.dart';
import 'app_tooltip.dart';
import 'board_shortcut_isolation_scope.dart';
import 'focusable_interactive_control.dart';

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
    final sa = context.saTokens;
    final borderRadius = BorderRadius.circular(radius);

    final Color bg;
    final BoxBorder border;

    switch (variant) {
      case EditorialCardVariant.elevated:
        bg = sa.isDark ? sa.surfaceContainerLow : sa.surface;
        border = Border.all(color: selected ? sa.outline : sa.outlineVariant);
      case EditorialCardVariant.soft:
        bg = sa.surfaceContainerLow;
        border = Border.all(color: selected ? sa.outline : sa.outlineVariant);
    }

    return Container(
      key: cardKey,
      margin: margin,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: borderRadius,
        border: border,
      ),
      child: padding != null ? Padding(padding: padding!, child: child) : child,
    );
  }
}

/// Unified compact receipt surface shared by system notices, child-ticket
/// report receipts, plan change receipts, and control action confirmations.
/// Uses `saTokens` tonal fill (`surfaceContainerLow` / `calloutErrorWash`),
/// 1px `outlineVariant` hairline border, and zero drop shadow.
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
    this.radius = SaTokens.radiusDefault,
    this.padding,
    this.foregroundDecoration,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final sa = context.saTokens;
    final borderRadius = BorderRadius.circular(radius);
    return AnimatedContainer(
      key: cardKey,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      padding: padding,
      decoration: BoxDecoration(
        color: danger ? tokens.dangerSurface : sa.surfaceContainerLow,
        borderRadius: borderRadius,
        border: Border.all(
          color: danger ? tokens.dangerBorder : sa.outlineVariant,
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
class EditorialGhostAction extends StatelessWidget {
  final IconData? icon;
  final String label;
  final String? semanticLabel;
  final IconData? trailingIcon;
  final VoidCallback? onTap;
  final String? tooltip;
  final Color? foregroundColor;
  final bool compact;
  final FocusNode? focusNode;
  final bool? expanded;

  const EditorialGhostAction({
    super.key,
    this.icon,
    required this.label,
    this.semanticLabel,
    this.trailingIcon,
    this.onTap,
    this.tooltip,
    this.foregroundColor,
    this.compact = false,
    this.focusNode,
    this.expanded,
  }) : assert(
         (semanticLabel != null && semanticLabel != '') ||
             label != '' ||
             (tooltip != null && tooltip != ''),
         'EditorialGhostAction requires a non-empty semanticLabel, label, or tooltip.',
       );

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final enabled = onTap != null;
    final hasLabel = label.isNotEmpty;
    final hasTooltip = tooltip != null && tooltip!.isNotEmpty;
    final explicitSemantic = semanticLabel?.trim();
    final trimmedLabel = label.trim();
    final trimmedTooltip = tooltip?.trim();
    final effectiveSemanticLabel =
        (explicitSemantic != null && explicitSemantic.isNotEmpty)
        ? explicitSemantic
        : (trimmedLabel.isNotEmpty ? trimmedLabel : trimmedTooltip);
    final radius = BorderRadius.circular(AppVisualTokens.radiusXs);

    return FocusableInteractiveControl(
      focusNode: focusNode,
      expanded: expanded,
      onTap: onTap,
      enabled: enabled,
      disabledMouseCursor: MouseCursor.defer,
      borderRadius: radius,
      semanticLabel: effectiveSemanticLabel,
      builder: (context, hovered, _) {
        final fg =
            foregroundColor ??
            (enabled && hovered ? tokens.textPrimary : tokens.textSecondary);
        final effectiveFg = enabled ? fg : AppVisualTokens.disabledOf(fg);
        Widget inner = DecoratedBox(
          decoration: BoxDecoration(
            color: enabled && hovered ? tokens.hover : Colors.transparent,
            borderRadius: radius,
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 5 : 6,
              vertical: compact ? 3 : 4,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 12.5, color: effectiveFg),
                  if (hasLabel) SizedBox(width: compact ? 3.5 : 4.5),
                ],
                if (hasLabel)
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: compact ? 11.5 : 12,
                      fontWeight: FontWeight.w500,
                      color: effectiveFg,
                      height: 1.2,
                    ),
                  ),
                if (trailingIcon != null) ...[
                  const SizedBox(width: 2.5),
                  Icon(trailingIcon, size: 12, color: effectiveFg),
                ],
              ],
            ),
          ),
        );
        if (hasTooltip) {
          inner = AppTooltip(
            message: tooltip!,
            excludeFromSemantics: true,
            child: inner,
          );
        }
        return inner;
      },
    );
  }
}

/// Loomr-style inline `暂缓 ⌄` menu trigger backed by [AccessiblePopoverMenu].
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
    return BoardShortcutIsolationScope(
      child: Semantics(
        container: true,
        child: AccessiblePopoverMenu(
          alignEnd: true,
          popupGap: 4,
          minWidth: 132,
          entries: <SaMenuEntry>[
            SaMenuItem(
              key: key4h,
              icon: const Icon(LucideIcons.clock, size: 14),
              label: '4 小时',
              onSelected: () => onSnooze(const Duration(hours: 4)),
            ),
            SaMenuItem(
              key: key1d,
              icon: const Icon(LucideIcons.clock, size: 14),
              label: '1 天',
              onSelected: () => onSnooze(const Duration(days: 1)),
            ),
            SaMenuItem(
              key: key3d,
              icon: const Icon(LucideIcons.clock, size: 14),
              label: '3 天',
              onSelected: () => onSnooze(const Duration(days: 3)),
            ),
          ],
          triggerBuilder: (ctx, expanded, triggerFocusNode, toggle) =>
              EditorialGhostAction(
                key: triggerKey,
                focusNode: triggerFocusNode,
                expanded: expanded,
                label: label,
                trailingIcon: LucideIcons.chevronDown,
                compact: compact,
                tooltip: '暂缓提醒',
                onTap: disabled ? null : toggle,
              ),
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
