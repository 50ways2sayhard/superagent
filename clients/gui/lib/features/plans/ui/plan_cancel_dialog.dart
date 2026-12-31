import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/ui_labels.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/semantic_heading.dart';
import '../state/plans_bloc.dart';
import 'plan_accept_hooks_dialog.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/widgets/app_dialog.dart';

typedef _PlanCancelResult = ({
  bool stopRunningTickets,
  String? reason,
  List<String> skipHookIds,
  List<String> approvedPlanHookIds,
});

/// Opens a destructive confirmation modal before cancelling [plan].
///
/// Always requires explicit confirmation. Surfaces live-ticket controls when
/// any plan task has `!phase.isInactive` (matching backend `onlyLive: true`),
/// an optional single-line reason field, and the shared hook preview checklist
/// when enabled `plan.cancelled` hooks exist. Dispatches [PlanCancelled] only
/// on explicit confirmation while [context] is still mounted.
Future<void> confirmAndCancelPlan(
  BuildContext context,
  PlanDetailView plan,
) async {
  final bloc = context.read<PlansBloc>();
  final isAdmin = bloc.connection.currentSession.isAdmin;
  final liveTicketCount = plan.tasks.where((t) => !t.phase.isInactive).length;
  final activeHooks = plan.hooks
      .where((h) => h.enabled && h.on.contains('plan.cancelled'))
      .toList();

  final result = await showAppDialog<_PlanCancelResult>(
    context: context,
    barrierDismissible: true,
    builder: (dialogCtx) => Semantics(
      role: SemanticsRole.dialog,
      container: true,
      explicitChildNodes: true,
      scopesRoute: true,
      namesRoute: true,
      label: '取消计划「${plan.title}」？',
      child: SaDialog.custom(
        constraints: responsiveDialogConstraints(
          dialogCtx,
          minWidth: 360,
          maxWidth: 520,
          maxHeight: 640,
        ),
        child: _PlanCancelDialogBody(
          plan: plan,
          liveTicketCount: liveTicketCount,
          activeHooks: activeHooks,
          canApproveHooks: isAdmin,
        ),
      ),
    ),
  );

  if (result == null || !context.mounted) return;
  bloc.add(
    PlanCancelled(
      plan.id,
      stopRunningTickets: result.stopRunningTickets,
      reason: result.reason,
      skipHookIds: result.skipHookIds,
      approvedPlanHookIds: result.approvedPlanHookIds,
    ),
  );
}

class _PlanCancelDialogBody extends StatefulWidget {
  final PlanDetailView plan;
  final int liveTicketCount;
  final List<ResolvedPlanHookView> activeHooks;
  final bool canApproveHooks;

  const _PlanCancelDialogBody({
    required this.plan,
    required this.liveTicketCount,
    required this.activeHooks,
    required this.canApproveHooks,
  });

  @override
  State<_PlanCancelDialogBody> createState() => _PlanCancelDialogBodyState();
}

class _PlanCancelDialogBodyState extends State<_PlanCancelDialogBody> {
  late bool _stopRunningTickets = widget.liveTicketCount > 0;
  late final TextEditingController _reasonCtrl = TextEditingController();
  late final Map<String, bool> _checked = {
    for (final h in widget.activeHooks) h.id: !h.requiresApproval,
  };

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  void _confirm() {
    final trimmedReason = _reasonCtrl.text.trim();
    final selections = collectPlanHookSelections(
      widget.activeHooks,
      _checked,
      canApproveHooks: widget.canApproveHooks,
    );
    Navigator.of(context).pop<_PlanCancelResult>((
      stopRunningTickets: widget.liveTicketCount > 0
          ? _stopRunningTickets
          : false,
      reason: trimmedReason.isEmpty ? null : trimmedReason,
      skipHookIds: selections.skipHookIds,
      approvedPlanHookIds: selections.approvedPlanHookIds,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final hasLiveTickets = widget.liveTicketCount > 0;

    return KeyedSubtree(
      key: const Key('plans.cancel.dialog'),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  LucideIcons.triangleAlert,
                  size: 18,
                  color: theme.colors.destructive,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SemanticHeading(
                    level: 2,
                    child: Text(
                      '取消计划「${widget.plan.title}」？',
                      style: theme.typography.body.md.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      hasLiveTickets
                          ? '当前有 ${widget.liveTicketCount} 个未结束的工单。取消后该计划将标记为已取消，无法恢复。'
                          : '取消后该计划将标记为已取消，无法恢复。',
                      style: theme.typography.body.sm.copyWith(
                        color: theme.colors.mutedForeground,
                        height: 1.45,
                      ),
                    ),
                    if (hasLiveTickets) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: tokens.canvas,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusSm,
                          ),
                          border: Border.all(color: tokens.borderSubtle),
                        ),
                        child: SaCheckbox(
                          key: const Key('plans.cancel.stopRunningTickets'),
                          value: _stopRunningTickets,
                          labelWidget: Text(
                            '同时停止这 ${widget.liveTicketCount} 个未结束的工单',
                            style: theme.typography.body.xs.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          descriptionWidget: Text(
                            '取消勾选将仅标记计划为已取消，不停止这些未结束的工单。',
                            style: theme.typography.body.xs.copyWith(
                              color: theme.colors.mutedForeground,
                            ),
                          ),
                          onChanged: (raw) {
                            final v = raw ?? false;
                            setState(() => _stopRunningTickets = v);
                          },
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    SaTextField(
                      key: const Key('plans.cancel.reason'),
                      controller: _reasonCtrl,
                      labelWidget: const Text('取消原因（可选）'),
                      hint: '例如：需求变更、方案调整…',
                      maxLines: 1,
                    ),
                    if (widget.activeHooks.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      PlanHookPreviewChecklist(
                        hooks: widget.activeHooks,
                        checked: _checked,
                        keyPrefix: 'plans.cancel.hook',
                        canApproveHooks: widget.canApproveHooks,
                        introText:
                            '取消后将按顺序执行以下$hookTabLabel（可取消勾选跳过本次执行；Agent 提议的自定义命令默认不勾选，需管理员确认后执行）：',
                        onChanged: (id, value) =>
                            setState(() => _checked[id] = value),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                SaButton.custom(
                  key: const Key('plans.cancel.dismiss'),
                  variant: SaButtonVariant.outline,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('暂不取消'),
                ),
                const SizedBox(width: 8),
                SaButton.custom(
                  key: const Key('plans.cancel.confirm'),
                  variant: SaButtonVariant.destructive,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: _confirm,
                  child: const Text('确认取消'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
