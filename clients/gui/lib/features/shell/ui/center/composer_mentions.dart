import 'package:material_ui/material_ui.dart';

import '../../../../core/platform/system_fonts.dart';
import '../../../../core/theme/app_visual_tokens.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../connect/state/connection_bloc.dart';
import '../../../governance/state/governance_bloc.dart';
import 'project_mention.dart';
import '../../../../core/widgets/role_avatar.dart';
import '../../../../core/widgets/app_tooltip.dart';
import '../../../../core/widgets/completion_popup.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/live_status_region.dart';
import '../../../../core/widgets/search_result_status.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Removable chips for the contextual @project / @file mentions in the composer.
/// Role mentions are intentionally represented by the routing selector in the
/// composer's bottom toolbar instead of duplicating them here.
class ComposerContextChips extends StatelessWidget {
  const ComposerContextChips({
    super.key,
    required this.mentions,
    required this.onRemove,
    this.openTodoCount = 0,
    this.padding = const EdgeInsets.only(bottom: 8),
  });

  final ComposerContextMentions mentions;
  final void Function(ComposerMentionKind kind, String target) onRemove;
  final int openTodoCount;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final activeSlash = mentions.slashCommand != null
        ? builtinSlashCommandByName(mentions.slashCommand!)
        : null;
    final chips = <Widget>[
      if (activeSlash != null)
        _ContextChip(
          key: Key('shell.composer.chip.slash.${activeSlash.name}'),
          icon: _slashCommandIcon(activeSlash.id),
          label: activeSlash.chipLabel,
          tooltip: activeSlash.chipTooltip,
          onRemove: () =>
              onRemove(ComposerMentionKind.slashCommand, activeSlash.name),
        ),
      for (final s in mentions.skills)
        _ContextChip(
          key: Key('shell.composer.chip.skill.$s'),
          icon: LucideIcons.zap,
          label: '技能: $s',
          tooltip: '调用本地技能 /$s（点击移除）',
          onRemove: () => onRemove(ComposerMentionKind.skill, s),
        ),
      if (mentions.includeTodos)
        _ContextChip(
          key: const Key('shell.composer.chip.todos'),
          icon: LucideIcons.listTodo,
          label: openTodoCount > 0
              ? '@todos · $openTodoCount 项未完成'
              : '@todos · 全部完成',
          tooltip: '发送时自动附加当前工作区未完成待办（点击移除）',
          onRemove: () => onRemove(ComposerMentionKind.todos, 'todos'),
        ),
      for (final pl in mentions.plans)
        _ContextChip(
          key: Key('shell.composer.chip.plan.$pl'),
          icon: LucideIcons.listChecks,
          label: '计划: $pl',
          tooltip: '引用计划 @plan:$pl（点击移除）',
          onRemove: () => onRemove(ComposerMentionKind.plan, pl),
        ),
      for (final p in mentions.projects)
        _ContextChip(
          key: Key('shell.composer.chip.project.$p'),
          icon: LucideIcons.folderGit2,
          label: '项目: $p',
          tooltip: '关联项目 $p（点击移除）',
          onRemove: () => onRemove(ComposerMentionKind.project, p),
        ),
      for (final f in mentions.files)
        _ContextChip(
          key: Key('shell.composer.chip.file.$f'),
          icon: _isImageFilePath(f) ? LucideIcons.image : LucideIcons.fileText,
          label: _isImageFilePath(f)
              ? '图片: ${_fileBasename(f)}'
              : '文件: ${_fileBasename(f)}',
          tooltip: '$f（点击移除）',
          onRemove: () => onRemove(ComposerMentionKind.file, f),
        ),
    ];
    if (chips.isEmpty) {
      return const SizedBox.shrink();
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: padding,
        child: Wrap(
          key: const Key('shell.composer.contextChips'),
          spacing: 6,
          runSpacing: 6,
          children: chips,
        ),
      ),
    );
  }
}

IconData _slashCommandIcon(BuiltinSlashCommandId id) {
  return switch (id) {
    BuiltinSlashCommandId.plan => LucideIcons.listChecks,
    BuiltinSlashCommandId.compact => LucideIcons.minimize2,
    BuiltinSlashCommandId.rewind => LucideIcons.undo2,
    BuiltinSlashCommandId.branch => LucideIcons.gitBranch,
    BuiltinSlashCommandId.codeReview => LucideIcons.sparkles,
    BuiltinSlashCommandId.export => LucideIcons.download,
  };
}

