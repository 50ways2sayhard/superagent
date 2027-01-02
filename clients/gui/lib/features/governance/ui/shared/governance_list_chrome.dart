import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/state/async_data_slice.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/list_page_scaffold.dart';
import '../../../../core/widgets/search_result_status.dart';
import '../../../../core/widgets/structured_search_bar.dart';
import '../../state/governance_bloc.dart';

/// Shared toolbar combining a quiet item-count summary with a right-aligned
/// [StructuredSearchBar] constrained to [searchMaxWidth] (`380px`).
class GovernanceListToolbar extends StatelessWidget {
  final String countLabel;
  final Key? countPillKey;
  final StructuredSearchBar searchBar;
  final double searchMaxWidth;

  const GovernanceListToolbar({
    super.key,
    required this.countLabel,
    this.countPillKey,
    required this.searchBar,
    this.searchMaxWidth = 380,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(
          countLabel,
          key: countPillKey,
          style: context.theme.typography.body.xs.copyWith(
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
            color: context.saTokens.onSurfaceVariant,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: searchMaxWidth),
              child: searchBar,
            ),
          ),
        ),
      ],
    );
  }
}

/// Shared scoped save-error banner that renders [InlineErrorBanner] when
/// [message] is non-null, defaulting dismissal to [GovernanceSaveErrorCleared].
class GovernanceScopedErrorBanner extends StatelessWidget {
  final String? message;
  final Key bannerKey;
  final Key dismissKey;
  final VoidCallback? onDismiss;
  final double bottomSpacing;

  const GovernanceScopedErrorBanner({
    super.key,
    required this.message,
    required this.bannerKey,
    required this.dismissKey,
    this.onDismiss,
    this.bottomSpacing = 12,
  });

  @override
  Widget build(BuildContext context) {
    final errorMessage = message;
    if (errorMessage == null) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(bottom: bottomSpacing),
      child: InlineErrorBanner(
        key: bannerKey,
        message: errorMessage,
        dismissKey: dismissKey,
        onDismiss:
            onDismiss ??
            () => context.read<GovernanceBloc>().add(
              const GovernanceSaveErrorCleared(),
            ),
      ),
    );
  }
}

/// Shared [AsyncSliceSection] wrapper handling empty-filtered state (with
/// optional clear-filters button) and hairline-separated grouped item rows.
class GovernanceAsyncGroupedList<T, Item> extends StatelessWidget {
  final AsyncDataSlice<T> slice;
  final bool Function(T data) isEmpty;
  final String errorTitle;
  final String? staleErrorTitle;
  final Key errorCardKey;
  final Key retryButtonKey;
  final Key? staleBannerKey;
  final VoidCallback onRetry;
  final Key? skeletonKey;
  final WidgetBuilder emptyBuilder;
  final List<Item> filteredItems;
  final String emptyFilteredMessage;
  final Key? emptyFilteredKey;
  final VoidCallback? onClearFilters;
  final Key? clearFiltersKey;
  final String clearFiltersLabel;
  final bool includeTopBorder;
  final Widget Function(BuildContext context, Item item) itemBuilder;

  const GovernanceAsyncGroupedList({
    super.key,
    required this.slice,
    required this.isEmpty,
    required this.errorTitle,
    this.staleErrorTitle,
    required this.errorCardKey,
    required this.retryButtonKey,
    this.staleBannerKey,
    required this.onRetry,
    this.skeletonKey,
    required this.emptyBuilder,
    required this.filteredItems,
    required this.emptyFilteredMessage,
    this.emptyFilteredKey,
    this.onClearFilters,
    this.clearFiltersKey,
    this.clearFiltersLabel = '清除筛选',
    this.includeTopBorder = true,
    required this.itemBuilder,
  });

  Widget _buildEmptyFiltered(BuildContext context) {
    final clearFilters = onClearFilters;
    if (clearFilters != null) {
      return ListPageEmptyState(
        key: emptyFilteredKey,
        title: emptyFilteredMessage,
        action: SaButton.custom(
          key: clearFiltersKey,
          variant: SaButtonVariant.outline,
          size: SaButtonSize.xs,
          mainAxisSize: MainAxisSize.min,
          onPressed: clearFilters,
          child: Text(clearFiltersLabel),
        ),
      );
    }
    return Padding(
      key: emptyFilteredKey,
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: Center(
        child: SearchResultStatus(
          message: emptyFilteredMessage,
          style: context.theme.typography.body.xs.copyWith(
            color: context.saTokens.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _buildGroupedRows(BuildContext context) {
    final sa = context.saTokens;
    if (!includeTopBorder) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final item in filteredItems)
            Container(
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: sa.outlineVariant)),
              ),
              child: itemBuilder(context, item),
            ),
        ],
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: sa.outlineVariant),
          bottom: BorderSide(color: sa.outlineVariant),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < filteredItems.length; i++) ...[
            if (i > 0)
              Divider(height: 1, thickness: 1, color: sa.outlineVariant),
            itemBuilder(context, filteredItems[i]),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AsyncSliceSection<T>(
      slice: slice,
      isEmpty: isEmpty,
      errorTitle: errorTitle,
      staleErrorTitle: staleErrorTitle,
      errorCardKey: errorCardKey,
      retryButtonKey: retryButtonKey,
      staleBannerKey: staleBannerKey,
      onRetry: onRetry,
      skeletonKey: skeletonKey,
      emptyBuilder: emptyBuilder,
      contentBuilder: (ctx, _) => filteredItems.isEmpty
          ? _buildEmptyFiltered(ctx)
          : _buildGroupedRows(ctx),
    );
  }
}
