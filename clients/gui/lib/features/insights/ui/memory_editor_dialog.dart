import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/theme/app_theme.dart';

import 'package:superagent_ui/superagent_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../../core/ui_labels.dart';
import '../../../core/widgets/form_error_banner.dart';
import '../../../core/widgets/guarded_authoring_dialog.dart';
import '../../../core/widgets/save_mutation_tracker.dart';
import '../state/insights_bloc.dart';

/// Opens the create/edit form for one layered memory in a guarded modal dialog.
///
/// The dialog closes itself when [InsightsState.saveSuccessNonce] advances
/// after a save, stays open (keeping every field) on validation or server
/// errors, blocks dismissal while saving, and prompts before discarding dirty
/// edits.
Future<void> showMemoryEditorDialog(
  BuildContext context, {
  MemoryEntryView? memory,
  required List<ProjectView> projects,
  required List<RoleView> roles,
  required List<FleetProfileView> profiles,
}) async {
  final insightsBloc = context.read<InsightsBloc>();
  insightsBloc.add(const InsightsMemorySaveErrorCleared());
  if (memory != null &&
      memory.hasContent &&
      !insightsBloc.state.isMemoryDetailLoaded(memory)) {
    insightsBloc.add(InsightsMemoryDetailRequested(memory.id));
  }

  await showGuardedAuthoringDialog<void>(
    context,
    minWidth: 460,
    maxWidth: 620,
    contentMaxHeight: 760,
    padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
    dialogKey: const Key('shell.memories.editorDialog'),
    title: memory != null ? '编辑记忆 #${memory.id}' : '新建记忆',
    isBusy: () => insightsBloc.state.isSaving,
    dialogWrapper: (_, child) =>
        BlocProvider.value(value: insightsBloc, child: child),
    builder: (_, guard) => _MemoryEditorDialogShell(
      guard: guard,
      memory: memory,
      projects: projects,
      roles: roles,
      profiles: profiles,
    ),
  );
}

class _MemoryEditorDialogShell extends StatefulWidget {
  final GuardedDialogController guard;
  final MemoryEntryView? memory;
  final List<ProjectView> projects;
  final List<RoleView> roles;
  final List<FleetProfileView> profiles;

  const _MemoryEditorDialogShell({
    required this.guard,
    required this.memory,
    required this.projects,
    required this.roles,
    required this.profiles,
  });

  @override
  State<_MemoryEditorDialogShell> createState() =>
      _MemoryEditorDialogShellState();
}

class _MemoryEditorDialogShellState extends State<_MemoryEditorDialogShell> {
  final SaveMutationTracker _saveTracker = SaveMutationTracker();

  bool _markAwaitingSave({required String targetId}) {
    final insightsState = context.read<InsightsBloc>().state;
    if (!_saveTracker.beginSave(
      saveSuccessNonce: insightsState.saveSuccessNonce,
      saveErrorNonce: insightsState.saveErrorNonce,
      isBusy: insightsState.isSaving,
      expectedAction: 'memory.save',
      expectedTargetId: targetId,
      startedLoaded: insightsState.hasLoaded,
    )) {
      return false;
    }
    setState(() {});
    widget.guard.setBusy(true);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<InsightsBloc, InsightsState>(
      listener: (ctx, insights) {
        final errorCleared = _saveTracker.clearScopedErrorIfCleared(
          insights.memorySaveError,
        );
        final outcome = _saveTracker.evaluate(
          saveSuccessNonce: insights.saveSuccessNonce,
          saveErrorNonce: insights.saveErrorNonce,
          lastSaveAction: insights.lastSaveAction,
          lastSaveTargetId: insights.lastSaveTargetId,
          saveError: insights.memorySaveError,
          isReset: insights == const InsightsState(),
          hasLoaded: insights.hasLoaded,
        );
        switch (outcome) {
          case SaveMutationOutcome.succeeded:
            widget.guard.setBusy(false);
            Navigator.of(ctx).pop();
          case SaveMutationOutcome.failed:
          case SaveMutationOutcome.reset:
            setState(() {});
            widget.guard.setBusy(insights.isSaving);
          case SaveMutationOutcome.none:
            if (errorCleared) {
              setState(() {});
            }
            widget.guard.setBusy(insights.isSaving || _saveTracker.isAwaiting);
        }
      },
      child: BlocBuilder<InsightsBloc, InsightsState>(
        builder: (ctx, insights) {
          final isBusy = insights.isSaving || _saveTracker.isAwaiting;
          final effectiveInsights = insights.copyWith(
            isSaving: isBusy,
            memorySaveError: _saveTracker.scopedError,
            clearMemorySaveError: _saveTracker.scopedError == null,
          );
          return SingleChildScrollView(
            padding: const EdgeInsets.only(top: 12),
            child: _MemoryEditorForm(
              memory: widget.memory,
              projects: widget.projects,
              roles: widget.roles,
              profiles: widget.profiles,
              insights: effectiveInsights,
              isBusy: isBusy,
              onDirtyChanged: widget.guard.setDirty,
              onCancel: widget.guard.requestClose,
              onSubmit: (event) {
                if (!_markAwaitingSave(targetId: '${event.id ?? event.key}')) {
                  return;
                }
                ctx.read<InsightsBloc>().add(event);
              },
            ),
          );
        },
      ),
    );
  }
}

