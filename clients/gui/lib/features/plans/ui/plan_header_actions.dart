import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/platform/deep_link_parser.dart';
import '../../../core/widgets/accessible_popover.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../governance/state/governance_bloc.dart';
import '../state/plans_bloc.dart';
import 'plan_accept_hooks_dialog.dart';
import 'plan_cancel_dialog.dart';
import 'plan_editor_dialog.dart';

enum _PlanHeaderMenuAction {
  cite,
  copyDeepLink,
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
      case _PlanHeaderMenuAction.copyDeepLink:
        final uri = buildPlanDeepLink(plan.id);
        await Clipboard.setData(ClipboardData(text: uri));
        if (context.mounted) {
          ActionToastScope.maybeOf(context)?.showInfo('已复制深链接：$uri');
        }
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
        await confirmAndCancelPlan(context, plan);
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
              child: SaButton.custom(
                key: const Key('plans.detail.approveReapproval'),
                variant: SaButtonVariant.primary,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: mutating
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
              child: SaButton.custom(
                key: const Key('plans.detail.approveExecute'),
                variant: SaButtonVariant.primary,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: mutating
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
              child: SaButton.custom(
                key: const Key('plans.detail.acceptButton'),
                variant: SaButtonVariant.primary,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: mutating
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
              child: SaButton.custom(
                key: const Key('plans.detail.startBacklog'),
                variant: SaButtonVariant.primary,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: mutating
                    ? null
                    : () => context.read<PlansBloc>().add(
                        PlanBacklogStarted(plan.id),
                      ),
                child: const Text('启动待执行任务'),
              ),
            ),
          AccessiblePopoverMenu(
            alignEnd: true,
            popupGap: 6,
            entriesBuilder: (_) {
              SaMenuItem menuItem(
                _PlanHeaderMenuAction action,
                IconData icon,
                String label, {
                Key? key,
                bool destructive = false,
                bool enabled = true,
              }) => SaMenuItem(
                key: key,
                label: label,
                destructive: destructive,
                enabled: enabled,
                icon: Icon(icon, size: 15),
                onSelected: () {
                  if (enabled) _handleMenuAction(actionContext, action);
                },
              );

              return <SaMenuEntry>[
                menuItem(
                  _PlanHeaderMenuAction.cite,
                  LucideIcons.atSign,
                  '在主会话中引用',
                  key: const Key('plans.detail.citeButton'),
                  enabled: widget.onCitePlanInMainSession != null,
                ),
                menuItem(
                  _PlanHeaderMenuAction.copyDeepLink,
                  LucideIcons.link,
                  '复制深链接',
                  key: const Key('plans.detail.copyDeepLinkButton'),
                ),
                menuItem(
                  _PlanHeaderMenuAction.edit,
                  LucideIcons.pencil,
                  '编辑',
                  key: const Key('plans.detail.editButton'),
                  enabled: !mutating,
                ),
                menuItem(
                  _PlanHeaderMenuAction.export,
                  LucideIcons.download,
                  '导出 Markdown',
                  key: const Key('plans.detail.exportButton'),
                  enabled: !mutating,
                ),
                if (hasLifecycleMenuItem) ...<SaMenuEntry>[
                  const SaMenuDivider(),
                  if (plan.status.isActive)
                    menuItem(
                      _PlanHeaderMenuAction.cancel,
                      LucideIcons.circleX,
                      '取消',
                      key: const Key('plans.detail.cancelButton'),
                      destructive: true,
                      enabled: !mutating,
                    ),
                  if (plan.status == PlanStatus.archived)
                    menuItem(
                      _PlanHeaderMenuAction.unarchive,
                      LucideIcons.archiveRestore,
                      '取消归档',
                      key: const Key('plans.detail.unarchiveButton'),
                      enabled: !mutating,
                    )
                  else if (plan.status == PlanStatus.completed ||
                      plan.status == PlanStatus.cancelled)
                    menuItem(
                      _PlanHeaderMenuAction.archive,
                      LucideIcons.archive,
                      '归档',
                      key: const Key('plans.detail.archiveButton'),
                      enabled: !mutating,
                    ),
                  if (canDelete)
                    menuItem(
                      _PlanHeaderMenuAction.delete,
                      LucideIcons.trash2,
                      '删除计划',
                      key: const Key('plans.detail.deleteButton'),
                      destructive: true,
                      enabled: !mutating,
                    ),
                ],
              ];
            },
            triggerBuilder: (context, expanded, triggerFocusNode, toggle) =>
                AppIconButton(
                  key: const Key('plans.detail.moreMenu'),
                  focusNode: triggerFocusNode,
                  expanded: expanded,
                  semanticLabel: '更多操作',
                  variant: SaButtonVariant.ghost,
                  size: SaButtonSize.xs,
                  onPress: toggle,
                  child: const Icon(LucideIcons.ellipsis, size: 15),
                ),
          ),
        ],
      ),
    );
  }
}
