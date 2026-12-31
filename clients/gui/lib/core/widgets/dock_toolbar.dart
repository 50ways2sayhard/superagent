import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../theme/app_visual_tokens.dart';
import 'app_icon_button.dart';
import 'app_tooltip.dart';

/// Width below which [DockToolbar] switches trailing actions to compact
/// icon-only controls and collapses [DockToolbar.overflowActions] into an
/// [FPopoverMenu].
const double kDockToolbarCompactBreakpoint = 340.0;

/// Declarative action descriptor for [DockToolbar] trailing and overflow slots.
class DockToolbarAction {
  final Key? key;
  final IconData icon;
  final Widget? iconWidget;
  final String label;
  final String? tooltip;
  final String? semanticLabel;
  final VoidCallback? onPress;
  final bool destructive;
  final bool loading;
  final FocusNode? focusNode;

  /// When `true` and toolbar width is `>= compactBreakpoint`, renders an
  /// [FButton] with icon + [label]. Below `compactBreakpoint`, switches to a
  /// compact icon-only [AppIconButton.compact] retaining tooltip and semantics.
  final bool showLabelInRegular;
  final FButtonVariant regularVariant;

  const DockToolbarAction({
    this.key,
    required this.icon,
    this.iconWidget,
    required this.label,
    this.tooltip,
    this.semanticLabel,
    required this.onPress,
    this.destructive = false,
    this.loading = false,
    this.focusNode,
    this.showLabelInRegular = false,
    this.regularVariant = FButtonVariant.outline,
  });

  String get effectiveSemanticLabel => semanticLabel ?? label;
  String get effectiveTooltip => tooltip ?? label;
  bool get isEnabled => !loading && onPress != null;
}

/// Shared stateless toolbar primitive for narrow Right Dock tabs (280px–360px+)
/// and wide-mode views.
///
/// Uses [LayoutBuilder] to switch trailing actions to compact icon-only
/// [AppIconButton.compact] triggers and collapse secondary [overflowActions]
/// into an [FPopoverMenu] below [compactBreakpoint] (default 340px), while
/// giving leading selectors flexible space with ellipsis truncation.
class DockToolbar extends StatelessWidget {
  final Widget? leading;
  final Widget Function(BuildContext context, bool isCompact)? leadingBuilder;
  final Widget? center;
  final List<DockToolbarAction> trailingActions;
  final Widget Function(BuildContext context, bool isCompact)? trailingBuilder;
  final List<DockToolbarAction> overflowActions;

  /// When `true`, [overflowActions] render inline alongside [trailingActions]
  /// when width is `>= compactBreakpoint`, and collapse into the [FPopoverMenu]
  /// below [compactBreakpoint]. When `false`, [overflowActions] always live in
  /// the [FPopoverMenu].
  final bool inlineOverflowWhenRegular;
  final Key? overflowButtonKey;
  final String overflowSemanticLabel;
  final double compactBreakpoint;
  final EdgeInsetsGeometry? padding;
  final double minHeight;
  final Color? backgroundColor;
  final bool showBottomBorder;

