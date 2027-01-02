import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/platform/system_fonts.dart';
import '../../../core/search/structured_search_query.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../../core/ui_labels.dart';
import '../../governance/state/governance_bloc.dart';
import '../state/plan_search_query.dart';
import '../state/plans_bloc.dart';
import '../../tickets/state/ticket_board_cubit.dart';
import '../../../core/widgets/accessible_popover.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/async_state_widgets.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/list_page_scaffold.dart';
import '../../../core/widgets/motion_preferences.dart';
import '../../../core/widgets/role_avatar.dart';
import '../../../core/widgets/search_result_status.dart';
import '../../../core/widgets/structured_search_bar.dart';
import 'plan_detail_view.dart';
import 'plan_editor_dialog.dart';

class PlansStage extends StatefulWidget {
  final PlansState plans;
  final GovernanceState gov;
  final TicketBoardState board;
  final ScrollController scrollController;
  final ValueChanged<String> onCitePlanInMainSession;
  final VoidCallback onDraftPlanInMainSession;

  /// When true, the unified Work stage header already hosts the mode switcher
  /// (`看板` / `列表` / `计划` / `依赖拓扑` / `产物库`) and project scope filter,
  /// so PlansStage omits its redundant mode switcher.
  final bool embeddedInWorkStage;
  final FocusNode? searchFocusNode;

  const PlansStage({
    super.key,
    required this.plans,
    required this.gov,
    required this.board,
    required this.scrollController,
    required this.onCitePlanInMainSession,
    required this.onDraftPlanInMainSession,
    this.embeddedInWorkStage = false,
    this.searchFocusNode,
  });

  @override
  State<PlansStage> createState() => _PlansStageState();
}

class _PlansStageState extends State<PlansStage> {
  String _statusFilter =
      'all'; // 'all' | 'running' | 'pending' | 'completed' | 'error'

  Future<void> _openCreateDialog(BuildContext context) {
    return showPlanEditorDialog(
      context,
      projects: widget.gov.projects,
      roles: widget.gov.roles,
      initialProject: widget.board.selectedProjectScope,
    );
  }

  static String _statusGroupOf(PlanSummary p) => switch (p.status) {
    PlanStatus.executing || PlanStatus.drafting => 'running',
    PlanStatus.pendingReview || PlanStatus.pendingAcceptance => 'pending',
    PlanStatus.needsAttention => 'error',
    PlanStatus.completed || PlanStatus.cancelled => 'completed',
    _ => 'other',
  };

