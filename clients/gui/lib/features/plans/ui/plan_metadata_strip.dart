import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/role_avatar.dart';
import '../../governance/state/governance_bloc.dart';
import '../../tickets/ui/shared/ticket_actions.dart';

/// Compact expandable metadata strip displayed at the top of `PlanDetailPane`,
/// consolidating plan identity, orchestrator/participating roles, source
/// ticket link, and active watches/wakeups.
class PlanMetadataStrip extends StatelessWidget {
  final PlanDetailView plan;
  final GovernanceState gov;

  const PlanMetadataStrip({super.key, required this.plan, required this.gov});

  void _copyMention(BuildContext context, String slug) {
    Clipboard.setData(ClipboardData(text: '@plan:$slug'));
    ActionToastScope.maybeOf(context)?.showInfo('已复制 @plan:$slug');
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final project = plan.project?.trim();
    final orchestratorRole = plan.orchestratorRole?.trim();
    final sourceTicketId = plan.planningTicketId?.trim();
    final planIdStr = '${plan.id}';

    // Hoist filtered lists before any `for` loop (Dart 3.13.7 AOT LICM guard).
    final activeWatches = gov.watches
        .where(
          (w) =>
              w.ownerKind == 'plan' &&
              w.ownerId == planIdStr &&
              w.status == 'active',
        )
        .toList();
    final pendingWakeups = gov.wakeups
        .where(
          (w) =>
              w.ownerKind == 'plan' &&
              w.ownerId == planIdStr &&
              w.status == 'pending',
        )
        .toList();

    return Container(
      key: const Key('plans.detail.metaStrip'),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      decoration: BoxDecoration(
        color: tokens.panel,
        border: Border(bottom: BorderSide(color: tokens.hairline)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // Copyable @plan:<slug> chip
              Material(
                type: MaterialType.transparency,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const Key('plans.detail.copyMention'),
                  onTap: () => _copyMention(context, plan.slug),
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                  child: MinTargetBox(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.softCard,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusXs,
                        ),
                        border: Border.all(color: tokens.borderSubtle),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '@plan:${plan.slug}',
                            style: theme.typography.body.xs.copyWith(
                              fontFamily: 'monospace',
                              fontSize: 11,
                              color: tokens.textPrimary,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            FLucideIcons.copy,
                            size: 11,
                            color: tokens.textTertiary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Text(
                'v${plan.version}',
                style: theme.typography.body.xs.copyWith(
                  fontSize: 11.5,
                  color: tokens.textTertiary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (project != null && project.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.softCard,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusXs,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        FLucideIcons.folderGit2,
                        size: 11,
                        color: tokens.textTertiary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        project,
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11.5,
                          color: tokens.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              if (orchestratorRole != null && orchestratorRole.isNotEmpty)
                Container(
                  key: const Key('plans.detail.orchestratorRole'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.softCard,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusXs,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      RoleAvatar(
                        roleName: orchestratorRole,
                        avatar: gov.avatarForRole(orchestratorRole),
                        size: 14,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '编排',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11,
                          color: tokens.textTertiary,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        orchestratorRole,
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11.5,
                          color: tokens.textPrimary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              if (sourceTicketId != null && sourceTicketId.isNotEmpty)
                Material(
                  type: MaterialType.transparency,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    key: const Key('plans.detail.sourceTicketLink'),
                    onTap: () =>
                        openTicketInRightPanel(context, sourceTicketId),
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusXs,
                    ),
                    child: MinTargetBox(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.softCard,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusXs,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              FLucideIcons.ticket,
                              size: 11,
                              color: tokens.link,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '来源',
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 11,
                                color: tokens.textTertiary,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              sourceTicketId,
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 11.5,
                                color: tokens.link,
                                fontWeight: FontWeight.w500,
                                decoration: TextDecoration.underline,
                                decorationColor: tokens.link,
                              ),
                            ),
                            const SizedBox(width: 3),
                            Icon(
                              FLucideIcons.arrowUpRight,
                              size: 11,
                              color: tokens.link,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          if (plan.roleDetails.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final r in plan.roleDetails)
                  () {
                    final roleView = gov.roles
                        .where((x) => x.name == r.role)
                        .firstOrNull;
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.canvas,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: tokens.hairline),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          RoleAvatar(
                            roleName: r.role,
                            avatar: roleView?.avatar,
                            size: 16,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '@${r.role}',
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: tokens.textPrimary,
                            ),
                          ),
                          if (r.isAuthor) ...[
                            const SizedBox(width: 5),
                            _smallTag(theme, '起草计划'),
                          ],
                          if (r.isExecutor) ...[
                            const SizedBox(width: 4),
                            _smallTag(theme, '执行任务'),
                          ],
                          if (r.tasks.isNotEmpty) ...[
                            const SizedBox(width: 5),
                            Text(
                              '${r.tasks.length} 任务',
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 10.5,
                                color: tokens.textTertiary,
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  }(),
              ],
            ),
          ],
          if (activeWatches.isNotEmpty || pendingWakeups.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              key: Key('plans.detail.watches.${plan.id}'),
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final w in activeWatches)
                  _watchChip(
                    context,
                    icon: FLucideIcons.bellRing,
                    label: '监听: ${w.label}',
                    cancelKey: Key('plans.detail.cancelWatch.${w.id}'),
                    onCancel: () => context.read<GovernanceBloc>().add(
                      GovernanceWatchCancelled(id: w.id, kind: 'watch'),
                    ),
                  ),
                for (final wu in pendingWakeups)
                  _watchChip(
                    context,
                    icon: FLucideIcons.clock,
                    label: '复查: ${wu.wakeKey}',
                    cancelKey: Key('plans.detail.cancelWakeup.${wu.id}'),
                    onCancel: () => context.read<GovernanceBloc>().add(
                      GovernanceWatchCancelled(id: wu.id, kind: 'wakeup'),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _watchChip(
    BuildContext context, {
    required IconData icon,
    required String label,
    required Key cancelKey,
    required VoidCallback onCancel,
  }) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Container(
      padding: const EdgeInsets.only(left: 7, right: 2),
      decoration: BoxDecoration(
        color: tokens.hover,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: tokens.textSecondary),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.typography.body.xs.copyWith(
                fontSize: 11,
                color: tokens.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: 2),
          FocusableInteractiveControl(
            key: cancelKey,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            semanticLabel: '取消',
            onTap: onCancel,
            child: MinTargetBox(
              child: Icon(FLucideIcons.x, size: 12, color: tokens.textTertiary),
            ),
          ),
        ],
      ),
    );
  }

  Widget _smallTag(FThemeData theme, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: theme.colors.secondary,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: theme.typography.body.xs.copyWith(fontSize: 10),
      ),
    );
  }
}
