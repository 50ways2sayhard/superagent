import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../../core/ui_labels.dart';
import '../../connect/state/connection_bloc.dart';
import '../../governance/state/governance_bloc.dart';
import '../../governance/ui/shared/governance_slice_activation_mixin.dart';
import '../../insights/state/insights_bloc.dart';
import '../../shell/state/shell_layout_cubit.dart';
import '../state/plans_bloc.dart';
import '../../tickets/state/ticket_board_cubit.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/animated_disclosure.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/markdown_message_body.dart';
import '../../../core/widgets/modal_overlay_shell.dart';
import '../../../core/widgets/role_avatar.dart';
import '../../../core/widgets/status_indicators.dart';
import '../../tickets/ui/inspector/artifact_detail_dialog.dart';
import '../../conversation/ui/activity_widgets.dart';
import '../../tickets/ui/shared/ticket_actions.dart';
import 'dependency_plan_view.dart';
import 'plan_accept_hooks_dialog.dart';
import 'plan_conversation_tab.dart';
import 'plan_execution_drawer.dart' show resolvePlanArtifactForDialog;
import 'plan_hooks_panel.dart';
import 'plan_metadata_strip.dart';
import 'plan_steps_graph.dart';
import 'plan_timeline_view.dart';
import '../../../core/platform/system_fonts.dart';

import 'package:superagent_ui/superagent_ui.dart';

enum _PlanDetailMode { execute, blueprint }

class PlanDetailPane extends StatefulWidget {
  final PlanDetailPaneData data;
  final GovernanceState gov;
  final TicketBoardState board;

  const PlanDetailPane({
    super.key,
    required this.data,
    required this.gov,
    required this.board,
  });

  @override
  State<PlanDetailPane> createState() => _PlanDetailPaneState();
}

/// Wrapper passing detail + loading/mutating flags cleanly to [PlanDetailPane].
class PlanDetailPaneData {
  final PlanDetailView detail;
  final bool mutating;
  final PlanExportResult? lastExport;
  final List<ConversationItemView> conversation;
  final List<PlanActivityEntry> activities;
  final bool loadingConversation;
  final bool sendingMessage;

  const PlanDetailPaneData({
    required this.detail,
    required this.mutating,
    this.lastExport,
    this.conversation = const [],
    this.activities = const [],
    this.loadingConversation = false,
    this.sendingMessage = false,
  });
}

