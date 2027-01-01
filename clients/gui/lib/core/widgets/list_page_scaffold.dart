import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../platform/system_fonts.dart';
import '../theme/app_visual_tokens.dart';
import 'focusable_interactive_control.dart';
import 'motion_preferences.dart';
import 'semantic_heading.dart';

/// Shared responsive layout metrics computed by [ListPageScaffold] for a
/// centered `1020px` list/table stage.
class ListPageLayout {
  final double outerPad;
  final double innerWidth;

  /// `>= 720px`: single-row toolbar (`search` + `filter` + optional `trailing`).
  bool get wideToolbar => innerWidth >= 720;

  /// `< 500px`: phone-width stacked toolbar.
  bool get compactPhone => innerWidth < 500;

  /// `>= 840px`: show full trailing metadata columns.
  bool get showMetaCols => innerWidth >= 840;

  /// `>= 661px`: show secondary middle column (e.g. Role / Target).
  bool get showSecondaryCol => innerWidth >= 661;

  /// `>= 501px`: show table header and primary mid column.
  bool get showHeaderAndPrimaryCol => innerWidth >= 501;

  const ListPageLayout({required this.outerPad, required this.innerWidth});
}

/// One metric entry rendered in [ListPageScaffold]'s quiet single-line summary bar.
class ListPageMetric {
  final SaStatusKind? dotKind;
  final int count;
  final String label;
  final Color countColor;

  const ListPageMetric({
    this.dotKind,
    required this.count,
    required this.label,
    required this.countColor,
  });
}

/// Standard primary action button matching the Tasks / Plans / Artifacts
/// list-page chrome (`~30px` height, `radiusSm: 6`).
class ListPagePrimaryButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final IconData? trailingIcon;

  const ListPagePrimaryButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.trailingIcon,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final radius = BorderRadius.circular(AppVisualTokens.radiusSm);
    return FocusableInteractiveControl(
      onTap: onTap,
      semanticLabel: label,
      borderRadius: radius,
      builder: (_, hovered, _) => SaAnimatedSurface(
        baseColor: tokens.actionBg,
        color: hovered ? tokens.actionBgHover : tokens.actionBg,
        borderWidth: 0,
        borderRadius: radius,
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13.5, color: tokens.actionFg),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: tokens.actionFg,
                height: 1.2,
              ),
            ),
            if (trailingIcon != null) ...[
              const SizedBox(width: 3),
              Icon(
                trailingIcon,
                size: 12,
                color: tokens.actionFg.withValues(alpha: 0.78),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Quiet centered empty state shared across aligned list pages (replaces heavy
/// full-width bordered empty cards).
class ListPageEmptyState extends StatelessWidget {
  final String title;
  final String? description;
  final Widget? action;

  const ListPageEmptyState({
    super.key,
    required this.title,
    this.description,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final sa = context.saTokens;
    final hasDescription =
        description != null && description!.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 12),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: SaTypography.weightSemibold,
                color: sa.onSurface,
                height: 1.4,
              ),
            ),
            if (hasDescription) ...[
              const SizedBox(height: 6),
              Text(
                description!.trim(),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  color: sa.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
            ],
            if (action != null) ...[const SizedBox(height: 10), action!],
          ],
        ),
      ),
    );
  }
}

/// Unified list/table page scaffold enforcing consistent centered `1020px`
/// geometry, pinned top chrome (header → optional banners → status summary
/// bar → single-row `[search] [filter] ... [trailing]` toolbar → optional
/// pinned table header), and scrollable content area.
class ListPageScaffold extends StatelessWidget {
  final double maxWidth;
  final String? title;
  final String? subtitle;
  final Widget? headerTrailing;

  /// Optional custom header widget (e.g. `StageHeader`) replacing [title],
  /// [subtitle], and [headerTrailing].
  final Widget? header;
  final Widget? banners;
  final List<ListPageMetric> metrics;
  final Widget? summaryTrailing;
  final Widget? searchBar;
  final Widget? filterBar;
  final Widget? toolbarTrailing;
  final Widget? toolbarTrailingCompact;
  final Widget Function(BuildContext context, ListPageLayout layout)?
  tableHeaderBuilder;
  final Widget Function(BuildContext context, ListPageLayout layout)?
  subHeaderBuilder;
  final Widget Function(BuildContext context, ListPageLayout layout)
  bodyBuilder;

  const ListPageScaffold({
    super.key,
    this.maxWidth = 1020,
    this.title,
    this.subtitle,
    this.headerTrailing,
    this.header,
    this.banners,
    this.metrics = const [],
    this.summaryTrailing,
    this.searchBar,
    this.filterBar,
    this.toolbarTrailing,
    this.toolbarTrailingCompact,
    this.tableHeaderBuilder,
    this.subHeaderBuilder,
    required this.bodyBuilder,
  }) : assert(
         header != null || title != null,
         'ListPageScaffold requires either header or title.',
       );