class _MemoryEditorForm extends StatefulWidget {
  final MemoryEntryView? memory;
  final List<ProjectView> projects;
  final List<RoleView> roles;
  final List<FleetProfileView> profiles;
  final InsightsState insights;
  final bool isBusy;
  final ValueChanged<bool> onDirtyChanged;
  final VoidCallback onCancel;
  final ValueChanged<InsightsMemorySaved> onSubmit;

  const _MemoryEditorForm({
    required this.memory,
    required this.projects,
    required this.roles,
    required this.profiles,
    required this.insights,
    required this.isBusy,
    required this.onDirtyChanged,
    required this.onCancel,
    required this.onSubmit,
  });

  @override
  State<_MemoryEditorForm> createState() => _MemoryEditorFormState();
}

class _MemoryEditorFormState extends State<_MemoryEditorForm> {
  static final _keyRe = RegExp(r'^[a-z][a-z0-9_-]*(\.[a-z0-9_-]+)+$');
  static const _scopeRank = {
    'plan': 5,
    'project': 4,
    'role': 3,
    'worker': 2,
    'global': 1,
  };
  static const _scopeOptions = [
    (kind: 'global', label: '全局'),
    (kind: 'project', label: '项目'),
    (kind: 'role', label: '角色'),
    (kind: 'plan', label: '计划'),
    (kind: 'worker', label: executorLabel),
  ];
  static const _trustOptions = [
    (trust: 'confirmed', label: '人工确认'),
    (trust: 'note', label: 'Agent 笔记'),
  ];

  final TextEditingController _scopeIdCtrl = TextEditingController();
  final TextEditingController _keyCtrl = TextEditingController();
  final TextEditingController _abstractCtrl = TextEditingController();
  final TextEditingController _contentCtrl = TextEditingController();

  late String _scopeKind;
  late String _horizon;
  late String _trust;
  late bool _waitingForDetail;
  bool _hydratingContent = false;
  late final String _initialScopeKind;
  late final String _initialHorizon;
  late final String _initialTrust;
  late final String _initialScopeId;
  late final String _initialKey;
  late final String _initialAbstract;
  late String _initialContent;
  String? _formError;

  bool get _isDirty =>
      _scopeKind != _initialScopeKind ||
      _horizon != _initialHorizon ||
      _trust != _initialTrust ||
      _scopeIdCtrl.text != _initialScopeId ||
      _keyCtrl.text != _initialKey ||
      _abstractCtrl.text != _initialAbstract ||
      _contentCtrl.text != _initialContent;

  void _notifyDirty() {
    widget.onDirtyChanged(_isDirty);
  }

  @override
  void initState() {
    super.initState();
    final m = widget.memory;
    _scopeKind = m?.scopeKind ?? 'global';
    _horizon = m == null
        ? 'long'
        : (m.scopeKind == 'plan' ? 'short' : m.horizon);
    _trust = m?.trust ?? 'confirmed';
    _waitingForDetail =
        m != null && m.hasContent && !widget.insights.isMemoryDetailLoaded(m);
    if (m != null) {
      _scopeIdCtrl.text = m.scopeId;
      _keyCtrl.text = m.key;
      _abstractCtrl.text = m.abstractText;
      _contentCtrl.text = widget.insights.resolvedMemoryContent(m) ?? '';
    }
    _initialScopeKind = _scopeKind;
    _initialHorizon = _horizon;
    _initialTrust = _trust;
    _initialScopeId = _scopeIdCtrl.text;
    _initialKey = _keyCtrl.text;
    _initialAbstract = _abstractCtrl.text;
    _initialContent = _contentCtrl.text;
    _scopeIdCtrl.addListener(_onFieldChanged);
    _keyCtrl.addListener(_onFieldChanged);
    _abstractCtrl.addListener(_onFieldChanged);
    _contentCtrl.addListener(_onFieldChanged);
  }