  const DockToolbar({
    super.key,
    this.leading,
    this.leadingBuilder,
    this.center,
    this.trailingActions = const [],
    this.trailingBuilder,
    this.overflowActions = const [],
    this.inlineOverflowWhenRegular = false,
    this.overflowButtonKey,
    this.overflowSemanticLabel = '更多操作',
    this.compactBreakpoint = kDockToolbarCompactBreakpoint,
    this.padding,
    this.minHeight = 36,
    this.backgroundColor,
    this.showBottomBorder = true,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact =
            constraints.hasBoundedWidth &&
            constraints.maxWidth < compactBreakpoint;
        final resolvedPadding =
            padding ??
            EdgeInsets.symmetric(horizontal: isCompact ? 8 : 10, vertical: 5);
        final leadingWidget =
            leadingBuilder?.call(context, isCompact) ?? leading;
        final customTrailing = trailingBuilder?.call(context, isCompact);

        final inlineActions = <DockToolbarAction>[
          ...trailingActions,
          if (!isCompact && inlineOverflowWhenRegular) ...overflowActions,
        ];
        final menuActions = (!isCompact && inlineOverflowWhenRegular)
            ? const <DockToolbarAction>[]
            : overflowActions;

        final trailingChildren = <Widget>[
          ?customTrailing,
          for (var i = 0; i < inlineActions.length; i++) ...[
            if (i > 0 || customTrailing != null)
              SizedBox(width: isCompact ? 2 : 4),
            _buildActionButton(context, inlineActions[i], isCompact: isCompact),
          ],
          if (menuActions.isNotEmpty) ...[
            if (inlineActions.isNotEmpty || customTrailing != null)
              SizedBox(width: isCompact ? 2 : 4),
            _buildOverflowMenu(context, menuActions),
          ],
        ];

        final showCenter = center != null && !isCompact;

        return Container(
          constraints: BoxConstraints(minHeight: minHeight),
          padding: resolvedPadding,
          decoration: BoxDecoration(
            color: backgroundColor ?? tokens.panel,
            border: showBottomBorder
                ? Border(bottom: BorderSide(color: tokens.hairline))
                : null,
          ),
          child: Row(
            children: [
              if (showCenter) ...[
                if (leadingWidget != null) Flexible(child: leadingWidget),
                const Spacer(),
                center!,
                const Spacer(),
              ] else if (leadingWidget != null) ...[
                Expanded(child: leadingWidget),
                if (trailingChildren.isNotEmpty)
                  SizedBox(width: isCompact ? 4 : 6),
              ] else
                const Spacer(),
              ...trailingChildren,
            ],
          ),
        );
      },
    );
  }

  Widget _buildActionButton(
    BuildContext context,
    DockToolbarAction action, {
    required bool isCompact,
  }) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final iconColor = !action.isEnabled
        ? tokens.actionDisabledFg
        : action.destructive
        ? tokens.dangerText
        : theme.colors.mutedForeground;

    final Widget iconChild =
        action.iconWidget ??
        (action.loading
            ? const SizedBox(
                width: 12,
                height: 12,
                child: ExcludeSemantics(
                  child: SaSpinner(size: SaSpinnerSize.sm),
                ),
              )
            : Icon(action.icon, size: 13.5, color: iconColor));

    if (!isCompact && action.showLabelInRegular) {
      final tooltipMatchesLabel =
          action.tooltip == null || action.tooltip == action.label;
      return AppTooltip(
        message: action.effectiveTooltip,
        excludeFromSemantics: tooltipMatchesLabel,
        child: FButton(
          key: action.key,
          focusNode: action.focusNode,
          variant: action.regularVariant,
          size: FButtonSizeVariant.xs,
          mainAxisSize: MainAxisSize.min,
          prefix: iconChild,
          onPress: action.isEnabled ? action.onPress : null,
          child: Text(action.label),
        ),
      );
    }

    return AppIconButton.compact(
      key: action.key,
      focusNode: action.focusNode,
      semanticLabel: action.effectiveSemanticLabel,
      tooltip: action.effectiveTooltip,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      onPress: action.isEnabled ? action.onPress : null,
      child: iconChild,
    );
  }

  Widget _buildOverflowMenu(
    BuildContext context,
    List<DockToolbarAction> actions,
  ) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final regularActions = actions.where((a) => !a.destructive).toList();
    final destructiveActions = actions.where((a) => a.destructive).toList();

    FItem buildOverflowItem(
      FPopoverController controller,
      DockToolbarAction action, {
      required bool destructive,
    }) {
      final iconColor = !action.isEnabled
          ? tokens.actionDisabledFg
          : destructive
          ? tokens.dangerText
          : tokens.textSecondary;
      final Widget prefixWidget =
          action.iconWidget ??
          (action.loading
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: ExcludeSemantics(
                    child: SaSpinner(size: SaSpinnerSize.sm),
                  ),
                )
              : Icon(action.icon, size: 14, color: iconColor));
      final String? itemTooltip =
          action.tooltip != null &&
              action.tooltip != action.effectiveSemanticLabel
          ? action.tooltip
          : null;
      return FItem(
        key: action.key,
        focusNode: action.focusNode,
        semanticsLabel: action.effectiveSemanticLabel,
        semanticsTooltip: itemTooltip,
        prefix: prefixWidget,
        title: Text(
          action.label,
          style: destructive
              ? theme.typography.body.sm.copyWith(
                  color: action.isEnabled
                      ? tokens.dangerText
                      : tokens.actionDisabledFg,
                )
              : null,
        ),
        onPress: action.isEnabled
            ? () {
                controller.hide();
                action.onPress?.call();
              }
            : null,
      );
    }

    return FPopoverMenu(
      menuAnchor: Alignment.topRight,
      childAnchor: Alignment.bottomRight,
      spacing: const FPortalSpacing(4),
      menuBuilder: (menuContext, controller, _) => [
        if (regularActions.isNotEmpty)
          FItemGroup(
            divider: FItemDivider.none,
            children: [
              for (final action in regularActions)
                buildOverflowItem(controller, action, destructive: false),
            ],
          ),
        if (destructiveActions.isNotEmpty)
          FItemGroup(
            divider: FItemDivider.none,
            children: [
              for (final action in destructiveActions)
                buildOverflowItem(controller, action, destructive: true),
            ],
          ),
      ],
      builder: (ctx, controller, _) => AppIconButton.compact(
        key: overflowButtonKey,
        semanticLabel: overflowSemanticLabel,
        tooltip: overflowSemanticLabel,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        onPress: controller.toggle,
        child: Icon(
          FLucideIcons.ellipsis,
          size: 14,
          color: theme.colors.mutedForeground,
        ),
      ),
    );
  }
}
