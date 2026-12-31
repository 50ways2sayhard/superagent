import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/form_error_banner.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/semantic_heading.dart';
import '../state/plans_bloc.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/widgets/app_dialog.dart';

class _EditableStep {
  final TextEditingController keyCtrl;
  final TextEditingController titleCtrl;
  final TextEditingController descCtrl;
  String? role;
  Set<String> dependsOn;
  final String? boundTicketId;

  _EditableStep({
    required String stepKey,
    required String title,
    String description = '',
    this.role,
    Iterable<String> dependsOn = const [],
    this.boundTicketId,
  }) : keyCtrl = TextEditingController(text: stepKey),
       titleCtrl = TextEditingController(text: title),
       descCtrl = TextEditingController(text: description),
       dependsOn = {...dependsOn};

  bool get isBound => boundTicketId != null && boundTicketId!.isNotEmpty;

  void dispose() {
    keyCtrl.dispose();
    titleCtrl.dispose();
    descCtrl.dispose();
  }
}

/// Modal dialog for creating a blank Plan or editing an existing Plan's
/// metadata, Markdown body, and structured steps (protecting bound steps).
/// Automatically dismisses when `PlansState.saveSuccessNonce` advances after a
/// save, and stays open on validation or Hub errors so user edits are preserved.
Future<void> showPlanEditorDialog(
  BuildContext context, {
  PlanDetailView? existing,
  required List<ProjectView> projects,
  required List<RoleView> roles,
  String? initialProject,
}) async {
  final plansBloc = context.read<PlansBloc>();
  plansBloc.add(const PlanSaveErrorCleared());

  await showAppDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dialogCtx) => BlocProvider.value(
      value: plansBloc,
      child: Semantics(
        role: SemanticsRole.dialog,
        container: true,
        explicitChildNodes: true,
        scopesRoute: true,
        namesRoute: true,
        label: existing != null ? '编辑计划' : '新建计划',
        child: SaDialog.custom(
          constraints: responsiveDialogConstraints(
            dialogCtx,
            minWidth: 520,
            maxWidth: 740,
          ),
          child: _PlanEditorDialog(
            existing: existing,
            projects: projects,
            roles: roles,
            initialProject: initialProject,
          ),
        ),
      ),
    ),
  );
}

class _PlanEditorDialog extends StatefulWidget {
  final PlanDetailView? existing;
  final List<ProjectView> projects;
  final List<RoleView> roles;
  final String? initialProject;

  const _PlanEditorDialog({
    required this.existing,
    required this.projects,
    required this.roles,
    this.initialProject,
  });

  @override
  State<_PlanEditorDialog> createState() => _PlanEditorDialogState();
}

