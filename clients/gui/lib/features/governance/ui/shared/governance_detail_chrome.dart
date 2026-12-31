import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/app_tooltip.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Descriptor for an overflow menu entry inside [GovernanceDetailTopBar].
class GovernanceDetailMenuAction {
  final Key? key;
  final IconData? icon;
  final Widget? prefix;
  final String? label;
  final Widget? title;
  final VoidCallback? onPress;
  final bool destructive;

  const GovernanceDetailMenuAction({
    this.key,
    this.icon,
    this.prefix,
    this.label,
    this.title,
    required this.onPress,
    this.destructive = false,
  }) : assert(icon != null || prefix != null),
       assert(label != null || title != null);
}

/// Shared detail top bar with back button and optional `FPopoverMenu`.
class GovernanceDetailTopBar extends StatelessWidget {
  final Key backButtonKey;
  final String backLabel;
  final VoidCallback onBack;
  final bool showMoreMenu;
  final Key? moreMenuKey;
  final List<GovernanceDetailMenuAction> menuActions;

  const GovernanceDetailTopBar({
    super.key,
    required this.backButtonKey,
    required this.backLabel,
    required this.onBack,
    this.showMoreMenu = false,
    this.moreMenuKey,
    this.menuActions = const [],
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        FButton(
          key: backButtonKey,
          variant: FButtonVariant.ghost,
          size: FButtonSizeVariant.xs,
          mainAxisSize: MainAxisSize.min,
          onPress: onBack,
          prefix: const Icon(FLucideIcons.chevronLeft, size: 14),
          child: Text(backLabel),
        ),
        const Spacer(),
        if (showMoreMenu && menuActions.isNotEmpty)
          FPopoverMenu(
            menuAnchor: Alignment.topRight,
            childAnchor: Alignment.bottomRight,
            spacing: const FPortalSpacing(4),
            divider: FItemDivider.none,
            menuBuilder: (_, controller, _) => [
              FItemGroup(
                divider: FItemDivider.none,
                children: [
                  for (final action in menuActions)
                    FItem(
                      key: action.key,
                      variant: action.destructive
                          ? FItemVariant.destructive
                          : FItemVariant.primary,
                      prefix: action.prefix ?? Icon(action.icon, size: 14),
                      title: action.title ?? Text(action.label!),
                      onPress: action.onPress == null
                          ? null
                          : () {
                              controller.hide();
                              action.onPress!();
                            },
                    ),
                ],
              ),
            ],
            builder: (_, controller, _) => AppIconButton(
              key: moreMenuKey,
              semanticLabel: '更多操作',
              variant: FButtonVariant.ghost,
              size: FButtonSizeVariant.xs,
              onPress: controller.toggle,
              child: const Icon(FLucideIcons.ellipsis, size: 16),
            ),
          ),
      ],
    );
  }
}

/// Shared elevated surface card for governance detail sections.
class GovernanceDetailCard extends StatelessWidget {
  final EdgeInsetsGeometry padding;
  final Widget child;

  const GovernanceDetailCard({
    super.key,
    this.padding = const EdgeInsets.all(16),
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: tokens.elevated,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: child,
    );
  }
}

/// Shared hero header card with leading badge/icon, body column, and toggle switch.
class GovernanceDetailHeroCard extends StatelessWidget {
  final Widget? leading;
  final IconData? icon;
  final double iconSize;
  final bool active;
  final List<Widget> body;
  final Key switchKey;
  final String switchLabel;
  final ValueChanged<bool>? onSwitchChanged;
  final String? switchTooltip;
  final CrossAxisAlignment crossAxisAlignment;

