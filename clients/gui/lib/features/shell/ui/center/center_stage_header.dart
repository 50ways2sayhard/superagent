import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/platform/macos_window_chrome.dart';
import '../../../../core/platform/shortcut_platform.dart';
import '../../../../core/ui_labels.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../../governance/ui/integrations/plugin_entry_model.dart';
import '../../../governance/state/governance_bloc.dart';
import '../../../governance/ui/shared/governance_unsaved_guard.dart';
import '../../../insights/state/insights_bloc.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../plans/ui/plan_header_actions.dart';
import '../../../tickets/state/ticket_board_cubit.dart';
import '../../../tickets/state/ticket_detail_bloc.dart';
import '../../state/attention_summary.dart';
import '../../state/right_dock_cubit.dart';
import '../../state/shell_layout_cubit.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/app_tooltip.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../../conversation/ui/activity_widgets.dart';
import 'project_scope_selector.dart';

/// Top header bar of the center stage: section title, mobile/sidebar toggle,
/// active ticket phase badge, quick close action, and admin Pause/Resume.
class CenterStageHeader extends StatelessWidget {
  final ShellLayoutState layout;
  final HubConnectionState conn;
  final GovernanceState gov;
  final InsightsState insights;
  final TicketBoardState board;
  final PlansState plans;
  final AttentionSummary? attentionSummary;
  final WindowSizeClass sizeClass;
  final ValueChanged<String>? onCitePlanInMainSession;

  /// Scrolled-content hook (Batch 2): the center stage passes `true` once the
  /// conversation scrolls under the header so the hairline only appears when
  /// content actually slides beneath. Non-workbench stages always show it.
  final bool showBottomHairline;
  final FocusNode? mobileDrawerButtonFocusNode;
  final VoidCallback? onOpenMobileDrawer;
  final VoidCallback? onOpenQuickSearch;

  const CenterStageHeader({
    super.key,
    required this.layout,
    required this.conn,
    required this.gov,
    required this.insights,
    required this.board,
    this.plans = const PlansState(),
    this.attentionSummary,
    required this.sizeClass,
    this.onCitePlanInMainSession,
    this.showBottomHairline = false,
    this.mobileDrawerButtonFocusNode,
    this.onOpenMobileDrawer,
    this.onOpenQuickSearch,
  });

