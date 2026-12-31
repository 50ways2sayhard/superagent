import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/platform/system_fonts.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/ui_labels.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/focusable_interactive_control.dart';

/// Collapsible Server Logs drawer anchored to the bottom of the Preview tab.
class ServerLogsDrawer extends StatelessWidget {
  final bool open;
  final List<PreviewLogEntryView> logs;
  final String? serverFilter;
  final int runningCount;
  final String? monoFontFamily;
  final double monoFontSize;
  final VoidCallback onToggle;
  final VoidCallback onClear;

  const ServerLogsDrawer({
    super.key,
    required this.open,
    required this.logs,
    this.serverFilter,
    required this.runningCount,
    this.monoFontFamily,
    this.monoFontSize = 11.5,
    required this.onToggle,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    final filtered = serverFilter == null
        ? logs
        : logs.where((e) => e.server == serverFilter).toList();

    return Container(
      key: const Key('preview.logs.drawer'),
      decoration: BoxDecoration(
        color: tokens.codeHeader,
        border: Border(top: BorderSide(color: tokens.hairline)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: FocusableInteractiveControl(
                  key: const Key('preview.logs.toggle'),
                  button: true,
                  semanticLabel: open ? '收起服务日志' : '展开服务日志',
                  onTap: onToggle,
                  builder: (ctx, hovered, _) => Container(
                    height: 32,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    color: hovered ? tokens.hover : Colors.transparent,
                    child: Row(
                      children: [
                        Icon(
                          LucideIcons.terminal,
                          size: 13,
                          color: tokens.textSecondary,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          previewServerLogsLabel,
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: tokens.textPrimary,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: runningCount > 0
                                ? tokens.statusSuccessSurface
                                : tokens.softCard,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusXs,
                            ),
                          ),
                          child: Text(
                            formatPreviewLogLineCount(filtered.length),
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 10,
                              color: runningCount > 0
                                  ? tokens.statusSuccess
                                  : tokens.textTertiary,
                            ),
                          ),
                        ),
                        const Spacer(),
                        Icon(
                          open
                              ? LucideIcons.chevronDown
                              : LucideIcons.chevronUp,
                          size: 13,
                          color: tokens.textSecondary,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (open && filtered.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: AppIconButton.compact(
                    key: const Key('preview.logs.clear'),
                    semanticLabel: '清空日志',
                    tooltip: '清空日志',
                    onPress: onClear,
                    child: Icon(
                      LucideIcons.trash2,
                      size: 12,
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
            ],
          ),
          if (open)
            Container(
              key: const Key('preview.logs.content'),
              height: 196,
              color: tokens.codeBg,
              child: filtered.isEmpty
                  ? Center(
                      child: Text(
                        '暂无服务日志输出',
                        style: theme.typography.body.xs.copyWith(
                          color: tokens.textTertiary,
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      itemCount: filtered.length,
                      itemBuilder: (ctx, index) {
                        final entry = filtered[index];
                        final isErr = entry.stream == 'stderr';
                        final isSys = entry.stream == 'system';
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Text.rich(
                            TextSpan(
                              style: buildMonoTextStyle(
                                fontFamilyOverride: monoFontFamily,
                                fontSize: monoFontSize.clamp(10.0, 13.0),
                                height: 1.4,
                                color: isErr
                                    ? tokens.dangerText
                                    : isSys
                                    ? tokens.statusInfo
                                    : tokens.textPrimary,
                              ),
                              children: [
                                TextSpan(
                                  text: '[${entry.server}] ',
                                  style: TextStyle(
                                    color: tokens.textTertiary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                TextSpan(text: entry.line),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
        ],
      ),
    );
  }
}
