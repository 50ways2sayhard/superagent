import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/utils/external_url.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/editorial_card_primitives.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/formatting.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/owner_watch_chips.dart';
import '../../../../core/widgets/role_avatar.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../../../core/widgets/ticket_worker_chip.dart';
import '../../../governance/state/governance_bloc.dart';
import '../../../governance/ui/shared/governance_slice_activation_mixin.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../state/ticket_board_cubit.dart';
import '../../state/ticket_detail_bloc.dart';
import '../detail/right_panel_task_detail.dart';
import '../detail/ticket_execution_view.dart';
import 'artifact_detail_dialog.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Unified 3-tab ticket detail inspector (`对话` / `执行过程` / `产物`) hosted
/// inside the single [RightDockPane]; context snapshots live in the Dock's
/// on-demand `当前上下文` tab to avoid duplicate context views.
class TicketInspectorPane extends StatefulWidget {
  final InspectorTab inspectorTab;
  final String? monoFontFamily;
  final double monoFontSize;
  final GovernanceState gov;
  final TicketDetailState detail;
  final bool isAdmin;
  final bool isActiveDockTab;
  final bool showCloseButton;
  final VoidCallback? onClose;

  const TicketInspectorPane({
    super.key,
    this.inspectorTab = InspectorTab.tasks,
    this.monoFontFamily,
    this.monoFontSize = defaultMonoFontSize,
    required this.gov,
    required this.detail,
    this.isAdmin = false,
    this.isActiveDockTab = true,
    this.showCloseButton = true,
    this.onClose,
  });

  @override
  State<TicketInspectorPane> createState() => _TicketInspectorPaneState();
}