  static Widget centered(double maxWidth, Widget child) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: child,
    ),
  );

  Widget _buildMetric(
    BuildContext context,
    ListPageMetric m,
    bool reducedMotion,
  ) {
    final sa = context.saTokens;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (m.dotKind != null) ...[
          SaStatusDot(
            kind: m.dotKind!,
            size: 7,
            reducedMotionOverride: reducedMotion,
          ),
          const SizedBox(width: 5),
        ],
        Text(
          '${m.count}',
          style: buildMonoTextStyle(fontSize: 12.5, color: m.countColor)
              .copyWith(
                fontWeight: SaTypography.weightMedium,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
        ),
        const SizedBox(width: 5),
        Text(
          m.label,
          style: TextStyle(
            fontSize: 12.5,
            color: sa.onSurfaceVariant,
            height: 1.3,
          ),
        ),
      ],
    );
  }

  Widget _buildDefaultHeader(BuildContext context) {
    final sa = context.saTokens;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              SemanticHeading(
                level: 1,
                child: Text(
                  title!,
                  style: TextStyle(
                    fontSize: 24,
                    fontWeight: SaTypography.weightSemibold,
                    height: 30 / 24,
                    letterSpacing: -0.36,
                    color: sa.onSurface,
                  ),
                ),
              ),
              if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  subtitle!.trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    height: 20 / 13,
                    color: sa.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (headerTrailing != null) ...[
          const SizedBox(width: 12),
          headerTrailing!,
        ],
      ],
    );
  }

  Widget _buildToolbar(ListPageLayout layout) {
    final hasSearch = searchBar != null;
    final hasFilter = filterBar != null;
    final hasTrailing = toolbarTrailing != null;
    final compactTrailing = toolbarTrailingCompact ?? toolbarTrailing;

    if (!hasSearch && hasFilter) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Flexible(child: filterBar!),
          const Spacer(),
          if (hasTrailing) ...[const SizedBox(width: 8), toolbarTrailing!],
        ],
      );
    }

    if (layout.wideToolbar) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (hasSearch)
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 160, maxWidth: 300),
                child: searchBar!,
              ),
            ),
          if (hasSearch && hasFilter) const SizedBox(width: 8),
          if (hasFilter) filterBar!,
          const Spacer(),
          if (hasTrailing) ...[const SizedBox(width: 12), toolbarTrailing!],
        ],
      );
    }

    if (!layout.compactPhone) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (hasSearch) Expanded(flex: 3, child: searchBar!),
          if (hasSearch && hasFilter) const SizedBox(width: 8),
          if (hasFilter) Flexible(flex: 4, child: filterBar!),
          if (compactTrailing != null) ...[
            const SizedBox(width: 8),
            compactTrailing,
          ],
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasSearch || compactTrailing != null)
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (hasSearch) Expanded(child: searchBar!),
              if (hasSearch && compactTrailing != null)
                const SizedBox(width: 8),
              ?compactTrailing,
            ],
          ),
        if ((hasSearch || compactTrailing != null) && hasFilter)
          const SizedBox(height: 8),
        if (hasFilter) filterBar!,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final sa = context.saTokens;
    final reducedMotion = !shouldRunRepeatingMotion(context);
    final hasToolbar =
        searchBar != null || filterBar != null || toolbarTrailing != null;
    final hasSummary = metrics.isNotEmpty || summaryTrailing != null;

    return ColoredBox(
      color: sa.surface,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final outerPad = constraints.maxWidth < 500 ? 16.0 : 24.0;
          final innerWidth = math.min(
            maxWidth,
            math.max(0.0, constraints.maxWidth - outerPad * 2),
          );
          final layout = ListPageLayout(
            outerPad: outerPad,
            innerWidth: innerWidth,
          );
          final tableHeader = tableHeaderBuilder?.call(context, layout);
          final subHeader = subHeaderBuilder?.call(context, layout);

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(outerPad, outerPad, outerPad, 0),
                child: centered(
                  maxWidth,
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      header ?? _buildDefaultHeader(context),
                      if (banners != null) ...[
                        const SizedBox(height: 16),
                        banners!,
                      ],
                      if (hasSummary) ...[
                        SizedBox(height: banners != null ? 12 : 20),
                        Container(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(color: sa.outlineVariant),
                            ),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Wrap(
                                  spacing: 16,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    for (final m in metrics)
                                      _buildMetric(context, m, reducedMotion),
                                  ],
                                ),
                              ),
                              ?summaryTrailing,
                            ],
                          ),
                        ),
                      ],
                      if (hasToolbar) ...[
                        const SizedBox(height: 16),
                        _buildToolbar(layout),
                      ],
                      const SizedBox(height: 16),
                    ],
                  ),
                ),
              ),
              ?subHeader,
              if (tableHeader != null)
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: outerPad),
                  child: centered(maxWidth, tableHeader),
                ),
              Expanded(child: bodyBuilder(context, layout)),
            ],
          );
        },
      ),
    );
  }
}
