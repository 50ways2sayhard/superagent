import 'package:flutter/services.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/layout_primitives.dart';

/// Shared interactive per-ticket workspace checklist card.
///
/// Renders canonical [TicketTodoItem] entries from the Hub store and supports
/// inline add, inline text edit, checkbox toggle, and delete with >=24x24
/// logical pixel touch targets on every interactive control.
class WorkspaceTodoChecklist extends StatefulWidget {
  final String ticketId;
  final List<TicketTodoItem> todos;
  final bool mutating;
  final String? error;
  final bool initiallyExpanded;
  final bool readOnly;
  final void Function(String content)? onCreate;
  final void Function(String id, String content)? onUpdateContent;
  final void Function(String id)? onToggle;
  final void Function(String id)? onDelete;

  const WorkspaceTodoChecklist({
    super.key,
    required this.ticketId,
    required this.todos,
    this.mutating = false,
    this.error,
    this.initiallyExpanded = true,
    this.readOnly = false,
    this.onCreate,
    this.onUpdateContent,
    this.onToggle,
    this.onDelete,
  });

  @override
  State<WorkspaceTodoChecklist> createState() => _WorkspaceTodoChecklistState();
}

class _WorkspaceTodoChecklistState extends State<WorkspaceTodoChecklist> {
  late bool _expanded;
  final TextEditingController _addController = TextEditingController();
  final FocusNode _addFocusNode = FocusNode();
  String? _editingId;
  final TextEditingController _editController = TextEditingController();
  final FocusNode _editFocusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
  }

  @override
  void didUpdateWidget(covariant WorkspaceTodoChecklist oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ticketId != widget.ticketId) {
      _editingId = null;
      _addController.clear();
      _editController.clear();
    } else if (_editingId != null &&
        !widget.todos.any((item) => item.id == _editingId)) {
      _editingId = null;
      _editController.clear();
    }
  }

  @override
  void dispose() {
    _addController.dispose();
    _addFocusNode.dispose();
    _editController.dispose();
    _editFocusNode.dispose();
    super.dispose();
  }

  void _submitAdd() {
    if (widget.readOnly || widget.mutating) return;
    final text = _addController.text.trim();
    if (text.isEmpty) return;
    if (widget.todos.length >= TicketTodoItem.maxItems) return;
    widget.onCreate?.call(text);
    _addController.clear();
  }

  void _startEditing(TicketTodoItem item) {
    if (widget.readOnly || widget.mutating) return;
    setState(() {
      _editingId = item.id;
      _editController.text = item.content;
      _editController.selection = TextSelection.fromPosition(
        TextPosition(offset: item.content.length),
      );
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _editFocusNode.requestFocus();
    });
  }

  void _commitEdit(TicketTodoItem item) {
    final next = _editController.text.trim();
    setState(() => _editingId = null);
    if (next.isEmpty || next == item.content) return;
    widget.onUpdateContent?.call(item.id, next);
  }

  void _cancelEdit() {
    setState(() {
      _editingId = null;
      _editController.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final todos = widget.todos;
    final total = todos.length;
    final done = todos.where((item) => item.isCompleted).length;
    final progress = total == 0 ? 0.0 : done / total;
    final percent = (progress * 100).round();
    final atLimit = total >= TicketTodoItem.maxItems;

    return Container(
      key: const Key('workspace.todo.card'),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: tokens.softCard,
        border: Border(bottom: BorderSide(color: tokens.hairline)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          FocusableInteractiveControl(
            key: const Key('workspace.todo.headerToggle'),
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            expanded: _expanded,
            onTap: () => setState(() => _expanded = !_expanded),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 24),
              child: Row(
                children: [
                  AnimatedDisclosureChevron(
                    expanded: _expanded,
                    size: 13,
                    color: tokens.textTertiary,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    '工作区待办',
                    style: theme.typography.body.xs.copyWith(
                      fontWeight: FontWeight.w600,
                      color: tokens.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '$done/$total',
                    key: const Key('workspace.todo.counter'),
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: tokens.textSecondary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const Spacer(),
                  if (total > 0)
                    Text(
                      '$percent%',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: done == total
                            ? tokens.statusSuccess
                            : tokens.textTertiary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (total > 0) ...[
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
              child: FDeterminateProgress(
                value: progress,
                style: .delta(
                  constraints: const .tightFor(height: 3.5),
                  trackDecoration: .shapeDelta(color: tokens.hairline),
                  fillDecoration: .shapeDelta(
                    color: done == total
                        ? tokens.statusSuccess
                        : theme.colors.primary,
                  ),
                ),
              ),
            ),
          ],
          AnimatedDisclosure(
            expanded: _expanded,
            builder: (_) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (todos.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, bottom: 2),
                    child: Text(
                      '暂无待办项，Agent 写入或手动添加的清单会共享于此。',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        color: tokens.textTertiary,
                      ),
                    ),
                  )
                else ...[
                  const SizedBox(height: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 220),
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final item in todos)
                            _buildTodoRow(context, theme, tokens, item),
                        ],
                      ),
                    ),
                  ),
                ],
                if (widget.error != null &&
                    widget.error!.trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    widget.error!,
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11,
                      color: theme.colors.destructive,
                    ),
                  ),
                ],
                if (!widget.readOnly) ...[
                  const SizedBox(height: 6),
                  if (atLimit)
                    Text(
                      '已达单工作区 ${TicketTodoItem.maxItems} 项待办上限，请先清理或完成已有项。',
                      key: const Key('workspace.todo.limitNotice'),
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        color: tokens.textTertiary,
                      ),
                    )
                  else
                    _buildAddRow(context, theme, tokens),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTodoRow(
    BuildContext context,
    FThemeData theme,
    AppVisualTokens tokens,
    TicketTodoItem item,
  ) {
    final isEditing = _editingId == item.id;
    final labelText =
        item.isInProgress && (item.activeForm?.trim().isNotEmpty == true)
        ? item.activeForm!
        : item.content;

    return Padding(
      key: Key('workspace.todo.row.${item.id}'),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          FocusableInteractiveControl(
            key: Key('workspace.todo.toggle.${item.id}'),
            semanticLabel: item.isCompleted
                ? '取消完成 ${item.content}'
                : '完成 ${item.content}',
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            onTap: widget.readOnly || widget.mutating
                ? null
                : () => widget.onToggle?.call(item.id),
            child: MinTargetBox(
              child: Icon(
                item.isCompleted
                    ? FLucideIcons.squareCheck
                    : item.isInProgress
                    ? FLucideIcons.loader
                    : FLucideIcons.square,
                size: 14,
                color: item.isCompleted
                    ? tokens.statusSuccess
                    : item.isInProgress
                    ? theme.colors.primary
                    : tokens.textTertiary,
              ),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: isEditing
                ? KeyboardListener(
                    focusNode: FocusNode(skipTraversal: true),
                    onKeyEvent: (event) {
                      if (event is KeyDownEvent &&
                          event.logicalKey == LogicalKeyboardKey.escape) {
                        _cancelEdit();
                      }
                    },
                    child: TextField(
                      key: Key('workspace.todo.editInput.${item.id}'),
                      controller: _editController,
                      focusNode: _editFocusNode,
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11.5,
                        color: tokens.textPrimary,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 5,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusXs,
                          ),
                          borderSide: BorderSide(color: theme.colors.primary),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusXs,
                          ),
                          borderSide: BorderSide(color: theme.colors.primary),
                        ),
                      ),
                      onSubmitted: (_) => _commitEdit(item),
                      onTapOutside: (_) => _commitEdit(item),
                    ),
                  )
                : FocusableInteractiveControl(
                    key: Key('workspace.todo.label.${item.id}'),
                    semanticLabel: '编辑 ${item.content}',
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusXs,
                    ),
                    onTap: widget.readOnly ? null : () => _startEditing(item),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 24),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: Text(
                            labelText,
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11.5,
                              color: item.isCompleted
                                  ? tokens.textTertiary
                                  : tokens.textPrimary,
                              decoration: item.isCompleted
                                  ? TextDecoration.lineThrough
                                  : null,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
          ),
          const SizedBox(width: 4),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(
              color: item.isAgent ? tokens.statusInfoSurface : tokens.hover,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
            ),
            child: Text(
              item.isAgent ? 'Agent' : '我',
              style: theme.typography.body.xs.copyWith(
                fontSize: 9.5,
                fontWeight: FontWeight.w600,
                color: item.isAgent ? tokens.statusInfo : tokens.textSecondary,
              ),
            ),
          ),
          if (!widget.readOnly) ...[
            const SizedBox(width: 2),
            FocusableInteractiveControl(
              key: Key('workspace.todo.delete.${item.id}'),
              semanticLabel: '删除 ${item.content}',
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
              onTap: widget.mutating
                  ? null
                  : () => widget.onDelete?.call(item.id),
              child: MinTargetBox(
                child: Icon(
                  FLucideIcons.trash2,
                  size: 12.5,
                  color: tokens.textTertiary,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAddRow(
    BuildContext context,
    FThemeData theme,
    AppVisualTokens tokens,
  ) {
    return Row(
      children: [
        Expanded(
          child: TextField(
            key: const Key('workspace.todo.addInput'),
            controller: _addController,
            focusNode: _addFocusNode,
            enabled: !widget.mutating,
            style: theme.typography.body.xs.copyWith(
              fontSize: 11.5,
              color: tokens.textPrimary,
            ),
            decoration: InputDecoration(
              isDense: true,
              hintText: '+ 添加待办事项…',
              hintStyle: theme.typography.body.xs.copyWith(
                fontSize: 11.5,
                color: tokens.textTertiary,
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 8,
                vertical: 6,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                borderSide: BorderSide(color: tokens.hairline),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                borderSide: BorderSide(color: tokens.hairline),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                borderSide: BorderSide(color: theme.colors.primary),
              ),
            ),
            onSubmitted: (_) => _submitAdd(),
          ),
        ),
        const SizedBox(width: 4),
        FocusableInteractiveControl(
          key: const Key('workspace.todo.addSubmit'),
          semanticLabel: '添加待办',
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          onTap: widget.mutating ? null : _submitAdd,
          child: MinTargetBox(
            child: Icon(
              FLucideIcons.plus,
              size: 14,
              color: theme.colors.primary,
            ),
          ),
        ),
      ],
    );
  }
}