  @override
  void didUpdateWidget(covariant _MemoryEditorForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    final m = widget.memory;
    if (m != null &&
        _waitingForDetail &&
        widget.insights.isMemoryDetailLoaded(m)) {
      final hydrated = widget.insights.resolvedMemoryContent(m) ?? '';
      _waitingForDetail = false;
      _initialContent = hydrated;
      _hydratingContent = true;
      try {
        _contentCtrl.text = hydrated;
      } finally {
        _hydratingContent = false;
      }
    }
  }

  void _onFieldChanged() {
    if (!mounted || _hydratingContent) return;
    setState(() {});
    _notifyDirty();
  }

  @override
  void dispose() {
    _scopeIdCtrl.dispose();
    _keyCtrl.dispose();
    _abstractCtrl.dispose();
    _contentCtrl.dispose();
    super.dispose();
  }

  List<String> _buildConflictHints() {
    final key = _keyCtrl.text.trim();
    if (key.isEmpty) return const [];
    final scopeId = _scopeKind == 'global' ? '' : _scopeIdCtrl.text.trim();
    final curRank = _scopeRank[_scopeKind] ?? 0;
    final matches = widget.insights.memories
        .where(
          (m) =>
              m.status == 'active' && m.key == key && m.id != widget.memory?.id,
        )
        .toList();
    if (matches.isEmpty) return const [];

    final hints = <String>[];
    for (final m in matches) {
      if (m.scopeKind == _scopeKind && m.scopeId == scopeId) {
        hints.add('将覆盖同作用域 [${m.scopeTag}] 的现有记忆：“${m.abstractText}”');
      } else {
        final otherRank = _scopeRank[m.scopeKind] ?? 0;
        if (m.trust == 'confirmed' && _trust == 'note') {
          hints.add(
            '注意：已有人工确认规则 [${m.scopeTag}]“${m.abstractText}”，优先级始终高于 Agent 笔记',
          );
        } else if (otherRank > curRank) {
          hints.add(
            '在重叠上下文中将被更高优先级 [${m.scopeTag}] 覆盖（当前为“${m.abstractText}”）',
          );
        } else if (curRank > otherRank) {
          hints.add('将优先于更低优先级 [${m.scopeTag}]（“${m.abstractText}”）生效');
        } else {
          hints.add(
            '同级不同对象 [${m.scopeTag}] 也有相同 key（“${m.abstractText}”），彼此隔离生效',
          );
        }
      }
    }
    return hints;
  }

  void _submit() {
    final key = _keyCtrl.text.trim();
    final abstractText = _abstractCtrl.text
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final content = _contentCtrl.text.trim();
    final scopeId = _scopeKind == 'global' ? '' : _scopeIdCtrl.text.trim();

    if (_scopeKind != 'global' && scopeId.isEmpty) {
      setState(() => _formError = '请填写适用对象（如项目名、角色名或计划 ID）');
      return;
    }
    if (key.isEmpty || key.length > 64 || !_keyRe.hasMatch(key)) {
      setState(
        () =>
            _formError = '请填写点分小写 Key（≤64 字符），例如 git.push_policy、verify.device',
      );
      return;
    }
    if (abstractText.isEmpty || abstractText.length > 100) {
      setState(() => _formError = '摘要必填且不超过 100 字符（详细内容请放入正文）');
      return;
    }
    if (content.length > 2000) {
      setState(() => _formError = '正文细节不能超过 2000 字符');
      return;
    }

    setState(() => _formError = null);
    widget.onSubmit(
      InsightsMemorySaved(
        id: widget.memory?.id,
        horizon: _scopeKind == 'plan' ? 'short' : _horizon,
        scopeKind: _scopeKind,
        scopeId: scopeId,
        trust: _trust,
        key: key,
        abstractText: abstractText,
        content: content.isNotEmpty
            ? content
            : (widget.memory != null ? '' : null),
      ),
    );
  }