bool _isImageFilePath(String rawPath) {
  final cleaned = rawPath.trim().toLowerCase();
  return RegExp(r'\.(png|jpe?g|gif|webp|heic|heif|svg|bmp)$').hasMatch(cleaned);
}

String _fileBasename(String rawPath) {
  final cleaned = rawPath.trim().replaceAll(RegExp(r'[/\\]+$'), '');
  if (cleaned.isEmpty) return rawPath;
  final parts = cleaned.split(RegExp(r'[/\\]+')).where((s) => s.isNotEmpty);
  return parts.isEmpty ? cleaned : parts.last;
}

class _ContextChip extends StatelessWidget {
  const _ContextChip({
    super.key,
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.onRemove,
  });

  final IconData icon;
  final String label;
  final String tooltip;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final chip = Container(
      padding: const EdgeInsets.only(left: 8, right: 2),
      decoration: BoxDecoration(
        color: theme.colors.secondary,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
        border: Border.all(color: context.visualTokens.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: theme.colors.primary),
          const SizedBox(width: 5),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 200),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.typography.body.xs.copyWith(
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
          const SizedBox(width: 2),
          FocusableInteractiveControl(
            onTap: onRemove,
            semanticLabel: '移除 $label',
            shape: BoxShape.circle,
            child: MinTargetBox(
              child: Icon(
                LucideIcons.x,
                size: 12,
                color: theme.colors.mutedForeground,
              ),
            ),
          ),
        ],
      ),
    );
    return AppTooltip(message: tooltip, child: chip);
  }
}

/// The @ autocomplete popup above the composer: header, file-search state and candidate rows.
class ComposerMentionPopup extends StatelessWidget {
  const ComposerMentionPopup({
    super.key,
    required this.conn,
    required this.gov,
    required this.candidates,
    required this.query,
    required this.selectedIndex,
    required this.searchingFiles,
    this.isSlashMode = false,
    this.fileSearchError,
    this.onRetryFileSearch,
    required this.scrollController,
    required this.itemKeyFor,
    required this.onSelect,
  });

  final HubConnectionState conn;
  final GovernanceState gov;
  final List<ComposerMentionItem> candidates;
  final String query;
  final int selectedIndex;
  final bool searchingFiles;
  final bool isSlashMode;
  final String? fileSearchError;
  final VoidCallback? onRetryFileSearch;
  final ScrollController scrollController;

  /// Stable key per candidate so the selected row can be scrolled into view.
  final GlobalKey Function(String keySuffix) itemKeyFor;
  final ValueChanged<ComposerMentionItem> onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final trimmedFileError = fileSearchError?.trim();
    final hasFileError =
        trimmedFileError != null && trimmedFileError.isNotEmpty;
    final selectedIdx = candidates.isEmpty
        ? -1
        : selectedIndex.clamp(0, candidates.length - 1);
    final fileMode = !isSlashMode && isFileMentionQuery(query);
    final browseMode = fileMode && (query.contains('/') || query.contains('~'));
    final headerText = isSlashMode
        ? (query.trim() == '/' || query.trim().isEmpty
              ? '斜杠命令与本地技能'
              : '匹配命令与技能：$query')
        : fileMode
        ? (browseMode
              ? '浏览目录与文件：@$query'
              : query.trim().toLowerCase() == 'file' ||
                    query.trim().toLowerCase() == 'file:'
              ? '附加文件到上下文（输入文件名搜索，输入路径浏览目录）'
              : '搜索工作区文件：@$query')
        : query.isEmpty
        ? '输入 @ 可指定角色、项目或附加文件'
        : '匹配上下文：@$query';

