import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../state/async_data_slice.dart';
import '../theme/app_visual_tokens.dart';
import 'live_status_region.dart';
import 'motion_preferences.dart';

/// Shared inline async loading indicator backed by [FCircularProgress] and
/// [LiveStatusRegion] (`LiveStatusKind.status`) so screen readers announce
/// loading states programmatically without shifting keyboard focus (WCAG 2.2
/// SC 4.1.3).
///
/// Do not wrap small decorative spinners inside already-labeled buttons (such
/// as retry or save buttons), whose button labels already announce busy state.
class AsyncLoadingIndicator extends StatelessWidget {
  /// Localized status message announced to assistive technologies (and shown
  /// visually when [showLabel] is `true`).
  final String label;

  /// Optional [FCircularProgress] size variant.
  final FCircularProgressSizeVariant? size;

  /// Optional fixed square dimension wrapping the progress indicator.
  final double? dimension;

  /// When `true`, renders [label] visually beside the spinner.
  final bool showLabel;

  /// Optional text style used when [showLabel] is `true`.
  final TextStyle? labelStyle;

  /// Horizontal gap between spinner and text when [showLabel] is `true`.
  final double spacing;

  /// Optional callback invoked when the live-region label is announced.
  final ValueChanged<String>? onAnnounced;

  const AsyncLoadingIndicator({
    super.key,
    required this.label,
    this.size,
    this.dimension,
    this.showLabel = false,
    this.labelStyle,
    this.spacing = 8,
    this.onAnnounced,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final Widget progress = size == null
        ? const FCircularProgress()
        : FCircularProgress(size: size!);
    final Widget spinner = dimension == null
        ? progress
        : SizedBox(width: dimension, height: dimension, child: progress);

    final Widget visualChild = showLabel
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              spinner,
              SizedBox(width: spacing),
              Flexible(
                child: Text(
                  label,
                  style:
                      labelStyle ??
                      theme.typography.body.xs.copyWith(
                        color: theme.colors.mutedForeground,
                      ),
                ),
              ),
            ],
          )
        : spinner;

    return LiveStatusRegion(
      label: label,
      kind: LiveStatusKind.status,
      onAnnounced: onAnnounced,
      child: visualChild,
    );
  }
}

/// Decorative inline spinner for already-labeled busy buttons.
///
/// Wrapped in [ExcludeSemantics] without [LiveStatusRegion] because the
/// enclosing button label already announces the busy state.
class ButtonLoadingSpinner extends StatelessWidget {
  /// Square width/height of the spinner box.
  final double dimension;

  const ButtonLoadingSpinner({super.key, this.dimension = 14});

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: SizedBox(
        width: dimension,
        height: dimension,
        child: const FCircularProgress(size: FCircularProgressSizeVariant.xs),
      ),
    );
  }
}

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
    final messageColor = isWarning ? tokens.textSecondary : tokens.dangerText;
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

/// Reusable pulse opacity wrapper for loading skeletons.
///
/// Repeating pulse motion is gated by [shouldRunRepeatingMotion] so
/// reduced-motion users and widget tests remain calm and `pumpAndSettle`-safe.
class SkeletonPulse extends StatefulWidget {
  final Widget child;
  final double minOpacity;
  final double maxOpacity;
  final Duration duration;

  const SkeletonPulse({
    super.key,
    required this.child,
    this.minOpacity = 0.55,
    this.maxOpacity = 1.0,
    this.duration = const Duration(milliseconds: 1200),
  });

  @override
  State<SkeletonPulse> createState() => _SkeletonPulseState();
}

class _SkeletonPulseState extends State<SkeletonPulse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: widget.duration,
      value: 0.5,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation(context);
  }

  @override
  void didUpdateWidget(covariant SkeletonPulse oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) {
      _controller.duration = widget.duration;
    }
    _syncAnimation(context);
  }

  void _syncAnimation(BuildContext context) {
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
    final span = widget.maxOpacity - widget.minOpacity;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final opacity = (widget.minOpacity + (_controller.value * span)).clamp(
          0.0,
          1.0,
        );
        return Opacity(opacity: opacity, child: child);
      },
      child: widget.child,
    );
  }
}

