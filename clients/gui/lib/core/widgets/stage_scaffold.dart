import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../theme/app_visual_tokens.dart';
import 'async_state_widgets.dart';
import 'live_status_region.dart';
import 'list_page_scaffold.dart';
import 'search_result_status.dart';
import 'semantic_heading.dart';

/// Primary creation action displayed in [StageHeader].
class StageHeaderAction {
  final Key? key;
  final String label;
  final VoidCallback? onPress;
  final IconData icon;

  const StageHeaderAction({
    this.key,
    required this.label,
    required this.onPress,
    this.icon = LucideIcons.plus,
  });
}

/// Shared stage header with consistent title, optional count, optional
/// subtitle, primary creation CTA (`FButtonVariant.primary`,
/// `FButtonSizeVariant.sm`, `LucideIcons.plus` prefix), and optional overflow
/// menu. Wraps cleanly at narrow widths without clipping.
class StageHeader extends StatelessWidget {
  final String title;
  final Key? titleKey;
  final String? subtitle;
  final int? itemCount;
  final String Function(int count)? itemCountFormatter;
  final StageHeaderAction? secondaryAction;
  final StageHeaderAction? primaryAction;
  final Widget? statusIndicator;
  final Widget? overflowMenu;
  final TextStyle? titleStyle;
  final int headingLevel;

  const StageHeader({
    super.key,
    required this.title,
    this.titleKey,
    this.subtitle,
    this.itemCount,
    this.itemCountFormatter,
    this.secondaryAction,
    this.primaryAction,
    this.statusIndicator,
    this.overflowMenu,
    this.titleStyle,
    this.headingLevel = 2,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final sa = context.saTokens;
    final displayTitle = itemCount == null
        ? title
        : (itemCountFormatter != null
              ? '$title${itemCountFormatter!(itemCount!)}'
              : '$title（$itemCount）');
    final effectiveTitleStyle =
        titleStyle ??
        theme.typography.body.lg.copyWith(
          fontSize: 24,
          height: 1.25,
          letterSpacing: -0.36,
          fontWeight: FontWeight.w600,
          color: sa.onSurface,
        );

    final hasActions =
        statusIndicator != null ||
        secondaryAction != null ||
        primaryAction != null ||
        overflowMenu != null;
    final trimmedSubtitle = subtitle?.trim();
    final hasSubtitle = trimmedSubtitle != null && trimmedSubtitle.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: double.infinity,
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 8,
            children: [
              SemanticHeading(
                level: headingLevel,
                child: Text(
                  displayTitle,
                  key: titleKey,
                  style: effectiveTitleStyle,
                ),
              ),
              if (hasActions)
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ?statusIndicator,
                    if (secondaryAction != null)
                      SaButton.custom(
                        key: secondaryAction!.key,
                        variant: SaButtonVariant.outline,
                        size: SaButtonSize.sm,
                        mainAxisSize: MainAxisSize.min,
                        leading: Icon(secondaryAction!.icon, size: 14),
                        onPressed: secondaryAction!.onPress,
                        child: Text(secondaryAction!.label),
                      ),
                    if (primaryAction != null)
                      SaButton.custom(
                        key: primaryAction!.key,
                        variant: SaButtonVariant.primary,
                        size: SaButtonSize.sm,
                        mainAxisSize: MainAxisSize.min,
                        leading: Icon(primaryAction!.icon, size: 14),
                        onPressed: primaryAction!.onPress,
                        child: Text(primaryAction!.label),
                      ),
                    ?overflowMenu,
                  ],
                ),
            ],
          ),
        ),
        if (hasSubtitle) ...[
          const SizedBox(height: 4),
          Text(
            trimmedSubtitle,
            style: theme.typography.body.xs.copyWith(
              fontSize: 13,
              height: 1.45,
              color: sa.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}

/// Compact inline busy indicator shown in a stage header or section bar while a
/// stage-level mutation is in flight.
class StageSavingIndicator extends StatelessWidget {
  final String label;

  const StageSavingIndicator({super.key, this.label = '正在保存…'});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const ExcludeSemantics(
          child: SizedBox(
            width: 12,
            height: 12,
            child: SaSpinner(size: SaSpinnerSize.sm),
          ),
        ),
        const SizedBox(width: 6),
        LiveStatusRegion(
          label: label,
          child: Text(
            label,
            style: theme.typography.body.xs.copyWith(
              color: tokens.textSecondary,
            ),
          ),
        ),
      ],
    );
  }
}

