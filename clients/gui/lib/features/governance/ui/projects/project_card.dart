import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/theme/app_visual_tokens.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/role_avatar.dart';
import '../../../../core/platform/system_fonts.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Read-only card displaying a configured project and quick actions.
class ProjectCard extends StatelessWidget {
  final ProjectView project;
  final String? ownerAvatar;
  final int hookCount;
  final bool isAdmin;
  final VoidCallback onStartChat;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback? onManageHooks;

  const ProjectCard({
    super.key,
    required this.project,
    required this.ownerAvatar,
    this.hookCount = 0,
    required this.isAdmin,
    required this.onStartChat,
    required this.onEdit,
    required this.onDelete,
    this.onManageHooks,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? context.visualTokens.panel
            : context.visualTokens.canvas,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusCard),
        border: Border.all(color: context.visualTokens.borderSubtle),
      ),
      key: Key('shell.projects.card.${project.name}'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  project.isGit ? LucideIcons.gitBranch : LucideIcons.folder,
                  size: 16,
                  color: theme.colors.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        project.name,
                        style: theme.typography.body.sm.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      SaBadge.custom(
                        variant: SaBadgeVariant.outline,
                        child: Text('@${project.name}'),
                      ),
                      SaBadge.custom(
                        variant: SaBadgeVariant.neutral,
                        child: Text(project.isGit ? '远程 Git 仓库' : '本地目录'),
                      ),
                      if (project.isLocal)
                        SaBadge.custom(
                          key: Key(
                            'shell.projects.isolationBadge.${project.name}',
                          ),
                          variant: SaBadgeVariant.outline,
                          child: Text(
                            project.isolation == 'direct'
                                ? '直接编辑'
                                : 'Worktree 隔离',
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                SaButton.custom(
                  key: Key('shell.projects.chat.${project.name}'),
                  variant: SaButtonVariant.ghost,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: onStartChat,
                  child: const Text('去对话'),
                ),
                if (isAdmin) ...[
                  const SizedBox(width: 4),
                  SaButton.custom(
                    key: Key('shell.projects.edit.${project.name}'),
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: onEdit,
                    child: const Text('编辑'),
                  ),
                  SaButton.custom(
                    key: Key('shell.projects.delete.${project.name}'),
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
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: context.visualTokens.sidebar,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
              ),
              child: Row(
                children: [
                  Icon(
                    project.isGit
                        ? LucideIcons.gitBranch
                        : LucideIcons.folderOpen,
                    size: 13,
                    color: theme.colors.mutedForeground,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${project.location}${project.branch != null ? ' · 分支：${project.branch}' : ''}',
                      style: buildMonoTextStyle(
                        base: theme.typography.body.xs,
                        color: theme.colors.mutedForeground,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            KeyedSubtree(
              key: Key('shell.projects.owner.${project.name}'),
              child: project.ownerRole != null
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        RoleAvatar(
                          roleName: project.ownerRole!,
                          avatar: ownerAvatar,
                          size: 16,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '项目负责人：${project.ownerRole!}（相关对话优先处理）',
                          style: theme.typography.body.xs.copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    )
                  : Text(
                      '项目负责人：$projectOwnerUnassignedLabel',
                      style: theme.typography.body.xs.copyWith(
                        color: theme.colors.mutedForeground,
                      ),
                    ),
            ),
            if (hookCount > 0 || (isAdmin && onManageHooks != null)) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Icon(
                    LucideIcons.webhook,
                    size: 13,
                    color: theme.colors.mutedForeground,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    hookCount > 0
                        ? '已绑定 $hookCount 个生命周期 Hook'
                        : '暂未绑定生命周期 Hook',
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                  if (isAdmin && onManageHooks != null) ...[
                    const SizedBox(width: 8),
                    SaButton.custom(
                      key: Key('shell.projects.addHook.${project.name}'),
                      variant: SaButtonVariant.ghost,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPressed: onManageHooks,
                      child: const Text('+ 添加 Hook'),
                    ),
                  ],
                ],
              ),
            ],
            if (project.description != null) ...[
              const SizedBox(height: 10),
              Text(
                project.description!,
                style: theme.typography.body.xs.copyWith(
                  height: 1.6,
                  color: context.visualTokens.textSecondary,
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
