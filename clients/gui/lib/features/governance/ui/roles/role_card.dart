import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/theme/app_visual_tokens.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/role_avatar.dart';
import '../shared/thinking_level_options.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Display labels for role collaboration modes.
const Map<String, String> kRoleCollabLabels = <String, String>{
  'solo': '独立完成',
  'delegate': '委派协同',
  'review': '完成后送审',
};

/// Display labels for role model providers.
const Map<String, String> kRoleProviderLabels = <String, String>{
  'anthropic': 'Anthropic（Claude）',
  'openai': 'OpenAI（GPT / Codex）',
  'google': 'Google（Gemini）',
  'ollama': 'Ollama（本地模型）',
};

/// Returns the localized collaboration label, falling back to the raw mode key.
String roleCollaborationLabel(String mode) => kRoleCollabLabels[mode] ?? mode;

/// Returns the localized provider label, falling back to the raw provider key.
String roleProviderLabel(String provider) =>
    kRoleProviderLabels[provider] ?? provider;

/// Read-only card displaying a configured team role and admin actions.
class RoleCard extends StatelessWidget {
  final RoleView role;
  final bool isAdmin;
  final bool grouped;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const RoleCard({
    super.key,
    required this.role,
    required this.isAdmin,
    this.grouped = false,
    required this.onEdit,
    required this.onDelete,
  });

  List<String> _metaChips() {
    return <String>[
      if (role.workers.isEmpty)
        '执行方式：角色独立执行'
      else
        '执行器：${role.workers.join("、")}',
      if (role.skills.isNotEmpty) '绑定技能：${role.skills.join("、")}',
      '调度模型：${roleProviderLabel(role.providerName)} / ${role.modelId}',
      if (role.thinkingLevel != null && role.thinkingLevel!.isNotEmpty)
        '思考强度：${thinkingLevelLabel(role.thinkingLevel!)}',
      if (role.maxRework != null) '最多返工 ${role.maxRework} 次',
      if (role.workers.isNotEmpty &&
          (role.leadFirstAnswer != null || role.maxLeadAnswers != null))
        role.leadFirstAnswer == false
            ? '提问直达人工'
            : '优先解惑（最多 ${role.maxLeadAnswers ?? 2} 次）',
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final t = context.saTokens;
    return Container(
      decoration: grouped
          ? null
          : BoxDecoration(
              color: t.surface,
              borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
              border: Border.all(color: t.outlineVariant),
            ),
      key: Key('shell.roles.card.${role.name}'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                RoleAvatar(roleName: role.name, avatar: role.avatar, size: 28),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    role.name,
                    style: theme.typography.body.sm.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                SaBadge.custom(
                  variant: SaBadgeVariant.neutral,
                  child: Text(roleCollaborationLabel(role.collaboration)),
                ),
                if (isAdmin) ...[
                  const SizedBox(width: 4),
                  SaButton.custom(
                    key: Key('shell.roles.edit.${role.name}'),
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: onEdit,
                    child: const Text('编辑'),
                  ),
                  SaButton.custom(
                    key: Key('shell.roles.delete.${role.name}'),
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
                for (final label in _metaChips()) MetaInfoChip(label: label),
              ],
            ),
            if (role.prompt.trim().isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                role.prompt.trim(),
                style: theme.typography.body.xs.copyWith(
                  height: 1.6,
                  color: tokens.textSecondary,
                ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