class _TicketInspectorPaneState extends State<TicketInspectorPane>
    with GovernanceSliceActivationMixin<TicketInspectorPane> {
  static const _requiredSlices = {GovernanceSlice.watches};
  TicketDetailBloc? _detailBloc;
  bool _reportedExecutionVisible = false;

  @override
  Set<GovernanceSlice> get requiredGovernanceSlices => _requiredSlices;

  @override
  bool get selectGovernanceBlocIdentityInBuild => true;

  void _syncExecutionVisibility() {
    final nextVisible =
        widget.isActiveDockTab && widget.inspectorTab == InspectorTab.execution;
    if (nextVisible == _reportedExecutionVisible) return;
    _reportedExecutionVisible = nextVisible;
    _detailBloc?.add(TicketExecutionVisibilityChanged(nextVisible));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _detailBloc = context.read<TicketDetailBloc?>();
    _syncExecutionVisibility();
  }

  @override
  void didUpdateWidget(covariant TicketInspectorPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncExecutionVisibility();
  }

  @override
  void dispose() {
    if (_reportedExecutionVisible) {
      _reportedExecutionVisible = false;
      final detailBloc = _detailBloc;
      if (detailBloc != null && !detailBloc.isClosed) {
        detailBloc.add(const TicketExecutionVisibilityChanged(false));
      }
    }
    super.dispose();
  }

  void _close(BuildContext context) {
    if (widget.onClose != null) {
      widget.onClose!();
      return;
    }
    context.read<TicketDetailBloc>().add(const TicketPanelClosed());
    context.read<ShellLayoutCubit>().selectInspectorTab(InspectorTab.tasks);
  }

  @override
  Widget build(BuildContext context) {
    syncGovernanceSliceActivationInBuild(context);
    final gov = widget.gov;
    final detail = widget.detail;
    final theme = context.theme;
    final tokens = context.visualTokens;
    final selected = detail.ticket;
    final missingTicketId =
        detail.openTicketId != null &&
            detail.ticket == null &&
            !detail.isLoading
        ? detail.openTicketId
        : null;

    if (missingTicketId != null) {
      return ColoredBox(
        color: tokens.canvas,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Container(
              key: const Key('shell.ticketUnavailable'),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: tokens.hover,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    LucideIcons.circleAlert,
                    size: 20,
                    color: theme.colors.mutedForeground,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '无法加载工单 $missingTicketId',
                    style: theme.typography.body.sm.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '该工单可能已被删除或无权访问。',
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  SaButton.custom(
                    key: const Key('shell.ticketUnavailable.backToOverview'),
                    variant: SaButtonVariant.outline,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: () => _close(context),
                    child: const Text('关闭详情'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (selected == null) {
      return ColoredBox(
        key: const Key('shell.ticketInspector.loading'),
        color: tokens.canvas,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
              decoration: BoxDecoration(
                color: tokens.canvas,
                border: Border(bottom: BorderSide(color: tokens.hairline)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      detail.openTicketId ?? '加载中…',
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.textSecondary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (widget.showCloseButton)
                    AppIconButton(
                      key: const Key('shell.ticketInspector.closeButton'),
                      semanticLabel: '关闭工单详情',
                      variant: SaButtonVariant.ghost,
                      size: SaButtonSize.xs,
                      onPress: () => _close(context),
                      child: const Icon(LucideIcons.x, size: 15),
                    ),
                ],
              ),
            ),
            const Expanded(
              child: Center(child: AsyncLoadingIndicator(label: '正在加载工单详情…')),
            ),
          ],
        ),
      );
    }

    const tabs = [
      InspectorTab.tasks,
      InspectorTab.execution,
      InspectorTab.artifacts,
    ];
    final effectiveTab = widget.inspectorTab == InspectorTab.context
        ? InspectorTab.tasks
        : widget.inspectorTab;
    final showExecutionLiveDot = selected.phase.isWorking;
    final metaStyle = theme.typography.body.xs.copyWith(
      fontSize: 11.5,
      color: tokens.textTertiary,
    );
    final scope = realProjectScope(selected);
    final visibleDeliverables = detail.deliverables
        .where((d) => d.kind != 'handoff')
        .toList();
    final ticketActiveWatches = gov.watches
        .where(
          (w) =>
              w.ownerKind == 'ticket' &&
              w.ownerId == selected.id &&
              w.status == 'active',
        )
        .toList();
    final ticketPendingWakeups = gov.wakeups
        .where(
          (w) =>
              w.ownerKind == 'ticket' &&
              w.ownerId == selected.id &&
              w.status == 'pending',
        )
        .toList();

    String tabLabel(InspectorTab tab) => switch (tab) {
      InspectorTab.tasks => '对话',
      InspectorTab.execution =>
        detail.activity.isNotEmpty
            ? '执行过程 (${detail.activity.length})'
            : '执行过程',
      InspectorTab.artifacts =>
        visibleDeliverables.isNotEmpty
            ? '产物 (${visibleDeliverables.length})'
            : '产物',
      InspectorTab.context => '上下文',
    };

    return ColoredBox(
      key: const Key('shell.ticketInspector'),
      color: tokens.canvas,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 0),
            decoration: BoxDecoration(
              color: tokens.canvas,
              border: Border(bottom: BorderSide(color: tokens.hairline)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            selected.displayTitle,
                            key: const Key('shell.ticketInspector.title'),
                            style: theme.typography.body.md.copyWith(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: tokens.textPrimary,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            key: const Key('shell.rightPanel.taskMeta'),
                            spacing: 6,
                            runSpacing: 5,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              StatusBadge(
                                tone: ticketStatusTone(selected),
                                label: selected.displayPhaseLabel,
                                live: selected.phase.isWorking,
                                iconOverride: ticketStatusIcon(selected),
                              ),
                              if (selected.role != null &&
                                  selected.role!.isNotEmpty)
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    RoleAvatar(
                                      roleName: selected.role!,
                                      avatar: gov.avatarForRole(selected.role!),
                                      size: 14,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      selected.role!,
                                      style: metaStyle.copyWith(
                                        color: tokens.textSecondary,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                ),
                              if (scope != null) ...[
                                Text('·', style: metaStyle),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      LucideIcons.folder,
                                      size: 11,
                                      color: tokens.textTertiary,
                                    ),
                                    const SizedBox(width: 3),
                                    Text(scope, style: metaStyle),
                                  ],
                                ),
                              ],
                              Text('·', style: metaStyle),
                              Text(
                                selected.id,
                                style: metaStyle.copyWith(fontSize: 11),
                              ),
                              if (selected.worker case final worker?)
                                TicketWorkerChip(worker: worker),
                              if (selected.endedReason != null)
                                Text(
                                  '结束: ${selected.endedReason}',
                                  style: metaStyle,
                                ),
                              if (selected.phase.isArchived)
                                Text(
                                  '已归档${selected.archivedReason != null ? " (${selected.archivedReason})" : ""}',
                                  style: metaStyle,
                                ),
                              for (
                                var idx = 0;
                                idx < selected.follows.length;
                                idx++
                              )
                                () {
                                  final f = selected.follows[idx];
                                  return FocusableInteractiveControl(
                                    key: Key('shell.rightPanel.prLink.$idx'),
                                    borderRadius: BorderRadius.circular(
                                      AppVisualTokens.radiusXs,
                                    ),
                                    semanticLabel:
                                        'PR (${f.closed ? "已关闭" : "进行中"})',
                                    onTap: () async {
                                      final uri = parseAllowedExternalUri(
                                        f.url,
                                      );
                                      final ok = uri != null
                                          ? await launchUrl(
                                              uri,
                                              mode: LaunchMode
                                                  .externalApplication,
                                            ).catchError((_) => false)
                                          : false;
                                      if (!ok && context.mounted) {
                                        ActionToastScope.maybeOf(context)
                                            ?.showError('无法打开外部链接：${f.url}');
                                      }
                                    },
                                    child: Text(
                                      'PR (${f.closed ? "已关闭" : "进行中"})',
                                      style: metaStyle.copyWith(
                                        color: theme.colors.primary,
                                        decoration: TextDecoration.underline,
                                      ),
                                    ),
                                  );
                                }(),
                            ],
                          ),
                          if (ticketActiveWatches.isNotEmpty ||
                              ticketPendingWakeups.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            OwnerWatchChips(
                              stripKey: Key(
                                'tickets.inspector.watches.${selected.id}',
                              ),
                              watches: ticketActiveWatches,
                              wakeups: ticketPendingWakeups,
                              cancellingWatchKeys: gov.cancellingWatchKeys,
                              cancelWatchKeyPrefix:
                                  'tickets.inspector.cancelWatch',
                              cancelWakeupKeyPrefix:
                                  'tickets.inspector.cancelWakeup',
                              onCancelWatch: (id) =>
                                  context.read<GovernanceBloc?>()?.add(
                                    GovernanceWatchCancelled(
                                      id: id,
                                      kind: 'watch',
                                    ),
                                  ),
                              onCancelWakeup: (id) =>
                                  context.read<GovernanceBloc?>()?.add(
                                    GovernanceWatchCancelled(
                                      id: id,
                                      kind: 'wakeup',
                                    ),
                                  ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (!selected.phase.isInactive &&
                        selected.phase.needsPerson) ...[
                      if (selected.isSnoozed)
                        EditorialGhostAction(
                          key: Key(
                            'shell.ticketInspector.unsnooze.${selected.id}',
                          ),
                          label: '恢复提醒',
                          compact: true,
                          foregroundColor: tokens.textPrimary,
                          onTap: () =>
                              _setTicketSnooze(context, selected.id, null),
                        )
                      else
                        EditorialSnoozeMenu(
                          triggerKey: Key(
                            'shell.ticketInspector.snoozeTrigger.${selected.id}',
                          ),
                          key4h: Key(
                            'shell.ticketInspector.snooze.4h.${selected.id}',
                          ),
                          key1d: Key(
                            'shell.ticketInspector.snooze.1d.${selected.id}',
                          ),
                          key3d: Key(
                            'shell.ticketInspector.snooze.3d.${selected.id}',
                          ),
                          compact: true,
                          onSnooze: (duration) =>
                              _setTicketSnooze(context, selected.id, duration),
                        ),
                      const SizedBox(width: 4),
                    ],
                    if (widget.showCloseButton)
                      AppIconButton(
                        key: const Key('shell.ticketInspector.closeButton'),
                        semanticLabel: '关闭工单详情',
                        variant: SaButtonVariant.ghost,
                        size: SaButtonSize.xs,
                        onPress: () => _close(context),
                        child: const Icon(LucideIcons.x, size: 15),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final tab in tabs)
                        Padding(
                          padding: const EdgeInsets.only(right: 16),
                          child: UnderlineFilterTab(
                            key: Key('shell.inspectorTab.${tab.name}'),
                            label: tabLabel(tab),
                            selected: effectiveTab == tab,
                            leading:
                                showExecutionLiveDot &&
                                    tab == InspectorTab.execution
                                ? const StatusIcon(
                                    tone: StatusTone.live,
                                    live: true,
                                    size: 10,
                                    slotSize: 10,
                                  )
                                : null,
                            onTap: () => context
                                .read<ShellLayoutCubit>()
                                .selectInspectorTab(tab),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: switch (effectiveTab) {
              InspectorTab.tasks => RightPanelTaskDetail(
                ticket: selected,
                detail: detail,
                gov: gov,
                onOpenExecutionTab: () => context
                    .read<ShellLayoutCubit>()
                    .selectInspectorTab(InspectorTab.execution),
              ),
              InspectorTab.execution => TicketExecutionView(
                ticket: selected,
                detail: detail,
                gov: gov,
                isVisible: widget.isActiveDockTab,
                monoFontFamily: widget.monoFontFamily,
                monoFontSize: widget.monoFontSize,
              ),
              InspectorTab.artifacts => _buildTaskArtifactsTab(
                context,
                selected,
                visibleDeliverables,
              ),
              InspectorTab.context => RightPanelTaskDetail(
                ticket: selected,
                detail: detail,
                gov: gov,
                onOpenExecutionTab: () => context
                    .read<ShellLayoutCubit>()
                    .selectInspectorTab(InspectorTab.execution),
              ),
            },
          ),
        ],
      ),
    );
  }

  Future<void> _setTicketSnooze(
    BuildContext context,
    String ticketId,
    Duration? duration,
  ) async {
    final boardCubit = context.read<TicketBoardCubit?>();
    if (boardCubit == null) return;
    final toast = ActionToastScope.maybeOf(context);
    final until = duration == null
        ? null
        : DateTime.now().add(duration).millisecondsSinceEpoch;
    try {
      await boardCubit.setSnooze(
        targetKind: 'ticket',
        targetId: ticketId,
        snoozedUntil: until,
      );
      if (context.mounted) {
        toast?.showInfo(duration == null ? '已恢复提醒' : '已暂缓提醒');
      }
    } catch (e) {
      if (context.mounted) {
        toast?.showError(formatHubError(e, fallbackPrefix: '更新暂缓状态失败'));
      }
    }
  }

  Widget _buildTaskArtifactsTab(
    BuildContext context,
    TicketSummary selected,
    List<DeliverableView> deliverables,
  ) {
    final theme = context.theme;
    return ListView(
      key: const Key('shell.rightPanel.taskArtifactsTab'),
      padding: const EdgeInsets.all(14),
      children: [
        if (deliverables.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              '暂无交付产物',
              style: theme.typography.body.xs.copyWith(
                color: theme.colors.mutedForeground,
              ),
            ),
          )
        else
          for (final d in deliverables)
            ArtifactListRow(
              deliverable: d,
              onOpenFilePath: (p) => openArtifactFileInDock(
                context,
                d,
                p,
                project: selected.project,
              ),
              onTap: () => showArtifactDetailDialog(
                context,
                d,
                onOpenFilePath: (p) => openArtifactFileInDock(
                  context,
                  d,
                  p,
                  project: selected.project,
                ),
              ),
            ),
      ],
    );
  }
}