  List<FItem> _buildSessionToggleItems(
    BuildContext actionContext,
    AppVisualTokens tokens, {
    required VoidCallback onHide,
    required bool includeFilter,
    required bool includeQuiet,
  }) {
    final layoutCubit = actionContext.read<ShellLayoutCubit>();
    return [
      if (includeFilter)
        FItem(
          key: const Key('shell.overflow.filterNeedsAttention'),
          selected: layout.mainSessionNeedsAttentionOnly,
          prefix: Icon(
            FLucideIcons.listFilter,
            size: 15,
            color: layout.mainSessionNeedsAttentionOnly
                ? tokens.textPrimary
                : tokens.textSecondary,
          ),
          title: const Text('仅看待我处理'),
          suffix: layout.mainSessionNeedsAttentionOnly
              ? Icon(FLucideIcons.check, size: 14, color: tokens.textPrimary)
              : const SizedBox(width: 14),
          onPress: () {
            onHide();
            layoutCubit.setMainSessionNeedsAttentionOnly(
              !layout.mainSessionNeedsAttentionOnly,
            );
          },
        ),
      if (includeQuiet)
        FItem(
          key: const Key('shell.overflow.quietMode'),
          selected: layout.mainSessionQuietMode,
          prefix: Icon(
            layout.mainSessionQuietMode
                ? FLucideIcons.eyeOff
                : FLucideIcons.eye,
            size: 15,
            color: layout.mainSessionQuietMode
                ? tokens.textPrimary
                : tokens.textSecondary,
          ),
          title: const Text('安静模式'),
          suffix: layout.mainSessionQuietMode
              ? Icon(FLucideIcons.check, size: 14, color: tokens.textPrimary)
              : const SizedBox(width: 14),
          onPress: () {
            onHide();
            layoutCubit.toggleMainSessionQuietMode();
          },
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final inspectorOpen = layout.isInspectorVisible(sizeClass);
    final needsPersonCount =
        attentionSummary?.totalCount ??
        board.tickets
            .where(
              (t) => !t.phase.isInactive && t.phase.needsPerson && !t.isSnoozed,
            )
            .length;
    final activeProjectScope = board.selectedProjectScope;
    final nonArchivedTickets = board.tickets
        .where((t) => !t.phase.isArchived)
        .toList();
    final hiddenOtherProjectCount =
        activeProjectScope != null && activeProjectScope.trim().isNotEmpty
        ? (attentionSummary?.hiddenInOtherProjects(activeProjectScope) ??
              board.tickets
                  .where(
                    (t) =>
                        !t.phase.isInactive &&
                        t.phase.needsPerson &&
                        !t.isSnoozed &&
                        t.projectLabel != activeProjectScope.trim(),
                  )
                  .length)
        : 0;

    final headerTitle = switch (layout.section) {
      NavSection.workbench => '主会话',
      NavSection.work => '工作',
      NavSection.projects => '设置 · 项目管理 (${gov.projects.length})',
      NavSection.mainSession => '设置 · 主会话',
      NavSection.fleet => '设置 · 角色管理 (${gov.roles.length})',
      NavSection.executors => '设置 · 本机执行器 (${gov.profiles.length})',
      NavSection.mcps =>
        '设置 · MCP 工具 (${gov.integrations.where((i) => i.isMcp).length})',
      NavSection.plugins =>
        '设置 · 插件 (${buildUnifiedPluginEntries(gov.installedPlugins, gov.integrations).length})',
      NavSection.skills => '设置 · 本地技能 (${gov.skills.length})',
      NavSection.hooks => '设置 · $lifecycleHooksLabel (${gov.hooks.length})',
      NavSection.decisions =>
        '记忆 (${insights.memories.where((m) => m.status == 'active').length + insights.decisionLog.length})',
      NavSection.cron =>
        '定时任务 (${gov.cronJobs.length + gov.wakeups.where((w) => w.status == 'pending').length + gov.watches.where((w) => w.status == 'active').length})',
      NavSection.observability => '健康与用量',
      NavSection.appearance => '设置 · 外观',
      NavSection.notifications => '设置 · 通知',
      NavSection.general => '设置 · 连接与账号',
      NavSection.hubService => '设置 · 本机服务与策略',
    };
    final actionContext = context;
    final isCompact = sizeClass == WindowSizeClass.compact;
    final activePlan =
        (layout.section == NavSection.work &&
            layout.boardViewMode == 'plans' &&
            plans.selectedPlanId != null)
        ? plans.detail
        : null;
    // Non-settings views always keep the sidebar (or 68px rail) mounted at the
    // leading edge above the traffic lights, so only Settings needs the inset here.
    final trafficLightsInset =
        isMacOsDesktopChrome && !isCompact && layout.section.isSettings
        ? AppVisualTokens.macOsTrafficLightsInset
        : 0.0;
    final hairlineVisible = activePlan != null
        ? false
        : layout.section != NavSection.workbench || showBottomHairline;
    final isMacShortcuts = isMacOsShortcutPlatform(context);
    final foldShortcut = isMacShortcuts ? '⌘\\' : 'Ctrl+\\';
    final searchShortcut = isMacShortcuts ? '⌘K' : 'Ctrl+K';
    final searchTooltip = '快速搜索 ($searchShortcut)';
    final searchSemanticLabel = '快速搜索 ($searchShortcut)';
    final compactHasActiveFilter =
        layout.section == NavSection.workbench &&
        layout.mainSessionNeedsAttentionOnly;
    final compactHasActiveQuiet =
        layout.section == NavSection.workbench && layout.mainSessionQuietMode;
    final compactHasActiveToggle =
        compactHasActiveFilter || compactHasActiveQuiet;
    final healthAlertCount = conn.hubStatus?.items.length ?? 0;
    final pendingPromotionCount = insights.pendingPromotionCount;
    final hasUrgentDrawerCue = needsPersonCount > 0 || healthAlertCount > 0;
    final hasDrawerCue = hasUrgentDrawerCue || pendingPromotionCount > 0;
    final drawerCueParts = <String>[
      if (needsPersonCount > 0) '$needsPersonCount 项待你决定',
      if (healthAlertCount > 0) '$healthAlertCount 项健康告警',
      if (pendingPromotionCount > 0) '$pendingPromotionCount 项记忆待晋升',
    ];
    final drawerTooltip = drawerCueParts.isEmpty
        ? '打开导航菜单 ($foldShortcut)'
        : '打开导航菜单 ($foldShortcut) · ${drawerCueParts.join(' · ')}';
    final drawerSemanticLabel = drawerCueParts.isEmpty
        ? '打开导航菜单'
        : '打开导航菜单，${drawerCueParts.join('，')}';

    return Semantics(
      role: SemanticsRole.region,
      container: true,
      explicitChildNodes: true,
      label: '顶部栏',
      child: Container(
        key: const Key('shell.centerStageHeader'),
        constraints: const BoxConstraints(
          minHeight: AppVisualTokens.headerHeight,
        ),
        decoration: BoxDecoration(
          color: tokens.canvas,
          border: hairlineVisible
              ? Border(bottom: BorderSide(color: tokens.hairline))
              : null,
        ),
        child: MacOsWindowDragArea(
          child: Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              (isCompact ? 8 : 16) + trafficLightsInset,
              4,
              isCompact ? 8 : 12,
              4,
            ),
            child: LayoutBuilder(
              builder: (context, headerConstraints) {
                final compactNarrowPill =
                    isCompact && headerConstraints.maxWidth < 380;
                return Row(
                  children: [
                    if (isCompact)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 4),
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            _HeaderIconButton(
                              key: const Key('shell.openMobileDrawerButton'),
                              focusNode: mobileDrawerButtonFocusNode,
                              icon: FLucideIcons.menu,
                              size: 18,
                              hitSize: 44,
                              semanticLabel: drawerSemanticLabel,
                              tooltip: drawerTooltip,
                              expanded: layout.mobileDrawerOpen,
                              active: layout.mobileDrawerOpen,
                              onTap:
                                  onOpenMobileDrawer ??
                                  () => context
                                      .read<ShellLayoutCubit>()
                                      .toggleMobileDrawer(),
                            ),
                            if (hasDrawerCue)
                              PositionedDirectional(
                                end: 4,
                                top: 4,
                                child: IgnorePointer(
                                  child: StatusDot(
                                    dotKey: const Key(
                                      'shell.header.sidebarHiddenAttentionBadge',
                                    ),
                                    tone: hasUrgentDrawerCue
                                        ? StatusTone.attention
                                        : StatusTone.muted,
                                    size: 8,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      )
                    else if (layout.section.isSettings)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 10),
                        child: AppTooltip(
                          message: '返回对话工作台 (⌘1)',
                          child: FButton(
                            key: const Key('shell.nav.workbench'),
                            variant: FButtonVariant.ghost,
                            size: FButtonSizeVariant.xs,
                            mainAxisSize: MainAxisSize.min,
                            prefix: const Icon(
                              FLucideIcons.arrowLeft,
                              size: 14,
                            ),
                            onPress: () async {
                              final proceed =
                                  await confirmDiscardBeforeGovernanceNavigation(
                                    context,
                                  );
                              if (!proceed || !context.mounted) return;
                              context.read<ShellLayoutCubit>().selectSection(
                                NavSection.workbench,
                              );
                            },
                            child: const Text('返回对话'),
                          ),
                        ),
                      ),
                    if (!layout.section.isSettings) ...[
                      ProjectScopeSelector(
                        projects: gov.projects,
                        selectedScope: activeProjectScope,
                        nonArchivedTickets: nonArchivedTickets,
                        attentionSummary: attentionSummary,
                        totalNeedsPersonFallback: needsPersonCount,
                        hiddenOtherProjectAttention: hiddenOtherProjectCount,
                        compact: isCompact,
                        onSelectScope: (scope) => context
                            .read<TicketBoardCubit>()
                            .projectScopeChanged(scope),
                        onOpenProjectsSettings: () async {
                          final proceed =
                              await confirmDiscardBeforeGovernanceNavigation(
                                context,
                              );
                          if (!proceed || !context.mounted) return;
                          context.read<ShellLayoutCubit>().openSettings(
                            NavSection.projects,
                          );
                        },
                      ),
                      SizedBox(width: isCompact ? 6 : 10),
                    ],
                    Expanded(
                      child: activePlan != null
                          ? Row(
                              children: [
                                if (isCompact)
                                  AppIconButton(
                                    key: const Key('plans.detail.backButton'),
                                    semanticLabel: '返回计划列表',
                                    variant: FButtonVariant.ghost,
                                    size: FButtonSizeVariant.xs,
                                    onPress: () => context
                                        .read<PlansBloc>()
                                        .add(const PlanCleared()),
                                    child: const Icon(
                                      FLucideIcons.arrowLeft,
                                      size: 16,
                                    ),
                                  )
                                else ...[
                                  FocusableInteractiveControl(
                                    key: const Key('plans.detail.backButton'),
                                    semanticLabel: '返回计划列表',
                                    borderRadius: BorderRadius.circular(
                                      AppVisualTokens.radiusXs,
                                    ),
                                    onTap: () => context.read<PlansBloc>().add(
                                      const PlanCleared(),
                                    ),
                                    builder: (context, hovered, focused) =>
                                        DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: hovered
                                                ? tokens.hover
                                                : Colors.transparent,
                                            borderRadius: BorderRadius.circular(
                                              AppVisualTokens.radiusXs,
                                            ),
                                          ),
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 4,
                                            ),
                                            child: Text(
                                              '计划',
                                              style: theme.typography.body.sm
                                                  .copyWith(
                                                    fontSize: 13.5,
                                                    fontWeight: FontWeight.w500,
                                                    color: tokens.textTertiary,
                                                  ),
                                            ),
                                          ),
                                        ),
                                  ),
                                  Text(
                                    '/',
                                    style: theme.typography.body.sm.copyWith(
                                      fontSize: 14,
                                      color: tokens.borderFocus,
                                    ),
                                  ),
                                ],
                                const SizedBox(width: 7),
                                Flexible(
                                  child: () {
                                    final titleText = SemanticHeading(
                                      level: 1,
                                      child: Text(
                                        activePlan.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.typography.body.md
                                            .copyWith(
                                              fontSize: 14.5,
                                              fontWeight: FontWeight.w600,
                                              color: tokens.textPrimary,
                                            ),
                                      ),
                                    );
                                    if (!activePlan.sessionActive) {
                                      return titleText;
                                    }
                                    return Shimmer(
                                      key: const Key(
                                        'plans.detail.titleShimmer',
                                      ),
                                      colors: [
                                        tokens.textTertiary,
                                        tokens.textPrimary,
                                        tokens.textTertiary,
                                      ],
                                      child: titleText,
                                    );
                                  }(),
                                ),
                                const SizedBox(width: 8),
                                StatusBadge(
                                  tone: planSummaryStatusTone(activePlan),
                                  label: activePlan.status.label,
                                  live: activePlan.sessionActive,
                                  iconOverride: planSummaryStatusIcon(
                                    activePlan,
                                  ),
                                ),
                              ],
                            )
                          : LayoutBuilder(
                              builder: (context, middleConstraints) {
                                final middleWidth = middleConstraints.maxWidth;
                                final showFilterToggle =
                                    layout.section == NavSection.workbench &&
                                    sizeClass != WindowSizeClass.compact &&
                                    middleWidth >= 210;
                                final showQuietToggle =
                                    showFilterToggle &&
                                    !layout.mainSessionNeedsAttentionOnly &&
                                    middleWidth >= 285;
                                final showHiddenFilterInOverflow =
                                    layout.section == NavSection.workbench &&
                                    sizeClass != WindowSizeClass.compact &&
                                    !showFilterToggle;
                                final showHiddenQuietInOverflow =
                                    layout.section == NavSection.workbench &&
                                    sizeClass != WindowSizeClass.compact &&
                                    !layout.mainSessionNeedsAttentionOnly &&
                                    !showQuietToggle;
                                final showContextualOverflow =
                                    (showHiddenFilterInOverflow ||
                                        showHiddenQuietInOverflow) &&
                                    middleWidth >= 28;
                                final hasActiveHiddenFilter =
                                    showHiddenFilterInOverflow &&
                                    layout.mainSessionNeedsAttentionOnly;
                                final hasActiveHiddenQuiet =
                                    showHiddenQuietInOverflow &&
                                    layout.mainSessionQuietMode;
                                final hasActiveHiddenToggle =
                                    hasActiveHiddenFilter ||
                                    hasActiveHiddenQuiet;
                                return Row(
                                  children: [
                                    if (layout.section == NavSection.work) ...[
                                      Icon(
                                        FLucideIcons.layoutGrid,
                                        size: 15,
                                        color: tokens.textTertiary,
                                      ),
                                      const SizedBox(width: 8),
                                    ],
                                    Flexible(
                                      child: SemanticHeading(
                                        level: 1,
                                        child: Text(
                                          headerTitle,
                                          style: theme.typography.body.md
                                              .copyWith(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w600,
                                                color: tokens.textPrimary,
                                              ),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ),
                                    if (layout.section == NavSection.work) ...[
                                      const SizedBox(width: 8),
                                      Text(
                                        '${board.filteredTickets.length}',
                                        style: theme.typography.body.sm
                                            .copyWith(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w500,
                                              color: tokens.textTertiary,
                                              fontFeatures: const [
                                                FontFeature.tabularFigures(),
                                              ],
                                            ),
                                      ),
                                    ],
                                    if (layout.section ==
                                            NavSection.workbench &&
                                        activeProjectScope != null &&
                                        activeProjectScope.isNotEmpty &&
                                        hiddenOtherProjectCount > 0) ...[
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: AppTooltip(
                                          message:
                                              '其他项目有 $hiddenOtherProjectCount 项待你决定，点击查看全部项目',
                                          child: CompactInteractiveChip(
                                            key: const Key(
                                              'shell.header.hiddenProjectAttentionBadge',
                                            ),
                                            onTap: () => context
                                                .read<TicketBoardCubit>()
                                                .projectScopeChanged(null),
                                            borderRadius: BorderRadius.circular(
                                              AppVisualTokens.radiusFull,
                                            ),
                                            semanticLabel:
                                                '其他项目有 $hiddenOtherProjectCount 项待你决定，点击查看全部项目',
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 7,
                                                    vertical: 2,
                                                  ),
                                              decoration: BoxDecoration(
                                                color: tokens.dangerSurface,
                                                borderRadius:
                                                    BorderRadius.circular(
                                                      AppVisualTokens
                                                          .radiusFull,
                                                    ),
                                              ),
                                              child: Text(
                                                '其他项目 !$hiddenOtherProjectCount',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                  color: tokens.dangerText,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                    if (showFilterToggle) ...[
                                      const SizedBox(width: 10),
                                      _MainSessionFilterToggle(
                                        needsAttentionOnly: layout
                                            .mainSessionNeedsAttentionOnly,
                                        onChanged: (onlyAttention) => context
                                            .read<ShellLayoutCubit>()
                                            .setMainSessionNeedsAttentionOnly(
                                              onlyAttention,
                                            ),
                                      ),
                                      if (showQuietToggle) ...[
                                        const SizedBox(width: 6),
                                        _MainSessionQuietToggle(
                                          quietMode:
                                              layout.mainSessionQuietMode,
                                          onTap: () => context
                                              .read<ShellLayoutCubit>()
                                              .toggleMainSessionQuietMode(),
                                        ),
                                      ],
                                    ],
                                    if (showContextualOverflow) ...[
                                      if (middleWidth >= 34)
                                        const SizedBox(width: 6),
                                      FPopoverMenu(
                                        menuAnchor: Alignment.topRight,
                                        childAnchor: Alignment.bottomRight,
                                        spacing: const FPortalSpacing(6),
                                        menuBuilder: (context, controller, _) => [
                                          FItemGroup(
                                            children: _buildSessionToggleItems(
                                              actionContext,
                                              tokens,
                                              onHide: controller.hide,
                                              includeFilter:
                                                  showHiddenFilterInOverflow,
                                              includeQuiet:
                                                  showHiddenQuietInOverflow,
                                            ),
                                          ),
                                        ],
                                        builder: (context, controller, _) =>
                                            _OverflowTriggerButton(
                                              buttonKey: const Key(
                                                'shell.header.sessionOverflowMenu',
                                              ),
                                              tooltip: '更多会话选项',
                                              semanticLabel:
                                                  hasActiveHiddenFilter
                                                  ? '更多会话选项，已开启仅看待我处理'
                                                  : hasActiveHiddenQuiet
                                                  ? '更多会话选项，已开启安静模式'
                                                  : '更多会话选项',
                                              iconSize: 16,
                                              hitSize: 28,
                                              showActiveDot:
                                                  hasActiveHiddenToggle,
                                              attentionActive:
                                                  hasActiveHiddenFilter,
                                              onTap: controller.toggle,
                                            ),
                                      ),
                                    ],
                                  ],
                                );
                              },
                            ),
                    ),
                    SizedBox(width: isCompact ? 4 : 8),
                    if (activePlan != null) ...[
                      PlanHeaderActions(
                        plan: activePlan,
                        gov: gov,
                        mutating: plans.mutating,
                        onCitePlanInMainSession: onCitePlanInMainSession,
                      ),
                      if (sizeClass != WindowSizeClass.compact)
                        Container(
                          width: 1,
                          height: 16,
                          margin: const EdgeInsets.symmetric(horizontal: 6),
                          color: tokens.hairline,
                        ),
                    ],
                    if (layout.section == NavSection.workbench &&
                        needsPersonCount > 0) ...[
                      _SoftDangerPill(
                        key: const Key('shell.header.needsPersonPill'),
                        semanticLabel: compactNarrowPill
                            ? '待你决定 ($needsPersonCount)'
                            : null,
                        onTap: () {
                          context.read<PlansBloc?>()?.add(const PlanCleared());
                          context.read<TicketDetailBloc?>()?.add(
                            const TicketPanelClosed(),
                          );
                          context.read<ShellLayoutCubit>().openWork(
                            mode: 'kanban',
                          );
                        },
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(FLucideIcons.bellRing, size: 12),
                            const SizedBox(width: 5),
                            Text(
                              compactNarrowPill
                                  ? '$needsPersonCount'
                                  : '待你决定 ($needsPersonCount)',
                            ),
                          ],
                        ),
                      ),
                      SizedBox(width: isCompact ? 2 : 6),
                    ],
                    if (onOpenQuickSearch != null) ...[
                      _HeaderIconButton(
                        key: const Key('shell.header.quickSearchButton'),
                        icon: FLucideIcons.search,
                        size: isCompact ? 18 : 16,
                        hitSize: isCompact ? 44 : 28,
                        semanticLabel: searchSemanticLabel,
                        tooltip: searchTooltip,
                        onTap: onOpenQuickSearch!,
                      ),
                      if (!isCompact) const SizedBox(width: 4),
                    ],
                    if (sizeClass != WindowSizeClass.compact)
                      _HeaderIconButton(
                        key: const Key('shell.toggleRightInspectorButton'),
                        icon: FLucideIcons.panelRight,
                        size: 16,
                        semanticLabel: inspectorOpen ? '收起右侧面板' : '打开右侧面板',
                        active: inspectorOpen,
                        onTap: () => context
                            .read<ShellLayoutCubit>()
                            .toggleRightInspector(sizeClass: sizeClass),
                      ),
                    if (sizeClass == WindowSizeClass.compact)
                      FPopoverMenu(
                        menuAnchor: Alignment.bottomRight,
                        childAnchor: Alignment.topRight,
                        spacing: const FPortalSpacing(6),
                        menuBuilder: (context, controller, _) {
                          Future<void> handleAction(String action) async {
                            final layoutCubit = actionContext
                                .read<ShellLayoutCubit>();
                            final connBloc = actionContext
                                .read<ConnectionBloc>();
                            switch (action) {
                              case 'inspect':
                                layoutCubit.openInspector(sizeClass: sizeClass);
                                actionContext
                                    .read<RightDockCubit?>()
                                    ?.selectContext();
                              case 'pause':
                                final confirmed = await showConfirmActionDialog(
                                  actionContext,
                                  title: '暂停 Hub 派发与评估？',
                                  description:
                                      '暂停后，新的任务将不会自动开始评估或派发给执行器，直到管理员点击「恢复运行」。',
                                  confirmLabel: '确认暂停',
                                  destructive: true,
                                );
                                if (confirmed) {
                                  connBloc.add(const ConnectionPauseToggled());
                                }
                              case 'resume':
                                connBloc.add(const ConnectionPauseToggled());
                              case 'theme':
                                final brightness =
                                    MediaQuery.maybePlatformBrightnessOf(
                                      actionContext,
                                    ) ??
                                    WidgetsBinding
                                        .instance
                                        .platformDispatcher
                                        .platformBrightness;
                                layoutCubit.toggleThemeMode(
                                  platformBrightness: brightness,
                                );
                              case 'disconnect':
                                final confirmed = await showConfirmActionDialog(
                                  actionContext,
                                  title: '断开连接并退出登录？',
                                  description: '退出后将清除本机保存的访问凭证，需要重新输入 Token 才能连接当前 Hub。',
                                  confirmLabel: '断开连接',
                                  destructive: true,
                                );
                                if (confirmed) {
                                  connBloc.add(const ConnectionDisconnected());
                                }
                            }
                          }

                          FItem item(
                            String action,
                            String label, {
                            Key? key,
                            IconData? icon,
                            bool destructive = false,
                          }) => FItem(
                            key: key,
                            variant: destructive
                                ? FItemVariant.destructive
                                : FItemVariant.primary,
                            prefix: icon == null ? null : Icon(icon, size: 15),
                            title: Text(label),
                            onPress: () {
                              controller.hide();
                              handleAction(action);
                            },
                          );

                          return [
                            if (layout.section == NavSection.workbench)
                              FItemGroup(
                                children: _buildSessionToggleItems(
                                  actionContext,
                                  tokens,
                                  onHide: controller.hide,
                                  includeFilter: true,
                                  includeQuiet: true,
                                ),
                              ),
                            FItemGroup(
                              children: [
                                item(
                                  'inspect',
                                  '工具面板',
                                  icon: FLucideIcons.panelRight,
                                ),
                                if (conn.user?.admin == true)
                                  item(
                                    conn.isPaused ? 'resume' : 'pause',
                                    conn.isPaused ? '恢复运行 Hub' : '暂停 Hub',
                                    icon: conn.isPaused
                                        ? FLucideIcons.play
                                        : FLucideIcons.pause,
                                    destructive: !conn.isPaused,
                                  ),
                                item(
                                  'theme',
                                  '切换深浅色主题',
                                  icon: FLucideIcons.sunMoon,
                                ),
                                item(
                                  'disconnect',
                                  '断开连接',
                                  icon: FLucideIcons.logOut,
                                  destructive: true,
                                ),
                              ],
                            ),
                          ];
                        },
                        builder: (context, controller, _) =>
                            _OverflowTriggerButton(
                              buttonKey: const Key('shell.compactOverflowMenu'),
                              tooltip: '更多操作',
                              semanticLabel: compactHasActiveFilter
                                  ? '更多操作，已开启仅看待我处理'
                                  : compactHasActiveQuiet
                                  ? '更多操作，已开启安静模式'
                                  : '更多操作',
                              iconSize: 18,
                              hitSize: 44,
                              showActiveDot: compactHasActiveToggle,
                              attentionActive: compactHasActiveFilter,
                              onTap: controller.toggle,
                            ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Small hover-filled ghost icon button used in the center stage header.
class _HeaderIconButton extends StatelessWidget {
  final IconData icon;
  final double size;
  final double hitSize;
  final FocusNode? focusNode;
  final String semanticLabel;
  final String? tooltip;
  final bool? expanded;
  final VoidCallback onTap;
  final bool active;

  const _HeaderIconButton({
    super.key,
    required this.icon,
    required this.size,
    this.hitSize = 28,
    this.focusNode,
    required this.semanticLabel,
    this.tooltip,
    this.expanded,
    required this.onTap,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final isLarge = hitSize >= 36;
    final radius = BorderRadius.circular(
      isLarge ? AppVisualTokens.radiusCard : AppVisualTokens.radiusXs,
    );
    return AppIconButton.compact(
      focusNode: focusNode,
      semanticLabel: semanticLabel,
      tooltip: tooltip,
      expanded: expanded,
      selected: active,
      borderRadius: radius,
      constraints: BoxConstraints.tightFor(width: hitSize, height: hitSize),
      padding: EdgeInsets.zero,
      onPress: onTap,
      child: Icon(
        icon,
        size: size,
        color: active ? tokens.textPrimary : tokens.textSecondary,
      ),
    );
  }
}

/// Overflow menu trigger button with an optional subtle active indicator badge
/// when a hidden session toggle is currently enabled.
class _OverflowTriggerButton extends StatelessWidget {
  final Key buttonKey;
  final String tooltip;
  final String semanticLabel;
  final double iconSize;
  final double hitSize;
  final bool showActiveDot;
  final bool attentionActive;
  final VoidCallback onTap;

  const _OverflowTriggerButton({
    required this.buttonKey,
    required this.tooltip,
    required this.semanticLabel,
    required this.iconSize,
    required this.hitSize,
    required this.showActiveDot,
    required this.attentionActive,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final dotInset = hitSize >= 36 ? 5.0 : 3.0;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        _HeaderIconButton(
          key: buttonKey,
          icon: FLucideIcons.ellipsis,
          size: iconSize,
          hitSize: hitSize,
          semanticLabel: semanticLabel,
          tooltip: tooltip,
          onTap: onTap,
        ),
        if (showActiveDot)
          PositionedDirectional(
            end: dotInset,
            top: dotInset,
            child: IgnorePointer(
              child: Container(
                key: const Key('shell.header.overflowActiveDot'),
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: attentionActive
                      ? tokens.statusAttention
                      : tokens.textSecondary,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Soft danger pill (`dangerSurface` + `dangerText`) replacing the heavy
/// solid destructive button for ambient alerts in chrome bars.
class _SoftDangerPill extends StatelessWidget {
  final Widget child;
  final VoidCallback onTap;
  final String? semanticLabel;

  const _SoftDangerPill({
    super.key,
    required this.child,
    required this.onTap,
    this.semanticLabel,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final radius = BorderRadius.circular(AppVisualTokens.radiusFull);
    return FocusableInteractiveControl(
      onTap: onTap,
      semanticLabel: semanticLabel,
      borderRadius: radius,
      builder: (context, hovered, focused) => AnimatedContainer(
        duration: FocusableInteractiveControl.transitionDuration(context),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: hovered ? tokens.alertSurfaceHover : tokens.dangerSurface,
          borderRadius: radius,
        ),
        child: DefaultTextStyle.merge(
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: tokens.dangerText,
          ),
          child: IconTheme.merge(
            data: IconThemeData(color: tokens.dangerText, size: 12),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _MainSessionFilterToggle extends StatelessWidget {
  final bool needsAttentionOnly;
  final ValueChanged<bool> onChanged;

  const _MainSessionFilterToggle({
    required this.needsAttentionOnly,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return Container(
      key: const Key('shell.header.mainSessionFilter'),
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: tokens.hover,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
        border: Border.all(color: tokens.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _FilterPillOption(
            key: const Key('shell.header.filterAll'),
            label: '全部',
            active: !needsAttentionOnly,
            onTap: () => onChanged(false),
          ),
          _FilterPillOption(
            key: const Key('shell.header.filterNeedsAttention'),
            label: '待我处理',
            active: needsAttentionOnly,
            onTap: () => onChanged(true),
          ),
        ],
      ),
    );
  }
}

class _FilterPillOption extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _FilterPillOption({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final radius = BorderRadius.circular(AppVisualTokens.radiusFull);
    return CompactInteractiveChip(
      onTap: onTap,
      selected: active,
      semanticLabel: label,
      borderRadius: radius,
      child: Container(
        constraints: const BoxConstraints(
          minWidth: AppVisualTokens.minTargetSize,
          minHeight: AppVisualTokens.minTargetSize,
        ),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: active ? tokens.card : Colors.transparent,
          borderRadius: radius,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            color: active ? tokens.textPrimary : tokens.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _MainSessionQuietToggle extends StatelessWidget {
  final bool quietMode;
  final VoidCallback onTap;

  const _MainSessionQuietToggle({required this.quietMode, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final radius = BorderRadius.circular(AppVisualTokens.radiusFull);
    return AppTooltip(
      message: quietMode ? '安静模式已开启：折叠连续后台回执，点击展开全部' : '安静模式已关闭，点击开启自动折叠',
      child: CompactInteractiveChip(
        key: const Key('shell.header.quietModeToggle'),
        onTap: onTap,
        selected: quietMode,
        semanticLabel: quietMode ? '安静模式，已开启' : '安静模式，已关闭',
        borderRadius: radius,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: quietMode ? tokens.card : tokens.hover,
            borderRadius: radius,
            border: Border.all(
              color: quietMode ? tokens.borderSubtle : tokens.hairline,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                quietMode ? FLucideIcons.eyeOff : FLucideIcons.eye,
                size: 11.5,
                color: quietMode ? tokens.textPrimary : tokens.textTertiary,
              ),
              const SizedBox(width: 4),
              Text(
                '安静',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: quietMode ? FontWeight.w600 : FontWeight.w500,
                  color: quietMode ? tokens.textPrimary : tokens.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
