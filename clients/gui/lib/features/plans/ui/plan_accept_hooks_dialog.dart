import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/theme/app_theme.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/ui_labels.dart';
import '../../../core/widgets/collapsible_command_preview.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/semantic_heading.dart';
import '../state/plans_bloc.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/widgets/app_dialog.dart';

/// Computes `skipHookIds` and `approvedPlanHookIds` from user checkbox state
/// for a list of active plan hooks.
///
/// When [canApproveHooks] is `false`, hooks with `requiresApproval == true` are
/// never included in `approvedPlanHookIds` (and remain skipped) so non-admin
/// initiators cannot trigger HTTP 403 on the Hub.
({List<String> skipHookIds, List<String> approvedPlanHookIds})
collectPlanHookSelections(
  List<ResolvedPlanHookView> activeHooks,
  Map<String, bool> checked, {
  bool canApproveHooks = true,
}) {
  final skipHookIds = activeHooks
      .where(
        (h) =>
            (h.requiresApproval && !canApproveHooks) ||
            !(checked[h.id] ?? false),
      )
      .map((h) => h.id)
      .toList();
  final approvedPlanHookIds = canApproveHooks
      ? activeHooks
            .where((h) => h.requiresApproval && (checked[h.id] ?? false))
            .map((h) => h.id)
            .toList()
      : const <String>[];
  return (skipHookIds: skipHookIds, approvedPlanHookIds: approvedPlanHookIds);
}

/// Shared checklist previewing enabled plan lifecycle hooks with scope badges,
/// command previews, and `requiresApproval` warnings.
class PlanHookPreviewChecklist extends StatelessWidget {
  final List<ResolvedPlanHookView> hooks;
  final Map<String, bool> checked;
  final void Function(String hookId, bool value) onChanged;
  final String keyPrefix;
  final String introText;
  final bool canApproveHooks;