  Widget _labeledRow(String label, List<Widget> children) {
    final theme = context.theme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 64,
          child: Padding(
            padding: const EdgeInsets.only(top: 7),
            child: Text(
              label,
              style: theme.typography.body.xs.copyWith(
                color: theme.colors.mutedForeground,
              ),
            ),
          ),
        ),
        Expanded(child: Wrap(spacing: 6, runSpacing: 6, children: children)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final insights = widget.insights;
    final isEditing = widget.memory != null;

    final quickTargets = switch (_scopeKind) {
      'project' => widget.projects.map((p) => p.name).toList(),
      'role' => widget.roles.map((r) => r.name).toList(),
      'worker' => widget.profiles.map((p) => p.id).toList(),
      _ => const <String>[],
    };

    final conflictHints = _buildConflictHints();
    final abstractLength = _abstractCtrl.text
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .length;
    final typedKey = _keyCtrl.text.trim();
    final selectedStandardKey =
        insights.standardKeys.any((sk) => sk.key == typedKey) ? typedKey : '';
    final detailError = widget.memory != null
        ? insights.memoryDetailErrors[widget.memory!.id]
        : null;
    final isDetailLoading =
        widget.memory != null &&
        (_waitingForDetail ||
            insights.loadingMemoryDetailIds.contains(widget.memory!.id)) &&
        detailError == null;
    final detailBlocked = isDetailLoading || detailError != null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          memoryScopePriorityHint,
          style: theme.typography.body.xs.copyWith(
            color: theme.colors.mutedForeground,
          ),
        ),
        const SizedBox(height: 14),