    Widget buildErrorBanner() => Padding(
      key: const Key('shell.composer.mentionError'),
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: tokens.dangerSurface,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
          border: Border.all(color: tokens.alertBorder),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(LucideIcons.circleAlert, size: 15, color: tokens.dangerText),
            const SizedBox(width: 8),
            Expanded(
              child: LiveStatusRegion(
                label: trimmedFileError!,
                kind: LiveStatusKind.alert,
                child: Text(
                  trimmedFileError,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.typography.body.xs.copyWith(
                    color: tokens.dangerText,
                    height: 1.35,
                  ),
                ),
              ),
            ),
            if (onRetryFileSearch != null) ...[
              const SizedBox(width: 8),
              SaButton.custom(
                key: const Key('shell.composer.mentionErrorRetry'),
                variant: SaButtonVariant.outline,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: onRetryFileSearch,
                child: const Text('重试'),
              ),
            ],
          ],
        ),
      ),
    );

    Widget buildCandidateList() {
      final rows = <Widget>[];
      ComposerMentionKind? lastSlashGroup;
      for (var idx = 0; idx < candidates.length; idx++) {
        final item = candidates[idx];
        if (isSlashMode &&
            (item.kind == ComposerMentionKind.slashCommand ||
                item.kind == ComposerMentionKind.skill) &&
            item.kind != lastSlashGroup) {
          rows.add(
            CompletionPopupSectionHeader(
              label: item.kind == ComposerMentionKind.slashCommand
                  ? '内置命令'
                  : '本地技能',
              showTopDivider: lastSlashGroup != null,
            ),
          );
          lastSlashGroup = item.kind;
        }
        rows.add(
          KeyedSubtree(
            key: itemKeyFor('${item.keySuffix}:$idx'),
            child: _MentionRow(
              gov: gov,
              item: item,
              selected: idx == selectedIdx,
              onSelect: onSelect,
            ),
          ),
        );
      }
      return Flexible(
        child: SingleChildScrollView(
          key: const Key('shell.composer.mentionScroll'),
          controller: scrollController,
          padding: const EdgeInsets.all(4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          ),
        ),
      );
    }

    return TextFieldTapRegion(
      child: CompletionPopupSurface(
        containerKey: const Key('shell.composer.mentionPopup'),
        margin: const EdgeInsets.only(bottom: 8),
        maxHeight: 240,
        borderRadius: AppVisualTokens.radiusLg,
        header: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
          child: LayoutBuilder(
            builder: (ctx, constraints) => Row(
              children: [
                Icon(
                  isSlashMode
                      ? LucideIcons.terminal
                      : fileMode
                      ? LucideIcons.fileText
                      : LucideIcons.atSign,
                  size: 13,
                  color: theme.colors.primary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: candidates.isEmpty
                      ? Text(
                          headerText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.body.xs.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        )
                      : SearchResultStatus(
                          message: headerText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.body.xs.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
                if (constraints.maxWidth >= 420) ...[
                  const SizedBox(width: 8),
                  Text(
                    '↑↓ 选择 · Tab / Enter 补全 · Esc 关闭',
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        body: (searchingFiles && candidates.isEmpty)
            ? Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: SearchResultStatus(
                  message: '正在搜索文件…',
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.mutedForeground,
                  ),
                ),
              )
            : (hasFileError && candidates.isEmpty)
            ? buildErrorBanner()
            : candidates.isEmpty
            ? Padding(
                key: const Key('shell.composer.mentionEmpty'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: SearchResultStatus(
                  message: isSlashMode
                      ? '未找到匹配的命令或技能，可继续输入或按 Esc 关闭'
                      : fileMode
                      ? '未找到匹配文件，可继续输入路径或按 Esc 关闭'
                      : '未找到匹配上下文，按 Esc 关闭',
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.mutedForeground,
                  ),
                ),
              )
            : hasFileError
            ? Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [buildErrorBanner(), buildCandidateList()],
                ),
              )
            : buildCandidateList(),
      ),
    );
  }
}

class _MentionRow extends StatelessWidget {
  const _MentionRow({
    required this.gov,
    required this.item,
    required this.selected,
    required this.onSelect,
  });

  final GovernanceState gov;
  final ComposerMentionItem item;
  final bool selected;
  final ValueChanged<ComposerMentionItem> onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final optionKey = Key('shell.composer.mentionOption.${item.keySuffix}');
    late final Widget leading;
    late final String title;
    late final String subtitle;
    Widget? trailing;

    switch (item.kind) {
      case ComposerMentionKind.project:
        final p = item.project!;
        final owner = p.ownerRole;
        final ownerAvatar = gov.avatarForRole(owner);
        leading = Icon(
          p.isGit ? LucideIcons.gitBranch : LucideIcons.folder,
          size: 14,
          color: selected ? theme.colors.primary : theme.colors.mutedForeground,
        );
        title = '@${p.name}';
        subtitle = p.description?.trim().isNotEmpty == true
            ? p.description!.trim()
            : p.location;
        if (owner != null && owner.isNotEmpty) {
          trailing = SaBadge.custom(
            variant: SaBadgeVariant.outline,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                RoleAvatar(roleName: owner, avatar: ownerAvatar, size: 14),
                const SizedBox(width: 4),
                Text('负责人: $owner'),
              ],
            ),
          );
        } else {
          trailing = SaBadge.custom(
            variant: SaBadgeVariant.outline,
            child: const Text('项目'),
          );
        }
      case ComposerMentionKind.role:
        final r = item.role!;
        leading = RoleAvatar(roleName: r.name, avatar: r.avatar, size: 16);
        title = formatRoleMentionToken(r.name, allProjects: gov.projects);
        subtitle = r.prompt.trim();
        trailing = SaBadge.custom(
          variant: SaBadgeVariant.outline,
          child: const Text('角色'),
        );
      case ComposerMentionKind.plan:
        final pl = item.plan!;
        leading = Icon(
          LucideIcons.listChecks,
          size: 14,
          color: selected ? theme.colors.primary : theme.colors.mutedForeground,
        );
        title = '@plan:${pl.slug}';
        subtitle = pl.title;
        trailing = SaBadge.custom(
          variant: SaBadgeVariant.outline,
          child: Text(pl.status.label),
        );
      case ComposerMentionKind.slashCommand:
        final cmd = item.slashCommand ?? builtinSlashCommands.first;
        leading = Icon(
          _slashCommandIcon(cmd.id),
          size: 14,
          color: selected ? theme.colors.primary : theme.colors.mutedForeground,
        );
        title = cmd.token;
        subtitle = cmd.description;
        trailing = SaBadge.custom(
          variant: SaBadgeVariant.outline,
          child: const Text('内置'),
        );
      case ComposerMentionKind.skill:
        final s = item.skill!;
        leading = Icon(
          LucideIcons.zap,
          size: 14,
          color: selected ? theme.colors.primary : theme.colors.mutedForeground,
        );
        title = '/${s.name}';
        subtitle = s.description?.trim().isNotEmpty == true
            ? s.description!.trim()
            : (s.files.isNotEmpty ? '${s.files.length} 个文件' : '本地技能');
        trailing = SaBadge.custom(
          variant: s.bind == 'always'
              ? SaBadgeVariant.neutral
              : SaBadgeVariant.outline,
          child: Text(s.bind == 'always' ? '技能 · 始终' : '技能 · 匹配'),
        );
      case ComposerMentionKind.todos:
        final openCount = item.todoOpenCount ?? 0;
        leading = Icon(
          LucideIcons.listTodo,
          size: 14,
          color: selected ? theme.colors.primary : theme.colors.mutedForeground,
        );
        title = '@todos';
        subtitle = '将当前工作区未完成待办清单附加到消息中';
        trailing = SaBadge.custom(
          variant: SaBadgeVariant.outline,
          child: Text(openCount > 0 ? '$openCount 项未完成' : '待办'),
        );
      case ComposerMentionKind.file:
        final f = item.file!;
        leading = Icon(
          LucideIcons.fileCode2,
          size: 14,
          color: selected ? theme.colors.primary : theme.colors.mutedForeground,
        );
        title = f.relativePath.isNotEmpty ? f.relativePath : f.name;
        subtitle = f.path;
        if (f.project != null && f.project!.isNotEmpty) {
          trailing = SaBadge.custom(
            variant: SaBadgeVariant.outline,
            child: Text(f.project!),
          );
        }
      case ComposerMentionKind.fileTrigger:
        leading = Icon(
          LucideIcons.paperclip,
          size: 14,
          color: selected ? theme.colors.primary : theme.colors.foreground,
        );
        title = '附加文件… (@file)';
        subtitle = '输入文件名搜索工作区，或输入路径（~/、/、./）逐层浏览';
        trailing = SaBadge.custom(
          variant: SaBadgeVariant.outline,
          child: const Text('文件'),
        );
      case ComposerMentionKind.fsEntry:
        final e = item.fsEntry!;
        leading = Icon(
          e.isDir ? LucideIcons.folder : LucideIcons.file,
          size: 14,
          color: selected ? theme.colors.primary : theme.colors.mutedForeground,
        );
        title = e.name;
        subtitle = e.path;
        trailing = SaBadge.custom(
          variant: SaBadgeVariant.outline,
          child: Text(e.isDir ? '目录' : '文件'),
        );
    }

    return CompletionPopupRow(
      itemKey: optionKey,
      selected: selected,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      borderRadius: 6,
      onTap: () => onSelect(item),
      child: Row(
        children: [
          leading,
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      (item.kind == ComposerMentionKind.slashCommand ||
                          item.kind == ComposerMentionKind.skill)
                      ? buildMonoTextStyle(
                          base: theme.typography.body.sm,
                          fontWeight: FontWeight.w500,
                          color: selected ? theme.colors.primary : null,
                        )
                      : theme.typography.body.sm.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                ),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                  ),
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 8), trailing],
        ],
      ),
    );
  }
}
