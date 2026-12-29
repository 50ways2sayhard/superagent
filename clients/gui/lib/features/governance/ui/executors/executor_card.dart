import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../../../../core/theme/app_visual_tokens.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../shared/thinking_level_options.dart';

/// Display labels for local executor agent adapters.
const Map<String, String> kExecutorAgentLabels = <String, String>{
  'claude_code': 'Claude Code',
  'codex': 'Codex CLI',
  'pi': 'pi Agent',
};

/// Display labels for executor provider data-safety kinds.
const Map<String, String> kExecutorProviderKindLabels = <String, String>{
  'approved_saas': '受信任云端 SaaS（approved_saas）',
  'private': '私有部署（private）',
  'local': '本机模型（local）',
  'any': '任意服务（any）',
};

/// Display labels for Claude Code permission modes.
const Map<String, String> kClaudePermissionModeLabels = <String, String>{
  'default': 'default（默认询问）',
  'acceptEdits': 'acceptEdits（自动允许编辑）',
  'plan': 'plan（仅规划 / 只读）',
  'auto': 'auto（自动模式）',
  'dontAsk': 'dontAsk（拒绝需确认工具）',
  'bypassPermissions': 'bypassPermissions（跳过所有审批）',
};

/// Display labels for Codex sandbox policies.
const Map<String, String> kCodexSandboxPolicyLabels = <String, String>{
  'read-only': 'read-only（只读）',
  'workspace-write': 'workspace-write（仅工作区可写）',
  'danger-full-access': 'danger-full-access（完全访问）',
};

bool isDangerousPermissionMode(String? mode) => mode == 'bypassPermissions';

bool isDangerousSandboxPolicy(String? policy) => policy == 'danger-full-access';

/// Read-only card displaying a configured local executor (`workers.yaml` profile).
class ExecutorCard extends StatelessWidget {
  final FleetProfileView profile;
  final bool isAdmin;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const ExecutorCard({
    super.key,
    required this.profile,
    required this.isAdmin,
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
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: tokens.alertBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            FLucideIcons.shieldAlert,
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

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final permissionChip = _buildPermissionChip(context);
    final details = <String>[
      '模型服务：${profile.providerName} (${profile.providerKind})${profile.model != null && profile.model!.isNotEmpty ? ' / ${profile.model}' : ''}',
      if (profile.effort != null && profile.effort!.isNotEmpty)
        '思考强度：${thinkingLevelLabel(profile.effort!)}',
      if (profile.satisfies.isNotEmpty) '适用能力：${profile.satisfies.join("、")}',
      if (profile.capabilities.isNotEmpty)
        '声明权限：${profile.capabilities.join("、")}',
      if (profile.piProvider != null && profile.piProvider!.isNotEmpty)
        'pi 服务：${profile.piProvider}',
      if (profile.bin != null && profile.bin!.isNotEmpty) '命令路径：${profile.bin}',
      if (profile.args.isNotEmpty) '附加参数：${profile.args.join(" ")}',
    ];

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? context.visualTokens.panel
            : context.visualTokens.canvas,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.visualTokens.borderSubtle),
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
                      FBadge(
                        variant: FBadgeVariant.secondary,
                        child: Text(profile.agent),
                      ),
                    ],
                  ),
                ),
                if (isAdmin) ...[
                  const SizedBox(width: 4),
                  FButton(
                    key: Key('shell.executors.edit.${profile.id}'),
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: onEdit,
                    child: const Text('编辑'),
                  ),
                  FButton(
                    key: Key('shell.executors.delete.${profile.id}'),
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: onDelete,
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
              ],
            ),
          ],
        ),
      ),
    );
  }
}
