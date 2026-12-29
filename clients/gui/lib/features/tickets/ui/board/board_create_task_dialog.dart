import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../../governance/state/governance_bloc.dart';
import '../../../main_session/state/main_session_bloc.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/form_error_banner.dart';
import '../../../../core/widgets/layout_primitives.dart';

/// Opens the `+ 新建任务` modal dialog for creating a task with optional
/// project, role, prerequisite dependencies (`dependsOn`), and start mode
/// (`immediate` vs `backlog`).
Future<void> showBoardCreateTaskDialog(
  BuildContext context, {
  required GovernanceState gov,
  required List<TicketSummary> existingTickets,
}) async {
  final connBloc = context.read<ConnectionBloc>();
  final mainSessionBloc = context.read<MainSessionBloc>();
  final toast = ActionToastScope.maybeOf(context);

  await showFDialog<void>(
    context: context,
    builder: (dialogCtx, style, animation) => _BoardCreateTaskDialog(
      style: style,
      animation: animation,
      gov: gov,
      existingTickets: existingTickets,
      onSubmit:
          ({
            required String text,
            String? scope,
            String? role,
            required List<String> dependsOn,
            required String startMode,
          }) async {
            if (!connBloc.state.isConnected) {
              throw const SuperAgentApiException(503, '尚未连接到 Hub');
            }
            await mainSessionBloc.createTask(
              text: text,
              scope: scope,
              role: role,
              dependsOn: dependsOn.isEmpty ? null : dependsOn,
              startMode: startMode,
            );
            toast?.showInfo(
              startMode == 'backlog'
                  ? '任务已加入积压队列'
                  : (dependsOn.isNotEmpty ? '任务已创建，将在前置完成后自动启动' : '任务已创建并开始执行'),
            );
          },
    ),
  );
}

class _BoardCreateTaskDialog extends StatefulWidget {
  final FDialogStyle style;
  final Animation<double> animation;
  final GovernanceState gov;
  final List<TicketSummary> existingTickets;
  final Future<void> Function({
    required String text,
    String? scope,
    String? role,
    required List<String> dependsOn,
    required String startMode,
  })
  onSubmit;

  const _BoardCreateTaskDialog({
    required this.style,
    required this.animation,
    required this.gov,
    required this.existingTickets,
    required this.onSubmit,
  });

  @override
  State<_BoardCreateTaskDialog> createState() => _BoardCreateTaskDialogState();
}

class _BoardCreateTaskDialogState extends State<_BoardCreateTaskDialog> {
  static const _noneSentinel = '__none__';

