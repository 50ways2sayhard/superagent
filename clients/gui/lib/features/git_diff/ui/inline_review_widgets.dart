import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/models/fs_models.dart';
import '../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/dock_toolbar.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/live_status_region.dart';
import '../state/review_comment.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Embedded inline review comment card rendered directly beneath a diff line,
/// matching the approved Stitch design (`SA` avatar, reviewer label, line info,
/// edit and delete actions).
class InlineReviewCommentCard extends StatefulWidget {
  final ReviewCommentDraft draft;
  final void Function(String newBody) onSaveEdit;
  final VoidCallback onDelete;
  final ValueChanged<bool>? onEditingChanged;
  final bool initialEditing;
  final String? initialDraftText;
  final ValueChanged<String>? onDraftChanged;
  final bool preserveEditingOnDispose;

  const InlineReviewCommentCard({
    super.key,
    required this.draft,
    required this.onSaveEdit,
    required this.onDelete,
    this.onEditingChanged,
    this.initialEditing = false,
    this.initialDraftText,
    this.onDraftChanged,
    this.preserveEditingOnDispose = false,
  });

  @override
  State<InlineReviewCommentCard> createState() =>
      _InlineReviewCommentCardState();
}

class _InlineReviewCommentCardState extends State<InlineReviewCommentCard> {
  bool _editing = false;
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _editing = widget.initialEditing;
    _controller = TextEditingController(
      text: widget.initialEditing
          ? (widget.initialDraftText ?? widget.draft.body)
          : widget.draft.body,
    );
  }

  @override
  void didUpdateWidget(covariant InlineReviewCommentCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_editing && oldWidget.draft.body != widget.draft.body) {
      _controller.text = widget.draft.body;
    }
  }

  @override
  void dispose() {
    if (_editing && !widget.preserveEditingOnDispose) {
      widget.onEditingChanged?.call(false);
    }
    _controller.dispose();
    super.dispose();
  }

  void _setEditing(bool value) {
    if (_editing == value) return;
    setState(() => _editing = value);
    widget.onEditingChanged?.call(value);
  }

  void _commitEdit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) return;
    widget.onSaveEdit(trimmed);
    _setEditing(false);
  }

  void _cancelEdit() {
    _controller.text = widget.draft.body;
    _setEditing(false);
  }

  String _localizedLineLabel(ReviewCommentDraft draft) =>
      draft.startLine == draft.endLine
      ? '第 ${draft.startLine} 行'
      : '第 ${draft.startLine}-${draft.endLine} 行';

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;

    return Container(
      key: Key('shell.gitDiff.commentCard.${widget.draft.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: tokens.panel,
        border: Border.symmetric(
          horizontal: BorderSide(color: tokens.hairline),
        ),
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 580),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: tokens.canvas,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              border: Border.all(
                color: _editing ? tokens.borderFocus : tokens.borderSubtle,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: tokens.actionBg,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        'SA',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 9,
                          fontWeight: FontWeight.w700,
                          color: tokens.actionFg,
                        ),
                      ),
                    ),
                    const SizedBox(width: 7),
                    Text(
                      '评审人',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${_localizedLineLabel(widget.draft)} · 草稿',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11,
                          color: tokens.textSecondary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (!_editing) ...[
                      FocusableInteractiveControl(
                        key: Key(
                          'shell.gitDiff.commentEdit.${widget.draft.id}',
                        ),
                        semanticLabel: '编辑行内评审意见',
                        onTap: () {
                          _controller.text = widget.draft.body;
                          _setEditing(true);
                          widget.onDraftChanged?.call(_controller.text);
                        },
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radius2xs,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: Text(
                            '编辑',
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11,
                              color: tokens.textSecondary,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      FocusableInteractiveControl(
                        key: Key(
                          'shell.gitDiff.commentDelete.${widget.draft.id}',
                        ),
                        semanticLabel: '删除行内评审意见',
                        onTap: widget.onDelete,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radius2xs,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: Text(
                            '删除',
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11,
                              color: tokens.dangerText,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                if (_editing)
                  CallbackShortcuts(
                    bindings: {
                      const SingleActivator(
                        LogicalKeyboardKey.enter,
                        meta: true,
                      ): _commitEdit,
                      const SingleActivator(
                        LogicalKeyboardKey.enter,
                        control: true,
                      ): _commitEdit,
                      const SingleActivator(LogicalKeyboardKey.escape):
                          _cancelEdit,
                    },
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Semantics(
                          label: '编辑行内评审意见',
                          child: SaTextField(
                            key: Key(
                              'shell.gitDiff.commentEditField.${widget.draft.id}',
                            ),
                            controller: _controller,
                            onChanged: (value) {
                              widget.onDraftChanged?.call(value);
                              setState(() {});
                            },
                            autofocus: true,
                            maxLines: 3,
                            minLines: 2,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            SaButton.custom(
                              variant: SaButtonVariant.outline,
                              size: SaButtonSize.xs,
                              mainAxisSize: MainAxisSize.min,
                              onPressed: _cancelEdit,
                              child: const Text('取消'),
                            ),
                            const SizedBox(width: 6),
                            SaButton.custom(
                              key: Key(
                                'shell.gitDiff.commentSaveEdit.${widget.draft.id}',
                              ),
                              size: SaButtonSize.xs,
                              mainAxisSize: MainAxisSize.min,
                              onPressed: _controller.text.trim().isNotEmpty
                                  ? _commitEdit
                                  : null,
                              child: const Text('保存'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  )
                else
                  Text(
                    widget.draft.body,
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 12.5,
                      color: tokens.textPrimary,
                      height: 1.4,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Embedded inline comment composer opened when clicking `+` on a diff line.
class InlineReviewCommentEditor extends StatefulWidget {
  final String lineLabel;
  final void Function(String body) onSubmit;
  final VoidCallback onCancel;
  final String initialText;
  final ValueChanged<String>? onTextChanged;

  const InlineReviewCommentEditor({
    super.key,
    required this.lineLabel,
    required this.onSubmit,
    required this.onCancel,
    this.initialText = '',
    this.onTextChanged,
  });

  @override
  State<InlineReviewCommentEditor> createState() =>
      _InlineReviewCommentEditorState();
}

class _InlineReviewCommentEditorState extends State<InlineReviewCommentEditor> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
  }

  @override
  void didUpdateWidget(covariant InlineReviewCommentEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialText != oldWidget.initialText &&
        widget.initialText != _controller.text) {
      _controller.value = TextEditingValue(
        text: widget.initialText,
        selection: TextSelection.collapsed(offset: widget.initialText.length),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) return;
    widget.onSubmit(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;

    return Container(
      key: const Key('shell.gitDiff.commentEditor'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: tokens.panel,
        border: Border.symmetric(
          horizontal: BorderSide(color: tokens.hairline),
        ),
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 580),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: tokens.canvas,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              border: Border.all(color: tokens.borderFocus),
            ),
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.enter, meta: true):
                    _submit,
                const SingleActivator(LogicalKeyboardKey.enter, control: true):
                    _submit,
                const SingleActivator(LogicalKeyboardKey.escape):
                    widget.onCancel,
              },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '在 ${widget.lineLabel} 添加评审意见',
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: tokens.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Semantics(
                    label: '添加行内评审意见',
                    child: SaTextField(
                      key: const Key('shell.gitDiff.commentEditorField'),
                      controller: _controller,
                      onChanged: (value) {
                        widget.onTextChanged?.call(value);
                        setState(() {});
                      },
                      autofocus: true,
                      maxLines: 3,
                      minLines: 2,
                      hint: '输入对此行的评审意见...',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      SaButton.custom(
                        key: const Key('shell.gitDiff.commentCancelButton'),
                        variant: SaButtonVariant.outline,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: widget.onCancel,
                        child: const Text('取消'),
                      ),
                      const SizedBox(width: 6),
                      SaButton.custom(
                        key: const Key('shell.gitDiff.commentAddButton'),
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: _controller.text.trim().isNotEmpty
                            ? _submit
                            : null,
                        child: const Text('添加批注'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Sticky bottom review submission bar displayed when one or more inline
/// review comments are queued across files.
class StickyReviewBar extends StatelessWidget {
  final int commentCount;
  final int repoCount;
  final int fileCount;
  final String? targetLabel;
  final VoidCallback onSubmit;
  final VoidCallback onClear;

  const StickyReviewBar({
    super.key,
    required this.commentCount,
    this.repoCount = 1,
    required this.fileCount,
    this.targetLabel,
    required this.onSubmit,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    final shortcutLabel = isMac ? 'Cmd+Enter' : 'Ctrl+Enter';
    final scopeSummary = repoCount > 1
        ? '$repoCount 个仓库 · $fileCount 个文件'
        : '$fileCount 个文件';
    final summary = targetLabel != null && targetLabel!.isNotEmpty
        ? '已暂存 $commentCount 条评审意见（$scopeSummary）· $targetLabel'
        : '已暂存 $commentCount 条评审意见（$scopeSummary）';

    final summaryDot = Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(
        color: tokens.textPrimary,
        shape: BoxShape.circle,
      ),
    );
    final summaryText = Text(
      summary,
      key: const Key('shell.gitDiff.pendingCommentsSummary'),
      style: theme.typography.body.xs.copyWith(
        fontWeight: FontWeight.w500,
        color: tokens.textPrimary,
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final clearButton = FocusableInteractiveControl(
      key: const Key('shell.gitDiff.clearReviewButton'),
      semanticLabel: '清空评审意见',
      onTap: onClear,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Text(
          '清空',
          style: theme.typography.body.xs.copyWith(color: tokens.textSecondary),
        ),
      ),
    );
    final submitButton = FocusableInteractiveControl(
      key: const Key('shell.gitDiff.submitReviewButton'),
      semanticLabel: '提交评审（$commentCount）',
      onTap: onSubmit,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: tokens.actionBg,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        ),
        child: Text(
          '提交评审 ($commentCount)',
          style: theme.typography.body.xs.copyWith(
            fontWeight: FontWeight.w600,
            color: tokens.actionFg,
          ),
        ),
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact =
            constraints.hasBoundedWidth &&
            constraints.maxWidth < kDockToolbarCompactBreakpoint;
        return Container(
          key: const Key('shell.gitDiff.stickyReviewBar'),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: tokens.panel,
            border: Border(top: BorderSide(color: tokens.hairline)),
          ),
          child: isCompact
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        summaryDot,
                        const SizedBox(width: 8),
                        Expanded(child: summaryText),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        clearButton,
                        const SizedBox(width: 8),
                        submitButton,
                      ],
                    ),
                  ],
                )
              : Row(
                  children: [
                    summaryDot,
                    const SizedBox(width: 6),
                    Expanded(child: summaryText),
                    const SizedBox(width: 6),
                    clearButton,
                    const SizedBox(width: 6),
                    Text(
                      shortcutLabel,
                      style: theme.typography.body.xs.copyWith(
                        color: tokens.textTertiary,
                      ),
                    ),
                    const SizedBox(width: 6),
                    submitButton,
                  ],
                ),
        );
      },
    );
  }
}

/// Embedded inline GitHub PR review thread card rendered beneath a diff line.
/// Supports reading replies, sending to the active agent (all users), and
/// replying / resolving / unresolving on GitHub (admin-only when [canMutate]).
class InlinePrReviewThreadCard extends StatefulWidget {
  final PrReviewThreadView thread;
  final bool canMutate;
  final bool isBusy;
  final bool isSelected;
  final bool isQueuedForAutoFix;
  final String? errorText;
  final String initialReplyText;
  final ValueChanged<String>? onReplyDraftChanged;
  final Future<bool> Function(String body, {required bool alsoResolve})?
  onReply;
  final Future<bool> Function(bool resolved)? onToggleResolved;
  final VoidCallback? onSendToAgent;
  final VoidCallback? onDismissError;

  const InlinePrReviewThreadCard({
    super.key,
    required this.thread,
    this.canMutate = false,
    this.isBusy = false,
    this.isSelected = false,
    this.isQueuedForAutoFix = false,
    this.errorText,
    this.initialReplyText = '',
    this.onReplyDraftChanged,
    this.onReply,
    this.onToggleResolved,
    this.onSendToAgent,
    this.onDismissError,
  });

  @override
  State<InlinePrReviewThreadCard> createState() =>
      _InlinePrReviewThreadCardState();
}

class _InlinePrReviewThreadCardState extends State<InlinePrReviewThreadCard> {
  late final TextEditingController _replyController;

  @override
  void initState() {
    super.initState();
    _replyController = TextEditingController(text: widget.initialReplyText);
  }

  @override
  void didUpdateWidget(covariant InlinePrReviewThreadCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.thread.id != widget.thread.id) {
      _replyController.text = widget.initialReplyText;
    } else if (widget.initialReplyText != oldWidget.initialReplyText &&
        widget.initialReplyText != _replyController.text) {
      _replyController.value = TextEditingValue(
        text: widget.initialReplyText,
        selection: TextSelection.collapsed(
          offset: widget.initialReplyText.length,
        ),
      );
    }
  }

  @override
  void dispose() {
    _replyController.dispose();
    super.dispose();
  }

  String _initials(String author) {
    final clean = author.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    if (clean.isEmpty) return 'GH';
    if (clean.length == 1) return clean.toUpperCase();
    return clean.substring(0, 2).toUpperCase();
  }

  Future<void> _submitReply({required bool alsoResolve}) async {
    final text = _replyController.text.trim();
    if (text.isEmpty || widget.isBusy || widget.onReply == null) return;
    final ok = await widget.onReply!(text, alsoResolve: alsoResolve);
    if (ok && mounted) {
      _replyController.clear();
      widget.onReplyDraftChanged?.call('');
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    final thread = widget.thread;
    final root = thread.rootComment;
    final author = root?.author ?? 'reviewer';
    final hasReplyText = _replyController.text.trim().isNotEmpty;

    final (statusLabel, statusBg, statusBorder, statusFg) = thread.isResolved
        ? (
            '已解决',
            tokens.statusSuccessSurface,
            tokens.statusSuccessBorder,
            tokens.statusSuccess,
          )
        : thread.isOutdated
        ? ('已过时', tokens.hover, tokens.borderSubtle, tokens.textSecondary)
        : (
            '未解决',
            tokens.statusWarningSurface,
            tokens.statusWarningBorder,
            tokens.statusWarning,
          );

    return Container(
      key: Key('shell.gitDiff.prThreadCard.${thread.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: tokens.panel,
        border: Border.symmetric(
          horizontal: BorderSide(color: tokens.hairline),
        ),
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: tokens.canvas,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              border: Border.all(
                color: widget.isSelected
                    ? tokens.borderFocus
                    : tokens.borderSubtle,
                width: widget.isSelected ? 1.5 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: tokens.actionBg,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        _initials(author),
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.actionFg,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '@$author',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ),
                    if (widget.isQueuedForAutoFix) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.statusInfoSurface,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radius2xs,
                          ),
                          border: Border.all(color: tokens.statusInfoBorder),
                        ),
                        child: Text(
                          '已加入自动修复',
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 10,
                            fontWeight: FontWeight.w500,
                            color: tokens.statusInfo,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Container(
                      key: Key('shell.gitDiff.prThreadStatus.${thread.id}'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: statusBg,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radius2xs,
                        ),
                        border: Border.all(color: statusBorder),
                      ),
                      child: Text(
                        statusLabel,
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: statusFg,
                        ),
                      ),
                    ),
                  ],
                ),
                if (thread.comments.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  for (var i = 0; i < thread.comments.length; i++) ...[
                    if (i > 0) ...[
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.only(left: 10, top: 4),
                        decoration: BoxDecoration(
                          border: Border(
                            left: BorderSide(
                              color: tokens.borderSubtle,
                              width: 2,
                            ),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '@${thread.comments[i].author}',
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: tokens.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              thread.comments[i].body,
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 12.5,
                                color: tokens.textPrimary,
                                height: 1.4,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ] else
                      Text(
                        thread.comments[i].body,
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 12.5,
                          color: tokens.textPrimary,
                          height: 1.4,
                        ),
                      ),
                  ],
                ],
                if (thread.isOutdated && !thread.isResolved) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Icon(
                        LucideIcons.info,
                        size: 12,
                        color: tokens.textSecondary,
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          '此评审关联的代码行已过时',
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 11,
                            color: tokens.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                if (widget.errorText != null &&
                    widget.errorText!.trim().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Container(
                    key: Key('shell.gitDiff.prThreadError.${thread.id}'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.dangerSurface,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusXs,
                      ),
                      border: Border.all(color: tokens.alertBorder),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          LucideIcons.circleAlert,
                          size: 13,
                          color: tokens.dangerText,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: LiveStatusRegion(
                            label: widget.errorText!,
                            kind: LiveStatusKind.alert,
                            child: Text(
                              widget.errorText!,
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 11,
                                color: tokens.dangerText,
                              ),
                            ),
                          ),
                        ),
                        if (widget.onDismissError != null)
                          FocusableInteractiveControl(
                            semanticLabel: '关闭错误提示',
                            onTap: widget.onDismissError!,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radius2xs,
                            ),
                            child: Icon(
                              LucideIcons.x,
                              size: 12,
                              color: tokens.dangerText,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
                if (widget.canMutate && widget.onReply != null) ...[
                  const SizedBox(height: 10),
                  Semantics(
                    label: '回复 GitHub 评审',
                    child: SaTextField(
                      key: Key('shell.gitDiff.prThreadReplyField.${thread.id}'),
                      controller: _replyController,
                      enabled: !widget.isBusy,
                      minLines: 1,
                      maxLines: 3,
                      hint: '回复 GitHub 评审...',
                      onChanged: (value) {
                        widget.onReplyDraftChanged?.call(value);
                        setState(() {});
                      },
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (widget.onSendToAgent != null)
                      SaButton.custom(
                        key: Key(
                          'shell.gitDiff.prThreadSendToAgent.${thread.id}',
                        ),
                        variant: SaButtonVariant.outline,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: widget.onSendToAgent,
                        child: const Text('发给 Agent'),
                      ),
                    if (widget.canMutate &&
                        widget.onToggleResolved != null) ...[
                      if (!thread.isResolved)
                        SaButton.custom(
                          key: Key(
                            'shell.gitDiff.prThreadResolve.${thread.id}',
                          ),
                          variant: SaButtonVariant.outline,
                          size: SaButtonSize.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPressed: widget.isBusy
                              ? null
                              : () => widget.onToggleResolved!(true),
                          child: const Text('解决'),
                        )
                      else
                        SaButton.custom(
                          key: Key(
                            'shell.gitDiff.prThreadUnresolve.${thread.id}',
                          ),
                          variant: SaButtonVariant.outline,
                          size: SaButtonSize.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPressed: widget.isBusy
                              ? null
                              : () => widget.onToggleResolved!(false),
                          child: const Text('重新打开'),
                        ),
                    ],
                    if (widget.canMutate && widget.onReply != null) ...[
                      SaButton.custom(
                        key: Key('shell.gitDiff.prThreadReply.${thread.id}'),
                        variant: SaButtonVariant.outline,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: hasReplyText && !widget.isBusy
                            ? () => _submitReply(alsoResolve: false)
                            : null,
                        child: const Text('回复'),
                      ),
                      if (!thread.isResolved)
                        SaButton.custom(
                          key: Key(
                            'shell.gitDiff.prThreadReplyAndResolve.${thread.id}',
                          ),
                          size: SaButtonSize.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPressed: hasReplyText && !widget.isBusy
                              ? () => _submitReply(alsoResolve: true)
                              : null,
                          child: const Text('回复并解决'),
                        ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
