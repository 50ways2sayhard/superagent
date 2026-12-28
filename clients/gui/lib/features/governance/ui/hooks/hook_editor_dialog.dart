import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../state/governance_bloc.dart';
import '../shared/governance_editor_dialog.dart';

/// Opens a modal dialog to create or edit a global/project lifecycle Hook.
/// Automatically dismisses when `GovernanceState.saveSuccessNonce` advances
/// after a save, and stays open on validation or server errors so user edits
/// are preserved.
Future<void> showHookEditorDialog(
  BuildContext context, {
  HookConfigView? existing,
  String? presetProjectId,
  String? presetProjectName,
  required List<ProjectView> projects,
}) {
  return showGovernanceEditorDialog(
    context,
    dialogKey: const Key('hooks.editor.dialog'),
    minWidth: 360,
    maxWidth: 560,
    builder: (dialogCtx, conn, gov, onCancel, markAwaitingSave) =>
        _HookEditorDialog(
          existing: existing,
          presetProjectId: presetProjectId,
          presetProjectName: presetProjectName,
          projects: projects,
          gov: gov,
          onCancel: onCancel,
          onSubmit: (hook) {
            if (!markAwaitingSave(action: 'hook.save', targetId: hook.id)) {
              return;
            }
            dialogCtx.read<GovernanceBloc>().add(
              GovernanceHookSaved(hook: hook, renameFrom: existing?.id),
            );
          },
        ),
  );
}

class _HookEditorDialog extends StatefulWidget {
  final HookConfigView? existing;
  final String? presetProjectId;
  final String? presetProjectName;
  final List<ProjectView> projects;
  final GovernanceState gov;
  final VoidCallback onCancel;
  final ValueChanged<HookConfigView> onSubmit;

  const _HookEditorDialog({
    this.existing,
    this.presetProjectId,
    this.presetProjectName,
    required this.projects,
    required this.gov,
    required this.onCancel,
    required this.onSubmit,
  });

  @override
  State<_HookEditorDialog> createState() => _HookEditorDialogState();
}

class _HookEditorDialogState extends State<_HookEditorDialog> {
  late final TextEditingController _idCtrl;
  late final TextEditingController _nameCtrl;
  late final TextEditingController _commandCtrl;
  late final TextEditingController _cwdCtrl;
  late final TextEditingController _timeoutCtrl;
  late final TextEditingController _priorityCtrl;
  late bool _enabled;
  late String _scope;
  String? _projectKey;
  late bool _onCompleted;
  late bool _onCancelled;
  late String _visibility;
  String? _error;

  @override
  void initState() {
    super.initState();
    final ex = widget.existing;
    _idCtrl = TextEditingController(text: ex?.id ?? '');
    _nameCtrl = TextEditingController(text: ex?.name ?? '');
    _commandCtrl = TextEditingController(text: ex?.action.command ?? '');
    _cwdCtrl = TextEditingController(text: ex?.action.cwd ?? 'project');
    _timeoutCtrl = TextEditingController(
      text: '${((ex?.action.timeoutMs ?? 60000) / 1000).round()}',
    );
    _priorityCtrl = TextEditingController(text: '${ex?.priority ?? 100}');
    _enabled = ex?.enabled ?? true;
    final hasPreset =
        (widget.presetProjectId?.isNotEmpty ?? false) ||
        (widget.presetProjectName?.isNotEmpty ?? false);
    _scope = ex?.scope ?? (hasPreset ? 'project' : 'project');
    _projectKey =
        ex?.projectId ??
        ex?.project ??
        widget.presetProjectId ??
        widget.presetProjectName ??
        (widget.projects.isNotEmpty
            ? (widget.projects.first.id ?? widget.projects.first.name)
            : null);
    final events = ex?.on ?? const ['plan.completed'];
    _onCompleted = events.contains('plan.completed');
    _onCancelled = events.contains('plan.cancelled');
    _visibility = ex?.visibility ?? 'summary';
  }

