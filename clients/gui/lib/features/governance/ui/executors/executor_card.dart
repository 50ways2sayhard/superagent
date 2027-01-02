import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/theme/app_visual_tokens.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../shared/thinking_level_options.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Read-only card displaying a configured local executor (`workers.yaml` profile).
class ExecutorCard extends StatelessWidget {
  final FleetProfileView profile;
  final bool isAdmin;
  final bool grouped;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const ExecutorCard({
    super.key,
    required this.profile,
    required this.isAdmin,
    this.grouped = false,
    required this.onEdit,
    required this.onDelete,
  });

  Widget? _buildPermissionChip(BuildContext context) {
    final tokens = context.visualTokens;
    String? label;
    var dangerous = false;
    if (profile.permissionMode != null && profile.permissionMode!.isNotEmpty) {
      label = '权限模式：${profile.permissionMode}';
      dangerous = isDangerousPermissionMode(profile.permissionMode);
    } else if (profile.sandboxPolicy != null &&
        profile.sandboxPolicy!.isNotEmpty) {
      label = '沙箱策略：${profile.sandboxPolicy}';
      dangerous = isDangerousSandboxPolicy(profile.sandboxPolicy);
    }
    if (label == null) return null;
    if (!dangerous) {
      return KeyedSubtree(
        key: Key('shell.executors.permissionChip.${profile.id}'),
        child: MetaInfoChip(label: label),
      );
    }
    return Container(
      key: Key('shell.executors.permissionChip.${profile.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: tokens.dangerSurface,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        border: Border.all(color: tokens.alertBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            LucideIcons.shieldAlert,
            key: Key('shell.executors.permissionWarning.${profile.id}'),
            size: 12,
            color: tokens.dangerText,
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: tokens.dangerText,
            ),
          ),
        ],
      ),
    );
  }

  Widget? _buildLegacyBudgetChip(BuildContext context) {
    final maxCostUsd = profile.maxCostUsd;
    if (maxCostUsd == null || agentSupportsMaxCostUsd(profile.agent)) {
      return null;
    }
    final tokens = context.visualTokens;
    final agentName = profile.agent == 'codex'
        ? 'Codex'
        : executorAgentLabel(profile.agent);
    final label = '费用上限：\$${formatBudgetUsd(maxCostUsd)}（$agentName 未生效）';
    return Container(
      key: Key('shell.executors.legacyBudgetChip.${profile.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: tokens.statusWarningSurface,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        border: Border.all(color: tokens.statusWarningBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            LucideIcons.triangleAlert,
            key: Key('shell.executors.legacyBudgetWarning.${profile.id}'),
            size: 12,
            color: tokens.statusWarning,
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: tokens.statusWarning,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final permissionChip = _buildPermissionChip(context);
    final legacyBudgetChip = _buildLegacyBudgetChip(context);
    final details = <String>[
      '模型服务：${profile.providerName}（${executorProviderKindLabel(profile.providerKind)}）${profile.model != null && profile.model!.isNotEmpty ? ' / ${profile.model}' : ''}',
      if (profile.effort != null && profile.effort!.isNotEmpty)
        '思考强度：${thinkingLevelLabel(profile.effort!)}',
      if (profile.maxConcurrent != null) '最大并发：${profile.maxConcurrent}',
      if (profile.maxCostUsd != null && agentSupportsMaxCostUsd(profile.agent))
        '费用上限：\$${formatBudgetUsd(profile.maxCostUsd!)}',
      if (profile.maxTurns != null) '最大轮次：${profile.maxTurns}',
      if (profile.env.isNotEmpty) '环境变量：${profile.env.length} 项',
      if (profile.satisfies.isNotEmpty) '适用能力：${profile.satisfies.join("、")}',
      if (profile.capabilities.isNotEmpty)
        '声明权限：${profile.capabilities.join("、")}',
      if (profile.piProvider != null && profile.piProvider!.isNotEmpty)
        'pi 服务：${profile.piProvider}',
      if (profile.bin != null && profile.bin!.isNotEmpty) '命令路径：${profile.bin}',
      if (profile.args.isNotEmpty) '附加参数：${profile.args.join(" ")}',
    ];

    final t = context.saTokens;
    return Container(
      decoration: grouped
          ? null
          : BoxDecoration(
              color: t.surface,
              borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
              border: Border.all(color: t.outlineVariant),
            ),
      key: Key('shell.executors.card.${profile.id}'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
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
                        profile.id,
                        style: theme.typography.body.sm.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      SaBadge.custom(
                        variant: SaBadgeVariant.neutral,
                        child: Text(executorAgentLabel(profile.agent)),
                      ),
                    ],
                  ),
                ),
                if (isAdmin) ...[
                  const SizedBox(width: 4),
                  SaButton.custom(
                    key: Key('shell.executors.edit.${profile.id}'),
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: onEdit,
                    child: const Text('编辑'),
                  ),
                  SaButton.custom(
                    key: Key('shell.executors.delete.${profile.id}'),
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: onDelete,
                    child: Text(
                      '删除',
                      style: TextStyle(color: theme.colors.destructive),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                ?permissionChip,
                for (final detail in details) MetaInfoChip(label: detail),
                ?legacyBudgetChip,
              ],
            ),
          ],
        ),
      ),
    );
  }
}