  const PlanHookPreviewChecklist({
    super.key,
    required this.hooks,
    required this.checked,
    required this.onChanged,
    required this.keyPrefix,
    required this.introText,
    required this.canApproveHooks,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          introText,
          style: theme.typography.body.xs.copyWith(
            color: theme.colors.mutedForeground,
          ),
        ),
        const SizedBox(height: 10),
        for (final h in hooks)
          Builder(
            builder: (context) {
              final approvalBlocked = h.requiresApproval && !canApproveHooks;
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Container(
                  key: Key('$keyPrefix.${h.id}'),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: tokens.canvas,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusSm,
                    ),
                    border: Border.all(
                      color: h.requiresApproval
                          ? tokens.statusWarningBorder
                          : tokens.borderSubtle,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SaCheckbox(
                        key: Key('$keyPrefix.${h.id}.checkbox'),
                        enabled: !approvalBlocked,
                        value: approvalBlocked
                            ? false
                            : (checked[h.id] ?? false),
                        labelWidget: Text(
                          h.name,
                          style: theme.typography.body.xs.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        onChanged:
                            (approvalBlocked
                                    ? null
                                    : (v) => onChanged(h.id, v)) ==
                                null
                            ? null
                            : (v) => (approvalBlocked
                                  ? null
                                  : (v) => onChanged(h.id, v))!(v ?? false),
                      ),
                      const SizedBox(height: 6),
                      Padding(
                        padding: const EdgeInsets.only(left: 26),
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            SaBadge.custom(
                              variant: SaBadgeVariant.neutral,
                              child: Text(h.sourceScopeLabel),
                            ),
                            if (h.requiresApproval)
                              SaBadge.custom(
                                variant: SaBadgeVariant.error,
                                child: const Text('Agent 提议 · 需确认'),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),
                      Padding(
                        padding: const EdgeInsets.only(left: 26),
                        child: CollapsibleCommandPreview(
                          command: h.command,
                          toggleKey: Key('$keyPrefix.${h.id}.commandToggle'),
                        ),
                      ),
                      if (approvalBlocked) ...[
                        const SizedBox(height: 4),
                        Padding(
                          padding: const EdgeInsets.only(left: 26),
                          child: Text(
                            '仅管理员可审批并启用此 Agent 提议的$hookTabLabel，本次将自动跳过。',
                            key: Key('$keyPrefix.${h.id}.adminOnlyHint'),
                            style: theme.typography.body.xs.copyWith(
                              color: tokens.statusWarning,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}

/// Accepts [plan], passing straight through when no `plan.completed` hooks are
/// enabled. Otherwise opens a preview dialog letting the user skip individual
/// hooks or (for admins) explicitly approve Agent-proposed custom commands.
Future<void> confirmAndAcceptPlan(
  BuildContext context,
  PlanDetailView plan,
) async {
  final activeHooks = plan.hooks
      .where((h) => h.enabled && h.on.contains('plan.completed'))
      .toList();
  final bloc = context.read<PlansBloc>();
  if (activeHooks.isEmpty) {
    bloc.add(PlanAccepted(plan.id));
    return;
  }

  final isAdmin = bloc.connection.currentSession.isAdmin;
  final checked = <String, bool>{
    for (final h in activeHooks) h.id: !h.requiresApproval,
  };

  final confirmed = await showAppDialog<bool>(
    context: context,
    builder: (dialogCtx) => Semantics(
      role: SemanticsRole.dialog,
      container: true,
      explicitChildNodes: true,
      scopesRoute: true,
      namesRoute: true,
      label: '验收通过「${plan.title}」',
      child: SaDialog.custom(
        constraints: responsiveDialogConstraints(
          dialogCtx,
          minWidth: 360,
          maxWidth: 520,
          maxHeight: 640,
        ),
        child: StatefulBuilder(
          builder: (ctx, setState) {
            final theme = ctx.theme;
            return Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SemanticHeading(
                    level: 2,
                    child: Text(
                      '验收通过「${plan.title}」',
                      style: theme.typography.body.md.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Flexible(
                    child: SingleChildScrollView(
                      child: PlanHookPreviewChecklist(
                        hooks: activeHooks,
                        checked: checked,
                        keyPrefix: 'plans.accept.hook',
                        canApproveHooks: isAdmin,
                        introText:
                            '验收完成后将按顺序执行以下$hookTabLabel（可取消勾选跳过本次执行；Agent 提议的自定义命令默认不勾选，需管理员确认后执行）：',
                        onChanged: (id, value) =>
                            setState(() => checked[id] = value),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      SaButton.custom(
                        variant: SaButtonVariant.outline,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: () => Navigator.of(dialogCtx).pop(false),
                        child: const Text('取消'),
                      ),
                      const SizedBox(width: 8),
                      SaButton.custom(
                        key: const Key('plans.accept.confirm'),
                        variant: SaButtonVariant.primary,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: () => Navigator.of(dialogCtx).pop(true),
                        child: const Text('确认验收'),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      ),
    ),
  );
  if (confirmed != true) return;
  final selections = collectPlanHookSelections(
    activeHooks,
    checked,
    canApproveHooks: isAdmin,
  );
  bloc.add(
    PlanAccepted(
      plan.id,
      skipHookIds: selections.skipHookIds,
      approvedPlanHookIds: selections.approvedPlanHookIds,
    ),
  );
}

final _inFlightPlanAcceptIds = Expando<Set<int>>(
  'confirmAndAcceptPlanById.inFlight',
);

/// Resolves [planId] to a [PlanDetailView] (reusing [PlansBloc.state.detail]
/// when it already matches, otherwise fetching on demand) and routes acceptance
/// through [confirmAndAcceptPlan].
///
/// Guards against duplicate in-flight lookups and unmounted [BuildContext]
/// instances, and fails closed by reporting an error through [PlansBloc] when
/// plan detail lookup fails or returns `null`.
Future<void> confirmAndAcceptPlanById(BuildContext context, int planId) async {
  final bloc = context.read<PlansBloc>();
  final inFlight = _inFlightPlanAcceptIds[bloc] ??= <int>{};
  if (inFlight.contains(planId)) return;
  inFlight.add(planId);
  try {
    PlanDetailView? plan = bloc.state.detail;
    if (plan == null || plan.id != planId) {
      try {
        plan = await bloc.fetchPlanDetail(planId);
      } catch (e) {
        if (!bloc.isClosed) {
          bloc.reportError(e, '加载计划详情失败');
        }
        return;
      }
      if (plan == null) {
        if (!bloc.isClosed) {
          bloc.reportError('未连接到 Hub', '加载计划详情失败');
        }
        return;
      }
    }
    if (!context.mounted || bloc.isClosed) return;
    await confirmAndAcceptPlan(context, plan);
  } finally {
    inFlight.remove(planId);
  }
}