class _PlanDetailPaneState extends State<PlanDetailPane>
    with GovernanceSliceActivationMixin<PlanDetailPane> {
  static const _requiredSlices = {GovernanceSlice.watches};
  late _PlanDetailMode _mode;
  String? _selectedStepKey;
  bool _metaExpanded = false;
  bool _hooksExpanded = false;
  bool _timelineExpanded = false;
  bool _ticketDepsExpanded = false;
  final Object _archiveViewOwner = Object();
  TicketBoardCubit? _boardCubit;
  final ScrollController _blueprintScrollController = ScrollController();
  final GlobalKey _hooksSectionKey = GlobalKey();
  int _hooksScrollRequestId = 0;
  Timer? _hooksScrollFollowupTimer;

  @override
  Set<GovernanceSlice> get requiredGovernanceSlices => _requiredSlices;

  static bool _hasCompletionSummary(PlanDetailView plan) =>
      plan.status == PlanStatus.pendingAcceptance ||
      plan.status == PlanStatus.completed ||
      (plan.status == PlanStatus.archived &&
          (plan.completionSummary?.trim().isNotEmpty ?? false));

  /// Only a finished plan leads with its completion summary in Blueprint mode.
  /// Every other status — `pendingAcceptance` included, since the person still
  /// has to accept it — leads with Execution mode.
  static bool _leadsWithSummary(PlanDetailView plan) =>
      _hasCompletionSummary(plan) &&
      plan.status != PlanStatus.pendingAcceptance;

  bool _planHasTicketDeps(PlanDetailView plan) {
    return widget.board.tickets.any(
      (t) => t.planId == plan.id && t.dependsOn.isNotEmpty,
    );
  }

  void _syncTicketDepsArchiveView() {
    final active =
        _mode == _PlanDetailMode.blueprint &&
        _ticketDepsExpanded &&
        _planHasTicketDeps(widget.data.detail);
    _boardCubit?.setArchiveViewActive(active, owner: _archiveViewOwner);
  }

  @override
  void initState() {
    super.initState();
    _mode = _leadsWithSummary(widget.data.detail)
        ? _PlanDetailMode.blueprint
        : _PlanDetailMode.execute;
    _ticketDepsExpanded = _planHasTicketDeps(widget.data.detail);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextBoardCubit = context.read<TicketBoardCubit?>();
    if (!identical(nextBoardCubit, _boardCubit)) {
      _boardCubit?.setArchiveViewActive(false, owner: _archiveViewOwner);
      _boardCubit = nextBoardCubit;
    }
    _syncTicketDepsArchiveView();
  }

  @override
  void didUpdateWidget(covariant PlanDetailPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldPlan = oldWidget.data.detail;
    final nextPlan = widget.data.detail;
    if (oldPlan.id != nextPlan.id) {
      _cancelPendingHooksScroll();
      _selectedStepKey = null;
      _metaExpanded = false;
      _hooksExpanded = false;
      _timelineExpanded = false;
      _ticketDepsExpanded = _planHasTicketDeps(nextPlan);
      _mode = _leadsWithSummary(nextPlan)
          ? _PlanDetailMode.blueprint
          : _PlanDetailMode.execute;
    } else if (oldPlan.status != nextPlan.status &&
        _leadsWithSummary(nextPlan)) {
      _mode = _PlanDetailMode.blueprint;
    }
    _syncTicketDepsArchiveView();
  }

  @override
  void dispose() {
    _hooksScrollFollowupTimer?.cancel();
    _boardCubit?.setArchiveViewActive(false, owner: _archiveViewOwner);
    _blueprintScrollController.dispose();
    super.dispose();
  }

  void _cancelPendingHooksScroll() {
    _hooksScrollRequestId++;
    _hooksScrollFollowupTimer?.cancel();
    _hooksScrollFollowupTimer = null;
  }

  void _openAndScrollToHooks() {
    final wasExpandingInPlace =
        _mode == _PlanDetailMode.blueprint && !_hooksExpanded;
    _cancelPendingHooksScroll();
    final requestId = _hooksScrollRequestId;
    setState(() {
      _mode = _PlanDetailMode.blueprint;
      _hooksExpanded = true;
    });
    _syncTicketDepsArchiveView();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _hooksScrollRequestId != requestId) return;
      unawaited(
        _scrollToHooksSection(
          requestId: requestId,
          wasExpandingInPlace: wasExpandingInPlace,
        ),
      );
    });
  }

  Future<void> _scrollToHooksSection({
    required int requestId,
    required bool wasExpandingInPlace,
  }) async {
    bool isStale() =>
        !mounted ||
        _hooksScrollRequestId != requestId ||
        _mode != _PlanDetailMode.blueprint ||
        !_hooksExpanded;

    if (isStale()) return;

    // When the Markdown body is long, PlanHooksPanel can sit below the lazy
    // ListView cache extent and have no BuildContext yet. Scroll toward the
    // bottom in bounded steps until the hooks section is built.
    const maxRevealAttempts = 8;
    for (
      var attempt = 0;
      attempt < maxRevealAttempts && _hooksSectionKey.currentContext == null;
      attempt++
    ) {
      if (isStale() || !_blueprintScrollController.hasClients) return;
      final position = _blueprintScrollController.position;
      final target = position.maxScrollExtent;
      if ((target - position.pixels).abs() < 1.0) {
        break;
      }
      await _blueprintScrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
      if (isStale()) return;
    }

    final hooksContext = _hooksSectionKey.currentContext;
    if (hooksContext == null || !hooksContext.mounted) {
      if (!isStale() && _blueprintScrollController.hasClients) {
        await _blueprintScrollController.animateTo(
          _blueprintScrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
      return;
    }

    await Scrollable.ensureVisible(
      hooksContext,
      alignment: 0.0,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
    if (isStale()) return;

    // If the hooks disclosure was expanding in-place in Blueprint mode, its
    // AnimatedDisclosure height animates over defaultDuration. Re-align once
    // expansion finishes so PlanHooksPanel is brought cleanly into view.
    if (wasExpandingInPlace) {
      _hooksScrollFollowupTimer?.cancel();
      _hooksScrollFollowupTimer = Timer(AnimatedDisclosure.defaultDuration, () {
        _hooksScrollFollowupTimer = null;
        if (isStale()) return;
        final settledContext = _hooksSectionKey.currentContext;
        if (settledContext == null || !settledContext.mounted) return;
        unawaited(
          Scrollable.ensureVisible(
            settledContext,
            alignment: 0.0,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
          ),
        );
      });
    }
  }

  void _openHooksSettings(BuildContext context) {
    context.read<ShellLayoutCubit?>()?.openSettings(NavSection.hooks);
  }

  Future<void> _startSingleBacklogTicket(
    BuildContext context,
    TicketSummary ticket,
  ) async {
    final connBloc = context.read<ConnectionBloc>();
    final boardCubit = context.read<TicketBoardCubit>();
    final plansBloc = context.read<PlansBloc>();
    final toast = ActionToastScope.maybeOf(context);
    if (!connBloc.state.isConnected) return;
    try {
      await boardCubit.startBacklogTicket(ticket.id);
      plansBloc.add(PlanSelected(widget.data.detail.id));
      toast?.showInfo('已启动任务「${ticket.displayTitle}」');
    } catch (e) {
      toast?.showError(formatHubError(e, fallbackPrefix: '启动任务失败'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final sa = context.saTokens;
    final plan = widget.data.detail;
    final hooksSupported = widget.gov.hooksSupported;
    final needsAttentionTickets = plan.tasks
        .where((t) => t.phase.needsPerson)
        .toList();
    final planIdStr = '${plan.id}';
    final watchCount =
        widget.gov.watches
            .where(
              (w) =>
                  w.ownerKind == 'plan' &&
                  w.ownerId == planIdStr &&
                  w.status == 'active',
            )
            .length +
        widget.gov.wakeups
            .where(
              (w) =>
                  w.ownerKind == 'plan' &&
                  w.ownerId == planIdStr &&
                  w.status == 'pending',
            )
            .length;

    // Collect compact inline role chips for the sub-header bar.
    final inlineRoles = <String>[];
    final orch = plan.orchestratorRole?.trim();
    if (orch != null && orch.isNotEmpty) {
      inlineRoles.add(orch);
    }
    for (final r in plan.roleDetails) {
      if (!inlineRoles.contains(r.role)) {
        inlineRoles.add(r.role);
      }
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final subbarPadH = availableWidth < 500.0 ? 16.0 : 24.0;
        final visibleInlineRoles = availableWidth >= 680.0
            ? inlineRoles.take(2).toList()
            : const <String>[];
        final overflowRoleCount =
            inlineRoles.length - visibleInlineRoles.length;

        return Material(
          type: MaterialType.transparency,
          child: Container(
            key: Key('plans.detail.${plan.slug}'),
            color: sa.surface,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 46px sub-header (.pchat-subbar): two-mode toggle (`执行` / `蓝图`)
                // + unified 26px capsule pills (@role, 钩子, 详情).
                Container(
                  constraints: const BoxConstraints(minHeight: 46),
                  padding: EdgeInsets.symmetric(
                    horizontal: subbarPadH,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: sa.surface,
                    border: Border(
                      bottom: BorderSide(color: sa.outlineVariant),
                    ),
                  ),
                  child: Row(
                    children: [
                      SegmentedPillControl<_PlanDetailMode>(
                        selected: _mode,
                        onSelected: (nextMode) {
                          if (nextMode != _PlanDetailMode.blueprint) {
                            _cancelPendingHooksScroll();
                          }
                          setState(() => _mode = nextMode);
                          _syncTicketDepsArchiveView();
                          if (nextMode == _PlanDetailMode.execute) {
                            context.read<PlansBloc>().add(
                              PlanConversationRequested(plan.id),
                            );
                            context.read<PlansBloc>().add(
                              PlanActivityRequested(plan.id),
                            );
                          }
                        },
                        items: const [
                          SegmentedPillItem<_PlanDetailMode>(
                            value: _PlanDetailMode.execute,
                            label: '执行',
                            key: Key('plans.detail.mode.execute'),
                          ),
                          SegmentedPillItem<_PlanDetailMode>(
                            value: _PlanDetailMode.blueprint,
                            label: '蓝图',
                            key: Key('plans.detail.mode.blueprint'),
                          ),
                        ],
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          reverse: true,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final roleName in visibleInlineRoles) ...[
                                Container(
                                  height: 26,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                  ),
                                  decoration: BoxDecoration(
                                    color: sa.surfaceContainerLow,
                                    borderRadius: BorderRadius.circular(
                                      SaTokens.radiusFull,
                                    ),
                                    border: Border.all(
                                      color: sa.outlineVariant,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      RoleAvatar(
                                        roleName: roleName,
                                        avatar: widget.gov.avatarForRole(
                                          roleName,
                                        ),
                                        size: 16,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        '@$roleName',
                                        style: buildMonoTextStyle(
                                          base: theme.typography.body.xs,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w500,
                                          color: sa.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 6),
                              ],
                              if (overflowRoleCount > 0 &&
                                  visibleInlineRoles.isNotEmpty) ...[
                                Text(
                                  '+$overflowRoleCount',
                                  style: theme.typography.body.xs.copyWith(
                                    fontSize: 11.5,
                                    color: sa.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(width: 6),
                              ],
                              AppTooltip(
                                message: '查看计划生效$hookTabLabel与目标工作区',
                                child: FocusableInteractiveControl(
                                  key: const Key('plans.detail.hooksLink'),
                                  borderRadius: BorderRadius.circular(
                                    SaTokens.radiusFull,
                                  ),
                                  onTap: _openAndScrollToHooks,
                                  builder: (_, hovered, _) {
                                    final active =
                                        _mode == _PlanDetailMode.blueprint &&
                                        _hooksExpanded;
                                    final fg = !hooksSupported
                                        ? tokens.statusWarning
                                        : (active || hovered
                                              ? sa.onSurface
                                              : sa.onSurfaceVariant);
                                    return MinTargetBox(
                                      child: SaAnimatedSurface(
                                        baseColor: sa.surface,
                                        color: active || hovered
                                            ? sa.surfaceContainer
                                            : sa.surfaceContainerLow,
                                        borderColor: sa.outlineVariant,
                                        borderRadius: BorderRadius.circular(
                                          SaTokens.radiusFull,
                                        ),
                                        height: 26,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 9,
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              LucideIcons.webhook,
                                              size: 13,
                                              color: fg,
                                            ),
                                            const SizedBox(width: 5),
                                            Text(
                                              !hooksSupported
                                                  ? '$hookTabLabel · 不支持'
                                                  : (plan.hooks.isNotEmpty
                                                        ? '$hookTabLabel (${plan.hooks.length})'
                                                        : hookTabLabel),
                                              style: theme.typography.body.xs
                                                  .copyWith(
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w500,
                                                    color: fg,
                                                  ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                              const SizedBox(width: 6),
                              AppTooltip(
                                message: _metaExpanded ? '收起计划元信息' : '展开计划元信息',
                                child: FocusableInteractiveControl(
                                  key: const Key('plans.detail.metaToggle'),
                                  borderRadius: BorderRadius.circular(
                                    SaTokens.radiusFull,
                                  ),
                                  expanded: _metaExpanded,
                                  onTap: () => setState(
                                    () => _metaExpanded = !_metaExpanded,
                                  ),
                                  builder: (_, hovered, _) {
                                    final fg = _metaExpanded || hovered
                                        ? sa.onSurface
                                        : sa.onSurfaceVariant;
                                    return MinTargetBox(
                                      child: SaAnimatedSurface(
                                        baseColor: sa.surface,
                                        color: _metaExpanded || hovered
                                            ? sa.surfaceContainer
                                            : sa.surfaceContainerLow,
                                        borderColor: sa.outlineVariant,
                                        borderRadius: BorderRadius.circular(
                                          SaTokens.radiusFull,
                                        ),
                                        height: 26,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 9,
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                              watchCount > 0
                                                  ? '详情 · 监听 $watchCount'
                                                  : '详情',
                                              style: theme.typography.body.xs
                                                  .copyWith(
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w500,
                                                    color: fg,
                                                  ),
                                            ),
                                            const SizedBox(width: 4),
                                            AnimatedDisclosureChevron(
                                              expanded: _metaExpanded,
                                              size: 12,
                                              color: fg,
                                            ),
                                          ],
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                // Compact expandable metadata strip (roles, watches, source ticket)
                AnimatedDisclosure(
                  expanded: _metaExpanded,
                  builder: (_) =>
                      PlanMetadataStrip(plan: plan, gov: widget.gov),
                ),
                // Unified two-mode body
                Expanded(
                  child: switch (_mode) {
                    _PlanDetailMode.execute => _buildExecuteMode(context, plan),
                    _PlanDetailMode.blueprint => _buildBlueprintMode(
                      context,
                      plan,
                      needsAttentionTickets,
                    ),
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildExecuteMode(BuildContext context, PlanDetailView plan) {
    final mutating = widget.data.mutating;
    return PlanConversationTab(
      plan: plan,
      gov: widget.gov,
      items: widget.data.conversation,
      activities: widget.data.activities,
      loading: widget.data.loadingConversation,
      sending: widget.data.sendingMessage,
      onApproveReapproval: mutating
          ? null
          : () => context.read<PlansBloc>().add(
              PlanExecuted(plan.id, mode: 'auto'),
            ),
    );
  }

  static Widget _blueprintCenter(Widget child) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 860),
      child: SizedBox(width: double.infinity, child: child),
    ),
  );

  List<Widget> _buildPlanTicketDepsSection(
    BuildContext context,
    PlanDetailView plan,
  ) {
    final planTickets = widget.board.tickets
        .where((t) => t.planId == plan.id)
        .toList();
    if (planTickets.isEmpty) return const [];
    final theme = context.theme;
    final sa = context.saTokens;
    final showTokens = context.select<ShellLayoutCubit?, bool>(
      (c) => c?.state.boardShowTokens ?? false,
    );
    return [
      const SizedBox(height: 16),
      _blueprintCenter(
        Column(
          key: const Key('plans.detail.ticketDeps'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            FocusableInteractiveControl(
              key: const Key('plans.detail.ticketDeps.toggle'),
              borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
              expanded: _ticketDepsExpanded,
              onTap: () {
                setState(() => _ticketDepsExpanded = !_ticketDepsExpanded);
                _syncTicketDepsArchiveView();
              },
              builder: (_, hovered, _) => SaAnimatedSurface(
                baseColor: sa.surface,
                color: hovered ? sa.surfaceContainer : sa.surfaceContainerLow,
                borderColor: sa.outlineVariant,
                borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                child: Row(
                  children: [
                    AnimatedDisclosureChevron(
                      expanded: _ticketDepsExpanded,
                      size: 14,
                      color: sa.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Icon(
                      LucideIcons.gitFork,
                      size: 13,
                      color: sa.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '工单依赖拓扑 (${planTickets.length})',
                        style: theme.typography.body.xs.copyWith(
                          fontWeight: FontWeight.w600,
                          color: sa.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            AnimatedDisclosure(
              expanded: _ticketDepsExpanded,
              builder: (_) => Container(
                height: 360,
                margin: const EdgeInsets.only(top: 8),
                decoration: BoxDecoration(
                  color: sa.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(SaTokens.radiusMd),
                ),
                foregroundDecoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(SaTokens.radiusMd),
                  border: Border.all(color: sa.outlineVariant),
                ),
                clipBehavior: Clip.antiAlias,
                child: BoardDependencyPlanView(
                  tickets: planTickets,
                  allTickets: widget.board.tickets,
                  showTokens: showTokens,
                  onOpenTicket: (t) => openTicketInRightPanel(context, t.id),
                  onStartBacklog: (t) =>
                      context.read<TicketBoardCubit>().startBacklogTicket(t.id),
                ),
              ),
            ),
          ],
        ),
      ),
    ];
  }

  Widget _buildBlueprintMode(
    BuildContext context,
    PlanDetailView plan,
    List<TicketSummary> needsAttentionTickets,
  ) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final sa = context.saTokens;
    final hooksSupported = widget.gov.hooksSupported;
    final hasSummary = _hasCompletionSummary(plan);
    final padH = MediaQuery.sizeOf(context).width < 500 ? 16.0 : 24.0;

    return ListView(
      key: const Key('plans.detail.blueprintView'),
      controller: _blueprintScrollController,
      padding: EdgeInsets.fromLTRB(padH, 24, padH, 32),
      children: [
        if (hasSummary) ...[
          _blueprintCenter(_buildSummarySection(context, plan)),
          const SizedBox(height: 24),
          _blueprintCenter(
            Divider(height: 1, thickness: 1, color: sa.outlineVariant),
          ),
          const SizedBox(height: 20),
        ],
        if (needsAttentionTickets.isNotEmpty)
          _blueprintCenter(
            _buildNeedsAttentionBanner(context, needsAttentionTickets),
          ),
        // Plan summary & spec overview (rendered directly on sa.surface like .md-prose)
        _blueprintCenter(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (plan.summary.isNotEmpty) ...[
                Text(
                  plan.summary,
                  style: theme.typography.body.sm.copyWith(
                    fontSize: 13.5,
                    height: 1.55,
                    color: sa.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 14),
              ],
              if (plan.bodyMarkdown.trim().isNotEmpty)
                MarkdownMessageBody(data: plan.bodyMarkdown)
              else
                Text(
                  '暂无计划正文，点击右上角「更多操作 → 编辑」或通过 `/plan` 补充方案内容。',
                  style: theme.typography.body.sm.copyWith(
                    color: sa.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        _blueprintCenter(
          Divider(height: 1, thickness: 1, color: sa.outlineVariant),
        ),
        const SizedBox(height: 20),
        // Canonical interactive step dependency graph
        _blueprintCenter(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    '步骤依赖拓扑',
                    style: theme.typography.body.sm.copyWith(
                      fontWeight: FontWeight.w600,
                      color: sa.onSurface,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '(${plan.steps.length})',
                    style: theme.typography.body.xs.copyWith(
                      color: sa.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                height: plan.steps.isEmpty ? 120 : 480,
                decoration: BoxDecoration(
                  color: sa.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(SaTokens.radiusMd),
                ),
                foregroundDecoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(SaTokens.radiusMd),
                  border: Border.all(color: sa.outlineVariant),
                ),
                clipBehavior: Clip.antiAlias,
                child: _buildStepsTab(context, plan),
              ),
            ],
          ),
        ),
        ..._buildPlanTicketDepsSection(context, plan),
        const SizedBox(height: 16),
        _blueprintCenter(
          Column(
            key: _hooksSectionKey,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              FocusableInteractiveControl(
                key: const Key('plans.detail.blueprint.hooksToggle'),
                borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                expanded: _hooksExpanded,
                onTap: () => setState(() => _hooksExpanded = !_hooksExpanded),
                builder: (_, hovered, _) => SaAnimatedSurface(
                  baseColor: sa.surface,
                  color: hovered ? sa.surfaceContainer : sa.surfaceContainerLow,
                  borderColor: sa.outlineVariant,
                  borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  child: Row(
                    children: [
                      AnimatedDisclosureChevron(
                        expanded: _hooksExpanded,
                        size: 14,
                        color: sa.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        LucideIcons.webhook,
                        size: 13,
                        color: hooksSupported
                            ? sa.onSurfaceVariant
                            : tokens.statusWarning,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          hooksSupported
                              ? '$hookTabLabel与目标工作区 (${plan.hooks.length}${plan.hookRuns.isNotEmpty ? ' · 运行记录 ${plan.hookRuns.length}' : ''})'
                              : '$hookTabLabel与目标工作区（当前 Hub 不支持）',
                          style: theme.typography.body.xs.copyWith(
                            fontWeight: FontWeight.w600,
                            color: sa.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              AnimatedDisclosure(
                expanded: _hooksExpanded,
                builder: (_) => Container(
                  margin: const EdgeInsets.only(top: 8),
                  decoration: BoxDecoration(
                    color: sa.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                    border: Border.all(color: sa.outlineVariant),
                  ),
                  child: PlanHooksPanel(
                    plan: plan,
                    embedded: true,
                    hooksSupported: hooksSupported,
                    onRetryHooksCheck: () => context.read<GovernanceBloc>().add(
                      const GovernanceHooksReloadRequested(),
                    ),
                    onOpenHooksSettings: () => _openHooksSettings(context),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (plan.timeline.isNotEmpty) ...[
          const SizedBox(height: 16),
          _blueprintCenter(
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                FocusableInteractiveControl(
                  key: const Key('plans.detail.blueprint.timelineToggle'),
                  borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                  expanded: _timelineExpanded,
                  onTap: () =>
                      setState(() => _timelineExpanded = !_timelineExpanded),
                  builder: (_, hovered, _) => SaAnimatedSurface(
                    baseColor: sa.surface,
                    color: hovered
                        ? sa.surfaceContainer
                        : sa.surfaceContainerLow,
                    borderColor: sa.outlineVariant,
                    borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    child: Row(
                      children: [
                        AnimatedDisclosureChevron(
                          expanded: _timelineExpanded,
                          size: 14,
                          color: sa.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '执行时间线 (${plan.timeline.length})',
                            style: theme.typography.body.xs.copyWith(
                              fontWeight: FontWeight.w600,
                              color: sa.onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                AnimatedDisclosure(
                  expanded: _timelineExpanded,
                  builder: (_) => Container(
                    margin: const EdgeInsets.only(top: 8),
                    height: 280,
                    decoration: BoxDecoration(
                      color: sa.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(
                        SaTokens.radiusDefault,
                      ),
                      border: Border.all(color: sa.outlineVariant),
                    ),
                    child: PlanTimelineView(
                      timeline: plan.timeline,
                      steps: plan.steps,
                      tasks: plan.tasks,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildNeedsAttentionBanner(
    BuildContext context,
    List<TicketSummary> needsAttentionTickets,
  ) {
    final theme = context.theme;
    final sa = context.saTokens;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: sa.calloutErrorWash,
        borderRadius: BorderRadius.circular(SaTokens.radiusXs),
        border: Border(left: BorderSide(color: sa.error, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '有 ${needsAttentionTickets.length} 个关联任务等待人工介入',
            style: theme.typography.body.sm.copyWith(
              fontWeight: FontWeight.w600,
              color: sa.error,
            ),
          ),
          const SizedBox(height: 6),
          for (final t in needsAttentionTickets)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: FocusableInteractiveControl(
                onTap: () => openTicketInRightPanel(context, t.id),
                borderRadius: BorderRadius.circular(SaTokens.radiusXs),
                builder: (context, hovered, _) => DecoratedBox(
                  decoration: BoxDecoration(
                    color: hovered ? sa.hoverOverlay : Colors.transparent,
                    borderRadius: BorderRadius.circular(SaTokens.radiusXs),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 6,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '• ${t.displayTitle} (${t.displayPhaseLabel})',
                            style: theme.typography.body.xs.copyWith(
                              color: sa.onSurface,
                            ),
                          ),
                        ),
                        Icon(
                          LucideIcons.chevronRight,
                          size: 14,
                          color: sa.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  static String _formatDurationMs(int ms) {
    final totalSeconds = (ms / 1000).round().clamp(0, 1 << 30);
    if (totalSeconds < 60) return '${totalSeconds}s';
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    if (hours > 0) {
      return '${hours}h ${minutes.toString().padLeft(2, '0')}m';
    }
    return '${minutes}m ${seconds.toString().padLeft(2, '0')}s';
  }

  static String _fallbackCompletionSummary(PlanDetailView plan) {
    final buf = StringBuffer()
      ..writeln('# 结项总结 · ${plan.title}')
      ..writeln()
      ..writeln('> 计划 `@plan:${plan.slug}` 已全部执行完毕。');
    if (plan.summary.trim().isNotEmpty) {
      buf
        ..writeln()
        ..writeln(plan.summary.trim());
    }
    if (plan.steps.isNotEmpty) {
      buf
        ..writeln()
        ..writeln('## 步骤完成明细')
        ..writeln();
      for (var i = 0; i < plan.steps.length; i++) {
        final s = plan.steps[i];
        buf.writeln(
          '- **${i + 1}. `${s.stepKey}` — ${s.title}**${s.role != null ? ' (`@${s.role}`)' : ''}',
        );
      }
    }
    return buf.toString().trim();
  }

  Widget _buildSummarySection(BuildContext context, PlanDetailView plan) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final sa = context.saTokens;
    final isPendingAcceptance = plan.status == PlanStatus.pendingAcceptance;
    final toneColors = statusToneColors(
      isPendingAcceptance ? StatusTone.warning : StatusTone.success,
      tokens,
    );
    final bannerAccent = isPendingAcceptance ? sa.tertiary : toneColors.color;
    final bannerText = isPendingAcceptance ? sa.tertiary : toneColors.text;
    final bannerSurface = isPendingAcceptance
        ? sa.calloutTertiaryWash
        : sa.calloutSecondaryWash;
    final summaryMarkdown = (plan.completionSummary?.trim().isNotEmpty ?? false)
        ? plan.completionSummary!.trim()
        : _fallbackCompletionSummary(plan);
    final mutating = widget.data.mutating;
    final insightsState = context.watch<InsightsBloc?>()?.state;
    final planPromotions = insightsState == null
        ? const <MemoryEntryView>[]
        : insightsState.memories
              .where(
                (m) =>
                    m.scopeKind == 'plan' &&
                    m.scopeId == '${plan.id}' &&
                    m.hasPendingPromotion,
              )
              .toList();
    final isAdmin =
        (context.watch<ConnectionBloc?>()?.state.user?.admin) ?? false;

    return Column(
      key: const Key('plans.detail.summaryView'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: bannerSurface,
            borderRadius: BorderRadius.circular(SaTokens.radiusXs),
            border: Border(left: BorderSide(color: bannerAccent, width: 3)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(
                    isPendingAcceptance
                        ? LucideIcons.circleDashedCheck
                        : LucideIcons.circleCheck,
                    color: bannerAccent,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isPendingAcceptance
                              ? '全部步骤已执行完毕，等待验收'
                              : plan.status == PlanStatus.archived
                              ? '计划已完成并归档'
                              : '计划已验收完成',
                          style: theme.typography.body.sm.copyWith(
                            fontWeight: FontWeight.w700,
                            color: bannerText,
                          ),
                        ),
                        if (isPendingAcceptance) ...[
                          const SizedBox(height: 2),
                          Text(
                            '如需调整，直接在「对话」中向$planSessionLabel说明。',
                            style: theme.typography.body.xs.copyWith(
                              color: tokens.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (isPendingAcceptance)
                        SaButton.custom(
                          key: const Key('plans.detail.summaryAccept'),
                          variant: SaButtonVariant.primary,
                          size: SaButtonSize.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPressed: mutating
                              ? null
                              : () => confirmAndAcceptPlan(context, plan),
                          child: const Text('验收通过'),
                        ),
                      SaButton.custom(
                        key: const Key('plans.detail.copySummary'),
                        variant: SaButtonVariant.outline,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: () {
                          Clipboard.setData(
                            ClipboardData(text: summaryMarkdown),
                          );
                          ActionToastScope.maybeOf(context)
                              ?.showInfo('已复制结项总结');
                        },
                        child: const Text('复制总结'),
                      ),
                      if (plan.status == PlanStatus.completed)
                        SaButton.custom(
                          key: const Key('plans.detail.summaryArchive'),
                          variant: SaButtonVariant.secondary,
                          size: SaButtonSize.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPressed: mutating
                              ? null
                              : () => context.read<PlansBloc>().add(
                                  PlanArchived(plan.id),
                                ),
                          child: const Text('归档'),
                        ),
                    ],
                  ),
                ],
              ),
              if (plan.durationMs != null || plan.completedAt != null) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (plan.durationMs != null)
                      _summaryMetricChip(
                        context,
                        '耗时 ${_formatDurationMs(plan.durationMs!)}',
                      ),
                    if (plan.completedAt != null)
                      _summaryMetricChip(
                        context,
                        '完成于 ${formatTimestampShort(plan.completedAt!)}',
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        MarkdownMessageBody(data: summaryMarkdown),
        // Option 1: memory promotion suggestions live below the completion
        // summary so they scroll with the document instead of inflating chrome.
        if (planPromotions.isNotEmpty) ...[
          const SizedBox(height: 16),
          Container(
            key: Key('plans.detail.memoryPromotions.${plan.id}'),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: sa.surfaceContainerLow,
              borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
              border: Border.all(color: sa.outlineVariant),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(
                      LucideIcons.brain,
                      size: 13,
                      color: theme.colors.primary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '可提炼为长期记忆 (${planPromotions.length})',
                      style: theme.typography.body.xs.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ],
                ),
                for (final (idx, m) in planPromotions.indexed) ...[
                  () {
                    final prop = m.promotionProposal!;
                    return Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Icon(
                              LucideIcons.arrowUpRight,
                              size: 12,
                              color: tokens.textTertiary,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        prop.key,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: buildMonoTextStyle(
                                          base: theme.typography.body.xs,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                          color: tokens.textPrimary,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(
                                        '→ ${prop.targetScopeTag}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.typography.body.xs
                                            .copyWith(
                                              fontSize: 11,
                                              color: tokens.textTertiary,
                                            ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  prop.reason != null
                                      ? '${prop.abstractText} · ${prop.reason}'
                                      : prop.abstractText,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.typography.body.xs.copyWith(
                                    color: tokens.textSecondary,
                                    height: 1.45,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (isAdmin) ...[
                            const SizedBox(width: 10),
                            AppIconButton(
                              key: Key('plans.detail.dismissPromotion.${m.id}'),
                              semanticLabel: '忽略这条提炼建议',
                              variant: SaButtonVariant.ghost,
                              size: SaButtonSize.xs,
                              onPress: () => context.read<InsightsBloc>().add(
                                InsightsMemoryPromotionDismissed(m.id),
                              ),
                              child: Icon(
                                LucideIcons.x,
                                size: 13,
                                color: tokens.textTertiary,
                              ),
                            ),
                            const SizedBox(width: 6),
                            SaButton.custom(
                              key: Key('plans.detail.promoteMemory.${m.id}'),
                              size: SaButtonSize.xs,
                              mainAxisSize: MainAxisSize.min,
                              onPressed: () => context.read<InsightsBloc>().add(
                                InsightsMemoryPromoted(id: m.id),
                              ),
                              child: const Text('提炼'),
                            ),
                          ],
                        ],
                      ),
                    );
                  }(),
                  if (idx < planPromotions.length - 1)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Divider(
                        height: 1,
                        thickness: 1,
                        color: tokens.hairline,
                      ),
                    ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _summaryMetricChip(BuildContext context, String text) {
    final theme = context.theme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: theme.colors.secondary,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      ),
      child: Text(
        text,
        style: theme.typography.body.xs.copyWith(
          color: theme.colors.foreground,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  PlanStepView? _findSelectedStep(List<PlanStepView> orderedSteps) {
    final targetKey = _selectedStepKey;
    if (targetKey == null) return null;
    for (final s in orderedSteps) {
      if (s.stepKey == targetKey) return s;
    }
    return null;
  }

  TicketSummary? _findStepTicket(PlanDetailView plan, PlanStepView step) {
    final tid = step.ticketId?.trim();
    if (tid == null || tid.isEmpty) return null;
    for (final t in plan.tasks) {
      if (t.id == tid) return t;
    }
    return widget.board.byId(tid);
  }

  SaBadgeVariant _stepPhaseBadgeVariant(TicketPhase? phase) {
    if (phase == null) return SaBadgeVariant.outline;
    if (phase.needsPerson) return SaBadgeVariant.error;
    if (phase.isWorking) return SaBadgeVariant.primary;
    if (phase.isEnded || phase.isArchived) return SaBadgeVariant.neutral;
    return SaBadgeVariant.outline;
  }

  Widget _buildStepJumpChip(
    BuildContext context,
    PlanStepView target, {
    required bool isUpstream,
  }) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return FocusableInteractiveControl(
      key: Key(
        'plans.detail.stepDetail.${isUpstream ? 'dep' : 'downstream'}.${target.stepKey}',
      ),
      onTap: () => setState(() => _selectedStepKey = target.stepKey),
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      builder: (context, hovered, _) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: hovered ? tokens.active : tokens.hover,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          border: Border.all(
            color: hovered ? tokens.borderFocus : tokens.borderSubtle,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isUpstream
                  ? LucideIcons.cornerUpLeft
                  : LucideIcons.cornerDownRight,
              size: 11,
              color: tokens.textTertiary,
            ),
            const SizedBox(width: 5),
            Text(
              target.stepKey,
              style: theme.typography.body.xs.copyWith(
                fontWeight: FontWeight.w700,
                color: tokens.textPrimary,
              ),
            ),
            const SizedBox(width: 5),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 200),
              child: Text(
                target.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.typography.body.xs.copyWith(
                  color: tokens.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStepsTab(BuildContext context, PlanDetailView plan) {
    final theme = context.theme;
    if (plan.steps.isEmpty) {
      return Center(
        child: Text(
          '暂无拆解步骤。',
          style: theme.typography.body.sm.copyWith(
            color: theme.colors.mutedForeground,
          ),
        ),
      );
    }

    final orderedSteps = List<PlanStepView>.from(plan.steps)
      ..sort((a, b) => a.order.compareTo(b.order));
    final byKey = {for (final s in orderedSteps) s.stepKey: s};
    final selected = _findSelectedStep(orderedSteps);

    return LayoutBuilder(
      builder: (ctx, constraints) {
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 1000.0;
        final drawerWidth = (maxWidth * 0.44)
            .clamp(340.0, 480.0)
            .clamp(240.0, math.max(240.0, maxWidth - 48))
            .toDouble();

        Widget? floatingSheet;
        if (selected != null) {
          final selectedIdx = orderedSteps.indexWhere(
            (s) => s.stepKey == selected.stepKey,
          );
          final upstreamSteps = [
            for (final depKey in selected.dependsOn)
              if (byKey[depKey] != null) byKey[depKey]!,
          ];
          final downstreamSteps = [
            for (final s in orderedSteps)
              if (s.stepKey != selected.stepKey &&
                  s.dependsOn.contains(selected.stepKey))
                s,
          ];
          final boundTicket = _findStepTicket(plan, selected);
          final effectivePhase = boundTicket?.phase ?? selected.ticketPhase;
          final tid = selected.ticketId?.trim();
          final stepCoreArtifacts = (tid == null || tid.isEmpty)
              ? const <DeliverableView>[]
              : plan.artifacts.where((a) => a.ticketId == tid).toList();
          final stepProcessReports = (tid == null || tid.isEmpty)
              ? const <DeliverableView>[]
              : plan.stepReports.where((a) => a.ticketId == tid).toList();
          final stepTimeline = plan.timeline
              .where(
                (e) =>
                    (tid != null && tid.isNotEmpty && e.ticketId == tid) ||
                    e.data['stepKey']?.toString().trim() == selected.stepKey,
              )
              .toList()
              .reversed
              .toList();

          floatingSheet = _buildStepDetailSheet(
            context,
            plan: plan,
            selected: selected,
            selectedIdx: selectedIdx,
            orderedSteps: orderedSteps,
            upstreamSteps: upstreamSteps,
            downstreamSteps: downstreamSteps,
            boundTicket: boundTicket,
            effectivePhase: effectivePhase,
            stepCoreArtifacts: stepCoreArtifacts,
            stepProcessReports: stepProcessReports,
            stepTimeline: stepTimeline,
          );
        }

        return ModalOverlayShell(
          active: selected != null,
          debugLabel: 'plans.stepDetailSheet',
          blockBackground: false,
          showScrim: false,
          onDismiss: () => setState(() => _selectedStepKey = null),
          overlayBuilder: (context, wrapFocusTrap) => Positioned(
            top: 64,
            right: 26,
            bottom: 26,
            width: drawerWidth,
            child: wrapFocusTrap(floatingSheet!),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: PlanStepsGraphView(
              steps: orderedSteps,
              selectedStepKey: selected?.stepKey,
              fillAvailableSpace: true,
              onTapBackground: selected != null
                  ? () => setState(() => _selectedStepKey = null)
                  : null,
              onSelectStep: (key) => setState(
                () => _selectedStepKey = _selectedStepKey == key ? null : key,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildStepDetailSheet(
    BuildContext context, {
    required PlanDetailView plan,
    required PlanStepView selected,
    required int selectedIdx,
    required List<PlanStepView> orderedSteps,
    required List<PlanStepView> upstreamSteps,
    required List<PlanStepView> downstreamSteps,
    required TicketSummary? boundTicket,
    required TicketPhase? effectivePhase,
    required List<DeliverableView> stepCoreArtifacts,
    required List<DeliverableView> stepProcessReports,
    required List<PlanTimelineEntry> stepTimeline,
  }) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final totalArtifactsCount =
        stepCoreArtifacts.length + stepProcessReports.length;
    final doneUpstreamCount = upstreamSteps.where((dep) {
      final depPhase = _findStepTicket(plan, dep)?.phase ?? dep.ticketPhase;
      return depPhase != null && (depPhase.isEnded || depPhase.isArchived);
    }).length;
    final formattedDescription = formatStepDescriptionMarkdown(
      selected.description,
    );

    void openArtifactFile(DeliverableView d, String filePath) {
      openArtifactFileInDock(context, d, filePath, project: plan.project);
    }

    return Material(
      type: MaterialType.transparency,
      child: Container(
        key: const Key('plans.detail.stepDetail'),
        decoration: BoxDecoration(
          color: isDark ? tokens.card : tokens.elevated,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
          boxShadow: tokens.popoverShadow,
        ),
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
          border: Border.all(color: tokens.borderSubtle),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
          child: Column(
            key: Key('plans.detail.stepDetail.${selected.stepKey}'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Pinned sheet header
              Container(
                padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: tokens.hairline)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colors.secondary,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusXs,
                            ),
                          ),
                          child: Text(
                            selected.stepKey,
                            style: theme.typography.body.xs.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (selected.role != null &&
                            selected.role!.trim().isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Flexible(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: tokens.hover,
                                borderRadius: BorderRadius.circular(
                                  AppVisualTokens.radiusXs,
                                ),
                              ),
                              child: Text(
                                '@${selected.role}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.typography.body.xs.copyWith(
                                  color: tokens.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(width: 6),
                        SaBadge.custom(
                          variant: _stepPhaseBadgeVariant(effectivePhase),
                          child: Text(
                            boundTicket?.displayPhaseLabel ??
                                effectivePhase?.label ??
                                '未启动',
                          ),
                        ),
                        const Spacer(),
                        if (orderedSteps.length > 1) ...[
                          AppIconButton(
                            key: const Key('plans.detail.stepDetail.prev'),
                            semanticLabel: '上一步骤',
                            variant: SaButtonVariant.ghost,
                            size: SaButtonSize.xs,
                            onPress: selectedIdx > 0
                                ? () => setState(
                                    () => _selectedStepKey =
                                        orderedSteps[selectedIdx - 1].stepKey,
                                  )
                                : null,
                            child: const Icon(
                              LucideIcons.chevronLeft,
                              size: 14,
                            ),
                          ),
                          Text(
                            '${selectedIdx + 1}/${orderedSteps.length}',
                            style: theme.typography.body.xs.copyWith(
                              color: tokens.textTertiary,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          AppIconButton(
                            key: const Key('plans.detail.stepDetail.next'),
                            semanticLabel: '下一步骤',
                            variant: SaButtonVariant.ghost,
                            size: SaButtonSize.xs,
                            onPress:
                                selectedIdx >= 0 &&
                                    selectedIdx < orderedSteps.length - 1
                                ? () => setState(
                                    () => _selectedStepKey =
                                        orderedSteps[selectedIdx + 1].stepKey,
                                  )
                                : null,
                            child: const Icon(
                              LucideIcons.chevronRight,
                              size: 14,
                            ),
                          ),
                        ],
                        const SizedBox(width: 2),
                        AppIconButton(
                          key: const Key('plans.detail.stepDetail.close'),
                          semanticLabel: '关闭步骤详情',
                          variant: SaButtonVariant.ghost,
                          size: SaButtonSize.xs,
                          onPress: () =>
                              setState(() => _selectedStepKey = null),
                          child: const Icon(LucideIcons.x, size: 14),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      selected.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.body.md.copyWith(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
              // Scrollable step context body
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (boundTicket != null ||
                          (selected.ticketId != null &&
                              selected.ticketId!.isNotEmpty)) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.elevated,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusSm,
                            ),
                            border: Border.all(color: tokens.borderSubtle),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                LucideIcons.ticket,
                                size: 14,
                                color: tokens.textSecondary,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      boundTicket != null
                                          ? '${boundTicket.id} · ${boundTicket.displayTitle}'
                                          : '关联任务 ${selected.ticketId}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.typography.body.xs.copyWith(
                                        fontWeight: FontWeight.w600,
                                        color: tokens.textPrimary,
                                      ),
                                    ),
                                    if (boundTicket?.statusDetail
                                            ?.trim()
                                            .isNotEmpty ==
                                        true)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 2),
                                        child: Text(
                                          boundTicket!.statusDetail!.trim(),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.typography.body.xs
                                              .copyWith(
                                                color: tokens.textSecondary,
                                              ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              if (boundTicket != null) ...[
                                if (boundTicket.isBacklog) ...[
                                  const SizedBox(width: 8),
                                  SaButton.custom(
                                    key: Key(
                                      'plans.detail.stepDetail.startTicket.${boundTicket.id}',
                                    ),
                                    variant: SaButtonVariant.primary,
                                    size: SaButtonSize.xs,
                                    mainAxisSize: MainAxisSize.min,
                                    onPressed: () => _startSingleBacklogTicket(
                                      context,
                                      boundTicket,
                                    ),
                                    child: const Text('启动任务'),
                                  ),
                                ],
                                const SizedBox(width: 8),
                                SaButton.custom(
                                  key: Key(
                                    'plans.detail.stepDetail.openTicket.${boundTicket.id}',
                                  ),
                                  variant: SaButtonVariant.secondary,
                                  size: SaButtonSize.xs,
                                  mainAxisSize: MainAxisSize.min,
                                  onPressed: () => openTicketInRightPanel(
                                    context,
                                    boundTicket.id,
                                  ),
                                  child: const Text('查看任务详情'),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                        if (boundTicket != null)
                          Builder(
                            builder: (context) {
                              final liveSlice = context.select((
                                TicketBoardCubit? c,
                              ) {
                                final s = c?.state;
                                if (s == null) return null;
                                return (
                                  activities: s.activitiesFor(boundTicket.id),
                                  latest: s.latestActivityFor(boundTicket),
                                  count: s.activityCountFor(boundTicket),
                                );
                              });
                              final cached =
                                  (liveSlice != null &&
                                      liveSlice.activities.isNotEmpty)
                                  ? liveSlice.activities
                                  : widget.board.activitiesFor(boundTicket.id);
                              final widgetLatest = widget.board
                                  .latestActivityFor(boundTicket);
                              final liveLatest = liveSlice?.latest;
                              final effectiveLatest =
                                  liveLatest != null &&
                                      (widgetLatest == null ||
                                          liveLatest.id >= widgetLatest.id)
                                  ? liveLatest
                                  : widgetLatest;
                              final stepActivities = cached.isNotEmpty
                                  ? cached
                                  : (effectiveLatest != null
                                        ? [effectiveLatest]
                                        : const <TicketActivity>[]);
                              final isWorking =
                                  effectivePhase?.isWorking == true;
                              if (!isWorking && stepActivities.isEmpty) {
                                return const SizedBox.shrink();
                              }
                              final tail = stepActivities.length <= 3
                                  ? stepActivities
                                  : stepActivities.sublist(
                                      stepActivities.length - 3,
                                    );
                              final totalCount = math.max(
                                stepActivities.length,
                                math.max(
                                  liveSlice?.count ?? 0,
                                  widget.board.activityCountFor(boundTicket),
                                ),
                              );
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: Container(
                                  key: const Key(
                                    'plans.detail.stepDetail.liveActivity',
                                  ),
                                  width: double.infinity,
                                  padding: const EdgeInsets.fromLTRB(
                                    10,
                                    8,
                                    10,
                                    8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: tokens.softCard,
                                    borderRadius: BorderRadius.circular(
                                      AppVisualTokens.radiusSm,
                                    ),
                                    border: Border.all(color: tokens.hairline),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          StatusIcon(
                                            tone: isWorking
                                                ? StatusTone.live
                                                : StatusTone.muted,
                                            live: isWorking,
                                            size: 13,
                                            slotSize: 14,
                                          ),
                                          const SizedBox(width: 6),
                                          Text(
                                            isWorking
                                                ? executorLiveActivityTitle
                                                : '最近动态',
                                            style: theme.typography.body.xs
                                                .copyWith(
                                                  fontWeight: FontWeight.w600,
                                                  color: tokens.textSecondary,
                                                ),
                                          ),
                                          const Spacer(),
                                          if (totalCount > 0)
                                            Text(
                                              '$totalCount 条',
                                              style: theme.typography.body.xs
                                                  .copyWith(
                                                    fontSize: 11,
                                                    color: tokens.textTertiary,
                                                    fontFeatures: const [
                                                      FontFeature.tabularFigures(),
                                                    ],
                                                  ),
                                            ),
                                        ],
                                      ),
                                      const SizedBox(height: 6),
                                      if (tail.isEmpty)
                                        Text(
                                          executorStartingActivityHint,
                                          style: theme.typography.body.xs
                                              .copyWith(
                                                color: tokens.textTertiary,
                                              ),
                                        )
                                      else
                                        for (final (idx, act) in tail.indexed)
                                          Padding(
                                            padding: EdgeInsets.only(
                                              top: idx > 0 ? 4 : 0,
                                            ),
                                            child: Row(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.center,
                                              children: [
                                                Icon(
                                                  act.isThinking
                                                      ? LucideIcons.sparkles
                                                      : (act.isTool
                                                            ? activityToolVisual(
                                                                act.toolName,
                                                              ).icon
                                                            : LucideIcons.bot),
                                                  size: 11,
                                                  color:
                                                      act.meta?.isError == true
                                                      ? statusToneColors(
                                                          activityStatusTone(
                                                            act,
                                                            live: isWorking,
                                                          ),
                                                          tokens,
                                                        ).color
                                                      : tokens.textTertiary,
                                                ),
                                                const SizedBox(width: 6),
                                                Expanded(
                                                  child: Text(
                                                    formatActivityPreviewLine(
                                                      act,
                                                      ticketWorking: isWorking,
                                                    ),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: theme
                                                        .typography
                                                        .body
                                                        .xs
                                                        .copyWith(
                                                          fontSize: 11.5,
                                                          color: act.isThinking
                                                              ? tokens
                                                                    .textTertiary
                                                              : tokens
                                                                    .textSecondary,
                                                        ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                      ] else ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.softCard,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusSm,
                            ),
                            border: Border.all(color: tokens.hairline),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                LucideIcons.circleDashed,
                                size: 13.5,
                                color: tokens.textTertiary,
                              ),
                              const SizedBox(width: 7),
                              Text(
                                '尚未展开为执行任务',
                                style: theme.typography.body.xs.copyWith(
                                  color: tokens.textSecondary,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              if (upstreamSteps.isNotEmpty) ...[
                                const Spacer(),
                                Text(
                                  '前置依赖 $doneUpstreamCount/${upstreamSteps.length} 已完成',
                                  style: theme.typography.body.xs.copyWith(
                                    fontSize: 11,
                                    color: tokens.textTertiary,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (upstreamSteps.isNotEmpty ||
                          downstreamSteps.isNotEmpty) ...[
                        Wrap(
                          spacing: 14,
                          runSpacing: 10,
                          children: [
                            if (upstreamSteps.isNotEmpty)
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '前置依赖 (${upstreamSteps.length})',
                                    style: theme.typography.body.xs.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: tokens.textTertiary,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      for (final dep in upstreamSteps)
                                        _buildStepJumpChip(
                                          context,
                                          dep,
                                          isUpstream: true,
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            if (downstreamSteps.isNotEmpty)
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '下游步骤 (${downstreamSteps.length})',
                                    style: theme.typography.body.xs.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: tokens.textTertiary,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      for (final next in downstreamSteps)
                                        _buildStepJumpChip(
                                          context,
                                          next,
                                          isUpstream: false,
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                          ],
                        ),
                        const SizedBox(height: 14),
                      ],
                      Text(
                        '步骤说明',
                        style: theme.typography.body.xs.copyWith(
                          fontWeight: FontWeight.w600,
                          color: tokens.textTertiary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      if (formattedDescription.isNotEmpty)
                        MarkdownMessageBody(
                          data: formattedDescription,
                          style: theme.typography.body.sm.copyWith(
                            fontSize: 13,
                            height: 1.62,
                            color: tokens.textPrimary,
                          ),
                        )
                      else
                        Text(
                          '该步骤暂无详细说明。',
                          style: theme.typography.body.sm.copyWith(
                            color: theme.colors.mutedForeground,
                          ),
                        ),
                      if (totalArtifactsCount > 0) ...[
                        const SizedBox(height: 16),
                        Column(
                          key: const Key('plans.detail.stepDetail.artifacts'),
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              '交付产物 ($totalArtifactsCount)',
                              style: theme.typography.body.xs.copyWith(
                                fontWeight: FontWeight.w600,
                                color: tokens.textTertiary,
                              ),
                            ),
                            const SizedBox(height: 6),
                            for (final d in stepCoreArtifacts)
                              ArtifactListRow(
                                deliverable: d,
                                showTicketId: false,
                                onOpenFilePath: (p) => openArtifactFile(d, p),
                                onTap: () => showArtifactDetailDialog(
                                  context,
                                  resolvePlanArtifactForDialog(plan, d),
                                  planId: plan.id,
                                  onOpenFilePath: (p) => openArtifactFile(d, p),
                                ),
                              ),
                            for (final d in stepProcessReports)
                              ArtifactListRow(
                                deliverable: d,
                                showTicketId: false,
                                muted: true,
                                onOpenFilePath: (p) => openArtifactFile(d, p),
                                onTap: () => showArtifactDetailDialog(
                                  context,
                                  resolvePlanArtifactForDialog(plan, d),
                                  planId: plan.id,
                                  onOpenFilePath: (p) => openArtifactFile(d, p),
                                ),
                              ),
                          ],
                        ),
                      ],
                      if (stepTimeline.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        Column(
                          key: const Key('plans.detail.stepDetail.timeline'),
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              '执行记录 (${stepTimeline.length})',
                              style: theme.typography.body.xs.copyWith(
                                fontWeight: FontWeight.w600,
                                color: tokens.textTertiary,
                              ),
                            ),
                            const SizedBox(height: 6),
                            for (final entry in stepTimeline.take(8))
                              Padding(
                                padding: const EdgeInsets.only(bottom: 6),
                                child: _StepTimelineCompactRow(entry: entry),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Formats step specification text into scannable Markdown:
/// - Legacy zero-newline long paragraphs broken cleanly at known Chinese
///   section labels (outside backtick spans) into readable paragraphs.
/// - Multi-line descriptions promote single `\n` between plain prose lines
///   into Markdown hard line breaks (`  \n`) while preserving code fences,
///   lists, headings, tables, and blockquotes verbatim.
String formatStepDescriptionMarkdown(String raw) {
  final text = raw.replaceAll('\r\n', '\n').trim();
  if (text.isEmpty) return '';

  if (!text.contains('\n')) {
    if (text.length < 100) return text;
    return _formatLegacySingleLineStepDescription(text);
  }

  final lines = text.split('\n');
  final out = StringBuffer();
  var inFence = false;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final trimmedLeft = line.trimLeft();
    if (trimmedLeft.startsWith('```')) {
      inFence = !inFence;
    }
    out.write(line);
    if (i < lines.length - 1) {
      final nextTrimmedLeft = lines[i + 1].trimLeft();
      final preserveRawNewline =
          inFence ||
          _isMarkdownBlockLine(trimmedLeft) ||
          _isMarkdownBlockLine(nextTrimmedLeft);
      out.write(preserveRawNewline ? '\n' : '  \n');
    }
  }
  return out.toString();
}

bool _isMarkdownBlockLine(String trimmedLeft) {
  if (trimmedLeft.isEmpty) return true;
  if (trimmedLeft.startsWith('```') ||
      trimmedLeft.startsWith('>') ||
      trimmedLeft.startsWith('|')) {
    return true;
  }
  if (RegExp(r'^#{1,6}(?:\s|$)').hasMatch(trimmedLeft)) return true;
  if (RegExp(r'^[-*+]\s+').hasMatch(trimmedLeft)) return true;
  if (RegExp(r'^\d+[.)]\s+').hasMatch(trimmedLeft)) return true;
  if (RegExp(r'^(?:---+|\*\*\*+|___+)$').hasMatch(trimmedLeft)) return true;
  return false;
}

final RegExp _inlineCodeSpanRe = RegExp(r'`[^`]+`');
const String _kStepSectionNames =
    '背景|核实结论|结论|目标|方案|拟加|改动|实现|硬约束|约束|注意事项|风险|验收|验证';
final RegExp _stepSectionSplitRe = RegExp(
  r'([。；;】])\s*(?=(?:\*\*)?(?:' +
      _kStepSectionNames +
      r')(?:（[^）\n]{1,40}）|\([^)\n]{1,40}\))?[：:])',
);
final RegExp _leadingStepSectionRe = RegExp(
  r'^((?:' +
      _kStepSectionNames +
      r')(?:（[^）\n]{1,40}）|\([^)\n]{1,40}\))?)([：:])',
);

String _formatLegacySingleLineStepDescription(String text) {
  final splitBuf = StringBuffer();
  var cursor = 0;
  for (final codeMatch in _inlineCodeSpanRe.allMatches(text)) {
    if (codeMatch.start > cursor) {
      final slice = text.substring(cursor, codeMatch.start);
      splitBuf.write(
        slice.replaceAllMapped(_stepSectionSplitRe, (m) => '${m[1]}\n\n'),
      );
    }
    splitBuf.write(codeMatch.group(0));
    cursor = codeMatch.end;
  }
  if (cursor < text.length) {
    splitBuf.write(
      text
          .substring(cursor)
          .replaceAllMapped(_stepSectionSplitRe, (m) => '${m[1]}\n\n'),
    );
  }

  final paragraphs = splitBuf.toString().split('\n\n');
  for (var i = 0; i < paragraphs.length; i++) {
    final p = paragraphs[i].trim();
    if (p.startsWith('`') || p.startsWith('**') || p.startsWith('【')) {
      paragraphs[i] = p;
      continue;
    }
    paragraphs[i] = p.replaceFirstMapped(
      _leadingStepSectionRe,
      (m) => '**${m[1]}**${m[2]}',
    );
  }
  return paragraphs.join('\n\n');
}

class _StepTimelineCompactRow extends StatelessWidget {
  final PlanTimelineEntry entry;

  const _StepTimelineCompactRow({required this.entry});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final sa = context.saTokens;
    final label = planTimelineEventLabel(entry.kind);
    final transition = planTimelineTransitionText(entry.data);
    final metaSegments = planTimelineMetadataSegments(entry.data);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: sa.surfaceContainerLow,
        borderRadius: BorderRadius.circular(SaTokens.radiusSm),
        border: Border.all(color: sa.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      label,
                      style: theme.typography.body.xs.copyWith(
                        fontWeight: FontWeight.w600,
                        color: sa.onSurface,
                      ),
                    ),
                    if (transition != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: sa.surfaceContainer,
                          borderRadius: BorderRadius.circular(
                            SaTokens.radiusFull,
                          ),
                        ),
                        child: Text(
                          transition,
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 10.5,
                            color: sa.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                formatTimestampShort(entry.at),
                style: theme.typography.body.xs.copyWith(
                  fontSize: 11,
                  color: sa.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          if (metaSegments.isNotEmpty) ...[
            const SizedBox(height: 3),
            Wrap(
              spacing: 10,
              runSpacing: 2,
              children: [
                for (final seg in metaSegments)
                  Text(
                    seg,
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11,
                      color: sa.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