class _PlanEditorDialogState extends State<_PlanEditorDialog> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _slugCtrl;
  late final TextEditingController _summaryCtrl;
  late final TextEditingController _bodyCtrl;
  String? _selectedProject;
  String? _selectedOrchestratorRole;
  bool _syncToProjectFile = false;
  late final List<_EditableStep> _steps;
  String? _error;
  bool _awaitingSave = false;
  int? _saveStartNonce;
  int? _saveErrorStartNonce;
  String? _expectedAction;
  String? _expectedTargetId;
  String? _scopedSaveError;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _titleCtrl = TextEditingController(text: e?.title ?? '');
    _slugCtrl = TextEditingController(text: e?.slug ?? '');
    _summaryCtrl = TextEditingController(text: e?.summary ?? '');
    _bodyCtrl = TextEditingController(text: e?.bodyMarkdown ?? '');
    _selectedProject = e?.project ?? widget.initialProject;
    String? initOrchestratorRole = e?.orchestratorRole;
    if ((initOrchestratorRole == null || initOrchestratorRole.isEmpty) &&
        e?.orchestratorRoleId != null) {
      for (final r in widget.roles) {
        if (r.id == e!.orchestratorRoleId) {
          initOrchestratorRole = r.name;
          break;
        }
      }
    }
    _selectedOrchestratorRole = initOrchestratorRole;
    _syncToProjectFile = e?.syncToProjectFile ?? false;
    _steps = [
      for (final s in e?.steps ?? const <PlanStepView>[])
        _EditableStep(
          stepKey: s.stepKey,
          title: s.title,
          description: s.description,
          role: s.role,
          dependsOn: s.dependsOn,
          boundTicketId: s.ticketId,
        ),
    ];
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _slugCtrl.dispose();
    _summaryCtrl.dispose();
    _bodyCtrl.dispose();
    for (final s in _steps) {
      s.dispose();
    }
    super.dispose();
  }

  void _addStep() {
    final existingKeys = _steps.map((s) => s.keyCtrl.text.trim()).toSet();
    var idx = _steps.length + 1;
    while (existingKeys.contains('S$idx')) {
      idx++;
    }
    setState(() {
      _steps.add(_EditableStep(stepKey: 'S$idx', title: ''));
    });
  }

  void _removeStep(int index) {
    final removed = _steps[index];
    if (removed.isBound) return;
    final key = removed.keyCtrl.text.trim();
    setState(() {
      _steps.removeAt(index);
      for (final s in _steps) {
        s.dependsOn.remove(key);
      }
      removed.dispose();
    });
  }

  bool _matchesExpectedMutation(PlansState plans) {
    if (_expectedAction != null && plans.lastSaveAction != _expectedAction) {
      return false;
    }
    if (_expectedTargetId != null &&
        plans.lastSaveTargetId != _expectedTargetId) {
      return false;
    }
    return true;
  }

  void _submit() {
    final plansBloc = context.read<PlansBloc>();
    if (_awaitingSave || plansBloc.state.mutating) {
      return;
    }
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) {
      setState(() => _error = '请输入计划标题');
      return;
    }
    final stepInputs = <PlanStepInput>[];
    final seenKeys = <String>{};
    for (final s in _steps) {
      final k = s.keyCtrl.text.trim();
      final t = s.titleCtrl.text.trim();
      if (k.isEmpty || t.isEmpty) {
        setState(() => _error = '每个步骤都需要填写编号与标题');
        return;
      }
      if (!seenKeys.add(k)) {
        setState(() => _error = '步骤编号重复：$k');
        return;
      }
      stepInputs.add(
        PlanStepInput(
          stepKey: k,
          title: t,
          description: s.descCtrl.text.trim(),
          role: s.role,
          dependsOn: s.dependsOn.where((d) => d != k).toList(),
        ),
      );
    }
    final rawSlug = _slugCtrl.text.trim();
    RoleView? matchedOrchestrator;
    if (_selectedOrchestratorRole != null) {
      for (final r in widget.roles) {
        if (r.name == _selectedOrchestratorRole) {
          matchedOrchestrator = r;
          break;
        }
      }
    }
    final hadOrchestrator =
        (widget.existing?.orchestratorRole != null &&
            widget.existing!.orchestratorRole!.trim().isNotEmpty) ||
        (widget.existing?.orchestratorRoleId != null &&
            widget.existing!.orchestratorRoleId!.trim().isNotEmpty);

    final existing = widget.existing;
    setState(() {
      _error = null;
      _scopedSaveError = null;
      _awaitingSave = true;
      _saveStartNonce = plansBloc.state.saveSuccessNonce;
      _saveErrorStartNonce = plansBloc.state.saveErrorNonce;
      _expectedAction = existing == null ? 'plan.create' : 'plan.update';
      _expectedTargetId = existing != null ? '${existing.id}' : null;
    });
    if (existing == null) {
      plansBloc.add(
        PlanCreated(
          title: title,
          slug: rawSlug.isNotEmpty ? rawSlug : null,
          summary: _summaryCtrl.text.trim(),
          bodyMarkdown: _bodyCtrl.text,
          project: _selectedProject,
          orchestratorRoleId: matchedOrchestrator?.id,
          orchestratorRole: _selectedOrchestratorRole,
          syncToProjectFile: _syncToProjectFile,
          steps: stepInputs,
        ),
      );
    } else {
      plansBloc.add(
        PlanUpdated(
          existing.id,
          title: title,
          slug: rawSlug.isNotEmpty ? rawSlug : null,
          summary: _summaryCtrl.text.trim(),
          bodyMarkdown: _bodyCtrl.text,
          project: _selectedProject,
          clearProject: existing.project != null && _selectedProject == null,
          orchestratorRoleId: matchedOrchestrator?.id,
          orchestratorRole: _selectedOrchestratorRole,
          clearOrchestratorRole:
              hadOrchestrator && _selectedOrchestratorRole == null,
          syncToProjectFile: _syncToProjectFile,
          steps: stepInputs,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final isEdit = widget.existing != null;
    final allKeys = _steps
        .map((s) => s.keyCtrl.text.trim())
        .where((k) => k.isNotEmpty)
        .toList();

    return BlocListener<PlansBloc, PlansState>(
      listener: (ctx, plans) {
        if (_scopedSaveError != null && plans.saveError == null) {
          setState(() => _scopedSaveError = null);
        }
        if (!_awaitingSave) {
          return;
        }
        final successAdvanced =
            _saveStartNonce != null &&
            plans.saveSuccessNonce != _saveStartNonce;
        if (successAdvanced) {
          if (_matchesExpectedMutation(plans)) {
            _awaitingSave = false;
            _saveStartNonce = null;
            _saveErrorStartNonce = null;
            _expectedAction = null;
            _expectedTargetId = null;
            _scopedSaveError = null;
            Navigator.of(ctx).pop();
            return;
          }
          _saveStartNonce = plans.saveSuccessNonce;
        }
        final errorAdvanced =
            _saveErrorStartNonce != null &&
            plans.saveErrorNonce != _saveErrorStartNonce;
        if (errorAdvanced) {
          if (_matchesExpectedMutation(plans) && plans.saveError != null) {
            setState(() {
              _awaitingSave = false;
              _saveStartNonce = null;
              _saveErrorStartNonce = null;
              _expectedAction = null;
              _expectedTargetId = null;
              _scopedSaveError = plans.saveError;
            });
          } else {
            _saveErrorStartNonce = plans.saveErrorNonce;
          }
        }
      },
      child: BlocBuilder<PlansBloc, PlansState>(
        builder: (ctx, plans) {
          final isSaving = plans.mutating || _awaitingSave;
          final displayError = _error ?? _scopedSaveError;

          return PopScope(
            canPop: !isSaving,
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) {
                ctx.read<PlansBloc>().add(const PlanSaveErrorCleared());
              }
            },
            child: Material(
              type: MaterialType.transparency,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: responsiveDialogMaxHeight(context, maxHeight: 680),
                ),
                child: Padding(
                  key: const Key('plans.editor.dialog'),
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SemanticHeading(
                        level: 2,
                        child: Text(
                          isEdit ? '编辑计划' : '新建计划',
                          style: theme.typography.body.lg.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Flexible(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 500),
                          child: SingleChildScrollView(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (displayError != null) ...[
                                  FormErrorBanner(
                                    key: const Key('plans.editor.error'),
                                    message: displayError,
                                    padding: const EdgeInsets.all(10),
                                    margin: const EdgeInsets.only(bottom: 10),
                                    borderRadius: AppVisualTokens.radiusSm,
                                  ),
                                ],
                                FTextField(
                                  key: const Key('plans.editor.titleField'),
                                  control: FTextFieldControl.managed(
                                    controller: _titleCtrl,
                                  ),
                                  label: const Text('计划标题 *'),
                                  hint: '例如：登录鉴权模块重构',
                                ),
                                const SizedBox(height: 10),
                                Row(
                                  children: [
                                    Expanded(
                                      child: FTextField(
                                        key: const Key(
                                          'plans.editor.slugField',
                                        ),
                                        control: FTextFieldControl.managed(
                                          controller: _slugCtrl,
                                        ),
                                        label: const Text('短标识 slug'),
                                        hint: 'auth-refactor',
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: SaSelect<String>(
                                        key: const Key(
                                          'plans.editor.projectDropdown',
                                        ),
                                        labelWidget: const Text('归属项目（可选）'),
                                        placeholder: '无归属项目',
                                        clearable: true,
                                        options: [
                                          for (final entry in ({
                                            for (final p in widget.projects)
                                              p.name: p.name,
                                          }).entries)
                                            SaSelectOption<String>(
                                              value: entry.value,
                                              label: entry.key,
                                            ),
                                        ],
                                        value:
                                            widget.projects.any(
                                              (p) => p.name == _selectedProject,
                                            )
                                            ? _selectedProject
                                            : null,
                                        onChangedNullable: (v) => setState(
                                          () => _selectedProject = v,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: SaSelect<String>(
                                        key: const Key(
                                          'plans.editor.orchestratorRole',
                                        ),
                                        labelWidget: const Text('编排角色（可选）'),
                                        placeholder: '默认',
                                        clearable: true,
                                        options: [
                                          for (final entry in ({
                                            for (final r in widget.roles)
                                              r.name: r.name,
                                          }).entries)
                                            SaSelectOption<String>(
                                              value: entry.value,
                                              label: entry.key,
                                            ),
                                        ],
                                        value:
                                            widget.roles.any(
                                              (r) =>
                                                  r.name ==
                                                  _selectedOrchestratorRole,
                                            )
                                            ? _selectedOrchestratorRole
                                            : null,
                                        onChangedNullable: (v) => setState(
                                          () => _selectedOrchestratorRole = v,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                FTextField(
                                  key: const Key('plans.editor.summaryField'),
                                  control: FTextFieldControl.managed(
                                    controller: _summaryCtrl,
                                  ),
                                  label: const Text('简短摘要'),
                                ),
                                const SizedBox(height: 10),
                                FTextField.multiline(
                                  key: const Key('plans.editor.bodyField'),
                                  control: FTextFieldControl.managed(
                                    controller: _bodyCtrl,
                                  ),
                                  label: const Text('方案正文（Markdown）'),
                                  minLines: 5,
                                  maxLines: 10,
                                ),
                                const SizedBox(height: 8),
                                SaCheckbox(
                                  key: const Key('plans.editor.syncCheckbox'),
                                  labelWidget: const Text(
                                    '变更时同步导出到项目 .superagent/plans/<slug>.md',
                                  ),
                                  value: _syncToProjectFile,
                                  onChanged: (raw) {
                                    final v = raw ?? false;
                                    setState(() => _syncToProjectFile = v);
                                  },
                                ),
                                const SizedBox(height: 14),
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        '结构化任务步骤 (${_steps.length})',
                                        style: theme.typography.body.sm
                                            .copyWith(
                                              fontWeight: FontWeight.w600,
                                            ),
                                      ),
                                    ),
                                    FButton(
                                      key: const Key(
                                        'plans.editor.addStepButton',
                                      ),
                                      variant: FButtonVariant.outline,
                                      size: FButtonSizeVariant.xs,
                                      mainAxisSize: MainAxisSize.min,
                                      onPress: _addStep,
                                      child: const Text('+ 添加步骤'),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                for (var i = 0; i < _steps.length; i++)
                                  _buildStepRow(context, i, _steps[i], allKeys),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          FButton(
                            key: const Key('plans.editor.cancelButton'),
                            variant: FButtonVariant.outline,
                            mainAxisSize: MainAxisSize.min,
                            onPress: isSaving
                                ? null
                                : () {
                                    ctx.read<PlansBloc>().add(
                                      const PlanSaveErrorCleared(),
                                    );
                                    Navigator.of(ctx).pop();
                                  },
                            child: const Text('取消'),
                          ),
                          const SizedBox(width: 8),
                          FButton(
                            key: const Key('plans.editor.saveButton'),
                            variant: FButtonVariant.primary,
                            mainAxisSize: MainAxisSize.min,
                            onPress: isSaving ? null : _submit,
                            child: Text(
                              isSaving
                                  ? (isEdit ? '保存中…' : '创建中…')
                                  : (isEdit ? '保存更改' : '创建计划'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildStepRow(
    BuildContext context,
    int index,
    _EditableStep step,
    List<String> allKeys,
  ) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final currentKey = step.keyCtrl.text.trim();
    final depCandidates = allKeys.where((k) => k != currentKey).toList();
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 72,
                child: FTextField(
                  control: FTextFieldControl.managed(
                    controller: step.keyCtrl,
                    onChange: (_) => setState(() {}),
                  ),
                  enabled: !step.isBound,
                  label: const Text('编号'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FTextField(
                  control: FTextFieldControl.managed(
                    controller: step.titleCtrl,
                  ),
                  label: const Text('步骤标题 *'),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 140,
                child: SaSelect<String>(
                  key: Key('plans.editor.stepRoleDropdown.$index'),
                  labelWidget: const Text('角色'),
                  placeholder: '自动分配',
                  clearable: true,
                  options: [
                    for (final entry in ({
                      for (final r in widget.roles) r.name: r.name,
                    }).entries)
                      SaSelectOption<String>(
                        value: entry.value,
                        label: entry.key,
                      ),
                  ],
                  value: widget.roles.any((r) => r.name == step.role)
                      ? step.role
                      : null,
                  onChangedNullable: (v) => setState(() => step.role = v),
                ),
              ),
              const SizedBox(width: 4),
              if (step.isBound)
                AppTooltip(
                  message: '已关联工单 ${step.boundTicketId}，不可删除',
                  child: Icon(
                    FLucideIcons.lock,
                    size: 16,
                    color: theme.colors.mutedForeground,
                  ),
                )
              else
                AppIconButton(
                  semanticLabel: '删除步骤',
                  variant: FButtonVariant.ghost,
                  size: FButtonSizeVariant.xs,
                  onPress: () => _removeStep(index),
                  child: const Icon(FLucideIcons.trash2, size: 15),
                ),
            ],
          ),
          const SizedBox(height: 8),
          FTextField.multiline(
            control: FTextFieldControl.managed(controller: step.descCtrl),
            label: const Text('任务说明与验收要点（可选）'),
            minLines: 1,
            maxLines: 3,
          ),
          if (depCandidates.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '前置依赖：',
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.mutedForeground,
                  ),
                ),
                for (final dk in depCandidates)
                  FilterChip(
                    label: Text(dk, style: theme.typography.body.xs),
                    selected: step.dependsOn.contains(dk),
                    visualDensity: VisualDensity.compact,
                    onSelected: (selected) {
                      setState(() {
                        if (selected) {
                          step.dependsOn.add(dk);
                        } else {
                          step.dependsOn.remove(dk);
                        }
                      });
                    },
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