  @override
  Widget build(BuildContext context) {
    final plansState = widget.plans;
    final selectedPlanId = plansState.selectedPlanId;
    final activePlanRef = plansState.selectedPlanRef ?? selectedPlanId;
    if (activePlanRef != null) {
      final detail = plansState.detail;
      final detailMatchesSelection =
          detail != null &&
          ((selectedPlanId != null && detail.id == selectedPlanId) ||
              (activePlanRef is String && detail.slug == activePlanRef));
      if (detailMatchesSelection) {
        return PlanDetailPane(
          data: PlanDetailPaneData(
            detail: detail,
            mutating: plansState.mutating,
            lastExport: plansState.lastExport,
            conversation: plansState.conversationPlanId == detail.id
                ? plansState.planConversation
                : const [],
            activities: plansState.activitiesFor(detail.id),
            loadingConversation: plansState.loadingConversation,
            sendingMessage: plansState.sendingMessage,
          ),
          gov: widget.gov,
          board: widget.board,
        );
      }
      final summary = plansState.plans
          .where(
            (p) =>
                (selectedPlanId != null && p.id == selectedPlanId) ||
                (activePlanRef is String && p.slug == activePlanRef),
          )
          .firstOrNull;
      final planTitle = summary != null
          ? '${summary.title} #${summary.id}'
          : (selectedPlanId != null
                ? '计划 #$selectedPlanId'
                : '计划 $activePlanRef');
      if (plansState.detailError != null && !plansState.loadingDetail) {
        return _PlanDetailErrorView(
          title: planTitle,
          errorMessage: plansState.detailError!,
          onRetry: () =>
              context.read<PlansBloc>().add(PlanSelected(activePlanRef)),
          onBack: () => context.read<PlansBloc>().add(const PlanCleared()),
        );
      }
      return DetailLoadingSkeleton(
        key: const Key('plans.detail.loading'),
        title: planTitle,
        backButtonKey: const Key('plans.detail.loading.back'),
        onBack: () => context.read<PlansBloc>().add(const PlanCleared()),
      );
    }

    final tokens = context.visualTokens;
    final sa = context.saTokens;
    final reducedMotion = !shouldRunRepeatingMotion(context);
    final scope = widget.board.selectedProjectScope?.trim();
    final scopedPlans = (scope == null || scope.isEmpty)
        ? plansState.plans
        : plansState.plans.where((p) => p.project == scope).toList();
    final filtered = plansState.filteredPlans(
      projectScope: widget.board.selectedProjectScope,
    );
    final parsedQuery = parsePlanSearchQuery(plansState.searchQuery);
    final searchRequestsArchived =
        parsedQuery.hasQualifier('status', value: 'archived') ||
        parsedQuery.hasQualifier('is', value: 'archived');
    final totalScopeCount = searchRequestsArchived
        ? scopedPlans.length
        : scopedPlans.where((p) => p.status != PlanStatus.archived).length;
    final visiblePlans = _statusFilter == 'all'
        ? filtered
        : filtered.where((p) => _statusGroupOf(p) == _statusFilter).toList();
    final hasSearchQuery = plansState.searchQuery.trim().isNotEmpty;
    final hasAnyFilter = hasSearchQuery || _statusFilter != 'all';

    final runningCount = filtered
        .where((p) => _statusGroupOf(p) == 'running')
        .length;
    final pendingCount = filtered
        .where((p) => _statusGroupOf(p) == 'pending')
        .length;
    final attentionCount = filtered
        .where((p) => _statusGroupOf(p) == 'error')
        .length;
    final completedCount = filtered
        .where((p) => _statusGroupOf(p) == 'completed')
        .length;

    void clearAllFilters() {
      if (_statusFilter != 'all') {
        setState(() => _statusFilter = 'all');
      }
      if (hasSearchQuery) {
        context.read<PlansBloc>().add(const PlanFilterChanged(searchQuery: ''));
      }
    }

    Widget buildCreateMenu() {
      final radius = BorderRadius.circular(AppVisualTokens.radiusSm);
      return AccessiblePopoverMenu(
        alignEnd: true,
        popupGap: 6,
        entriesBuilder: (menuContext) => <SaMenuEntry>[
          SaMenuItem(
            key: const Key('plans.createButton'),
            icon: const Icon(LucideIcons.plus, size: 15),
            label: '新建计划',
            onSelected: () => _openCreateDialog(context),
          ),
          SaMenuItem(
            key: const Key('plans.draftWithSlashButton'),
            icon: const Icon(LucideIcons.slash, size: 15),
            label: '用 /plan 起草',
            shortcut: '/plan',
            onSelected: widget.onDraftPlanInMainSession,
          ),
        ],
        triggerBuilder: (context, expanded, triggerFocusNode, toggle) =>
            FocusableInteractiveControl(
              key: const Key('plans.moreMenu'),
              focusNode: triggerFocusNode,
              expanded: expanded,
              semanticLabel: '新建计划',
              borderRadius: radius,
              onTap: toggle,
              builder: (context, hovered, focused) => SaAnimatedSurface(
                baseColor: tokens.actionBg,
                color: hovered ? tokens.actionBgHover : tokens.actionBg,
                borderWidth: 0,
                borderRadius: radius,
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 6,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(LucideIcons.plus, size: 13.5, color: tokens.actionFg),
                    const SizedBox(width: 5),
                    Text(
                      '新建',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: tokens.actionFg,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(width: 3),
                    Icon(
                      LucideIcons.chevronDown,
                      size: 12,
                      color: tokens.actionFg,
                    ),
                  ],
                ),
              ),
            ),
      );
    }

    final monoMuted = buildMonoTextStyle(
      fontSize: 11.5,
      height: 1.3,
      color: sa.onSurfaceVariant,
    );