        _labeledRow('作用范围', [
          for (final opt in _scopeOptions)
            SaButton.custom(
              key: Key('shell.memories.scopeKind.${opt.kind}'),
              variant: _scopeKind == opt.kind
                  ? SaButtonVariant.secondary
                  : SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: () {
                setState(() {
                  _scopeKind = opt.kind;
                  if (opt.kind == 'plan') {
                    _horizon = 'short';
                  } else if (_horizon == 'short' && !isEditing) {
                    _horizon = 'long';
                  }
                  if (opt.kind == 'global') _scopeIdCtrl.clear();
                });
                _notifyDirty();
              },
              child: Text(opt.label),
            ),
        ]),
        if (_scopeKind != 'global') ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(left: 70),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SaTextField(
                  key: const Key('shell.memories.scopeIdField'),
                  controller: _scopeIdCtrl,
                  labelWidget: const Text(memoryScopeTargetLabel),
                  hint: memoryScopeIdHint(_scopeKind),
                ),
                if (quickTargets.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final t in quickTargets)
                        SaButton.custom(
                          variant: _scopeIdCtrl.text.trim() == t
                              ? SaButtonVariant.secondary
                              : SaButtonVariant.ghost,
                          size: SaButtonSize.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPressed: () =>
                              setState(() => _scopeIdCtrl.text = t),
                          child: Text(t),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: 10),
        _labeledRow('时长', [
          SaButton.custom(
            key: const Key('shell.memories.horizon.long'),
            variant: _horizon == 'long'
                ? SaButtonVariant.secondary
                : SaButtonVariant.outline,
            size: SaButtonSize.xs,
            mainAxisSize: MainAxisSize.min,
            onPressed: _scopeKind == 'plan'
                ? null
                : () {
                    setState(() => _horizon = 'long');
                    _notifyDirty();
                  },
            child: const Text('长期'),
          ),
          SaButton.custom(
            key: const Key('shell.memories.horizon.short'),
            variant: _horizon == 'short'
                ? SaButtonVariant.secondary
                : SaButtonVariant.outline,
            size: SaButtonSize.xs,
            mainAxisSize: MainAxisSize.min,
            onPressed: () {
              setState(() => _horizon = 'short');
              _notifyDirty();
            },
            child: const Text('短期'),
          ),
          if (_scopeKind == 'plan')
            Padding(
              padding: const EdgeInsets.only(top: 7),
              child: Text(
                '计划记忆固定为短期，结项后可提炼为长期规则',
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.mutedForeground,
                ),
              ),
            ),
        ]),
        const SizedBox(height: 10),
        _labeledRow('可信级别', [
          for (final opt in _trustOptions)
            SaButton.custom(
              key: Key('shell.memories.trust.${opt.trust}'),
              variant: _trust == opt.trust
                  ? SaButtonVariant.secondary
                  : SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: () {
                setState(() => _trust = opt.trust);
                _notifyDirty();
              },
              child: Text(opt.label),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 7),
            child: Text(
              _trust == 'confirmed'
                  ? '始终注入会话，优先于 Agent 笔记'
                  : '仅作为参考注入，不能覆盖人工确认规则',
              style: theme.typography.body.xs.copyWith(
                color: theme.colors.mutedForeground,
              ),
            ),
          ),
        ]),
        const SizedBox(height: 14),

        if (insights.standardKeys.isNotEmpty) ...[
          SaSelect<String>(
            key: const Key('shell.memories.standardKeySelect'),
            labelWidget: const Text('标准 Key（可选）'),
            placeholder: '从常用 Key 中选择，或直接在下方自定义',
            value: selectedStandardKey,
            format: (v) => v.isEmpty
                ? '自定义 Key'
                : '${insights.standardKeys.firstWhere((sk) => sk.key == v).label}（$v）',
            options: [
              const SaSelectOption<String>(value: '', label: '自定义 Key'),
              for (final sk in insights.standardKeys)
                SaSelectOption<String>(
                  value: sk.key,
                  label: '${sk.label}（${sk.key}）',
                  subtitle: sk.description,
                ),
            ],
            onChanged: (v) {
              if (v.isEmpty) return;
              setState(() => _keyCtrl.text = v);
            },
          ),
          const SizedBox(height: 10),
        ],
        SaTextField(
          key: const Key('shell.memories.keyField'),
          controller: _keyCtrl,
          labelWidget: const Text('记忆 Key'),
          hint: '例如：git.push_policy / verify.device / workflow.approval_policy',
          descriptionWidget: Text(
            '点分小写命名；同作用域同 Key 会自动覆盖旧规则',
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.mutedForeground,
            ),
          ),
        ),
        const SizedBox(height: 10),
        SaTextField(
          key: const Key('shell.memories.abstractField'),
          controller: _abstractCtrl,
          labelWidget: Text('精简摘要（$abstractLength/100）'),
          hint: '一句话说清规范或结论，如：仅本地 commit，未复验禁止 push',
          descriptionWidget: Text(
            '始终注入会话，Agent 一眼可见',
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.mutedForeground,
            ),
          ),
        ),
        const SizedBox(height: 10),
        SaTextField(
          key: const Key('shell.memories.contentField'),
          controller: _contentCtrl,
          enabled: !detailBlocked,
          labelWidget: const Text('详细背景 / 例外条件（可选）'),
          hint: isDetailLoading ? '正在加载详细内容…' : '需要补充设备 UDID、分支例外或复验步骤细节时填写…',
          descriptionWidget: Text(
            isDetailLoading
                ? '正在从 Hub 拉取完整正文，加载完成后即可编辑保存'
                : '≤2000 字符，Agent 需要时按需读取',
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.mutedForeground,
            ),
          ),
          minLines: 2,
          maxLines: 4,
        ),
        if (detailError != null && widget.memory != null) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: FormErrorBanner(
                  message: detailError,
                  messageKey: const Key('shell.memories.detailError'),
                ),
              ),
              const SizedBox(width: 8),
              SaButton.custom(
                key: const Key('shell.memories.retryDetailButton'),
                variant: SaButtonVariant.outline,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: () => context.read<InsightsBloc>().add(
                  InsightsMemoryDetailRequested(widget.memory!.id),
                ),
                child: const Text('重试加载'),
              ),
            ],
          ),
        ],

        if (conflictHints.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            key: const Key('shell.memories.conflictPreview'),
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: tokens.hover,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final h in conflictHints)
                  Text(
                    '• $h',
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.foreground,
                      height: 1.4,
                    ),
                  ),
              ],
            ),
          ),
        ],

        if (_formError != null || insights.memorySaveError != null) ...[
          const SizedBox(height: 10),
          FormErrorBanner(
            message: _formError ?? insights.memorySaveError!,
            messageKey: const Key('shell.memories.formError'),
          ),
        ],

        const SizedBox(height: 14),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            SaButton.custom(
              key: const Key('shell.memories.cancelButton'),
              variant: SaButtonVariant.outline,
              size: SaButtonSize.sm,
              mainAxisSize: MainAxisSize.min,
              onPressed: widget.isBusy ? null : widget.onCancel,
              child: const Text('取消'),
            ),
            const SizedBox(width: 8),
            SaButton.custom(
              key: const Key('shell.memories.saveButton'),
              size: SaButtonSize.sm,
              mainAxisSize: MainAxisSize.min,
              onPressed: (widget.isBusy || detailBlocked) ? null : _submit,
              child: Text(
                widget.isBusy
                    ? '保存中…'
                    : isDetailLoading
                    ? '加载正文中…'
                    : (isEditing ? '保存修改' : '保存记忆'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