  const GovernanceDetailHeroCard({
    super.key,
    this.leading,
    this.icon,
    this.iconSize = 19,
    required this.active,
    required this.body,
    required this.switchKey,
    required this.switchLabel,
    required this.onSwitchChanged,
    this.switchTooltip,
    this.crossAxisAlignment = CrossAxisAlignment.start,
  }) : assert(leading != null || icon != null);

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    Widget toggle = Transform.scale(
      scale: 0.72,
      alignment: Alignment.centerRight,
      child: SaSwitch(
        key: switchKey,
        semanticLabel: switchLabel,
        value: active,
        onChanged: onSwitchChanged,
      ),
    );
    if (switchTooltip != null) {
      toggle = AppTooltip(
        message: switchTooltip!,
        excludeFromSemantics: true,
        child: toggle,
      );
    }
    return GovernanceDetailCard(
      child: Row(
        crossAxisAlignment: crossAxisAlignment,
        children: [
          leading ??
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: tokens.softCard,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
                ),
                alignment: Alignment.center,
                child: Icon(
                  icon,
                  size: iconSize,
                  color: active ? tokens.textPrimary : tokens.textTertiary,
                ),
              ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: body,
            ),
          ),
          const SizedBox(width: 12),
          toggle,
        ],
      ),
    );
  }
}

/// Shared wiring around [InlineErrorBanner] for governance detail save errors.
class GovernanceDetailSaveErrorBanner extends StatelessWidget {
  final Key? bannerKey;
  final String message;
  final bool isAdmin;
  final String? saveErrorAction;
  final Map<String, VoidCallback> retryActions;
  final bool retryDisabled;
  final Key? retryKey;
  final VoidCallback? onDismiss;
  final Key? dismissKey;

  const GovernanceDetailSaveErrorBanner({
    super.key,
    this.bannerKey,
    required this.message,
    this.isAdmin = true,
    this.saveErrorAction,
    this.retryActions = const {},
    this.retryDisabled = false,
    this.retryKey,
    this.onDismiss,
    this.dismissKey,
  });

  @override
  Widget build(BuildContext context) {
    return InlineErrorBanner(
      key: bannerKey,
      message: message,
      onRetry: isAdmin && saveErrorAction != null
          ? retryActions[saveErrorAction]
          : null,
      retryDisabled: retryDisabled,
      retryKey: retryKey,
      onDismiss: onDismiss,
      dismissKey: dismissKey,
    );
  }
}

/// Visual tone for [GovernanceDetailInlineCallout].
enum GovernanceDetailCalloutTone { danger, success, warning }

/// Compact inline callout for validation errors, test results, and warnings.
class GovernanceDetailInlineCallout extends StatelessWidget {
  final String message;
  final GovernanceDetailCalloutTone tone;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;

  const GovernanceDetailInlineCallout({
    super.key,
    required this.message,
    this.tone = GovernanceDetailCalloutTone.danger,
    this.padding = const EdgeInsets.all(10),
    this.margin,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final (bgColor, textColor) = switch (tone) {
      GovernanceDetailCalloutTone.danger => (
        tokens.dangerSurface,
        tokens.dangerText,
      ),
      GovernanceDetailCalloutTone.success => (
        tokens.statusSuccessSurface,
        tokens.statusSuccess,
      ),
      GovernanceDetailCalloutTone.warning => (
        tokens.statusWarningSurface,
        tokens.statusWarning,
      ),
    };
    return Container(
      padding: padding,
      margin: margin,
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
      ),
      child: Text(
        message,
        style: context.theme.typography.body.xs.copyWith(color: textColor),
      ),
    );
  }
}

/// Shared bottom action bar with optional leading action and right-aligned trailing actions.
class GovernanceDetailActionBar extends StatelessWidget {
  final Widget? leading;
  final List<Widget> trailing;
  final double spacing;

  const GovernanceDetailActionBar({
    super.key,
    this.leading,
    required this.trailing,
    this.spacing = 8,
  });

  @override
  Widget build(BuildContext context) {
    final items = <Widget>[
      for (var i = 0; i < trailing.length; i++) ...[
        if (i > 0) SizedBox(width: spacing),
        trailing[i],
      ],
    ];
    return Row(
      mainAxisAlignment: leading == null
          ? MainAxisAlignment.end
          : MainAxisAlignment.start,
      children: [
        if (leading != null) ...[leading!, const Spacer()],
        ...items,
      ],
    );
  }
}
