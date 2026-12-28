import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../theme/app_visual_tokens.dart';
import 'live_status_region.dart';
import 'motion_preferences.dart';

/// Semantic visual tone for [AsyncErrorCard].
enum AsyncCardTone {
  /// Destructive/error tone for failed async fetches.
  error,

  /// Warning/unavailable tone for unreachable status or degraded checks.
  warning,
}

/// Shared tonal error / unavailable-status recovery card built on [FCard],
/// [FButton], and [AppVisualTokens].
///
/// Supports both stacked inline recovery (default, used in detail panes,
/// file viewers, and log streams) and horizontal banner layout
/// (`inlineAction: true`, used for unavailable health status cards).
class AsyncErrorCard extends StatelessWidget {
  final String title;
  final String message;
  final AsyncCardTone tone;
  final IconData? icon;
  final bool inlineAction;
  final VoidCallback? onRetry;
  final String retryLabel;
  final Key? retryButtonKey;
  final VoidCallback? onSecondaryAction;
  final String? secondaryActionLabel;
  final Key? secondaryButtonKey;
  final EdgeInsetsGeometry padding;

  const AsyncErrorCard({
    super.key,
    required this.title,
    required this.message,
    this.tone = AsyncCardTone.error,
    this.icon,
    this.inlineAction = false,
    this.onRetry,
    this.retryLabel = '重试',
    this.retryButtonKey,
    this.onSecondaryAction,
    this.secondaryActionLabel,
    this.secondaryButtonKey,
    this.padding = const EdgeInsets.all(16),
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isWarning = tone == AsyncCardTone.warning;

    final surfaceColor = isWarning
        ? tokens.statusWarningSurface
        : tokens.dangerSurface;
    final borderColor = isWarning
        ? tokens.statusWarningBorder
        : tokens.alertBorder;
    final titleColor = isWarning ? tokens.statusWarning : tokens.dangerText;
    final messageColor = isWarning
        ? tokens.textSecondary
        : tokens.dangerText.withValues(alpha: 0.9);
    final resolvedIcon =
        icon ??
        (isWarning ? FLucideIcons.triangleAlert : FLucideIcons.circleAlert);

    final retryButton = onRetry != null
        ? ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: AppVisualTokens.minTargetSize,
              minHeight: AppVisualTokens.minTargetSize,
            ),
            child: FButton(
              key: retryButtonKey,
              variant: FButtonVariant.primary,
              size: FButtonSizeVariant.sm,
              mainAxisSize: MainAxisSize.min,
              onPress: onRetry,
              child: Text(retryLabel),
            ),
          )
        : null;

