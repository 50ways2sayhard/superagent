import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../state/plans_bloc.dart';

/// Accepts [plan], passing straight through when no `plan.completed` Hooks are
/// enabled. Otherwise opens a preview dialog letting the user skip individual
/// Hooks or explicitly approve Agent-proposed custom commands.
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

  final checked = <String, bool>{
    for (final h in activeHooks) h.id: !h.requiresApproval,
  };

  final confirmed = await showFDialog<bool>(
    context: context,
    builder: (dialogCtx, style, animation) => FDialog(
      animation: animation,
      constraints: const BoxConstraints(maxWidth: 520, minWidth: 360),
      builder: (innerCtx, _) => StatefulBuilder(
        builder: (ctx, setState) {
          final theme = ctx.theme;
          final tokens = ctx.visualTokens;
          return Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '验收通过「${plan.title}」',
                  style: theme.typography.body.md.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '验收完成后将按顺序执行以下 Hook（可取消勾选跳过本次执行；Agent 提议的自定义命令默认不勾选，需确认后执行）：',
                          style: theme.typography.body.xs.copyWith(
                            color: theme.colors.mutedForeground,
                          ),
                        ),
                        const SizedBox(height: 10),
                        for (final h in activeHooks)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Container(
                              key: Key('plans.accept.hook.${h.id}'),
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: tokens.canvas,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: h.requiresApproval
                                      ? tokens.statusWarning.withValues(
                                          alpha: 0.6,
                                        )
                                      : tokens.borderSubtle,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: FCheckbox(
                                          value: checked[h.id] ?? false,
                                          label: Text(
                                            h.name,
                                            style: theme.typography.body.xs
                                                .copyWith(
                                                  fontWeight: FontWeight.w600,
                                                ),
                                          ),
                                          onChange: (v) =>
                                              setState(() => checked[h.id] = v),
                                        ),
                                      ),
                                      FBadge(
                                        variant: FBadgeVariant.secondary,
                                        child: Text(h.sourceScopeLabel),
                                      ),
                                      if (h.requiresApproval) ...[
                                        const SizedBox(width: 4),
                                        FBadge(
                                          variant: FBadgeVariant.destructive,
                                          child: const Text('Agent 提议 · 需确认'),
                                        ),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Padding(
                                    padding: const EdgeInsets.only(left: 26),
                                    child: Text(
                                      h.command,
                                      style: theme.typography.body.xs.copyWith(
                                        fontFamily: 'monospace',
                                        color: theme.colors.mutedForeground,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    FButton(
                      variant: FButtonVariant.outline,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () => Navigator.of(dialogCtx).pop(false),
                      child: const Text('取消'),
                    ),
                    const SizedBox(width: 8),
                    FButton(
                      key: const Key('plans.accept.confirm'),
                      variant: FButtonVariant.primary,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () => Navigator.of(dialogCtx).pop(true),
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
  );
  if (confirmed != true) return;
  final skipHookIds = activeHooks
      .where((h) => !(checked[h.id] ?? false))
      .map((h) => h.id)
      .toList();
  final approvedPlanHookIds = activeHooks
      .where((h) => h.requiresApproval && (checked[h.id] ?? false))
      .map((h) => h.id)
      .toList();
  bloc.add(
    PlanAccepted(
      plan.id,
      skipHookIds: skipHookIds,
      approvedPlanHookIds: approvedPlanHookIds,
    ),
  );
}