    final searchBar = StructuredSearchBar(
      query: plansState.searchQuery,
      schema: kPlanSearchSchema,
      facets: buildPlanSearchFacets(
        scopedPlans,
        pendingQuestions: plansState.pendingHumanQuestionCounts,
      ),
      fieldKey: const Key('plans.searchField'),
      clearButtonKey: const Key('plans.searchField.clear'),
      filterToggleKey: const Key('plans.searchField.filterToggle'),
      suggestionsKey: const Key('plans.searchField.suggestions'),
      activeFiltersKey: const Key('plans.searchField.activeFilters'),
      suggestionKeyPrefix: 'plans.searchField.suggestion',
      chipKeyPrefix: 'plans.searchField.chip',
      focusNode: widget.searchFocusNode,
      hint: '按标题、ID、项目或角色筛选…',
      suggestionLeadingBuilder: (ctx, item, highlighted) {
        if (item.kind == StructuredSuggestionKind.value &&
            item.qualifierKey == 'role') {
          return RoleAvatar(
            roleName: item.insertText,
            avatar: widget.gov.avatarForRole(item.insertText),
            size: 16,
          );
        }
        return Icon(
          defaultStructuredQualifierIcon(item.qualifierKey),
          size: 13.5,
          color: item.negated
              ? ctx.visualTokens.dangerText
              : (highlighted
                    ? ctx.theme.colors.primary
                    : ctx.visualTokens.textSecondary),
        );
      },
      onQueryChanged: (q) =>
          context.read<PlansBloc>().add(PlanFilterChanged(searchQuery: q)),
    );