  final _promptController = TextEditingController();
  String _selectedScope = _noneSentinel;
  String _selectedRole = _noneSentinel;
  Set<String> _selectedDeps = {};
  String _startMode = 'immediate';
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _promptController.dispose();
    super.dispose();
  }

  Map<String, String> _projectItems() {
    final map = <String, String>{'不限项目': _noneSentinel};
    for (final p in widget.gov.projects) {
      map[p.name] = p.name;
    }
    return map;
  }

  Map<String, String> _roleItems() {
    final map = <String, String>{'自动分配': _noneSentinel};
    for (final r in widget.gov.roles) {
      map[r.name] = r.name;
    }
    return map;
  }

  Map<String, String> _depItems() {
    final map = <String, String>{};
    for (final t in widget.existingTickets) {
      if (t.phase.isArchived) continue;
      final title = t.displayTitle;
      final short = title.length > 26 ? '${title.substring(0, 26)}…' : title;
      map['$short (${t.id})'] = t.id;
    }
    return map;
  }

  Future<void> _handleSubmit() async {
    final text = _promptController.text.trim();
    if (text.isEmpty) {
      setState(() => _error = '请填写任务要求');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.onSubmit(
        text: text,
        scope: _selectedScope == _noneSentinel ? null : _selectedScope,
        role: _selectedRole == _noneSentinel ? null : _selectedRole,
        dependsOn: _selectedDeps.toList()..sort(),
        startMode: _startMode,
      );
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = formatHubError(e, fallbackPrefix: '创建任务失败');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final helperStyle = theme.typography.body.xs.copyWith(
      fontSize: 11,
      color: theme.colors.mutedForeground,
    );
    final projectItems = _projectItems();
    final roleItems = _roleItems();
    final depItems = _depItems();

    return FDialog(
      style: widget.style,
      animation: widget.animation,
      constraints: responsiveDialogConstraints(
        context,
        minWidth: 460,
        maxWidth: 560,
      ),
      builder: (_, _) => Padding(
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: responsiveDialogMaxHeight(
              context,
              maxHeight: 580,
              reservedHeight: 38,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: tokens.hairline)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '新建任务',
                        style: theme.typography.body.md.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    AppIconButton(
                      semanticLabel: '关闭',
                      variant: FButtonVariant.ghost,
                      size: FButtonSizeVariant.xs,
                      onPress: _submitting
                          ? null
                          : () => Navigator.of(context).pop(),
                      child: const Icon(FLucideIcons.x, size: 15),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: FSelect<String>(
                              key: const Key(
                                'shell.board.create.projectSelect',
                              ),
                              label: const Text('关联项目'),
                              items: projectItems,
                              control: FSelectControl.lifted(
                                value:
                                    projectItems.containsValue(_selectedScope)
                                    ? _selectedScope
                                    : _noneSentinel,
                                onChange: (v) {
                                  if (v != null) {
                                    setState(() => _selectedScope = v);
                                  }
                                },
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: FSelect<String>(
                              key: const Key('shell.board.create.roleSelect'),
                              label: const Text('指定角色'),
                              items: roleItems,
                              control: FSelectControl.lifted(
                                value: roleItems.containsValue(_selectedRole)
                                    ? _selectedRole
                                    : _noneSentinel,
                                onChange: (v) {
                                  if (v != null) {
                                    setState(() => _selectedRole = v);
                                  }
                                },
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      FTextField.multiline(
                        key: const Key('shell.board.create.promptField'),
                        control: FTextFieldControl.managed(
                          controller: _promptController,
                          onChange: (_) {
                            if (_error != null) setState(() => _error = null);
                          },
                        ),
                        label: const Text('任务要求'),
                        description: Text(
                          '支持 Markdown，描述要完成的目标、验收标准或上下文',
                          style: helperStyle,
                        ),
                        hint: '例如：补充单元测试并修复边界条件…',
                        minLines: 4,
                        maxLines: 6,
                      ),
                      if (depItems.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        FMultiSelect<String>(
                          key: const Key('shell.board.create.depsSelect'),
                          label: const Text('前置依赖'),
                          description: Text(
                            '可选：所选工单全部完成后再自动启动本任务',
                            style: helperStyle,
                          ),
                          hint: const Text('选择前置工单（可多选）'),
                          items: depItems,
                          control: FMultiValueControl.lifted(
                            value: _selectedDeps,
                            onChange: (next) =>
                                setState(() => _selectedDeps = next),
                          ),
                          contentEmptyBuilder: (_, style) => Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 12,
                            ),
                            child: Text(
                              '暂无可选前置工单',
                              style: style.emptyTextStyle,
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      Text(
                        '启动方式',
                        style: theme.typography.body.xs.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          FButton(
                            key: const Key('shell.board.create.mode.immediate'),
                            variant: _startMode == 'immediate'
                                ? FButtonVariant.primary
                                : FButtonVariant.outline,
                            size: FButtonSizeVariant.xs,
                            mainAxisSize: MainAxisSize.min,
                            onPress: () =>
                                setState(() => _startMode = 'immediate'),
                            child: const Text('就绪即开始'),
                          ),
                          FButton(
                            key: const Key('shell.board.create.mode.backlog'),
                            variant: _startMode == 'backlog'
                                ? FButtonVariant.primary
                                : FButtonVariant.outline,
                            size: FButtonSizeVariant.xs,
                            mainAxisSize: MainAxisSize.min,
                            onPress: () =>
                                setState(() => _startMode = 'backlog'),
                            child: const Text('先放积压'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _startMode == 'backlog'
                            ? '仅创建任务卡片，稍后可在看板手动点击「立即开始」'
                            : '无未完成前置时立即派发执行，有前置则完成后自动启动',
                        style: helperStyle,
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: 10),
                        FormErrorBanner.inline(
                          message: _error!,
                          style: theme.typography.body.xs.copyWith(
                            color: theme.colors.destructive,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.only(top: 14),
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: tokens.hairline)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    FButton(
                      key: const Key('shell.board.create.cancelButton'),
                      variant: FButtonVariant.outline,
                      size: FButtonSizeVariant.sm,
                      mainAxisSize: MainAxisSize.min,
                      onPress: _submitting
                          ? null
                          : () => Navigator.of(context).pop(),
                      child: const Text('取消'),
                    ),
                    const SizedBox(width: 10),
                    FButton(
                      key: const Key('shell.board.create.submitButton'),
                      size: FButtonSizeVariant.sm,
                      mainAxisSize: MainAxisSize.min,
                      onPress: _submitting ? null : _handleSubmit,
                      child: Text(_submitting ? '创建中…' : '创建任务'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
