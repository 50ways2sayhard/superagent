import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../../../../core/theme/app_visual_tokens.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../shared/thinking_level_options.dart';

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

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final details = <String>[
      '模型服务：${profile.providerName}（${executorProviderKindLabel(profile.providerKind)}）${profile.model != null && profile.model!.isNotEmpty ? ' / ${profile.model}' : ''}',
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
                        child: Text(executorAgentLabel(profile.agent)),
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
                for (final detail in details) MetaInfoChip(label: detail),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