    final secondaryButton =
        onSecondaryAction != null && secondaryActionLabel != null
        ? ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: AppVisualTokens.minTargetSize,
              minHeight: AppVisualTokens.minTargetSize,
            ),
            child: FButton(
              key: secondaryButtonKey,
              variant: FButtonVariant.outline,
              size: FButtonSizeVariant.sm,
              mainAxisSize: MainAxisSize.min,
              onPress: onSecondaryAction,
              child: Text(secondaryActionLabel!),
            ),
          )
        : null;

    final hasActions = retryButton != null || secondaryButton != null;

    final textBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          style: theme.typography.body.sm.copyWith(
            fontWeight: FontWeight.w600,
            color: titleColor,
          ),
        ),
        if (message.trim().isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            message,
            style: theme.typography.body.xs.copyWith(
              color: messageColor,
              height: 1.45,
            ),
          ),
        ],
      ],
    );

    final trimmedMessage = message.trim();
    final announcement = trimmedMessage.isNotEmpty
        ? '$title：$trimmedMessage'
        : title;
    final liveTextBlock = LiveStatusRegion(
      label: announcement,
      kind: LiveStatusKind.alert,
      child: textBlock,
    );

    final actionsRow = hasActions
        ? Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [?retryButton, ?secondaryButton],
          )
        : null;

    return Semantics(
      container: true,
      child: FCard(
        style: theme.cardStyle.copyWith(
          decoration: DecorationDelta.value(
            BoxDecoration(
              color: surfaceColor,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
              border: Border.all(color: borderColor),
            ),
          ),
        ),
        child: Padding(
          padding: padding,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final useHorizontalAction =
                  inlineAction &&
                  retryButton != null &&
                  secondaryButton == null &&
                  constraints.maxWidth >= 420;
              if (useHorizontalAction) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Icon(resolvedIcon, size: 18, color: titleColor),
                    const SizedBox(width: 12),
                    Expanded(child: liveTextBlock),
                    const SizedBox(width: 16),
                    retryButton,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(resolvedIcon, size: 18, color: titleColor),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        liveTextBlock,
                        if (actionsRow != null) ...[
                          const SizedBox(height: 12),
                          actionsRow,
                        ],
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Shared top header with an optional back-to-list button and detail title,
/// used by [DetailLoadingSkeleton] and detail error recovery views so loading
/// and error states share identical chrome.
class DetailBackHeader extends StatelessWidget {
  final String? title;
  final VoidCallback? onBack;
  final String backLabel;
  final Key? backButtonKey;

  const DetailBackHeader({
    super.key,
    this.title,
    this.onBack,
    this.backLabel = '返回列表',
    this.backButtonKey,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final trimmedTitle = title?.trim();
    if (onBack == null && (trimmedTitle == null || trimmedTitle.isEmpty)) {
      return const SizedBox.shrink();
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        color: tokens.canvas,
        border: Border(bottom: BorderSide(color: tokens.hairline)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onBack != null)
            ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: AppVisualTokens.minTargetSize,
                minHeight: AppVisualTokens.minTargetSize,
              ),
              child: FButton(
                key: backButtonKey,
                variant: FButtonVariant.ghost,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                prefix: const Icon(FLucideIcons.arrowLeft, size: 14),
                onPress: onBack,
                child: Text(backLabel),
              ),
            ),
          if (trimmedTitle != null && trimmedTitle.isNotEmpty) ...[
            if (onBack != null) const SizedBox(height: 6),
            Text(
              trimmedTitle,
              style: theme.typography.body.md.copyWith(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: tokens.textPrimary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Shared structured loading skeleton for detail panes (such as Plan Detail).
///
/// Renders tonal placeholder blocks derived from [AppVisualTokens] with an
/// optional top header containing a back-to-list button so users can cancel
/// out of a slow detail load immediately. Repeating pulse motion is gated by
/// [shouldRunRepeatingMotion] so reduced-motion users and widget tests remain
/// calm and `pumpAndSettle`-safe.
class DetailLoadingSkeleton extends StatefulWidget {
  final String? title;
  final VoidCallback? onBack;
  final String backLabel;
  final Key? backButtonKey;

  const DetailLoadingSkeleton({
    super.key,
    this.title,
    this.onBack,
    this.backLabel = '返回列表',
    this.backButtonKey,
  });

  @override
  State<DetailLoadingSkeleton> createState() => _DetailLoadingSkeletonState();
}

class _DetailLoadingSkeletonState extends State<DetailLoadingSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
      value: 0.5,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (shouldRunRepeatingMotion(context)) {
      if (!_controller.isAnimating) {
        _controller.repeat(reverse: true);
      }
    } else {
      if (_controller.isAnimating) {
        _controller.stop();
      }
      _controller.value = 0.5;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;

    return Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DetailBackHeader(
            title: widget.title,
            onBack: widget.onBack,
            backLabel: widget.backLabel,
            backButtonKey: widget.backButtonKey,
          ),
          Expanded(
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, child) {
                final opacity = 0.55 + (_controller.value * 0.45);
                return Opacity(opacity: opacity, child: child);
              },
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Tab strip placeholder
                    Row(
                      children: [
                        _SkeletonBar(width: 56, height: 14, tokens: tokens),
                        const SizedBox(width: 18),
                        _SkeletonBar(width: 56, height: 14, tokens: tokens),
                        const SizedBox(width: 18),
                        _SkeletonBar(width: 56, height: 14, tokens: tokens),
                      ],
                    ),
                    const SizedBox(height: 20),
                    // Summary card placeholder
                    FCard(
                      style: theme.cardStyle.copyWith(
                        decoration: DecorationDelta.value(
                          BoxDecoration(
                            color: tokens.card,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusMd,
                            ),
                            border: Border.all(color: tokens.hairline),
                          ),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _SkeletonBar(
                              width: 180,
                              height: 16,
                              tokens: tokens,
                            ),
                            const SizedBox(height: 12),
                            _SkeletonBar(
                              width: double.infinity,
                              height: 12,
                              tokens: tokens,
                            ),
                            const SizedBox(height: 8),
                            _SkeletonBar(
                              width: 260,
                              height: 12,
                              tokens: tokens,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    // Steps / conversation placeholder
                    FCard(
                      style: theme.cardStyle.copyWith(
                        decoration: DecorationDelta.value(
                          BoxDecoration(
                            color: tokens.card,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusMd,
                            ),
                            border: Border.all(color: tokens.hairline),
                          ),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _SkeletonBar(
                              width: 140,
                              height: 14,
                              tokens: tokens,
                            ),
                            const SizedBox(height: 14),
                            _SkeletonBar(
                              width: double.infinity,
                              height: 36,
                              tokens: tokens,
                            ),
                            const SizedBox(height: 10),
                            _SkeletonBar(
                              width: double.infinity,
                              height: 36,
                              tokens: tokens,
                            ),
                            const SizedBox(height: 10),
                            _SkeletonBar(
                              width: 220,
                              height: 36,
                              tokens: tokens,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SkeletonBar extends StatelessWidget {
  final double width;
  final double height;
  final AppVisualTokens tokens;

  const _SkeletonBar({
    required this.width,
    required this.height,
    required this.tokens,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: tokens.softCard,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      ),
    );
  }
}
