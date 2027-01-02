import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/app_visual_tokens.dart';

/// Compact amber-accented tray rendered above `WorkbenchComposer` while a
/// ticket is actively working and has unconsumed follow-up messages
/// (`assignmentId == null`).
///
/// Supports inline edit, remove, and one-click interrupt-and-redirect without
/// stopping the ticket into a parked state.
class QueuedFollowupTray extends StatefulWidget {
  final String ticketId;
  final List<TicketInput> inputs;
  final Set<String> mutatingInputIds;
  final bool redirecting;
  final void Function(String inputId, String text) onUpdate;
  final void Function(String inputId) onCancel;
  final VoidCallback onInterruptAndRedirect;

  const QueuedFollowupTray({
    super.key,
    required this.ticketId,
    required this.inputs,
    this.mutatingInputIds = const {},
    this.redirecting = false,
    required this.onUpdate,
    required this.onCancel,
    required this.onInterruptAndRedirect,
  });

  @override
  State<QueuedFollowupTray> createState() => _QueuedFollowupTrayState();
}

class _QueuedFollowupTrayState extends State<QueuedFollowupTray> {
  String? _editingId;
  final TextEditingController _editController = TextEditingController();
  final FocusNode _editFocusNode = FocusNode();
  final FocusNode _editKeyboardFocusNode = FocusNode(skipTraversal: true);

  @override
  void didUpdateWidget(covariant QueuedFollowupTray oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ticketId != widget.ticketId) {
      _editingId = null;
      _editController.clear();
    } else if (_editingId != null &&
        !widget.inputs.any((item) => item.id == _editingId)) {
      _editingId = null;
      _editController.clear();
    }
  }

  @override
  void dispose() {
    _editController.dispose();
    _editFocusNode.dispose();
    _editKeyboardFocusNode.dispose();
    super.dispose();
  }

  void _startEditing(TicketInput item) {
    if (widget.redirecting || widget.mutatingInputIds.contains(item.id)) return;
    setState(() {
      _editingId = item.id;
      _editController.text = item.text;
      _editController.selection = TextSelection.fromPosition(
        TextPosition(offset: item.text.length),
      );
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _editFocusNode.requestFocus();
    });
  }

  void _commitEdit(TicketInput item) {
    final composing = _editController.value.composing;
    if (composing.isValid && !composing.isCollapsed) return;
    final next = _editController.text.trim();
    if (next.isEmpty) return;
    setState(() => _editingId = null);
    if (next == item.text.trim()) return;
    widget.onUpdate(item.id, next);
  }

  void _cancelEdit() {
    setState(() {
      _editingId = null;
      _editController.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.inputs.isEmpty) return const SizedBox.shrink();
    final theme = context.theme;
    final tokens = context.visualTokens;
    final busyAny = widget.redirecting || widget.mutatingInputIds.isNotEmpty;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusCard),
        child: DecoratedBox(
          key: const Key('shell.rightPanel.queuedTray'),
          decoration: BoxDecoration(
            color: tokens.card,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusCard),
            border: Border.all(color: tokens.statusWarningBorder),
          ),
          child: Stack(
            children: [
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.fromLTRB(14, 6, 10, 6),
                    decoration: BoxDecoration(
                      color: tokens.statusWarningSurface,
                      border: Border(
                        bottom: BorderSide(color: tokens.hairline),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          LucideIcons.clock,
                          size: 13,
                          color: tokens.statusWarning,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '已排队等待下一轮 (${widget.inputs.length})',
                            key: const Key('shell.rightPanel.queuedTray.count'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.typography.body.xs.copyWith(
                              color: tokens.statusWarning,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SaButton.custom(
                          key: const Key(
                            'shell.rightPanel.queuedTray.redirect',
                          ),
                          variant: SaButtonVariant.outline,
                          size: SaButtonSize.xs,
                          mainAxisSize: MainAxisSize.min,
                          trailing: widget.redirecting
                              ? null
                              : const Icon(
                                  LucideIcons.cornerDownRight,
                                  size: 12,
                                ),
                          onPressed: busyAny
                              ? null
                              : widget.onInterruptAndRedirect,
                          child: Text(widget.redirecting ? '重定向中…' : '中断并立即发送'),
                        ),
                      ],
                    ),
                  ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 168),
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var idx = 0; idx < widget.inputs.length; idx++)
                            _buildItemRow(
                              context,
                              theme,
                              tokens,
                              widget.inputs[idx],
                              showTopDivider: idx > 0,
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: 3,
                child: IgnorePointer(
                  child: ColoredBox(color: tokens.statusWarning),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildItemRow(
    BuildContext context,
    AppThemeData theme,
    AppVisualTokens tokens,
    TicketInput item, {
    required bool showTopDivider,
  }) {
    final isEditing = _editingId == item.id;
    final isMutating =
        widget.redirecting || widget.mutatingInputIds.contains(item.id);
    final displayText = item.text.trim().isNotEmpty
        ? item.text.trim()
        : (item.images.isNotEmpty ? '[图片附件 ×${item.images.length}]' : '');

    return Container(
      key: Key('shell.rightPanel.queuedTray.item.${item.id}'),
      padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
      decoration: showTopDivider
          ? BoxDecoration(
              border: Border(top: BorderSide(color: tokens.hairline)),
            )
          : null,
      child: isEditing
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                KeyboardListener(
                  focusNode: _editKeyboardFocusNode,
                  onKeyEvent: (event) {
                    if (event is KeyDownEvent &&
                        event.logicalKey == LogicalKeyboardKey.escape) {
                      _cancelEdit();
                    }
                  },
                  child: Semantics(
                    label: '编辑排队消息',
                    child: SaTextField(
                      key: Key(
                        'shell.rightPanel.queuedTray.editInput.${item.id}',
                      ),
                      semanticLabel: '编辑排队消息',
                      controller: _editController,
                      focusNode: _editFocusNode,
                      onSubmitted: (_) => _commitEdit(item),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  alignment: WrapAlignment.end,
                  children: [
                    SaButton.custom(
                      key: Key(
                        'shell.rightPanel.queuedTray.cancelEdit.${item.id}',
                      ),
                      variant: SaButtonVariant.ghost,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPressed: isMutating ? null : _cancelEdit,
                      child: const Text('取消'),
                    ),
                    SaButton.custom(
                      key: Key('shell.rightPanel.queuedTray.save.${item.id}'),
                      variant: SaButtonVariant.primary,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPressed: isMutating ? null : () => _commitEdit(item),
                      child: const Text('保存'),
                    ),
                  ],
                ),
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Text(
                    displayText,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.sm.copyWith(
                      color: tokens.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SaButton.custom(
                  key: Key('shell.rightPanel.queuedTray.edit.${item.id}'),
                  variant: SaButtonVariant.ghost,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  leading: const Icon(LucideIcons.pencil, size: 11),
                  onPressed: isMutating ? null : () => _startEditing(item),
                  child: const Text('编辑'),
                ),
                const SizedBox(width: 2),
                SaButton.custom(
                  key: Key('shell.rightPanel.queuedTray.remove.${item.id}'),
                  variant: SaButtonVariant.ghost,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  leading: Icon(
                    LucideIcons.trash2,
                    size: 11,
                    color: tokens.dangerText,
                  ),
                  onPressed: isMutating ? null : () => widget.onCancel(item.id),
                  child: Text('移除', style: TextStyle(color: tokens.dangerText)),
                ),
              ],
            ),
    );
  }
}