/// Tonal rounded skeleton bar derived from [AppVisualTokens].
class SkeletonBar extends StatelessWidget {
  final double width;
  final double height;
  final double borderRadius;
  final AppVisualTokens? tokens;

  const SkeletonBar({
    super.key,
    required this.width,
    required this.height,
    this.borderRadius = AppVisualTokens.radiusXs,
    this.tokens,
  });

  @override
  Widget build(BuildContext context) {
    final resolvedTokens = tokens ?? context.visualTokens;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: resolvedTokens.softCard,
        borderRadius: BorderRadius.circular(borderRadius),
      ),
    );
  }
}

/// Reserved-dimension skeleton placeholder for KPI metric values.
///
/// Preserves the vertical height of a single-line KPI figure so cards do not
/// shift when async totals arrive.
class KpiValueSkeleton extends StatelessWidget {
  final double width;
  final double barHeight;
  final double reservedHeight;

  const KpiValueSkeleton({
    super.key,
    this.width = 92,
    this.barHeight = 16,
    this.reservedHeight = 22,
  });

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: SkeletonPulse(
        child: SizedBox(
          height: reservedHeight,
          child: Align(
            alignment: Alignment.centerLeft,
            child: SkeletonBar(width: width, height: barHeight),
          ),
        ),
      ),
    );
  }
}

/// Shared structured loading skeleton for Governance list/card stages.
///
/// Renders tonal placeholder cards derived from [AppVisualTokens] and wrapped
/// in [SkeletonPulse]. Use [dense] for compact sidebar-style lists (such as
/// Cron jobs and local Skills).
class StageListSkeleton extends StatelessWidget {
  final int itemCount;
  final bool dense;
  final EdgeInsetsGeometry? padding;