  @override
  void dispose() {
    _idCtrl.dispose();
    _nameCtrl.dispose();
    _commandCtrl.dispose();
    _cwdCtrl.dispose();
    _timeoutCtrl.dispose();
    _priorityCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final id = _idCtrl.text.trim();
    final name = _nameCtrl.text.trim();
    final command = _commandCtrl.text.trim();
    final cwd = _cwdCtrl.text.trim().isEmpty ? 'project' : _cwdCtrl.text.trim();
    final timeoutSec = int.tryParse(_timeoutCtrl.text.trim());
    final priority = int.tryParse(_priorityCtrl.text.trim()) ?? 100;
    final on = <String>[
      if (_onCompleted) 'plan.completed',
      if (_onCancelled) 'plan.cancelled',
    ];
    if (id.isEmpty ||
        !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$').hasMatch(id)) {
      setState(() => _error = '$hookIdLabel仅支持字母、数字、点、下划线和短横线（1-64 字符）');
      return;
    }
    if (name.isEmpty) {
      setState(() => _error = '请输入名称');
      return;
    }
    if (command.isEmpty) {
      setState(() => _error = '请输入执行命令');
      return;
    }
    if (on.isEmpty) {
      setState(() => _error = '请至少选择一个触发时机');
      return;
    }
    if (timeoutSec == null || timeoutSec < 1 || timeoutSec > 600) {
      setState(() => _error = '超时时间需在 1 ~ 600 秒之间');
      return;
    }
    ProjectView? matched;
    if (_scope == 'project') {
      final key = _projectKey?.trim();
      for (final p in widget.projects) {
        if (p.id == key || p.name == key) {
          matched = p;
          break;
        }
      }
      if (matched == null && (key == null || key.isEmpty)) {
        setState(() => _error = '项目级 Hook 必须绑定一个项目');
        return;
      }
    }

    setState(() => _error = null);
    widget.onSubmit(
      HookConfigView(
        id: id,
        name: name,
        enabled: _enabled,
        scope: _scope,
        projectId: _scope == 'project' ? matched?.id : null,
        project: _scope == 'project' ? (matched?.name ?? _projectKey) : null,
        on: on,
        priority: priority,
        action: HookCommandActionView(
          command: command,
          cwd: cwd,
          timeoutMs: timeoutSec * 1000,
        ),
        visibility: _visibility,
        vars: widget.existing?.vars ?? const {},
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isEdit = widget.existing != null;
    final isSaving = widget.gov.isSaving;
    final errorText = _error ?? widget.gov.saveError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          isEdit ? '编辑 Hook' : '新建生命周期 Hook',
          style: theme.typography.body.md.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(hookIdLabel, style: theme.typography.body.xs),
                  const SizedBox(height: 4),
                  FTextField(
                    key: const Key('hooks.editor.id'),
                    control: FTextFieldControl.managed(controller: _idCtrl),
                    hint: '例如：superagent-cleanup',
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('显示名称', style: theme.typography.body.xs),
                  const SizedBox(height: 4),
                  FTextField(
                    key: const Key('hooks.editor.name'),
                    control: FTextFieldControl.managed(controller: _nameCtrl),
                    hint: '例如：验收后清理工作区',
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Text('作用域：', style: theme.typography.body.xs),
            const SizedBox(width: 8),
            FButton(
              variant: _scope == 'project'
                  ? FButtonVariant.primary
                  : FButtonVariant.outline,
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              onPress: () => setState(() => _scope = 'project'),
              child: const Text('项目级'),
            ),
            const SizedBox(width: 6),
            FButton(
              variant: _scope == 'global'
                  ? FButtonVariant.primary
                  : FButtonVariant.outline,
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              onPress: () => setState(() => _scope = 'global'),
              child: const Text('全局'),
            ),
            const Spacer(),
            FCheckbox(
              value: _enabled,
              label: const Text('启用'),
              onChange: (v) => setState(() => _enabled = v),
            ),
          ],
        ),
        if (_scope == 'project') ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final p in widget.projects)
                FButton(
                  variant: (_projectKey == p.id || _projectKey == p.name)
                      ? FButtonVariant.secondary
                      : FButtonVariant.outline,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPress: () => setState(() => _projectKey = p.id ?? p.name),
                  child: Text('@${p.name}'),
                ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        Text('触发时机', style: theme.typography.body.xs),
        const SizedBox(height: 6),
        Wrap(
          spacing: 14,
          children: [
            FCheckbox(
              value: _onCompleted,
              label: const Text('验收通过后（plan.completed）'),
              onChange: (v) => setState(() => _onCompleted = v),
            ),
            FCheckbox(
              value: _onCancelled,
              label: const Text('计划取消后（plan.cancelled）'),
              onChange: (v) => setState(() => _onCancelled = v),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          '执行命令（环境变量与目标工作区列表见 SA_HOOK_CONTEXT_FILE）',
          style: theme.typography.body.xs,
        ),
        const SizedBox(height: 4),
        FTextField.multiline(
          key: const Key('hooks.editor.command'),
          control: FTextFieldControl.managed(controller: _commandCtrl),
          minLines: 2,
          maxLines: 4,
          hint:
              './scripts/clean-workspace.sh --context "\$SA_HOOK_CONTEXT_FILE"',
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '工作目录 (project / hub_dir / 路径)',
                    style: theme.typography.body.xs,
                  ),
                  const SizedBox(height: 4),
                  FTextField(
                    key: const Key('hooks.editor.cwd'),
                    control: FTextFieldControl.managed(controller: _cwdCtrl),
                    hint: 'project',
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('超时 (秒)', style: theme.typography.body.xs),
                  const SizedBox(height: 4),
                  FTextField(
                    control: FTextFieldControl.managed(
                      controller: _timeoutCtrl,
                    ),
                    hint: '60',
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('优先级', style: theme.typography.body.xs),
                  const SizedBox(height: 4),
                  FTextField(
                    control: FTextFieldControl.managed(
                      controller: _priorityCtrl,
                    ),
                    hint: '100',
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Text('可见性：', style: theme.typography.body.xs),
            const SizedBox(width: 8),
            for (final opt in const [
              ('summary', '回执摘要'),
              ('on_failure', '仅失败告警'),
              ('silent', '静默（失败仍告警）'),
            ])
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: FButton(
                  variant: _visibility == opt.$1
                      ? FButtonVariant.secondary
                      : FButtonVariant.outline,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPress: () => setState(() => _visibility = opt.$1),
                  child: Text(opt.$2),
                ),
              ),
          ],
        ),
        if (errorText != null) ...[
          const SizedBox(height: 10),
          Container(
            key: const Key('hooks.editor.error'),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: tokens.dangerSurface,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              errorText,
              style: theme.typography.body.xs.copyWith(
                color: tokens.dangerText,
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            FButton(
              key: const Key('hooks.editor.cancel'),
              variant: FButtonVariant.outline,
              mainAxisSize: MainAxisSize.min,
              onPress: isSaving ? null : widget.onCancel,
              child: const Text('取消'),
            ),
            const SizedBox(width: 8),
            FButton(
              key: const Key('hooks.editor.save'),
              variant: FButtonVariant.primary,
              mainAxisSize: MainAxisSize.min,
              onPress: isSaving ? null : _submit,
              child: Text(isSaving ? '保存中…' : (isEdit ? '保存' : '创建')),
            ),
          ],
        ),
      ],
    );
  }
}
