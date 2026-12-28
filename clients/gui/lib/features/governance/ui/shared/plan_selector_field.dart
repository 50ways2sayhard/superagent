import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../../plans/state/plans_bloc.dart';

/// Safely reads the current plan list from [PlansBloc] if present in the tree.
List<PlanSummary> maybeWatchPlans(BuildContext context) {
  try {
    return context.select<PlansBloc, List<PlanSummary>>((b) => b.state.plans);
  } on ProviderNotFoundException {
    return const [];
  }
}

/// Resolves a human-readable plan label from [plans] for [planId], falling back
/// to `计划 #<id>` when the plan is unavailable or deleted.
String resolvePlanTitle(List<PlanSummary> plans, int? planId) {
  if (planId == null || planId <= 0) return '未指定计划';
  for (final plan in plans) {
    if (plan.id == planId) {
      final trimmed = plan.title.trim();
      return trimmed.isNotEmpty ? trimmed : '计划 #$planId';
    }
  }
  return '计划 #$planId';
}

class _PlanOption {
  final int id;
  final String title;
  final String slug;
  final PlanStatus? status;
  final bool isFallback;
  final PlanSummary? plan;

  const _PlanOption({
    required this.id,
    required this.title,
    required this.slug,
    required this.status,
    required this.isFallback,
    this.plan,
  });

  bool matchesQuery(String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    final strippedId = q.startsWith('#') ? q.substring(1).trim() : q;
    if (title.toLowerCase().contains(q)) return true;
    if (slug.toLowerCase().contains(q)) return true;
    if (strippedId.isNotEmpty && id.toString().contains(strippedId)) {
      return true;
    }
    return false;
  }
}

/// Searchable plan selector backed by [PlansBloc].
///
/// Filters plans by title, slug, or numeric ID, displays plan title with status
/// badge and secondary `#ID` label, and preserves any previously saved archived
/// or deleted plan ID as a selectable fallback item.
class PlanSelectorField extends StatelessWidget {
  final int? value;
  final ValueChanged<int?> onChanged;
  final bool enabled;
  final Widget? label;
  final Widget? description;
  final String hint;
  final String searchHint;
  final List<PlanSummary>? plansOverride;

  const PlanSelectorField({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.label,
    this.description,
    this.hint = '选择目标计划…',
    this.searchHint = '搜索计划名称或编号…',
    this.plansOverride,
  });

  List<_PlanOption> _buildOptions(List<PlanSummary> plans) {
    final sorted = List<PlanSummary>.from(plans)
      ..sort((a, b) {
        final aActive = a.status.isActive ? 0 : 1;
        final bActive = b.status.isActive ? 0 : 1;
        if (aActive != bActive) return aActive.compareTo(bActive);
        final byUpdated = b.updatedAt.compareTo(a.updatedAt);
        if (byUpdated != 0) return byUpdated;
        return b.id.compareTo(a.id);
      });

    final options = <_PlanOption>[];
    final seenIds = <int>{};
    for (final p in sorted) {
      if (!seenIds.add(p.id)) continue;
      final displayTitle = p.title.trim().isNotEmpty
          ? p.title.trim()
          : '计划 #${p.id}';
      options.add(
        _PlanOption(
          id: p.id,
          title: displayTitle,
          slug: p.slug,
          status: p.status,
          isFallback: false,
          plan: p,
        ),
      );
    }

    final selectedId = value;
    if (selectedId != null && selectedId > 0 && !seenIds.contains(selectedId)) {
      options.insert(
        0,
        _PlanOption(
          id: selectedId,
          title: '计划 #$selectedId',
          slug: '',
          status: null,
          isFallback: true,
        ),
      );
    }
    return options;
  }

  String _formatSelected(int id, Map<int, _PlanOption> byId) {
    final opt = byId[id];
    if (opt == null) return '计划 #$id';
    if (opt.isFallback) return '${opt.title}（已归档或已删除）';
    return '${opt.title} #$id';
  }

  @override
  Widget build(BuildContext context) {
    final plans = plansOverride ?? maybeWatchPlans(context);
    final options = _buildOptions(plans);
    final byId = <int, _PlanOption>{for (final o in options) o.id: o};
    final tokens = context.visualTokens;
    final theme = context.theme;

    return FSelect<int>.searchBuilder(
      enabled: enabled,
      label: label,
      description: description,
      hint: hint,
      control: FSelectControl.lifted(
        value: value != null && value! > 0 ? value : null,
        onChange: (next) {
          if (!enabled) return;
          onChanged(next);
        },
      ),
      format: (id) => _formatSelected(id, byId),
      searchFieldProperties: FSelectSearchFieldProperties(hint: searchHint),
      filter: (query) =>
          options.where((o) => o.matchesQuery(query)).map((o) => o.id).toList(),
      contentEmptyBuilder: (context, _) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        child: Text(
          options.isEmpty ? '暂无可选计划' : '未找到匹配的计划',
          style: theme.typography.body.xs.copyWith(color: tokens.textTertiary),
        ),
      ),
      contentBuilder: (context, _, values) {
        return [
          for (final id in values)
            _buildItem(context, byId[id], id, theme, tokens),
        ];
      },
    );
  }

  FSelectItem<int> _buildItem(
    BuildContext context,
    _PlanOption? option,
    int id,
    FThemeData theme,
    AppVisualTokens tokens,
  ) {
    final title = option?.title ?? '计划 #$id';
    final plan = option?.plan;
    final badgeTone = plan != null
        ? planSummaryStatusTone(plan)
        : StatusTone.muted;
    final badgeLabel = plan != null
        ? plan.status.label
        : (option?.isFallback == true ? '已归档/已删除' : '未知');

    return FSelectItem<int>(
      key: Key('planSelector.item.$id'),
      value: id,
      title: Row(
        children: [
          Flexible(
            child: Text(
              title,
              overflow: TextOverflow.ellipsis,
              style: theme.typography.body.xs.copyWith(
                color: tokens.textPrimary,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 6),
          StatusBadge(
            tone: badgeTone,
            label: badgeLabel,
            showIcon: false,
            compact: true,
          ),
          const SizedBox(width: 8),
          Text(
            '#$id',
            style: theme.typography.body.xs.copyWith(
              fontSize: 11,
              color: tokens.textTertiary,
            ),
          ),
        ],
      ),
    );
  }
}