/// Compact action button that disables itself, swaps its label, and shows a
/// decorative inline spinner while an asynchronous action is in flight.
class InlineBusyButton extends StatelessWidget {
  final Key? buttonKey;
  final bool isBusy;
  final String idleLabel;
  final String busyLabel;
  final VoidCallback? onPress;
  final SaButtonVariant variant;
  final SaButtonSize size;
  final MainAxisSize mainAxisSize;

  const InlineBusyButton({
    super.key,
    this.buttonKey,
    required this.isBusy,
    required this.idleLabel,
    required this.busyLabel,
    required this.onPress,
    this.variant = SaButtonVariant.outline,
    this.size = SaButtonSize.xs,
    this.mainAxisSize = MainAxisSize.min,
  });

  @override
  Widget build(BuildContext context) {
    return SaButton.custom(
      key: buttonKey,
      variant: variant,
      size: size,
      mainAxisSize: mainAxisSize,
      leading: isBusy ? const ButtonLoadingSpinner(dimension: 12) : null,
      onPressed: isBusy ? null : onPress,
      child: Text(isBusy ? busyLabel : idleLabel),
    );
  }
}

/// Shared scrollable shell for secondary stages (default `maxWidth: 760`,
/// overridable for wider layouts such as `920` or `1080`, centered, consistent
/// padding) so Projects, Roles/Fleet, Decisions, Skills, and Observability
/// share one visual rhythm.
class StageScrollBody extends StatelessWidget {
  final Key? scrollKey;
  final ScrollController controller;
  final List<Widget> children;
  final double maxWidth;
  final String? sectionTitle;
  final Key? sectionTitleKey;
  final String? sectionSubtitle;
  final TextStyle? sectionTitleStyle;
  final int sectionHeadingLevel;

  const StageScrollBody({
    super.key,
    this.scrollKey,
    required this.controller,
    required this.children,
    this.maxWidth = 760.0,
    this.sectionTitle,
    this.sectionTitleKey,
    this.sectionSubtitle,
    this.sectionTitleStyle,
    this.sectionHeadingLevel = 2,
  });

