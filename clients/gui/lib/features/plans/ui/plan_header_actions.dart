import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../governance/state/governance_bloc.dart';
import '../state/plans_bloc.dart';
import 'plan_accept_hooks_dialog.dart';
import 'plan_editor_dialog.dart';

enum _PlanHeaderMenuAction {
  cite,
  edit,
  export,
  cancel,
  archive,
  unarchive,
  delete,
}

/// Primary lifecycle CTA (at most one button) and overflow menu for the active
/// plan inside the merged stage header. Kept free of `features/shell/` imports
/// so `CenterStageHeader` can host it without creating an import cycle.
class PlanHeaderActions extends StatefulWidget {
  final PlanDetailView plan;
  final GovernanceState gov;
  final bool mutating;
  final ValueChanged<String>? onCitePlanInMainSession;

  const PlanHeaderActions({
    super.key,
    required this.plan,
    required this.gov,
    required this.mutating,
    this.onCitePlanInMainSession,
  });

  @override
  State<PlanHeaderActions> createState() => _PlanHeaderActionsState();
}

class _PlanHeaderActionsState extends State<PlanHeaderActions> {
  bool _awaitingExport = false;
  bool _exportWriteToProject = false;

  Future<void> _openEditor(BuildContext context) {
    final plan = widget.plan;
    final gov = widget.gov;
    return showPlanEditorDialog(
      context,
      existing: plan,
      projects: gov.projects,
      roles: gov.roles,
    );
  }

