import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import 'mcp_form_helpers.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Removes the row at [index] via [removeMcpKvRow] and schedules post-frame
/// disposal of its controllers so active [SaTextField] widgets never read a
/// disposed controller during rebuild.
void removeMcpKvRowDeferred(
  List<McpKvRow> rows,
  int index,
  String prefix,
  Set<String> clearSecrets,
) {
  final removed = removeMcpKvRow(rows, index, prefix, clearSecrets);
  WidgetsBinding.instance.addPostFrameCallback((_) => removed.dispose());
}

/// Stateless key-value row editor shared by MCP editor dialog and detail view.
class McpKvEditorSection extends StatelessWidget {
  final String keyPrefix;
  final String title;
  final bool isStdio;
  final List<McpKvRow> rows;
  final VoidCallback onAdd;
  final ValueChanged<int> onRemove;
  final double? subtitleFontSize;

  const McpKvEditorSection({
    super.key,
    required this.keyPrefix,
    required this.title,
    required this.isStdio,
    required this.rows,
    required this.onAdd,
    required this.onRemove,
    this.subtitleFontSize,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Text(
              title,
              style: theme.typography.body.sm.copyWith(
                fontWeight: FontWeight.w500,
                color: tokens.textPrimary,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '已保存值留空保持不变',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.typography.body.xs.copyWith(
                  color: tokens.textTertiary,
                  fontSize: subtitleFontSize,
                ),
              ),
            ),
            SaButton.custom(
              key: Key('$keyPrefix.addKv'),
              variant: SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: onAdd,
              leading: const Icon(LucideIcons.plus, size: 11),
              child: const Text('添加'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (rows.isEmpty)
          Text(
            isStdio ? '暂无环境变量，按需点击右上角「添加」。' : '暂无请求头，按需点击右上角「添加」。',
            style: theme.typography.body.xs.copyWith(
              color: tokens.textTertiary,
            ),
          )
        else
          for (var i = 0; i < rows.length; i++)
            Padding(
              padding: EdgeInsets.only(bottom: i == rows.length - 1 ? 0 : 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    flex: 4,
                    child: Semantics(
                      label: isStdio ? '环境变量名 ${i + 1}' : '请求头名 ${i + 1}',
                      child: SaTextField(
                        key: Key('$keyPrefix.kvKey.$i'),
                        controller: rows[i].keyCtrl,
                        hint: isStdio ? 'GITLAB_HOST' : 'Authorization',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 5,
                    child: Semantics(
                      label: isStdio ? '环境变量值 ${i + 1}' : '请求头值 ${i + 1}',
                      child: SaTextField(
                        key: Key('$keyPrefix.kvVal.$i'),
                        controller: rows[i].valueCtrl,
                        hint: rows[i].originalSavedKey != null
                            ? '已保存 (${rows[i].hint ?? '••••'})，留空不变'
                            : '值',
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  AppIconButton(
                    key: Key('$keyPrefix.kvRemove.$i'),
                    semanticLabel: '删除键值行',
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    onPress: () => onRemove(i),
                    child: Icon(
                      LucideIcons.trash2,
                      size: 13,
                      color: tokens.textTertiary,
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}

/// Stateless collapsible advanced MCP settings section shared by MCP editor
/// dialog and detail view.
class McpAdvancedSettingsSection extends StatelessWidget {
  final String keyPrefix;
  final bool expanded;
  final VoidCallback onToggle;
  final TextEditingController allowedToolsCtrl;
  final TextEditingController blockedToolsCtrl;
  final TextEditingController timeoutCtrl;
  final VoidCallback onFieldChanged;
  final bool wrapInSoftCard;
  final double fieldSpacing;
  final double? timeoutWidth;
  final bool includeFieldKeys;

  const McpAdvancedSettingsSection({
    super.key,
    required this.keyPrefix,
    required this.expanded,
    required this.onToggle,
    required this.allowedToolsCtrl,
    required this.blockedToolsCtrl,
    required this.timeoutCtrl,
    required this.onFieldChanged,
    this.wrapInSoftCard = false,
    this.fieldSpacing = 12,
    this.timeoutWidth,
    this.includeFieldKeys = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final timeoutField = SaTextField(
      key: includeFieldKeys ? Key('$keyPrefix.timeout') : null,
      controller: timeoutCtrl,
      onChanged: (_) => onFieldChanged(),
      labelWidget: const Text('超时时间（毫秒）'),
      hint: '30000',
    );
    final fields = <Widget>[
      SaTextField(
        key: includeFieldKeys ? Key('$keyPrefix.allowedTools') : null,
        controller: allowedToolsCtrl,
        onChanged: (_) => onFieldChanged(),
        labelWidget: const Text('允许工具白名单'),
        hint: '留空允许全部；逗号分隔，支持 * 通配如 glab_mr_*',
        maxLines: 2,
      ),
      SizedBox(height: fieldSpacing),
      SaTextField(
        key: includeFieldKeys ? Key('$keyPrefix.blockedTools') : null,
        controller: blockedToolsCtrl,
        onChanged: (_) => onFieldChanged(),
        labelWidget: const Text('禁用工具黑名单'),
        hint: '例如：delete_*',
        maxLines: 1,
      ),
      SizedBox(height: fieldSpacing),
      if (timeoutWidth != null)
        SizedBox(width: timeoutWidth, child: timeoutField)
      else
        timeoutField,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        FocusableInteractiveControl(
          key: Key('$keyPrefix.advancedToggle'),
          button: true,
          expanded: expanded,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          onTap: onToggle,
          builder: (context, hovered, _) => Container(
            decoration: BoxDecoration(
              color: hovered ? tokens.hover : Colors.transparent,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
            ),
            padding: EdgeInsets.symmetric(
              horizontal: wrapInSoftCard ? 4 : 2,
              vertical: 8,
            ),
            child: Row(
              children: [
                AnimatedDisclosureChevron(
                  expanded: expanded,
                  size: 14,
                  color: tokens.textTertiary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    formatMcpAdvancedSummary(
                      allowedToolsText: allowedToolsCtrl.text,
                      blockedToolsText: blockedToolsCtrl.text,
                      timeoutText: timeoutCtrl.text,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.xs.copyWith(
                      fontWeight: FontWeight.w500,
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        AnimatedDisclosure(
          expanded: expanded,
          builder: (_) => wrapInSoftCard
              ? Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: tokens.softCard,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusMd,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: fields,
                    ),
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [const SizedBox(height: 8), ...fields],
                ),
        ),
      ],
    );
  }
}