  @override
  Widget build(BuildContext context) {
    final trimmedSectionTitle = sectionTitle?.trim();
    final hasSectionTitle =
        trimmedSectionTitle != null && trimmedSectionTitle.isNotEmpty;
    final trimmedSectionSubtitle = sectionSubtitle?.trim();
    final hasSectionSubtitle =
        trimmedSectionSubtitle != null && trimmedSectionSubtitle.isNotEmpty;
    final theme = context.theme;
    final tokens = context.visualTokens;
    return ListView(
      key: scrollKey,
      controller: controller,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      children: [
        Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: SelectionArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (hasSectionTitle) ...[
                    SemanticHeading(
                      level: sectionHeadingLevel,
                      child: Text(
                        trimmedSectionTitle,
                        key: sectionTitleKey,
                        style:
                            sectionTitleStyle ??
                            theme.typography.body.lg.copyWith(
                              fontWeight: FontWeight.w600,
                              color: tokens.textPrimary,
                            ),
                      ),
                    ),
                    if (hasSectionSubtitle) ...[
                      const SizedBox(height: 4),
                      Text(
                        trimmedSectionSubtitle,
                        style: theme.typography.body.xs.copyWith(
                          color: theme.colors.mutedForeground,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                  ],
                  ...children,
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Consistent read-only banner shown across Governance and Insights stages when
/// the signed-in user does not hold admin privileges.
class StageReadOnlyBanner extends StatelessWidget {
  final String message;

  const StageReadOnlyBanner({
    super.key = const Key('shell.readOnlyHint'),
    required this.message,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final sa = context.saTokens;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: sa.surfaceContainerLow,
        borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
        border: Border.all(color: sa.outlineVariant),
      ),
      child: Text(
        message,
        style: theme.typography.body.xs.copyWith(
          fontSize: 12.5,
          color: sa.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// Consistent warning banner for degraded or unsupported Hub capabilities.
/// Wraps only the message text in [LiveStatusRegion] so interactive retry
/// controls remain accessible outside `excludeSemantics: true`.
class StageWarningBanner extends StatelessWidget {
  final String message;
  final VoidCallback? onRetry;
  final String retryLabel;
  final Key? retryKey;

  const StageWarningBanner({
    super.key,
    required this.message,
    this.onRetry,
    this.retryLabel = '重新检测',
    this.retryKey,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final sa = context.saTokens;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: sa.calloutTertiaryWash,
        borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
        border: Border.all(color: tokens.statusWarningBorder),
      ),
      child: Row(
        children: [
          Icon(
            LucideIcons.triangleAlert,
            size: 15,
            color: tokens.statusWarning,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: LiveStatusRegion(
              label: message,
              kind: LiveStatusKind.alert,
              child: Text(
                message,
                style: theme.typography.body.xs.copyWith(
                  color: tokens.statusWarning,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
          if (onRetry != null) ...[
            const SizedBox(width: 8),
            SaButton.custom(
              key: retryKey,
              variant: SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: onRetry,
              child: Text(retryLabel),
            ),
          ],
        ],
      ),
    );
  }
}

/// Consistent empty-state card used across secondary stages.
class StageEmptyCard extends StatelessWidget {
  final Key? cardKey;
  final IconData icon;
  final String title;
  final String? description;
  final Widget? action;
  final bool liveStatus;
  final bool borderless;

  const StageEmptyCard({
    super.key,
    this.cardKey,
    required this.icon,
    required this.title,
    this.description,
    this.action,
    this.liveStatus = false,
    this.borderless = false,
  });

  /// Role-aware empty card that requires separate [adminDescription] and
  /// [readOnlyDescription] copy so callers cannot accidentally instruct
  /// read-only members to click hidden admin controls.
  const StageEmptyCard.roleAware({
    super.key,
    this.cardKey,
    required this.icon,
    required this.title,
    required bool isAdmin,
    required String adminDescription,
    required String readOnlyDescription,
    Widget? adminAction,
    Widget? readOnlyAction,
    this.liveStatus = false,
    this.borderless = false,
  }) : description = isAdmin ? adminDescription : readOnlyDescription,
       action = isAdmin ? adminAction : readOnlyAction;

  @override
  Widget build(BuildContext context) {
    if (borderless) {
      final body = ListPageEmptyState(
        key: cardKey,
        title: title,
        description: description,
        action: action,
      );
      return liveStatus
          ? SearchResultStatus(message: title, child: body)
          : body;
    }
    final theme = context.theme;
    final tokens = context.visualTokens;
    final trimmedDescription = description?.trim();
    final hasDescription =
        trimmedDescription != null && trimmedDescription.isNotEmpty;
    final heading = SemanticHeading(
      level: 3,
      child: Text(
        title,
        style: theme.typography.body.sm.copyWith(fontWeight: FontWeight.w500),
      ),
    );
    final announcement = hasDescription ? '$title：$trimmedDescription' : title;
    final Widget? descriptionWidget = hasDescription
        ? Text(
            description!,
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.mutedForeground,
            ),
          )
        : null;

    // When a description is present, keep the h3 heading outside
    // SearchResultStatus (which sets excludeSemantics: true) so heading
    // navigation is preserved while still announcing "$title：$description".
    // If no description is provided, the live region wraps the title directly.
    final Widget textContent = liveStatus
        ? (descriptionWidget != null
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    heading,
                    const SizedBox(height: 4),
                    SearchResultStatus(
                      message: announcement,
                      child: descriptionWidget,
                    ),
                  ],
                )
              : SearchResultStatus(message: announcement, child: heading))
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              heading,
              if (descriptionWidget != null) ...[
                const SizedBox(height: 4),
                descriptionWidget,
              ],
            ],
          );

    return Container(
      key: cardKey,
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? tokens.panel
            : tokens.canvas,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: theme.colors.mutedForeground),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  textContent,
                  if (action != null) ...[const SizedBox(height: 10), action!],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
