import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../theme/app_visual_tokens.dart';
import 'live_status_region.dart';
import 'search_result_status.dart';
import 'semantic_heading.dart';

/// Shared scrollable shell for secondary stages (`maxWidth: 920`, centered,
/// consistent padding) so Projects, Roles/Fleet, Decisions, and Observability
/// share one visual rhythm.
class StageScrollBody extends StatelessWidget {
  final Key? scrollKey;
  final ScrollController controller;
  final List<Widget> children;
  final double maxWidth;

  const StageScrollBody({
    super.key,
    this.scrollKey,
    required this.controller,
    required this.children,
    this.maxWidth = 760.0,
  });

  @override
  Widget build(BuildContext context) {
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
                children: children,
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
    final tokens = context.visualTokens;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Text(
        message,
        style: theme.typography.body.xs.copyWith(
          color: theme.colors.mutedForeground,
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
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: tokens.statusWarningSurface,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
        border: Border.all(color: tokens.statusWarningBorder),
      ),
      child: Row(
        children: [
          Icon(
            FLucideIcons.triangleAlert,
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
            FButton(
              key: retryKey,
              variant: FButtonVariant.outline,
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              onPress: onRetry,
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

  const StageEmptyCard({
    super.key,
    this.cardKey,
    required this.icon,
    required this.title,
    this.description,
    this.action,
    this.liveStatus = false,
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
  }) : description = isAdmin ? adminDescription : readOnlyDescription,
       action = isAdmin ? adminAction : readOnlyAction;

  @override
  Widget build(BuildContext context) {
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
        borderRadius: BorderRadius.circular(12),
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
