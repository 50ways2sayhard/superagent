import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/app_divider.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../state/governance_bloc.dart';
import '../shared/governance_editor_dialog.dart';
import '../shared/governance_unsaved_guard.dart';
import 'hook_test_result_panel.dart';
import '../../../../core/platform/system_fonts.dart';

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
    title: existing != null ? '编辑生命周期 Hook' : '新建生命周期 Hook',
    showDefaultHeader: false,
    dialogKey: const Key('hooks.editor.dialog'),
    minWidth: 480,
    maxWidth: 600,
    scrollable: false,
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
  late bool _advancedOpen;
  bool _isTesting = false;
  HookTestResultView? _testResult;
  _HookTestSnapshot? _testedSnapshot;
  int _testSeq = 0;
  final ScrollController _scrollCtrl = ScrollController();
  final GlobalKey _testResultAnchorKey = GlobalKey();
  String? _error;
  late _HookFormSnapshot _baselineSnapshot;
  late String _lastAdvancedSummaryKey;
  GovernanceEditorDirtyRegistry? _dirtyRegistry;

  bool _checkDirty() => _isDirty;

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
    _scope =
        ex?.scope ??
        (hasPreset || widget.projects.isNotEmpty ? 'project' : 'global');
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
    _advancedOpen =
        ex != null &&
        (ex.action.cwd != 'project' ||
            ex.action.timeoutMs != 60000 ||
            ex.priority != 100 ||
            ex.visibility != 'summary');
    _baselineSnapshot = _currentSnapshot();
    _lastAdvancedSummaryKey = _advancedSummaryKey();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextRegistry = GovernanceEditorGuardScope.maybeOf(context);
    if (!identical(_dirtyRegistry, nextRegistry)) {
      _dirtyRegistry?.unregister(_checkDirty);
      _dirtyRegistry = nextRegistry;
      _dirtyRegistry?.register(
        _checkDirty,
        title: '放弃未保存的 Hook 修改？',
        description: '当前生命周期 Hook 配置有尚未保存的更改，关闭后将丢失。',
      );
    }
  }

  _HookFormSnapshot _currentSnapshot() {
    final projectOptions = _buildProjectOptions();
    final effectiveProjectKey = _scope == 'project'
        ? _resolveEffectiveProjectKey(projectOptions)
        : null;
    return _HookFormSnapshot(
      id: _idCtrl.text.trim(),
      name: _nameCtrl.text.trim(),
      command: _commandCtrl.text.trim(),
      cwd: _cwdCtrl.text.trim(),
      timeout: _timeoutCtrl.text.trim(),
      priority: _priorityCtrl.text.trim(),
      enabled: _enabled,
      scope: _scope,
      projectKey: effectiveProjectKey,
      onCompleted: _onCompleted,
      onCancelled: _onCancelled,
      visibility: _visibility,
    );
  }

  _HookTestSnapshot _currentTestSnapshot() {
    final projectOptions = _buildProjectOptions();
    final effectiveProjectKey = _scope == 'project'
        ? _resolveEffectiveProjectKey(projectOptions)
        : null;
    return _HookTestSnapshot(
      id: _idCtrl.text.trim(),
      name: _nameCtrl.text.trim(),
      command: _commandCtrl.text.trim(),
      cwd: _cwdCtrl.text.trim(),
      timeout: _timeoutCtrl.text.trim(),
      scope: _scope,
      projectKey: effectiveProjectKey,
      onCompleted: _onCompleted,
      onCancelled: _onCancelled,
    );
  }

  String _advancedSummaryKey() =>
      '${_cwdCtrl.text.trim()}\u0000${_timeoutCtrl.text.trim()}\u0000${_priorityCtrl.text.trim()}';

  bool get _isDirty => _currentSnapshot() != _baselineSnapshot;

  @override
  void dispose() {
    _dirtyRegistry?.unregister(_checkDirty);
    _scrollCtrl.dispose();
    _idCtrl.dispose();
    _nameCtrl.dispose();
    _commandCtrl.dispose();
    _cwdCtrl.dispose();
    _timeoutCtrl.dispose();
    _priorityCtrl.dispose();
    super.dispose();
  }

  void _clearTestResultIfStaleLocked() {
    if (_testedSnapshot == null) return;
    if (_currentTestSnapshot() == _testedSnapshot) return;
    if (_isTesting || _testResult != null) {
      _testSeq++;
      _isTesting = false;
      _testResult = null;
    }
    _testedSnapshot = null;
  }

  void _onTestRelevantFieldChanged({bool updateAdvancedSummary = false}) {
    final shouldClear =
        _testedSnapshot != null &&
        (_isTesting || _testResult != null) &&
        _currentTestSnapshot() != _testedSnapshot;
    final nextSummaryKey = updateAdvancedSummary ? _advancedSummaryKey() : null;
    final summaryChanged =
        updateAdvancedSummary && nextSummaryKey != _lastAdvancedSummaryKey;
    if (!shouldClear && !summaryChanged) return;
    if (shouldClear) {
      _testSeq++;
    }
    setState(() {
      if (shouldClear) {
        _isTesting = false;
        _testResult = null;
        _testedSnapshot = null;
      }
      if (summaryChanged && nextSummaryKey != null) {
        _lastAdvancedSummaryKey = nextSummaryKey;
      }
    });
  }

  void _scrollTestResultIntoView() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final anchorCtx = _testResultAnchorKey.currentContext;
      if (anchorCtx != null) {
        Scrollable.ensureVisible(
          anchorCtx,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
          alignment: 1.0,
        );
      }
    });
  }

  String _visibilityShortLabel(String value) => switch (value) {
    'on_failure' => '仅失败告警',
    'silent' => '静默',
    _ => '回执摘要',
  };

  HookConfigView? _buildDraft() {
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
      return null;
    }
    if (name.isEmpty) {
      setState(() => _error = '请输入名称');
      return null;
    }
    if (command.isEmpty) {
      setState(() => _error = '请输入执行命令');
      return null;
    }
    if (on.isEmpty) {
      setState(() => _error = '请至少选择一个触发时机');
      return null;
    }
    if (timeoutSec == null || timeoutSec < 1 || timeoutSec > 600) {
      setState(() {
        _advancedOpen = true;
        _error = '超时时间需在 1 ~ 600 秒之间';
      });
      return null;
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
        return null;
      }
    }

    setState(() => _error = null);
    return HookConfigView(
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
    );
  }

  void _submit() {
    final draft = _buildDraft();
    if (draft == null) return;
    widget.onSubmit(draft);
  }

  Future<void> _runTest() async {
    final draft = _buildDraft();
    if (draft == null) return;
    final bloc = context.read<GovernanceBloc>();
    final seq = ++_testSeq;
    final testedSnapshot = _currentTestSnapshot();
    setState(() {
      _isTesting = true;
      _testResult = null;
      _testedSnapshot = testedSnapshot;
    });
    _scrollTestResultIntoView();
    try {
      final res = await bloc.testHookDraft(
        id: widget.existing?.id,
        hook: draft,
        event: draft.on.first,
      );
      if (!mounted || seq != _testSeq) return;
      setState(() {
        _isTesting = false;
        _testResult = res;
      });
      _scrollTestResultIntoView();
    } catch (e) {
      if (!mounted || seq != _testSeq) return;
      setState(() {
        _isTesting = false;
        _testResult = HookTestResultView(
          ok: false,
          hookId: draft.id,
          hookName: draft.name,
          event: draft.on.first,
          cwd: '',
          status: 'failed',
          durationMs: 0,
          timedOut: false,
          error: formatHubError(e, fallbackPrefix: '测试$hookTabLabel失败'),
        );
      });
      _scrollTestResultIntoView();
    }
  }

  List<({String key, String label})> _buildProjectOptions() {
    final options = <({String key, String label})>[
      for (final p in widget.projects)
        (key: p.id ?? p.name, label: '@${p.name}'),
    ];
    final currentKey = _projectKey?.trim();
    if (currentKey != null && currentKey.isNotEmpty) {
      final found = widget.projects.any(
        (p) => p.id == currentKey || p.name == currentKey,
      );
      if (!found) {
        options.add((key: currentKey, label: '@$currentKey'));
      }
    }
    return options;
  }

  String? _resolveEffectiveProjectKey(
    List<({String key, String label})> options,
  ) {
    final currentKey = _projectKey?.trim();
    if (currentKey == null || currentKey.isEmpty) {
      return options.isNotEmpty ? options.first.key : null;
    }
    for (final p in widget.projects) {
      if (p.id == currentKey || p.name == currentKey) {
        return p.id ?? p.name;
      }
    }
    return currentKey;
  }

  Widget _responsivePair({
    required bool isNarrow,
    required Widget first,
    required Widget second,
    int firstFlex = 1,
    int secondFlex = 1,
    double gap = 10,
  }) {
    if (isNarrow) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          first,
          SizedBox(height: gap),
          second,
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: firstFlex, child: first),
        SizedBox(width: gap),
        Expanded(flex: secondFlex, child: second),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final existing = widget.existing;
    final isEdit = existing != null;
    final isSaving = widget.gov.isSaving;
    final isTesting = _isTesting;
    final testRes = _testResult;
    final errorText = _error ?? widget.gov.saveError;
    final projectOptions = _buildProjectOptions();
    final effectiveProjectKey = _resolveEffectiveProjectKey(projectOptions);
    final projectLabels = {for (final o in projectOptions) o.key: o.label};
    final cwdSummary = _cwdCtrl.text.trim().isEmpty
        ? 'project'
        : _cwdCtrl.text.trim();
    final timeoutSummary = _timeoutCtrl.text.trim().isEmpty
        ? '60'
        : _timeoutCtrl.text.trim();
    final prioritySummary = _priorityCtrl.text.trim().isEmpty
        ? '100'
        : _priorityCtrl.text.trim();
    final visibilitySummary = _visibilityShortLabel(_visibility);

    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: responsiveDialogMaxHeight(context, maxHeight: 740),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // Fixed Header
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 16, 14),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: tokens.softCard,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusSm,
                      ),
                    ),
                    child: Icon(
                      FLucideIcons.webhook,
                      size: 16,
                      color: tokens.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SemanticHeading(
                          level: 2,
                          child: Text(
                            isEdit ? '编辑生命周期 Hook' : '新建生命周期 Hook',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.typography.body.md.copyWith(
                              fontWeight: FontWeight.w600,
                              color: tokens.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        if (isEdit)
                          Text(
                            existing.id,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: buildMonoTextStyle(
                              base: theme.typography.body.xs,
                              color: tokens.textTertiary,
                            ),
                          )
                        else
                          Text(
                            '在计划验收通过或取消后自动执行本机脚本',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.typography.body.xs.copyWith(
                              color: tokens.textTertiary,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _enabled ? '启用' : '停用',
                    maxLines: 1,
                    softWrap: false,
                    style: theme.typography.body.xs.copyWith(
                      color: _enabled
                          ? tokens.textSecondary
                          : tokens.textTertiary,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Transform.scale(
                    scale: 0.72,
                    alignment: Alignment.centerRight,
                    child: FSwitch(
                      key: const Key('hooks.editor.enabled'),
                      semanticsLabel: '启用 Hook',
                      value: _enabled,
                      enabled: !isSaving,
                      onChange: (v) => setState(() => _enabled = v),
                    ),
                  ),
                  const SizedBox(width: 4),
                  AppIconButton(
                    key: const Key('hooks.editor.close'),
                    semanticLabel: '关闭',
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    onPress: isSaving ? null : widget.onCancel,
                    child: const Icon(FLucideIcons.x, size: 15),
                  ),
                ],
              ),
            ),
            const AppDivider(),

            // Scrollable Body
            Flexible(
              child: SingleChildScrollView(
                controller: _scrollCtrl,
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                child: LayoutBuilder(
                  builder: (ctx, constraints) {
                    final isNarrow = constraints.maxWidth < 420;
                    final scopeSelect = FSelect<String>(
                      key: const Key('hooks.editor.scope'),
                      label: const Text('作用域'),
                      enabled: !isSaving,
                      items: const {'项目级': 'project', '全局（全部项目）': 'global'},
                      control: FSelectControl.lifted(
                        value: _scope,
                        onChange: (v) {
                          if (v == null || v == _scope) return;
                          setState(() {
                            _scope = v;
                            if (v == 'project' &&
                                (_projectKey == null ||
                                    _projectKey!.trim().isEmpty) &&
                                widget.projects.isNotEmpty) {
                              _projectKey =
                                  widget.projects.first.id ??
                                  widget.projects.first.name;
                            }
                            _clearTestResultIfStaleLocked();
                          });
                        },
                      ),
                    );
                    final projectField = projectOptions.isNotEmpty
                        ? FSelect<String>.rich(
                            key: const Key('hooks.editor.project'),
                            label: const Text('绑定项目'),
                            enabled: !isSaving,
                            format: (v) => projectLabels[v] ?? '@$v',
                            control: FSelectControl.lifted(
                              value: effectiveProjectKey,
                              onChange: (v) {
                                if (v == null || v == effectiveProjectKey) {
                                  return;
                                }
                                setState(() {
                                  _projectKey = v;
                                  _clearTestResultIfStaleLocked();
                                });
                              },
                            ),
                            children: [
                              for (final o in projectOptions)
                                FSelectItem(title: Text(o.label), value: o.key),
                            ],
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '绑定项目',
                                style: theme.typography.body.sm.copyWith(
                                  fontWeight: FontWeight.w500,
                                  color: tokens.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 9,
                                ),
                                decoration: BoxDecoration(
                                  color: tokens.softCard,
                                  borderRadius: BorderRadius.circular(
                                    AppVisualTokens.radiusSm,
                                  ),
                                  border: Border.all(
                                    color: tokens.borderSubtle,
                                  ),
                                ),
                                child: Text(
                                  '暂无可选项目，请切换为全局作用域',
                                  style: theme.typography.body.xs.copyWith(
                                    color: tokens.textTertiary,
                                  ),
                                ),
                              ),
                            ],
                          );

                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Section 1: 基本信息
                        const _SectionLabel('基本信息'),
                        const SizedBox(height: 8),
                        _responsivePair(
                          isNarrow: isNarrow,
                          firstFlex: 6,
                          secondFlex: 5,
                          first: FTextField(
                            key: const Key('hooks.editor.name'),
                            enabled: !isSaving,
                            control: FTextFieldControl.managed(
                              controller: _nameCtrl,
                              onChange: (_) => _onTestRelevantFieldChanged(),
                            ),
                            label: const Text('显示名称'),
                            hint: '例如：验收后清理工作区',
                          ),
                          second: FTextField(
                            key: const Key('hooks.editor.id'),
                            enabled: !isSaving,
                            control: FTextFieldControl.managed(
                              controller: _idCtrl,
                              onChange: (_) => _onTestRelevantFieldChanged(),
                            ),
                            label: Text(hookIdLabel),
                            hint: '例如：superagent-cleanup',
                          ),
                        ),
                        const SizedBox(height: 16),

                        // Section 2: 触发范围与时机
                        const _SectionLabel('触发范围与时机'),
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: tokens.card,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusMd,
                            ),
                            border: Border.all(color: tokens.borderSubtle),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_scope == 'project')
                                _responsivePair(
                                  isNarrow: isNarrow,
                                  gap: 12,
                                  first: scopeSelect,
                                  second: projectField,
                                )
                              else
                                scopeSelect,
                              const SizedBox(height: 14),
                              const AppDivider(),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Text(
                                    '触发时机',
                                    style: theme.typography.body.sm.copyWith(
                                      fontWeight: FontWeight.w500,
                                      color: tokens.textPrimary,
                                    ),
                                  ),
                                  const Spacer(),
                                  Text(
                                    '至少选一项',
                                    style: theme.typography.body.xs.copyWith(
                                      color: tokens.textTertiary,
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              _responsivePair(
                                isNarrow: isNarrow,
                                gap: 10,
                                first: _TriggerEventTile(
                                  key: const Key(
                                    'hooks.editor.event.completed',
                                  ),
                                  title: '验收通过后',
                                  eventCode: 'plan.completed',
                                  selected: _onCompleted,
                                  enabled: !isSaving,
                                  onTap: () {
                                    setState(() {
                                      _onCompleted = !_onCompleted;
                                      _clearTestResultIfStaleLocked();
                                    });
                                  },
                                ),
                                second: _TriggerEventTile(
                                  key: const Key(
                                    'hooks.editor.event.cancelled',
                                  ),
                                  title: '计划取消后',
                                  eventCode: 'plan.cancelled',
                                  selected: _onCancelled,
                                  enabled: !isSaving,
                                  onTap: () {
                                    setState(() {
                                      _onCancelled = !_onCancelled;
                                      _clearTestResultIfStaleLocked();
                                    });
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),

                        // Section 3: 执行脚本
                        const _SectionLabel('执行脚本'),
                        const SizedBox(height: 8),
                        FTextField.multiline(
                          key: const Key('hooks.editor.command'),
                          enabled: !isSaving,
                          control: FTextFieldControl.managed(
                            controller: _commandCtrl,
                            onChange: (_) => _onTestRelevantFieldChanged(),
                          ),
                          label: const Text('执行命令'),
                          minLines: 2,
                          maxLines: 5,
                          hint: './scripts/clean-workspace.sh --context "\$SA_HOOK_CONTEXT_FILE"',
                          style: () {
                            final monoStyle = buildMonoTextStyle();
                            return FTextFieldStyleDelta.delta(
                              contentTextStyle: .delta([
                                .all(
                                  .delta(
                                    fontFamily: monoStyle.fontFamily,
                                    fontFamilyFallback:
                                        monoStyle.fontFamilyFallback,
                                  ),
                                ),
                              ]),
                              hintTextStyle: .delta([
                                .all(
                                  .delta(
                                    fontFamily: monoStyle.fontFamily,
                                    fontFamilyFallback:
                                        monoStyle.fontFamilyFallback,
                                  ),
                                ),
                              ]),
                            );
                          }(),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 1.5),
                              child: Icon(
                                FLucideIcons.info,
                                size: 12,
                                color: tokens.textTertiary,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '通过 /bin/sh -c 执行；推荐一行调用项目内脚本，上下文通过 SA_HOOK_CONTEXT_FILE 与 SA_VAR_* 传入。',
                                style: theme.typography.body.xs.copyWith(
                                  color: tokens.textTertiary,
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),

                        // Section 4: Collapsible 高级选项
                        FocusableInteractiveControl(
                          key: const Key('hooks.editor.advancedToggle'),
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusSm,
                          ),
                          expanded: _advancedOpen,
                          onTap: () =>
                              setState(() => _advancedOpen = !_advancedOpen),
                          builder: (context, hovered, _) => AnimatedContainer(
                            duration:
                                FocusableInteractiveControl.transitionDuration(
                                  context,
                                ),
                            decoration: BoxDecoration(
                              color: hovered
                                  ? tokens.hover
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(
                                AppVisualTokens.radiusSm,
                              ),
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 8,
                            ),
                            child: Row(
                              children: [
                                AnimatedDisclosureChevron(
                                  expanded: _advancedOpen,
                                  size: 14,
                                  color: tokens.textTertiary,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '高级选项 · 目录 $cwdSummary · ${timeoutSummary}s · 优先级 $prioritySummary · $visibilitySummary',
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
                          expanded: _advancedOpen,
                          builder: (_) => Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: tokens.softCard,
                                borderRadius: BorderRadius.circular(
                                  AppVisualTokens.radiusMd,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  FTextField(
                                    key: const Key('hooks.editor.cwd'),
                                    enabled: !isSaving,
                                    control: FTextFieldControl.managed(
                                      controller: _cwdCtrl,
                                      onChange: (_) =>
                                          _onTestRelevantFieldChanged(
                                            updateAdvancedSummary: true,
                                          ),
                                    ),
                                    label: const Text('工作目录'),
                                    description: const Text(
                                      '支持 project、hub_dir 或本机绝对路径',
                                    ),
                                    hint: 'project',
                                  ),
                                  const SizedBox(height: 12),
                                  _responsivePair(
                                    isNarrow: isNarrow,
                                    first: FTextField(
                                      key: const Key('hooks.editor.timeout'),
                                      enabled: !isSaving,
                                      control: FTextFieldControl.managed(
                                        controller: _timeoutCtrl,
                                        onChange: (_) =>
                                            _onTestRelevantFieldChanged(
                                              updateAdvancedSummary: true,
                                            ),
                                      ),
                                      label: const Text('超时时间（秒）'),
                                      hint: '60',
                                      keyboardType: TextInputType.number,
                                    ),
                                    second: FTextField(
                                      key: const Key('hooks.editor.priority'),
                                      enabled: !isSaving,
                                      control: FTextFieldControl.managed(
                                        controller: _priorityCtrl,
                                        onChange: (_) {
                                          final nextKey = _advancedSummaryKey();
                                          if (nextKey !=
                                              _lastAdvancedSummaryKey) {
                                            setState(
                                              () => _lastAdvancedSummaryKey =
                                                  nextKey,
                                            );
                                          }
                                        },
                                      ),
                                      label: const Text('优先级'),
                                      hint: '100',
                                      keyboardType: TextInputType.number,
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  FSelect<String>(
                                    key: const Key('hooks.editor.visibility'),
                                    label: const Text('执行回执可见性'),
                                    enabled: !isSaving,
                                    items: const {
                                      '回执摘要（默认）': 'summary',
                                      '仅失败时告警': 'on_failure',
                                      '静默（失败仍告警）': 'silent',
                                    },
                                    control: FSelectControl.lifted(
                                      value: _visibility,
                                      onChange: (v) {
                                        if (v == null || v == _visibility) {
                                          return;
                                        }
                                        setState(() => _visibility = v);
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        if (isTesting) ...[
                          const SizedBox(height: 14),
                          KeyedSubtree(
                            key: _testResultAnchorKey,
                            child: Container(
                              key: const Key('hooks.editor.testingBanner'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: tokens.softCard,
                                borderRadius: BorderRadius.circular(
                                  AppVisualTokens.radiusSm,
                                ),
                                border: Border.all(color: tokens.borderSubtle),
                              ),
                              child: Row(
                                children: [
                                  const ExcludeSemantics(
                                    child: SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    '正在试运行$hookTabLabel…',
                                    style: theme.typography.body.xs.copyWith(
                                      color: tokens.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ] else if (testRes != null) ...[
                          const SizedBox(height: 14),
                          KeyedSubtree(
                            key: _testResultAnchorKey,
                            child: HookTestResultPanel(
                              key: const Key('hooks.editor.testResult'),
                              result: testRes,
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),
              ),
            ),

            // Fixed Footer
            const AppDivider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (errorText != null) ...[
                    Container(
                      key: const Key('hooks.editor.error'),
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.dangerSurface,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusSm,
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Icon(
                              FLucideIcons.circleAlert,
                              size: 14,
                              color: tokens.dangerText,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              errorText,
                              style: theme.typography.body.xs.copyWith(
                                color: tokens.dangerText,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      '实际执行命令（注入 SUPERAGENT_HOOK_DRY_RUN=1 与示例上下文）',
                      key: const Key('hooks.editor.dryRunNotice'),
                      style: theme.typography.body.xs.copyWith(
                        color: tokens.textTertiary,
                        fontSize: 11,
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      FButton(
                        key: const Key('hooks.editor.test'),
                        variant: FButtonVariant.outline,
                        size: FButtonSizeVariant.sm,
                        mainAxisSize: MainAxisSize.min,
                        onPress: (isTesting || isSaving) ? null : _runTest,
                        prefix: const Icon(FLucideIcons.play, size: 13),
                        child: Text(isTesting ? '测试中…' : '测试$hookTabLabel'),
                      ),
                      const Spacer(),
                      FButton(
                        key: const Key('hooks.editor.cancel'),
                        variant: FButtonVariant.outline,
                        size: FButtonSizeVariant.sm,
                        mainAxisSize: MainAxisSize.min,
                        onPress: isSaving ? null : widget.onCancel,
                        child: const Text('取消'),
                      ),
                      const SizedBox(width: 8),
                      FButton(
                        key: const Key('hooks.editor.save'),
                        variant: FButtonVariant.primary,
                        size: FButtonSizeVariant.sm,
                        mainAxisSize: MainAxisSize.min,
                        onPress: isSaving ? null : _submit,
                        child: Text(isSaving ? '保存中…' : (isEdit ? '保存' : '创建')),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HookTestSnapshot {
  final String id;
  final String name;
  final String command;
  final String cwd;
  final String timeout;
  final String scope;
  final String? projectKey;
  final bool onCompleted;
  final bool onCancelled;

  const _HookTestSnapshot({
    required this.id,
    required this.name,
    required this.command,
    required this.cwd,
    required this.timeout,
    required this.scope,
    required this.projectKey,
    required this.onCompleted,
    required this.onCancelled,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _HookTestSnapshot &&
          id == other.id &&
          name == other.name &&
          command == other.command &&
          cwd == other.cwd &&
          timeout == other.timeout &&
          scope == other.scope &&
          projectKey == other.projectKey &&
          onCompleted == other.onCompleted &&
          onCancelled == other.onCancelled;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    command,
    cwd,
    timeout,
    scope,
    projectKey,
    onCompleted,
    onCancelled,
  );
}

class _HookFormSnapshot {
  final String id;
  final String name;
  final String command;
  final String cwd;
  final String timeout;
  final String priority;
  final bool enabled;
  final String scope;
  final String? projectKey;
  final bool onCompleted;
  final bool onCancelled;
  final String visibility;

  const _HookFormSnapshot({
    required this.id,
    required this.name,
    required this.command,
    required this.cwd,
    required this.timeout,
    required this.priority,
    required this.enabled,
    required this.scope,
    required this.projectKey,
    required this.onCompleted,
    required this.onCancelled,
    required this.visibility,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _HookFormSnapshot &&
          id == other.id &&
          name == other.name &&
          command == other.command &&
          cwd == other.cwd &&
          timeout == other.timeout &&
          priority == other.priority &&
          enabled == other.enabled &&
          scope == other.scope &&
          projectKey == other.projectKey &&
          onCompleted == other.onCompleted &&
          onCancelled == other.onCancelled &&
          visibility == other.visibility;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    command,
    cwd,
    timeout,
    priority,
    enabled,
    scope,
    projectKey,
    onCompleted,
    onCancelled,
    visibility,
  );
}

class _SectionLabel extends StatelessWidget {
  final String text;

  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: context.theme.typography.body.xs.copyWith(
        fontWeight: FontWeight.w600,
        color: context.visualTokens.textSecondary,
        letterSpacing: 0.2,
      ),
    );
  }
}

class _TriggerEventTile extends StatelessWidget {
  final String title;
  final String eventCode;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  const _TriggerEventTile({
    super.key,
    required this.title,
    required this.eventCode,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final borderRadius = BorderRadius.circular(AppVisualTokens.radiusSm);

    return FocusableInteractiveControl(
      enabled: enabled,
      onTap: onTap,
      selected: selected,
      borderRadius: borderRadius,
      semanticLabel: '$title（$eventCode）',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? tokens.softCard : Colors.transparent,
          borderRadius: borderRadius,
          border: Border.all(
            color: selected ? tokens.focusRingSubtle : tokens.borderSubtle,
          ),
        ),
        child: Row(
          children: [
            IgnorePointer(
              child: ExcludeFocus(
                child: ExcludeSemantics(
                  child: FCheckbox(
                    semanticsLabel: title,
                    value: selected,
                    onChange: (_) {},
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.sm.copyWith(
                      fontWeight: FontWeight.w500,
                      color: tokens.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    eventCode,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: buildMonoTextStyle(
                      base: theme.typography.body.xs,
                      fontSize: 11,
                      color: tokens.textTertiary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
