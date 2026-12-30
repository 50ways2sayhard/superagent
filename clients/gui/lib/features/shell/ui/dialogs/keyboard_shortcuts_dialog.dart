import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter/services.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/board_shortcut_isolation_scope.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../../core/widgets/shortcut_keycap.dart';

/// Opens the keyboard shortcuts cheat sheet dialog (`Cmd/Ctrl+/`).
Future<void> showKeyboardShortcutsDialog(
  BuildContext context, {
  bool canCreateTerminal = true,
}) async {
  await showFDialog<void>(
    context: context,
    builder: (dialogCtx, style, animation) => KeyboardShortcutsDialog(
      style: style,
      animation: animation,
      canCreateTerminal: canCreateTerminal,
    ),
  );
}

class _ShortcutEntry {
  final String label;
  final String keys;

  const _ShortcutEntry(this.label, this.keys);
}

class _ShortcutSection {
  final String title;
  final List<_ShortcutEntry> entries;

  const _ShortcutSection(this.title, this.entries);
}

/// Modal cheat sheet listing global shell, command palette, and board triage
/// keyboard shortcuts.
class KeyboardShortcutsDialog extends StatefulWidget {
  final FDialogStyle style;
  final Animation<double> animation;
  final bool canCreateTerminal;

  const KeyboardShortcutsDialog({
    super.key,
    required this.style,
    required this.animation,
    this.canCreateTerminal = true,
  });

  @override
  State<KeyboardShortcutsDialog> createState() =>
      _KeyboardShortcutsDialogState();
}

class _KeyboardShortcutsDialogState extends State<KeyboardShortcutsDialog> {
  final FocusNode _dialogFocusNode = FocusNode(
    debugLabel: 'shell.shortcutsDialog.focus',
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _dialogFocusNode.canRequestFocus) {
        _dialogFocusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _dialogFocusNode.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final hw = HardwareKeyboard.instance;
    if (key == LogicalKeyboardKey.slash &&
        (hw.isMetaPressed || hw.isControlPressed)) {
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  List<_ShortcutSection> _sectionsFor(BuildContext context) {
    final isMac = isMacOsShortcutPlatform(context);
    String mod(String mac, String other) => isMac ? mac : other;
    return [
      _ShortcutSection('全局快捷键', [
        _ShortcutEntry('打开命令面板 / 快速搜索', mod('⌘ K', 'Ctrl + K')),
        _ShortcutEntry('切换右侧工作区', mod('⌘ ⌥ B', 'Ctrl + Alt + B')),
        if (widget.canCreateTerminal)
          _ShortcutEntry('新建终端标签', mod('⌘ J', 'Ctrl + J')),
        _ShortcutEntry('聚焦主会话输入框', mod('⌘ L', 'Ctrl + L')),
        _ShortcutEntry('切换左侧边栏', mod('⌘ \\', 'Ctrl + \\')),
        _ShortcutEntry('打开设置', mod('⌘ ,', 'Ctrl + ,')),
        _ShortcutEntry(
          '切换顶级视图（对话 / 工作 / 定时任务 / 记忆 / 健康与用量）',
          mod('⌘ 1–5', 'Ctrl + 1–5'),
        ),
        _ShortcutEntry('打开 / 关闭快捷键速查', mod('⌘ /', 'Ctrl + /')),
      ]),
      const _ShortcutSection('命令面板', [
        _ShortcutEntry('进入可执行命令模式', '>'),
        _ShortcutEntry('上下移动选项', '↑ / ↓'),
        _ShortcutEntry('执行选中命令或打开条目', 'Enter'),
        _ShortcutEntry('关闭面板', 'Esc'),
      ]),
      _ShortcutSection('看板批量处理', [
        _ShortcutEntry('勾选 / 取消勾选当前工单', 'X'),
        _ShortcutEntry('连续范围多选', 'Shift + 点击勾选框'),
        _ShortcutEntry('全选当前可见工单', mod('⌘ A', 'Ctrl + A')),
        _ShortcutEntry('清空当前多选', 'Esc'),
      ]),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final sections = _sectionsFor(context);
    final dialogConstraints = responsiveDialogConstraints(
      context,
      minWidth: 280,
      maxWidth: 560,
    );
    final bodyMaxHeight = responsiveDialogMaxHeight(
      context,
      maxHeight: 560,
      reservedHeight: 32,
    );

    final body = BoardShortcutIsolationScope(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: bodyMaxHeight),
        child: Focus(
          focusNode: _dialogFocusNode,
          autofocus: true,
          onKeyEvent: _handleKeyEvent,
          child: Column(
            key: const Key('shell.shortcutsDialog'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    FLucideIcons.keyboard,
                    size: 16,
                    color: tokens.textPrimary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SemanticHeading(
                      level: 2,
                      child: Text(
                        '快捷键速查',
                        style: theme.typography.body.md.copyWith(
                          fontWeight: FontWeight.w600,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ),
                  ),
                  AppIconButton(
                    key: const Key('shell.shortcutsDialog.close'),
                    semanticLabel: '关闭快捷键速查',
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    onPress: () => Navigator.of(context).maybePop(),
                    child: const Icon(FLucideIcons.x, size: 14),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(height: 1, color: tokens.hairline),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var s = 0; s < sections.length; s++) ...[
                        if (s > 0) const SizedBox(height: 14),
                        SemanticHeading(
                          level: 3,
                          child: Text(
                            sections[s].title,
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: tokens.textSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        for (final entry in sections[s].entries)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    entry.label,
                                    style: theme.typography.body.sm.copyWith(
                                      color: tokens.textPrimary,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                ShortcutKeycap(
                                  label: entry.keys,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 3,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              Container(height: 1, color: tokens.hairline),
              const SizedBox(height: 10),
              Text(
                '在右侧终端标签处于焦点时，单修饰键 Ctrl 快捷键会透传给终端；可使用 Ctrl+Shift 组合或命令面板。',
                style: theme.typography.body.xs.copyWith(
                  fontSize: 11,
                  color: tokens.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    return Semantics(
      role: SemanticsRole.dialog,
      container: true,
      explicitChildNodes: true,
      scopesRoute: true,
      namesRoute: true,
      label: '快捷键速查',
      child: FDialog(
        style: widget.style,
        animation: widget.animation,
        constraints: dialogConstraints,
        builder: (ctx, _) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
          child: body,
        ),
      ),
    );
  }
}