  const StageListSkeleton({
    super.key,
    this.itemCount = 3,
    this.dense = false,
    this.padding,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final list = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < itemCount; i++) ...[
          if (i > 0) SizedBox(height: dense ? 6 : 10),
          Container(
            padding: EdgeInsets.all(dense ? 10 : 14),
            decoration: BoxDecoration(
              color: dense ? tokens.card : tokens.panel,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
              border: Border.all(
                color: dense ? tokens.hairline : tokens.borderSubtle,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    SkeletonBar(
                      width: dense
                          ? (i.isEven ? 116 : 92)
                          : (i.isEven ? 168 : 136),
                      height: dense ? 12 : 14,
                      tokens: tokens,
                    ),
                    const Spacer(),
                    SkeletonBar(
                      width: dense ? 40 : 54,
                      height: dense ? 12 : 14,
                      tokens: tokens,
                    ),
                  ],
                ),
                SizedBox(height: dense ? 8 : 10),
                SkeletonBar(
                  width: dense ? (i.isEven ? 160 : 128) : double.infinity,
                  height: dense ? 10 : 12,
                  tokens: tokens,
                ),
                if (!dense) ...[
                  const SizedBox(height: 6),
                  SkeletonBar(
                    width: i.isEven ? 220 : 180,
                    height: 11,
                    tokens: tokens,
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );

    final content = padding == null
        ? list
        : Padding(padding: padding!, child: list);

    return ExcludeSemantics(child: SkeletonPulse(child: content));
  }
}

/// Shared async loading guard for list/card sections.
///
/// Renders [loadingBuilder] (or [StageListSkeleton] by default) only while
/// [isLoading] is `true` and [isEmpty] is `true`, so background refreshes
/// preserve already-loaded interactive items without blanking them out.
///
/// For [AsyncDataSlice]-backed sections with required inline error recovery and
/// stale-data refresh banners, prefer [AsyncSliceSection] or
/// [AsyncListSection.fromSlice].
class AsyncListSection extends StatelessWidget {
  final bool isLoading;
  final bool isEmpty;
  final String? error;
  final bool _hasError;
  final VoidCallback? onRetry;
  final String errorTitle;
  final String? staleErrorTitle;
  final String staleErrorHint;
  final String retryLabel;
  final Key? errorCardKey;
  final Key? retryButtonKey;
  final Key? staleBannerKey;
  final Key? staleRetryButtonKey;
  final WidgetBuilder emptyBuilder;
  final WidgetBuilder contentBuilder;
  final WidgetBuilder? loadingBuilder;
  final Key? skeletonKey;
  final int skeletonItemCount;
  final bool denseSkeleton;

  const AsyncListSection({
    super.key,
    required this.isLoading,
    required this.isEmpty,
    required this.emptyBuilder,
    required this.contentBuilder,
    this.loadingBuilder,
    this.skeletonKey,
    this.skeletonItemCount = 3,
    this.denseSkeleton = false,
  }) : error = null,
       _hasError = false,
       onRetry = null,
       errorTitle = '加载失败',
       staleErrorTitle = null,
       staleErrorHint = '当前仍显示上次成功加载的缓存数据',
       retryLabel = '重试',
       errorCardKey = null,
       retryButtonKey = null,
       staleBannerKey = null,
       staleRetryButtonKey = null;

  /// Slice-aware constructor that enforces an [onRetry] callback at compile
  /// time, renders a stacked [AsyncErrorCard] when empty with an error, and
  /// docks a compact warning [AsyncErrorCard] (`inlineAction: true`) above
  /// [contentBuilder] when a refresh fails over cached data.
  AsyncListSection.fromSlice({
    super.key,
    required AsyncDataSlice<Object?> slice,
    required this.isEmpty,
    required VoidCallback this.onRetry,
    required this.emptyBuilder,
    required this.contentBuilder,
    this.errorTitle = '加载失败',
    this.staleErrorTitle,
    this.staleErrorHint = '当前仍显示上次成功加载的缓存数据',
    this.retryLabel = '重试',
    this.errorCardKey,
    this.retryButtonKey,
    this.staleBannerKey,
    this.staleRetryButtonKey,
    this.loadingBuilder,
    this.skeletonKey,
    this.skeletonItemCount = 3,
    this.denseSkeleton = false,
  }) : isLoading = slice.isLoading,
       error = slice.error,
       _hasError = slice.hasError;

  @override
  Widget build(BuildContext context) {
    final trimmedError = _hasError ? error!.trim() : null;

    if (isLoading && isEmpty) {
      if (loadingBuilder != null) {
        return loadingBuilder!(context);
      }
      return StageListSkeleton(
        key: skeletonKey,
        itemCount: skeletonItemCount,
        dense: denseSkeleton,
      );
    }
    if (isEmpty) {
      if (trimmedError != null) {
        return AsyncErrorCard(
          key: errorCardKey,
          title: errorTitle,
          message: trimmedError,
          tone: AsyncCardTone.error,
          inlineAction: false,
          onRetry: onRetry,
          retryLabel: retryLabel,
          retryButtonKey: retryButtonKey,
        );
      }
      return emptyBuilder(context);
    }
    final content = contentBuilder(context);
    if (trimmedError == null) {
      return content;
    }
    final staleMessage = staleErrorHint.trim().isNotEmpty
        ? '$trimmedError，$staleErrorHint'
        : trimmedError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        AsyncErrorCard(
          key: staleBannerKey ?? errorCardKey,
          title: staleErrorTitle ?? errorTitle,
          message: staleMessage,
          tone: AsyncCardTone.warning,
          inlineAction: true,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          onRetry: onRetry,
          retryLabel: retryLabel,
          retryButtonKey: staleRetryButtonKey ?? retryButtonKey,
        ),
        const SizedBox(height: 12),
        content,
      ],
    );
  }
}

/// Typed slice-aware async section backed by [AsyncDataSlice].
///
/// Requires [slice] and [onRetry] at compile time so views cannot omit inline
/// error recovery. When [slice] fails with no cached data, renders a stacked
/// [AsyncErrorCard]. When a refresh fails over cached data, preserves
/// [contentBuilder] beneath a compact horizontal warning banner.
class AsyncSliceSection<T> extends StatelessWidget {
  final AsyncDataSlice<T> slice;
  final bool Function(T data) isEmpty;
  final VoidCallback onRetry;
  final String errorTitle;
  final String? staleErrorTitle;
  final String staleErrorHint;
  final String retryLabel;
  final Key? errorCardKey;
  final Key? retryButtonKey;
  final Key? staleBannerKey;
  final Key? staleRetryButtonKey;
  final WidgetBuilder emptyBuilder;
  final Widget Function(BuildContext context, T data) contentBuilder;
  final WidgetBuilder? loadingBuilder;
  final Key? skeletonKey;
  final int skeletonItemCount;
  final bool denseSkeleton;

