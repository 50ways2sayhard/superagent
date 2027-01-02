import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../../shell/ui/ui_action_coordinator.dart';

class UiActionChipBar extends StatelessWidget {
  final int messageId;
  final List<UiActionLink> links;

  const UiActionChipBar({
    super.key,
    required this.messageId,
    required this.links,
  });

  IconData _iconFor(String kind) => switch (kind) {
    'open_file' => LucideIcons.fileCode,
    'open_directory' => LucideIcons.folderOpen,
    'open_diff' => LucideIcons.fileDiff,
    'open_terminal' => LucideIcons.terminal,
    'open_preview' => LucideIcons.globe,
    'open_ticket' => LucideIcons.ticket,
    'open_plan' => LucideIcons.listChecks,
    'navigate' => LucideIcons.compass,
    _ => LucideIcons.arrowUpRight,
  };

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (var i = 0; i < links.length; i++)
          FocusableInteractiveControl(
            key: Key('shell.conversation.uiLink.$messageId.$i'),
            onTap: () {
              final width = MediaQuery.sizeOf(context).width;
              UiActionCoordinator.dispatch(
                context,
                links[i].toEvent(actionId: 'chip-$messageId-$i'),
                sizeClass: WindowSizeClass.fromWidth(width),
              );
            },
            semanticLabel: links[i].label,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: links[i].kind == 'open_preview'
                    ? tokens.statusSuccessSurface
                    : tokens.card,
                border: Border.all(
                  color: links[i].kind == 'open_preview'
                      ? tokens.statusSuccessBorder
                      : tokens.borderSubtle,
                ),
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _iconFor(links[i].kind),
                    size: 12,
                    color: links[i].kind == 'open_preview'
                        ? tokens.statusSuccess
                        : theme.colors.primary,
                  ),
                  const SizedBox(width: 5),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 260),
                    child: Text(
                      links[i].label,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.body.xs.copyWith(
                        color: links[i].kind == 'open_preview'
                            ? tokens.statusSuccess
                            : theme.colors.foreground,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
