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
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/async_state_widgets.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/role_avatar.dart';
import '../../../core/widgets/search_result_status.dart';
import '../../../core/widgets/status_indicators.dart';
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
  Future<void> _openCreateDialog(BuildContext context) {
    return showPlanEditorDialog(
      context,
      projects: widget.gov.projects,
      roles: widget.gov.roles,
      initialProject: widget.board.selectedProjectScope,
    );
  }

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

    final theme = context.theme;
    final scope = widget.board.selectedProjectScope?.trim();
    final scopedPlans = (scope == null || scope.isEmpty)
        ? plansState.plans
        : plansState.plans.where((p) => p.project == scope).toList();
    final filtered = plansState.filteredPlans(
      projectScope: widget.board.selectedProjectScope,
    );
    final hasActiveFilter = plansState.searchQuery.trim().isNotEmpty;

    Widget buildCreateMenu() => SaMenu(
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
      triggerBuilder: (context, _, toggle) => AppIconButton(
        key: const Key('plans.moreMenu'),
        semanticLabel: '新建计划',
        variant: SaButtonVariant.outline,
        size: SaButtonSize.md,
        onPress: toggle,
        child: const Icon(LucideIcons.plus, size: 16),
      ),
    );

    return Material(
      type: MaterialType.transparency,
      child: Column(
        key: const Key('shell.plansStage'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: context.visualTokens.hairline),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: StructuredSearchBar(
                    query: plansState.searchQuery,
                    schema: kPlanSearchSchema,
                    facets: buildPlanSearchFacets(
                      scopedPlans,
                      pendingQuestions: plansState.pendingHumanQuestionCounts,
                    ),
                    fieldKey: const Key('plans.searchField'),
                    clearButtonKey: const Key('plans.searchField.clear'),
                    filterToggleKey: const Key(
                      'plans.searchField.filterToggle',
                    ),
                    suggestionsKey: const Key('plans.searchField.suggestions'),
                    activeFiltersKey: const Key(
                      'plans.searchField.activeFilters',
                    ),
                    suggestionKeyPrefix: 'plans.searchField.suggestion',
                    chipKeyPrefix: 'plans.searchField.chip',
                    focusNode: widget.searchFocusNode,
                    hint: '搜索计划，或输入 status: project: role:…',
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
                    onQueryChanged: (q) => context.read<PlansBloc>().add(
                      PlanFilterChanged(searchQuery: q),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: buildCreateMenu(),
                ),
              ],
            ),
          ),
          Expanded(
            child: plansState.loading && plansState.plans.isEmpty
                ? const Center(child: AsyncLoadingIndicator(label: '正在加载计划…'))
                : plansState.loadError != null && plansState.plans.isEmpty
                ? ListView(
                    controller: widget.scrollController,
                    padding: const EdgeInsets.all(16),
                    children: [
                      AsyncErrorCard(
                        key: const Key('plans.list.errorCard'),
                        title: '加载计划列表失败',
                        message: plansState.loadError!,
                        retryLabel: '重试',
                        retryButtonKey: const Key('plans.list.retry'),
                        onRetry: () => context.read<PlansBloc>().add(
                          const PlansRequested(),
                        ),
                      ),
                    ],
                  )
                : filtered.isEmpty
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (plansState.loadError != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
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
                      Expanded(
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (hasActiveFilter)
                                SearchResultStatus(
                                  message: '没有匹配当前筛选条件的计划',
                                  style: theme.typography.body.md.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                )
                              else
                                Text(
                                  '暂无计划',
                                  style: theme.typography.body.md.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              const SizedBox(height: 6),
                              if (hasActiveFilter) ...[
                                SaButton.custom(
                                  key: const Key('plans.clearFilters'),
                                  variant: SaButtonVariant.outline,
                                  size: SaButtonSize.xs,
                                  mainAxisSize: MainAxisSize.min,
                                  onPressed: () =>
                                      context.read<PlansBloc>().add(
                                        const PlanFilterChanged(
                                          searchQuery: '',
                                        ),
                                      ),
                                  child: const Text('清除筛选'),
                                ),
                              ] else
                                Text(
                                  '可在主会话输入 /plan 让角色先产出计划，或点开右上角「+」菜单选择「新建计划」手动创建。',
                                  style: theme.typography.body.xs.copyWith(
                                    color: theme.colors.mutedForeground,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  )
                : ListView.separated(
                    controller: widget.scrollController,
                    padding: const EdgeInsets.all(16),
                    itemCount:
                        filtered.length +
                        (plansState.loadError != null ? 1 : 0),
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (ctx, i) {
                      if (plansState.loadError != null && i == 0) {
                        return AsyncErrorCard(
                          key: const Key('plans.list.errorCard'),
                          title: '加载计划列表失败',
                          message: plansState.loadError!,
                          inlineAction: true,
                          retryLabel: '重试',
                          retryButtonKey: const Key('plans.list.retry'),
                          onRetry: () => context.read<PlansBloc>().add(
                            const PlansRequested(),
                          ),
                        );
                      }
                      final plan =
                          filtered[i - (plansState.loadError != null ? 1 : 0)];
                      return _PlanListCard(
                        plan: plan,
                        roles: widget.gov.roles,
                        pendingQuestions: plansState.pendingHumanQuestionsFor(
                          plan.id,
                        ),
                        onOpen: () => context.read<PlansBloc>().add(
                          PlanSelected(plan.id),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _PlanListCard extends StatelessWidget {
  final PlanSummary plan;
  final List<RoleView> roles;
  final int pendingQuestions;
  final VoidCallback onOpen;

  const _PlanListCard({
    required this.plan,
    required this.roles,
    this.pendingQuestions = 0,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final t = context.saTokens;
    final tone = planSummaryStatusTone(plan);
    final hasTasks = plan.totalTaskCount > 0;
    final progress = hasTasks
        ? (plan.completedTaskCount / plan.totalTaskCount).clamp(0.0, 1.0)
        : null;
    final isCompleted = plan.status == PlanStatus.completed;
    final cardRadius = BorderRadius.circular(SaTokens.radiusDefault);

    Widget chip(Widget child) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: t.surfaceContainerLow,
        borderRadius: BorderRadius.circular(SaTokens.radiusSm),
        border: Border.all(color: t.outlineVariant),
      ),
      child: child,
    );

    return FocusableInteractiveControl(
      key: Key('plans.item.${plan.slug}'),
      onTap: onOpen,
      borderRadius: cardRadius,
      builder: (context, hovered, _) => AnimatedContainer(
        duration: SaMotion.navRow,
        curve: SaMotion.linear,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: hovered ? t.surfaceContainerLow : t.surface,
          borderRadius: cardRadius,
          border: Border.all(color: hovered ? t.outline : t.outlineVariant),
        ),
        child: SelectionContainer.disabled(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  StatusIcon(
                    tone: tone,
                    live: plan.sessionActive,
                    size: 13,
                    slotSize: 16,
                    iconOverride: planSummaryStatusIcon(plan),
                  ),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      plan.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textHeightBehavior: SaTypography.textHeightBehavior,
                      style: SaTypography.labelLg.copyWith(
                        fontWeight: SaTypography.weightSemibold,
                        color: t.onSurface,
                      ),
                    ),
                  ),
                  if (pendingQuestions > 0) ...[
                    const SizedBox(width: 8),
                    Container(
                      key: Key('plans.item.pendingQuestion.${plan.slug}'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.statusWarningSurface,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusFull,
                        ),
                      ),
                      child: Text(
                        '待你回答',
                        style: theme.typography.body.xs.copyWith(
                          color: tokens.statusWarning,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              if (plan.summary.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  plan.summary,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textHeightBehavior: SaTypography.textHeightBehavior,
                  style: SaTypography.bodySm.copyWith(
                    color: t.onSurfaceVariant,
                    height: 1.45,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  SizedBox(
                    width: 88,
                    child: SaProgress(
                      value: progress ?? 0,
                      showPercentage: false,
                      height: 4,
                      trackColor: t.surfaceContainerHigh,
                      fillColor: isCompleted ? tokens.statusSuccess : t.primary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    hasTasks
                        ? '任务 ${plan.completedTaskCount}/${plan.totalTaskCount}'
                        : '步骤 ${plan.stepCount}',
                    style: buildMonoTextStyle(
                      base: theme.typography.body.xs,
                      color: t.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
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
                            SaTokens.radiusSm,
                          ),
                          builder: (context, chipHovered, _) => DecoratedBox(
                            decoration: BoxDecoration(
                              color: chipHovered
                                  ? t.surfaceContainer
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(
                                SaTokens.radiusSm,
                              ),
                            ),
                            child: chip(
                              Text(
                                '@plan:${plan.slug}',
                                style: buildMonoTextStyle(
                                  base: theme.typography.body.xs,
                                  color: chipHovered
                                      ? t.onSurface
                                      : t.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (plan.project != null)
                          chip(
                            Text(
                              plan.project!,
                              style: theme.typography.body.xs.copyWith(
                                color: t.onSurfaceVariant,
                              ),
                            ),
                          ),
                        chip(
                          Text(
                            '产物 ${plan.artifactCount}',
                            style: theme.typography.body.xs.copyWith(
                              color: theme.colors.mutedForeground,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    formatTimestampShort(plan.updatedAt),
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                  if (plan.roles.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final rName in plan.roles.take(3))
                          Padding(
                            padding: const EdgeInsets.only(left: 4),
                            child: RoleAvatar(
                              roleName: rName,
                              avatar: roles
                                  .where((r) => r.name == rName)
                                  .firstOrNull
                                  ?.avatar,
                              size: 18,
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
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