  const AsyncSliceSection({
    super.key,
    required this.slice,
    required this.isEmpty,
    required this.onRetry,
    required this.emptyBuilder,
    required this.contentBuilder,
    this.errorTitle = '加载失败',
    this.staleErrorTitle,
    this.staleErrorHint = '当前仍显示上次成功加载的缓存数据',
    this.retryLabel = '重试',
    this.errorCardKey,
    this.retryButtonKey,
    this.staleBannerKey,
    this.staleRetryButtonKey,
    this.loadingBuilder,
    this.skeletonKey,
    this.skeletonItemCount = 3,
    this.denseSkeleton = false,
  });

  @override
  Widget build(BuildContext context) {
    return AsyncListSection.fromSlice(
      slice: slice,
      isEmpty: isEmpty(slice.data),
      onRetry: onRetry,
      errorTitle: errorTitle,
      staleErrorTitle: staleErrorTitle,
      staleErrorHint: staleErrorHint,
      retryLabel: retryLabel,
      errorCardKey: errorCardKey,
      retryButtonKey: retryButtonKey,
      staleBannerKey: staleBannerKey,
      staleRetryButtonKey: staleRetryButtonKey,
      loadingBuilder: loadingBuilder,
      skeletonKey: skeletonKey,
      skeletonItemCount: skeletonItemCount,
      denseSkeleton: denseSkeleton,
      emptyBuilder: emptyBuilder,
      contentBuilder: (ctx) => contentBuilder(ctx, slice.data),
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
class DetailLoadingSkeleton extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;

    return Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DetailBackHeader(
            title: title,
            onBack: onBack,
            backLabel: backLabel,
            backButtonKey: backButtonKey,
          ),
          Expanded(
            child: SkeletonPulse(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Tab strip placeholder
                    Row(
                      children: [
                        SkeletonBar(width: 56, height: 14, tokens: tokens),
                        const SizedBox(width: 18),
                        SkeletonBar(width: 56, height: 14, tokens: tokens),
                        const SizedBox(width: 18),
                        SkeletonBar(width: 56, height: 14, tokens: tokens),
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
                            SkeletonBar(width: 180, height: 16, tokens: tokens),
                            const SizedBox(height: 12),
                            SkeletonBar(
                              width: double.infinity,
                              height: 12,
                              tokens: tokens,
                            ),
                            const SizedBox(height: 8),
                            SkeletonBar(width: 260, height: 12, tokens: tokens),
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
                            SkeletonBar(width: 140, height: 14, tokens: tokens),
                            const SizedBox(height: 14),
                            SkeletonBar(
                              width: double.infinity,
                              height: 36,
                              tokens: tokens,
                            ),
                            const SizedBox(height: 10),
                            SkeletonBar(
                              width: double.infinity,
                              height: 36,
                              tokens: tokens,
                            ),
                            const SizedBox(height: 10),
                            SkeletonBar(width: 220, height: 36, tokens: tokens),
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
