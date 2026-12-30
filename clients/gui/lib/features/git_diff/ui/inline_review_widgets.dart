import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/dock_toolbar.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../state/review_comment.dart';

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
                        borderRadius: BorderRadius.circular(4),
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
                        borderRadius: BorderRadius.circular(4),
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
                          child: FTextField(
                            key: Key(
                              'shell.gitDiff.commentEditField.${widget.draft.id}',
                            ),
                            control: FTextFieldControl.managed(
                              controller: _controller,
                              onChange: (value) {
                                widget.onDraftChanged?.call(value.text);
                                setState(() {});
                              },
                            ),
                            autofocus: true,
                            maxLines: 3,
                            minLines: 2,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            FButton(
                              variant: FButtonVariant.outline,
                              size: FButtonSizeVariant.xs,
                              mainAxisSize: MainAxisSize.min,
                              onPress: _cancelEdit,
                              child: const Text('取消'),
                            ),
                            const SizedBox(width: 6),
                            FButton(
                              key: Key(
                                'shell.gitDiff.commentSaveEdit.${widget.draft.id}',
                              ),
                              size: FButtonSizeVariant.xs,
                              mainAxisSize: MainAxisSize.min,
                              onPress: _controller.text.trim().isNotEmpty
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
                    child: FTextField(
                      key: const Key('shell.gitDiff.commentEditorField'),
                      control: FTextFieldControl.managed(
                        controller: _controller,
                        onChange: (value) {
                          widget.onTextChanged?.call(value.text);
                          setState(() {});
                        },
                      ),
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
                      FButton(
                        key: const Key('shell.gitDiff.commentCancelButton'),
                        variant: FButtonVariant.outline,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: widget.onCancel,
                        child: const Text('取消'),
                      ),
                      const SizedBox(width: 6),
                      FButton(
                        key: const Key('shell.gitDiff.commentAddButton'),
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: _controller.text.trim().isNotEmpty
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
        fontSize: 12,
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
      borderRadius: BorderRadius.circular(4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Text(
          '清空',
          style: theme.typography.body.xs.copyWith(
            fontSize: 11,
            color: tokens.textSecondary,
          ),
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
            fontSize: 12,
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
          padding: EdgeInsets.symmetric(
            horizontal: isCompact ? 10 : 14,
            vertical: 8,
          ),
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
                    const SizedBox(width: 8),
                    Expanded(child: summaryText),
                    const SizedBox(width: 8),
                    clearButton,
                    const SizedBox(width: 8),
                    Text(
                      shortcutLabel,
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        color: tokens.textTertiary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    submitButton,
                  ],
                ),
        );
      },
    );
  }
}
