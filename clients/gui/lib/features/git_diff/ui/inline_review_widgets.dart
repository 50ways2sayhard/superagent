import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../state/review_comment.dart';

/// Embedded inline review comment card rendered directly beneath a diff line,
/// matching the approved Stitch design (`SA` avatar, `Reviewer`, `Line X · Pending`,
/// `Edit`, `Delete`).
class InlineReviewCommentCard extends StatefulWidget {
  final ReviewCommentDraft draft;
  final void Function(String newBody) onSaveEdit;
  final VoidCallback onDelete;

  const InlineReviewCommentCard({
    super.key,
    required this.draft,
    required this.onSaveEdit,
    required this.onDelete,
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
    _controller = TextEditingController(text: widget.draft.body);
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
    _controller.dispose();
    super.dispose();
  }

  void _commitEdit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) return;
    widget.onSaveEdit(trimmed);
    setState(() => _editing = false);
  }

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
              border: Border.all(color: tokens.borderSubtle),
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
                      'Reviewer',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${widget.draft.lineLabel} · Pending',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11,
                          color: tokens.textSecondary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (!_editing) ...[
                      InkWell(
                        key: Key(
                          'shell.gitDiff.commentEdit.${widget.draft.id}',
                        ),
                        onTap: () {
                          _controller.text = widget.draft.body;
                          setState(() => _editing = true);
                        },
                        borderRadius: BorderRadius.circular(4),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: Text(
                            'Edit',
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11,
                              color: tokens.textSecondary,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      InkWell(
                        key: Key(
                          'shell.gitDiff.commentDelete.${widget.draft.id}',
                        ),
                        onTap: widget.onDelete,
                        borderRadius: BorderRadius.circular(4),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: Text(
                            'Delete',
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
                if (_editing) ...[
                  Semantics(
                    label: 'Edit inline review comment',
                    child: FTextField(
                      key: Key(
                        'shell.gitDiff.commentEditField.${widget.draft.id}',
                      ),
                      control: FTextFieldControl.managed(
                        controller: _controller,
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
                        onPress: () => setState(() => _editing = false),
                        child: const Text('Cancel'),
                      ),
                      const SizedBox(width: 6),
                      FButton(
                        key: Key(
                          'shell.gitDiff.commentSaveEdit.${widget.draft.id}',
                        ),
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: _commitEdit,
                        child: const Text('Save'),
                      ),
                    ],
                  ),
                ] else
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

  const InlineReviewCommentEditor({
    super.key,
    required this.lineLabel,
    required this.onSubmit,
    required this.onCancel,
  });

  @override
  State<InlineReviewCommentEditor> createState() =>
      _InlineReviewCommentEditorState();
}

class _InlineReviewCommentEditorState extends State<InlineReviewCommentEditor> {
  final TextEditingController _controller = TextEditingController();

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
                    'Add comment on ${widget.lineLabel}',
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: tokens.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Semantics(
                    label: 'Add inline review comment',
                    child: FTextField(
                      key: const Key('shell.gitDiff.commentEditorField'),
                      control: FTextFieldControl.managed(
                        controller: _controller,
                        onChange: (_) => setState(() {}),
                      ),
                      autofocus: true,
                      maxLines: 3,
                      minLines: 2,
                      hint: 'Leave feedback for this line...',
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
                        child: const Text('Cancel'),
                      ),
                      const SizedBox(width: 6),
                      FButton(
                        key: const Key('shell.gitDiff.commentAddButton'),
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: _controller.text.trim().isNotEmpty
                            ? _submit
                            : null,
                        child: const Text('Add Comment'),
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
  final int fileCount;
  final VoidCallback onSubmit;
  final VoidCallback onClear;

  const StickyReviewBar({
    super.key,
    required this.commentCount,
    required this.fileCount,
    required this.onSubmit,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    final shortcutLabel = isMac ? 'Cmd+Enter' : 'Ctrl+Enter';
    final commentWord = commentCount == 1 ? 'comment' : 'comments';
    final fileWord = fileCount == 1 ? 'file' : 'files';

    return Container(
      key: const Key('shell.gitDiff.stickyReviewBar'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: tokens.panel,
        border: Border(top: BorderSide(color: tokens.hairline)),
      ),
      child: Row(
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: tokens.textPrimary,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '$commentCount pending $commentWord across $fileCount $fileWord',
              key: const Key('shell.gitDiff.pendingCommentsSummary'),
              style: theme.typography.body.xs.copyWith(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: tokens.textPrimary,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            key: const Key('shell.gitDiff.clearReviewButton'),
            onTap: onClear,
            borderRadius: BorderRadius.circular(4),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Text(
                'Clear',
                style: theme.typography.body.xs.copyWith(
                  fontSize: 11,
                  color: tokens.textSecondary,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            shortcutLabel,
            style: theme.typography.body.xs.copyWith(
              fontSize: 11,
              color: tokens.textTertiary,
            ),
          ),
          const SizedBox(width: 10),
          InkWell(
            key: const Key('shell.gitDiff.submitReviewButton'),
            onTap: onSubmit,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: tokens.actionBg,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
              ),
              child: Text(
                'Submit Review ($commentCount)',
                style: theme.typography.body.xs.copyWith(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: tokens.actionFg,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