    final statusFilterBar = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SegmentedPillControl<String>(
        items: const [
          SegmentedPillItem<String>(
            value: 'all',
            label: '全部',
            key: Key('plans.statusFilter.all'),
          ),
          SegmentedPillItem<String>(
            value: 'running',
            label: '进行中',
            key: Key('plans.statusFilter.running'),
          ),
          SegmentedPillItem<String>(
            value: 'pending',
            label: '待确认',
            key: Key('plans.statusFilter.pending'),
          ),
          SegmentedPillItem<String>(
            value: 'completed',
            label: '已完成',
            key: Key('plans.statusFilter.completed'),
          ),
          SegmentedPillItem<String>(
            value: 'error',
            label: '待介入',
            key: Key('plans.statusFilter.error'),
          ),
        ],
        selected: _statusFilter,
        onSelected: (v) => setState(() => _statusFilter = v),
      ),
    );

    final headerStyle = SaTypography.labelSm.copyWith(
      fontSize: 12,
      color: sa.onSurfaceVariant,
      fontWeight: SaTypography.weightMedium,
    );
    const colArtifactsWidth = 96.0;
    const colUpdatedWidth = 84.0;
    const colGap = 16.0;

    return ListPageScaffold(
      key: const Key('shell.plansStage'),
      title: '计划',
      subtitle: '等待验证或人工确认的多步骤执行计划。',
      headerTrailing: buildCreateMenu(),
      metrics: [
        ListPageMetric(
          dotKind: runningCount > 0 ? SaStatusKind.running : SaStatusKind.idle,
          count: runningCount,
          label: '进行中',
          countColor: sa.secondary,
        ),
        ListPageMetric(
          dotKind: SaStatusKind.pending,
          count: pendingCount,
          label: '待确认',
          countColor: sa.tertiary,
        ),
        ListPageMetric(
          count: attentionCount,
          label: '待介入',
          countColor: sa.error,
        ),
        ListPageMetric(
          count: completedCount,
          label: '已完成',
          countColor: sa.onSurface,
        ),
      ],
      summaryTrailing: hasAnyFilter
          ? SearchResultStatus(
              message: '筛选 ${visiblePlans.length} / $totalScopeCount 项',
              child: Text(
                '筛选 ${visiblePlans.length} / $totalScopeCount 项',
                key: const Key('plans.searchChip'),
                style: monoMuted.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            )
          : Text(
              '共 ${filtered.length} 项',
              style: monoMuted.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
      searchBar: searchBar,
      filterBar: statusFilterBar,
      tableHeaderBuilder: (_, layout) {
        if (plansState.loading && plansState.plans.isEmpty ||
            visiblePlans.isEmpty ||
            !layout.showHeaderAndPrimaryCol) {
          return const SizedBox.shrink();
        }
        final colStatusWidth = layout.innerWidth >= 840
            ? 104.0
            : (layout.innerWidth >= 661 ? 96.0 : 92.0);
        final colProgressWidth = layout.innerWidth >= 840
            ? 120.0
            : (layout.innerWidth >= 661 ? 112.0 : 104.0);
        final colRolesWidth = layout.innerWidth >= 840 ? 136.0 : 124.0;
        return Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: sa.outlineVariant)),
          ),
          child: Row(
            children: [
              Expanded(child: Text('计划', style: headerStyle)),
              const SizedBox(width: colGap),
              SizedBox(
                width: colStatusWidth,
                child: Text('状态', style: headerStyle),
              ),
              const SizedBox(width: colGap),
              SizedBox(
                width: colProgressWidth,
                child: Text('进度', style: headerStyle),
              ),
              if (layout.showSecondaryCol) ...[
                const SizedBox(width: colGap),
                SizedBox(
                  width: colRolesWidth,
                  child: Text('角色', style: headerStyle),
                ),
              ],
              if (layout.showMetaCols) ...[
                const SizedBox(width: colGap),
                SizedBox(
                  width: colArtifactsWidth,
                  child: Text('产物', style: headerStyle),
                ),
                const SizedBox(width: colGap),
                SizedBox(
                  width: colUpdatedWidth,
                  child: Text(
                    '更新',
                    textAlign: TextAlign.right,
                    style: headerStyle,
                  ),
                ),
              ],
            ],
          ),
        );
      },
      bodyBuilder: (_, layout) {
        final colStatusWidth = layout.innerWidth >= 840
            ? 104.0
            : (layout.innerWidth >= 661 ? 96.0 : 92.0);
        final colProgressWidth = layout.innerWidth >= 840
            ? 120.0
            : (layout.innerWidth >= 661 ? 112.0 : 104.0);
        final colRolesWidth = layout.innerWidth >= 840 ? 136.0 : 124.0;

        if (plansState.loading && plansState.plans.isEmpty) {
          return const Center(child: AsyncLoadingIndicator(label: '正在加载计划…'));
        }
        if (plansState.loadError != null && plansState.plans.isEmpty) {
          return ListView(
            controller: widget.scrollController,
            padding: EdgeInsets.fromLTRB(
              layout.outerPad,
              0,
              layout.outerPad,
              layout.outerPad,
            ),
            children: [
              ListPageScaffold.centered(
                1020,
                AsyncErrorCard(
                  key: const Key('plans.list.errorCard'),
                  title: '加载计划列表失败',
                  message: plansState.loadError!,
                  retryLabel: '重试',
                  retryButtonKey: const Key('plans.list.retry'),
                  onRetry: () =>
                      context.read<PlansBloc>().add(const PlansRequested()),
                ),
              ),
            ],
          );
        }
        if (visiblePlans.isEmpty) {
          return ListView(
            controller: widget.scrollController,
            padding: EdgeInsets.fromLTRB(
              layout.outerPad,
              0,
              layout.outerPad,
              layout.outerPad,
            ),
            children: [
              ListPageScaffold.centered(
                1020,
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (plansState.loadError != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: AsyncErrorCard(
                          key: const Key('plans.list.errorCard'),
                          title: '加载计划列表失败',
                          message: plansState.loadError!,
                          inlineAction: true,
                          retryLabel: '重试',
                          retryButtonKey: const Key('plans.list.retry'),
                          onRetry: () => context.read<PlansBloc>().add(
                            const PlansRequested(),
                          ),
                        ),
                      ),
                    hasAnyFilter
                        ? SearchResultStatus(
                            message: '没有匹配当前筛选条件的计划',
                            child: ListPageEmptyState(
                              title: '没有匹配当前筛选条件的计划',
                              action: SaButton.custom(
                                key: const Key('plans.clearFilters'),
                                variant: SaButtonVariant.outline,
                                size: SaButtonSize.xs,
                                mainAxisSize: MainAxisSize.min,
                                onPressed: clearAllFilters,
                                child: const Text('清除筛选'),
                              ),
                            ),
                          )
                        : const ListPageEmptyState(
                            title: '暂无计划',
                            description: '可在主会话输入 /plan 起草计划，或点右上角「新建」手动创建。',
                          ),
                  ],
                ),
              ),
            ],
          );
        }
        return ListView(
          controller: widget.scrollController,
          padding: EdgeInsets.fromLTRB(
            layout.outerPad,
            0,
            layout.outerPad,
            layout.outerPad,
          ),
          children: [
            ListPageScaffold.centered(
              1020,
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (plansState.loadError != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: AsyncErrorCard(
                        key: const Key('plans.list.errorCard'),
                        title: '加载计划列表失败',
                        message: plansState.loadError!,
                        inlineAction: true,
                        retryLabel: '重试',
                        retryButtonKey: const Key('plans.list.retry'),
                        onRetry: () => context.read<PlansBloc>().add(
                          const PlansRequested(),
                        ),
                      ),
                    ),
                  for (final plan in visiblePlans)
                    Container(
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(color: sa.outlineVariant),
                        ),
                      ),
                      child: _PlanListCard(
                        plan: plan,
                        selected: selectedPlanId == plan.id,
                        reducedMotion: reducedMotion,
                        colStatusWidth: colStatusWidth,
                        colProgressWidth: colProgressWidth,
                        colRolesWidth: colRolesWidth,
                        colArtifactsWidth: colArtifactsWidth,
                        colUpdatedWidth: colUpdatedWidth,
                        colGap: colGap,
                        showProgress: layout.showHeaderAndPrimaryCol,
                        showRoles: layout.showSecondaryCol,
                        showArtifactsAndUpdated: layout.showMetaCols,
                        pendingQuestions: plansState.pendingHumanQuestionsFor(
                          plan.id,
                        ),
                        onOpen: () => context.read<PlansBloc>().add(
                          PlanSelected(plan.id),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _PlanListCard extends StatelessWidget {
  final PlanSummary plan;
  final bool selected;
  final bool reducedMotion;
  final double colStatusWidth;
  final double colProgressWidth;
  final double colRolesWidth;
  final double colArtifactsWidth;
  final double colUpdatedWidth;
  final double colGap;
  final bool showProgress;
  final bool showRoles;
  final bool showArtifactsAndUpdated;
  final int pendingQuestions;
  final VoidCallback onOpen;

  const _PlanListCard({
    required this.plan,
    this.selected = false,
    this.reducedMotion = false,
    this.colStatusWidth = 104,
    this.colProgressWidth = 120,
    this.colRolesWidth = 136,
    this.colArtifactsWidth = 96,
    this.colUpdatedWidth = 76,
    this.colGap = 16,
    this.showProgress = true,
    this.showRoles = true,
    this.showArtifactsAndUpdated = true,
    this.pendingQuestions = 0,
    required this.onOpen,
  });

  SaStatusKind _dotKindForStatus(PlanStatus status) => switch (status) {
    PlanStatus.executing || PlanStatus.drafting => SaStatusKind.running,
    PlanStatus.completed => SaStatusKind.verified,
    PlanStatus.pendingReview ||
    PlanStatus.pendingAcceptance => SaStatusKind.pending,
    PlanStatus.needsAttention || PlanStatus.cancelled => SaStatusKind.blocked,
    _ => SaStatusKind.idle,
  };

  SaBadgeVariant _badgeVariantForStatus(PlanStatus status) => switch (status) {
    PlanStatus.completed || PlanStatus.executing => SaBadgeVariant.success,
    PlanStatus.pendingReview ||
    PlanStatus.pendingAcceptance => SaBadgeVariant.warning,
    PlanStatus.needsAttention || PlanStatus.cancelled => SaBadgeVariant.error,
    _ => SaBadgeVariant.neutral,
  };

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final hasTasks = plan.totalTaskCount > 0;
    final progress = hasTasks
        ? (plan.completedTaskCount / plan.totalTaskCount).clamp(0.0, 1.0)
        : null;
    final isCompleted = plan.status == PlanStatus.completed;
    final progressColor = switch (plan.status) {
      PlanStatus.completed => t.secondary,
      PlanStatus.pendingReview || PlanStatus.pendingAcceptance => t.tertiary,
      PlanStatus.needsAttention || PlanStatus.cancelled => t.error,
      _ => t.primary,
    };
    final baseBg = selected ? t.surfaceContainer : t.surface;
    final hoverBg = selected
        ? t.surfaceContainer
        : (t.isDark ? t.surfaceContainer : t.surfaceContainerLow);

    return FocusableInteractiveControl(
      key: Key('plans.item.${plan.slug}'),
      onTap: onOpen,
      borderRadius: BorderRadius.zero,
      builder: (context, hovered, _) => SaAnimatedSurface(
        baseColor: baseBg,
        color: hovered ? hoverBg : baseBg,
        borderWidth: 0,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        child: SelectionContainer.disabled(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Col 1: Status dot + Plan title + mono metadata
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: SaStatusDot(
                        kind: _dotKindForStatus(plan.status),
                        size: 7,
                        reducedMotionOverride: reducedMotion,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Flexible(
                                child: Text(
                                  plan.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textHeightBehavior:
                                      SaTypography.textHeightBehavior,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: SaTypography.weightMedium,
                                    color: t.onSurface,
                                    height: 1.35,
                                  ),
                                ),
                              ),
                              if (pendingQuestions > 0) ...[
                                const SizedBox(width: 8),
                                SaBadge(
                                  key: Key(
                                    'plans.item.pendingQuestion.${plan.slug}',
                                  ),
                                  label: '待你回答',
                                  variant: SaBadgeVariant.warning,
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Wrap(
                            spacing: 6,
                            runSpacing: 2,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              FocusableInteractiveControl(
                                onTap: () {
                                  Clipboard.setData(
                                    ClipboardData(text: '@plan:${plan.slug}'),
                                  );
                                  ActionToastScope.maybeOf(context)
                                      ?.showInfo('已复制 @plan:${plan.slug}');
                                },
                                borderRadius: BorderRadius.circular(
                                  SaTokens.radiusXs,
                                ),
                                builder: (context, chipHovered, _) => Text(
                                  '@plan:${plan.slug}',
                                  style: buildMonoTextStyle(
                                    fontSize: 11.5,
                                    color: chipHovered
                                        ? t.onSurface
                                        : t.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              if (plan.project != null)
                                Text(
                                  '· @${plan.project!}',
                                  style: buildMonoTextStyle(
                                    fontSize: 11.5,
                                    color: t.onSurfaceVariant,
                                  ),
                                ),
                              if (!showArtifactsAndUpdated &&
                                  plan.artifactCount > 0)
                                Text(
                                  '· 产物 ${plan.artifactCount}',
                                  style: buildMonoTextStyle(
                                    fontSize: 11.5,
                                    color: t.onSurfaceVariant,
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(width: colGap),
              // Col 2: Status badge
              SizedBox(
                width: colStatusWidth,
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: SaBadge(
                    label: plan.status.label,
                    variant: _badgeVariantForStatus(plan.status),
                  ),
                ),
              ),
              // Col 3: Progress bar + tabular fraction
              if (showProgress) ...[
                SizedBox(width: colGap),
                SizedBox(
                  width: colProgressWidth,
                  child: Row(
                    children: [
                      Expanded(
                        child: SaProgress(
                          value: progress ?? (isCompleted ? 1 : 0),
                          showPercentage: false,
                          height: 4,
                          trackColor: t.surfaceContainerHighest,
                          fillColor: progressColor,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        hasTasks
                            ? '${plan.completedTaskCount}/${plan.totalTaskCount}'
                            : '${plan.stepCount}步',
                        style: buildMonoTextStyle(
                          fontSize: 11.5,
                          color: t.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              // Col 4: Roles badges
              if (showRoles) ...[
                SizedBox(width: colGap),
                SizedBox(
                  width: colRolesWidth,
                  child: plan.roles.isEmpty
                      ? Text(
                          '—',
                          style: buildMonoTextStyle(
                            fontSize: 11.5,
                            color: t.onSurfaceVariant,
                          ),
                        )
                      : Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          children: [
                            for (final rName in plan.roles.take(2))
                              SaBadge(
                                label: rName,
                                variant: SaBadgeVariant.neutral,
                              ),
                            if (plan.roles.length > 2)
                              SaBadge(
                                label: '+${plan.roles.length - 2}',
                                variant: SaBadgeVariant.neutral,
                              ),
                          ],
                        ),
                ),
              ],
              // Col 5: Artifacts count & Col 6: Updated
              if (showArtifactsAndUpdated) ...[
                SizedBox(width: colGap),
                SizedBox(
                  width: colArtifactsWidth,
                  child: Text(
                    plan.artifactCount > 0 ? '产物 ${plan.artifactCount}' : '—',
                    style: buildMonoTextStyle(
                      fontSize: 12,
                      color: t.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                SizedBox(width: colGap),
                SizedBox(
                  width: colUpdatedWidth,
                  child: Text(
                    formatTimestampShort(plan.updatedAt),
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    softWrap: false,
                    style: buildMonoTextStyle(
                      fontSize: 12,
                      color: t.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _PlanDetailErrorView extends StatelessWidget {
  final String title;
  final String errorMessage;
  final VoidCallback onRetry;
  final VoidCallback onBack;

  const _PlanDetailErrorView({
    required this.title,
    required this.errorMessage,
    required this.onRetry,
    required this.onBack,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: Column(
        key: const Key('plans.detail.errorView'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DetailBackHeader(
            title: title,
            onBack: onBack,
            backButtonKey: const Key('plans.detail.error.backHeader'),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: AsyncErrorCard(
                key: const Key('plans.detail.errorCard'),
                title: '加载计划详情失败',
                message: errorMessage,
                retryLabel: '重试',
                retryButtonKey: const Key('plans.detail.retry'),
                onRetry: onRetry,
                secondaryActionLabel: '返回列表',
                secondaryButtonKey: const Key('plans.detail.back'),
                onSecondaryAction: onBack,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