  Future<void> _handleMenuAction(
    BuildContext context,
    _PlanHeaderMenuAction action,
  ) async {
    final plan = widget.plan;
    switch (action) {
      case _PlanHeaderMenuAction.cite:
        widget.onCitePlanInMainSession?.call(plan.slug);
      case _PlanHeaderMenuAction.edit:
        await _openEditor(context);
      case _PlanHeaderMenuAction.export:
        final writeToProject = plan.project != null;
        _awaitingExport = true;
        _exportWriteToProject = writeToProject;
        context.read<PlansBloc>().add(
          PlanExported(plan.id, writeToProject: writeToProject),
        );
      case _PlanHeaderMenuAction.cancel:
        context.read<PlansBloc>().add(
          PlanCancelled(plan.id, stopRunningTickets: true),
        );
      case _PlanHeaderMenuAction.archive:
        context.read<PlansBloc>().add(PlanArchived(plan.id));
      case _PlanHeaderMenuAction.unarchive:
        context.read<PlansBloc>().add(PlanUnarchived(plan.id));
      case _PlanHeaderMenuAction.delete:
        final confirmed = await showConfirmActionDialog(
          context,
          title: '删除计划「${plan.title}」？',
          description: '删除后该计划及其步骤记录将被永久移除，无法恢复。',
          confirmLabel: '确认删除',
          destructive: true,
        );
        if (confirmed && context.mounted) {
          context.read<PlansBloc>().add(PlanDeleted(plan.id));
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final plan = widget.plan;
    final mutating = widget.mutating;
    final canDelete = plan.status != PlanStatus.executing;
    final hasLifecycleMenuItem =
        plan.status.isActive ||
        plan.status == PlanStatus.archived ||
        plan.status == PlanStatus.completed ||
        plan.status == PlanStatus.cancelled ||
        canDelete;
    final actionContext = context;
    final isPendingReapproval =
        plan.status == PlanStatus.pendingReview &&
        (plan.pendingReapprovalReason?.trim().isNotEmpty ?? false);

    return BlocListener<PlansBloc, PlansState>(
      listenWhen: (previous, current) =>
          previous.lastExport != current.lastExport ||
          (previous.mutating && !current.mutating),
      listener: (context, state) {
        if (!_awaitingExport) return;
        final export = state.lastExport;
        if (export != null && export.planId == widget.plan.id) {
          _awaitingExport = false;
          final written = export.writtenPath;
          final msg = written != null && written.isNotEmpty
              ? '已导出到 $written'
              : (_exportWriteToProject
                    ? '已导出到项目 .superagent/plans/${widget.plan.slug}.md'
                    : '已生成 Markdown 导出内容');
          ActionToastScope.maybeOf(context)?.showInfo(msg);
        } else if (!state.mutating && export == null) {
          _awaitingExport = false;
        }
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isPendingReapproval && !plan.hasUnexpandedSteps)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: FButton(
                key: const Key('plans.detail.approveReapproval'),
                variant: FButtonVariant.primary,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: mutating
                    ? null
                    : () => context.read<PlansBloc>().add(
                        PlanExecuted(plan.id, mode: 'auto'),
                      ),
                child: const Text('批准变更并继续'),
              ),
            )
          else if (plan.hasUnexpandedSteps &&
              plan.status != PlanStatus.cancelled &&
              plan.status != PlanStatus.archived)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: FButton(
                key: const Key('plans.detail.approveExecute'),
                variant: FButtonVariant.primary,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: mutating
                    ? null
                    : () => context.read<PlansBloc>().add(
                        PlanExecuted(plan.id, mode: 'auto'),
                      ),
                child: Text(
                  isPendingReapproval
                      ? '批准变更并继续'
                      : (plan.status.executionStarted ? '执行剩余步骤' : '批准并执行'),
                ),
              ),
            )
          else if (plan.status == PlanStatus.pendingAcceptance)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: FButton(
                key: const Key('plans.detail.acceptButton'),
                variant: FButtonVariant.primary,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: mutating
                    ? null
                    : () => confirmAndAcceptPlan(context, plan),
                child: const Text('验收通过'),
              ),
            )
          else if (plan.backlogTaskCount > 0 &&
              plan.status != PlanStatus.cancelled &&
              plan.status != PlanStatus.archived)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: FButton(
                key: const Key('plans.detail.startBacklog'),
                variant: FButtonVariant.primary,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: mutating
                    ? null
                    : () => context.read<PlansBloc>().add(
                        PlanBacklogStarted(plan.id),
                      ),
                child: const Text('启动待执行任务'),
              ),
            ),
          FPopoverMenu(
            menuAnchor: Alignment.bottomRight,
            childAnchor: Alignment.topRight,
            spacing: const FPortalSpacing(6),
            menuBuilder: (menuContext, controller, _) {
              FItem menuItem(
                _PlanHeaderMenuAction action,
                IconData icon,
                String label, {
                Key? key,
                bool destructive = false,
                bool enabled = true,
              }) => FItem(
                key: key,
                variant: destructive
                    ? FItemVariant.destructive
                    : FItemVariant.primary,
                enabled: enabled,
                prefix: Icon(icon, size: 15),
                title: Text(label),
                onPress: enabled
                    ? () {
                        controller.hide();
                        _handleMenuAction(actionContext, action);
                      }
                    : null,
              );

              return [
                FItemGroup(
                  divider: FItemDivider.none,
                  children: [
                    menuItem(
                      _PlanHeaderMenuAction.cite,
                      FLucideIcons.atSign,
                      '在主会话中引用',
                      key: const Key('plans.detail.citeButton'),
                      enabled: widget.onCitePlanInMainSession != null,
                    ),
                    menuItem(
                      _PlanHeaderMenuAction.edit,
                      FLucideIcons.pencil,
                      '编辑',
                      key: const Key('plans.detail.editButton'),
                      enabled: !mutating,
                    ),
                    menuItem(
                      _PlanHeaderMenuAction.export,
                      FLucideIcons.download,
                      '导出 Markdown',
                      key: const Key('plans.detail.exportButton'),
                      enabled: !mutating,
                    ),
                  ],
                ),
                if (hasLifecycleMenuItem)
                  FItemGroup(
                    divider: FItemDivider.none,
                    children: [
                      if (plan.status.isActive)
                        menuItem(
                          _PlanHeaderMenuAction.cancel,
                          FLucideIcons.circleX,
                          '取消',
                          key: const Key('plans.detail.cancelButton'),
                          destructive: true,
                          enabled: !mutating,
                        ),
                      if (plan.status == PlanStatus.archived)
                        menuItem(
                          _PlanHeaderMenuAction.unarchive,
                          FLucideIcons.archiveRestore,
                          '取消归档',
                          key: const Key('plans.detail.unarchiveButton'),
                          enabled: !mutating,
                        )
                      else if (plan.status == PlanStatus.completed ||
                          plan.status == PlanStatus.cancelled)
                        menuItem(
                          _PlanHeaderMenuAction.archive,
                          FLucideIcons.archive,
                          '归档',
                          key: const Key('plans.detail.archiveButton'),
                          enabled: !mutating,
                        ),
                      if (canDelete)
                        menuItem(
                          _PlanHeaderMenuAction.delete,
                          FLucideIcons.trash2,
                          '删除计划',
                          key: const Key('plans.detail.deleteButton'),
                          destructive: true,
                          enabled: !mutating,
                        ),
                    ],
                  ),
              ];
            },
            builder: (context, controller, _) => AppIconButton(
              key: const Key('plans.detail.moreMenu'),
              semanticLabel: '更多操作',
              variant: FButtonVariant.ghost,
              size: FButtonSizeVariant.xs,
              onPress: controller.toggle,
              child: const Icon(FLucideIcons.ellipsis, size: 15),
            ),
          ),
        ],
      ),
    );
  }
}
